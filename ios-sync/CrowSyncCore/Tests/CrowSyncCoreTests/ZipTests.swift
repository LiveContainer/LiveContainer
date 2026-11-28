import XCTest
@testable import CrowSyncCore

func tempDir(_ name: String = "t") -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("crowsync-\(name)-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

func writeFile(_ root: URL, _ path: String, _ text: String) {
    let url = root.appendingPathComponent(path)
    try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! Data(text.utf8).write(to: url)
}

func readFile(_ root: URL, _ path: String) -> String? {
    (try? Data(contentsOf: root.appendingPathComponent(path))).map { String(decoding: $0, as: UTF8.self) }
}

let worldGlobs = GlobSet(include: ["**"], exclude: ["session.lock", "**/*_new", "**/.DS_Store", "**/._*", "**/Thumbs.db"])

/// A zip with arbitrary (possibly bad) entries, for the reader's reject rules.
func rawZip(_ entries: [(name: String, data: Data, method: UInt16, badCRC: Bool)]) -> Data {
    var body = Data(), central = Data()
    for e in entries {
        var crc = CRC32()
        crc.update(e.data)
        let c = e.badCRC ? crc.value ^ 1 : crc.value
        let name = Data(e.name.utf8)
        let off = UInt32(body.count)
        body.le32(0x0403_4B50); body.le16(20); body.le16(0x0800); body.le16(e.method); body.le16(0); body.le16(0x21)
        body.le32(c); body.le32(UInt32(e.data.count)); body.le32(UInt32(e.data.count)); body.le16(UInt16(name.count)); body.le16(0)
        body.append(name); body.append(e.data)
        central.le32(0x0201_4B50); central.le16(0x0314); central.le16(20); central.le16(0x0800); central.le16(e.method)
        central.le16(0); central.le16(0x21); central.le32(c); central.le32(UInt32(e.data.count)); central.le32(UInt32(e.data.count))
        central.le16(UInt16(name.count)); central.le16(0); central.le16(0); central.le16(0); central.le16(0); central.le32(0); central.le32(off)
        central.append(name)
    }
    var out = body + central
    out.le32(0x0605_4B50); out.le16(0); out.le16(0); out.le16(UInt16(entries.count)); out.le16(UInt16(entries.count))
    out.le32(UInt32(central.count)); out.le32(UInt32(body.count)); out.le16(0)
    return out
}

final class ZipTests: XCTestCase {
    let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("../../../../sync-fixtures/zip-store-v1").standardizedFileURL

    func testCRC32() {
        var c = CRC32()
        c.update(Data("123456789".utf8))
        XCTAssertEqual(c.value, 0xCBF4_3926)
    }

    func testRustCompatibilityVector() throws {
        let dir = fixture.appendingPathComponent("../../desktop/crates/crow-core/tests/vectors/zip-store-v1").standardizedFileURL
        let expected = try JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("expected.json"))) as! [String: Any]
        let files = try scanFiles(dir.appendingPathComponent("world"), worldGlobs)
        XCTAssertEqual(files.map(\.path), expected["files"] as? [String])
        let out = tempDir().appendingPathComponent("rust.zip")
        let sum = try ZipStore.write(files, to: out)
        XCTAssertEqual(sum.sha256, expected["sha256"] as? String)
        XCTAssertEqual(sum.size, (expected["size"] as? NSNumber)?.int64Value)
        XCTAssertEqual(try Data(contentsOf: out), try Data(contentsOf: dir.appendingPathComponent("expected.zip")))
        for (name, key) in expected["streamKeys"] as! [String: String] {
            XCTAssertEqual(streamKey(folder: name), key)
        }
    }

    func testMalformedZIP64IsRefused() throws {
        let src = tempDir()
        writeFile(src, "a", "content")
        let zip = tempDir().appendingPathComponent("bad.zip")
        try ZipStore.write(try scanFiles(src, worldGlobs), to: zip, limit: 1, entryLimit: 1)
        let original = try Data(contentsOf: zip)
        let central = original.range(of: Data([0x50, 0x4b, 0x01, 0x02]))!.lowerBound
        let end = original.range(of: Data([0x50, 0x4b, 0x06, 0x06]))!.lowerBound
        for offset in [central + 46 + 1 + 2, end + 32, end + 40, end + 48] {
            var bad = original
            // An empty ZIP64 extra with required fields, or integers greater than Int64.max.
            if offset == central + 49 {
                bad[offset] = 0
                bad[offset + 1] = 0
            } else {
                for i in 0..<8 { bad[offset + i] = 0xff }
            }
            try bad.write(to: zip)
            XCTAssertThrowsError(try ZipStore.extract(zip, to: tempDir(), globs: worldGlobs))
        }
    }

    /// Same folder -> same bytes as the independent Python writer (sync-fixtures/zip-store-v1/make_expected.py).
    func testDeterminismFixture() throws {
        let expected = try String(contentsOf: fixture.appendingPathComponent("expected.sha256")).split(separator: " ")
        let files = try scanFiles(fixture.appendingPathComponent("world"), worldGlobs)
        XCTAssertEqual(files.map(\.path), ["B.txt", "a.txt", "caf\u{e9}.txt", "data/minecraft/raids.dat",
                                           "dimensions/minecraft/overworld/region/r.0.0.mca", "level.dat", "level.dat_old",
                                           "players/data/empty.dat", "sub dir/session.lock", "sub dir/x y.txt"])
        let out = tempDir().appendingPathComponent("w.zip")
        let sum = try ZipStore.write(files, to: out)
        XCTAssertEqual(sum.sha256, String(expected[0]))
        XCTAssertEqual(sum.size, Int64(expected[1]))
        XCTAssertEqual("\(sum.files)", expected[2].trimmingCharacters(in: .whitespacesAndNewlines))
        XCTAssertEqual(try Data(contentsOf: out), try Data(contentsOf: fixture.appendingPathComponent("expected.zip")))
        // writing twice gives the same bytes
        let again = tempDir().appendingPathComponent("w.zip")
        XCTAssertEqual(try ZipStore.write(Array(files.reversed()), to: again), sum)
    }

    func testReadsPythonZipAndRoundTrips() throws {
        let dest = tempDir()
        let names = try ZipStore.extract(fixture.appendingPathComponent("expected.zip"), to: dest, globs: worldGlobs)
        XCTAssertEqual(names.count, 10)
        XCTAssertEqual(readFile(dest, "sub dir/x y.txt"), "sp")
        XCTAssertEqual(try Data(contentsOf: dest.appendingPathComponent("players/data/empty.dat")).count, 0)
        XCTAssertEqual(fingerprintContent(dest), fingerprintContent(fixture.appendingPathComponent("world")))
    }

    func testZip64WhenNeeded() throws {
        let src = tempDir()
        for i in 0..<5 { writeFile(src, "f\(i).bin", String(repeating: "x", count: 10 + i)) }
        let zip = tempDir().appendingPathComponent("z.zip")
        let files = try scanFiles(src, worldGlobs)
        try ZipStore.write(files, to: zip, limit: 12, entryLimit: 3)
        let dest = tempDir()
        XCTAssertEqual(try ZipStore.extract(zip, to: dest, globs: worldGlobs), ["f0.bin", "f1.bin", "f2.bin", "f3.bin", "f4.bin"])
        XCTAssertEqual(readFile(dest, "f4.bin"), String(repeating: "x", count: 14))
        // without the need, no ZIP64 record at all
        let plain = tempDir().appendingPathComponent("p.zip")
        try ZipStore.write(files, to: plain)
        XCTAssertNil(try Data(contentsOf: plain).range(of: Data([0x50, 0x4B, 0x06, 0x06])))
    }

    func testRejects() throws {
        let d = Data("x".utf8)
        let cases: [(String, [(name: String, data: Data, method: UInt16, badCRC: Bool)])] = [
            ("dotdot", [("../evil", d, 0, false)]),
            ("dotdot inside", [("a/../../evil", d, 0, false)]),
            ("absolute", [("/etc/x", d, 0, false)]),
            ("backslash", [("a\\b", d, 0, false)]),
            ("nul", [("a\u{0}b", d, 0, false)]),
            ("duplicate", [("a", d, 0, false), ("a", d, 0, false)]),
            ("case", [("A.txt", d, 0, false), ("a.txt", d, 0, false)]),
            ("deflate", [("a", d, 8, false)]),
            ("crc", [("a", d, 0, true)]),
            ("excluded", [("session.lock", d, 0, false)]),
            ("folder entry", [("dir/", Data(), 0, false)]),
        ]
        for (label, entries) in cases {
            let zip = tempDir().appendingPathComponent("bad.zip")
            try rawZip(entries).write(to: zip)
            XCTAssertThrowsError(try ZipStore.extract(zip, to: tempDir(), globs: worldGlobs), label) {
                guard case SyncError.unsafeZip = $0 else { return XCTFail("\(label): \($0)") }
            }
        }
        let ok = tempDir().appendingPathComponent("ok.zip")
        try rawZip([("a", d, 0, false)]).write(to: ok)
        XCTAssertNoThrow(try ZipStore.extract(ok, to: tempDir(), globs: worldGlobs))
        // truncated
        let cut = tempDir().appendingPathComponent("cut.zip")
        try rawZip([("a", d, 0, false)]).dropLast(5).write(to: cut)
        XCTAssertThrowsError(try ZipStore.extract(cut, to: tempDir(), globs: worldGlobs))
    }

    func testSymlinksSkippedAndFingerprint() throws {
        let src = tempDir()
        writeFile(src, "a.txt", "1")
        try FileManager.default.createSymbolicLink(atPath: src.appendingPathComponent("link").path, withDestinationPath: "a.txt")
        let files = try scanFiles(src, worldGlobs)
        XCTAssertEqual(files.map(\.path), ["a.txt"])
        let fp = fingerprint(files)
        writeFile(src, "a.txt", "22")
        XCTAssertNotEqual(fingerprint(try scanFiles(src, worldGlobs)), fp)
        XCTAssertEqual(try scanFiles(src.appendingPathComponent("missing"), worldGlobs), [])
    }

    private func fingerprintContent(_ root: URL) -> [String: Data] {
        var out = [String: Data]()
        for f in (try? scanFiles(root, worldGlobs)) ?? [] { out[f.path] = try? Data(contentsOf: f.url) }
        return out
    }
}
