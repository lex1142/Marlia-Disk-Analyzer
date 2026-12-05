import DiskCore
import Foundation
import Testing
import TestSupport

@Suite("DiskCore: FileNode")
struct FileNodeTests {
    private func sample() -> FileTree {
        TreeBuilder.tree(root: "/Users/test", [
            .directory("Movies", [
                .file("film.mov", size: 5_000, category: .videos),
                .file("clip.mp4", size: 1_000, category: .videos),
            ]),
            .directory("Docs", [
                .file("report.pdf", size: 300, category: .documents),
                .directory("Nested", [.file("note.txt", size: 50, category: .documents)]),
            ]),
            .file("big.zip", size: 2_000, category: .archives),
        ])
    }

    @Test("Агрегация размеров и количества файлов")
    func aggregates() {
        let tree = sample()
        #expect(tree.root.allocatedSize == 8_350)
        #expect(tree.root.logicalSize == 8_350)
        #expect(tree.root.fileCount == 5)
        #expect(tree.root.children.map(\.name) == ["Movies", "big.zip", "Docs"])
    }

    @Test("Повторная жёсткая ссылка не увеличивает размер папки")
    func hardLinkRepeatExcluded() {
        let tree = TreeBuilder.tree([
            .file("a", size: 100),
            .file("b", size: 100, flags: .hardLinkRepeat),
        ])
        #expect(tree.root.allocatedSize == 100)
        #expect(tree.root.logicalSize == 100)
    }

    @Test("Полный путь и цепочка предков")
    func pathAndAncestry() throws {
        let tree = sample()
        let note = try #require(tree.root.descendant(atPath: "/Users/test/Docs/Nested/note.txt"))
        #expect(note.path == "/Users/test/Docs/Nested/note.txt")
        #expect(note.ancestry.map(\.name) == ["/Users/test", "Docs", "Nested", "note.txt"])
        #expect(note.depth == 3)
        #expect(note.fileExtension == "txt")
    }

    @Test("Путь от корня «/» не содержит двойного слэша")
    func rootSlashPath() throws {
        let tree = TreeBuilder.tree(root: "/", [.directory("Users", [.file("x", size: 1)])])
        let file = try #require(tree.root.descendant(atPath: "/Users/x"))
        #expect(file.path == "/Users/x")
    }

    @Test("Удаление узла вычитает размер из всех предков")
    func detachUpdatesAncestors() throws {
        let tree = sample()
        let film = try #require(tree.root.descendant(atPath: "/Users/test/Movies/film.mov"))
        let movies = try #require(film.parent)

        film.detachFromParent()

        #expect(movies.allocatedSize == 1_000)
        #expect(movies.fileCount == 1)
        #expect(tree.root.allocatedSize == 3_350)
        #expect(tree.root.fileCount == 4)
        #expect(!film.isAttached(to: tree.root))
        #expect(movies.isAttached(to: tree.root))
    }

    @Test("Обход дерева посещает каждый узел один раз")
    func traversal() {
        var count = 0
        sample().forEachNode { _ in count += 1 }
        #expect(count == 9) // root + 3 dirs + 5 files
    }

    @Test("isPath(inside:) учитывает границы компонентов пути")
    func pathContainment() {
        #expect("/Users/a/Downloads/x".isPath(inside: "/Users/a"))
        #expect("/Users/a".isPath(inside: "/Users/a/"))
        #expect(!"/Users/ab/file".isPath(inside: "/Users/a"))
        #expect("/anything".isPath(inside: "/"))
    }

    @Test("ScanIssue классифицирует errno")
    func issueKinds() {
        #expect(ScanIssue(path: "/x", errno: EACCES).kind == .permissionDenied)
        #expect(ScanIssue(path: "/x", errno: EPERM).kind == .notPermitted)
        #expect(ScanIssue(path: "/x", errno: ENOENT).kind == .vanished)
    }
}
