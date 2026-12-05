import DiskCore
import Foundation

/// Компактный бинарный формат дерева сканирования.
///
/// JSON/PropertyList для миллионов узлов слишком медленны и раздуты, поэтому используется
/// собственный формат: заголовок + узлы в порядке pre-order.
///
/// ```
/// Header:  magic "DSKA" | version u16 | scannedAt f64 | duration f64 | flags u8 | dirCount u32 | issueCount u32
/// Node:    kind u8 | nodeFlags u8 | category u8 | nameLength u32 | name UTF-8
///          logical u64 | allocated u64 | fileCount u32 | created u32 | modified u32 | childCount u32
/// ```
/// Все числа — little-endian.
public enum BinaryTreeCodec {
    static let magic: [UInt8] = Array("DSKA".utf8)
    static let version: UInt16 = 1

    public enum DecodingError: Error, Equatable {
        case badMagic
        case unsupportedVersion(UInt16)
        case truncated
        case corrupted
    }

    // MARK: Encoding

    public static func encode(_ tree: FileTree) -> Data {
        var writer = ByteWriter()
        writer.bytes(magic)
        writer.u16(version)
        writer.f64(tree.scannedAt.timeIntervalSince1970)
        writer.f64(tree.duration)
        writer.u8(tree.isComplete ? 1 : 0)
        writer.u32(UInt32(clamping: tree.directoryCount))
        writer.u32(UInt32(clamping: tree.totalIssueCount))

        var stack: [FileNode] = [tree.root]
        while let node = stack.popLast() {
            writer.u8(node.kind.rawValue)
            writer.u8(node.flags.rawValue)
            writer.u8(node.category.rawValue)
            let name = Array(node.name.utf8)
            writer.u32(UInt32(name.count))
            writer.bytes(name)
            writer.u64(node.logicalSize)
            writer.u64(node.allocatedSize)
            writer.u32(node.fileCount)
            writer.u32(node.createdRaw)
            writer.u32(node.modifiedRaw)
            writer.u32(UInt32(node.children.count))
            // Детей кладём в обратном порядке, чтобы при чтении они шли в исходном.
            stack.append(contentsOf: node.children.reversed())
        }
        return writer.data
    }

    // MARK: Decoding

    public static func decode(_ data: Data) throws -> FileTree {
        try data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) throws -> FileTree in
            var reader = ByteReader(buffer: buffer)
            guard try reader.bytes(4) == magic else { throw DecodingError.badMagic }
            let fileVersion = try reader.u16()
            guard fileVersion == version else { throw DecodingError.unsupportedVersion(fileVersion) }
            let scannedAt = Date(timeIntervalSince1970: try reader.f64())
            let duration = try reader.f64()
            let isComplete = try reader.u8() == 1
            let directoryCount = Int(try reader.u32())
            let issueCount = Int(try reader.u32())

            // Стек: (узел, сколько детей ещё ожидается, накопленные дети)
            struct Frame { let node: FileNode; let expected: Int; var children: [FileNode] }
            var stack: [Frame] = []
            var root: FileNode?

            repeat {
                guard let kind = NodeKind(rawValue: try reader.u8()) else { throw DecodingError.corrupted }
                let flags = NodeFlags(rawValue: try reader.u8())
                guard let category = FileCategory(rawValue: try reader.u8()) else { throw DecodingError.corrupted }
                let nameLength = Int(try reader.u32())
                let name = try reader.string(nameLength)
                let node = FileNode(
                    name: name,
                    kind: kind,
                    category: category,
                    flags: flags,
                    logicalSize: try reader.u64(),
                    allocatedSize: try reader.u64(),
                    fileCount: try reader.u32(),
                    created: try reader.u32(),
                    modified: try reader.u32()
                )
                let childCount = Int(try reader.u32())

                if root == nil { root = node } else {
                    guard !stack.isEmpty else { throw DecodingError.corrupted }
                    stack[stack.count - 1].children.append(node)
                }
                stack.append(Frame(node: node, expected: childCount, children: []))
                stack[stack.count - 1].children.reserveCapacity(childCount)

                // Закрываем все завершённые кадры.
                while let top = stack.last, top.children.count == top.expected {
                    top.node.setChildren(top.children)
                    stack.removeLast()
                }
            } while !stack.isEmpty

            guard let root else { throw DecodingError.corrupted }
            return FileTree(
                root: root,
                scannedAt: scannedAt,
                duration: duration,
                isComplete: isComplete,
                issues: [],
                totalIssueCount: issueCount,
                directoryCount: directoryCount
            )
        }
    }
}

// MARK: - Byte IO

struct ByteWriter {
    private(set) var data = Data()

    init() { data.reserveCapacity(1 << 20) }

    mutating func bytes(_ value: [UInt8]) { data.append(contentsOf: value) }
    mutating func u8(_ value: UInt8) { data.append(value) }
    mutating func u16(_ value: UInt16) { append(value.littleEndian) }
    mutating func u32(_ value: UInt32) { append(value.littleEndian) }
    mutating func u64(_ value: UInt64) { append(value.littleEndian) }
    mutating func f64(_ value: Double) { append(value.bitPattern.littleEndian) }

    private mutating func append<T: FixedWidthInteger>(_ value: T) {
        withUnsafeBytes(of: value) { data.append(contentsOf: $0) }
    }
}

struct ByteReader {
    let buffer: UnsafeRawBufferPointer
    var offset = 0

    init(buffer: UnsafeRawBufferPointer) { self.buffer = buffer }

    private mutating func load<T: FixedWidthInteger>(_: T.Type) throws -> T {
        let size = MemoryLayout<T>.size
        guard offset + size <= buffer.count else { throw BinaryTreeCodec.DecodingError.truncated }
        let value = buffer.loadUnaligned(fromByteOffset: offset, as: T.self)
        offset += size
        return T(littleEndian: value)
    }

    mutating func u8() throws -> UInt8 { try load(UInt8.self) }
    mutating func u16() throws -> UInt16 { try load(UInt16.self) }
    mutating func u32() throws -> UInt32 { try load(UInt32.self) }
    mutating func u64() throws -> UInt64 { try load(UInt64.self) }
    mutating func f64() throws -> Double { Double(bitPattern: try load(UInt64.self)) }

    mutating func bytes(_ count: Int) throws -> [UInt8] {
        guard count >= 0, offset + count <= buffer.count else { throw BinaryTreeCodec.DecodingError.truncated }
        let slice = Array(buffer[offset..<(offset + count)])
        offset += count
        return slice
    }

    mutating func string(_ count: Int) throws -> String {
        guard count >= 0, offset + count <= buffer.count else { throw BinaryTreeCodec.DecodingError.truncated }
        let slice = UnsafeRawBufferPointer(rebasing: buffer[offset..<(offset + count)])
        offset += count
        return String(decoding: slice, as: UTF8.self)
    }
}
