import DiskCore
import Foundation

public enum CleanupCategory: String, CaseIterable, Sendable, Identifiable, Hashable {
    /// Категории, которые ищет `CleanupScanner` (без ручного выбора).
    public static var scannable: [CleanupCategory] { allCases.filter { $0 != .manualSelection } }

    case oldDownloads
    case largeFiles
    case trash
    case oldArchives
    case duplicates
    case userTemporary
    /// Элементы, выбранные пользователем вручную (Disk Map, Large Files).
    case manualSelection

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .oldDownloads: "Old Downloads"
        case .largeFiles: "Large Unused Files"
        case .trash: "Trash"
        case .oldArchives: "Old Archives & Installers"
        case .duplicates: "Duplicates"
        case .userTemporary: "User Caches & Temporary Files"
        case .manualSelection: "Selected Items"
        }
    }

    public var subtitle: String {
        switch self {
        case .oldDownloads: "Files in Downloads you haven't opened in a long time"
        case .largeFiles: "Big files that haven't changed in months"
        case .trash: "Items already in the Trash — deleted permanently"
        case .oldArchives: "Old .zip, .dmg and .pkg files — usually already installed"
        case .duplicates: "Extra copies of identical files"
        case .userTemporary: "App caches and your temporary files"
        case .manualSelection: "Files and folders you selected"
        }
    }

    public var symbolName: String {
        switch self {
        case .oldDownloads: "arrow.down.circle"
        case .largeFiles: "externaldrive.badge.exclamationmark"
        case .trash: "trash"
        case .oldArchives: "archivebox"
        case .duplicates: "doc.on.doc"
        case .userTemporary: "clock.arrow.circlepath"
        case .manualSelection: "hand.tap"
        }
    }

    /// Элементы Корзины уже в Корзине — их можно только удалить окончательно.
    public var requiresPermanentDeletion: Bool { self == .trash }
}

/// Элемент, предлагаемый к удалению.
public struct CleanupCandidate: Sendable, Identifiable, Hashable {
    public let id: String          // абсолютный путь
    public let url: URL
    public let category: CleanupCategory
    public let allocatedSize: UInt64
    public let modified: Date?
    public let lastOpened: Date?
    public let isDirectory: Bool
    public let reason: String

    public init(
        url: URL,
        category: CleanupCategory,
        allocatedSize: UInt64,
        modified: Date?,
        lastOpened: Date? = nil,
        isDirectory: Bool,
        reason: String
    ) {
        self.id = url.path
        self.url = url
        self.category = category
        self.allocatedSize = allocatedSize
        self.modified = modified
        self.lastOpened = lastOpened
        self.isDirectory = isDirectory
        self.reason = reason
    }

    public var path: String { url.path }
}

/// Подтверждение пользователя. Создаётся только из UI-диалога, где пользователь видел
/// полный список путей и суммарный размер. `CleanupService` отклоняет выполнение,
/// если набор элементов отличается от подтверждённого.
public struct CleanupConfirmation: Sendable, Hashable {
    public let candidateIDs: Set<String>
    public let totalBytes: UInt64
    public let allowsPermanentDeletion: Bool
    public let confirmedAt: Date

    public init(candidates: [CleanupCandidate], allowsPermanentDeletion: Bool = false) {
        candidateIDs = Set(candidates.map(\.id))
        totalBytes = candidates.reduce(0) { $0 &+ $1.allocatedSize }
        self.allowsPermanentDeletion = allowsPermanentDeletion
        confirmedAt = Date()
    }
}

public struct CleanupFailure: Sendable, Hashable, Identifiable {
    public let path: String
    public let reason: String
    public var id: String { path }
}

public struct CleanupReport: Sendable, Equatable {
    public var trashed: [String] = []
    public var deletedPermanently: [String] = []
    public var failures: [CleanupFailure] = []
    public var freedBytes: UInt64 = 0

    public init() {}
}

public enum CleanupError: Error, Sendable, Equatable, LocalizedError {
    case confirmationMismatch
    case confirmationExpired
    case permanentDeletionNotConfirmed

    public var errorDescription: String? {
        switch self {
        case .confirmationMismatch: "The list of items changed after you confirmed. Please review and confirm again."
        case .confirmationExpired: "The confirmation has expired. Please review and confirm again."
        case .permanentDeletionNotConfirmed: "Permanent deletion was not confirmed."
        }
    }
}
