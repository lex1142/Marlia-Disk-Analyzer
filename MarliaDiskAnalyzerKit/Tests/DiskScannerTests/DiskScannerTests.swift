import Darwin
import DiskCore
@testable import DiskScanner
import FileAnalyzer
import Foundation
import Testing
import TestSupport

@Suite("DiskScanner")
struct DiskScannerTests {
    private func scan(_ dir: TemporaryDirectory, configure: (inout ScanRequest) -> Void = { _ in }) async throws -> FileTree {
        var request = ScanRequest(root: dir.url, workerCount: 4)
        configure(&request)
        return try await FileSystemScanner(classifier: ExtensionClassifier()).scan(request)
    }

    private func allocated(_ path: String) -> UInt64 {
        var info = stat()
        lstat(path, &info)
        return UInt64(info.st_blocks) * 512
    }

    // MARK: Обход и размеры

    @Test("Рекурсивный обход: логические размеры и количество файлов")
    func recursiveSizes() async throws {
        let dir = try TemporaryDirectory()
        try dir.makeFile("a.txt", size: 1_000)
        try dir.makeFile("sub/b.bin", size: 5_000)
        try dir.makeFile("sub/deeper/c.jpg", size: 12_345)
        try dir.makeDirectory("empty")

        let tree = try await scan(dir)

        #expect(tree.isComplete)
        #expect(tree.root.logicalSize == 18_345)
        #expect(tree.root.fileCount == 3)
        #expect(tree.directoryCount == 4) // root, sub, deeper, empty
        #expect(tree.root.descendant(atPath: dir.resolve("sub/deeper/c.jpg"))?.category == .images)
    }

    @Test("Занятое место совпадает с st_blocks × 512")
    func allocatedSizeMatchesStat() async throws {
        let dir = try TemporaryDirectory()
        let a = try dir.makeFile("a.dat", size: 10_000)
        let b = try dir.makeFile("x/b.dat", size: 300_000)

        let tree = try await scan(dir)
        #expect(tree.root.allocatedSize == allocated(a) + allocated(b))
        #expect(tree.root.allocatedSize >= tree.root.logicalSize)
    }

    @Test("Дети отсортированы по занятому месту, полный путь восстанавливается")
    func childrenSortedAndPaths() async throws {
        let dir = try TemporaryDirectory()
        try dir.makeFile("small.txt", size: 100)
        try dir.makeFile("big.txt", size: 400_000)
        try dir.makeFile("mid.txt", size: 50_000)

        let tree = try await scan(dir)
        #expect(tree.root.children.map(\.name) == ["big.txt", "mid.txt", "small.txt"])
        #expect(tree.root.children[0].path == dir.resolve("big.txt"))
    }

    // MARK: Жёсткие ссылки, симлинки, разреженные файлы

    @Test("Жёсткие ссылки учитываются один раз")
    func hardLinksCountedOnce() async throws {
        let dir = try TemporaryDirectory()
        let original = try dir.makeFile("original.bin", size: 200_000)
        try dir.makeDirectory("links")
        try dir.makeHardLink(from: "original.bin", to: "links/copy.bin")

        let tree = try await scan(dir)
        var repeats = 0
        tree.forEachNode { if $0.flags.contains(.hardLinkRepeat) { repeats += 1 } }

        #expect(repeats == 1)
        #expect(tree.root.allocatedSize == allocated(original))
        #expect(tree.root.logicalSize == 200_000)
    }

    @Test("Символические ссылки не разыменовываются; петля не приводит к зацикливанию")
    func symlinksAreNotFollowed() async throws {
        let dir = try TemporaryDirectory()
        try dir.makeFile("data/file.bin", size: 50_000)
        try dir.makeSymlink("data/loop", pointingTo: dir.resolve("data"))      // петля
        try dir.makeSymlink("to-root", pointingTo: "/")                        // наружу
        try dir.makeSymlink("broken", pointingTo: dir.resolve("missing"))     // битая

        let tree = try await scan(dir)
        let loop = try #require(tree.root.descendant(atPath: dir.resolve("data/loop")))
        #expect(loop.kind == .symlink)
        #expect(loop.children.isEmpty)
        #expect(tree.root.descendant(atPath: dir.resolve("to-root"))?.kind == .symlink)
        #expect(tree.root.logicalSize < 60_000) // содержимое «/» не попало в результат
    }

