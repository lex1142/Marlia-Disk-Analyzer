import CleanupManager
import DiskCore
import DuplicateFinder
import FileAnalyzer
import Observation
import SwiftUI

/// Состояние раздела Duplicates.
@MainActor
@Observable
final class DuplicatesModel {
    enum State: Equatable {
        case idle
        case searching(DuplicateProgress)
        case finished
        case failed(String)
    }

    private let finder: any DuplicateFinding
    var state: State = .idle
    var groups: [DuplicateGroup] = []
    /// Пути, отмеченные для удаления.
    var selection: Set<String> = []
    @ObservationIgnored private var task: Task<Void, Never>?

    init(finder: any DuplicateFinding) {
        self.finder = finder
    }

    var reclaimableBytes: UInt64 { groups.reduce(0) { $0 &+ $1.reclaimableBytes } }

    var selectedBytes: UInt64 {
        groups.reduce(0) { total, group in
            total &+ group.size &* UInt64(group.files.filter { selection.contains($0.path) }.count)
        }
    }

    func reset() {
        task?.cancel()
        task = nil
        state = .idle
        groups = []
        selection = []
    }

    func start(tree: FileTree, options: DuplicateSearchOptions) {
        task?.cancel()
        groups = []
        selection = []
        state = .searching(DuplicateProgress(stage: .grouping, processedFiles: 0, totalFiles: 0, processedBytes: 0))
        let finder = self.finder
        task = Task {
            let candidates = await Task.detached(priority: .utility) {
                DuplicateCandidate.candidates(from: tree, minimumSize: options.minimumSize)
            }.value
            do {
                // Вызов не отсоединён (не detached), чтобы отмена задачи доходила до хеширования.
                // Сам метод nonisolated async и выполняется вне главного потока.
                let result = try await finder.findDuplicates(in: candidates, options: options) { progress in
                    Task { @MainActor [weak self] in
                        guard let self, case .searching = self.state else { return }
                        self.state = .searching(progress)
                    }
                }
                try Task.checkCancellation()
                groups = result
                state = .finished
            } catch is CancellationError {
                state = .idle
            } catch {
                state = .failed(error.localizedDescription)
            }
        }
    }

    func cancel() {
        task?.cancel()
        state = groups.isEmpty ? .idle : .finished
    }

    /// Отмечает все копии, кроме самой старой, в каждой группе.
    func selectAllButOriginal() {
        var newSelection: Set<String> = []
        for group in groups {
            let keep = CleanupScanner.preferredOriginal(in: group.files.map(Self.source))
            for file in group.files where file.path != keep.path { newSelection.insert(file.path) }
        }
        selection = newSelection
    }

    func toggle(_ path: String, in group: DuplicateGroup) {
        if selection.contains(path) {
            selection.remove(path)
        } else {
            // Не даём выбрать все копии группы: хотя бы одна должна остаться.
            let selectedInGroup = group.files.filter { selection.contains($0.path) }.count
            guard selectedInGroup < group.files.count - 1 else { return }
            selection.insert(path)
        }
    }

    func selectedCandidates() -> [CleanupCandidate] {
        groups.flatMap { group in
            group.files.filter { selection.contains($0.path) }.map { file in
                CleanupCandidate(
                    url: URL(fileURLWithPath: file.path),
                    category: .duplicates,
                    allocatedSize: group.size,
                    modified: file.modified,
                    isDirectory: false,
                    reason: "Duplicate (\(group.files.count) copies, SHA-256 \(group.id.prefix(12))…)"
                )
            }
        }
    }

    func removeFiles(_ paths: Set<String>) {
        guard !paths.isEmpty else { return }
        groups = groups.compactMap { group in
            let remaining = group.files.filter { !paths.contains($0.path) }
            return remaining.count > 1 ? DuplicateGroup(id: group.id, size: group.size, files: remaining) : nil
        }
        selection.subtract(paths)
    }

    /// Группы для раздела Cleanup.
    var cleanupSources: [[CleanupSourceFile]] {
        groups.map { $0.files.map(Self.source) }
    }

    private static func source(_ file: DuplicateCandidate) -> CleanupSourceFile {
        CleanupSourceFile(path: file.path, allocatedSize: file.size, modified: file.modified)
    }
}

/// Состояние раздела Cleanup.
@MainActor
@Observable
final class CleanupModel {
    private let scanner: CleanupScanner
    var isScanning = false
    var result = CleanupScanResult()
    var hasResult = false
    /// Когда закончился последний анализ — показывается в заголовке, чтобы повторный анализ был заметен.
    var analyzedAt: Date?
    var selection: Set<String> = []
    @ObservationIgnored private var task: Task<Void, Never>?

    init(scanner: CleanupScanner) {
        self.scanner = scanner
    }

    func reset() {
        task?.cancel()
        isScanning = false
        result = CleanupScanResult()
        hasResult = false
        analyzedAt = nil
        selection = []
    }

    func scan(index: FileIndex?, duplicates: [[CleanupSourceFile]], options: CleanupScanOptions) {
        task?.cancel()
        isScanning = true
        let scanner = self.scanner
        // Снимок данных для фоновой задачи — модели дерева на главном потоке не трогаем.
        let largeFiles: [CleanupSourceFile] = (index?.largest(limit: 2_000, filter: LargeFileFilter(minimumSize: options.largeFileMinimumSize)) ?? [])
            .map { CleanupSourceFile(path: $0.path, allocatedSize: $0.allocatedSize, modified: $0.modified) }
        task = Task {
            let found = await Task.detached(priority: .utility) {
                await scanner.scan(options: options, largeFiles: largeFiles, duplicateGroups: duplicates)
            }.value
            guard !Task.isCancelled else { return }
            // Выбор сохраняется для элементов, которые нашлись снова.
            let foundIDs = Set(found.candidates.values.joined().map(\.id))
            result = found
            hasResult = true
            analyzedAt = Date()
            isScanning = false
            selection.formIntersection(foundIDs)
        }
    }

    func candidates(in category: CleanupCategory) -> [CleanupCandidate] {
        result.candidates[category] ?? []
    }

    var selectedCandidates: [CleanupCandidate] {
        CleanupCategory.scannable.flatMap { candidates(in: $0) }.filter { selection.contains($0.id) }
    }

    var selectedBytes: UInt64 { selectedCandidates.reduce(0) { $0 &+ $1.allocatedSize } }

    func toggleAll(in category: CleanupCategory) {
        let ids = Set(candidates(in: category).map(\.id))
        if ids.isSubset(of: selection) { selection.subtract(ids) } else { selection.formUnion(ids) }
    }

    func removeCandidates(_ paths: Set<String>) {
        guard !paths.isEmpty else { return }
        for category in CleanupCategory.scannable {
            result.candidates[category]?.removeAll { paths.contains($0.id) }
        }
        selection.subtract(paths)
    }
}
