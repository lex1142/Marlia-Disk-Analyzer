import CleanupManager
import DiskCore
import SwiftUI

/// Сцены приложения. Экспортируются из библиотеки, чтобы Xcode-таргет и
/// `swift run MarliaDiskAnalyzer` использовали один и тот же код.
public struct MarliaDiskAnalyzerScenes: Scene {
    @ViewState private var model = AppModel()

    public init() {}

    public var body: some Scene {
        // Одно главное окно: после закрытия его можно вернуть кликом по иконке в Dock
        // (см. MarliaDiskAnalyzerAppDelegate) или через меню Window → Marlia Disk Analyzer.
        Window("Marlia Disk Analyzer", id: MarliaDiskAnalyzerAppDelegate.mainWindowID) {
            RootView()
                .environment(model)
                .frame(minWidth: 960, minHeight: 620)
        }
        .defaultSize(width: 1220, height: 780)
        .windowToolbarStyle(.unified(showsTitle: true))
        .commands {
            CommandGroup(after: .newItem) {
                Button("Scan Folder…") { model.chooseFolderAndScan() }
                    .keyboardShortcut("o")
                Button("Rescan") { model.rescan() }
                    .keyboardShortcut("r")
                    .disabled(model.tree == nil || model.status.isActive)
            }
            CommandGroup(after: .sidebar) {
                ForEach(Array(SidebarSection.allCases.enumerated()), id: \.element) { index, section in
                    Button(section.title) { model.selection = section }
                        .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                }
            }
        }

        Settings {
            SettingsView()
                .environment(model)
                .frame(width: 520)
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @ViewState private var columnVisibility: NavigationSplitViewVisibility = .all

    var body: some View {
        @Bindable var model = model
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 280)
        } detail: {
            DetailView()
                // Узкий минимум у детали: иначе NavigationSplitView сворачивает сайдбар,
                // когда содержимое раздела не помещается рядом с ним.
                .frame(minWidth: 560)
        }
        .navigationSplitViewStyle(.balanced)
        .onChange(of: model.selection) {
            // Переход между разделами никогда не прячет сайдбар.
            if columnVisibility != .all { columnVisibility = .all }
        }
        .onAppear {
            MarliaDiskAnalyzerAppDelegate.reopenMainWindow = { [openWindow] in
                openWindow(id: MarliaDiskAnalyzerAppDelegate.mainWindowID)
            }
        }
        .sheet(isPresented: $model.isReviewingDeletion) {
            DeletionReviewSheet(candidates: model.pendingDeletion)
        }
        .alert(
            "Cleanup Complete",
            isPresented: Binding(get: { model.lastReport != nil }, set: { if !$0 { model.lastReport = nil } }),
            presenting: model.lastReport
        ) { _ in
            Button("OK") {}
            Button("Open Trash") { model.open(UserPaths.homeSubpath(".Trash")) }
        } message: { report in
            Text(reportText(report))
        }
        .alert(
            "Error",
            isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })
        ) {
            Button("OK") {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    private func reportText(_ report: CleanupReport) -> String {
        var lines: [String] = []
        if !report.trashed.isEmpty {
            lines.append("Moved to Trash: \(report.trashed.count) items (\(ByteFormat.string(report.freedBytes))).")
        }
        if !report.deletedPermanently.isEmpty {
            lines.append("Deleted permanently: \(report.deletedPermanently.count) items.")
        }
        if !report.failures.isEmpty {
            lines.append("Skipped: \(report.failures.count) items.")
            lines.append(contentsOf: report.failures.prefix(5).map { "• \(($0.path as NSString).lastPathComponent): \($0.reason)" })
        }
        return lines.joined(separator: "\n")
    }
}

private struct SidebarView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        // Опциональная привязка: пустой выбор в сайдбаре не допускаем.
        let selection = Binding<SidebarSection?>(
            get: { model.selection },
            set: { if let value = $0 { model.selection = value } }
        )
        List(selection: selection) {
            Section("Analyze") {
                ForEach([SidebarSection.overview, .diskMap, .largeFiles, .categories]) { item(for: $0) }
            }
            Section("Free Up Space") {
                ForEach([SidebarSection.duplicates, .cleanup]) { item(for: $0) }
            }
            Section {
                item(for: .settings)
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            if let tree = model.tree {
                VStack(alignment: .leading, spacing: 2) {
                    Text((tree.rootPath as NSString).lastPathComponent.isEmpty ? tree.rootPath : (tree.rootPath as NSString).lastPathComponent)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    Text("\(ByteFormat.string(tree.root.allocatedSize)) · \(tree.root.fileCount.formatted()) files")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
            }
        }
    }

    private func item(for section: SidebarSection) -> some View {
        Label(section.title, systemImage: section.symbolName)
            .badge(badge(for: section))
            .tag(section)
    }

    private func badge(for section: SidebarSection) -> Text? {
        switch section {
        case .duplicates where !model.duplicates.groups.isEmpty:
            Text(ByteFormat.string(model.duplicates.reclaimableBytes))
        case .largeFiles where model.tree != nil:
            nil
        default:
            nil
        }
    }
}

private struct DetailView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            if model.status.isActive {
                ScanProgressBanner()
                    .padding([.horizontal, .top], 16)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .animation(.smooth(duration: 0.3), value: model.status.isActive)
        .navigationTitle(model.selection.title)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Scan Folder…", systemImage: "folder.badge.plus") { model.chooseFolderAndScan() }
                    .help("Choose a folder to analyze (⌘O)")
                Button("Rescan", systemImage: "arrow.clockwise") { model.rescan() }
                    .disabled(model.tree == nil || model.status.isActive)
                    .help("Scan again (⌘R)")
            }
        }
    }

    @ViewBuilder private var content: some View {
        if model.selection.needsScan && model.tree == nil {
            EmptyStateView(
                title: "No Scan Results",
                systemImage: "externaldrive.badge.questionmark",
                message: model.status.isActive
                    ? "Wait for the scan to finish."
                    : "Scan a disk from Overview, or scan any folder.",
                actionTitle: model.status.isActive ? nil : "Open Overview",
                action: { model.selection = .overview }
            )
        } else {
            switch model.selection {
            case .overview: OverviewView()
            case .diskMap: DiskMapView()
            case .largeFiles: LargeFilesView()
            case .categories: CategoriesView()
            case .duplicates: DuplicatesView()
            case .cleanup: CleanupView()
            case .settings: SettingsView().frame(maxWidth: 640)
            }
        }
    }
}
