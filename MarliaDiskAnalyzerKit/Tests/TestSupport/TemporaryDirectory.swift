import Darwin
import DiskCore
import Foundation

/// Изолированная временная папка для тестов.
///
/// Все тесты работают только внутри неё — ни один тест не трогает пользовательские
/// или системные файлы. Папка удаляется при освобождении объекта.
public final class TemporaryDirectory: @unchecked Sendable {
    public let url: URL
    public var path: String { url.path }

    public init(prefix: String = "MarliaDiskAnalyzerTests") throws {
        let base = URL(fileURLWithPath: UserPaths.temporaryDirectory, isDirectory: true)
        let url = base.appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        // Канонический путь: тесты сравнивают пути со значениями сканера, который использует realpath.
        self.url = URL(fileURLWithPath: UserPaths.realPath(url.path) ?? url.path, isDirectory: true)
    }

    deinit {
        // Возвращаем права на случай, если тест закрыл доступ к подпапке.
        if let enumerator = FileManager.default.enumerator(atPath: path) {
            while let relative = enumerator.nextObject() as? String {
                chmod(url.appendingPathComponent(relative).path, 0o755)
            }
        }
        try? FileManager.default.removeItem(at: url)
    }

    /// Абсолютный путь внутри папки.
    public func resolve(_ relative: String) -> String {
        url.appendingPathComponent(relative).path
    }

    @discardableResult
    public func makeDirectory(_ relative: String) throws -> String {
        let target = resolve(relative)
        try FileManager.default.createDirectory(atPath: target, withIntermediateDirectories: true)
        return target
    }

    /// Создаёт файл с реальными данными заданного размера.
    /// `seed` задаёт содержимое: одинаковые seed и размер — одинаковые байты.
    @discardableResult
    public func makeFile(_ relative: String, size: Int, seed: UInt8 = 0x5A, modified: Date? = nil) throws -> String {
        let target = resolve(relative)
        try FileManager.default.createDirectory(
            atPath: (target as NSString).deletingLastPathComponent,
            withIntermediateDirectories: true
        )
        var bytes = [UInt8](repeating: 0, count: size)
        var state = UInt32(seed) &* 2_654_435_761 | 1
        for index in bytes.indices {
            state ^= state << 13
            state ^= state >> 17
            state ^= state << 5
            bytes[index] = UInt8(truncatingIfNeeded: state)
        }
        guard FileManager.default.createFile(atPath: target, contents: Data(bytes)) else {
            throw CocoaError(.fileWriteUnknown)
        }
        if let modified {
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: target)
        }
        return target
    }

    /// Разреженный файл: логический размер `size`, на диске — почти ничего.
    @discardableResult
    public func makeSparseFile(_ relative: String, size: Int64) throws -> String {
        let target = resolve(relative)
        let fd = open(target, O_CREAT | O_WRONLY | O_TRUNC, 0o644)
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        guard ftruncate(fd, off_t(size)) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        return target
    }

    public func makeHardLink(from existing: String, to relative: String) throws {
        let target = resolve(relative)
        guard link(resolve(existing), target) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    }

    public func makeSymlink(_ relative: String, pointingTo destination: String) throws {
        try FileManager.default.createSymbolicLink(atPath: resolve(relative), withDestinationPath: destination)
    }

    public func setPermissions(_ relative: String, _ mode: mode_t) {
        chmod(resolve(relative), mode)
    }
}
