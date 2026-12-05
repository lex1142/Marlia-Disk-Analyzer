import DiskCore
import DiskVisualizer
import FileAnalyzer
import SwiftUI

/// Ключ перестроения раскладки: папка, глубина и её размер (меняется после удаления).
struct MapLayoutKey: Hashable {
    let focus: ObjectIdentifier
    let depth: Int
    let size: UInt64
    let childCount: Int

    init(focus: FileNode, depth: Int) {
        self.focus = focus.id
        self.depth = depth
        self.size = focus.allocatedSize
        self.childCount = focus.children.count
    }
}

struct DiskMapView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(PreferenceKey.mapStyle) private var styleRaw = MapStyle.sunburst.rawValue
    @AppStorage(PreferenceKey.mapDepth) private var depth = 5
    @ViewState private var showInspector = true

    private var style: MapStyle { MapStyle(rawValue: styleRaw) ?? .sunburst }

    var body: some View {
        if let tree = model.tree {
            let focus = model.mapFocus ?? tree.root
            VStack(spacing: 0) {
                BreadcrumbBar(focus: focus)
                Divider()
                ZStack {
                    switch style {
                    case .sunburst:
                        SunburstChart(focus: focus, depth: depth)
                    case .treemap:
                        TreemapChart(focus: focus, depth: min(depth, 4))
                    }
                }
                .padding(style == .sunburst ? 16 : 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .inspector(isPresented: $showInspector) {
                NodeInspector(focus: focus)
                    .inspectorColumnWidth(min: 260, ideal: 300, max: 400)
            }
            .toolbar {
                ToolbarItemGroup {
                    Picker("Style", selection: $styleRaw) {
                        ForEach(MapStyle.allCases) { style in
                            Label(style.title, systemImage: style.symbolName).tag(style.rawValue)
                        }
                    }
                    .pickerStyle(.segmented)
                    .help("Chart style")

                    Menu {
                        Picker("Depth", selection: $depth) {
                            ForEach(2...8, id: \.self) { Text("\($0) levels").tag($0) }
                        }
                        .pickerStyle(.inline)
                    } label: {
                        Label("Depth", systemImage: "circle.grid.cross")
                    }
                    .help("Levels shown")

                    Button("Inspector", systemImage: "sidebar.trailing") { showInspector.toggle() }
                }
            }
        }
    }
}

/// «Хлебные крошки» от корня сканирования до текущей папки.
private struct BreadcrumbBar: View {
    @Environment(AppModel.self) private var model
    let focus: FileNode

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                Button {
                    if let parent = focus.parent { navigate(to: parent) }
                } label: {
                    Image(systemName: "chevron.backward")
                }
                .buttonStyle(.borderless)
                .disabled(focus.parent == nil)
                .keyboardShortcut(.upArrow, modifiers: .command)
                .help("Up one level (⌘↑)")

                ForEach(Array(focus.ancestry.enumerated()), id: \.element.id) { index, node in
                    if index > 0 {
                        Image(systemName: "chevron.compact.right").foregroundStyle(.tertiary)
                    }
                    Button {
                        navigate(to: node)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: index == 0 ? "internaldrive" : "folder.fill")
                                .foregroundStyle(index == 0 ? Color.secondary : Color.accentColor)
                            Text(index == 0 ? displayName(node.name) : node.name)
                                .fontWeight(node === focus ? .semibold : .regular)
                        }
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(node === focus ? .primary : .secondary)
                }
                Spacer(minLength: 12)
                Text("\(ByteFormat.string(focus.allocatedSize)) · \(focus.fileCount.formatted()) files")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
    }

    private func displayName(_ path: String) -> String {
        let last = (path as NSString).lastPathComponent
        return last.isEmpty || last == "/" ? "Macintosh HD" : last
    }

    private func navigate(to node: FileNode) {
        withAnimation(.spring(duration: 0.45, bounce: 0.15)) {
            model.mapFocus = node
            model.inspectedNode = node
        }
    }
}

/// Действия над узлом, общие для диаграмм и инспектора.
struct NodeActions {
    let model: AppModel

    func canTrash(_ node: FileNode) -> Bool {
        node.kind != .aggregate && node.parent != nil && !node.flags.contains(.restricted)
    }

    @ViewBuilder
    func menu(for node: FileNode) -> some View {
        if node.kind != .aggregate {
            Button("Show in Finder", systemImage: "folder") { model.revealInFinder([node.path]) }
            Button("Copy Path", systemImage: "doc.on.clipboard") { model.copyPaths([node.path]) }
            if node.isDirectory {
                Button("Open as Map Root", systemImage: "scope") {
                    withAnimation(.spring(duration: 0.45)) { model.mapFocus = node }
                }
            } else {
                Button("Open", systemImage: "arrow.up.forward.app") { model.open(node.path) }
            }
            Divider()
            Button("Move to Trash…", systemImage: "trash", role: .destructive) {
                model.requestTrash(nodes: [node])
            }
            .disabled(!canTrash(node))
        }
    }
}
