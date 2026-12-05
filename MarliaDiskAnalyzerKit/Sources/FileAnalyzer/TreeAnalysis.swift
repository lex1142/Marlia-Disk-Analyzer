import DiskCore
import Foundation
import UniformTypeIdentifiers

/// Размер категории файлов.
public struct CategoryStat: Sendable, Identifiable, Hashable {
    public let category: FileCategory
    public let allocatedBytes: UInt64
    public let logicalBytes: UInt64
    public let fileCount: Int
    /// Доля от общего занятого места в дереве, 0…1.
    public let fraction: Double
    public var id: FileCategory { category }
}

/// Статистика по расширению.
public struct ExtensionStat: Sendable, Identifiable, Hashable {
    public let fileExtension: String
    public let allocatedBytes: UInt64
    public let fileCount: Int
    public var id: String { fileExtension }
}

/// Плоский индекс файлов, отсортированных по убыванию занятого места.
///
/// Строится один раз после сканирования (O(n log n)), после чего «топ-100 с фильтрами»
/// — это линейный проход до первых 100 совпадений, без повторного обхода дерева.
public final class FileIndex: @unchecked Sendable {
    public let files: [FileNode]
    public let totalAllocated: UInt64

    public init(tree: FileTree) {
        var collected: [FileNode] = []
        collected.reserveCapacity(Int(min(tree.root.fileCount, 20_000_000)))
        tree.forEachNode { node in
            if node.kind == .file && !node.flags.contains(.hardLinkRepeat) { collected.append(node) }
        }
        collected.sort { $0.allocatedSize > $1.allocatedSize }
        files = collected
        totalAllocated = tree.root.allocatedSize
    }

    /// Самые большие файлы, удовлетворяющие фильтру.
    public func largest(limit: Int, filter: LargeFileFilter = .init()) -> [FileNode] {
        var result: [FileNode] = []
        result.reserveCapacity(limit)
        for node in files {
            if node.allocatedSize < filter.minimumSize { break } // дальше только меньше
            if filter.matches(node) {
                result.append(node)
                if result.count == limit { break }
            }
        }
        return result
    }

    /// Расширения, отсортированные по занятому месту.
    public func extensionStats(limit: Int = 50) -> [ExtensionStat] {
        var bytes: [String: (UInt64, Int)] = [:]
        for node in files {
            let ext = node.fileExtension
            let current = bytes[ext, default: (0, 0)]
            bytes[ext] = (current.0 &+ node.allocatedSize, current.1 + 1)
        }
        return bytes
            .map { ExtensionStat(fileExtension: $0.key, allocatedBytes: $0.value.0, fileCount: $0.value.1) }
            .sorted { $0.allocatedBytes > $1.allocatedBytes }
            .prefix(limit)
            .map { $0 }
    }
}

/// Фильтр для раздела Large Files.
public struct LargeFileFilter: Sendable, Hashable {
    public var minimumSize: UInt64
    /// Набор расширений без точки, в нижнем регистре. Пустой — любые.
    public var extensions: Set<String>
    /// Подстрока имени (без учёта регистра и диакритики).
    public var nameQuery: String
    public var category: FileCategory?
    public var includeHidden: Bool

    public init(
        minimumSize: UInt64 = 0,
        extensions: Set<String> = [],
        nameQuery: String = "",
        category: FileCategory? = nil,
        includeHidden: Bool = true
    ) {
        self.minimumSize = minimumSize
        self.extensions = extensions
        self.nameQuery = nameQuery
        self.category = category
        self.includeHidden = includeHidden
    }

    public func matches(_ node: FileNode) -> Bool {
        if node.allocatedSize < minimumSize { return false }
        if !includeHidden && node.flags.contains(.hidden) { return false }
        if let category, node.category != category { return false }
        if !extensions.isEmpty && !extensions.contains(node.fileExtension) { return false }
        if !nameQuery.isEmpty,
           node.name.range(of: nameQuery, options: [.caseInsensitive, .diacriticInsensitive]) == nil {
            return false
        }
        return true
    }
}

