import AppKit
import CacheManager
import CleanupManager
import DiskCore
import FileAnalyzer
import Observation
import PermissionManager
import StorageManager
import SwiftUI

enum SidebarSection: String, CaseIterable, Identifiable, Hashable {
    case overview, diskMap, largeFiles, categories, duplicates, cleanup, settings
    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: "Overview"
        case .diskMap: "Disk Map"
        case .largeFiles: "Large Files"
        case .categories: "Categories"
        case .duplicates: "Duplicates"
        case .cleanup: "Cleanup"
        case .settings: "Settings"
        }
    }

    var symbolName: String {
        switch self {
        case .overview: "gauge.with.dots.needle.33percent"
        case .diskMap: "chart.pie"
        case .largeFiles: "doc.badge.ellipsis"
        case .categories: "square.stack.3d.up"
        case .duplicates: "doc.on.doc"
        case .cleanup: "sparkles"
        case .settings: "gearshape"
        }
    }

    /// Раздел требует готового результата сканирования.
    var needsScan: Bool {
        switch self {
        case .diskMap, .largeFiles, .categories, .duplicates: true
        case .overview, .cleanup, .settings: false
        }
    }
}

enum ScanStatus: Equatable {
    case idle
    case scanning
    case paused
    case finalizing
    case completed
    case failed(String)

    var isActive: Bool {
        switch self {
        case .scanning, .paused, .finalizing: true
        default: false
        }
    }
}

/// Результат анализа, готовый к показу.
struct ScanSnapshot {
    let tree: FileTree
    let index: FileIndex
    let categories: [CategoryStat]
    let volume: VolumeInfo?
    let isFromCache: Bool
}

/// Корневая модель приложения. Живёт на главном акторе; вся тяжёлая работа —
/// в фоновых задачах, на главный поток возвращаются только готовые результаты.
@MainActor
@Observable
final class AppModel {
    let dependencies: AppDependencies
    let duplicates: DuplicatesModel
    let cleanup: CleanupModel

    var selection: SidebarSection = .overview
    var volumes: [VolumeInfo] = []
    var snapshots: [String: [APFSSnapshot]] = [:]
    var fullDiskAccess: FullDiskAccessStatus = .unknown
    var recentScans: [CachedScanInfo] = []

    var status: ScanStatus = .idle
    var progress = ScanProgress()
    var scanTarget: URL?
    private(set) var snapshot: ScanSnapshot?

    // Навигация по карте диска.
    var mapFocus: FileNode?
    var inspectedNode: FileNode?
    /// Категория, выбранная в разделе Categories, — применяется как фильтр в Large Files.
    var largeFilesCategory: FileCategory?

    // Подтверждение удаления, общее для всех разделов.
    var pendingDeletion: [CleanupCandidate] = []
    var isReviewingDeletion = false
    var lastReport: CleanupReport?
    var errorMessage: String?

    @ObservationIgnored private var scanHandle: (any ScanControlling)?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var scanVolume: VolumeInfo?
    /// Удалённые поддеревья удерживаются до следующего сканирования (см. `FileNode.detachFromParent`).
    @ObservationIgnored private var retiredNodes: [FileNode] = []

    init(dependencies: AppDependencies = .live()) {
        Preferences.registerDefaults()
        self.dependencies = dependencies
        duplicates = DuplicatesModel(finder: dependencies.duplicates)
        cleanup = CleanupModel(scanner: dependencies.cleanupScanner)
        refreshEnvironment()
    }

    var tree: FileTree? { snapshot?.tree }

    // MARK: Environment

    /// Перечитывает ёмкость томов. Вызывается при старте и завершении сканирования,
    /// после удаления файлов и периодически, пока открыт Overview.
    func refreshVolumes() {
        let fresh = dependencies.volumes.mountedVolumes()
        if fresh != volumes { volumes = fresh }
    }

    func refreshEnvironment() {
        refreshVolumes()
        fullDiskAccess = dependencies.permissions.fullDiskAccessStatus()
        recentScans = dependencies.cache.entries()
        let volumes = self.volumes
        let provider = dependencies.volumes
        Task {
            var result: [String: [APFSSnapshot]] = [:]
            for volume in volumes where volume.isLocal && !volume.isReadOnly {
                result[volume.id] = await provider.localSnapshots(for: volume)
            }
            snapshots = result
        }
    }

