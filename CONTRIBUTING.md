# Contributing

Thanks for your interest in Marlia Disk Analyzer!

## Getting started

```bash
cd MarliaDiskAnalyzerKit
swift build
swift test
```

To run the app, use `OPEN=1 bash scripts/build-app.sh` from the repository root, or generate an Xcode project with `xcodegen generate`.

## Guidelines

- **Swift 6 language mode** with strict concurrency. Keep the build free of warnings.
- **Module boundaries.** Service modules depend only on `DiskCore`. The UI talks to services through the protocols in `AppDependencies`.
- **Tests.** Add or update tests for every behavior change. Tests must only touch temporary folders created by `TemporaryDirectory` — never real user or system files.
- **Deletion safety.** Any change that can remove files must go through `SafetyPolicy` and `CleanupService`, and must be covered by tests that use a stub `FileTrashing` instead of the real Trash.
- **Performance.** The scanner must stay off the main thread and must not follow symbolic links. Avoid per-file work on the main actor.
- **UI text** is in English. Use `@ViewState` (an alias for SwiftUI's `State`) instead of `@State`; see `Components/ViewState.swift` for why.

## Pull requests

1. Fork the repository and create a branch from `main`.
2. Make your change with tests.
3. Make sure `swift test` passes and the app builds with `scripts/build-app.sh`.
4. Open a pull request describing the change and how you tested it.

## Reporting bugs

Please include your macOS version, the Swift/Xcode version (`swift --version`), what you scanned (a whole volume or a folder), and steps to reproduce. Do not attach scan results that contain private file names unless you are comfortable sharing them.
