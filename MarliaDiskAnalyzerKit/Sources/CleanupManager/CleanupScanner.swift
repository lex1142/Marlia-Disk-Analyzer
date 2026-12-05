import DiskCore
import Foundation

/// Файл из результатов сканирования, передаваемый в поиск кандидатов на очистку.
public struct CleanupSourceFile: Sendable, Hashable {
    public let path: String
    public let allocatedSize: UInt64
    public let modified: Date?

    public init(path: String, allocatedSize: UInt64, modified: Date?) {
        self.path = path
        self.allocatedSize = allocatedSize
        self.modified = modified
    }
}

public struct CleanupScanOptions: Sendable, Equatable {
    public var oldDownloadsAgeDays: Int = 90
    public var oldArchivesAgeDays: Int = 60
    public var largeFileMinimumSize: UInt64 = 1 << 30
    public var largeFileAgeDays: Int = 180
    public var temporaryFileAgeDays: Int = 3

    public init() {}
}

public struct CleanupScanResult: Sendable {
    public var candidates: [CleanupCategory: [CleanupCandidate]] = [:]
    /// Категории, которые не удалось проверить (например, Корзина без Full Disk Access).
    public var unavailable: [CleanupCategory: String] = [:]

    public init() {}

    public func totalBytes(for category: CleanupCategory) -> UInt64 {
        candidates[category, default: []].reduce(0) { $0 &+ $1.allocatedSize }
    }
}

/// Ищет кандидатов на удаление. Каждый найденный элемент дополнительно проходит `SafetyPolicy`:
/// то, что политика запрещает, даже не показывается пользователю.
public struct CleanupScanner: Sendable {
    private let policy: any SafetyEvaluating
    private let homeDirectory: String
    private let temporaryDirectory: String

    public init(
        policy: any SafetyEvaluating = SafetyPolicy(),
        homeDirectory: String = UserPaths.home,
        temporaryDirectory: String = UserPaths.temporaryDirectory
    ) {
        self.policy = policy
        self.homeDirectory = homeDirectory
        self.temporaryDirectory = temporaryDirectory
    }

    static let archiveExtensions: Set<String> = ["zip", "dmg", "pkg", "mpkg", "iso", "xip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar"]

    public func scan(
        categories: Set<CleanupCategory> = Set(CleanupCategory.scannable),
        options: CleanupScanOptions = .init(),
        largeFiles: [CleanupSourceFile] = [],
        duplicateGroups: [[CleanupSourceFile]] = [],
        now: Date = Date()
    ) async -> CleanupScanResult {
        var result = CleanupScanResult()
        let downloads = (homeDirectory as NSString).appendingPathComponent("Downloads")
        let desktop = (homeDirectory as NSString).appendingPathComponent("Desktop")

        if categories.contains(.oldArchives) {
            let cutoff = now.addingTimeInterval(-Double(options.oldArchivesAgeDays) * 86_400)
            var items: [CleanupCandidate] = []
            for folder in [downloads, desktop] {
                for entry in (try? shallowEntries(of: folder)) ?? [] {
                    guard Self.archiveExtensions.contains(entry.url.pathExtension.lowercased()),
                          (entry.modified ?? now) < cutoff else { continue }
                    items.append(entry.candidate(.oldArchives, reason: "Archive or installer older than \(options.oldArchivesAgeDays) days"))
                }
            }
            result.candidates[.oldArchives] = filtered(items)
        }

        if categories.contains(.oldDownloads) {
            let cutoff = now.addingTimeInterval(-Double(options.oldDownloadsAgeDays) * 86_400)
            do {
                let items = try shallowEntries(of: downloads).filter { entry in
                    // Архивы показываются в своей категории.
                    !(categories.contains(.oldArchives) && Self.archiveExtensions.contains(entry.url.pathExtension.lowercased()))
                        && entry.lastActivity(fallback: now) < cutoff
                }
                .map { $0.candidate(.oldDownloads, reason: "Not opened or modified for \(options.oldDownloadsAgeDays)+ days") }
                result.candidates[.oldDownloads] = filtered(items)
            } catch {
                result.unavailable[.oldDownloads] = "No access to the Downloads folder"
            }
        }

        if categories.contains(.trash) {
            let trash = (homeDirectory as NSString).appendingPathComponent(".Trash")
            do {
                let items = try shallowEntries(of: trash).map { $0.candidate(.trash, reason: "In the Trash") }
                result.candidates[.trash] = filtered(items)
            } catch {
                result.unavailable[.trash] = "macOS only allows reading the Trash with Full Disk Access"
            }
        }

        if categories.contains(.userTemporary) {
            var items: [CleanupCandidate] = []
            let caches = (homeDirectory as NSString).appendingPathComponent("Library/Caches")
            for entry in (try? shallowEntries(of: caches)) ?? [] {
                // Кэши Apple не трогаем: часть из них используется системными службами прямо сейчас.
                guard !entry.url.lastPathComponent.hasPrefix("com.apple.") else { continue }
                items.append(entry.candidate(.userTemporary, reason: "App cache — the app rebuilds it when needed"))
            }
            let tempCutoff = now.addingTimeInterval(-Double(options.temporaryFileAgeDays) * 86_400)
            for entry in (try? shallowEntries(of: temporaryDirectory)) ?? [] where (entry.modified ?? now) < tempCutoff {
                items.append(entry.candidate(.userTemporary, reason: "Temporary file older than \(options.temporaryFileAgeDays) days"))
            }
            result.candidates[.userTemporary] = filtered(items.filter { $0.allocatedSize > 0 })
        }

        if categories.contains(.largeFiles) {
            let cutoff = now.addingTimeInterval(-Double(options.largeFileAgeDays) * 86_400)
            let items = largeFiles
                .filter { $0.allocatedSize >= options.largeFileMinimumSize && ($0.modified ?? now) < cutoff }
                .map { file in
                    CleanupCandidate(
                        url: URL(fileURLWithPath: file.path),
                        category: .largeFiles,
                        allocatedSize: file.allocatedSize,
                        modified: file.modified,
                        isDirectory: false,
                        reason: "Larger than \(ByteFormat.string(options.largeFileMinimumSize)), unchanged for \(options.largeFileAgeDays)+ days"
                    )
                }
            result.candidates[.largeFiles] = filtered(items)
        }

        if categories.contains(.duplicates) {
            var items: [CleanupCandidate] = []
            for group in duplicateGroups where group.count > 1 {
                let keep = Self.preferredOriginal(in: group)
                for file in group where file.path != keep.path {
                    items.append(CleanupCandidate(
                        url: URL(fileURLWithPath: file.path),
                        category: .duplicates,
                        allocatedSize: file.allocatedSize,
                        modified: file.modified,
                        isDirectory: false,
                        reason: "Copy of \(keep.path)"
                    ))
                }
            }
            result.candidates[.duplicates] = filtered(items)
        }

        for key in result.candidates.keys {
            result.candidates[key]?.sort { $0.allocatedSize > $1.allocatedSize }
        }
        return result
    }

