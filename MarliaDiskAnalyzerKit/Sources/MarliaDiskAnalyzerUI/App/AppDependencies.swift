import CacheManager
import CleanupManager
import DiskCore
import DiskScanner
import DuplicateFinder
import FileAnalyzer
import PermissionManager
import StorageManager

/// Контейнер зависимостей. Все сервисы — за протоколами, поэтому в превью и UI-тестах
/// любой из них можно подменить.
public struct AppDependencies: Sendable {
    public var scanner: any DiskScanning
    public var volumes: any VolumeProviding
    public var cache: any ScanCaching
    public var permissions: any PermissionProviding
    public var duplicates: any DuplicateFinding
    public var cleanupScanner: CleanupScanner
    public var cleanupService: CleanupService
    public var bookmarks: BookmarkStore

    public init(
        scanner: any DiskScanning,
        volumes: any VolumeProviding,
        cache: any ScanCaching,
        permissions: any PermissionProviding,
        duplicates: any DuplicateFinding,
        cleanupScanner: CleanupScanner,
        cleanupService: CleanupService,
        bookmarks: BookmarkStore
    ) {
        self.scanner = scanner
        self.volumes = volumes
        self.cache = cache
        self.permissions = permissions
        self.duplicates = duplicates
        self.cleanupScanner = cleanupScanner
        self.cleanupService = cleanupService
        self.bookmarks = bookmarks
    }

    /// Боевая конфигурация.
    public static func live() -> AppDependencies {
        let policy = SafetyPolicy()
        return AppDependencies(
            scanner: FileSystemScanner(classifier: ExtensionClassifier()),
            volumes: VolumeService(),
            cache: ScanCache(),
            permissions: PermissionService(),
            duplicates: DuplicateDetector(),
            cleanupScanner: CleanupScanner(policy: policy),
            cleanupService: CleanupService(policy: policy, trash: SystemTrash()),
            bookmarks: BookmarkStore()
        )
    }
}
