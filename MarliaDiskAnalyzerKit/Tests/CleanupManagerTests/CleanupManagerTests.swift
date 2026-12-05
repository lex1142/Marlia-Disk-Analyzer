import CleanupManager
import DiskCore
import Foundation
import Testing
import TestSupport

/// Заглушка Корзины: только записывает вызовы. Тесты удаления никогда не трогают
/// настоящую Корзину и реальные пользовательские файлы.
final class RecordingTrash: FileTrashing, @unchecked Sendable {
    let trashed = Locked([String]())
    let removed = Locked([String]())

    func moveToTrash(_ url: URL) throws -> URL? {
        trashed.withLock { $0.append(url.path) }
        return nil
    }

    func removePermanently(_ url: URL) throws {
        removed.withLock { $0.append(url.path) }
    }
}

@Suite("CleanupManager")
struct CleanupManagerTests {
    let home: TemporaryDirectory
    let temp: TemporaryDirectory
    let policy: SafetyPolicy

    init() throws {
        home = try TemporaryDirectory(prefix: "FakeHome")
        temp = try TemporaryDirectory(prefix: "FakeTemp")
        policy = SafetyPolicy(homeDirectory: home.path, temporaryDirectory: temp.path)
    }

    private func candidate(_ path: String, category: CleanupCategory = .manualSelection, modified: Date? = nil) -> CleanupCandidate {
        CleanupCandidate(url: URL(fileURLWithPath: path), category: category, allocatedSize: 1_000, modified: modified, isDirectory: false, reason: "test")
    }

    // MARK: SafetyPolicy

    @Test("Системные пути и чужие файлы запрещены", arguments: [
        "/System/Library/CoreServices/Finder.app",
        "/usr/bin/true",
        "/bin/ls",
        "/Library/Preferences",
        "/private/etc/hosts",
        "/Applications/Safari.app",
        "/",
    ])
    func systemPathsDenied(path: String) {
        #expect(!policy.evaluate(path: path).isAllowed)
    }

    @Test("Обычный файл пользователя разрешён")
    func userFileAllowed() throws {
        let file = try home.makeFile("Downloads/old.dmg", size: 100)
        #expect(policy.evaluate(path: file) == .allowed)
    }

    @Test("Корень домашней папки и стандартные папки целиком запрещены")
    func homeRootAndStandardFolders() throws {
        try home.makeDirectory("Downloads")
        try home.makeDirectory("Documents")
        #expect(!policy.evaluate(path: home.path).isAllowed)
        #expect(!policy.evaluate(path: home.resolve("Downloads")).isAllowed)
        #expect(!policy.evaluate(path: home.resolve("Documents")).isAllowed)
        #expect(!policy.evaluate(path: temp.path).isAllowed)
    }

    @Test("Защищённые данные macOS в домашней папке запрещены", arguments: [
        "Library/Keychains/login.keychain-db",
        "Library/Mail/V10/msg.emlx",
        "Library/Mobile Documents/com~apple~CloudDocs/file.txt",
        "Library/Containers/com.apple.Notes/Data/x",
        "Library/Preferences/com.apple.finder.plist",
        ".ssh/id_ed25519",
    ])
    func protectedHomeData(relative: String) throws {
        let file = try home.makeFile(relative, size: 10)
        #expect(!policy.evaluate(path: file).isAllowed)
    }

    @Test("Путь через симлинк наружу запрещён, а сама ссылка — нет")
    func symlinkEscape() throws {
        try home.makeSymlink("escape", pointingTo: "/usr")
        #expect(!policy.evaluate(path: home.resolve("escape/bin")).isAllowed)
        #expect(policy.evaluate(path: home.resolve("escape")).isAllowed)
    }

    @Test("Несуществующий и относительный пути запрещены")
    func invalidPaths() {
        #expect(!policy.evaluate(path: home.resolve("nope/file")).isAllowed)
        #expect(!policy.evaluate(path: "relative/path").isAllowed)
    }

    @Test("Временные файлы пользователя разрешены")
    func temporaryAllowed() throws {
        let file = try temp.makeFile("session.tmp", size: 10)
        #expect(policy.evaluate(path: file) == .allowed)
    }

