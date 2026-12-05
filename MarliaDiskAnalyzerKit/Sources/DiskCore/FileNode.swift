import Foundation

/// Тип элемента файловой системы.
public enum NodeKind: UInt8, Sendable, Codable {
    case file = 0
    case directory = 1
    case symlink = 2
    case other = 3           // сокеты, FIFO, устройства
    /// Синтетический узел: сгруппированные мелкие файлы одной категории внутри папки.
    case aggregate = 4
}

/// Битовые флаги узла. Хранятся в одном байте ради экономии памяти на миллионах узлов.
public struct NodeFlags: OptionSet, Sendable, Hashable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    /// Нет прав на чтение содержимого (EACCES / EPERM / TCC).
    public static let inaccessible     = NodeFlags(rawValue: 1 << 0)
    /// Повторная жёсткая ссылка на уже учтённый inode — место на диске не считается повторно.
    public static let hardLinkRepeat   = NodeFlags(rawValue: 1 << 1)
    /// Скрытый файл (имя с точкой или флаг UF_HIDDEN).
    public static let hidden           = NodeFlags(rawValue: 1 << 2)
    /// Разреженный файл: выделено заметно меньше блоков, чем логический размер.
    public static let sparse           = NodeFlags(rawValue: 1 << 3)
    /// Защищён SIP (SF_RESTRICTED) или неизменяемый — никогда не предлагается к удалению.
    public static let restricted       = NodeFlags(rawValue: 1 << 4)
    /// Точка монтирования другого тома — не обходится.
    public static let mountPoint       = NodeFlags(rawValue: 1 << 5)
    /// Бандл (.app, .framework, .photoslibrary …).
    public static let package          = NodeFlags(rawValue: 1 << 6)
    /// Файл сжат прозрачным сжатием APFS/HFS+ (UF_COMPRESSED).
    public static let compressed       = NodeFlags(rawValue: 1 << 7)
}

/// Узел дерева файловой системы.
///
/// Класс оптимизирован под миллионы экземпляров:
/// * родитель хранится как `unowned(unsafe)` — без side-table, которую создают `weak`-ссылки;
/// * даты хранятся как `UInt32` секунд (диапазон до 2106 года);
/// * тип, флаги и категория упакованы в `UInt8`.
///
/// Потокобезопасность: узел изменяется только тем рабочим потоком сканера, который обходит
/// его родительскую папку, и только до завершения сканирования. После публикации `FileTree`
/// дерево неизменяемо, поэтому тип помечен `@unchecked Sendable`.
public final class FileNode: @unchecked Sendable, Identifiable {
    public let name: String
    public unowned(unsafe) private(set) var parent: FileNode? = nil
    public let kind: NodeKind
    public internal(set) var flags: NodeFlags
    public let category: FileCategory

    /// Логический размер (st_size), для папок — сумма по потомкам.
    public internal(set) var logicalSize: UInt64
    /// Реально занятое место (st_blocks × 512), для папок — сумма по потомкам
    /// без повторных жёстких ссылок.
    public internal(set) var allocatedSize: UInt64
    /// Количество файлов в поддереве (для файла — 1, для агрегата — число сгруппированных файлов).
    public internal(set) var fileCount: UInt32

    public let createdRaw: UInt32
    public let modifiedRaw: UInt32

    public internal(set) var children: [FileNode]

    public var id: ObjectIdentifier { ObjectIdentifier(self) }

    public init(
        name: String,
        kind: NodeKind,
        category: FileCategory,
        flags: NodeFlags = [],
        logicalSize: UInt64 = 0,
        allocatedSize: UInt64 = 0,
        fileCount: UInt32 = 0,
        created: UInt32 = 0,
        modified: UInt32 = 0,
        children: [FileNode] = []
    ) {
        self.name = name
        self.kind = kind
        self.category = category
        self.flags = flags
        self.logicalSize = logicalSize
        self.allocatedSize = allocatedSize
        self.fileCount = fileCount
        self.createdRaw = created
        self.modifiedRaw = modified
        self.children = children
    }

    // MARK: Derived properties

    public var isDirectory: Bool { kind == .directory }
    public var isFileLike: Bool { kind == .file || kind == .symlink || kind == .other }
    public var created: Date? { createdRaw == 0 ? nil : Date(timeIntervalSince1970: TimeInterval(createdRaw)) }
    public var modified: Date? { modifiedRaw == 0 ? nil : Date(timeIntervalSince1970: TimeInterval(modifiedRaw)) }

    /// Размер, который узел вносит в занятое место родителя.
    public var effectiveAllocatedSize: UInt64 {
        flags.contains(.hardLinkRepeat) ? 0 : allocatedSize
    }

