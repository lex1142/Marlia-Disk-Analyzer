import CacheManager
import DiskCore
import FileAnalyzer
import PermissionManager
import StorageManager
import SwiftUI

struct OverviewView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if model.fullDiskAccess == .denied {
                    FullDiskAccessBanner()
                }
                if let snapshot = model.snapshot {
                    ScanSummaryCard(snapshot: snapshot)
                }
                volumesSection
                if !model.recentScans.isEmpty {
                    recentScansSection
                }
            }
            .padding(20)
            .frame(maxWidth: 1100)
            .frame(maxWidth: .infinity)
        }
        .onAppear { model.refreshEnvironment() }
        .task {
            // Пока открыт Overview, свободное место обновляется само (например, во время сканирования
            // или после очистки Корзины в Finder).
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                model.refreshVolumes()
            }
        }
    }

    private var volumesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Volumes").font(.title3.weight(.semibold))
                Spacer()
                Button("Refresh", systemImage: "arrow.clockwise") { model.refreshEnvironment() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 340), spacing: 16)], spacing: 16) {
                ForEach(model.volumes) { volume in
                    VolumeCard(volume: volume, snapshots: model.snapshots[volume.id] ?? [])
                }
                Button {
                    model.chooseFolderAndScan()
                } label: {
                    VStack(spacing: 10) {
                        Image(systemName: "folder.badge.plus").font(.system(size: 30, weight: .light))
                        Text("Scan a Folder…").font(.headline)
                        Text("Analyze any folder").font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 150)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .card()
                .disabled(model.status.isActive)
            }
        }
    }

    private var recentScansSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Saved Results").font(.title3.weight(.semibold))
            VStack(spacing: 0) {
                ForEach(model.recentScans) { info in
                    HStack {
                        Image(systemName: "clock.arrow.circlepath").foregroundStyle(.secondary)
                        VStack(alignment: .leading) {
                            Text(info.rootPath).lineLimit(1).truncationMode(.middle)
                            Text(info.savedAt.formatted(.relative(presentation: .named)))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Open") { model.openCachedScan(info) }
                            .disabled(model.status.isActive)
                    }
                    .padding(.vertical, 8)
                    if info.id != model.recentScans.last?.id { Divider() }
                }
            }
            .card()
        }
    }
}

private struct FullDiskAccessBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 28))
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 6) {
                Text("Full Disk Access Is Off").font(.headline)
                Text("macOS hides some folders from the app: Mail, Messages, Safari, the Trash and other apps' containers. Without Full Disk Access their size shows up as Hidden / System instead of on the disk map.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Open Privacy Settings") { model.openFullDiskAccessSettings() }
                        .buttonStyle(.borderedProminent)
                    Button("Check Again") { model.refreshEnvironment() }
                }
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}

private struct VolumeCard: View {
    @Environment(AppModel.self) private var model
    let volume: VolumeInfo
    let snapshots: [APFSSnapshot]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: volume.symbolName)
                    .font(.system(size: 28))
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(volume.name).font(.headline)
                    Text([volume.format, volume.isBootVolume ? "Startup disk" : nil, volume.isReadOnly ? "Read-only" : nil]
                        .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    model.scan(volume: volume)
                } label: {
                    Label("Scan", systemImage: "magnifyingglass")
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.status.isActive)
            }

            CapacityBar(segments: [
                .init(id: "used", title: "Used", bytes: volume.usedCapacity &- min(volume.purgeableCapacity, volume.usedCapacity), color: .accentColor),
                .init(id: "purgeable", title: "Purgeable", bytes: volume.purgeableCapacity, color: .teal),
                .init(id: "free", title: "Free", bytes: volume.availableCapacity, color: Color.secondary.opacity(0.25)),
            ], total: volume.totalCapacity)

            HStack {
                Text("\(ByteFormat.string(volume.availableCapacity)) free of \(ByteFormat.string(volume.totalCapacity))")
                    .font(.callout)
                Spacer()
                if !snapshots.isEmpty {
                    Label("\(snapshots.count) APFS snapshots", systemImage: "camera.aperture")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .help("Local Time Machine snapshots use space that is not visible as files. macOS removes them automatically when space runs low.")
                }
            }
        }
        .card()
    }
}