    // MARK: CleanupService

    private func service(_ trash: RecordingTrash) -> CleanupService {
        CleanupService(policy: policy, trash: trash, trashDirectory: home.resolve(".Trash"))
    }

    @Test("Подтверждённые файлы перемещаются в Корзину")
    func trashesConfirmedItems() async throws {
        let a = try home.makeFile("Downloads/a.zip", size: 100)
        let b = try home.makeFile("Downloads/b.zip", size: 100)
        let items = [candidate(a), candidate(b)]
        let trash = RecordingTrash()

        let report = try await service(trash).perform(items, confirmation: CleanupConfirmation(candidates: items))

        #expect(Set(trash.trashed.current) == [a, b])
        #expect(report.trashed.count == 2)
        #expect(report.freedBytes == 2_000)
        #expect(report.failures.isEmpty)
    }

    @Test("Без совпадающего подтверждения ничего не удаляется")
    func confirmationMismatch() async throws {
        let a = try home.makeFile("a.txt", size: 10)
        let b = try home.makeFile("b.txt", size: 10)
        let trash = RecordingTrash()
        let confirmation = CleanupConfirmation(candidates: [candidate(a)])

        await #expect(throws: CleanupError.confirmationMismatch) {
            _ = try await service(trash).perform([candidate(a), candidate(b)], confirmation: confirmation)
        }
        #expect(trash.trashed.current.isEmpty)
    }

    @Test("Устаревшее подтверждение отклоняется")
    func expiredConfirmation() async throws {
        let a = try home.makeFile("a.txt", size: 10)
        let items = [candidate(a)]
        let confirmation = CleanupConfirmation(candidates: items)
        await #expect(throws: CleanupError.confirmationExpired) {
            _ = try await service(RecordingTrash()).perform(items, confirmation: confirmation, now: Date().addingTimeInterval(3_600))
        }
    }

    @Test("Корзина очищается только с явным согласием и только внутри ~/.Trash")
    func permanentDeletionRules() async throws {
        let inTrash = try home.makeFile(".Trash/old.iso", size: 10)
        let outside = try home.makeFile("Documents/keep.txt", size: 10)
        let trash = RecordingTrash()

        let items = [candidate(inTrash, category: .trash)]
        await #expect(throws: CleanupError.permanentDeletionNotConfirmed) {
            _ = try await service(trash).perform(items, confirmation: CleanupConfirmation(candidates: items))
        }

        let mixed = [candidate(inTrash, category: .trash), candidate(outside, category: .trash)]
        let report = try await service(trash).perform(
            mixed, confirmation: CleanupConfirmation(candidates: mixed, allowsPermanentDeletion: true)
        )
        #expect(trash.removed.current == [inTrash])
        #expect(report.failures.map(\.path) == [outside])
    }

    @Test("Запрещённые политикой пути не доходят до удаления")
    func deniedPathsNeverDeleted() async throws {
        let items = [candidate("/usr/bin/true"), candidate("/System/Library/Kernels/kernel")]
        let trash = RecordingTrash()
        let report = try await service(trash).perform(items, confirmation: CleanupConfirmation(candidates: items))
        #expect(trash.trashed.current.isEmpty)
        #expect(report.failures.count == 2)
    }

    @Test("Файл, изменённый после анализа, пропускается")
    func changedFileSkipped() async throws {
        let file = try home.makeFile("doc.txt", size: 10, modified: Date(timeIntervalSince1970: 1_600_000_000))
        let items = [candidate(file, modified: Date(timeIntervalSince1970: 1_500_000_000))]
        let trash = RecordingTrash()
        let report = try await service(trash).perform(items, confirmation: CleanupConfirmation(candidates: items))
        #expect(trash.trashed.current.isEmpty)
        #expect(report.failures.count == 1)
    }

    @Test("Ошибка удаления одного файла не прерывает остальные")
    func partialFailure() async throws {
        struct FailingTrash: FileTrashing {
            let failing: String
            func moveToTrash(_ url: URL) throws -> URL? {
                if url.path == failing { throw CocoaError(.fileWriteNoPermission) }
                return nil
            }
            func removePermanently(_ url: URL) throws {}
        }
        let a = try home.makeFile("a.txt", size: 10)
        let b = try home.makeFile("b.txt", size: 10)
        let items = [candidate(a), candidate(b)]
        let service = CleanupService(policy: policy, trash: FailingTrash(failing: a))
        let report = try await service.perform(items, confirmation: CleanupConfirmation(candidates: items))
        #expect(report.trashed == [b])
        #expect(report.failures.map(\.path) == [a])
    }

    // MARK: CleanupScanner

    @Test("Поиск кандидатов по категориям")
    func scannerCategories() async throws {
        let old = Date(timeIntervalSince1970: 1_500_000_000)
        try home.makeFile("Downloads/installer.dmg", size: 5_000, modified: old)
        try home.makeFile("Downloads/notes.txt", size: 3_000, modified: old)
        try home.makeFile("Library/Caches/com.example.app/cache.db", size: 8_000)
        try home.makeFile("Library/Caches/com.apple.Safari/cache.db", size: 8_000)
        try home.makeFile(".Trash/deleted.mov", size: 2_000)
        try temp.makeFile("stale.tmp", size: 1_000, modified: old)

        let scanner = CleanupScanner(policy: policy, homeDirectory: home.path, temporaryDirectory: temp.path)
        // «Сейчас» — через два года: все файлы считаются старыми независимо от даты добавления.
        let result = await scanner.scan(now: Date().addingTimeInterval(2 * 365 * 86_400))

        #expect(result.candidates[.oldArchives]?.map(\.url.lastPathComponent) == ["installer.dmg"])
        #expect(result.candidates[.oldDownloads]?.map(\.url.lastPathComponent) == ["notes.txt"])
        let temporary = Set(result.candidates[.userTemporary]?.map(\.url.lastPathComponent) ?? [])
        #expect(temporary == ["com.example.app", "stale.tmp"])
        #expect(result.candidates[.trash]?.map(\.url.lastPathComponent) == ["deleted.mov"])
    }

    @Test("Из группы дубликатов остаётся самая старая копия")
    func duplicateCandidatesKeepOriginal() async throws {
        let first = try home.makeFile("Photos/a.jpg", size: 100, seed: 1, modified: Date(timeIntervalSince1970: 1_000_000_000))
        let second = try home.makeFile("Downloads/a copy.jpg", size: 100, seed: 1, modified: Date(timeIntervalSince1970: 1_700_000_000))
        let group = [
            CleanupSourceFile(path: second, allocatedSize: 100, modified: Date(timeIntervalSince1970: 1_700_000_000)),
            CleanupSourceFile(path: first, allocatedSize: 100, modified: Date(timeIntervalSince1970: 1_000_000_000)),
        ]
        let scanner = CleanupScanner(policy: policy, homeDirectory: home.path, temporaryDirectory: temp.path)
        let result = await scanner.scan(categories: [.duplicates], duplicateGroups: [group])
        #expect(result.candidates[.duplicates]?.map(\.path) == [second])
    }

    @Test("Большие файлы фильтруются по размеру и возрасту")
    func largeFiles() async throws {
        let big = try home.makeFile("Movies/big.mov", size: 10)
        let fresh = try home.makeFile("Movies/fresh.mov", size: 10)
        var options = CleanupScanOptions()
        options.largeFileMinimumSize = 1_000
        options.largeFileAgeDays = 30
        let now = Date()
        let sources = [
            CleanupSourceFile(path: big, allocatedSize: 5_000, modified: now.addingTimeInterval(-90 * 86_400)),
            CleanupSourceFile(path: fresh, allocatedSize: 5_000, modified: now),
            CleanupSourceFile(path: "/usr/lib/dyld", allocatedSize: 5_000, modified: .distantPast),
        ]
        let scanner = CleanupScanner(policy: policy, homeDirectory: home.path, temporaryDirectory: temp.path)
        let result = await scanner.scan(categories: [.largeFiles], options: options, largeFiles: sources, now: now)
        #expect(result.candidates[.largeFiles]?.map(\.path) == [big])
    }
}
