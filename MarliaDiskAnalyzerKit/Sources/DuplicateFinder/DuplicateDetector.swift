import Darwin
import DiskCore
import Foundation

/// Файл-кандидат для поиска дубликатов.
public struct DuplicateCandidate: Sendable, Hashable {
    public let path: String
    public let size: UInt64
    public let modified: Date?

    public init(path: String, size: UInt64, modified: Date? = nil) {
        self.path = path
        self.size = size
        self.modified = modified
    }
}

/// Группа файлов с идентичным содержимым.
public struct DuplicateGroup: Sendable, Identifiable, Hashable {
    public let id: String          // hex SHA-256
    public let size: UInt64
    public let files: [DuplicateCandidate]

    public init(id: String, size: UInt64, files: [DuplicateCandidate]) {
        self.id = id
        self.size = size
        self.files = files
    }

    /// Место, которое освободится, если оставить одну копию.
    public var reclaimableBytes: UInt64 { size &* UInt64(max(files.count - 1, 0)) }
}

public struct DuplicateSearchOptions: Sendable, Equatable {
    public var minimumSize: UInt64
    /// Финальная побайтовая проверка после совпадения SHA-256.
    public var verifyByteByByte: Bool
    /// Сколько файлов хешировать одновременно. SSD выигрывает от 4–8, HDD — от 1–2.
    public var concurrency: Int

    public init(minimumSize: UInt64 = 1_048_576, verifyByteByByte: Bool = false, concurrency: Int = 4) {
        self.minimumSize = minimumSize
        self.verifyByteByByte = verifyByteByByte
        self.concurrency = concurrency
    }
}

public struct DuplicateProgress: Sendable, Equatable {
    public enum Stage: Sendable, Equatable { case grouping, partialHashing, fullHashing, verifying, done }
    public var stage: Stage
    public var processedFiles: Int
    public var totalFiles: Int
    public var processedBytes: UInt64

    public init(stage: Stage, processedFiles: Int, totalFiles: Int, processedBytes: UInt64) {
        self.stage = stage
        self.processedFiles = processedFiles
        self.totalFiles = totalFiles
        self.processedBytes = processedBytes
    }
}

public protocol DuplicateFinding: Sendable {
    func findDuplicates(
        in candidates: [DuplicateCandidate],
        options: DuplicateSearchOptions,
        progress: @escaping @Sendable (DuplicateProgress) -> Void
    ) async throws -> [DuplicateGroup]
}

/// Поиск дубликатов по содержимому.
///
/// Алгоритм (имена файлов не учитываются вообще):
/// 1. Группировка по точному логическому размеру; одиночки отбрасываются.
/// 2. Повторный `lstat`: размер должен совпадать с результатом сканирования; файлы с одним
///    и тем же inode (жёсткие ссылки) схлопываются — это не дубликаты, а один файл.
/// 3. Частичный SHA-256 (первые и последние 16 КБ) — дешёвое отсечение.
/// 4. Полный потоковый SHA-256.
/// 5. Опционально — побайтовое сравнение с первой копией группы.
public struct DuplicateDetector: DuplicateFinding {
    private let hasher: any FileHashing

    public init(hasher: any FileHashing = SHA256FileHasher()) {
        self.hasher = hasher
    }

