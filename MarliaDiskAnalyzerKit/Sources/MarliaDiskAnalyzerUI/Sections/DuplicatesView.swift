import DiskCore
import DuplicateFinder
import SwiftUI

struct DuplicatesView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(PreferenceKey.duplicateMinSizeMB) private var minSizeMB = 1
    @AppStorage(PreferenceKey.duplicateVerifyBytes) private var verifyBytes = false

    private var duplicates: DuplicatesModel { model.duplicates }

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(16)
            Divider()
            content
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Duplicate Files").font(.title2.weight(.semibold))
                Text("Compared by content: size → partial SHA-256 → full SHA-256\(verifyBytes ? " → byte-by-byte" : ""). File names are ignored.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer()
            Picker("Min size", selection: $minSizeMB) {
                Text("≥ 100 KB").tag(0)
                Text("≥ 1 MB").tag(1)
                Text("≥ 10 MB").tag(10)
                Text("≥ 100 MB").tag(100)
            }
            .labelsHidden()
            .frame(width: 120)
            .disabled(isSearching)

            if isSearching {
                Button("Stop", systemImage: "stop.fill") { duplicates.cancel() }
            } else {
                Button {
                    guard let tree = model.tree else { return }
                    var options = Preferences.current.duplicateOptions
                    options.minimumSize = minSizeMB == 0 ? 100 * 1024 : UInt64(minSizeMB) << 20
                    duplicates.start(tree: tree, options: options)
                } label: {
                    Label(duplicates.groups.isEmpty ? "Find Duplicates" : "Search Again", systemImage: "magnifyingglass")
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private var isSearching: Bool {
        if case .searching = duplicates.state { return true }
        return false
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        switch duplicates.state {
        case .idle:
            EmptyStateView(
                title: "Find Duplicate Files",
                systemImage: "doc.on.doc",
                message: "Click Find Duplicates. Only files with matching sizes are read, so a search usually takes seconds to a few minutes."
            )
        case .searching(let progress):
            VStack(spacing: 14) {
                ProgressView(
                    value: progress.totalFiles > 0 ? Double(progress.processedFiles) / Double(progress.totalFiles) : 0
                ) {
                    Text(stageTitle(progress.stage))
                } currentValueLabel: {
                    Text("\(progress.processedFiles.formatted()) / \(progress.totalFiles.formatted()) files · \(ByteFormat.string(progress.processedBytes)) read")
                }
                .frame(maxWidth: 480)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            EmptyStateView(title: "Error", systemImage: "exclamationmark.triangle", message: message)
        case .finished where duplicates.groups.isEmpty:
            EmptyStateView(title: "No Duplicates Found", systemImage: "checkmark.seal", message: "No files have identical content.")
        case .finished:
            results
        }
    }

    private func stageTitle(_ stage: DuplicateProgress.Stage) -> String {
        switch stage {
        case .grouping: "Grouping files by size…"
        case .partialHashing: "Quick check (start and end of files)…"
        case .fullHashing: "Comparing full SHA-256…"
        case .verifying: "Verifying byte by byte…"
        case .done: "Done"
        }
    }

    private var results: some View {
        VStack(spacing: 0) {
            List {
                ForEach(duplicates.groups) { group in
                    Section {
                        ForEach(group.files, id: \.path) { file in
                            DuplicateRow(
                                file: file,
                                isSelected: duplicates.selection.contains(file.path),
                                toggle: { duplicates.toggle(file.path, in: group) }
                            )
                        }
                    } header: {
                        HStack {
                            Text("\(group.files.count) copies × \(ByteFormat.string(group.size))")
                            Spacer()
                            Text("\(ByteFormat.string(group.reclaimableBytes)) reclaimable")
                                .foregroundStyle(.orange)
                        }
                        .font(.callout.weight(.semibold))
                    }
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))

            Divider()
            HStack {
                Text("\(duplicates.groups.count) groups · \(ByteFormat.string(duplicates.reclaimableBytes)) can be freed")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Select All But Oldest") { duplicates.selectAllButOriginal() }
                Button("Deselect All") { duplicates.selection = [] }
                    .disabled(duplicates.selection.isEmpty)
                Button("Move \(duplicates.selection.count) to Trash…", role: .destructive) {
                    model.requestDeletion(duplicates.selectedCandidates())
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(duplicates.selection.isEmpty)
            }
            .padding(12)
        }
    }
}

private struct DuplicateRow: View {
    @Environment(AppModel.self) private var model
    let file: DuplicateCandidate
    let isSelected: Bool
    let toggle: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Toggle("", isOn: Binding(get: { isSelected }, set: { _ in toggle() }))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .help("Mark this copy for removal (one copy always stays)")
            Image(systemName: "doc.fill").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text((file.path as NSString).lastPathComponent).lineLimit(1)
                Text((file.path as NSString).deletingLastPathComponent)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            Spacer()
            if let modified = file.modified {
                Text(modified.formatted(date: .abbreviated, time: .omitted))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button {
                model.revealInFinder([file.path])
            } label: {
                Image(systemName: "magnifyingglass.circle")
            }
            .buttonStyle(.borderless)
            .help("Show in Finder")
        }
        .contextMenu {
            Button("Show in Finder") { model.revealInFinder([file.path]) }
            Button("Open") { model.open(file.path) }
            Button("Copy Path") { model.copyPaths([file.path]) }
        }
    }
}