    func openFullDiskAccessSettings() {
        dependencies.permissions.openFullDiskAccessSettings()
    }

    // MARK: Scanning

    func scan(volume: VolumeInfo) {
        startScan(url: volume.recommendedScanURL, volume: volume)
    }

    func chooseFolderAndScan() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Scan"
        panel.message = "Choose a folder or disk to analyze"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? dependencies.bookmarks.save(url)
        let volume = volumes.first { url.path.isPath(inside: $0.url.path) && $0.url.path != "/" }
            ?? volumes.first { $0.isBootVolume }
        startScan(url: url, volume: url.path == volume?.url.path ? volume : nil)
    }

    func startScan(url: URL, volume: VolumeInfo?) {
        cancelScan()
        let prefs = Preferences.current
        let request = ScanRequest(
            root: url,
            stayOnVolume: prefs.stayOnVolume,
            workerCount: prefs.workerCount > 0 ? prefs.workerCount : nil,
            smallFileGroupingThreshold: UInt64(prefs.smallFileThresholdKB) * 1024
        )
        do {
            let handle = try dependencies.scanner.startScan(request, expectedBytes: volume?.usedCapacity)
            scanHandle = handle
            scanTarget = url
            scanVolume = volume
            status = .scanning
            progress = ScanProgress()
            refreshVolumes()
            startPolling(handle)
            Task {
                let tree = try? await handle.result()
                guard self.scanHandle === handle else { return }
                if let tree { await self.didFinishScan(tree) } else { self.status = .failed("The scan failed") }
            }
        } catch {
            status = .failed(error.localizedDescription)
            errorMessage = error.localizedDescription
        }
    }

    /// UI опрашивает счётчики сканера 8 раз в секунду, а не получает событие на каждый файл:
    /// интерфейс не перерисовывается сотни тысяч раз.
    private func startPolling(_ handle: any ScanControlling) {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                let snapshot = handle.progress()
                guard let self else { return }
                if self.progress != snapshot { self.progress = snapshot }
                switch snapshot.phase {
                case .paused: self.status = .paused
                case .finalizing: self.status = .finalizing
                case .running: if self.status == .paused { self.status = .scanning }
                default: break
                }
                try? await Task.sleep(for: .milliseconds(125))
            }
        }
    }

    func pauseScan() {
        scanHandle?.pause()
        status = .paused
    }

    func resumeScan() {
        scanHandle?.resume()
        status = .scanning
    }

    /// Отмена: сканер останавливается и возвращает частичное дерево, которое тоже показывается.
    func cancelScan() {
        guard status.isActive else { return }
        scanHandle?.cancel()
    }

    private func didFinishScan(_ tree: FileTree) async {
        pollTask?.cancel()
        progress = scanHandle?.progress() ?? progress
        status = .finalizing
        // Свободное место на томе могло измениться за время сканирования.
        refreshVolumes()
        let volume = scanVolume.flatMap { scanned in volumes.first { $0.id == scanned.id } } ?? scanVolume
        let analysis = await Task.detached(priority: .userInitiated) {
            (FileIndex(tree: tree), TreeAnalyzer.categoryBreakdown(of: tree))
        }.value
        apply(ScanSnapshot(tree: tree, index: analysis.0, categories: analysis.1, volume: volume, isFromCache: false))
        status = tree.isComplete ? .completed : .failed("Scan stopped — showing partial results")
        scanHandle = nil

        if Preferences.current.useCache && tree.isComplete {
            let cache = dependencies.cache
            Task.detached(priority: .background) { try? cache.save(tree) }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(3))
                self.recentScans = self.dependencies.cache.entries()
            }
        }
    }

    func openCachedScan(_ info: CachedScanInfo) {
        let cache = dependencies.cache
        let path = info.rootPath
        status = .finalizing
        Task {
            let loaded = await Task.detached(priority: .userInitiated) { () -> (FileTree, FileIndex, [CategoryStat])? in
                guard let tree = try? cache.load(rootPath: path) else { return nil }
                return (tree, FileIndex(tree: tree), TreeAnalyzer.categoryBreakdown(of: tree))
            }.value
            guard let loaded else {
                status = .failed("Could not read the saved result")
                return
            }
            refreshVolumes()
            let volume = volumes.first { $0.url.path == path }
            apply(ScanSnapshot(tree: loaded.0, index: loaded.1, categories: loaded.2, volume: volume, isFromCache: true))
            scanTarget = URL(fileURLWithPath: path)
            status = .completed
        }
    }

    private func apply(_ newSnapshot: ScanSnapshot) {
        retiredNodes.removeAll()
        snapshot = newSnapshot
        mapFocus = newSnapshot.tree.root
        inspectedNode = nil
        duplicates.reset()
        // Если анализ очистки уже был, пересчитываем его по новому сканированию,
        // а не сбрасываем раздел в пустое состояние.
        if cleanup.hasResult || cleanup.isScanning {
            analyzeCleanup()
        } else {
            cleanup.reset()
        }
    }

    /// Запускает поиск кандидатов на очистку по текущему сканированию и результатам поиска дубликатов.
    func analyzeCleanup() {
        cleanup.scan(
            index: snapshot?.index,
            duplicates: duplicates.cleanupSources,
            options: Preferences.current.cleanupOptions
        )
    }

    func rescan() {
        guard let target = scanTarget ?? tree.map({ URL(fileURLWithPath: $0.rootPath) }) else { return }
        startScan(url: target, volume: snapshot?.volume ?? volumes.first { $0.url == target })
    }

    // MARK: Finder

    func revealInFinder(_ paths: [String]) {
        let urls = paths.map { URL(fileURLWithPath: $0) }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    func open(_ path: String) {
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    func copyPaths(_ paths: [String]) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(paths.joined(separator: "\n"), forType: .string)
    }

    // MARK: Deletion

    /// Отправляет выбранные узлы на экран подтверждения. Никаких удалений без него.
    func requestTrash(nodes: [FileNode]) {
        let candidates = nodes.filter { $0.kind != .aggregate }.map { node in
            CleanupCandidate(
                url: node.url,
                category: .manualSelection,
                allocatedSize: node.allocatedSize,
                modified: node.isDirectory ? nil : node.modified,
                isDirectory: node.isDirectory,
                reason: "Selected manually"
            )
        }
        requestDeletion(candidates)
    }

    func requestDeletion(_ candidates: [CleanupCandidate]) {
        guard !candidates.isEmpty else { return }
        pendingDeletion = candidates
        isReviewingDeletion = true
    }

    func performDeletion(_ candidates: [CleanupCandidate], confirmation: CleanupConfirmation) {
        let service = dependencies.cleanupService
        isReviewingDeletion = false
        Task {
            do {
                let report = try await Task.detached(priority: .userInitiated) {
                    try await service.perform(candidates, confirmation: confirmation)
                }.value
                lastReport = report
                applyRemoval(of: report.trashed + report.deletedPermanently)
                duplicates.removeFiles(Set(report.trashed))
                cleanup.removeCandidates(Set(report.trashed + report.deletedPermanently))
            } catch {
                errorMessage = error.localizedDescription
            }
            pendingDeletion = []
        }
    }

    /// Обновляет дерево и индекс после удаления, не пересканируя диск.
    private func applyRemoval(of paths: [String]) {
        guard let current = snapshot, !paths.isEmpty else { return }
        let root = current.tree.root
        for path in paths {
            if let node = root.descendant(atPath: path), node !== root {
                retiredNodes.append(node.detachFromParent())
            }
        }
        if let focus = mapFocus, !focus.isAttached(to: root) { mapFocus = root }
        if let inspected = inspectedNode, !inspected.isAttached(to: root) { inspectedNode = nil }

        let tree = current.tree
        Task {
            let analysis = await Task.detached(priority: .userInitiated) {
                (FileIndex(tree: tree), TreeAnalyzer.categoryBreakdown(of: tree))
            }.value
            snapshot = ScanSnapshot(
                tree: tree, index: analysis.0, categories: analysis.1,
                volume: current.volume, isFromCache: current.isFromCache
            )
            refreshVolumes()
        }
    }
}
