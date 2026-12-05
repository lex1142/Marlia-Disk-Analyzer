import CryptoKit
import DiskCore
import Foundation

/// Описание сохранённого результата сканирования.
public struct CachedScanInfo: Sendable, Hashable, Identifiable {
    public let rootPath: String
    public let fileURL: URL
    public let savedAt: Date
    public let byteSize: Int64
    public var id: String { rootPath }
}

public protocol ScanCaching: Sendable {
    func save(_ tree: FileTree) throws
    func load(rootPath: String) throws -> FileTree?
    func entries() -> [CachedScanInfo]
    func remove(rootPath: String) throws
    func removeAll() throws
}

/// Кэш результатов сканирования на диске (`~/Library/Caches/<bundle-id>/Scans`).
///
/// Повторный запуск приложения показывает прошлый результат мгновенно, без обхода диска.
/// Файл пишется атомарно; при чтении используется отображение в память.
public final class ScanCache: ScanCaching, @unchecked Sendable {
    private let directory: URL
    private let fileManager = FileManager.default
    private let lock = Locked(())

    public init(directory: URL? = nil) {
        if let directory {
            self.directory = directory
        } else {
            let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            let bundle = Bundle.main.bundleIdentifier ?? "com.marlia.diskanalyzer"
            self.directory = base.appendingPathComponent(bundle, isDirectory: true)
                .appendingPathComponent("Scans", isDirectory: true)
        }
    }

    private func fileURL(for rootPath: String) -> URL {
        let digest = SHA256.hash(data: Data(rootPath.utf8))
        let name = digest.prefix(12).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent("\(name).dascan")
    }

    private func indexURL(for rootPath: String) -> URL {
        fileURL(for: rootPath).appendingPathExtension("path")
    }

    public func save(_ tree: FileTree) throws {
        let data = BinaryTreeCodec.encode(tree)
        try lock.withLock { _ in
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: fileURL(for: tree.rootPath), options: [.atomic])
            try Data(tree.rootPath.utf8).write(to: indexURL(for: tree.rootPath), options: [.atomic])
        }
    }

    public func load(rootPath: String) throws -> FileTree? {
        let url = fileURL(for: rootPath)
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url, options: [.alwaysMapped])
        return try BinaryTreeCodec.decode(data)
    }

    public func entries() -> [CachedScanInfo] {
        let urls = (try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]
        )) ?? []
        return urls.filter { $0.pathExtension == "dascan" }.compactMap { url in
            let pathFile = url.appendingPathExtension("path")
            guard let pathData = try? Data(contentsOf: pathFile) else { return nil }
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            return CachedScanInfo(
                rootPath: String(decoding: pathData, as: UTF8.self),
                fileURL: url,
                savedAt: values?.contentModificationDate ?? .distantPast,
                byteSize: Int64(values?.fileSize ?? 0)
            )
        }
        .sorted { $0.savedAt > $1.savedAt }
    }

    public func remove(rootPath: String) throws {
        try lock.withLock { _ in
            for url in [fileURL(for: rootPath), indexURL(for: rootPath)] where fileManager.fileExists(atPath: url.path) {
                try fileManager.removeItem(at: url)
            }
        }
    }

    public func removeAll() throws {
        try lock.withLock { _ in
            if fileManager.fileExists(atPath: directory.path) {
                try fileManager.removeItem(at: directory)
            }
        }
    }
}
