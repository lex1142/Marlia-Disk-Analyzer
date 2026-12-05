import AppKit
import DiskCore
import DiskVisualizer
import SwiftUI

/// Интерактивная кольцевая диаграмма (sunburst).
///
/// * Кольца рисуются одним `Canvas` в отдельном `Equatable`-представлении: при движении мыши
///   перерисовывается только слой подсветки, а не тысячи сегментов.
/// * Нажатие на папку — переход внутрь с анимацией, нажатие в центр — на уровень выше.
struct SunburstChart: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    let focus: FileNode
    let depth: Int

    @ViewState private var segments: [SunburstSegment] = []
    @ViewState private var revision = 0
    @ViewState private var hovered: SunburstSegment?
    @ViewState private var hoverLocation: CGPoint = .zero
    @ViewState private var centerHovered = false

    var body: some View {
        GeometryReader { proxy in
            let geometry = SunburstGeometry(size: proxy.size, ringCount: depth)
            ZStack {
                SunburstRings(segments: segments, geometry: geometry, revision: revision, colorScheme: colorScheme)
                    .equatable()
                    .id(MapLayoutKey(focus: focus, depth: depth))
                    .transition(.asymmetric(
                        insertion: .scale(scale: 0.82).combined(with: .opacity),
                        removal: .scale(scale: 1.12).combined(with: .opacity)
                    ))

                if let hovered {
                    Canvas { context, _ in
                        let path = SunburstRings.sectorPath(geometry, ring: hovered.ring, start: hovered.startAngle, end: hovered.endAngle)
                        context.fill(path, with: .color(.white.opacity(colorScheme == .dark ? 0.18 : 0.28)))
                        context.stroke(path, with: .color(.accentColor), lineWidth: 2)
                    }
                    .allowsHitTesting(false)
                }

                CenterLabel(focus: focus, isHovered: centerHovered)
                    .frame(width: geometry.centerRadius * 2, height: geometry.centerRadius * 2)
                    .position(geometry.center)
                    .allowsHitTesting(false)

                if let hovered {
                    SegmentTooltip(segment: hovered, focus: focus)
                        .fixedSize()
                        .position(tooltipPosition(in: proxy.size))
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    hoverLocation = location
                    let hit = geometry.hit(location)
                    centerHovered = hit == .center
                    let segment = geometry.segment(at: location, in: segments)
                    if segment?.id != hovered?.id { hovered = segment }
                case .ended:
                    hovered = nil
                    centerHovered = false
                }
            }
            .gesture(SpatialTapGesture().onEnded { value in handleTap(at: value.location, geometry: geometry) })
            .contextMenu {
                if let node = hovered?.node {
                    NodeActions(model: model).menu(for: node)
                }
            }
        }
        .onChange(of: MapLayoutKey(focus: focus, depth: depth), initial: true) {
            segments = SunburstLayout.compute(focus: focus, maxDepth: depth)
            revision &+= 1
            hovered = nil
        }
    }

    private func handleTap(at location: CGPoint, geometry: SunburstGeometry) {
        switch geometry.hit(location) {
        case .center:
            guard let parent = focus.parent else { return }
            withAnimation(.spring(duration: 0.45, bounce: 0.15)) {
                model.mapFocus = parent
                model.inspectedNode = parent
            }
        case .ring:
            guard let segment = geometry.segment(at: location, in: segments) else { return }
            switch segment.content {
            case .node(let node):
                if node.isDirectory && !node.children.isEmpty {
                    withAnimation(.spring(duration: 0.45, bounce: 0.15)) {
                        model.mapFocus = node
                        model.inspectedNode = node
                    }
                } else {
                    model.inspectedNode = node
                }
            case .remainder(let parent, _):
                model.inspectedNode = parent
            }
        case .outside:
            model.inspectedNode = nil
        }
    }

    private func tooltipPosition(in size: CGSize) -> CGPoint {
        let offset: CGFloat = 130
        let x = hoverLocation.x + (hoverLocation.x > size.width - 280 ? -offset : offset)
        let y = min(max(hoverLocation.y + 40, 50), size.height - 50)
        return CGPoint(x: x, y: y)
    }
}

/// Слой колец. `Equatable` по номеру ревизии раскладки и размеру — SwiftUI не перерисовывает
/// его при наведении мыши.
struct SunburstRings: View, Equatable {
    let segments: [SunburstSegment]
    let geometry: SunburstGeometry
    let revision: Int
    let colorScheme: ColorScheme

