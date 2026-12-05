import DiskCore
@testable import FileAnalyzer
import Foundation
import Testing
import TestSupport

@Suite("FileAnalyzer")
struct FileAnalyzerTests {
    private let tree = TreeBuilder.tree([
        .directory("media", [
            .file("movie.mov", size: 10_000, category: .videos),
            .file("song.mp3", size: 3_000, category: .audio),
            .file("photo.JPG", size: 2_000, category: .images),
        ]),
        .file("archive.zip", size: 6_000, category: .archives),
        .file(".hidden.zip", size: 7_000, category: .archives, flags: .hidden),
        .file("readme.md", size: 500, category: .documents),
    ])

    // MARK: Категории

    @Test("Размеры категорий и доли")
    func categoryBreakdown() throws {
        let stats = TreeAnalyzer.categoryBreakdown(of: tree)
        let archives = try #require(stats.first { $0.category == .archives })
        #expect(stats.first?.category == .archives)
        #expect(archives.allocatedBytes == 13_000)
        #expect(archives.fileCount == 2)
        #expect(abs(stats.reduce(0) { $0 + $1.fraction } - 1) < 1e-9)
        #expect(stats.count == FileCategory.allCases.count)
    }

    // MARK: Индекс больших файлов

    @Test("Топ-N отсортирован по убыванию")
    func largestSorted() {
        let index = FileIndex(tree: tree)
        #expect(index.largest(limit: 3).map(\.name) == ["movie.mov", ".hidden.zip", "archive.zip"])
    }

    @Test("Фильтры: минимальный размер, расширение, имя, скрытые, категория")
    func filters() {
        let index = FileIndex(tree: tree)
        #expect(index.largest(limit: 100, filter: .init(minimumSize: 5_000)).count == 3)
        #expect(index.largest(limit: 100, filter: .init(extensions: ["zip"])).count == 2)
        #expect(index.largest(limit: 100, filter: .init(extensions: ["jpg"])).map(\.name) == ["photo.JPG"])
        #expect(index.largest(limit: 100, filter: .init(nameQuery: "SONG")).map(\.name) == ["song.mp3"])
        #expect(index.largest(limit: 100, filter: .init(extensions: ["zip"], includeHidden: false)).map(\.name) == ["archive.zip"])
        #expect(index.largest(limit: 100, filter: .init(category: .videos)).count == 1)
    }

    @Test("Статистика по расширениям")
    func extensionStats() throws {
        let stats = FileIndex(tree: tree).extensionStats()
        let zip = try #require(stats.first { $0.fileExtension == "zip" })
        #expect(zip.fileCount == 2)
        #expect(zip.allocatedBytes == 13_000)
    }

    @Test("Повторные жёсткие ссылки не попадают в индекс")
    func indexSkipsHardLinks() {
        let linked = TreeBuilder.tree([
            .file("a.bin", size: 100),
            .file("b.bin", size: 100, flags: .hardLinkRepeat),
        ])
        #expect(FileIndex(tree: linked).files.count == 1)
    }

    // MARK: Top-K

    @Test("BoundedTopK выбирает наибольшие элементы")
    func topK() {
        var heap = BoundedTopK<Int>(capacity: 3, less: <)
        for value in [5, 1, 9, 3, 7, 2, 8] { heap.insert(value) }
        #expect(heap.sortedDescending() == [9, 8, 7])
    }

    @Test("Самые большие папки")
    func largestDirectories() {
        let result = TreeAnalyzer.largestDirectories(in: tree.root, limit: 1)
        #expect(result.map(\.name) == ["media"])
    }

    // MARK: Классификация

    @Test("Классификация по расширению и контексту папки")
    func classifier() {
        let classifier = ExtensionClassifier()
        #expect(classifier.category(forFileNamed: "IMG_0001.HEIC", context: .none) == .images)
        #expect(classifier.category(forFileNamed: "movie.mkv", context: .none) == .videos)
        #expect(classifier.category(forFileNamed: "backup.tar.gz", context: .none) == .archives)
        #expect(classifier.category(forFileNamed: "Makefile", context: .none) == .other)
        #expect(classifier.category(forFileNamed: ".zshrc", context: .none) == .other)
        #expect(classifier.category(forFileNamed: "photo.png", context: .applications) == .applications)

        #expect(classifier.context(forDirectoryNamed: "Safari.app", depth: 1, parent: .none) == .applications)
        #expect(classifier.context(forDirectoryNamed: "node_modules", depth: 4, parent: .none) == .developer)
        #expect(classifier.context(forDirectoryNamed: "Caches", depth: 3, parent: .none) == .systemData)
        #expect(classifier.context(forDirectoryNamed: "System", depth: 1, parent: .none) == .systemData)
        #expect(classifier.context(forDirectoryNamed: "System", depth: 4, parent: .none) == .none)
        // Контекст наследуется: всё внутри .app остаётся Applications.
        #expect(classifier.context(forDirectoryNamed: "node_modules", depth: 3, parent: .applications) == .applications)
    }

    @Test("FileDetails содержит все поля из ТЗ")
    func details() throws {
        let node = try #require(tree.root.descendant(atPath: "/root/media/movie.mov"))
        let details = FileDetails(node: node)
        #expect(details.name == "movie.mov")
        #expect(details.path == "/root/media/movie.mov")
        #expect(details.parentPath == "/root/media")
        #expect(details.allocatedSize == 10_000)
        #expect(details.fileExtension == "mov")
        #expect(details.created == Date(timeIntervalSince1970: 1_600_000_000))
        #expect(details.modified == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(!details.typeDescription.isEmpty)
    }
}
