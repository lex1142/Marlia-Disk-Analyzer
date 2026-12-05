import CoreGraphics
import DiskCore
import DiskVisualizer
import Foundation
import Testing
import TestSupport

@Suite("DiskVisualizer")
struct DiskVisualizerTests {
    private let tree = TreeBuilder.tree([
        .directory("A", [.file("a1", size: 4_000), .file("a2", size: 2_000)]),
        .directory("B", [.file("b1", size: 3_000)]),
        .file("c", size: 1_000),
    ])

    // MARK: Sunburst

    @Test("Первое кольцо покрывает полный круг пропорционально размерам")
    func firstRingCoversCircle() {
        let segments = SunburstLayout.compute(focus: tree.root, maxDepth: 2)
        let ring1 = segments.filter { $0.ring == 1 }
        #expect(ring1.count == 3)
        #expect(abs(ring1.reduce(0) { $0 + $1.span } - 2 * .pi) < 1e-9)
        let a = ring1.first { $0.node?.name == "A" }!
        #expect(abs(a.span - 2 * .pi * 0.6) < 1e-9)
        #expect(segments.filter { $0.ring == 2 }.count == 3)
    }

    @Test("Дети лежат внутри сектора родителя")
    func childrenNestedInParent() {
        let segments = SunburstLayout.compute(focus: tree.root, maxDepth: 3)
        let a = segments.first { $0.node?.name == "A" }!
        for child in segments where child.node?.parent?.name == "A" {
            #expect(child.startAngle >= a.startAngle - 1e-12)
            #expect(child.endAngle <= a.endAngle + 1e-12)
        }
    }

    @Test("Мелкие элементы объединяются в один сегмент")
    func tinyItemsGrouped() {
        var items: [TreeBuilder.Item] = [.file("huge", size: 10_000_000)]
        for index in 0..<500 { items.append(.file("tiny\(index)", size: 10)) }
        let segments = SunburstLayout.compute(focus: TreeBuilder.tree(items).root, maxDepth: 1)
        #expect(segments.count == 2)
        let remainder = segments.first { $0.node == nil }
        if case .remainder(_, let count)? = remainder?.content {
            #expect(count == 500)
        } else {
            Issue.record("Ожидался сегмент remainder")
        }
    }

    @Test("Глубина ограничивает число колец")
    func depthLimit() {
        let segments = SunburstLayout.compute(focus: tree.root, maxDepth: 1)
        #expect(segments.allSatisfy { $0.ring == 1 })
    }

    @Test("Хит-тест: центр, кольца, снаружи")
    func hitTesting() {
        let geometry = SunburstGeometry(size: CGSize(width: 400, height: 400), ringCount: 2)
        let segments = SunburstLayout.compute(focus: tree.root, maxDepth: 2)
        #expect(geometry.hit(geometry.center) == .center)
        #expect(geometry.hit(CGPoint(x: 0, y: 0)) == .outside)

        // Точка чуть правее «12 часов» в первом кольце → первый сегмент (A, самый большой).
        let radius = (geometry.innerRadius(ring: 1) + geometry.outerRadius(ring: 1)) / 2
        let point = geometry.point(angle: 0.1, radius: radius)
        #expect(geometry.segment(at: point, in: segments)?.node?.name == "A")

        // Точка и угол взаимно обратны.
        if case .ring(let ring, let angle) = geometry.hit(geometry.point(angle: 2.5, radius: radius)) {
            #expect(ring == 1)
            #expect(abs(angle - 2.5) < 1e-6)
        } else {
            Issue.record("Ожидалось попадание в кольцо")
        }
    }

    // MARK: Treemap

    @Test("Squarify сохраняет площадь и не выходит за границы")
    func squarifyConservesArea() {
        let rect = CGRect(x: 0, y: 0, width: 600, height: 400)
        let values: [Double] = [500, 300, 120, 50, 20, 7, 3]
        let rects = TreemapLayout.squarify(values: values, in: rect)
        let total = values.reduce(0, +)
        for (value, r) in zip(values, rects) {
            let expected = value / total * Double(rect.width * rect.height)
            #expect(abs(Double(r.width * r.height) - expected) < 1)
            #expect(rect.insetBy(dx: -0.01, dy: -0.01).contains(r))
        }
        // Прямоугольники не перекрываются.
        for i in rects.indices {
            for j in rects.indices where i < j {
                #expect(rects[i].intersection(rects[j]).width * rects[i].intersection(rects[j]).height < 0.5)
            }
        }
    }

    @Test("Treemap вкладывает детей в родителя")
    func treemapNesting() {
        let tiles = TreemapLayout.compute(focus: tree.root, in: CGRect(x: 0, y: 0, width: 800, height: 600), maxDepth: 2)
        let a = tiles.first { $0.node.name == "A" }!
        #expect(a.hasHeader)
        for tile in tiles where tile.node.parent?.name == "A" {
            #expect(a.rect.contains(tile.rect))
        }
    }
}
