import Darwin
import DiskCore

/// Константы `sys/stat.h`. Объявлены явно: часть макросов импортируется в Swift
/// с разными целочисленными типами, а здесь нужна предсказуемость.
enum StatBits {
    static let typeMask: UInt32 = 0o170000
    static let directory: UInt32 = 0o040000
    static let regular: UInt32 = 0o100000
    static let symlink: UInt32 = 0o120000

    static let ufImmutable: UInt32 = 0x0000_0002
    static let ufCompressed: UInt32 = 0x0000_0020
    static let ufHidden: UInt32 = 0x0000_8000
    static let sfImmutable: UInt32 = 0x0002_0000
    static let sfRestricted: UInt32 = 0x0008_0000   // System Integrity Protection
}

/// Идентификатор inode в пределах всей системы.
struct InodeKey: Hashable, Sendable {
    let device: Int32
    let inode: UInt64
}

/// Множество inode, разбитое на шарды с отдельными блокировками, чтобы рабочие потоки
/// сканера не конкурировали за одну блокировку.
///
/// Используется для:
/// * учёта жёстких ссылок — занятое место файла считается один раз;
/// * защиты от циклов и повторного обхода (жёсткие ссылки на папки в HFS+,
///   firmlink-и APFS, bind-монтирования).
final class ShardedInodeSet: @unchecked Sendable {
    private static let shardCount = 32
    private let shards: [Locked<Set<InodeKey>>]

    init() {
        shards = (0..<Self.shardCount).map { _ in Locked(Set<InodeKey>()) }
    }

    /// Возвращает `true`, если inode встречен впервые.
    func insert(device: Int32, inode: UInt64) -> Bool {
        let key = InodeKey(device: device, inode: inode)
        // Фибоначчиево хеширование: старшие 5 бит произведения дают номер шарда 0…31.
        let index = Int(truncatingIfNeeded: (inode &* 0x9E37_79B9_7F4A_7C15) >> 59)
        let shard = shards[index]
        return shard.withLock { $0.insert(key).inserted }
    }
}

enum DirectoryEntry {
    /// Смещение поля `d_name` в `struct dirent`, вычисляется один раз.
    static let nameOffset: Int = MemoryLayout<dirent>.offset(of: \dirent.d_name) ?? 21

    @inline(__always)
    static func namePointer(_ entry: UnsafeMutablePointer<dirent>) -> UnsafePointer<CChar> {
        UnsafeRawPointer(entry).advanced(by: nameOffset).assumingMemoryBound(to: CChar.self)
    }

    @inline(__always)
    static func isDotOrDotDot(_ name: UnsafePointer<CChar>, length: Int) -> Bool {
        (length == 1 && name[0] == 0x2E) || (length == 2 && name[0] == 0x2E && name[1] == 0x2E)
    }
}

/// `lstat` с удобным Swift-интерфейсом.
func lstatPath(_ path: String) -> stat? {
    var info = stat()
    return lstat(path, &info) == 0 ? info : nil
}

extension stat {
    var fileType: UInt32 { UInt32(st_mode) & StatBits.typeMask }
    var allocatedBytes: UInt64 { UInt64(max(st_blocks, 0)) &* 512 }
    var logicalBytes: UInt64 { UInt64(max(st_size, 0)) }
    var createdSeconds: UInt32 { UInt32(clamping: st_birthtimespec.tv_sec) }
    var modifiedSeconds: UInt32 { UInt32(clamping: st_mtimespec.tv_sec) }
}
