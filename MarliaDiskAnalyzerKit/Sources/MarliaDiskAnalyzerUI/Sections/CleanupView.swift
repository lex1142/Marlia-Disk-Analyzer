import CleanupManager
import DiskCore
import SwiftUI

struct CleanupView: View {
    @Environment(AppModel.self) private var model
    @ViewState private var expanded: Set<CleanupCategory> = []

    private var cleanup: CleanupModel { model.cleanup }

    var body: some View {
        VStack(spacing: 0) {
            header.padding(16)
            Divider()
            if cleanup.isScanning {
                ProgressView("Looking for items to clean up…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !cleanup.hasResult {
                EmptyStateView(
                    title: "Safe Cleanup",
                    systemImage: "sparkles",
                    message: "Finds old downloads, archives, caches and duplicates in your home folder. Nothing is removed without your confirmation, and items go to the Trash. System files and other users' data are never suggested.",
                    actionTitle: "Analyze",
                    action: analyze
                )
            } else {
                list
                Divider()
                footer
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Cleanup").font(.title2.weight(.semibold))
                Text(model.tree == nil
                     ? "Scan a disk first to include large files and duplicates."
                     : "Uses your latest scan and duplicate search.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if let analyzedAt = cleanup.analyzedAt, !cleanup.isScanning {
                    Text("Last analyzed at \(analyzedAt.formatted(date: .omitted, time: .standard))")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                }
            }
            Spacer()
            Button(cleanup.hasResult ? "Analyze Again" : "Analyze", systemImage: "wand.and.stars", action: analyze)
                .buttonStyle(.borderedProminent)
                .disabled(cleanup.isScanning)
        }
    }

    private var list: some View {
        List {
            ForEach(CleanupCategory.scannable) { category in
                let items = cleanup.candidates(in: category)
                Section {
                    if let unavailable = cleanup.result.unavailable[category] {
                        Label(unavailable, systemImage: "lock.fill")
                            .foregroundStyle(.secondary)
                    } else if items.isEmpty {
                        Text(emptyMessage(for: category)).foregroundStyle(.secondary)
                    } else if expanded.contains(category) {
                        ForEach(items) { CleanupItemRow(candidate: $0) }
                    }
                } header: {
                    CategoryHeader(
                        category: category,
                        items: items,
                        isExpanded: expanded.contains(category),
                        toggleExpanded: {
                            withAnimation(.snappy) {
                                if expanded.contains(category) { expanded.remove(category) } else { expanded.insert(category) }
                            }
                        }
                    )
                }
            }
        }
        .listStyle(.inset)
    }

    private func emptyMessage(for category: CleanupCategory) -> String {
        switch category {
        case .largeFiles where model.tree == nil, .duplicates where model.tree == nil:
            "Requires a scan"
        case .duplicates where model.duplicates.groups.isEmpty:
            "Run a search in Duplicates first"
        default:
            "Nothing found"
        }
    }

    private var footer: some View {
        HStack {
            Text("Selected: \(cleanup.selection.count) · \(ByteFormat.string(cleanup.selectedBytes))")
                .monospacedDigit()
            Spacer()
            Button("Deselect All") { cleanup.selection = [] }
                .disabled(cleanup.selection.isEmpty)
            Button("Review & Clean…", role: .destructive) {
                model.requestDeletion(cleanup.selectedCandidates)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .disabled(cleanup.selection.isEmpty)
        }
        .padding(12)
    }

    private func analyze() {
        model.analyzeCleanup()
    }
}

private struct CategoryHeader: View {
    @Environment(AppModel.self) private var model
    let category: CleanupCategory
    let items: [CleanupCandidate]
    let isExpanded: Bool
    let toggleExpanded: () -> Void

    var body: some View {
        let cleanup = model.cleanup
        let ids = Set(items.map(\.id))
        let selectedCount = ids.intersection(cleanup.selection).count
        let total = items.reduce(0) { $0 &+ $1.allocatedSize }

        HStack(spacing: 12) {
            Toggle("", isOn: Binding(
                get: { !ids.isEmpty && selectedCount == ids.count },
                set: { _ in cleanup.toggleAll(in: category) }
            ))
            .toggleStyle(.checkbox)
            .labelsHidden()
            .disabled(items.isEmpty)

            Image(systemName: category.symbolName)
                .font(.title3)
                .foregroundStyle(category == .trash ? Color.red : Color.accentColor)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(category.title).font(.headline).foregroundStyle(.primary)
                Text(category.subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if selectedCount > 0 && selectedCount < ids.count {
                Text("\(selectedCount) of \(ids.count)").font(.caption).foregroundStyle(.secondary)
            }
            SizeText(bytes: total).font(.headline).foregroundStyle(.primary)
            Button(action: toggleExpanded) {
                Image(systemName: "chevron.right")
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
            }
            .buttonStyle(.borderless)
            .disabled(items.isEmpty)
        }
        .padding(.vertical, 6)
        .textCase(nil)
    }
}

private struct CleanupItemRow: View {
    @Environment(AppModel.self) private var model
    let candidate: CleanupCandidate

    var body: some View {
        let cleanup = model.cleanup
        HStack(spacing: 10) {
            Toggle("", isOn: Binding(
                get: { cleanup.selection.contains(candidate.id) },
                set: { isOn in
                    if isOn { cleanup.selection.insert(candidate.id) } else { cleanup.selection.remove(candidate.id) }
                }
            ))
            .toggleStyle(.checkbox)
            .labelsHidden()

            Image(systemName: candidate.isDirectory ? "folder.fill" : "doc.fill")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(candidate.url.lastPathComponent).lineLimit(1)
                Text(candidate.path)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(candidate.reason).font(.caption2).foregroundStyle(.tertiary)
            }
            Spacer()
            if let modified = candidate.modified {
                Text(modified.formatted(.relative(presentation: .named)))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            SizeText(bytes: candidate.allocatedSize).frame(width: 80, alignment: .trailing)
            Button {
                model.revealInFinder([candidate.path])
            } label: {
                Image(systemName: "magnifyingglass.circle")
            }
            .buttonStyle(.borderless)
            .help("Show in Finder")
        }
        .padding(.leading, 26)
        .contextMenu {
            Button("Show in Finder") { model.revealInFinder([candidate.path]) }
            Button("Copy Path") { model.copyPaths([candidate.path]) }
        }
    }
}
