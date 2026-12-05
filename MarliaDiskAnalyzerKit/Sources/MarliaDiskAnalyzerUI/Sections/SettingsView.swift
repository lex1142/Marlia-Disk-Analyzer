import DiskCore
import PermissionManager
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model

    @AppStorage(PreferenceKey.stayOnVolume) private var stayOnVolume = true
    @AppStorage(PreferenceKey.workerCount) private var workerCount = 0
    @AppStorage(PreferenceKey.smallFileThresholdKB) private var smallFileThresholdKB = 0
    @AppStorage(PreferenceKey.useCache) private var useCache = true
    @AppStorage(PreferenceKey.showHidden) private var showHidden = true
    @AppStorage(PreferenceKey.duplicateVerifyBytes) private var verifyBytes = false
    @AppStorage(PreferenceKey.duplicateConcurrency) private var hashConcurrency = 4
    @AppStorage(PreferenceKey.oldDownloadsDays) private var oldDownloadsDays = 90
    @AppStorage(PreferenceKey.oldArchivesDays) private var oldArchivesDays = 60
    @AppStorage(PreferenceKey.largeFileMinGB) private var largeFileMinGB = 1
    @AppStorage(PreferenceKey.largeFileAgeDays) private var largeFileAgeDays = 180

    @ViewState private var cacheCleared = false

    var body: some View {
        Form {
            Section("Scanning") {
                Toggle("Stay on the selected volume", isOn: $stayOnVolume)
                Text("Don't descend into other volumes, network shares or mount points. Firmlinks on the APFS startup disk are handled automatically.")
                    .font(.caption).foregroundStyle(.secondary)

                Picker("Scanner threads", selection: $workerCount) {
                    Text("Automatic").tag(0)
                    ForEach([1, 2, 4, 6, 8, 12, 16], id: \.self) { Text("\($0)").tag($0) }
                }
                Picker("Group small files", selection: $smallFileThresholdKB) {
                    Text("Off (most accurate)").tag(0)
                    Text("< 4 KB").tag(4)
                    Text("< 16 KB").tag(16)
                    Text("< 64 KB").tag(64)
                }
                Text("Saves memory on disks with tens of millions of small files: small files of each category in a folder become one item. Totals stay exact.")
                    .font(.caption).foregroundStyle(.secondary)

                Toggle("Cache scan results", isOn: $useCache)
                Toggle("Show hidden files in lists", isOn: $showHidden)
            }

            Section("Duplicates") {
                Toggle("Byte-by-byte verification after SHA-256", isOn: $verifyBytes)
                Stepper("Parallel reads: \(hashConcurrency)", value: $hashConcurrency, in: 1...16)
                Text("Use 4–8 for SSDs, 1–2 for hard drives and network volumes.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Cleanup Rules") {
                Stepper("Old downloads: \(oldDownloadsDays) days", value: $oldDownloadsDays, in: 7...730, step: 7)
                Stepper("Old archives: \(oldArchivesDays) days", value: $oldArchivesDays, in: 7...730, step: 7)
                Stepper("Large files: ≥ \(largeFileMinGB) GB", value: $largeFileMinGB, in: 1...100)
                Stepper("Large files unused for: \(largeFileAgeDays) days", value: $largeFileAgeDays, in: 30...1095, step: 30)
            }

            Section("Privacy & Permissions") {
                LabeledContent("Full Disk Access") {
                    switch model.fullDiskAccess {
                    case .granted: Label("Granted", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    case .denied: Label("Not granted", systemImage: "xmark.octagon.fill").foregroundStyle(.orange)
                    case .unknown: Label("Unknown", systemImage: "questionmark.circle").foregroundStyle(.secondary)
                    }
                }
                LabeledContent("App Sandbox", value: model.dependencies.permissions.isSandboxed ? "On" : "Off")
                HStack {
                    Button("Open Privacy Settings…") { model.openFullDiskAccessSettings() }
                    Button("Check Again") { model.refreshEnvironment() }
                }
            }

            Section("Storage") {
                LabeledContent("Cached results", value: "\(model.recentScans.count)")
                Button(cacheCleared ? "Cache Cleared" : "Clear Cache", role: .destructive) {
                    try? model.dependencies.cache.removeAll()
                    model.refreshEnvironment()
                    cacheCleared = true
                }
                .disabled(model.recentScans.isEmpty)
            }
        }
        .formStyle(.grouped)
    }
}
