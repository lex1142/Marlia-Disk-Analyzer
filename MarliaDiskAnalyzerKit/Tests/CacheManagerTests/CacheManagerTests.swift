@testable import CacheManager
import DiskCore
import Foundation
import Testing
import TestSupport

@Suite("CacheManager")
struct CacheManagerTests {
    private func sampleTree() -> FileTree {
        TreeBuilder.tree(root: "/Volumes/Data", [
            .directory("Users", [
                .directory("anna", [
                    .file("Видео.mov", size: 9_000_000, category: .videos),
                    .file("notes.md", size: 1_200, category: .documents, flags: .hidden),
                ]),
            ]),
            .file("swap", size: 1 << 33, category: .systemData, flags: [.restricted, .sparse]),
            .directory("empty", []),
        ])
    }

    private func flatten(_ tree: FileTree) -> [String] {
        var lines: [String] = []
        tree.forEachNode { node in
            lines.append("\(node.path)|\(node.kind)|\(node.flags.rawValue)|\(node.category)|\(node.logicalSize)|\(node.allocatedSize)|\(node.fileCount)|\(node.createdRaw)|\(node.modifiedRaw)|\(node.children.map(\.name))")
        }
        return lines
    }

    @Test("Кодирование и декодирование сохраняют дерево без потерь")
    func roundTrip() throws {
        let tree = sampleTree()
        let decoded = try BinaryTreeCodec.decode(BinaryTreeCodec.encode(tree))
        #expect(flatten(decoded) == flatten(tree))
        #expect(decoded.rootPath == "/Volumes/Data")
        #expect(abs(decoded.scannedAt.timeIntervalSince(tree.scannedAt)) < 0.001)
        #expect(decoded.isComplete == tree.isComplete)
    }

    @Test("Родительские ссылки восстанавливаются")
    func parentLinksRestored() throws {
        let decoded = try BinaryTreeCodec.decode(BinaryTreeCodec.encode(sampleTree()))
        let file = try #require(decoded.root.descendant(atPath: "/Volumes/Data/Users/anna/Видео.mov"))
        #expect(file.parent?.name == "anna")
        #expect(file.path == "/Volumes/Data/Users/anna/Видео.mov")
    }

    @Test("Повреждённые данные дают ошибку, а не падение", arguments: [0, 3, 10, 40, 80])
    func truncatedData(length: Int) {
        let data = BinaryTreeCodec.encode(sampleTree()).prefix(length)
        #expect(throws: (any Error).self) { try BinaryTreeCodec.decode(Data(data)) }
    }

    @Test("Неверная сигнатура")
    func badMagic() {
        #expect(throws: BinaryTreeCodec.DecodingError.badMagic) {
            try BinaryTreeCodec.decode(Data("NOPE0000000000000000000000000".utf8))
        }
    }

    @Test("ScanCache: сохранение, загрузка, список, удаление")
    func scanCacheLifecycle() throws {
        let dir = try TemporaryDirectory()
        let cache = ScanCache(directory: dir.url.appendingPathComponent("cache"))
        let tree = sampleTree()

        #expect(try cache.load(rootPath: tree.rootPath) == nil)
        try cache.save(tree)
        let loaded = try #require(try cache.load(rootPath: tree.rootPath))
        #expect(flatten(loaded) == flatten(tree))
        #expect(cache.entries().map(\.rootPath) == ["/Volumes/Data"])

        try cache.remove(rootPath: tree.rootPath)
        #expect(cache.entries().isEmpty)

        try cache.save(tree)
        try cache.removeAll()
        #expect(cache.entries().isEmpty)
    }
}
