import DiskCore
import Foundation

/// Классификатор по расширению файла и контексту папки.
///
/// Сознательно не использует `UTType(filenameExtension:)` на горячем пути сканера:
/// словарь расширений на порядок быстрее и не требует обращения к LaunchServices
/// из рабочих потоков. `UTType` используется только для отображения описания типа в UI.
public struct ExtensionClassifier: FileClassifying {
    public init() {}

    public func context(forDirectoryNamed name: String, depth: Int, parent: CategoryContext) -> CategoryContext {
        // Внутри приложения всё считается приложением; внутри dev-папок — dev и т. д.
        if parent != .none { return parent }

        let lowercased = name.lowercased()
        if lowercased.hasSuffix(".app") || lowercased.hasSuffix(".appex") { return .applications }
        if Self.developerDirectories.contains(name) || lowercased.hasSuffix(".xcarchive") { return .developer }
        if Self.systemDirectoryNames.contains(name) { return .systemData }
        // Корневые системные папки распознаём только у вершины дерева, чтобы
        // «Library» в проекте пользователя не стала системной.
        if depth == 1 && Self.rootSystemDirectories.contains(name) { return .systemData }
        return .none
    }

    public func category(forFileNamed name: String, context: CategoryContext) -> FileCategory {
        if let forced = context.forcedCategory { return forced }
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return .other }
        let ext = name[name.index(after: dot)...].lowercased()
        return Self.extensionMap[ext] ?? .other
    }

    // MARK: Tables

    static let developerDirectories: Set<String> = [
        "node_modules", "DerivedData", ".git", ".svn", ".hg", ".build", "Pods", "Carthage",
        ".gradle", ".m2", ".cargo", ".rustup", "target", "__pycache__", ".venv", "venv",
        "CoreSimulator", "Xcode", "iOS DeviceSupport", "watchOS DeviceSupport", ".npm", ".yarn",
        ".pnpm-store", ".cocoapods", "Homebrew", ".swiftpm",
    ]

    static let systemDirectoryNames: Set<String> = ["Caches", "Logs", ".Spotlight-V100", ".fseventsd", ".DocumentRevisions-V100"]

    static let rootSystemDirectories: Set<String> = [
        "System", "Library", "private", "usr", "bin", "sbin", "cores", "dev", "Volumes", "opt",
    ]

    static let extensionMap: [String: FileCategory] = {
        var map: [String: FileCategory] = [:]
        func add(_ category: FileCategory, _ extensions: [String]) {
            for ext in extensions { map[ext] = category }
        }
        add(.documents, [
            "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key", "txt", "rtf",
            "rtfd", "md", "markdown", "odt", "ods", "odp", "csv", "tsv", "epub", "mobi", "djvu", "tex",
            "html", "htm", "xml", "json", "yaml", "yml", "log",
        ])
        add(.images, [
            "jpg", "jpeg", "png", "gif", "heic", "heif", "tif", "tiff", "bmp", "webp", "raw", "cr2",
            "cr3", "nef", "arw", "dng", "orf", "raf", "psd", "ai", "svg", "ico", "icns", "sketch",
            "fig", "xcf", "avif", "jxl",
        ])
        add(.videos, [
            "mp4", "mov", "m4v", "avi", "mkv", "wmv", "flv", "webm", "mpg", "mpeg", "3gp", "mts",
            "m2ts", "vob", "prproj", "braw", "r3d",
        ])
        add(.audio, [
            "mp3", "m4a", "aac", "wav", "aiff", "aif", "flac", "alac", "ogg", "opus", "wma", "mid",
            "midi", "caf", "m4b", "m4p",
        ])
        add(.archives, [
            "zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz", "zst", "lz4", "dmg", "iso", "pkg",
            "mpkg", "cab", "sit", "sitx", "xip", "sparseimage", "ipsw",
        ])
        add(.developer, [
            "swift", "m", "mm", "h", "hpp", "c", "cc", "cpp", "rs", "go", "java", "kt", "kts", "py",
            "rb", "js", "mjs", "cjs", "ts", "tsx", "jsx", "php", "cs", "sh", "zsh", "o", "a", "dylib",
            "so", "class", "jar", "pyc", "dsym", "xcodeproj", "pbxproj", "storyboard", "xib", "nib",
            "car", "wasm", "ipa", "apk", "aab", "pch", "pcm", "swiftmodule", "swiftinterface",
            "swiftdoc", "sqlite-wal", "lock", "vmdk", "vdi", "qcow2", "hprof",
        ])
        add(.applications, ["app", "appex", "prefpane", "saver", "qlgenerator", "mdimporter"])
        add(.systemData, [
            "plist", "db", "sqlite", "sqlite3", "cache", "tmp", "temp", "bak", "dat", "sys", "kext",
            "vm", "swap", "sleepimage", "diag", "ips", "crash", "spin", "tracev3",
        ])
        return map
    }()
}