    public func findDuplicates(
        in candidates: [DuplicateCandidate],
        options: DuplicateSearchOptions = .init(),
        progress: @escaping @Sendable (DuplicateProgress) -> Void = { _ in }
    ) async throws -> [DuplicateGroup] {
        progress(.init(stage: .grouping, processedFiles: 0, totalFiles: candidates.count, processedBytes: 0))

        // 1–2. Группировка по размеру + дедупликация inode.
        var bySize: [UInt64: [DuplicateCandidate]] = [:]
        for candidate in candidates where candidate.size >= max(options.minimumSize, 1) {
            bySize[candidate.size, default: []].append(candidate)
        }
        var sizeGroups: [[DuplicateCandidate]] = []
        for (size, group) in bySize where group.count > 1 {
            try Task.checkCancellation()
            var seenInodes = Set<String>()
            let verified = group.filter { candidate in
                var info = stat()
                guard lstat(candidate.path, &info) == 0,
                      UInt32(info.st_mode) & 0o170000 == 0o100000,
                      UInt64(info.st_size) == size else { return false }
                return seenInodes.insert("\(info.st_dev):\(info.st_ino)").inserted
            }
            if verified.count > 1 { sizeGroups.append(verified) }
        }

        // 3. Частичный хеш.
        let partialTotal = sizeGroups.reduce(0) { $0 + $1.count }
        let afterPartial = try await refine(
            groups: sizeGroups,
            stage: .partialHashing,
            total: partialTotal,
            concurrency: options.concurrency,
            progress: progress
        ) { candidate in try hasher.partialHash(path: candidate.path, size: candidate.size) }

        // 4. Полный хеш.
        let fullTotal = afterPartial.reduce(0) { $0 + $1.files.count }
        let afterFull = try await refine(
            groups: afterPartial.map(\.files),
            stage: .fullHashing,
            total: fullTotal,
            concurrency: options.concurrency,
            progress: progress
        ) { candidate in try hasher.fullHash(path: candidate.path) }

        // 5. Побайтовая проверка.
        var result: [DuplicateGroup] = []
        for group in afterFull {
            try Task.checkCancellation()
            if options.verifyByteByByte {
                progress(.init(stage: .verifying, processedFiles: result.count, totalFiles: afterFull.count, processedBytes: 0))
                guard let reference = group.files.first else { continue }
                var confirmed = [reference]
                for other in group.files.dropFirst() where (try? hasher.contentsEqual(reference.path, other.path)) == true {
                    confirmed.append(other)
                }
                if confirmed.count > 1 {
                    result.append(DuplicateGroup(id: group.id, size: group.size, files: confirmed))
                }
            } else {
                result.append(group)
            }
        }

        progress(.init(stage: .done, processedFiles: fullTotal, totalFiles: fullTotal, processedBytes: 0))
        return result.sorted { $0.reclaimableBytes > $1.reclaimableBytes }
    }

    /// Разбивает каждую группу на подгруппы по значению `key`, отбрасывая одиночек.
    private func refine(
        groups: [[DuplicateCandidate]],
        stage: DuplicateProgress.Stage,
        total: Int,
        concurrency: Int,
        progress: @escaping @Sendable (DuplicateProgress) -> Void,
        key: @escaping @Sendable (DuplicateCandidate) throws -> Data
    ) async throws -> [DuplicateGroup] {
        let flat = groups.flatMap { $0 }
        var hashes: [DuplicateCandidate: Data] = [:]
        var processed = 0
        var processedBytes: UInt64 = 0

        // Ошибки чтения (нет доступа, файл удалён) не прерывают поиск — файл просто пропускается.
        let work: @Sendable (DuplicateCandidate) throws -> (DuplicateCandidate, Data?) = { candidate in
            try Task.checkCancellation()
            return (candidate, try? key(candidate))
        }

        try await withThrowingTaskGroup(of: (DuplicateCandidate, Data?).self) { group in
            var iterator = flat.makeIterator()
            // Скользящее окно: одновременно не больше `concurrency` открытых файлов.
            for _ in 0..<max(1, concurrency) {
                guard let candidate = iterator.next() else { break }
                group.addTask { try work(candidate) }
            }
            while let pair = try await group.next() {
                let (candidate, digest) = pair
                processed += 1
                processedBytes &+= candidate.size
                if let digest { hashes[candidate] = digest }
                if processed % 16 == 0 || processed == total {
                    progress(.init(stage: stage, processedFiles: processed, totalFiles: total, processedBytes: processedBytes))
                }
                if let next = iterator.next() {
                    group.addTask { try work(next) }
                }
            }
        }

        var refined: [DuplicateGroup] = []
        for sizeGroup in groups {
            var byHash: [Data: [DuplicateCandidate]] = [:]
            for candidate in sizeGroup {
                if let digest = hashes[candidate] { byHash[digest, default: []].append(candidate) }
            }
            for (digest, files) in byHash where files.count > 1 {
                refined.append(DuplicateGroup(
                    id: digest.map { String(format: "%02x", $0) }.joined(),
                    size: files[0].size,
                    files: files.sorted { $0.path < $1.path }
                ))
            }
        }
        return refined
    }
}

public extension DuplicateCandidate {
    /// Кандидаты из дерева сканирования: обычные файлы не меньше `minimumSize`,
    /// без повторных жёстких ссылок.
    static func candidates(from tree: FileTree, minimumSize: UInt64) -> [DuplicateCandidate] {
        var result: [DuplicateCandidate] = []
        tree.forEachNode { node in
            guard node.kind == .file,
                  node.logicalSize >= minimumSize,
                  !node.flags.contains(.hardLinkRepeat),
                  !node.flags.contains(.inaccessible) else { return }
            result.append(DuplicateCandidate(path: node.path, size: node.logicalSize, modified: node.modified))
        }
        return result
    }
}