/// Чистые функции анализа дерева.
public enum TreeAnalyzer {
    /// Размеры категорий. Учитываются файлы и агрегаты мелких файлов; папки — нет
    /// (их размер — это сумма детей).
    public static func categoryBreakdown(of tree: FileTree) -> [CategoryStat] {
        var allocated = [UInt64](repeating: 0, count: FileCategory.allCases.count)
        var logical = [UInt64](repeating: 0, count: FileCategory.allCases.count)
        var counts = [Int](repeating: 0, count: FileCategory.allCases.count)

        tree.forEachNode { node in
            guard node.kind != .directory, !node.flags.contains(.hardLinkRepeat) else { return }
            let index = Int(node.category.rawValue)
            allocated[index] &+= node.allocatedSize
            logical[index] &+= node.logicalSize
            counts[index] += Int(max(node.fileCount, 1))
        }
        let total = max(allocated.reduce(0, &+), 1)
        return FileCategory.allCases.map { category in
            let index = Int(category.rawValue)
            return CategoryStat(
                category: category,
                allocatedBytes: allocated[index],
                logicalBytes: logical[index],
                fileCount: counts[index],
                fraction: Double(allocated[index]) / Double(total)
            )
        }
        .sorted { $0.allocatedBytes > $1.allocatedBytes }
    }

    /// Самые большие папки на заданной глубине поддерева.
    public static func largestDirectories(in root: FileNode, limit: Int) -> [FileNode] {
        var heap = BoundedTopK<FileNode>(capacity: limit) { $0.allocatedSize < $1.allocatedSize }
        var stack = root.children.filter(\.isDirectory)
        while let node = stack.popLast() {
            heap.insert(node)
            stack.append(contentsOf: node.children.lazy.filter(\.isDirectory))
        }
        return heap.sortedDescending()
    }
}

/// Подробная информация о файле для таблиц и инспектора (раздел 3.2 ТЗ).
public struct FileDetails: Sendable, Identifiable, Hashable {
    public let id: ObjectIdentifier
    public let name: String
    public let path: String
    public let parentPath: String
    public let allocatedSize: UInt64
    public let logicalSize: UInt64
    public let typeDescription: String
    public let fileExtension: String
    public let category: FileCategory
    public let created: Date
    public let modified: Date
    public let isHidden: Bool
    public let isSparse: Bool
    public let isCompressed: Bool
    public let isRestricted: Bool
    public let isDirectory: Bool

    public init(node: FileNode) {
        id = node.id
        name = node.name
        path = node.path
        parentPath = node.parent?.path ?? (path as NSString).deletingLastPathComponent
        allocatedSize = node.allocatedSize
        logicalSize = node.logicalSize
        fileExtension = node.fileExtension
        category = node.category
        created = node.created ?? .distantPast
        modified = node.modified ?? .distantPast
        isHidden = node.flags.contains(.hidden)
        isSparse = node.flags.contains(.sparse)
        isCompressed = node.flags.contains(.compressed)
        isRestricted = node.flags.contains(.restricted)
        isDirectory = node.isDirectory
        typeDescription = Self.describeType(of: node)
    }

    private static func describeType(of node: FileNode) -> String {
        switch node.kind {
        case .directory:
            return node.flags.contains(.package) ? "Package" : "Folder"
        case .symlink: return "Symbolic Link"
        case .aggregate: return "Grouped small files"
        case .other: return "Special File"
        case .file:
            let ext = node.fileExtension
            guard !ext.isEmpty else { return "Document" }
            if let type = UTType(filenameExtension: ext), let description = type.localizedDescription {
                return description
            }
            return ext.uppercased() + " file"
        }
    }
}

/// Куча фиксированного размера для выбора top-K без полной сортировки.
public struct BoundedTopK<Element> {
    private var storage: [Element] = []
    private let capacity: Int
    private let less: (Element, Element) -> Bool

    public init(capacity: Int, less: @escaping (Element, Element) -> Bool) {
        self.capacity = max(capacity, 0)
        self.less = less
        storage.reserveCapacity(self.capacity)
    }

    public mutating func insert(_ element: Element) {
        guard capacity > 0 else { return }
        if storage.count < capacity {
            storage.append(element)
            siftUp(storage.count - 1)
        } else if less(storage[0], element) {
            storage[0] = element
            siftDown(0)
        }
    }

    public func sortedDescending() -> [Element] {
        storage.sorted { less($1, $0) }
    }

    // Мин-куча: в корне наименьший элемент.
    private mutating func siftUp(_ index: Int) {
        var child = index
        while child > 0 {
            let parent = (child - 1) / 2
            guard less(storage[child], storage[parent]) else { return }
            storage.swapAt(child, parent)
            child = parent
        }
    }

    private mutating func siftDown(_ index: Int) {
        var parent = index
        while true {
            let left = 2 * parent + 1
            let right = left + 1
            var smallest = parent
            if left < storage.count && less(storage[left], storage[smallest]) { smallest = left }
            if right < storage.count && less(storage[right], storage[smallest]) { smallest = right }
            if smallest == parent { return }
            storage.swapAt(parent, smallest)
            parent = smallest
        }
    }
}
