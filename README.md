<p align="center">
  <img src="App/AppIcon-1024.png" width="160" alt="Marlia Disk Analyzer icon">
</p>

<h1 align="center">Marlia Disk Analyzer</h1>

<p align="center">
  A native macOS app that shows what is taking up space on your disk and helps you free it up safely.
</p>

<p align="center">
  <a href="https://github.com/lex1142/Marlia-Disk-Analyzer/actions/workflows/ci.yml"><img src="https://github.com/lex1142/Marlia-Disk-Analyzer/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-blue" alt="macOS 14+">
  <img src="https://img.shields.io/badge/Swift-6-orange" alt="Swift 6">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-green" alt="MIT License"></a>
</p>

<p align="center"><b>English</b> · <a href="README.ru.md">Русский</a></p>

---

## Features

- **Overview** — every mounted volume with used, purgeable and free space, local APFS snapshots and saved scan results.
- **Disk Map** — interactive Sunburst or Treemap. Click a folder to zoom in, click the center to go up, hover for details.
- **Large Files** — the top 100–1000 files with filters by size, extension, category and name. Sortable by size, name, kind and dates.
- **Categories** — space by Applications, Documents, Images, Videos, Audio, Archives, Developer Files, System Data and Other, plus the top file types.
- **Duplicates** — finds identical files by content (size → partial SHA-256 → full SHA-256 → optional byte-by-byte check). File names are ignored and hard links are never reported as duplicates.
- **Cleanup** — old downloads, old archives and installers, large unused files, the Trash, app caches and duplicates. Every item is reviewed before removal and goes to the Trash.
- Pause, resume and stop scans; partial results are kept.
- Light and Dark Mode, native SwiftUI controls.

## Requirements

- macOS 14 Sonoma or later
- Swift 6 toolchain: Xcode 16+ **or** Command Line Tools for Xcode 16+

## Build and run

### Without Xcode (Command Line Tools only)

```bash
xcode-select --install            # once
git clone <this repository>
cd <repository folder>
OPEN=1 bash scripts/build-app.sh  # → build/Marlia Disk Analyzer.app
```

The script builds the Swift package, wraps the executable into an `.app` bundle with its icon and `Info.plist`, and signs it ad hoc with the Hardened Runtime. Options: `CONFIG=debug`, `USE_CLT=1` (force Command Line Tools), `OPEN=1` (launch after building), `UNIVERSAL=1` (universal binary for Apple silicon and Intel), `VERSION=1.1.0` and `BUILD_NUMBER=42` (override the version in `Info.plist`).

`bash scripts/package-release.sh` then packages the built app into `build/release/`: a DMG with an Applications shortcut, a zip and `SHA256SUMS.txt`.

### With Xcode

```bash
brew install xcodegen
xcodegen generate
open MarliaDiskAnalyzer.xcodeproj   # scheme MarliaDiskAnalyzer → Run
```

The Xcode project is generated from `project.yml` and is not committed.

### Tests

```bash
cd MarliaDiskAnalyzerKit
swift test
```

### Releases

Releases are built by GitHub Actions. To publish one, push a version tag from `main`:

```bash
git tag v1.1.0
git push origin v1.1.0
```

The [Release workflow](.github/workflows/release.yml) runs the tests, builds a universal app with the version taken from the tag, and publishes a GitHub release with the DMG, the zip and checksums. The install notes come from [`.github/release-notes.md`](.github/release-notes.md), followed by an automatically generated list of changes. Running the workflow manually from the Actions tab is a dry run: it uploads the files as an artifact without creating a release.

The [CI workflow](.github/workflows/ci.yml) runs the same tests and build for every push to `main` and every pull request, and keeps the DMG as a downloadable artifact for 14 days.

## Permissions

