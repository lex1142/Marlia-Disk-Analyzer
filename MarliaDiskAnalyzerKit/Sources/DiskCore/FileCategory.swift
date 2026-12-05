import Foundation

/// Категория файла для группировки занятого места.
public enum FileCategory: UInt8, CaseIterable, Sendable, Codable, Identifiable {
    case applications = 0
    case documents
    case images
    case videos
    case audio
    case archives
    case developer
    case systemData
    case other

    public var id: UInt8 { rawValue }

    public var title: String {
        switch self {
        case .applications: "Applications"
        case .documents: "Documents"
        case .images: "Images"
        case .videos: "Videos"
        case .audio: "Audio"
        case .archives: "Archives"
        case .developer: "Developer Files"
        case .systemData: "System Data"
        case .other: "Other"
        }
    }

    public var symbolName: String {
        switch self {
        case .applications: "app.badge"
        case .documents: "doc.text"
        case .images: "photo"
        case .videos: "film"
        case .audio: "music.note"
        case .archives: "archivebox"
        case .developer: "hammer"
        case .systemData: "gearshape.2"
        case .other: "questionmark.folder"
        }
    }
}

/// Контекст папки, наследуемый потомками при классификации.
/// Например, всё внутри `.app` — это Applications, внутри `node_modules` — Developer Files.
public enum CategoryContext: UInt8, Sendable {
    case none
    case applications
    case developer
    case systemData

    public var forcedCategory: FileCategory? {
        switch self {
        case .none: nil
        case .applications: .applications
        case .developer: .developer
        case .systemData: .systemData
        }
    }
}

/// Стратегия классификации, внедряемая в сканер (реализация — в модуле FileAnalyzer).
public protocol FileClassifying: Sendable {
    /// Контекст для папки `name` на глубине `depth` (0 — корень сканирования).
    func context(forDirectoryNamed name: String, depth: Int, parent: CategoryContext) -> CategoryContext
    /// Категория файла по имени/расширению с учётом контекста родительской папки.
    func category(forFileNamed name: String, context: CategoryContext) -> FileCategory
}

/// Классификатор-заглушка: всё — Other. Полезен в тестах сканера.
public struct NullClassifier: FileClassifying {
    public init() {}
    public func context(forDirectoryNamed name: String, depth: Int, parent: CategoryContext) -> CategoryContext { parent }
    public func category(forFileNamed name: String, context: CategoryContext) -> FileCategory {
        context.forcedCategory ?? .other
    }
}
