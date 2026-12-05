import DiskCore
import DuplicateFinder
import Foundation
import Testing
import TestSupport

/// Хешер-обёртка, считающая вызовы: проверяем, что лишние файлы не читаются.
final class CountingHasher: FileHashing, @unchecked Sendable {
    private let base = SHA256FileHasher(chunkSize: 4_096, edgeSize: 1_024)
    let partialCalls = Locked(Set<String>())
    let fullCalls = Locked(Set<String>())

    func partialHash(path: String, size: UInt64) throws -> Data {
        partialCalls.withLock { _ = $0.insert(path) }
        return try base.partialHash(path: path, size: size)
    }

    func fullHash(path: String) throws -> Data {
        fullCalls.withLock { _ = $0.insert(path) }
        return try base.fullHash(path: path)
    }

    func contentsEqual(_ lhs: String, _ rhs: String) throws -> Bool {
        try base.contentsEqual(lhs, rhs)
    }
}

@Suite("DuplicateFinder")
struct DuplicateFinderTests {
    private func candidates(_ dir: TemporaryDirectory, _ paths: [String]) throws -> [DuplicateCandidate] {
        try paths.map { relative in
            let path = dir.resolve(relative)
            let size = try FileManager.default.attributesOfItem(atPath: path)[.size] as! NSNumber
            return DuplicateCandidate(path: path, size: size.uint64Value)
        }
    }

    private let options = DuplicateSearchOptions(minimumSize: 1, verifyByteByByte: false, concurrency: 2)

    @Test("Одинаковое содержимое с разными именами — дубликаты")
    func findsByContent() async throws {
        let dir = try TemporaryDirectory()
        try dir.makeFile("a/photo.jpg", size: 50_000, seed: 1)
        try dir.makeFile("b/copy of photo.jpg", size: 50_000, seed: 1)
        try dir.makeFile("c/other-name.bin", size: 50_000, seed: 1)
        try dir.makeFile("d/different.jpg", size: 50_000, seed: 2)

        let groups = try await DuplicateDetector().findDuplicates(
            in: candidates(dir, ["a/photo.jpg", "b/copy of photo.jpg", "c/other-name.bin", "d/different.jpg"]),
            options: options
        )
        #expect(groups.count == 1)
        #expect(groups[0].files.count == 3)
        #expect(groups[0].reclaimableBytes == 100_000)
        #expect(groups[0].id.count == 64) // hex SHA-256
    }

    @Test("Одинаковые имена с разным содержимым — не дубликаты")
    func sameNameDifferentContent() async throws {
        let dir = try TemporaryDirectory()
        try dir.makeFile("x/report.pdf", size: 10_000, seed: 3)
        try dir.makeFile("y/report.pdf", size: 10_000, seed: 4)
        let groups = try await DuplicateDetector().findDuplicates(
            in: candidates(dir, ["x/report.pdf", "y/report.pdf"]), options: options
        )
        #expect(groups.isEmpty)
    }

    @Test("Одинаковые начало и конец, разная середина — частичный хеш совпал, полный отсёк")
    func partialCollisionRejectedByFullHash() async throws {
        let dir = try TemporaryDirectory()
        let a = try dir.makeFile("a.bin", size: 100_000, seed: 9)
        // Копия с одним инвертированным байтом в середине.
        var data = try Data(contentsOf: URL(fileURLWithPath: a))
        data[50_000] ^= 0xFF
        try data.write(to: URL(fileURLWithPath: dir.resolve("b.bin")))

        let hasher = CountingHasher()
        let groups = try await DuplicateDetector(hasher: hasher).findDuplicates(
            in: candidates(dir, ["a.bin", "b.bin"]), options: options
        )
        #expect(groups.isEmpty)
        #expect(hasher.fullCalls.current.count == 2)
    }

