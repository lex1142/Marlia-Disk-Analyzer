import Darwin
import DiskCore
import Foundation

/// Решение политики безопасности по конкретному пути.
public enum SafetyVerdict: Sendable, Equatable {
    case allowed
    case denied(reason: String)

    public var isAllowed: Bool { self == .allowed }
}

public protocol SafetyEvaluating: Sendable {
    func evaluate(path: String) -> SafetyVerdict
}

/// Политика «по умолчанию запрещено».
///
/// Удалять (перемещать в Корзину) можно только то, что одновременно:
/// * лежит в домашней папке текущего пользователя или в его персональной временной папке;
/// * не попадает в список защищённых путей (системные папки, Keychains, Mail, Photos, iCloud,
///   контейнеры песочниц других приложений, настройки TCC …);
/// * принадлежит текущему пользователю (uid);
/// * не помечено SIP (`SF_RESTRICTED`) и не является неизменяемым;
/// * не является корнем разрешённой области (нельзя удалить весь `~` или `~/Downloads`).
///
/// Проверка выполняется над каноническим путём (`realpath`), поэтому символическая ссылка
/// из `~/Downloads` на `/System` не позволит обойти политику.
public struct SafetyPolicy: SafetyEvaluating {
    public let homeDirectory: String
    public let temporaryDirectory: String
    public let userID: uid_t
    public let extraProtectedPaths: [String]

    public init(
        homeDirectory: String = UserPaths.realPath(UserPaths.home) ?? UserPaths.home,
        temporaryDirectory: String = UserPaths.temporaryDirectory,
        userID: uid_t = getuid(),
        extraProtectedPaths: [String] = []
    ) {
        self.homeDirectory = homeDirectory
        self.temporaryDirectory = temporaryDirectory
        self.userID = userID
        self.extraProtectedPaths = extraProtectedPaths
    }

    /// Системные префиксы, внутри которых ничего не удаляется ни при каких условиях.
    public static let systemPrefixes: [String] = [
        "/System", "/usr", "/bin", "/sbin", "/Library", "/Applications", "/opt",
        "/private/etc", "/private/var/db", "/private/var/root", "/cores", "/dev", "/Volumes",
    ]

    /// Защищённые подпапки домашней директории (относительно `~`).
    public static let protectedHomeSubpaths: [String] = [
        "Library/Keychains", "Library/Mail", "Library/Messages", "Library/Photos",
        "Library/Mobile Documents", "Library/CloudStorage", "Library/Containers",
        "Library/Group Containers", "Library/Application Support/com.apple.TCC",
        "Library/Application Support/AddressBook", "Library/Calendars", "Library/Safari",
        "Library/Cookies", "Library/Accounts", "Library/Preferences", "Library/IdentityServices",
        "Library/HomeKit", "Library/Biome", "Library/Daemon Containers", "Library/Autosave Information",
        "Pictures/Photos Library.photoslibrary", ".ssh", ".gnupg",
    ]

    public func evaluate(path rawPath: String) -> SafetyVerdict {
        guard rawPath.hasPrefix("/") else { return .denied(reason: "Relative path") }

        // Канонизируем родителя (сам элемент может быть симлинком — тогда удаляется ссылка, а не цель).
        let parent = (rawPath as NSString).deletingLastPathComponent
        let name = (rawPath as NSString).lastPathComponent
        guard let canonicalParent = UserPaths.realPath(parent) else {
            return .denied(reason: "Path does not exist")
        }
        let path = canonicalParent == "/" ? "/" + name : canonicalParent + "/" + name

        let inHome = path.isPath(inside: homeDirectory)
        let inTemp = path.isPath(inside: temporaryDirectory)
        guard inHome || inTemp else {
            return .denied(reason: "Outside your home folder")
        }
        if inHome {
            for prefix in Self.systemPrefixes where path.isPath(inside: prefix) && !homeDirectory.isPath(inside: prefix) {
                return .denied(reason: "System folder")
            }
        }
        if path == homeDirectory || path == temporaryDirectory {
            return .denied(reason: "Top-level folder cannot be removed")
        }
        for relative in Self.protectedHomeSubpaths {
            if path.isPath(inside: (homeDirectory as NSString).appendingPathComponent(relative)) {
                return .denied(reason: "Protected macOS or app data")
            }
        }
        for extra in extraProtectedPaths where path.isPath(inside: extra) {
            return .denied(reason: "Excluded in Settings")
        }
        // lstat: сам элемент, без перехода по символической ссылке.
        var info = stat()
        guard lstat(path, &info) == 0 else { return .denied(reason: "File not found") }

        // Каталоги первого уровня в домашней папке (Documents, Desktop, Downloads …) не удаляются целиком.
        let isDirectory = UInt32(info.st_mode) & 0o170000 == 0o040000
        if canonicalParent == homeDirectory && !name.hasPrefix(".") && isDirectory {
            return .denied(reason: "Standard user folder")
        }
        guard info.st_uid == userID else { return .denied(reason: "Owned by another user") }
        let protectedFlags: UInt32 = 0x0008_0000 | 0x0002_0000 | 0x0000_0002 // SF_RESTRICTED | SF_IMMUTABLE | UF_IMMUTABLE
        guard info.st_flags & protectedFlags == 0 else {
            return .denied(reason: "Protected by System Integrity Protection")
        }
        return .allowed
    }
}
