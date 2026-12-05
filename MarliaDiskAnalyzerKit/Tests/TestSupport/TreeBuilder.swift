import DiskCore
import Foundation

/// Построение деревьев в памяти для unit-тестов без обращения к файловой системе.
public enum TreeBuilder {
    public indirect enum Item {
        case file(String, size: UInt64, category: FileCategory = .other, flags: NodeFlags = [])
        case directory(String, [Item])
    }

    public static func tree(root: String = "/root", _ items: [Item]) -> FileTree {
        let rootNode = FileNode(name: root, kind: .directory, category: .other)
        rootNode.setChildren(items.map(makeNode))
        rootNode.recomputeAggregates()
        return FileTree(root: rootNode)
    }

    private static func makeNode(_ item: Item) -> FileNode {
        switch item {
        case let .file(name, size, category, flags):
            return FileNode(
                name: name, kind: .file, category: category, flags: flags,
                logicalSize: size, allocatedSize: size, fileCount: 1,
                created: 1_600_000_000, modified: 1_700_000_000
            )
        case let .directory(name, children):
            let node = FileNode(name: name, kind: .directory, category: .other)
            node.setChildren(children.map(makeNode))
            return node
        }
    }
}

/// Классификатор, который блокирует сканер на первой папке, пока тест его не отпустит.
/// Делает тесты паузы и отмены детерминированными, без `sleep` и гонок.
public final class BlockingClassifier: FileClassifying, @unchecked Sendable {
    private let started = DispatchSemaphore(value: 0)
    private let gate = DispatchSemaphore(value: 0)
    private let blocked = Locked(false)

    public init() {}

    public func release() { gate.signal() }

    /// Дожидается, пока сканер войдёт в классификатор. Блокирующее ожидание вынесено
    /// в отдельную очередь, чтобы не блокировать кооперативный пул Swift Concurrency.
    public func waitUntilStarted() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async {
                self.started.wait()
                continuation.resume()
            }
        }
    }

    public func context(forDirectoryNamed name: String, depth: Int, parent: CategoryContext) -> CategoryContext {
        // depth 0 — корень (вызывается при создании сканера); блокируем первую вложенную папку.
        let shouldBlock = blocked.withLock { value -> Bool in
            guard depth > 0, !value else { return false }
            value = true
            return true
        }
        if shouldBlock {
            started.signal()
            gate.wait()
        }
        return parent
    }

    public func category(forFileNamed name: String, context: CategoryContext) -> FileCategory { .other }
}
