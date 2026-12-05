import CoreGraphics
import DiskCore
import Foundation

/// Сегмент кольцевой диаграммы (sunburst).
///
/// Углы — в радианах, 0 соответствует «12 часам», рост — по часовой стрелке
/// в экранных координатах (ось Y вниз).
public struct SunburstSegment: Identifiable, Sendable, Hashable {
    public enum Content: Sendable, Hashable {
        case node(FileNode)
        /// Мелкие элементы, которые не видны по отдельности, объединены в один сегмент.
        case remainder(parent: FileNode, itemCount: Int)
    }

    public let id: Int
    public let content: Content
    /// Номер кольца, начиная с 1 (0 — центральный круг текущей папки).
    public let ring: Int
    public let startAngle: Double
    public let endAngle: Double
    public let allocatedSize: UInt64
    public let color: SegmentColor

    public var node: FileNode? {
        if case .node(let node) = content { return node }
        return nil
    }

    public var label: String {
        switch content {
        case .node(let node): node.name
        case .remainder(_, let count): "\(count) smaller items"
        }
    }

    public var midAngle: Double { (startAngle + endAngle) / 2 }
    public var span: Double { endAngle - startAngle }
}

public enum SunburstLayout {
    /// Строит сегменты для папки `focus` на `maxDepth` колец вглубь.
    ///
    /// Сложность O(видимые узлы): элементы, чей сектор меньше `minimumAngle`,
    /// не обходятся вовсе, а сливаются в один сегмент «остальное» на уровне родителя.
    /// Поэтому построение не зависит от общего числа файлов на диске.
    public static func compute(
        focus: FileNode,
        maxDepth: Int = 5,
        minimumAngle: Double = 0.006
    ) -> [SunburstSegment] {
        struct Frame {
            let node: FileNode
            let start: Double
            let end: Double
            let ring: Int
            let hue: Double?
        }

        var segments: [SunburstSegment] = []
        var stack: [Frame] = [Frame(node: focus, start: 0, end: 2 * .pi, ring: 0, hue: nil)]
        var nextID = 0

        while let frame = stack.popLast() {
            let parentSize = frame.node.allocatedSize
            guard frame.ring < maxDepth, parentSize > 0, !frame.node.children.isEmpty else { continue }

            let scale = (frame.end - frame.start) / Double(parentSize)
            var cursor = frame.start
            var remainderSize: UInt64 = 0
            var remainderCount = 0
            let ring = frame.ring + 1

            for child in frame.node.children {
                let size = child.effectiveAllocatedSize
                guard size > 0 else { continue }
                let span = Double(size) * scale
                if span < minimumAngle {
                    remainderSize &+= size
                    remainderCount += 1
                    continue
                }
                let start = cursor
                let end = cursor + span
                cursor = end
                // Оттенок определяется положением сегмента первого кольца — соседние ветви различимы,
                // а все потомки ветви остаются в её цветовой гамме.
                let hue = frame.hue ?? ((start + end) / 2 / (2 * .pi))
                segments.append(SunburstSegment(
                    id: nextID,
                    content: .node(child),
                    ring: ring,
                    startAngle: start,
                    endAngle: end,
                    allocatedSize: size,
                    color: SegmentColor.forNode(child, hue: hue, ring: ring)
                ))
                nextID += 1
                if child.kind == .directory && !child.children.isEmpty {
                    stack.append(Frame(node: child, start: start, end: end, ring: ring, hue: hue))
                }
            }

            if remainderCount > 0 {
                let span = Double(remainderSize) * scale
                if span > minimumAngle / 4 {
                    segments.append(SunburstSegment(
                        id: nextID,
                        content: .remainder(parent: frame.node, itemCount: remainderCount),
                        ring: ring,
                        startAngle: cursor,
                        endAngle: min(cursor + span, frame.end),
                        allocatedSize: remainderSize,
                        color: .remainder
                    ))
                    nextID += 1
                }
            }
        }
        return segments
    }
}

/// Геометрия диаграммы: перевод экранной точки в (кольцо, угол) и обратно.
public struct SunburstGeometry: Sendable, Equatable {
    public let center: CGPoint
    public let centerRadius: CGFloat
    public let ringWidth: CGFloat
    public let ringCount: Int

    public init(size: CGSize, ringCount: Int, centerFraction: CGFloat = 0.22) {
        let radius = max(min(size.width, size.height) / 2 - 8, 10)
        center = CGPoint(x: size.width / 2, y: size.height / 2)
        centerRadius = radius * centerFraction
        self.ringCount = max(ringCount, 1)
        ringWidth = (radius - centerRadius) / CGFloat(self.ringCount)
    }

    public func innerRadius(ring: Int) -> CGFloat { centerRadius + CGFloat(ring - 1) * ringWidth }
    public func outerRadius(ring: Int) -> CGFloat { centerRadius + CGFloat(ring) * ringWidth }

    /// Точка на окружности радиуса `radius` под углом `angle` (0 — вверх, по часовой).
    public func point(angle: Double, radius: CGFloat) -> CGPoint {
        CGPoint(x: center.x + radius * CGFloat(sin(angle)), y: center.y - radius * CGFloat(cos(angle)))
    }

    public enum Hit: Equatable, Sendable {
        case center
        case ring(Int, angle: Double)
        case outside
    }

    public func hit(_ point: CGPoint) -> Hit {
        let dx = Double(point.x - center.x)
        let dy = Double(point.y - center.y)
        let distance = CGFloat((dx * dx + dy * dy).squareRoot())
        if distance <= centerRadius { return .center }
        let ring = Int(((distance - centerRadius) / ringWidth).rounded(.down)) + 1
        guard ring <= ringCount else { return .outside }
        var angle = atan2(dx, -dy)
        if angle < 0 { angle += 2 * .pi }
        return .ring(ring, angle: angle)
    }

    public func segment(at point: CGPoint, in segments: [SunburstSegment]) -> SunburstSegment? {
        guard case .ring(let ring, let angle) = hit(point) else { return nil }
        return segments.first { $0.ring == ring && angle >= $0.startAngle && angle < $0.endAngle }
    }
}