    /// Расширение имени файла в нижнем регистре (без точки).
    public var fileExtension: String {
        guard kind == .file, let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
        return name[name.index(after: dot)...].lowercased()
    }

    /// Полный путь. Вычисляется подъёмом к корню, корневой узел хранит абсолютный путь.
    public var path: String {
        var components: [Substring] = []
        var node: FileNode? = self
        while let current = node {
            components.append(Substring(current.name))
            node = current.parent
        }
        guard let root = components.popLast() else { return "" }
        if components.isEmpty { return String(root) }
        var result = String(root)
        for component in components.reversed() {
            if !result.hasSuffix("/") { result.append("/") }
            result.append(contentsOf: component)
        }
        return result
    }

    public var url: URL { URL(fileURLWithPath: path, isDirectory: isDirectory) }

    /// Путь от корня до узла (включительно) — для «хлебных крошек».
    public var ancestry: [FileNode] {
        var chain: [FileNode] = []
        var node: FileNode? = self
        while let current = node {
            chain.append(current)
            node = current.parent
        }
        return chain.reversed()
    }

    public var depth: Int {
        var depth = 0
        var node = parent
        while let current = node {
            depth += 1
            node = current.parent
        }
        return depth
    }

    // MARK: Mutation (используется сканером и загрузчиком кэша до публикации дерева)

    public func setChildren(_ newChildren: [FileNode]) {
        for child in newChildren { child.parent = self }
        children = newChildren
    }

    public func insertFlags(_ newFlags: NodeFlags) {
        flags.formUnion(newFlags)
    }
}

extension FileNode: Hashable {
    public static func == (lhs: FileNode, rhs: FileNode) -> Bool { lhs === rhs }
    public func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}

public extension FileNode {
    /// Пересчитывает агрегированные размеры папок снизу вверх.
    ///
    /// Обход итеративный: рекурсия на глубоких деревьях (node_modules, симуляторы)
    /// может переполнить стек вторичного потока. Заодно сортирует детей по занятому месту.
    func recomputeAggregates() {
        var order: [FileNode] = []
        var stack: [FileNode] = [self]
        while let node = stack.popLast() {
            order.append(node)
            if node.kind == .directory { stack.append(contentsOf: node.children) }
        }
        for node in order.reversed() where node.kind == .directory {
            var logical: UInt64 = 0
            var allocated: UInt64 = 0
            var files: UInt32 = 0
            for child in node.children {
                logical &+= child.flags.contains(.hardLinkRepeat) ? 0 : child.logicalSize
                allocated &+= child.effectiveAllocatedSize
                files &+= child.kind == .directory ? child.fileCount : max(child.fileCount, 1)
            }
            node.logicalSize = logical
            node.allocatedSize = allocated
            node.fileCount = files
            node.children.sort { $0.allocatedSize > $1.allocatedSize }
        }
    }

    /// Удаляет узел из дерева после перемещения в Корзину и вычитает его размер из всех предков.
    ///
    /// Вызывается только на главном потоке, когда фоновые задачи с деревом не выполняются.
    /// Владелец дерева обязан удерживать возвращённый узел (например, в списке «удалённых»),
    /// пока живы ссылки на его потомков из других индексов: родитель хранится как `unowned(unsafe)`.
    @discardableResult
    func detachFromParent() -> FileNode {
        guard let parent else { return self }
        parent.children.removeAll { $0 === self }
        let allocated = effectiveAllocatedSize
        let logical = flags.contains(.hardLinkRepeat) ? 0 : logicalSize
        let files = kind == .directory ? fileCount : max(fileCount, 1)
        var ancestor: FileNode? = parent
        while let current = ancestor {
            current.allocatedSize -= min(allocated, current.allocatedSize)
            current.logicalSize -= min(logical, current.logicalSize)
            current.fileCount -= min(files, current.fileCount)
            ancestor = current.parent
        }
        self.parent = nil
        return self
    }

    /// `true`, если узел всё ещё принадлежит дереву с корнем `root`.
    func isAttached(to root: FileNode) -> Bool {
        var node: FileNode? = self
        while let current = node {
            if current === root { return true }
            node = current.parent
        }
        return false
    }

    /// Ищет узел по абсолютному пути внутри поддерева.
    func descendant(atPath target: String) -> FileNode? {
        let rootPath = path
        guard target.hasPrefix(rootPath) else { return nil }
        let relative = target.dropFirst(rootPath.count).split(separator: "/")
        var node: FileNode = self
        for component in relative {
            guard let next = node.children.first(where: { $0.name == component }) else { return nil }
            node = next
        }
        return node
    }
}