To analyze the whole startup disk, grant **Full Disk Access**: System Settings → Privacy & Security → Full Disk Access → add *Marlia Disk Analyzer*. The app detects whether access is granted and shows a banner with a shortcut to the right settings pane. Without it, folders protected by macOS (Mail, Messages, Safari, the Trash, other apps' containers) are reported as *Hidden / System*.

Ad-hoc signed builds get a new signature on every rebuild, so macOS may ask you to grant access again.

## How it works

### Scanning

- **Parallel traversal.** Worker threads take folders from a shared depth-first stack. Each folder is read with `open(O_NOFOLLOW)` + `fdopendir`, and metadata comes from `fstatat(AT_SYMLINK_NOFOLLOW)` relative to the folder's descriptor — no full path building and no repeated system calls.
- **Accurate sizes.** Each file has a logical size (`st_size`) and the space it actually occupies (`st_blocks × 512`), which accounts for APFS compression and sparse files. Hard links are counted once.
- **No loops.** Symbolic links are never followed, and a folder whose inode was already visited is skipped. This protects against directory hard links, firmlinks and bind mounts.
- **APFS startup disk.** User data lives on the Data volume and is visible in `/` through firmlinks. The scanner follows the `/System/Volumes/*` volumes but skips `/System/Volumes/Data` itself, so every byte is counted once.
- **Responsive UI.** Threads batch their counters; the UI reads a progress snapshot 8 times per second instead of receiving an event per file.
- **Memory.** A tree node takes about 100 bytes plus its name. An optional setting groups small files into one item per category per folder to handle tens of millions of files.
- **Cache.** Results are saved in a compact binary format in `~/Library/Caches/<bundle id>/Scans` and memory-mapped on load.

### Safe cleanup

Removal is deny-by-default. An item can be removed only if it:

- is inside your home folder or your temporary folder — checked on the canonical path, so a symlink cannot point the check elsewhere;
- is outside protected locations (system folders, Keychains, Mail, Messages, Photos, iCloud Drive, app containers, Preferences, `.ssh` and more);
- belongs to the current user and is not protected by System Integrity Protection or marked immutable;
- is not your home folder itself or a standard top-level folder such as Documents or Downloads.

Every removal goes through a review sheet that shows the full path and size of each item, with a button to reveal it in Finder. The service only accepts the exact set of items you confirmed, re-checks the policy right before removing each item, skips files that changed since the analysis and moves items to the Trash. Items already in the Trash are deleted permanently only after a separate confirmation. In a duplicate group, at least one copy always stays.

### Architecture

The project is a Swift package of independent modules, with a thin app target on top:

```
.
├── App/                          App entry point, Info.plist, entitlements, icon
├── .github/workflows/            CI (tests, build) and Release (tag → GitHub release)
├── scripts/build-app.sh          Builds the .app without Xcode
├── scripts/package-release.sh    Packages the app into a DMG and a zip
├── project.yml                   XcodeGen project definition
└── MarliaDiskAnalyzerKit/
    ├── Sources/
    │   ├── DiskCore/             Models (FileNode, FileTree, FileCategory), protocols, utilities
    │   ├── DiskScanner/          Parallel POSIX scanner
    │   ├── FileAnalyzer/         Classification, categories, large-file index, file details
    │   ├── DiskVisualizer/       Sunburst and squarified Treemap layouts, hit testing
    │   ├── DuplicateFinder/      Content-based duplicate search
    │   ├── CleanupManager/       Safety policy, cleanup candidates, removal via the Trash
    │   ├── StorageManager/       Volumes, capacity, purgeable space, APFS snapshots
    │   ├── CacheManager/         Binary cache of scan results
    │   ├── PermissionManager/    Full Disk Access check, security-scoped bookmarks
    │   ├── MarliaDiskAnalyzerUI/ SwiftUI interface (MVVM with Observation)
    │   └── MarliaDiskAnalyzer/   Executable used by `swift run` and the build script
    └── Tests/                    Unit and integration tests (Swift Testing)
```

Modules depend only on `DiskCore`, not on each other. The UI receives every service through protocols in `AppDependencies`, so each one can be replaced in tests.

## Distribution and the App Sandbox

A disk analyzer cannot traverse the file system from inside the App Sandbox, even with Full Disk Access. The app is therefore built without the sandbox and is meant to be distributed with a Developer ID signature and notarization, with the Hardened Runtime enabled. The code still supports sandboxed use: folders picked in an open panel are stored as security-scoped bookmarks.

## Known limitations

- **APFS clones** (Finder copies, Photos, Xcode simulators) share blocks on disk, but each copy reports its full size. The sum of files can therefore exceed the space the volume reports as used; the Overview shows the difference as *Shared by APFS clones*. Removing a clone may free little space.
- **APFS snapshots** are not visible as files. Their count is shown in the Overview, and their space is part of *Hidden / System*.
- **Purgeable space** comes from `volumeAvailableCapacityForImportantUsage`.

## Contributing

Issues and pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MIT](LICENSE)
