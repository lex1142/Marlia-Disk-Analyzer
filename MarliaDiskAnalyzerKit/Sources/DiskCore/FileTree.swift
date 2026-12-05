import Foundation

/// Проблема, встреченная во время сканирования (нет доступа, ошибка чтения и т. п.).
public struct ScanIssue: Sendable, Hashable, Identifiable {
    public enum Kind: Sendable, Hashable {
        case permissionDenied      // EACCES
        case notPermitted          // EPERM — обычно TCC / Full Disk Access
        case vanished              // файл исчез во время обхода
        case other(errno: Int32)
    }

    public let path: String
    public let kind: Kind
    public var id: String { path }

    public init(path: String, kind: Kind) {
        self.path = path
        self.kind = kind
    }

    public init(path: String, errno code: Int32) {
        self.path = path
        switch code {
        case EACCES: kind = .permissionDenied
        case EPERM: kind = .notPermitted
        case ENOENT: kind = .vanished
        default: kind = .other(errno: code)
        }
    }

    public var localizedDescription: String {
        switch kind {
        case .permissionDenied: "Permission denied"
        case .notPermitted: "Blocked by macOS (requires Full Disk Access)"
        case .vanished: "Removed during the scan"
        case .other(let code): String(cString: strerror(code))
        }
    }
}

/// Результат сканирования: неизменяемое дерево + метаданные.
public final class FileTree: @unchecked Sendable {
    public let root: FileNode
    public let rootPath: String
    public let scannedAt: Date
    public let duration: TimeInterval
    /// `false`, если сканирование было отменено и дерево неполное.
    public let isComplete: Bool
    /// Первые N проблем доступа (полный список может быть огромным).
    public let issues: [ScanIssue]
    public let totalIssueCount: Int
    public let directoryCount: Int

    public init(
        root: FileNode,
        scannedAt: Date = Date(),
        duration: TimeInterval = 0,
        isComplete: Bool = true,
        issues: [ScanIssue] = [],
        totalIssueCount: Int? = nil,
        directoryCount: Int = 0
    ) {
        self.root = root
        self.rootPath = root.name
        self.scannedAt = scannedAt
        self.duration = duration
        self.isComplete = isComplete
        self.issues = issues
        self.totalIssueCount = totalIssueCount ?? issues.count
        self.directoryCount = directoryCount
    }

    /// Обход всех узлов в порядке pre-order без рекурсии.
    public func forEachNode(_ body: (FileNode) throws -> Void) rethrows {
        var stack: [FileNode] = [root]
        while let node = stack.popLast() {
            try body(node)
            if !node.children.isEmpty { stack.append(contentsOf: node.children) }
        }
    }
}
