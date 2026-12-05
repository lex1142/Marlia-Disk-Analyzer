import CleanupManager
import DiskCore
import SwiftUI

/// Обязательный экран подтверждения перед любым удалением.
///
/// Показывает полный путь и размер каждого элемента, позволяет открыть его в Finder,
/// отдельно предупреждает о безвозвратном удалении из Корзины и об элементах,
/// которые политика безопасности не разрешит удалить.
struct DeletionReviewSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    let candidates: [CleanupCandidate]
    @ViewState private var allowed: [CleanupCandidate] = []
    @ViewState private var denied: [CleanupFailure] = []
    @ViewState private var acknowledgedPermanent = false

    private var permanentItems: [CleanupCandidate] { allowed.filter(\.category.requiresPermanentDeletion) }
    private var totalBytes: UInt64 { allowed.reduce(0) { $0 &+ $1.allocatedSize } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(20)
            Divider()
            List {
                if !allowed.isEmpty {
                    Section("Will Be Moved to Trash") {
                        ForEach(allowed.filter { !$0.category.requiresPermanentDeletion }) { row($0) }
                    }
                }
                if !permanentItems.isEmpty {
                    Section {
                        ForEach(permanentItems) { row($0) }
                    } header: {
                        Label("Will Be Deleted Permanently (already in Trash)", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    }
                }
                if !denied.isEmpty {
                    Section("Will Not Be Deleted — Protected") {
                        ForEach(denied) { failure in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(failure.path).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
                                Text(failure.reason).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
            Divider()
            footer.padding(16)
        }
        .frame(minWidth: 640, idealWidth: 760, minHeight: 420, idealHeight: 560)
        .onAppear {
            let result = model.dependencies.cleanupService.preflight(candidates)
            allowed = result.allowed
            denied = result.denied
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "trash.circle.fill")
                .font(.system(size: 40))
                .foregroundStyle(.white, .red.gradient)
            VStack(alignment: .leading, spacing: 4) {
                Text("Review Items to Remove")
                    .font(.title2.weight(.semibold))
                Text("\(allowed.count) items, \(ByteFormat.string(totalBytes)). Items are moved to the Trash; the space is freed when you empty it. System files and other users' data are never removed.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func row(_ candidate: CleanupCandidate) -> some View {
        HStack(spacing: 10) {
            Image(systemName: candidate.isDirectory ? "folder.fill" : "doc.fill")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(candidate.url.lastPathComponent).font(.body.weight(.medium)).lineLimit(1)
                Text(candidate.path)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Text(candidate.reason).font(.caption2).foregroundStyle(.tertiary)
            }
            Spacer()
            SizeText(bytes: candidate.allocatedSize).foregroundStyle(.secondary)
            Button {
                model.revealInFinder([candidate.path])
            } label: {
                Image(systemName: "magnifyingglass.circle")
            }
            .buttonStyle(.borderless)
            .help("Show in Finder")
        }
        .padding(.vertical, 2)
    }

    private var footer: some View {
        HStack {
            if !permanentItems.isEmpty {
                Toggle("I understand that \(permanentItems.count) items in the Trash will be deleted permanently", isOn: $acknowledgedPermanent)
                    .toggleStyle(.checkbox)
            }
            Spacer()
            Button("Cancel", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(role: .destructive) {
                let confirmation = CleanupConfirmation(candidates: allowed, allowsPermanentDeletion: acknowledgedPermanent)
                model.performDeletion(allowed, confirmation: confirmation)
                dismiss()
            } label: {
                Text(permanentItems.isEmpty ? "Move to Trash" : "Delete")
                    .frame(minWidth: 110)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .disabled(allowed.isEmpty || (!permanentItems.isEmpty && !acknowledgedPermanent))
        }
    }
}
