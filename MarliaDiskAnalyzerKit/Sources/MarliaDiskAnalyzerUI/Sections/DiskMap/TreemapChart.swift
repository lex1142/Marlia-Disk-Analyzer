import AppKit
import DiskCore
import DiskVisualizer
import SwiftUI

/// Squarified treemap — альтернатива sunburst для папок с большим числом соизмеримых элементов.
struct TreemapChart: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    let focus: FileNode
    let depth: Int

    @ViewState private var tiles: [TreemapTile] = []
    @ViewState private var revision = 0
    @ViewState private var hovered: TreemapTile?
    @ViewState private var hoverLocation: CGPoint = .zero

    private struct LayoutKey: Hashable {
        let map: MapLayoutKey
        let width: Int
        let height: Int
    }

    var body: some View {
        GeometryReader { proxy in
            let bounds = CGRect(origin: .zero, size: proxy.size)
            ZStack(alignment: .topLeading) {
                TreemapTiles(tiles: tiles, revision: revision, colorScheme: colorScheme)
                    .equatable()
                    .id(MapLayoutKey(focus: focus, depth: depth))
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))

                if let hovered {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(Color.accentColor, lineWidth: 2)
                        .frame(width: hovered.rect.width, height: hovered.rect.height)
                        .offset(x: hovered.rect.minX, y: hovered.rect.minY)
                        .allowsHitTesting(false)

                    SegmentTooltip(node: hovered.node, focus: focus)
                        .fixedSize()
                        .position(
                            x: min(max(hoverLocation.x + 140, 140), proxy.size.width - 140),
                            y: min(hoverLocation.y + 44, proxy.size.height - 30)
                        )
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    hoverLocation = location
                    let tile = tiles.last { $0.rect.contains(location) }
                    if tile?.id != hovered?.id { hovered = tile }
                case .ended:
                    hovered = nil
                }
            }
            .gesture(SpatialTapGesture().onEnded { value in
                guard let tile = tiles.last(where: { $0.rect.contains(value.location) }) else { return }
                if tile.node.isDirectory && !tile.node.children.isEmpty {
                    withAnimation(.spring(duration: 0.4)) {
                        model.mapFocus = tile.node
                        model.inspectedNode = tile.node
                    }
                } else {
                    model.inspectedNode = tile.node
                }
            })
            .contextMenu {
                if let node = hovered?.node { NodeActions(model: model).menu(for: node) }
            }
            .onChange(of: LayoutKey(map: MapLayoutKey(focus: focus, depth: depth), width: Int(bounds.width), height: Int(bounds.height)), initial: true) {
                tiles = TreemapLayout.compute(focus: focus, in: bounds, maxDepth: depth)
                revision &+= 1
                hovered = nil
            }
        }
    }
}

private struct TreemapTiles: View, Equatable {
    let tiles: [TreemapTile]
    let revision: Int
    let colorScheme: ColorScheme

    nonisolated static func == (lhs: TreemapTiles, rhs: TreemapTiles) -> Bool {
        lhs.revision == rhs.revision && lhs.colorScheme == rhs.colorScheme
    }

    var body: some View {
        Canvas { context, _ in
            let border = colorScheme == .dark ? Color.black.opacity(0.4) : Color.white.opacity(0.9)
            for tile in tiles {
                let shape = Path(roundedRect: tile.rect, cornerRadius: min(4, tile.rect.width / 4, tile.rect.height / 4))
                context.fill(shape, with: .color(tile.color.color(for: colorScheme)))
                context.stroke(shape, with: .color(border), lineWidth: 0.75)

                if tile.hasHeader {
                    let header = Text(tile.node.name).font(.system(size: 11, weight: .semibold)).foregroundStyle(.black.opacity(0.75))
                    context.draw(header, in: CGRect(x: tile.rect.minX + 5, y: tile.rect.minY + 1, width: tile.rect.width - 10, height: 15))
                } else if tile.rect.width > 60 && tile.rect.height > 30 {
                    let label = Text("\(tile.node.name)\n\(ByteFormat.string(tile.node.allocatedSize))")
                        .font(.system(size: 10))
                        .foregroundStyle(.black.opacity(0.7))
                    context.draw(label, in: tile.rect.insetBy(dx: 5, dy: 4))
                }
            }
        }
    }
}