    nonisolated static func == (lhs: SunburstRings, rhs: SunburstRings) -> Bool {
        lhs.revision == rhs.revision && lhs.geometry == rhs.geometry && lhs.colorScheme == rhs.colorScheme
    }

    var body: some View {
        Canvas { context, _ in
            let separator = colorScheme == .dark ? Color.black.opacity(0.55) : Color.white
            for segment in segments {
                let path = Self.sectorPath(geometry, ring: segment.ring, start: segment.startAngle, end: segment.endAngle)
                context.fill(path, with: .color(segment.color.color(for: colorScheme)))
                context.stroke(path, with: .color(separator), lineWidth: segment.span > 0.02 ? 1 : 0.5)
            }
            let center = Path(ellipseIn: CGRect(
                x: geometry.center.x - geometry.centerRadius,
                y: geometry.center.y - geometry.centerRadius,
                width: geometry.centerRadius * 2,
                height: geometry.centerRadius * 2
            ))
            context.fill(center, with: .color(Color(nsColor: .controlBackgroundColor)))
            context.stroke(center, with: .color(.secondary.opacity(0.25)), lineWidth: 1)
        }
        .drawingGroup(opaque: false)
    }

    /// Кольцевой сектор, аппроксимированный ломаной: шаг ~1°, точно совпадает с хит-тестом.
    static func sectorPath(_ geometry: SunburstGeometry, ring: Int, start: Double, end: Double) -> Path {
        let inner = geometry.innerRadius(ring: ring) + 0.5
        let outer = geometry.outerRadius(ring: ring) - 0.5
        let steps = max(2, Int(((end - start) / 0.0175).rounded(.up)))
        var path = Path()
        path.move(to: geometry.point(angle: start, radius: inner))
        for step in 0...steps {
            let angle = start + (end - start) * Double(step) / Double(steps)
            path.addLine(to: geometry.point(angle: angle, radius: outer))
        }
        for step in stride(from: steps, through: 0, by: -1) {
            let angle = start + (end - start) * Double(step) / Double(steps)
            path.addLine(to: geometry.point(angle: angle, radius: inner))
        }
        path.closeSubpath()
        return path
    }
}

private struct CenterLabel: View {
    let focus: FileNode
    let isHovered: Bool

    var body: some View {
        VStack(spacing: 2) {
            if isHovered && focus.parent != nil {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.tint)
                Text("Up").font(.caption)
            } else {
                Text(focus.parent == nil ? (focus.name as NSString).lastPathComponent : focus.name)
                    .font(.headline)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                SizeText(bytes: focus.allocatedSize)
                    .font(.title3.weight(.semibold))
                Text("\(focus.fileCount.formatted()) files")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(8)
        .minimumScaleFactor(0.6)
        .animation(.easeOut(duration: 0.15), value: isHovered)
    }
}

struct SegmentTooltip: View {
    let label: String
    let symbol: String
    let tint: Color
    let size: UInt64
    let detail: String
    let percent: String

    init(segment: SunburstSegment, focus: FileNode) {
        label = segment.label
        size = segment.allocatedSize
        percent = ByteFormat.percent(segment.allocatedSize, of: focus.allocatedSize)
        switch segment.content {
        case .node(let node):
            symbol = node.symbolName
            tint = node.tint
            detail = node.isDirectory ? "\(node.fileCount.formatted()) files" : (node.fileExtension.isEmpty ? "File" : node.fileExtension.uppercased())
        case .remainder(_, let count):
            symbol = "square.stack"
            tint = .secondary
            detail = "\(count) items"
        }
    }

    init(node: FileNode, focus: FileNode) {
        label = node.name
        size = node.allocatedSize
        percent = ByteFormat.percent(node.allocatedSize, of: focus.allocatedSize)
        symbol = node.symbolName
        tint = node.tint
        detail = node.isDirectory ? "\(node.fileCount.formatted()) files" : (node.fileExtension.isEmpty ? "File" : node.fileExtension.uppercased())
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(tint)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.callout.weight(.semibold)).lineLimit(1)
                HStack(spacing: 6) {
                    SizeText(bytes: size)
                    Text("·")
                    Text(percent)
                    Text("·")
                    Text(detail)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: 260, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .shadow(color: .black.opacity(0.15), radius: 8, y: 3)
    }
}
