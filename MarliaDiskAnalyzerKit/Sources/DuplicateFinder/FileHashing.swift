import CryptoKit
import Darwin
import Foundation

public enum HashingError: Error, Sendable, Equatable {
    case openFailed(path: String, errno: Int32)
    case readFailed(path: String, errno: Int32)
    case cancelled
}

/// Абстракция хеширования — подменяется в тестах.
public protocol FileHashing: Sendable {
    /// Быстрый хеш начала и конца файла — отсекает большинство «случайных» совпадений по размеру.
    func partialHash(path: String, size: UInt64) throws -> Data
    /// Полный SHA-256 содержимого.
    func fullHash(path: String) throws -> Data
    /// Побайтовое сравнение двух файлов (финальная проверка, защита от коллизий).
    func contentsEqual(_ lhs: String, _ rhs: String) throws -> Bool
}

/// Потоковый SHA-256 через POSIX `read` с `F_NOCACHE`:
/// чтение гигабайтных файлов не вытесняет из Unified Buffer Cache данные других приложений.
public struct SHA256FileHasher: FileHashing {
    public let chunkSize: Int
    public let edgeSize: Int

    public init(chunkSize: Int = 1 << 20, edgeSize: Int = 16 * 1024) {
        self.chunkSize = chunkSize
        self.edgeSize = edgeSize
    }

    private func openForReading(_ path: String) throws -> Int32 {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw HashingError.openFailed(path: path, errno: errno) }
        _ = fcntl(fd, F_NOCACHE, 1)
        return fd
    }

    public func partialHash(path: String, size: UInt64) throws -> Data {
        let fd = try openForReading(path)
        defer { close(fd) }
        var hasher = SHA256()
        var buffer = [UInt8](repeating: 0, count: edgeSize)
        let offsets: [off_t] = size > UInt64(edgeSize * 2)
            ? [0, off_t(size) - off_t(edgeSize)]
            : [0]
        for offset in offsets {
            let count = buffer.withUnsafeMutableBytes { pread(fd, $0.baseAddress, edgeSize, offset) }
            guard count >= 0 else { throw HashingError.readFailed(path: path, errno: errno) }
            buffer.withUnsafeBytes { hasher.update(bufferPointer: UnsafeRawBufferPointer(rebasing: $0[0..<count])) }
        }
        return Data(hasher.finalize())
    }

    public func fullHash(path: String) throws -> Data {
        let fd = try openForReading(path)
        defer { close(fd) }
        var hasher = SHA256()
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        while true {
            if Task.isCancelled { throw HashingError.cancelled }
            let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, chunkSize) }
            if count == 0 { break }
            guard count > 0 else {
                if errno == EINTR { continue }
                throw HashingError.readFailed(path: path, errno: errno)
            }
            buffer.withUnsafeBytes { hasher.update(bufferPointer: UnsafeRawBufferPointer(rebasing: $0[0..<count])) }
        }
        return Data(hasher.finalize())
    }

    public func contentsEqual(_ lhs: String, _ rhs: String) throws -> Bool {
        let left = try openForReading(lhs)
        defer { close(left) }
        let right = try openForReading(rhs)
        defer { close(right) }
        var a = [UInt8](repeating: 0, count: chunkSize)
        var b = [UInt8](repeating: 0, count: chunkSize)
        while true {
            if Task.isCancelled { throw HashingError.cancelled }
            let countA = a.withUnsafeMutableBytes { read(left, $0.baseAddress, chunkSize) }
            let countB = b.withUnsafeMutableBytes { read(right, $0.baseAddress, chunkSize) }
            guard countA >= 0 else { throw HashingError.readFailed(path: lhs, errno: errno) }
            guard countB >= 0 else { throw HashingError.readFailed(path: rhs, errno: errno) }
            if countA != countB { return false }
            if countA == 0 { return true }
            let equal = a.withUnsafeBytes { pa in
                b.withUnsafeBytes { pb in memcmp(pa.baseAddress, pb.baseAddress, countA) == 0 }
            }
            if !equal { return false }
        }
    }
}
