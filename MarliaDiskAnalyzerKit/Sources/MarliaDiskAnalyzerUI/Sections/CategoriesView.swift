import Charts
import DiskCore
import FileAnalyzer
import SwiftUI

struct CategoriesView: View {
    @Environment(AppModel.self) private var model
    @ViewState private var selectedAngle: Double?
    @ViewState private var extensions: [ExtensionStat] = []

    private var stats: [CategoryStat] {
        (model.snapshot?.categories ?? []).filter { $0.allocatedBytes > 0 }
    }

    private var total: UInt64 { stats.reduce(0) { $0 &+ $1.allocatedBytes } }

    /// Категория под курсором на диаграмме (по накопленному значению угла).
    private var highlighted: CategoryStat? {
        guard let selectedAngle else { return nil }
        var cumulative = 0.0
        for stat in stats {
            cumulative += Double(stat.allocatedBytes)
            if selectedAngle <= cumulative { return stat }
        }
        return nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .center, spacing: 28) {
                    donut
                        .frame(width: 280, height: 280)
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(stats) { stat in
                            CategoryRow(stat: stat, isHighlighted: highlighted?.category == stat.category)
                                .onTapGesture {
                                    model.largeFilesCategory = stat.category
                                    model.selection = .largeFiles
                                }
                        }
                    }
                    .frame(maxWidth: 520)
                }
                .card()

                if !extensions.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Top File Types").font(.title3.weight(.semibold))
                        Chart(extensions.prefix(15)) { stat in
                            BarMark(
                                x: .value("Size", Double(stat.allocatedBytes) / 1_073_741_824),
                                y: .value("Extension", stat.fileExtension.isEmpty ? "(no extension)" : ".\(stat.fileExtension)")
                            )
                            .foregroundStyle(Color.accentColor.gradient)
                            .annotation(position: .trailing) {
                                Text("\(ByteFormat.string(stat.allocatedBytes)) · \(stat.fileCount.formatted())")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .chartXAxisLabel("GB")
                        .frame(height: CGFloat(min(extensions.count, 15)) * 26 + 30)
                    }
                    .card()
                }
            }
            .padding(20)
            .frame(maxWidth: 1100)
            .frame(maxWidth: .infinity)
        }
        .task(id: model.snapshot.map { ObjectIdentifier($0.index) }) {
            guard let index = model.snapshot?.index else { return }
            extensions = await Task.detached(priority: .utility) { index.extensionStats(limit: 30) }.value
        }
    }

    private var donut: some View {
        Chart(stats) { stat in
            SectorMark(
                angle: .value("Size", Double(stat.allocatedBytes)),
                innerRadius: .ratio(0.62),
                outerRadius: highlighted?.category == stat.category ? .ratio(1.0) : .ratio(0.93),
                angularInset: 1.5
            )
            .cornerRadius(4)
            .foregroundStyle(stat.category.color)
            .opacity(highlighted == nil || highlighted?.category == stat.category ? 1 : 0.5)
        }
        .chartAngleSelection(value: $selectedAngle)
        .chartBackground { _ in
            VStack(spacing: 2) {
                if let highlighted {
                    Image(systemName: highlighted.category.symbolName).foregroundStyle(highlighted.category.color)
                    Text(highlighted.category.title).font(.headline)
                    SizeText(bytes: highlighted.allocatedBytes).font(.title3.weight(.semibold))
                    Text(highlighted.fraction.formatted(.percent.precision(.fractionLength(1))))
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Total").font(.caption).foregroundStyle(.secondary)
                    SizeText(bytes: total).font(.title2.weight(.semibold))
                }
            }
        }
        .animation(.easeOut(duration: 0.2), value: highlighted?.category)
    }
}

private struct CategoryRow: View {
    let stat: CategoryStat
    let isHighlighted: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: stat.category.symbolName)
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(stat.category.color.gradient, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(stat.category.title).font(.body.weight(.medium))
                    Spacer()
                    SizeText(bytes: stat.allocatedBytes)
                    Text(stat.fraction.formatted(.percent.precision(.fractionLength(1))))
                        .foregroundStyle(.secondary)
                        .frame(width: 54, alignment: .trailing)
                        .monospacedDigit()
                }
                ProgressView(value: stat.fraction)
                    .tint(stat.category.color)
                Text("\(stat.fileCount.formatted()) files").font(.caption2).foregroundStyle(.secondary)
            }
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
        }
        .padding(8)
        .background(isHighlighted ? stat.category.color.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .help("Show these files in Large Files")
    }
}
