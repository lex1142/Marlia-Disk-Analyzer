import DiskCore
import SwiftUI

/// Панель прогресса сканирования. Подписана только на `progress` и `status`,
/// поэтому частые обновления не затрагивают остальной интерфейс.
struct ScanProgressBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let progress = model.progress
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Label(title, systemImage: model.status == .paused ? "pause.circle.fill" : "magnifyingglass")
                    .font(.headline)
                    .symbolEffect(.pulse, isActive: model.status == .scanning)
                Spacer()
                controls
            }

            if let fraction = progress.estimatedFraction, model.status != .finalizing {
                ProgressView(value: fraction)
            } else {
                ProgressView().progressViewStyle(.linear)
            }

            HStack(spacing: 18) {
                stat("Files", progress.filesScanned.formatted())
                stat("Folders", progress.directoriesScanned.formatted())
                stat("Size", ByteFormat.string(progress.allocatedBytes))
                stat("Elapsed", Duration.seconds(progress.elapsed).formatted(.time(pattern: .minuteSecond)))
                if progress.issueCount > 0 {
                    stat("No access", progress.issueCount.formatted())
                        .foregroundStyle(.orange)
                }
                Spacer(minLength: 0)
            }

            Text(progress.currentPath)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .card()
    }

    private var title: String {
        switch model.status {
        case .paused: "Scan Paused"
        case .finalizing: "Calculating sizes…"
        default: "Scanning \(model.scanTarget?.lastPathComponent ?? "")"
        }
    }

    @ViewBuilder private var controls: some View {
        HStack(spacing: 8) {
            if model.status == .paused {
                Button("Resume", systemImage: "play.fill") { model.resumeScan() }
            } else {
                Button("Pause", systemImage: "pause.fill") { model.pauseScan() }
                    .disabled(model.status == .finalizing)
            }
            Button("Stop", systemImage: "stop.fill", role: .cancel) { model.cancelScan() }
                .disabled(model.status == .finalizing)
        }
        .labelStyle(.titleAndIcon)
        .controlSize(.small)
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(.secondary).textCase(.uppercase)
            Text(value).font(.callout.monospacedDigit().weight(.medium))
        }
    }
}
