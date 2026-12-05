import CoreGraphics
import DiskCore
import Foundation

/// Цвет сегмента в HSB — UI переводит его в `Color`, модуль остаётся независимым от SwiftUI.
public struct SegmentColor: Sendable, Hashable {
    public let hue: Double
    public let saturation: Double
    public let brightness: Double
    public let isNeutral: Bool

    public static let remainder = SegmentColor(hue: 0, saturation: 0, brightness: 0.62, isNeutral: true)

    public static func forNode(_ node: FileNode, hue: Double, ring: Int) -> SegmentColor {
        let depthFactor = Double(max(ring - 1, 0))
        if node.kind != .directory {
            // Файлы — светлее и менее насыщенные, чтобы отличаться от папок той же ветви.
            return SegmentColor(hue: hue, saturation: 0.32, brightness: 0.93, isNeutral: false)
        }
        if node.flags.contains(.inaccessible) || node.flags.contains(.mountPoint) {
            return SegmentColor(hue: 0, saturation: 0, brightness: 0.5, isNeutral: true)
        }
        return SegmentColor(
            hue: hue,
            saturation: max(0.42, 0.72 - depthFactor * 0.07),
            brightness: min(0.95, 0.80 + depthFactor * 0.04),
            isNeutral: false
        )
    }
}

/// Прямоугольник treemap-а.
public struct TreemapTile: Identifiable, Sendable, Hashable {
    public let id: Int
    public let node: FileNode
    public let rect: CGRect
    public let depth: Int
    public let color: SegmentColor
    /// У папки, внутри которой нарисованы дети, есть заголовок с именем.
    public let hasHeader: Bool
}

/// Squarified treemap (Bruls, Huizing, van Wijk, 2000).
public enum TreemapLayout {
    public static func compute(
        focus: FileNode,
        in bounds: CGRect,
        maxDepth: Int = 3,
        padding: CGFloat = 2,
        headerHeight: CGFloat = 16,
        minimumSide: CGFloat = 4
    ) -> [TreemapTile] {
        var tiles: [TreemapTile] = []
        var nextID = 0

        struct Frame { let node: FileNode; let rect: CGRect; let depth: Int; let hue: Double? }
        var stack = [Frame(node: focus, rect: bounds, depth: 0, hue: nil)]

        while let frame = stack.popLast() {
            // Дети уже отсортированы по убыванию; хвост из тысяч крошечных файлов всё равно
            // не виден, поэтому ограничиваем количество — раскладка остаётся мгновенной.
            let children = Array(frame.node.children.lazy.filter { $0.effectiveAllocatedSize > 0 }.prefix(1500))
            guard !children.isEmpty, frame.depth < maxDepth else { continue }
            let rects = squarify(values: children.map { Double($0.effectiveAllocatedSize) }, in: frame.rect)

            for (index, child) in children.enumerated() {
                let rect = rects[index].insetBy(dx: padding / 2, dy: padding / 2)
                guard rect.width >= minimumSide, rect.height >= minimumSide else { continue }
                let hue = frame.hue ?? Double(index) * 0.618_033_988_75.truncatingRemainder(dividingBy: 1)
                let normalizedHue = hue.truncatingRemainder(dividingBy: 1)
                let canNest = child.kind == .directory
                    && !child.children.isEmpty
                    && frame.depth + 1 < maxDepth
                    && rect.height > headerHeight * 2.5
                    && rect.width > 40
                tiles.append(TreemapTile(
                    id: nextID,
                    node: child,
                    rect: rect,
                    depth: frame.depth + 1,
                    color: SegmentColor.forNode(child, hue: normalizedHue, ring: frame.depth + 1),
                    hasHeader: canNest
                ))
                nextID += 1
                if canNest {
                    let inner = CGRect(
                        x: rect.minX + padding,
                        y: rect.minY + headerHeight,
                        width: rect.width - padding * 2,
                        height: rect.height - headerHeight - padding
                    )
                    stack.append(Frame(node: child, rect: inner, depth: frame.depth + 1, hue: normalizedHue))
                }
            }
        }
        return tiles
    }

    /// Раскладка значений (по убыванию) в прямоугольник с соотношениями сторон, близкими к 1.
    public static func squarify(values: [Double], in rect: CGRect) -> [CGRect] {
        guard !values.isEmpty else { return [] }
        let total = values.reduce(0, +)
        guard total > 0, rect.width > 0, rect.height > 0 else {
            return Array(repeating: .zero, count: values.count)
        }
        let area = Double(rect.width * rect.height)
        let scaled = values.map { $0 / total * area }

        var result = [CGRect](repeating: .zero, count: values.count)
        var remaining = rect
        var index = 0

        while index < scaled.count {
            let shortSide = Double(min(remaining.width, remaining.height))
            var row: [Int] = [index]
            var rowSum = scaled[index]
            var rowMax = scaled[index]
            var rowMin = scaled[index]
            var best = worstRatio(max: rowMax, min: rowMin, sum: rowSum, side: shortSide)
            var next = index + 1
            // Значения отсортированы по убыванию, поэтому max/min строки обновляются за O(1).
            while next < scaled.count {
                let value = scaled[next]
                let candidate = worstRatio(
                    max: Swift.max(rowMax, value), min: Swift.min(rowMin, value),
                    sum: rowSum + value, side: shortSide
                )
                if candidate > best { break }
                row.append(next)
                rowSum += value
                rowMax = Swift.max(rowMax, value)
                rowMin = Swift.min(rowMin, value)
                best = candidate
                next += 1
            }

            // Укладываем строку вдоль короткой стороны.
            let thickness = CGFloat(shortSide > 0 ? rowSum / shortSide : 0)
            var offset: CGFloat = 0
            let horizontal = remaining.width >= remaining.height // строка — вертикальная полоса слева
            for item in row {
                let length = CGFloat(rowSum > 0 ? scaled[item] / rowSum * shortSide : 0)
                result[item] = horizontal
                    ? CGRect(x: remaining.minX, y: remaining.minY + offset, width: thickness, height: length)
                    : CGRect(x: remaining.minX + offset, y: remaining.minY, width: length, height: thickness)
                offset += length
            }
            remaining = horizontal
                ? CGRect(x: remaining.minX + thickness, y: remaining.minY, width: max(remaining.width - thickness, 0), height: remaining.height)
                : CGRect(x: remaining.minX, y: remaining.minY + thickness, width: remaining.width, height: max(remaining.height - thickness, 0))
            index = next
        }
        return result
    }

    private static func worstRatio(max maxValue: Double, min minValue: Double, sum: Double, side: Double) -> Double {
        guard sum > 0, side > 0, minValue > 0 else { return .infinity }
        let sideSquared = side * side
        let sumSquared = sum * sum
        return Swift.max(sideSquared * maxValue / sumSquared, sumSquared / (sideSquared * minValue))
    }
}
