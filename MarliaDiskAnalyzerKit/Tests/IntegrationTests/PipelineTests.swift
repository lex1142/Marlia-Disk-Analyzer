import CacheManager
import CleanupManager
import DiskCore
import DiskScanner
import DuplicateFinder
import FileAnalyzer
import Foundation
import Testing
import TestSupport

/// Интеграционные тесты: сканирование → анализ → дубликаты → кэш → очистка
/// на реальной (временной) файловой системе.
@Suite("Integration: full pipeline")
struct PipelineTests {
    final class RecordingTrash: FileTrashing, @unchecked Sendable {
        let moved = Locked([String]())
        func moveToTrash(_ url: URL) throws -> URL? {
            moved.withLock { $0.append(url.path) }
            return nil
        }
        func removePermanently(_ url: URL) throws {}
    }

    private func makeFixture() throws -> TemporaryDirectory {
        let dir = try TemporaryDirectory(prefix: "Pipeline")
        try dir.makeFile("Movies/trip.mov", size: 3_000_000, seed: 1)
        try dir.makeFile("Movies/Backup/trip-copy.mov", size: 3_000_000, seed: 1)   // дубликат
        try dir.makeFile("Pictures/a.heic", size: 400_000, seed: 2)
        try dir.makeFile("Pictures/b.heic", size: 400_000, seed: 3)
        try dir.makeFile("Downloads/tool.dmg", size: 1_500_000, seed: 4)
        try dir.makeFile("Projects/app/node_modules/lib/index.js", size: 200_000, seed: 5)
        try dir.makeFile("Projects/Demo.app/Contents/MacOS/Demo", size: 800_000, seed: 6)
        try dir.makeSymlink("Projects/link-to-movies", pointingTo: dir.resolve("Movies"))
        try dir.makeHardLink(from: "Pictures/a.heic", to: "Pictures/a-hardlink.heic")
        return dir
    }

    @Test("Сканирование, категории, большие файлы, дубликаты")
    func scanAnalyzeAndFindDuplicates() async throws {
        let dir = try makeFixture()
        let tree = try await FileSystemScanner(classifier: ExtensionClassifier()).scan(ScanRequest(root: dir.url))

        // Размеры: жёсткая ссылка и симлинк не удваивают объём.
        let expectedLogical: UInt64 = 3_000_000 * 2 + 400_000 * 2 + 1_500_000 + 200_000 + 800_000
        let symlinkSize = tree.root.descendant(atPath: dir.resolve("Projects/link-to-movies"))?.logicalSize ?? 0
        #expect(tree.root.logicalSize == expectedLogical + symlinkSize)

        // Категории.
        let categories = Dictionary(uniqueKeysWithValues: TreeAnalyzer.categoryBreakdown(of: tree).map { ($0.category, $0) })
        #expect(categories[.videos]?.fileCount == 2)
        #expect(categories[.images]?.logicalBytes == 800_000)
        #expect(categories[.archives]?.logicalBytes == 1_500_000)
        #expect(categories[.developer]?.logicalBytes == 200_000)
        #expect(categories[.applications]?.logicalBytes == 800_000)

        // Самые большие файлы.
        let index = FileIndex(tree: tree)
        #expect(index.largest(limit: 2).allSatisfy { $0.fileExtension == "mov" })

        // Дубликаты: найдена только пара .mov (жёсткая ссылка — не дубликат).
        let candidates = DuplicateCandidate.candidates(from: tree, minimumSize: 1)
        let groups = try await DuplicateDetector().findDuplicates(in: candidates, options: .init(minimumSize: 1))
        #expect(groups.count == 1)
        #expect(Set(groups[0].files.map(\.path)) == [dir.resolve("Movies/trip.mov"), dir.resolve("Movies/Backup/trip-copy.mov")])
    }

    @Test("Результат из кэша идентичен свежему сканированию")
    func cacheMatchesFreshScan() async throws {
        let dir = try makeFixture()
        let cacheDir = try TemporaryDirectory(prefix: "Cache")
        let cache = ScanCache(directory: cacheDir.url)
        let tree = try await FileSystemScanner(classifier: ExtensionClassifier()).scan(ScanRequest(root: dir.url))

        try cache.save(tree)
        let restored = try #require(try cache.load(rootPath: tree.rootPath))

        #expect(restored.root.allocatedSize == tree.root.allocatedSize)
        #expect(restored.root.fileCount == tree.root.fileCount)
        #expect(FileIndex(tree: restored).largest(limit: 10).map(\.path) == FileIndex(tree: tree).largest(limit: 10).map(\.path))
    }

    @Test("Удаление дубликата: проверки безопасности и обновление дерева")
    func cleanupUpdatesTree() async throws {
        let dir = try makeFixture()
        let tree = try await FileSystemScanner(classifier: ExtensionClassifier()).scan(ScanRequest(root: dir.url))
        let before = tree.root.allocatedSize

        let copy = try #require(tree.root.descendant(atPath: dir.resolve("Movies/Backup/trip-copy.mov")))
        let candidate = CleanupCandidate(
            url: copy.url, category: .duplicates, allocatedSize: copy.allocatedSize,
            modified: copy.modified, isDirectory: false, reason: "duplicate"
        )
        // Временная папка играет роль домашней — политика разрешает только её.
        let policy = SafetyPolicy(homeDirectory: dir.path, temporaryDirectory: "/nonexistent")
        let trash = RecordingTrash()
        let service = CleanupService(policy: policy, trash: trash)

        let report = try await service.perform([candidate], confirmation: CleanupConfirmation(candidates: [candidate]))
        #expect(trash.moved.current == [copy.path])
        #expect(report.failures.isEmpty)

        copy.detachFromParent()
        #expect(tree.root.allocatedSize == before - candidate.allocatedSize)
        #expect(FileIndex(tree: tree).files.contains { $0 === copy } == false)
    }
}
