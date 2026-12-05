import Darwin
import Foundation
#if canImport(AppKit)
import AppKit
#endif

public enum FullDiskAccessStatus: Sendable, Equatable {
    case granted
    case denied
    /// Не удалось определить (защищённые пробные пути отсутствуют).
    case unknown
}

public protocol PermissionProviding: Sendable {
    var isSandboxed: Bool { get }
    func fullDiskAccessStatus() -> FullDiskAccessStatus
    @MainActor func openFullDiskAccessSettings()
}

/// Работа с TCC и Full Disk Access.
///
/// Публичного API для проверки Full Disk Access нет, поэтому используется общепринятый способ:
/// попытка открыть файлы, защищённые TCC. `EPERM` означает, что доступа нет; успех — что есть.
public struct PermissionService: PermissionProviding {
    public init() {}

    public var isSandboxed: Bool {
        ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
    }

    /// Пути, доступ к которым требует Full Disk Access на всех актуальных версиях macOS.
    static var probePaths: [String] {
        let home = NSHomeDirectory()
        return [
            home + "/Library/Application Support/com.apple.TCC/TCC.db",
            home + "/Library/Safari/Bookmarks.plist",
            home + "/Library/Containers/com.apple.stocks",
            "/Library/Application Support/com.apple.TCC/TCC.db",
        ]
    }

    public func fullDiskAccessStatus() -> FullDiskAccessStatus {
        for path in Self.probePaths {
            let fd = open(path, O_RDONLY | O_CLOEXEC)
            if fd >= 0 {
                close(fd)
                return .granted
            }
            switch errno {
            case EPERM, EACCES: return .denied
            case EISDIR:
                // Папка: проверяем возможность перечислить содержимое.
                if let dir = opendir(path) {
                    closedir(dir)
                    return .granted
                }
                if errno == EPERM || errno == EACCES { return .denied }
            default:
                continue // ENOENT — пробуем следующий путь
            }
        }
        return .unknown
    }

    @MainActor
    public func openFullDiskAccessSettings() {
        #if canImport(AppKit)
        let candidates = [
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles",
            "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles",
        ]
        for string in candidates {
            if let url = URL(string: string), NSWorkspace.shared.open(url) { return }
        }
        #endif
    }
}

/// Хранилище security-scoped bookmarks для папок, выбранных пользователем через `NSOpenPanel`.
///
/// В песочнице это единственный способ сохранить доступ к папке между запусками.
/// Вне песочницы закладки тоже полезны: они переживают переименование и перемещение папки.
public final class BookmarkStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let key: String
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard, key: String = "MarliaDiskAnalyzer.securityScopedBookmarks") {
        self.defaults = defaults
        self.key = key
    }

    private var storage: [String: Data] {
        get { defaults.dictionary(forKey: key) as? [String: Data] ?? [:] }
        set { defaults.set(newValue, forKey: key) }
    }

    public func save(_ url: URL) throws {
        let data: Data
        do {
            data = try url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
        } catch {
            data = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        }
        lock.lock()
        defer { lock.unlock() }
        var current = storage
        current[url.path] = data
        storage = current
    }

    public func remove(path: String) {
        lock.lock()
        defer { lock.unlock() }
        var current = storage
        current.removeValue(forKey: path)
        storage = current
    }

    /// Восстанавливает все сохранённые URL. Устаревшие закладки перевыпускаются.
    public func resolveAll() -> [URL] {
        lock.lock()
        let snapshot = storage
        lock.unlock()
        return snapshot.values.compactMap { data in
            var isStale = false
            var resolved = try? URL(
                resolvingBookmarkData: data,
                options: [.withSecurityScope, .withoutUI],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
            if resolved == nil {
                resolved = try? URL(resolvingBookmarkData: data, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &isStale)
            }
            guard let url = resolved else { return nil }
            if isStale { try? save(url) }
            return url
        }
    }

    /// Начинает доступ к ресурсу; доступ завершается при освобождении токена.
    public func beginAccess(to url: URL) -> ScopedAccess {
        ScopedAccess(url: url)
    }
}

/// RAII-токен security-scoped доступа.
public final class ScopedAccess: @unchecked Sendable {
    public let url: URL
    private let started: Bool

    init(url: URL) {
        self.url = url
        self.started = url.startAccessingSecurityScopedResource()
    }

    deinit {
        if started { url.stopAccessingSecurityScopedResource() }
    }
}
