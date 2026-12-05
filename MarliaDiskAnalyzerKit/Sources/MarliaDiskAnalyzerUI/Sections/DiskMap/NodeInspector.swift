import DiskCore
import FileAnalyzer
import SwiftUI

/// Правая панель карты: подробности выбранного элемента и содержимое текущей папки.
struct NodeInspector: View {
    @Environment(AppModel.self) private var model
    let focus: FileNode

    var body: some View {
        let node = model.inspectedNode ?? focus
        let details = FileDetails(node: node)
        let actions = NodeActions(model: model)

        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // Заголовок
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: node.symbolName)
                        .font(.system(size: 30))
                        .foregroundStyle(node.tint)
                        .frame(width: 40)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(node.parent == nil ? node.name : details.name)
                            .font(.headline)
                            .lineLimit(3)
                            .textSelection(.enabled)
                        Text(details.typeDescription).font(.caption).foregroundStyle(.secondary)
                    }
                }

                badges(for: node)

                // Свойства (раздел 3.2 ТЗ)
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                    row("On disk", ByteFormat.string(details.allocatedSize))
                    row("Logical size", ByteFormat.string(details.logicalSize))
                    if node.isDirectory || node.kind == .aggregate {
                        row("Items", node.fileCount.formatted())
                    }
                    if node !== focus {
                        row("Of folder", ByteFormat.percent(node.allocatedSize, of: focus.allocatedSize))
                    }
                    row("Category", node.category.title)
                    if let created = node.created { row("Created", created.formatted(date: .abbreviated, time: .shortened)) }
                    if let modified = node.modified { row("Modified", modified.formatted(date: .abbreviated, time: .shortened)) }
                    row("Location", details.parentPath)
                }
                .font(.callout)

                // Действия
                if node.kind != .aggregate {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Button("Show in Finder", systemImage: "folder") { model.revealInFinder([node.path]) }
                            Button("Copy Path", systemImage: "doc.on.clipboard") { model.copyPaths([node.path]) }
                                .labelStyle(.iconOnly)
                        }
                        Button("Move to Trash…", systemImage: "trash", role: .destructive) {
                            model.requestTrash(nodes: [node])
                        }
                        .disabled(!actions.canTrash(node))
                    }
                    .controlSize(.regular)
                }

                Divider()

                // Содержимое папки — List ленивый, рендерятся только видимые строки.
                VStack(alignment: .leading, spacing: 8) {
                    Text("Largest in \(focus.parent == nil ? "scan root" : focus.name)")
                        .font(.subheadline.weight(.semibold))
                    ForEach(focus.children.prefix(40)) { child in
                        ChildRow(child: child, parentSize: focus.allocatedSize, isSelected: child === model.inspectedNode)
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) {
                                if child.isDirectory && !child.children.isEmpty {
                                    withAnimation(.spring(duration: 0.45)) { model.mapFocus = child }
                                }
                            }
                            .onTapGesture { model.inspectedNode = child }
                            .contextMenu { actions.menu(for: child) }
                    }
                    if focus.children.count > 40 {
                        Text("and \((focus.children.count - 40).formatted()) more items")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(16)
        }
    }

    @ViewBuilder
    private func badges(for node: FileNode) -> some View {
        let items = Badge.items(for: node)
        if !items.isEmpty {
            FlowBadges(items: items)
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            Text(value)
                .monospacedDigit()
                .lineLimit(3)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
    }
}

private struct Badge: Identifiable {
    let title: String
    let symbol: String
    let color: Color
    var id: String { title }

    static func items(for node: FileNode) -> [Badge] {
        var items: [Badge] = []
        let flags = node.flags
        if flags.contains(.hidden) { items.append(Badge(title: "Hidden", symbol: "eye.slash", color: .secondary)) }
        if flags.contains(.inaccessible) { items.append(Badge(title: "No access", symbol: "lock.fill", color: .orange)) }
        if flags.contains(.restricted) { items.append(Badge(title: "SIP protected", symbol: "lock.shield", color: .red)) }
        if flags.contains(.sparse) { items.append(Badge(title: "Sparse", symbol: "square.dashed", color: .purple)) }
        if flags.contains(.compressed) { items.append(Badge(title: "Compressed", symbol: "arrow.down.right.and.arrow.up.left", color: .teal)) }
        if flags.contains(.hardLinkRepeat) { items.append(Badge(title: "Hard link", symbol: "link", color: .blue)) }
        if flags.contains(.mountPoint) { items.append(Badge(title: "Not scanned", symbol: "externaldrive.badge.minus", color: .secondary)) }
        if flags.contains(.package) { items.append(Badge(title: "Package", symbol: "shippingbox", color: .brown)) }
        return items
    }
}

private struct FlowBadges: View {
    let items: [Badge]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), alignment: .leading)], alignment: .leading, spacing: 6) {
            ForEach(items) { item in
                Label(item.title, systemImage: item.symbol)
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .foregroundStyle(item.color)
                    .background(item.color.opacity(0.12), in: Capsule())
            }
        }
    }
}

private struct ChildRow: View {
    let child: FileNode
    let parentSize: UInt64
    let isSelected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: child.symbolName)
                    .foregroundStyle(child.tint)
                    .frame(width: 16)
                Text(child.name).lineLimit(1).truncationMode(.middle)
                Spacer()
                SizeText(bytes: child.allocatedSize).font(.caption).foregroundStyle(.secondary)
            }
            GeometryReader { proxy in
                Capsule()
                    .fill(child.tint.opacity(0.7))
                    .frame(width: max(2, proxy.size.width * fraction))
            }
            .frame(height: 3)
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 6)
        .background(isSelected ? Color.accentColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 6))
    }

    private var fraction: CGFloat {
        parentSize == 0 ? 0 : CGFloat(Double(child.allocatedSize) / Double(parentSize))
    }
}
