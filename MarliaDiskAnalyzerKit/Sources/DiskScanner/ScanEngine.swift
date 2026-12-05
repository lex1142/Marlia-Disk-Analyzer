import Darwin
import DiskCore
import Foundation

/// Параллельный обходчик файловой системы.
///
/// Устройство:
/// * N рабочих потоков берут папки из общего стека (LIFO → обход в глубину,
///   очередь остаётся маленькой даже на миллионах папок);
/// * каждая папка читается через `open(O_NOFOLLOW)` + `fdopendir` + `readdir`,
///   метаданные — через `fstatat(AT_SYMLINK_NOFOLLOW)` относительно дескриптора папки:
///   без построения полных путей и без повторных обращений к ФС;
/// * символические ссылки никогда не разыменовываются, папки с уже виденным inode
///   не обходятся повторно — циклы невозможны;
/// * прогресс копится локально в потоке и сбрасывается в общий счётчик пакетами,
///   UI читает снимок по таймеру и не перерисовывается на каждый файл.
final class ScanEngine: ScanControlling, @unchecked Sendable {
    private struct WorkItem {
        let node: FileNode
        let path: String
        let context: CategoryContext
        let depth: Int
    }

    private struct SharedStats {
        var phase: ScanPhase = .running
        var files = 0
        var directories = 0
        var bytes: UInt64 = 0
        var issues = 0
        var currentPath = ""
    }

    private struct LocalStats {
        var files = 0
        var directories = 0
        var bytes: UInt64 = 0
        var issues = 0
        var lastPath = ""
        var isEmpty: Bool { files == 0 && directories == 0 && issues == 0 }
    }

    private struct SmallFileBucket {
        var logical: UInt64 = 0
        var allocated: UInt64 = 0
        var count: UInt32 = 0
        var newestModified: UInt32 = 0
    }

    // Конфигурация
    private let request: ScanRequest
    private let classifier: any FileClassifying
    private let expectedBytes: UInt64?
    private let rootPath: String
    private let rootNode: FileNode
    private let allowedDevices: Set<Int32>
    private let excludedPaths: Set<String>
    private let workerCount: Int
    private let startDate = Date()

    // Состояние очереди — под `condition`
    private let condition = NSCondition()
    private var pending: [WorkItem] = []
    private var activeWorkers = 0
    private var exitedWorkers = 0
    private var isPaused = false
    private var isCancelled = false
    private var finalTree: FileTree?
    private var waiters: [CheckedContinuation<FileTree, Never>] = []

    // Общие данные
    private let stats = Locked(SharedStats())
    private let issues = Locked([ScanIssue]())
    private let inodes = ShardedInodeSet()