    @Test("Файлы уникального размера не читаются вообще")
    func uniqueSizesNotHashed() async throws {
        let dir = try TemporaryDirectory()
        try dir.makeFile("1.bin", size: 1_000)
        try dir.makeFile("2.bin", size: 2_000)
        try dir.makeFile("3.bin", size: 3_000)
        let hasher = CountingHasher()
        let groups = try await DuplicateDetector(hasher: hasher).findDuplicates(
            in: candidates(dir, ["1.bin", "2.bin", "3.bin"]), options: options
        )
        #expect(groups.isEmpty)
        #expect(hasher.partialCalls.current.isEmpty)
        #expect(hasher.fullCalls.current.isEmpty)
    }

    @Test("Жёсткие ссылки на один inode — не дубликаты")
    func hardLinksAreNotDuplicates() async throws {
        let dir = try TemporaryDirectory()
        try dir.makeFile("original.bin", size: 20_000, seed: 5)
        try dir.makeHardLink(from: "original.bin", to: "link.bin")
        let groups = try await DuplicateDetector().findDuplicates(
            in: candidates(dir, ["original.bin", "link.bin"]), options: options
        )
        #expect(groups.isEmpty)
    }

    @Test("Минимальный размер отсекает мелкие файлы")
    func minimumSize() async throws {
        let dir = try TemporaryDirectory()
        try dir.makeFile("a", size: 500, seed: 1)
        try dir.makeFile("b", size: 500, seed: 1)
        let groups = try await DuplicateDetector().findDuplicates(
            in: candidates(dir, ["a", "b"]),
            options: DuplicateSearchOptions(minimumSize: 1_000)
        )
        #expect(groups.isEmpty)
    }

    @Test("Побайтовая проверка подтверждает настоящие дубликаты")
    func byteByByteVerification() async throws {
        let dir = try TemporaryDirectory()
        try dir.makeFile("a", size: 70_000, seed: 8)
        try dir.makeFile("b", size: 70_000, seed: 8)
        let groups = try await DuplicateDetector().findDuplicates(
            in: candidates(dir, ["a", "b"]),
            options: DuplicateSearchOptions(minimumSize: 1, verifyByteByByte: true)
        )
        #expect(groups.count == 1)
    }

    @Test("Пустые файлы не считаются дубликатами")
    func emptyFilesIgnored() async throws {
        let dir = try TemporaryDirectory()
        try dir.makeFile("e1", size: 0)
        try dir.makeFile("e2", size: 0)
        let groups = try await DuplicateDetector().findDuplicates(
            in: candidates(dir, ["e1", "e2"]), options: DuplicateSearchOptions(minimumSize: 0)
        )
        #expect(groups.isEmpty)
    }

    @Test("Удалённый после сканирования файл пропускается без ошибки")
    func vanishedFileSkipped() async throws {
        let dir = try TemporaryDirectory()
        try dir.makeFile("a", size: 5_000, seed: 1)
        try dir.makeFile("b", size: 5_000, seed: 1)
        try dir.makeFile("c", size: 5_000, seed: 1)
        let list = try candidates(dir, ["a", "b", "c"])
        try FileManager.default.removeItem(atPath: dir.resolve("c"))
        let groups = try await DuplicateDetector().findDuplicates(in: list, options: options)
        #expect(groups.first?.files.count == 2)
    }

    @Test("Отмена прерывает поиск")
    func cancellation() async throws {
        let dir = try TemporaryDirectory()
        var paths: [String] = []
        for index in 0..<40 {
            try dir.makeFile("f\(index)", size: 200_000, seed: UInt8(index % 2))
            paths.append("f\(index)")
        }
        let list = try candidates(dir, paths)
        let task = Task { try await DuplicateDetector().findDuplicates(in: list, options: options) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test("SHA-256 совпадает с эталоном")
    func knownDigest() throws {
        let dir = try TemporaryDirectory()
        let path = dir.resolve("abc.txt")
        FileManager.default.createFile(atPath: path, contents: Data("abc".utf8))
        let digest = try SHA256FileHasher().fullHash(path: path).map { String(format: "%02x", $0) }.joined()
        #expect(digest == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }
}
