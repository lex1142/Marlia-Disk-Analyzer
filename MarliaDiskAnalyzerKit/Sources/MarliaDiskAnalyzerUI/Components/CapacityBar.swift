import DiskCore
import SwiftUI

/// Сегментированная полоса заполненности тома (как в «Системных настройках → Хранилище»).
struct CapacityBar: View {
    struct Segment: Identifiable {
        let id: String
        let title: String
        let bytes: UInt64
        let color: Color
    }

    let segments: [Segment]
    let total: UInt64
    var height: CGFloat = 14
    @ViewState private var hovered: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { proxy in
                HStack(spacing: 1.5) {
                    ForEach(segments) { segment in
                        let width = total == 0 ? 0 : proxy.size.width * CGFloat(Double(segment.bytes) / Double(total))
                        if width >= 1 {
                            Rectangle()
                                .fill(segment.color.gradient)
                                .frame(width: max(width - 1.5, 1))
                                .opacity(hovered == nil || hovered == segment.id ? 1 : 0.45)
                                .onHover { hovered = $0 ? segment.id : nil }
                                .help("\(segment.title): \(ByteFormat.string(segment.bytes))")
                        }
                    }
                    Spacer(minLength: 0)
                }
                .background(Color.secondary.opacity(0.15))
                .clipShape(RoundedRectangle(cornerRadius: height / 2.5, style: .continuous))
                .animation(.easeOut(duration: 0.25), value: hovered)
            }
            .frame(height: height)

            FlowLegend(segments: segments)
        }
    }
}

private struct FlowLegend: View {
    let segments: [CapacityBar.Segment]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) { items }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), alignment: .leading)], alignment: .leading, spacing: 6) { items }
        }
        .font(.caption)
    }

    @ViewBuilder private var items: some View {
        ForEach(segments.filter { $0.bytes > 0 }) { segment in
            HStack(spacing: 5) {
                Circle().fill(segment.color).frame(width: 8, height: 8)
                Text(segment.title).foregroundStyle(.secondary)
                SizeText(bytes: segment.bytes)
            }
        }
    }
}
