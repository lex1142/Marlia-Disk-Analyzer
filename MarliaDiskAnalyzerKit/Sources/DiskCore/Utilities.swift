import Darwin
import Foundation
import os

/// Форматирование размеров. `ByteCountFormatStyle` — Sendable, в отличие от `ByteCountFormatter`.
public enum ByteFormat {
    public static func string(_ bytes: UInt64) -> String {
        string(Int64(clamping: bytes))
    }

    /// Ноль выводится как «0 kB», а не «Zero kB», как делает `ByteCountFormatStyle`.
    public static func string(_ bytes: Int64) -> String {
        bytes == 0 ? "0 kB" : bytes.formatted(.byteCount(style: .file))
    }

    public static func percent(_ part: UInt64, of total: UInt64) -> String {
        guard total > 0 else { return "0%" }
        return (Double(part) / Double(total)).formatted(.percent.precision(.fractionLength(0...1)))
    }
}

/// Небольшая обёртка над `OSAllocatedUnfairLock` для изменяемого состояния, разделяемого потоками.
public final class Locked<Value>: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock()
    private var value: Value

    public init(_ value: Value) { self.value = value }

    @discardableResult
    public func withLock<R>(_ body: (inout Value) throws -> R) rethrows -> R {
        lock.lock()
        defer { lock.unlock() }
        return try body(&value)
    }

    public var current: Value { withLock { $0 } }
}

/// Абсолютные пути, связанные с текущим пользователем.
public enum UserPaths {
    public static var home: String { NSHomeDirectory() }

    /// Персональная временная папка пользователя (`/private/var/folders/…/T`).
    public static var temporaryDirectory: String {
        realPath(NSTemporaryDirectory()) ?? NSTemporaryDirectory()
    }

    public static func homeSubpath(_ relative: String) -> String {
        (home as NSString).appendingPathComponent(relative)
    }

    /// Канонический путь через POSIX `realpath(3)`.
    /// В отличие от `NSString.resolvingSymlinksInPath`, не отрезает префикс `/private`.
    public static func realPath(_ path: String) -> String? {
        guard let resolved = Darwin.realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}

public extension String {
    /// `true`, если путь совпадает с `ancestor` или лежит внутри него.
    func isPath(inside ancestor: String) -> Bool {
        let normalizedAncestor = ancestor.hasSuffix("/") ? String(ancestor.dropLast()) : ancestor
        if self == normalizedAncestor { return true }
        if normalizedAncestor.isEmpty { return hasPrefix("/") }
        return hasPrefix(normalizedAncestor + "/")
    }
}
