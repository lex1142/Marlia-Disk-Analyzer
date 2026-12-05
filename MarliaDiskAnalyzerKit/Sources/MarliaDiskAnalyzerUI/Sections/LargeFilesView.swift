import DiskCore
import FileAnalyzer
import SwiftUI

/// Раздел Large Files: топ-N файлов с фильтрами, сортировкой и действиями.
struct LargeFilesView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(PreferenceKey.showHidden) private var showHidden = true

    @ViewState private var query = ""
    @ViewState private var minimumSize: UInt64 = 0
    @ViewState private var extensionsText = ""
    @ViewState private var limit = 100
    @ViewState private var rows: [FileDetails] = []
    @ViewState private var nodes: [ObjectIdentifier: FileNode] = [:]
    @ViewState private var selection: Set<FileDetails.ID> = []
    @ViewState private var sortOrder = [KeyPathComparator(\FileDetails.allocatedSize, order: .reverse)]
    @ViewState private var isLoading = false

    private static let sizeOptions: [(String, UInt64)] = [
        ("Any size", 0), ("≥ 10 MB", 10 << 20), ("≥ 100 MB", 100 << 20),
        ("≥ 500 MB", 500 << 20), ("≥ 1 GB", 1 << 30), ("≥ 5 GB", 5 << 30),
    ]

    private struct FilterKey: Hashable {
        let filter: LargeFileFilter
        let limit: Int
        let revision: ObjectIdentifier?
        let total: UInt64
    }

    private var filter: LargeFileFilter {
        LargeFileFilter(
            minimumSize: minimumSize,
            extensions: Set(
                extensionsText
                    .split(whereSeparator: { $0 == "," || $0 == " " })
                    .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased() }
                    .filter { !$0.isEmpty }
            ),
            nameQuery: query,
            category: model.largeFilesCategory,
            includeHidden: showHidden
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            filterBar
            Divider()
            table
            Divider()
            footer
        }
        .searchable(text: $query, placement: .toolbar, prompt: "Search by name")
        .task(id: FilterKey(
            filter: filter,
            limit: limit,
            revision: model.snapshot.map { ObjectIdentifier($0.index) },
            total: model.tree?.root.allocatedSize ?? 0
        )) {
            await reload()
        }
    }

    // MARK: Subviews

    private var filterBar: some View {
        @Bindable var model = model
        return HStack(spacing: 12) {
            Picker("Size", selection: $minimumSize) {
                ForEach(Self.sizeOptions, id: \.1) { Text($0.0).tag($0.1) }
            }
            .frame(width: 150)

            Picker("Category", selection: $model.largeFilesCategory) {
                Text("All categories").tag(FileCategory?.none)
                Divider()
                ForEach(FileCategory.allCases) { category in
                    Label(category.title, systemImage: category.symbolName).tag(FileCategory?.some(category))
                }
            }
            .frame(width: 210)

            TextField("Extensions: mov, zip, dmg", text: $extensionsText)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 220)

            Picker("Show", selection: $limit) {
                Text("Top 100").tag(100)
                Text("Top 500").tag(500)
                Text("Top 1000").tag(1000)
            }
            .frame(width: 140)

            Spacer()
            if isLoading { ProgressView().controlSize(.small) }
        }
        .labelsHidden()
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var table: some View {
        Table(rows, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("Name", value: \.name) { row in
                HStack(spacing: 8) {
                    Image(systemName: row.category.symbolName)
                        .foregroundStyle(row.category.color)
                        .frame(width: 18)
                    Text(row.name).lineLimit(1).truncationMode(.middle)
                    if row.isHidden {
                        Image(systemName: "eye.slash").font(.caption2).foregroundStyle(.tertiary)
                    }
                }
                .help(row.path)
            }
            .width(min: 200, ideal: 320)

            TableColumn("Size", value: \.allocatedSize) { row in
                SizeText(bytes: row.allocatedSize)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .help(row.isSparse || row.isCompressed
                          ? "Logical size: \(ByteFormat.string(row.logicalSize))"
                          : "")
            }
            .width(min: 80, ideal: 90)

            TableColumn("Kind", value: \.typeDescription) { row in
                Text(row.typeDescription).foregroundStyle(.secondary).lineLimit(1)
            }
            .width(min: 90, ideal: 140)

            TableColumn("Modified", value: \.modified) { row in
                Text(row.modified == .distantPast ? "—" : row.modified.formatted(date: .abbreviated, time: .omitted))
                    .foregroundStyle(.secondary)
            }
            .width(min: 90, ideal: 110)

            TableColumn("Created", value: \.created) { row in
                Text(row.created == .distantPast ? "—" : row.created.formatted(date: .abbreviated, time: .omitted))
                    .foregroundStyle(.secondary)
            }
            .width(min: 90, ideal: 110)

            TableColumn("Location", value: \.parentPath) { row in
                Text(row.parentPath)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            .width(min: 160, ideal: 320)
        }
        .onChange(of: sortOrder) { _, newOrder in
            rows.sort(using: newOrder)
        }
        .contextMenu(forSelectionType: FileDetails.ID.self) { ids in
            let paths = rows.filter { ids.contains($0.id) }.map(\.path)
            if !paths.isEmpty {
                Button("Show in Finder", systemImage: "folder") { model.revealInFinder(paths) }
                Button("Copy Path", systemImage: "doc.on.clipboard") { model.copyPaths(paths) }
                if paths.count == 1, let id = ids.first, let node = nodes[id], let parent = node.parent {
                    Button("Show in Disk Map", systemImage: "chart.pie") {
                        model.mapFocus = parent
                        model.inspectedNode = node
                        model.selection = .diskMap
                    }
                }
                Divider()
                Button("Move to Trash…", systemImage: "trash", role: .destructive) {
                    model.requestTrash(nodes: ids.compactMap { nodes[$0] }.filter { !$0.flags.contains(.restricted) })
                }
            }
        } primaryAction: { ids in
            model.revealInFinder(rows.filter { ids.contains($0.id) }.map(\.path))
        }
        .overlay {
            if rows.isEmpty && !isLoading {
                ContentUnavailableView.search(text: query.isEmpty ? extensionsText : query)
            }
        }
    }

    private var footer: some View {
        let selectedRows = rows.filter { selection.contains($0.id) }
        let total = rows.reduce(0) { $0 &+ $1.allocatedSize }
        let selectedTotal = selectedRows.reduce(0) { $0 &+ $1.allocatedSize }
        return HStack {
            if selectedRows.isEmpty {
                Text("\(rows.count) files · \(ByteFormat.string(total))")
            } else {
                Text("Selected \(selectedRows.count) · \(ByteFormat.string(selectedTotal))")
                Button("Show in Finder") { model.revealInFinder(selectedRows.map(\.path)) }
                Button("Move to Trash…", role: .destructive) {
                    model.requestTrash(nodes: selectedRows.compactMap { nodes[$0.id] })
                }
            }
            Spacer()
            Text("Size is the space actually used on disk (after APFS compression and sparse files)")
                .foregroundStyle(.tertiary)
        }
        .font(.callout)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    // MARK: Data

    private func reload() async {
        guard let index = model.snapshot?.index else {
            rows = []
            return
        }
        isLoading = true
        let filter = self.filter
        let limit = self.limit
        // Выборка и форматирование — вне главного потока; на него возвращаются готовые строки.
        let result = await Task.detached(priority: .userInitiated) { () -> ([FileDetails], [ObjectIdentifier: FileNode]) in
            let found = index.largest(limit: limit, filter: filter)
            return (found.map(FileDetails.init(node:)), Dictionary(uniqueKeysWithValues: found.map { ($0.id, $0) }))
        }.value
        guard !Task.isCancelled else { return }
        rows = result.0.sorted(using: sortOrder)
        nodes = result.1
        selection = selection.filter { result.1[$0] != nil }
        isLoading = false
    }
}
