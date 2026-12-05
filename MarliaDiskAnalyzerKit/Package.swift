// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MarliaDiskAnalyzerKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "MarliaDiskAnalyzerUI", targets: ["MarliaDiskAnalyzerUI"]),
        .library(name: "DiskCore", targets: ["DiskCore"]),
        .library(name: "DiskScanner", targets: ["DiskScanner"]),
        .library(name: "FileAnalyzer", targets: ["FileAnalyzer"]),
        .library(name: "DiskVisualizer", targets: ["DiskVisualizer"]),
        .library(name: "DuplicateFinder", targets: ["DuplicateFinder"]),
        .library(name: "CleanupManager", targets: ["CleanupManager"]),
        .library(name: "StorageManager", targets: ["StorageManager"]),
        .library(name: "CacheManager", targets: ["CacheManager"]),
        .library(name: "PermissionManager", targets: ["PermissionManager"]),
        // `swift run MarliaDiskAnalyzer` — быстрый запуск без Xcode (без .app-бандла).
        .executable(name: "MarliaDiskAnalyzer", targets: ["MarliaDiskAnalyzer"]),
    ],
    targets: [
        // MARK: Domain
        .target(name: "DiskCore"),

        // MARK: Services
        .target(name: "DiskScanner", dependencies: ["DiskCore"]),
        .target(name: "FileAnalyzer", dependencies: ["DiskCore"]),
        .target(name: "DiskVisualizer", dependencies: ["DiskCore"]),
        .target(name: "DuplicateFinder", dependencies: ["DiskCore"]),
        .target(name: "CleanupManager", dependencies: ["DiskCore"]),
        .target(name: "StorageManager", dependencies: ["DiskCore"]),
        .target(name: "CacheManager", dependencies: ["DiskCore"]),
        .target(name: "PermissionManager"),

        // MARK: UI
        .target(
            name: "MarliaDiskAnalyzerUI",
            dependencies: [
                "DiskCore", "DiskScanner", "FileAnalyzer", "DiskVisualizer",
                "DuplicateFinder", "CleanupManager", "StorageManager",
                "CacheManager", "PermissionManager",
            ]
        ),
        .executableTarget(name: "MarliaDiskAnalyzer", dependencies: ["MarliaDiskAnalyzerUI"]),

        // MARK: Tests
        .target(name: "TestSupport", dependencies: ["DiskCore"], path: "Tests/TestSupport"),
        .testTarget(name: "DiskCoreTests", dependencies: ["DiskCore", "TestSupport"]),
        .testTarget(name: "DiskScannerTests", dependencies: ["DiskCore", "DiskScanner", "FileAnalyzer", "TestSupport"]),
        .testTarget(name: "FileAnalyzerTests", dependencies: ["DiskCore", "FileAnalyzer", "TestSupport"]),
        .testTarget(name: "DiskVisualizerTests", dependencies: ["DiskCore", "DiskVisualizer", "TestSupport"]),
        .testTarget(name: "DuplicateFinderTests", dependencies: ["DiskCore", "DuplicateFinder", "TestSupport"]),
        .testTarget(name: "CleanupManagerTests", dependencies: ["DiskCore", "CleanupManager", "TestSupport"]),
        .testTarget(name: "CacheManagerTests", dependencies: ["DiskCore", "CacheManager", "TestSupport"]),
        .testTarget(
            name: "IntegrationTests",
            dependencies: [
                "DiskCore", "DiskScanner", "FileAnalyzer", "DuplicateFinder",
                "CleanupManager", "CacheManager", "TestSupport",
            ]
        ),
    ],
    swiftLanguageModes: [.v6]
)