    init(request: ScanRequest, classifier: any FileClassifying, expectedBytes: UInt64?) throws {
        self.request = request
        self.classifier = classifier
        self.expectedBytes = expectedBytes

        let requestedPath = request.root.path
        guard let resolved = UserPaths.realPath(requestedPath) else {
            throw ScanError.rootNotFound(requestedPath)
        }
        guard let rootInfo = lstatPath(resolved) else { throw ScanError.rootNotFound(resolved) }
        guard rootInfo.fileType == StatBits.directory else { throw ScanError.rootNotDirectory(resolved) }

        let probe = open(resolved, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard probe >= 0 else { throw ScanError.rootNotReadable(resolved, errno: errno) }
        close(probe)

        rootPath = resolved
        var devices: Set<Int32> = [rootInfo.st_dev]
        var excluded = Set(request.excludedPaths.compactMap { UserPaths.realPath($0) ?? $0 })

        // Загрузочный том APFS: «/» — запечатанный системный снимок, а пользовательские данные
        // лежат на томе Data и видны в «/» через firmlink-и (/Users, /Applications, /private …).
        // Разрешаем переходить на тома группы /System/Volumes/*, но сам /System/Volumes/Data
        // не обходим — иначе те же данные встретились бы дважды.
        if resolved == "/" {
            let volumesRoot = "/System/Volumes"
            let names = (try? FileManager.default.contentsOfDirectory(atPath: volumesRoot)) ?? []
            for name in names {
                if let info = lstatPath(volumesRoot + "/" + name) { devices.insert(info.st_dev) }
            }
            excluded.insert("/System/Volumes/Data")
        }
        allowedDevices = devices
        excludedPaths = excluded

        let cores = ProcessInfo.processInfo.activeProcessorCount
        workerCount = max(1, min(request.workerCount ?? min(cores, 8), 32))

        rootNode = FileNode(
            name: resolved,
            kind: .directory,
            category: .other,
            created: rootInfo.createdSeconds,
            modified: rootInfo.modifiedSeconds
        )
        _ = inodes.insert(device: rootInfo.st_dev, inode: rootInfo.st_ino)
        let rootContext = classifier.context(
            forDirectoryNamed: (resolved as NSString).lastPathComponent, depth: 0, parent: .none
        )
        pending.append(WorkItem(node: rootNode, path: resolved, context: rootContext, depth: 0))
    }

    func start() {
        for index in 0..<workerCount {
            let thread = Thread { [self] in workerLoop() }
            thread.name = "DiskScanner.worker.\(index)"
            thread.qualityOfService = .userInitiated
            thread.stackSize = 1 << 20
            thread.start()
        }
    }

    // MARK: ScanControlling

    func progress() -> ScanProgress {
        let snapshot = stats.current
        var fraction: Double?
        if let expectedBytes, expectedBytes > 0 {
            fraction = min(0.99, Double(snapshot.bytes) / Double(expectedBytes))
        }
        if snapshot.phase == .finished { fraction = 1 }
        return ScanProgress(
            phase: snapshot.phase,
            filesScanned: snapshot.files,
            directoriesScanned: snapshot.directories,
            allocatedBytes: snapshot.bytes,
            issueCount: snapshot.issues,
            currentPath: snapshot.currentPath,
            elapsed: Date().timeIntervalSince(startDate),
            estimatedFraction: fraction
        )
    }

    func pause() {
        condition.lock()
        defer { condition.unlock() }
        guard !isCancelled, finalTree == nil else { return }
        isPaused = true
        stats.withLock { $0.phase = .paused }
    }

    func resume() {
        condition.lock()
        defer { condition.unlock() }
        guard isPaused else { return }
        isPaused = false
        stats.withLock { if $0.phase == .paused { $0.phase = .running } }
        condition.broadcast()
    }

    func cancel() {
        condition.lock()
        defer { condition.unlock() }
        guard finalTree == nil, !isCancelled else { return }
        isCancelled = true
        isPaused = false
        condition.broadcast()
    }

    func result() async throws -> FileTree {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<FileTree, Never>) in
                condition.lock()
                if let finalTree {
                    condition.unlock()
                    continuation.resume(returning: finalTree)
                } else {
                    waiters.append(continuation)
                    condition.unlock()
                }
            }
        } onCancel: {
            self.cancel()
        }
    }

    // MARK: Worker

    private func workerLoop() {
        var local = LocalStats()
        var sinceFlush = 0

        while true {
            condition.lock()
            while !isCancelled && (isPaused || (pending.isEmpty && activeWorkers > 0)) {
                if !local.isEmpty { flush(&local) }
                condition.wait()
            }
            if isCancelled || pending.isEmpty {
                condition.unlock()
                break
            }
            let item = pending.removeLast()
            activeWorkers += 1
            condition.unlock()

            let subdirectories = autoreleasepool { scanDirectory(item, stats: &local) }

            condition.lock()
            pending.append(contentsOf: subdirectories)
            activeWorkers -= 1
            if !subdirectories.isEmpty || (activeWorkers == 0 && pending.isEmpty) {
                condition.broadcast()
            }
            condition.unlock()

            sinceFlush += 1
            if sinceFlush >= 64 || local.files >= 4096 {
                flush(&local)
                sinceFlush = 0
            }
        }
        flush(&local)
        workerDidExit()
    }

    private func flush(_ local: inout LocalStats) {
        let snapshot = local
        stats.withLock {
            $0.files += snapshot.files
            $0.directories += snapshot.directories
            $0.bytes &+= snapshot.bytes
            $0.issues += snapshot.issues
            if !snapshot.lastPath.isEmpty { $0.currentPath = snapshot.lastPath }
        }
        local = LocalStats()
    }

    private func workerDidExit() {
        condition.lock()
        exitedWorkers += 1
        let isLast = exitedWorkers == workerCount
        let cancelled = isCancelled
        condition.unlock()
        guard isLast else { return }

        stats.withLock { $0.phase = .finalizing }
        rootNode.recomputeAggregates()
        let recorded = issues.current
        let snapshot = stats.current
        let tree = FileTree(
            root: rootNode,
            scannedAt: Date(),
            duration: Date().timeIntervalSince(startDate),
            isComplete: !cancelled,
            issues: recorded,
            totalIssueCount: snapshot.issues,
            directoryCount: snapshot.directories
        )
        stats.withLock { $0.phase = cancelled ? .cancelled : .finished }

        condition.lock()
        finalTree = tree
        let pendingWaiters = waiters
        waiters.removeAll()
        condition.unlock()
        for waiter in pendingWaiters { waiter.resume(returning: tree) }
    }

    // MARK: Directory scanning

    private func recordIssue(path: String, code: Int32, stats local: inout LocalStats) {
        local.issues += 1
        let limit = request.maxRecordedIssues
        issues.withLock { list in
            if list.count < limit { list.append(ScanIssue(path: path, errno: code)) }
        }
    }

    private func scanDirectory(_ item: WorkItem, stats local: inout LocalStats) -> [WorkItem] {
        local.directories += 1
        local.lastPath = item.path

        let fd = open(item.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else {
            let code = errno
            item.node.insertFlags(.inaccessible)
            recordIssue(path: item.path, code: code, stats: &local)
            return []
        }
        guard let directory = fdopendir(fd) else {
            let code = errno
            close(fd)
            item.node.insertFlags(.inaccessible)
            recordIssue(path: item.path, code: code, stats: &local)
            return []
        }
        defer { closedir(directory) }

        let threshold = request.smallFileGroupingThreshold
        let pathPrefix = item.path == "/" ? "/" : item.path + "/"
        var children: [FileNode] = []
        var subdirectories: [WorkItem] = []
        var buckets = [SmallFileBucket](repeating: SmallFileBucket(), count: FileCategory.allCases.count)
        var info = stat()

        while let entry = readdir(directory) {
            let namePointer = DirectoryEntry.namePointer(entry)
            let nameLength = Int(entry.pointee.d_namlen)
            if DirectoryEntry.isDotOrDotDot(namePointer, length: nameLength) { continue }

            let name = String(
                decoding: UnsafeRawBufferPointer(start: namePointer, count: nameLength),
                as: UTF8.self
            )
            guard fstatat(fd, namePointer, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                recordIssue(path: pathPrefix + name, code: errno, stats: &local)
                continue
            }

            var flags: NodeFlags = []
            if name.utf8.first == 0x2E || info.st_flags & StatBits.ufHidden != 0 { flags.insert(.hidden) }
            if info.st_flags & (StatBits.sfRestricted | StatBits.sfImmutable | StatBits.ufImmutable) != 0 {
                flags.insert(.restricted)
            }

            switch info.fileType {
            case StatBits.directory:
                let childPath = pathPrefix + name
                let context = classifier.context(forDirectoryNamed: name, depth: item.depth + 1, parent: item.context)
                if Self.packageExtensions.contains((name as NSString).pathExtension.lowercased()) {
                    flags.insert(.package)
                }
                var descend = true
                if request.stayOnVolume && !allowedDevices.contains(info.st_dev) {
                    flags.insert(.mountPoint)
                    descend = false
                } else if excludedPaths.contains(childPath) {
                    flags.insert(.mountPoint)
                    descend = false
                } else if !inodes.insert(device: info.st_dev, inode: info.st_ino) {
                    // Уже обходили эту папку другим путём: firmlink, жёсткая ссылка на папку, bind-mount.
                    flags.insert(.hardLinkRepeat)
                    descend = false
                }
                let node = FileNode(
                    name: name,
                    kind: .directory,
                    category: context.forcedCategory ?? .other,
                    flags: flags,
                    created: info.createdSeconds,
                    modified: info.modifiedSeconds
                )
                children.append(node)
                if descend {
                    subdirectories.append(WorkItem(node: node, path: childPath, context: context, depth: item.depth + 1))
                }

            case StatBits.regular:
                let logical = info.logicalBytes
                let allocated = info.allocatedBytes
                if info.st_flags & StatBits.ufCompressed != 0 {
                    flags.insert(.compressed)
                } else if logical > allocated &+ 1_048_576 {
                    flags.insert(.sparse)
                }
                if info.st_nlink > 1 && !inodes.insert(device: info.st_dev, inode: info.st_ino) {
                    flags.insert(.hardLinkRepeat)
                }
                let category = classifier.category(forFileNamed: name, context: item.context)
                local.files += 1
                if !flags.contains(.hardLinkRepeat) { local.bytes &+= allocated }

                if threshold > 0 && allocated < threshold && !flags.contains(.hardLinkRepeat) {
                    var bucket = buckets[Int(category.rawValue)]
                    bucket.logical &+= logical
                    bucket.allocated &+= allocated
                    bucket.count &+= 1
                    bucket.newestModified = max(bucket.newestModified, info.modifiedSeconds)
                    buckets[Int(category.rawValue)] = bucket
                } else {
                    children.append(FileNode(
                        name: name,
                        kind: .file,
                        category: category,
                        flags: flags,
                        logicalSize: logical,
                        allocatedSize: allocated,
                        fileCount: 1,
                        created: info.createdSeconds,
                        modified: info.modifiedSeconds
                    ))
                }

            case StatBits.symlink:
                // Ссылки не разыменовываются: учитывается только сама ссылка.
                local.files += 1
                children.append(FileNode(
                    name: name,
                    kind: .symlink,
                    category: item.context.forcedCategory ?? .other,
                    flags: flags,
                    logicalSize: info.logicalBytes,
                    allocatedSize: info.allocatedBytes,
                    fileCount: 1,
                    created: info.createdSeconds,
                    modified: info.modifiedSeconds
                ))

            default:
                local.files += 1
                children.append(FileNode(
                    name: name,
                    kind: .other,
                    category: .systemData,
                    flags: flags,
                    fileCount: 1,
                    created: info.createdSeconds,
                    modified: info.modifiedSeconds
                ))
            }
        }

        for category in FileCategory.allCases {
            let bucket = buckets[Int(category.rawValue)]
            guard bucket.count > 0 else { continue }
            children.append(FileNode(
                name: "\(bucket.count) small \(category.title.lowercased()) files",
                kind: .aggregate,
                category: category,
                logicalSize: bucket.logical,
                allocatedSize: bucket.allocated,
                fileCount: bucket.count,
                modified: bucket.newestModified
            ))
        }

        item.node.setChildren(children)
        return subdirectories
    }

    private static let packageExtensions: Set<String> = [
        "app", "appex", "framework", "bundle", "plugin", "kext", "xpc",
        "photoslibrary", "musiclibrary", "tvlibrary", "imovielibrary", "fcpbundle",
        "xcarchive", "xcodeproj", "xcworkspace", "playground", "rtfd", "pages", "numbers", "key",
        "sparsebundle", "logicx", "band",
    ]
}

/// Публичная точка входа модуля.
public struct FileSystemScanner: DiskScanning {
    private let classifier: any FileClassifying

    public init(classifier: any FileClassifying = NullClassifier()) {
        self.classifier = classifier
    }

    public func startScan(_ request: ScanRequest, expectedBytes: UInt64? = nil) throws -> any ScanControlling {
        let engine = try ScanEngine(request: request, classifier: classifier, expectedBytes: expectedBytes)
        engine.start()
        return engine
    }

    /// Удобный синхронный-в-стиле вызов: сканирует и дожидается результата.
    public func scan(_ request: ScanRequest) async throws -> FileTree {
        let handle = try startScan(request, expectedBytes: nil)
        return try await handle.result()
    }
}
