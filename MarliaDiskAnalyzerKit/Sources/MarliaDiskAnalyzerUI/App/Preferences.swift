import CleanupManager
import DuplicateFinder
import Foundation

/// Ключи настроек. Значения читаются через `@AppStorage` в SettingsView
/// и через `Preferences.current` в моделях.
enum PreferenceKey {
    static let stayOnVolume = "scan.stayOnVolume"
    static let workerCount = "scan.workerCount"                    // 0 — авто
    static let smallFileThresholdKB = "scan.smallFileThresholdKB"  // 0 — не группировать
    static let useCache = "scan.useCache"
    static let showHidden = "ui.showHidden"
    static let mapStyle = "ui.mapStyle"
    static let mapDepth = "ui.mapDepth"
    static let duplicateMinSizeMB = "duplicates.minSizeMB"
    static let duplicateVerifyBytes = "duplicates.verifyBytes"
    static let duplicateConcurrency = "duplicates.concurrency"
    static let oldDownloadsDays = "cleanup.oldDownloadsDays"
    static let oldArchivesDays = "cleanup.oldArchivesDays"
    static let largeFileMinGB = "cleanup.largeFileMinGB"
    static let largeFileAgeDays = "cleanup.largeFileAgeDays"
}

struct Preferences {
    var stayOnVolume = true
    var workerCount = 0
    var smallFileThresholdKB = 0
    var useCache = true
    var showHidden = true
    var duplicateMinSizeMB = 1
    var duplicateVerifyBytes = false
    var duplicateConcurrency = 4
    var oldDownloadsDays = 90
    var oldArchivesDays = 60
    var largeFileMinGB = 1
    var largeFileAgeDays = 180

    static func registerDefaults(in defaults: UserDefaults = .standard) {
        let base = Preferences()
        defaults.register(defaults: [
            PreferenceKey.stayOnVolume: base.stayOnVolume,
            PreferenceKey.workerCount: base.workerCount,
            PreferenceKey.smallFileThresholdKB: base.smallFileThresholdKB,
            PreferenceKey.useCache: base.useCache,
            PreferenceKey.showHidden: base.showHidden,
            PreferenceKey.mapStyle: MapStyle.sunburst.rawValue,
            PreferenceKey.mapDepth: 5,
            PreferenceKey.duplicateMinSizeMB: base.duplicateMinSizeMB,
            PreferenceKey.duplicateVerifyBytes: base.duplicateVerifyBytes,
            PreferenceKey.duplicateConcurrency: base.duplicateConcurrency,
            PreferenceKey.oldDownloadsDays: base.oldDownloadsDays,
            PreferenceKey.oldArchivesDays: base.oldArchivesDays,
            PreferenceKey.largeFileMinGB: base.largeFileMinGB,
            PreferenceKey.largeFileAgeDays: base.largeFileAgeDays,
        ])
    }

    static var current: Preferences {
        let defaults = UserDefaults.standard
        var prefs = Preferences()
        prefs.stayOnVolume = defaults.bool(forKey: PreferenceKey.stayOnVolume)
        prefs.workerCount = defaults.integer(forKey: PreferenceKey.workerCount)
        prefs.smallFileThresholdKB = defaults.integer(forKey: PreferenceKey.smallFileThresholdKB)
        prefs.useCache = defaults.bool(forKey: PreferenceKey.useCache)
        prefs.showHidden = defaults.bool(forKey: PreferenceKey.showHidden)
        prefs.duplicateMinSizeMB = defaults.integer(forKey: PreferenceKey.duplicateMinSizeMB)
        prefs.duplicateVerifyBytes = defaults.bool(forKey: PreferenceKey.duplicateVerifyBytes)
        prefs.duplicateConcurrency = max(1, defaults.integer(forKey: PreferenceKey.duplicateConcurrency))
        prefs.oldDownloadsDays = defaults.integer(forKey: PreferenceKey.oldDownloadsDays)
        prefs.oldArchivesDays = defaults.integer(forKey: PreferenceKey.oldArchivesDays)
        prefs.largeFileMinGB = max(1, defaults.integer(forKey: PreferenceKey.largeFileMinGB))
        prefs.largeFileAgeDays = defaults.integer(forKey: PreferenceKey.largeFileAgeDays)
        return prefs
    }

    var duplicateOptions: DuplicateSearchOptions {
        DuplicateSearchOptions(
            minimumSize: UInt64(max(duplicateMinSizeMB, 0)) * 1_048_576,
            verifyByteByByte: duplicateVerifyBytes,
            concurrency: duplicateConcurrency
        )
    }

    var cleanupOptions: CleanupScanOptions {
        var options = CleanupScanOptions()
        options.oldDownloadsAgeDays = oldDownloadsDays
        options.oldArchivesAgeDays = oldArchivesDays
        options.largeFileMinimumSize = UInt64(largeFileMinGB) << 30
        options.largeFileAgeDays = largeFileAgeDays
        return options
    }
}

enum MapStyle: String, CaseIterable, Identifiable {
    case sunburst
    case treemap
    var id: String { rawValue }
    var title: String { self == .sunburst ? "Sunburst" : "Treemap" }
    var symbolName: String { self == .sunburst ? "circle.circle" : "square.grid.3x3.square" }
}