/// Сводка последнего сканирования и «невидимое» место на томе.
private struct ScanSummaryCard: View {
    @Environment(AppModel.self) private var model
    let snapshot: ScanSnapshot
    @ViewState private var showIssues = false

    var body: some View {
        let tree = snapshot.tree
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(tree.rootPath).font(.title3.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    Text(subtitle(tree)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Open Disk Map") { model.selection = .diskMap }
                    .buttonStyle(.borderedProminent)
            }

            CapacityBar(segments: categorySegments, total: barTotal)

            Grid(alignment: .leading, horizontalSpacing: 28, verticalSpacing: 6) {
                GridRow {
                    metric("Space used by files", ByteFormat.string(tree.root.allocatedSize))
                        .help("Sum of the space each file occupies on disk (APFS blocks), after compression and sparse-file savings. This is what the Disk Map and Categories show.")
                    metric("Logical size", ByteFormat.string(tree.root.logicalSize))
                        .help("Sum of file lengths as apps see them. It can exceed the disk size: compressed system files, sparse disk images (VMs, emulators, Docker) and cloud-only iCloud/OneDrive files report their full length but occupy little or no space.")
                    metric("Files", tree.root.fileCount.formatted())
                    metric("Folders", tree.directoryCount.formatted())
                }
                if let volume = matchingVolume {
                    GridRow {
                        metric("Volume used", ByteFormat.string(volume.usedCapacity))
                            .help("Used space reported by macOS for the whole APFS container.")
                        let scanned = tree.root.allocatedSize
                        if volume.usedCapacity >= scanned {
                            metric("Hidden / System", ByteFormat.string(volume.usedCapacity - scanned))
                                .help("Used space that is not visible as files: local APFS snapshots, folders without access, file system metadata.")
                        } else {
                            metric("Shared by APFS clones", ByteFormat.string(scanned - volume.usedCapacity))
                                .help("Files add up to more than the volume uses. APFS clones (Finder copies, Photos, Xcode simulators, app bundles) share the same blocks on disk, but each copy reports its full size. The difference shows roughly how much space is shared.")
                        }
                        metric("No access", "\(tree.totalIssueCount.formatted()) folders")
                        Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                    }
                }
            }

            if tree.totalIssueCount > 0 {
                DisclosureGroup("Folders without access (\(tree.totalIssueCount.formatted()))", isExpanded: $showIssues) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(tree.issues.prefix(100)) { issue in
                            HStack {
                                Text(issue.path).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text(issue.localizedDescription).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if tree.issues.isEmpty {
                            Text("Details are not available for saved results.").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.top, 6)
                }
                .font(.callout)
            }
        }
        .card()
    }

    private func subtitle(_ tree: FileTree) -> String {
        var parts = ["Scanned \(tree.scannedAt.formatted(date: .abbreviated, time: .shortened))"]
        if tree.duration > 0 { parts.append("in \(Duration.seconds(tree.duration).formatted(.units(allowed: [.minutes, .seconds], width: .abbreviated)))") }
        if snapshot.isFromCache { parts.append("saved result") }
        if !tree.isComplete { parts.append("incomplete") }
        return parts.joined(separator: " · ")
    }

    /// Актуальные данные тома, если сканировался весь том (берутся из model.volumes — они обновляются).
    private var matchingVolume: VolumeInfo? {
        guard let scanned = snapshot.volume, snapshot.tree.rootPath == scanned.url.path else { return nil }
        return model.volumes.first { $0.id == scanned.id } ?? scanned
    }

    private var hiddenSpace: UInt64? {
        guard let volume = matchingVolume else { return nil }
        let used = volume.usedCapacity
        let scanned = snapshot.tree.root.allocatedSize
        return used > scanned ? used - scanned : 0
    }

    private var barTotal: UInt64 {
        matchingVolume?.totalCapacity ?? snapshot.tree.root.allocatedSize
    }

    private var categorySegments: [CapacityBar.Segment] {
        var segments = snapshot.categories.map {
            CapacityBar.Segment(id: $0.category.title, title: $0.category.title, bytes: $0.allocatedBytes, color: $0.category.color)
        }
        if let hiddenSpace, hiddenSpace > 0 {
            segments.append(.init(id: "hidden", title: "Hidden / System", bytes: hiddenSpace, color: .gray))
        }
        return segments
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.body.monospacedDigit().weight(.medium))
        }
    }
}
