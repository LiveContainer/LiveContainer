import Foundation
import CryptoKit

/// zlib's CRC-32 (polynomial 0xEDB88320), table driven.
public struct CRC32 {
    private static let table: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }
    public private(set) var value: UInt32 = 0
    public init() {}

    public mutating func update(_ data: Data) {
        var c = ~value
        data.withUnsafeBytes { (buf: UnsafeRawBufferPointer) in
            Self.table.withUnsafeBufferPointer { t in
                for b in buf { c = t[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
            }
        }
        value = ~c
    }
}

public struct ZipSummary: Equatable {
    public let sha256: String
    public let size: Int64
    public let files: Int
}

/// `zip-store-v1` (docs/SYNC.md section 3): STORED entries sorted by UTF-8 path bytes, fixed header fields,
/// sizes and CRC in the local header, ZIP64 only when needed.
public enum ZipStore {
    static let chunk = 1 << 20
    public static let maxTotal: Int64 = 16 << 30

    /// Writes `files` (any order; sorted here) to `dest`. `limit` is the ZIP64 threshold, lowered only by tests.
    @discardableResult
    public static func write(_ files: [LocalFile], to dest: URL, limit: Int64 = 0xFFFF_FFFF, entryLimit: Int = 0xFFFF) throws -> ZipSummary {
        let files = files.sorted { utf8Less($0.path, $1.path) }
        FileManager.default.createFile(atPath: dest.path, contents: nil)
        let out = try FileHandle(forWritingTo: dest)
        defer { try? out.close() }
        var hasher = SHA256()
        var offset: Int64 = 0
        var total: Int64 = 0
        func emit(_ d: Data) throws {
            try out.write(contentsOf: d)
            hasher.update(data: d)
            offset += Int64(d.count)
        }
        var central = Data()
        for f in files {
            guard f.path.utf8.count <= Int(UInt16.max) else { throw SyncError.unsafeZip("name is too long") }
            // pass 1: CRC and real size
            var crc = CRC32()
            var size: Int64 = 0
            try readChunks(f.url) { crc.update($0); size += Int64($0.count) }
            guard size <= maxTotal - total else { throw SyncError.unsafeZip("larger than 16 GiB") }
            total += size
            let name = Data(f.path.utf8)
            let big = size >= limit
            let localOffset = offset
            let bigOffset = localOffset >= limit
            var local = Data()
            local.le32(0x0403_4B50)
            local.le16(big || bigOffset ? 45 : 20) // same as the Rust writer: 45 in both headers for a ZIP64 entry
            local.le16(0x0800)
            local.le16(0)        // method STORED
            local.le16(0x0000)   // time
            local.le16(0x0021)   // date 1980-01-01
            local.le32(crc.value)
            local.le32(big ? 0xFFFF_FFFF : UInt32(size))
            local.le32(big ? 0xFFFF_FFFF : UInt32(size))
            local.le16(UInt16(name.count))
            local.le16(big ? 20 : 0)
            local.append(name)
            if big {
                local.le16(0x0001); local.le16(16); local.le64(UInt64(size)); local.le64(UInt64(size))
            }
            try emit(local)
            // pass 2: data
            var written: Int64 = 0
            try readChunks(f.url) { try emit($0); written += Int64($0.count) }
            guard written == size else { throw SyncError.io("\(f.path) changed while zipping") }

            var extra = Data()
            if big { extra.le64(UInt64(size)); extra.le64(UInt64(size)) }
            if bigOffset { extra.le64(UInt64(localOffset)) }
            central.le32(0x0201_4B50)
            central.le16(0x0314)
            central.le16(extra.isEmpty ? 20 : 45)
            central.le16(0x0800)
            central.le16(0)
            central.le16(0x0000)
            central.le16(0x0021)
            central.le32(crc.value)
            central.le32(big ? 0xFFFF_FFFF : UInt32(size))
            central.le32(big ? 0xFFFF_FFFF : UInt32(size))
            central.le16(UInt16(name.count))
            central.le16(extra.isEmpty ? 0 : UInt16(extra.count + 4))
            central.le16(0)      // comment
            central.le16(0)      // disk
            central.le16(0)      // internal attrs
            central.le32(0)      // external attrs
            central.le32(bigOffset ? 0xFFFF_FFFF : UInt32(localOffset))
            central.append(name)
            if !extra.isEmpty { central.le16(0x0001); central.le16(UInt16(extra.count)); central.append(extra) }
        }
        let cdOffset = offset
        let cdSize = Int64(central.count)
        try emit(central)
        let count = files.count
        let zip64 = count >= entryLimit || cdOffset >= limit || cdSize >= limit
        var tail = Data()
        if zip64 {
            let recordOffset = offset
            tail.le32(0x0606_4B50)
            tail.le64(44)
            tail.le16(0x0314)
            tail.le16(45)
            tail.le32(0); tail.le32(0)
            tail.le64(UInt64(count)); tail.le64(UInt64(count))
            tail.le64(UInt64(cdSize)); tail.le64(UInt64(cdOffset))
            tail.le32(0x0706_4B50)
            tail.le32(0)
            tail.le64(UInt64(recordOffset))
            tail.le32(1)
        }
        tail.le32(0x0605_4B50)
        tail.le16(0); tail.le16(0)
        let n16 = UInt16(clamping: count >= entryLimit ? 0xFFFF : count)
        tail.le16(n16); tail.le16(n16)
        tail.le32(cdSize >= limit ? 0xFFFF_FFFF : UInt32(cdSize))
        tail.le32(cdOffset >= limit ? 0xFFFF_FFFF : UInt32(cdOffset))
        tail.le16(0)
        try emit(tail)
        return ZipSummary(sha256: hex(Data(hasher.finalize())), size: offset, files: count)
    }

    struct Entry {
        let name: String
        let crc: UInt32
        let size: Int64
        let offset: Int64
        let centralOffset: Int64
    }

    /// Validates the whole archive (section 3 reader rules), then extracts it into `dest` (created).
    /// Returns the extracted paths.
    @discardableResult
    public static func extract(_ zip: URL, to dest: URL, globs: GlobSet) throws -> [String] {
        let fh = try FileHandle(forReadingFrom: zip)
        defer { try? fh.close() }
        let entries = try readCentral(fh, globs: globs)
        let fm = FileManager.default
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)
        for e in entries {
            try fh.seek(toOffset: UInt64(e.offset))
            let h = try fh.readExactly(30)
            guard h.u32(0) == 0x0403_4B50, h.u16(8) == 0 else { throw SyncError.unsafeZip("bad local header for \(e.name)") }
            let skip = Int(h.u16(26)) + Int(h.u16(28))
            guard Int64(skip) <= e.centralOffset - e.offset - 30 - e.size,
                  h.u16(6) & 1 == 0, h.u32(14) == e.crc,
                  try fh.readExactly(Int(h.u16(26))) == Data(e.name.utf8) else {
                throw SyncError.unsafeZip("inconsistent local header")
            }
            try fh.seek(toOffset: UInt64(e.offset) + 30 + UInt64(skip))
            let target = dest.appendingPathComponent(e.name)
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            fm.createFile(atPath: target.path, contents: nil)
            let out = try FileHandle(forWritingTo: target)
            var crc = CRC32()
            var left = e.size
            do {
                while left > 0 {
                    let d = try fh.readExactly(Int(min(Int64(chunk), left)))
                    crc.update(d)
                    try out.write(contentsOf: d)
                    left -= Int64(d.count)
                }
                try out.close()
            } catch {
                try? out.close()
                throw error
            }
            guard crc.value == e.crc else { throw SyncError.unsafeZip("CRC mismatch in \(e.name)") }
        }
        return entries.map(\.name)
    }

    /// Entry names of a valid archive, without extracting.
    public static func list(_ zip: URL, globs: GlobSet) throws -> [String] {
        let fh = try FileHandle(forReadingFrom: zip)
        defer { try? fh.close() }
        return try readCentral(fh, globs: globs).map(\.name)
    }

    static func readCentral(_ fh: FileHandle, globs: GlobSet) throws -> [Entry] {
        func integer(_ value: UInt64) throws -> Int64 {
            guard let result = Int64(exactly: value) else { throw SyncError.unsafeZip("ZIP64 integer overflow") }
            return result
        }
        let fileSize = Int64(try fh.seekToEnd())
        guard fileSize >= 22 else { throw SyncError.unsafeZip("too small") }
        try fh.seek(toOffset: UInt64(fileSize - 22))
        let eocd = try fh.readExactly(22)
        guard eocd.u32(0) == 0x0605_4B50 else { throw SyncError.unsafeZip("no end record (comments are not allowed)") }
        var count = Int64(eocd.u16(10))
        var cdSize = Int64(eocd.u32(12))
        var cdOffset = Int64(eocd.u32(16))
        if count == 0xFFFF || cdSize == 0xFFFF_FFFF || cdOffset == 0xFFFF_FFFF {
            guard fileSize >= 42 else { throw SyncError.unsafeZip("missing ZIP64 locator") }
            try fh.seek(toOffset: UInt64(fileSize - 42))
            let loc = try fh.readExactly(20)
            guard loc.u32(0) == 0x0706_4B50 else { throw SyncError.unsafeZip("missing ZIP64 locator") }
            try fh.seek(toOffset: loc.u64(8))
            let rec = try fh.readExactly(56)
            guard rec.u32(0) == 0x0606_4B50 else { throw SyncError.unsafeZip("bad ZIP64 end record") }
            count = try integer(rec.u64(32))
            cdSize = try integer(rec.u64(40))
            cdOffset = try integer(rec.u64(48))
        }
        guard cdOffset <= fileSize, cdSize <= fileSize - cdOffset, count <= cdSize / 46 else {
            throw SyncError.unsafeZip("bad central directory")
        }
        try fh.seek(toOffset: UInt64(cdOffset))
        let cd = try fh.readExactly(Int(cdSize))
        var entries = [Entry]()
        var names = Set<[UInt8]>()
        var folded = Set<String>()
        var total: Int64 = 0
        var p = 0
        for _ in 0..<count {
            guard p + 46 <= cd.count, cd.u32(p) == 0x0201_4B50 else { throw SyncError.unsafeZip("bad central entry") }
            let method = cd.u16(p + 10)
            let flags = cd.u16(p + 8)
            let crc = cd.u32(p + 16)
            var csize = Int64(cd.u32(p + 20))
            var usize = Int64(cd.u32(p + 24))
            let nameLen = Int(cd.u16(p + 28)), extraLen = Int(cd.u16(p + 30)), commentLen = Int(cd.u16(p + 32))
            var offset = Int64(cd.u32(p + 42))
            guard p + 46 + nameLen + extraLen + commentLen <= cd.count else { throw SyncError.unsafeZip("bad central entry") }
            let nameBytes = [UInt8](cd[(cd.startIndex + p + 46)..<(cd.startIndex + p + 46 + nameLen)])
            // ZIP64 extended info: only the fields that are 0xFFFFFFFF, in order usize, csize, offset
            var x = p + 46 + nameLen
            let xEnd = x + extraLen
            while x + 4 <= xEnd {
                let id = cd.u16(x), len = Int(cd.u16(x + 2))
                guard len <= xEnd - x - 4 else { throw SyncError.unsafeZip("truncated extra field") }
                if id == 1 {
                    var q = x + 4
                    func next() throws -> Int64 {
                        guard q + 8 <= x + 4 + len else { throw SyncError.unsafeZip("truncated ZIP64 extra field") }
                        defer { q += 8 }
                        return try integer(cd.u64(q))
                    }
                    if usize == 0xFFFF_FFFF { usize = try next() }
                    if csize == 0xFFFF_FFFF { csize = try next() }
                    if offset == 0xFFFF_FFFF { offset = try next() }
                }
                x += 4 + len
            }
            p += 46 + nameLen + extraLen + commentLen

            guard method == 0 else { throw SyncError.unsafeZip("compression method \(method)") }
            guard csize == usize, offset <= cdOffset, cdOffset - offset >= 30,
                  usize <= cdOffset - offset - 30, flags & 1 == 0 else {
                throw SyncError.unsafeZip("bad sizes or encrypted entry")
            }
            guard let name = String(bytes: nameBytes, encoding: .utf8), !name.isEmpty else { throw SyncError.unsafeZip("name is not UTF-8") }
            guard !name.hasPrefix("/"), !nameBytes.contains(0), !name.contains("\\"),
                  !name.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0 == ".." || $0 == "." || $0.isEmpty })
            else { throw SyncError.unsafeZip("unsafe path \(name)") }
            guard names.insert(nameBytes).inserted else { throw SyncError.unsafeZip("duplicate \(name)") }
            guard folded.insert(name.precomposedStringWithCanonicalMapping.lowercased()).inserted else {
                throw SyncError.unsafeZip("names collide ignoring case: \(name)")
            }
            guard globs.matches(name) else { throw SyncError.unsafeZip("\(name) is not in the synced file set") }
            guard usize <= maxTotal - total else { throw SyncError.unsafeZip("larger than 16 GiB") }
            total += usize
            entries.append(Entry(name: name, crc: crc, size: usize, offset: offset, centralOffset: cdOffset))
        }
        return entries
    }

    static func readChunks(_ url: URL, _ body: (Data) throws -> Void) throws {
        let fh = try FileHandle(forReadingFrom: url)
        defer { try? fh.close() }
        while true {
            let d = try fh.read(upToCount: chunk) ?? Data()
            if d.isEmpty { return }
            try body(d)
        }
    }
}

/// sha256 and size of a file, streamed.
public func fileSHA256(_ url: URL) throws -> (sha256: String, size: Int64) {
    var h = SHA256()
    var size: Int64 = 0
    try ZipStore.readChunks(url) { h.update(data: $0); size += Int64($0.count) }
    return (hex(Data(h.finalize())), size)
}

extension Data {
    mutating func le16(_ v: UInt16) { Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) } }
    mutating func le32(_ v: UInt32) { Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) } }
    mutating func le64(_ v: UInt64) { Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) } }
    func u16(_ i: Int) -> UInt16 { UInt16(self[startIndex + i]) | UInt16(self[startIndex + i + 1]) << 8 }
    func u32(_ i: Int) -> UInt32 { UInt32(u16(i)) | UInt32(u16(i + 2)) << 16 }
    func u64(_ i: Int) -> UInt64 { UInt64(u32(i)) | UInt64(u32(i + 4)) << 32 }
}

extension FileHandle {
    func readExactly(_ n: Int) throws -> Data {
        let d = try read(upToCount: n) ?? Data()
        guard d.count == n else { throw SyncError.unsafeZip("truncated archive") }
        return d
    }
}