    /// Какую копию оставить: самую старую (вероятный оригинал), при равенстве — с самым коротким путём.
    public static func preferredOriginal(in group: [CleanupSourceFile]) -> CleanupSourceFile {
        group.min { lhs, rhs in
            let left = lhs.modified ?? .distantFuture
            let right = rhs.modified ?? .distantFuture
            if left != right { return left < right }
            if lhs.path.count != rhs.path.count { return lhs.path.count < rhs.path.count }
            return lhs.path < rhs.path
        }!
    }

    private func filtered(_ candidates: [CleanupCandidate]) -> [CleanupCandidate] {
        candidates.filter { policy.evaluate(path: $0.path).isAllowed }
    }

    // MARK: Filesystem helpers

    struct Entry {
        let url: URL
        let isDirectory: Bool
        let allocatedSize: UInt64
        let modified: Date?
        let accessed: Date?
        let added: Date?

        func lastActivity(fallback: Date) -> Date {
            [modified, accessed, added].compactMap { $0 }.max() ?? fallback
        }

        func candidate(_ category: CleanupCategory, reason: String) -> CleanupCandidate {
            CleanupCandidate(
                url: url,
                category: category,
                allocatedSize: allocatedSize,
                modified: modified,
                lastOpened: accessed,
                isDirectory: isDirectory,
                reason: reason
            )
        }
    }

    private static let keys: [URLResourceKey] = [
        .isDirectoryKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey,
        .contentModificationDateKey, .contentAccessDateKey, .addedToDirectoryDateKey,
    ]

    /// Элементы первого уровня папки; размер папок считается рекурсивно.
    func shallowEntries(of folder: String) throws -> [Entry] {
        let url = URL(fileURLWithPath: folder, isDirectory: true)
        let contents = try FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: Self.keys, options: []
        )
        return contents.compactMap { item in
            guard let values = try? item.resourceValues(forKeys: Set(Self.keys)) else { return nil }
            let isDirectory = (values.isDirectory ?? false) && !(values.isSymbolicLink ?? false)
            let size = isDirectory
                ? Self.directoryAllocatedSize(item)
                : UInt64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
            return Entry(
                url: item,
                isDirectory: isDirectory,
                allocatedSize: size,
                modified: values.contentModificationDate,
                accessed: values.contentAccessDate,
                added: values.addedToDirectoryDate
            )
        }
    }

    static func directoryAllocatedSize(_ url: URL) -> UInt64 {
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey],
            options: [],
            errorHandler: { _, _ in true }
        ) else { return 0 }
        var total: UInt64 = 0
        for case let item as URL in enumerator {
            guard let values = try? item.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey]),
                  values.isRegularFile == true else { continue }
            total &+= UInt64(values.totalFileAllocatedSize ?? 0)
        }
        return total
    }
}