    @Test("Разреженный файл: логический размер большой, занятое место — нет")
    func sparseFiles() async throws {
        let dir = try TemporaryDirectory()
        try dir.makeSparseFile("disk.img", size: 2 << 30)

        let tree = try await scan(dir)
        let node = try #require(tree.root.children.first)
        #expect(node.logicalSize == 2 << 30)
        #expect(node.allocatedSize < 1 << 20)
        #expect(node.flags.contains(.sparse))
    }

    @Test("Скрытые файлы учитываются и помечаются")
    func hiddenFiles() async throws {
        let dir = try TemporaryDirectory()
        try dir.makeFile(".secret", size: 4_000)
        let tree = try await scan(dir)
        #expect(tree.root.children.first?.flags.contains(.hidden) == true)
        #expect(tree.root.logicalSize == 4_000)
    }

    // MARK: Ошибки доступа

    @Test("Недоступная папка помечается, сканирование продолжается")
    func inaccessibleDirectory() async throws {
        try #require(getuid() != 0, "root игнорирует права доступа")
        let dir = try TemporaryDirectory()
        try dir.makeFile("locked/inside.bin", size: 10_000)
        try dir.makeFile("open/visible.bin", size: 20_000)
        dir.setPermissions("locked", 0o000)
        defer { dir.setPermissions("locked", 0o755) }

        let tree = try await scan(dir)
        let locked = try #require(tree.root.descendant(atPath: dir.resolve("locked")))
        #expect(locked.flags.contains(.inaccessible))
        #expect(tree.totalIssueCount == 1)
        #expect(tree.issues.first?.kind == .permissionDenied)
        #expect(tree.root.logicalSize == 20_000)
        #expect(tree.isComplete)
    }

    @Test("Несуществующий корень — ошибка")
    func missingRoot() async throws {
        let scanner = FileSystemScanner()
        #expect(throws: ScanError.self) {
            _ = try scanner.startScan(ScanRequest(root: URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)")), expectedBytes: nil)
        }
    }

