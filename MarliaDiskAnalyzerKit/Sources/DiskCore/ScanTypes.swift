import Foundation

/// Параметры сканирования.
public struct ScanRequest: Sendable, Hashable {
    public var root: URL
    /// Не переходить на другие тома (точки монтирования, сетевые диски, firmlink-ы на другой том).
    public var stayOnVolume: Bool
    /// Количество рабочих потоков. `nil` — автоматически (по числу ядер, но не больше 8).
    public var workerCount: Int?
    /// Файлы меньше этого размера (в байтах занятого места) группируются в один
    /// синтетический узел на категорию внутри папки. 0 — выключено.
    /// Экономит память на дисках с десятками миллионов мелких файлов.
    public var smallFileGroupingThreshold: UInt64
    /// Абсолютные пути, которые не нужно обходить.
    public var excludedPaths: Set<String>
    /// Сколько проблем доступа хранить подробно.
    public var maxRecordedIssues: Int

    public init(
        root: URL,
        stayOnVolume: Bool = true,
        workerCount: Int? = nil,
        smallFileGroupingThreshold: UInt64 = 0,
        excludedPaths: Set<String> = [],
        maxRecordedIssues: Int = 500
    ) {
        self.root = root
        self.stayOnVolume = stayOnVolume
        self.workerCount = workerCount
        self.smallFileGroupingThreshold = smallFileGroupingThreshold
        self.excludedPaths = excludedPaths
        self.maxRecordedIssues = maxRecordedIssues
    }
}

/// Состояние сканирования.
public enum ScanPhase: Sendable, Equatable {
    case running
    case paused
    case finalizing
    case finished
    case cancelled
}

/// Снимок прогресса. Обновляется рабочими потоками пакетно, читается UI по таймеру.
public struct ScanProgress: Sendable, Equatable {
    public var phase: ScanPhase
    public var filesScanned: Int
    public var directoriesScanned: Int
    public var allocatedBytes: UInt64
    public var issueCount: Int
    public var currentPath: String
    public var elapsed: TimeInterval
    /// Оценка доли выполненной работы 0…1, если известен занятый объём тома.
    public var estimatedFraction: Double?

    public init(
        phase: ScanPhase = .running,
        filesScanned: Int = 0,
        directoriesScanned: Int = 0,
        allocatedBytes: UInt64 = 0,
        issueCount: Int = 0,
        currentPath: String = "",
        elapsed: TimeInterval = 0,
        estimatedFraction: Double? = nil
    ) {
        self.phase = phase
        self.filesScanned = filesScanned
        self.directoriesScanned = directoriesScanned
        self.allocatedBytes = allocatedBytes
        self.issueCount = issueCount
        self.currentPath = currentPath
        self.elapsed = elapsed
        self.estimatedFraction = estimatedFraction
    }
}

public enum ScanError: Error, Sendable, Equatable, LocalizedError {
    case rootNotFound(String)
    case rootNotDirectory(String)
    case rootNotReadable(String, errno: Int32)

    public var errorDescription: String? {
        switch self {
        case .rootNotFound(let path): "Folder not found: \(path)"
        case .rootNotDirectory(let path): "Not a folder: \(path)"
        case .rootNotReadable(let path, let code): "Cannot read \(path): \(String(cString: strerror(code)))"
        }
    }
}

/// Управление запущенным сканированием.
public protocol ScanControlling: AnyObject, Sendable {
    func progress() -> ScanProgress
    func pause()
    func resume()
    func cancel()
    /// Дожидается завершения. После `cancel()` возвращает частичное дерево (`isComplete == false`).
    func result() async throws -> FileTree
}

/// Абстракция сканера для внедрения зависимостей.
public protocol DiskScanning: Sendable {
    func startScan(_ request: ScanRequest, expectedBytes: UInt64?) throws -> any ScanControlling
}
