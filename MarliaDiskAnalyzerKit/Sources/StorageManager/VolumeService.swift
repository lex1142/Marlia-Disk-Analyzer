import DiskCore
import Foundation

/// Сведения о смонтированном томе.
public struct VolumeInfo: Sendable, Identifiable, Hashable {
    public let id: String                 // путь монтирования
    public let url: URL
    public let name: String
    public let format: String
    public let totalCapacity: UInt64
    /// Свободно «по-честному» (без учёта purgeable-пространства).
    public let availableCapacity: UInt64
    /// Свободно с учётом того, что macOS может освободить по требованию (кэши, iCloud, снимки).
    public let availableForImportantUsage: UInt64
    public let isInternal: Bool
    public let isRemovable: Bool
    public let isEjectable: Bool
    public let isLocal: Bool
    public let isReadOnly: Bool
    public let isBootVolume: Bool

    public var usedCapacity: UInt64 { totalCapacity &- min(availableCapacity, totalCapacity) }
    /// Purgeable — освобождаемое системой место (локальные снимки Time Machine, оптимизированное хранилище).
    public var purgeableCapacity: UInt64 {
        availableForImportantUsage > availableCapacity ? availableForImportantUsage - availableCapacity : 0
    }
    public var usedFraction: Double {
        totalCapacity == 0 ? 0 : Double(usedCapacity) / Double(totalCapacity)
    }

    public var symbolName: String {
        if isBootVolume { return "internaldrive.fill" }
        if !isLocal { return "server.rack" }
        if isRemovable || isEjectable { return "externaldrive.fill" }
        return "internaldrive"
    }

    public init(
        url: URL, name: String, format: String, totalCapacity: UInt64, availableCapacity: UInt64,
        availableForImportantUsage: UInt64, isInternal: Bool, isRemovable: Bool, isEjectable: Bool,
        isLocal: Bool, isReadOnly: Bool, isBootVolume: Bool
    ) {
        self.id = url.path
        self.url = url
        self.name = name
        self.format = format
        self.totalCapacity = totalCapacity
        self.availableCapacity = availableCapacity
        self.availableForImportantUsage = availableForImportantUsage
        self.isInternal = isInternal
        self.isRemovable = isRemovable
        self.isEjectable = isEjectable
        self.isLocal = isLocal
        self.isReadOnly = isReadOnly
        self.isBootVolume = isBootVolume
    }
}

/// Локальный снимок APFS (Time Machine).
public struct APFSSnapshot: Sendable, Identifiable, Hashable {
    public let name: String
    public var id: String { name }
}

public protocol VolumeProviding: Sendable {
    func mountedVolumes() -> [VolumeInfo]
    func localSnapshots(for volume: VolumeInfo) async -> [APFSSnapshot]
}

public struct VolumeService: VolumeProviding {
    public init() {}

    private static let keys: [URLResourceKey] = [
        .volumeNameKey, .volumeLocalizedNameKey, .volumeLocalizedFormatDescriptionKey,
        .volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey,
        .volumeIsInternalKey, .volumeIsRemovableKey, .volumeIsEjectableKey, .volumeIsLocalKey,
        .volumeIsReadOnlyKey, .volumeIsRootFileSystemKey, .volumeIsBrowsableKey,
    ]

    public func mountedVolumes() -> [VolumeInfo] {
        let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: Self.keys,
            options: [.skipHiddenVolumes]
        ) ?? []

        return urls.compactMap { url -> VolumeInfo? in
            guard let values = try? url.resourceValues(forKeys: Set(Self.keys)),
                  values.volumeIsBrowsable ?? true,
                  let total = values.volumeTotalCapacity, total > 0 else { return nil }
            let available = UInt64(max(values.volumeAvailableCapacity ?? 0, 0))
            let important = UInt64(max(values.volumeAvailableCapacityForImportantUsage ?? Int64(available), 0))
            return VolumeInfo(
                url: url,
                name: values.volumeLocalizedName ?? values.volumeName ?? url.lastPathComponent,
                format: values.volumeLocalizedFormatDescription ?? "",
                totalCapacity: UInt64(total),
                availableCapacity: available,
                availableForImportantUsage: important,
                isInternal: values.volumeIsInternal ?? false,
                isRemovable: values.volumeIsRemovable ?? false,
                isEjectable: values.volumeIsEjectable ?? false,
                isLocal: values.volumeIsLocal ?? true,
                isReadOnly: values.volumeIsReadOnly ?? false,
                isBootVolume: values.volumeIsRootFileSystem ?? (url.path == "/")
            )
        }
        .sorted { lhs, rhs in
            if lhs.isBootVolume != rhs.isBootVolume { return lhs.isBootVolume }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    /// Список локальных снимков через `tmutil listlocalsnapshots`.
    /// Снимки занимают место, которое не видно при обходе файлов: показываем их отдельно.
    public func localSnapshots(for volume: VolumeInfo) async -> [APFSSnapshot] {
        guard volume.isLocal, FileManager.default.isExecutableFile(atPath: "/usr/bin/tmutil") else { return [] }
        let mountPoint = volume.url.path
        return await Task.detached(priority: .utility) { () -> [APFSSnapshot] in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/tmutil")
            process.arguments = ["listlocalsnapshots", mountPoint]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = Pipe()
            do {
                try process.run()
            } catch {
                return []
            }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(decoding: data, as: UTF8.self)
                .split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { $0.hasPrefix("com.apple.") }
                .map { APFSSnapshot(name: $0) }
        }.value
    }
}

public extension VolumeInfo {
    /// Что сканировать для этого тома. Для загрузочного APFS-тома — «/», сканер сам
    /// корректно пройдёт через firmlink-и на том Data.
    var recommendedScanURL: URL { url }
}