    @Test("Файл вместо папки — ошибка")
    func rootIsFile() async throws {
        let dir = try TemporaryDirectory()
        let file = try dir.makeFile("a.txt", size: 10)
        #expect(throws: ScanError.rootNotDirectory(file)) {
            _ = try FileSystemScanner().startScan(ScanRequest(root: URL(fileURLWithPath: file)), expectedBytes: nil)
        }
    }

    // MARK: Опции

    @Test("Исключённые пути не обходятся")
    func excludedPaths() async throws {
        let dir = try TemporaryDirectory()
        try dir.makeFile("keep/a.bin", size: 1_000)
        try dir.makeFile("skip/b.bin", size: 9_000)

        let tree = try await scan(dir) { $0.excludedPaths = [dir.resolve("skip")] }
        #expect(tree.root.logicalSize == 1_000)
        #expect(tree.root.descendant(atPath: dir.resolve("skip"))?.flags.contains(.mountPoint) == true)
    }

    @Test("Группировка мелких файлов сохраняет суммарные размеры")
    func smallFileGrouping() async throws {
        let dir = try TemporaryDirectory()
        for index in 0..<20 { try dir.makeFile("photos/img\(index).jpg", size: 1_000) }
        try dir.makeFile("photos/large.jpg", size: 2_000_000)

        let exact = try await scan(dir)
        let grouped = try await scan(dir) { $0.smallFileGroupingThreshold = 64 * 1024 }

        #expect(grouped.root.logicalSize == exact.root.logicalSize)
        #expect(grouped.root.allocatedSize == exact.root.allocatedSize)
        #expect(grouped.root.fileCount == 21)
        let photos = try #require(grouped.root.descendant(atPath: dir.resolve("photos")))
        #expect(photos.children.count == 2)
        let aggregate = try #require(photos.children.first { $0.kind == .aggregate })
        #expect(aggregate.fileCount == 20)
        #expect(aggregate.category == .images)
    }

    @Test("Один и несколько потоков дают одинаковый результат")
    func deterministicAcrossWorkerCounts() async throws {
        let dir = try TemporaryDirectory()
        for a in 0..<8 {
            for b in 0..<8 { try dir.makeFile("d\(a)/e\(b)/f.bin", size: 100 * (a + 1) + b) }
        }
        let single = try await scan(dir) { $0.workerCount = 1 }
        let parallel = try await scan(dir) { $0.workerCount = 8 }
        #expect(single.root.logicalSize == parallel.root.logicalSize)
        #expect(single.root.allocatedSize == parallel.root.allocatedSize)
        #expect(single.root.fileCount == parallel.root.fileCount)
        #expect(single.directoryCount == parallel.directoryCount)
    }

    // MARK: Пауза и отмена

    @Test("Отмена возвращает частичное дерево")
    func cancellation() async throws {
        let dir = try TemporaryDirectory()
        for index in 0..<10 { try dir.makeFile("dir\(index)/file.bin", size: 1_000) }
        let classifier = BlockingClassifier()
        let handle = try FileSystemScanner(classifier: classifier)
            .startScan(ScanRequest(root: dir.url, workerCount: 1), expectedBytes: nil)

        await classifier.waitUntilStarted()   // сканер внутри корневой папки
        handle.cancel()
        classifier.release()

        let tree = try await handle.result()
        #expect(tree.isComplete == false)
        #expect(tree.root.fileCount == 0)         // вложенные папки не успели обойти
        #expect(handle.progress().phase == .cancelled)
    }

    @Test("Отмена через Task.cancel()")
    func taskCancellationPropagates() async throws {
        let dir = try TemporaryDirectory()
        for index in 0..<10 { try dir.makeFile("dir\(index)/file.bin", size: 1_000) }
        let classifier = BlockingClassifier()
        let handle = try FileSystemScanner(classifier: classifier)
            .startScan(ScanRequest(root: dir.url, workerCount: 1), expectedBytes: nil)
        await classifier.waitUntilStarted()

        let task = Task { try await handle.result() }
        task.cancel()
        classifier.release()
        let tree = try await task.value
        #expect(tree.isComplete == false)
    }

    @Test("Пауза останавливает обход, продолжение его завершает")
    func pauseAndResume() async throws {
        let dir = try TemporaryDirectory()
        for index in 0..<10 { try dir.makeFile("dir\(index)/file.bin", size: 1_000) }
        let classifier = BlockingClassifier()
        let handle = try FileSystemScanner(classifier: classifier)
            .startScan(ScanRequest(root: dir.url, workerCount: 1), expectedBytes: nil)

        await classifier.waitUntilStarted()
        handle.pause()
        classifier.release()
        try await Task.sleep(for: .milliseconds(200))
        #expect(handle.progress().phase == .paused)
        let pausedDirectories = handle.progress().directoriesScanned

        handle.resume()
        let tree = try await handle.result()
        #expect(pausedDirectories <= 1)
        #expect(tree.isComplete)
        #expect(tree.root.fileCount == 10)
        #expect(handle.progress().phase == .finished)
    }

    @Test("Прогресс отражает количество файлов и байт")
    func progressCounters() async throws {
        let dir = try TemporaryDirectory()
        for index in 0..<50 { try dir.makeFile("f\(index).bin", size: 4_096) }
        let handle = try FileSystemScanner().startScan(ScanRequest(root: dir.url), expectedBytes: nil)
        let tree = try await handle.result()
        let progress = handle.progress()
        #expect(progress.filesScanned == 50)
        #expect(progress.allocatedBytes == tree.root.allocatedSize)
        #expect(progress.estimatedFraction == 1)
    }

    // MARK: Внутренние структуры

    @Test("ShardedInodeSet различает устройство и inode")
    func inodeSet() {
        let set = ShardedInodeSet()
        #expect(set.insert(device: 1, inode: 42))
        #expect(!set.insert(device: 1, inode: 42))
        #expect(set.insert(device: 2, inode: 42))
    }
}
