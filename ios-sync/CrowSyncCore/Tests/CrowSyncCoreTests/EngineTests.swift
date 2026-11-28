import XCTest
@testable import CrowSyncCore

/// One simulated device: its own game root, Crow data and cache, sharing a FakeBucket with others.
struct Device {
    let engine: SyncEngine
    let game: GameConfig
    let root: URL

    init(_ bucket: FakeBucket, _ name: String, folders: Bool) throws {
        let base = tempDir(name)
        root = base.appendingPathComponent(folders ? "home/Documents/saves" : "home/Documents")
        let s3 = try S3Client(endpoint: URL(string: "https://fake.example")!, bucket: "bucket",
                              signer: SigV4(accessKeyId: "AKID", secretKey: "secret", region: "auto"), transport: bucket)
        engine = try SyncEngine(s3: s3, prefix: "worc", device: DeviceInfo(id: UUID().uuidString.lowercased(), name: name),
                                dataDir: base.appendingPathComponent("crow-data"), cacheDir: base.appendingPathComponent("crow-cache"))
        engine.now = { bucket.now }
        game = folders
            ? try GameConfig(appId: "minecraft-horizon", savesId: "worlds", split: "folders", lock: "session.lock",
                             include: ["**"], exclude: ["session.lock", "**/*_new", "**/.DS_Store", "**/._*", "**/Thumbs.db"], root: root)
            : try GameConfig(appId: "crow-test-app", savesId: "progress", split: "none", lock: nil,
                             include: ["progress.json"], exclude: [], root: root)
    }

    func sync(_ s: StreamRef = main) async throws -> SyncOutcome { try await engine.sync(game, s) }

    func world(_ name: String) -> StreamRef { StreamRef(key: streamKey(folder: name), folder: name) }

    func syncAll() async throws -> [String] {
        var out = [String]()
        for s in try await engine.streams(game) { out.append(kind(try await engine.sync(game, s))) }
        return out
    }
}

let main = StreamRef(key: "main", folder: "main")

/// XCTAssert's autoclosures cannot await.
func assertKind(_ o: @autoclosure () async throws -> SyncOutcome, _ want: String, file: StaticString = #filePath, line: UInt = #line) async throws {
    let got = try await o()
    XCTAssertEqual(kind(got), want, "\(got)", file: file, line: line)
}

func assertEq<T: Equatable>(_ a: @autoclosure () async throws -> T, _ b: T, file: StaticString = #filePath, line: UInt = #line) async throws {
    let got = try await a()
    XCTAssertEqual(got, b, file: file, line: line)
}

func kind(_ o: SyncOutcome) -> String {
    switch o {
    case .nothing: return "nothing"
    case .upToDate: return "upToDate"
    case .pushed: return "pushed"
    case .pulled: return "pulled"
    case .adopted: return "adopted"
    case .inUse: return "inUse"
    case .conflict: return "conflict"
    case .deletedHere: return "deletedHere"
    case .ignored: return "ignored"
    }
}

final class EngineTests: XCTestCase {
    let testHead = "worc/crow/v1/crow-test-app.progress/main/head.json"

    func head(_ bucket: FakeBucket, _ key: String? = nil) throws -> Head {
        try Head.decode(bucket.objects[key ?? testHead]!.data)
    }

    func snapshots(_ bucket: FakeBucket, _ base: String = "worc/crow/v1/crow-test-app.progress/main/snapshots/") -> [String] {
        bucket.objects.keys.filter { $0.hasPrefix(base) }.sorted()
    }

    /// phone and pc with the Test App in sync at `{"taps":1}`.
    func inSync(folders: Bool = false) async throws -> (FakeBucket, Device, Device) {
        let bucket = FakeBucket()
        let a = try Device(bucket, "A", folders: folders)
        let b = try Device(bucket, "B", folders: folders)
        if folders {
            writeFile(a.root, "World/level.dat", "lvl-1")
            try await assertEq(await a.syncAll(), ["pushed"])
            try await assertEq(await b.syncAll(), ["pulled"])
        } else {
            writeFile(a.root, "progress.json", "{\"taps\":1}")
            try await assertKind(await a.sync(), "pushed")
            try await assertKind(await b.sync(), "pulled")
        }
        return (bucket, a, b)
    }

    func testFirstPushPullEditAndUpToDate() async throws {
        let bucket = FakeBucket()
        let phone = try Device(bucket, "iPhone", folders: false)
        let pc = try Device(bucket, "Linux PC", folders: false)
        writeFile(phone.root, "progress.json", "{\"taps\":1}")
        writeFile(phone.root, "other.txt", "not synced")
        try await assertKind(await pc.sync(), "nothing")
        try await assertKind(await phone.sync(), "pushed")

        let h1 = try head(bucket)
        XCTAssertNil(h1.parent)
        XCTAssertEqual(h1.history, [h1.revision])
        XCTAssertEqual(h1.device.name, "iPhone")
        XCTAssertEqual(h1.gameId, "crow-test-app.progress")
        XCTAssertEqual(h1.snapshot.files, 1)
        let zip = bucket.objects["worc/crow/v1/crow-test-app.progress/main/" + h1.snapshot.key]!.data
        XCTAssertEqual(sha256Hex(zip), h1.snapshot.sha256)
        XCTAssertEqual(Int64(zip.count), h1.snapshot.size)
        XCTAssertEqual(h1.revision, h1.revision.lowercased())
        try await assertKind(await phone.sync(), "upToDate")

        try await assertKind(await pc.sync(), "pulled")
        XCTAssertEqual(readFile(pc.root, "progress.json"), "{\"taps\":1}")
        XCTAssertNil(readFile(pc.root, "other.txt"))
        try await assertKind(await pc.sync(), "upToDate")

        writeFile(pc.root, "progress.json", "{\"taps\":22}")
        try await assertKind(await pc.sync(), "pushed")
        let h2 = try head(bucket)
        XCTAssertEqual(h2.parent, h1.revision)
        XCTAssertEqual(h2.history, [h2.revision, h1.revision])
        try await assertKind(await phone.sync(), "pulled")
        XCTAssertEqual(readFile(phone.root, "progress.json"), "{\"taps\":22}")
        XCTAssertEqual(readFile(phone.root, "other.txt"), "not synced")
        // the pull backed up the replaced file
        XCTAssertEqual(phone.engine.backups(phone.game, "main").count, 1)
    }

    func testAdoptWhenBytesMatch() async throws {
        let bucket = FakeBucket()
        let a = try Device(bucket, "A", folders: false)
        let b = try Device(bucket, "B", folders: false)
        writeFile(a.root, "progress.json", "same")
        writeFile(b.root, "progress.json", "same")
        try await assertKind(await a.sync(), "pushed")
        try await assertKind(await b.sync(), "adopted")
        try await assertKind(await b.sync(), "upToDate")
    }

    func makeConflict(folders: Bool) async throws -> (FakeBucket, Device, Device, Conflict) {
        let (bucket, a, b) = try await inSync(folders: folders)
        let path = folders ? "World/level.dat" : "progress.json"
        writeFile(a.root, path, "from A, longer")
        try await assertKind(await a.sync(folders ? a.world("World") : main), "pushed")
        writeFile(b.root, path, "from B")
        let o = try await b.sync(folders ? b.world("World") : main)
        guard case .conflict(let c) = o else { XCTFail("expected conflict, got \(o)"); throw SyncError.cancelled }
        XCTAssertEqual(c.remote.device.name, "A")
        XCTAssertEqual(c.localDevice, "B")
        XCTAssertGreaterThan(c.localSize, 0)
        XCTAssertNotNil(c.localModified)
        // nothing changed on either side yet
        XCTAssertEqual(readFile(b.root, path), "from B")
        return (bucket, a, b, c)
    }

    func testConflictKeepThisDevice() async throws {
        let (bucket, a, b, c) = try await makeConflict(folders: false)
        try await assertKind(await b.engine.resolve(b.game, c, .keepThis), "pushed")
        let h = try head(bucket)
        XCTAssertEqual(h.parent, c.remote.revision)
        XCTAssertEqual(h.pinned.map(\.revision), [c.remote.revision])
        XCTAssertEqual(h.pinned.first?.reason, "conflict")
        XCTAssertEqual(h.pinned.first?.device, "A")
        XCTAssertEqual(h.pinned.first?.size, c.remote.snapshot.size)
        try await assertKind(await a.sync(), "pulled")
        XCTAssertEqual(readFile(a.root, "progress.json"), "from B")

        // Older versions: restore the pinned revision (pull, then push it as the new head), then unpin
        try await assertKind(await b.engine.restore(b.game, main, pin: h.pinned[0]), "pushed")
        XCTAssertEqual(readFile(b.root, "progress.json"), "from A, longer")
        XCTAssertEqual(try head(bucket).pinned.count, 1)
        try await b.engine.unpin(b.game, main, revision: c.remote.revision)
        XCTAssertEqual(try head(bucket).pinned, [])
        try await assertKind(await a.sync(), "pulled")
        XCTAssertEqual(readFile(a.root, "progress.json"), "from A, longer")
    }

    func testConflictKeepOtherDevice() async throws {
        let (bucket, _, b, c) = try await makeConflict(folders: false)
        try await assertKind(await b.engine.resolve(b.game, c, .keepOther), "pulled")
        XCTAssertEqual(readFile(b.root, "progress.json"), "from A, longer")
        XCTAssertEqual(try head(bucket).revision, c.remote.revision)
        // safety backup holds B's version
        let backup = b.engine.backups(b.game, "main").first!
        let out = tempDir()
        try ZipStore.extract(backup, to: out, globs: b.game.globs)
        XCTAssertEqual(readFile(out, "progress.json"), "from B")
        try await assertKind(await b.sync(), "upToDate")
    }

    func testConflictKeepBothForWorlds() async throws {
        let (bucket, a, b, c) = try await makeConflict(folders: true)
        try await assertKind(await b.engine.resolve(b.game, c, .keepBoth), "pushed")
        let copy = "World (A \(c.remote.createdAt.prefix(10)))"
        XCTAssertEqual(readFile(b.root, "World/level.dat"), "from B")
        XCTAssertEqual(readFile(b.root, copy + "/level.dat"), "from A, longer")
        // the copy is a new stream, pushed on the next sync
        try await assertEq(await b.syncAll().sorted(), ["pushed", "upToDate"])
        XCTAssertNotNil(bucket.objects["worc/crow/v1/minecraft-horizon.worlds/\(streamKey(folder: copy))/head.json"])
        try await assertEq(await a.syncAll().sorted(), ["pulled", "pulled"])
        XCTAssertEqual(readFile(a.root, copy + "/level.dat"), "from A, longer")
        XCTAssertEqual(readFile(a.root, "World/level.dat"), "from B")
    }

    func testKeepBothIsRefusedForSingleStream() async throws {
        let (bucket, _, b, c) = try await makeConflict(folders: false)
        do { _ = try await b.engine.resolve(b.game, c, .keepBoth); XCTFail() } catch SyncError.badConfig {}
        XCTAssertEqual(try head(bucket).revision, c.remote.revision) // nothing changed
        XCTAssertEqual(readFile(b.root, "progress.json"), "from B")
    }

    func testRace412EndsInConflictAndDropsOrphan() async throws {
        let (bucket, a, b) = try await inSync()
        writeFile(a.root, "progress.json", "A edit")
        writeFile(b.root, "progress.json", "B edit!")
        a.engine.hook = { point in
            guard point == "beforeHeadPut" else { return }
            a.engine.hook = nil
            try await assertKind(await b.sync(), "pushed") // B wins the race
        }
        let o = try await a.sync()
        XCTAssertEqual(kind(o), "conflict")
        let h = try head(bucket)
        XCTAssertEqual(h.device.name, "B")
        XCTAssertEqual(snapshots(bucket).count, 2) // first push + B's; A's orphan was deleted
        XCTAssertEqual(readFile(a.root, "progress.json"), "A edit")
    }

    func testOfflineMarksPendingAndRetriesLater() async throws {
        let (bucket, a, _) = try await inSync()
        writeFile(a.root, "progress.json", "offline edit")
        bucket.offline = true
        do {
            _ = try await a.sync()
            XCTFail("expected offline error")
        } catch let e as SyncError {
            XCTAssertTrue(e.isRetryable)
            XCTAssertEqual(e.description, "Offline")
        }
        XCTAssertEqual(a.engine.state(a.game, "main")?.pending, "retry")
        XCTAssertTrue(a.engine.hasLocalChanges(a.game, main))
        bucket.offline = false
        try await assertKind(await a.sync(), "pushed")
        XCTAssertNil(a.engine.state(a.game, "main")?.pending)
        XCTAssertFalse(a.engine.hasLocalChanges(a.game, main))
    }

    func testInterruptedDownloadLeavesLocalIntact() async throws {
        let (_, a, b) = try await inSync()
        writeFile(a.root, "progress.json", "newer")
        try await assertKind(await a.sync(), "pushed")
        struct Killed: Error {}
        b.engine.hook = { if $0 == "afterDownload" { throw Killed() } }
        do { _ = try await b.sync(); XCTFail() } catch is Killed {}
        XCTAssertEqual(readFile(b.root, "progress.json"), "{\"taps\":1}")
        b.engine.hook = nil
        b.engine.recover(b.game)
        try await assertKind(await b.sync(), "pulled")
        XCTAssertEqual(readFile(b.root, "progress.json"), "newer")
    }

    func testInterruptedSwapRecoversAtStartup() async throws {
        let (_, a, b) = try await inSync(folders: true)
        writeFile(a.root, "World/level.dat", "lvl-2 longer")
        try await assertEq(await a.syncAll(), ["pushed"])
        struct Killed: Error {}
        b.engine.hook = { if $0 == "afterMoveOld" { throw Killed() } }
        do { _ = try await b.syncAll(); XCTFail() } catch is Killed {}
        let staging = b.root.deletingLastPathComponent().appendingPathComponent(".crow-sync")
        XCTAssertNil(readFile(b.root, "World/level.dat")) // crashed between the two renames
        try FileManager.default.createDirectory(at: staging.appendingPathComponent("new-leftover"), withIntermediateDirectories: true)
        b.engine.hook = nil
        b.engine.recover(b.game)
        XCTAssertEqual(readFile(b.root, "World/level.dat"), "lvl-1")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: staging.path), [])
        try await assertEq(await b.syncAll(), ["pulled"])
        XCTAssertEqual(readFile(b.root, "World/level.dat"), "lvl-2 longer")
    }

    func testCancellationAfterDownloadLeavesLocalIntact() async throws {
        let (_, a, b) = try await inSync()
        let before = readFile(b.root, "progress.json")
        writeFile(a.root, "progress.json", "new remote content")
        try await assertKind(await a.sync(), "pushed")
        b.engine.hook = { if $0 == "afterDownload" { withUnsafeCurrentTask { $0?.cancel() } } }
        let task = Task { try await b.sync() }
        do {
            _ = try await task.value
            XCTFail("Cancelled pull applied its snapshot")
        } catch is CancellationError {}
        XCTAssertEqual(readFile(b.root, "progress.json"), before)
    }

    func testSafetyBackupsKeepNewestThree() async throws {
        let (bucket, a, b) = try await inSync()
        for i in 1...4 {
            bucket.now += 1
            writeFile(a.root, "progress.json", String(repeating: "x", count: i + 10))
            try await assertKind(await a.sync(), "pushed")
            try await assertKind(await b.sync(), "pulled")
        }
        let backups = b.engine.backups(b.game, main.key)
        XCTAssertEqual(backups.count, 3)
        let restored = tempDir()
        try ZipStore.extract(backups[0], to: restored, globs: b.game.globs)
        XCTAssertEqual(readFile(restored, "progress.json"), String(repeating: "x", count: 13))
    }

    func testPullDoesNotFollowExistingDirectorySymlink() async throws {
        let bucket = FakeBucket()
        let a = try Device(bucket, "A", folders: false), b = try Device(bucket, "B", folders: false)
        func config(_ root: URL) throws -> GameConfig {
            try GameConfig(appId: "test", savesId: "save", split: "none", lock: nil, include: ["**"], exclude: [], root: root)
        }
        writeFile(a.root, "nested/data", "remote")
        _ = try await a.engine.sync(config(a.root), main)
        let outside = tempDir()
        writeFile(outside, "data", "keep")
        try FileManager.default.createDirectory(at: b.root, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: b.root.appendingPathComponent("nested"), withDestinationURL: outside)
        do {
            _ = try await b.engine.sync(config(b.root), main)
            XCTFail("Pull followed a directory symlink")
        } catch SyncError.unsafeZip {}
        XCTAssertEqual(readFile(outside, "data"), "keep")
    }

    func testCorruptSnapshotIsRefused() async throws {
        let bucket = FakeBucket()
        let a = try Device(bucket, "A", folders: false)
        let b = try Device(bucket, "B", folders: false)
        writeFile(a.root, "progress.json", "good data")
        try await assertKind(await a.sync(), "pushed")
        let key = snapshots(bucket)[0]
        bucket.objects[key]!.data = Data(repeating: 0x41, count: bucket.objects[key]!.data.count)
        do { _ = try await b.sync(); XCTFail() } catch let e as SyncError {
            guard case .corruptSnapshot = e else { return XCTFail("\(e)") }
        }
        XCTAssertNil(readFile(b.root, "progress.json"))
        XCTAssertNil(b.engine.state(b.game, "main"))
    }

    func testWorldInUseIsSkipped() async throws {
        let bucket = FakeBucket()
        let a = try Device(bucket, "A", folders: true)
        writeFile(a.root, "World/level.dat", "lvl")
        let lock = try FileLock.tryLock(a.root.appendingPathComponent("World/session.lock"))
        XCTAssertNotNil(lock)
        try await assertEq(await a.syncAll(), ["inUse"])
        XCTAssertTrue(bucket.objects.isEmpty)
        lock?.unlock()
        try await assertEq(await a.syncAll(), ["pushed"])
        let h = try head(bucket, "worc/crow/v1/minecraft-horizon.worlds/\(streamKey(folder: "World"))/head.json")
        XCTAssertEqual(h.name, "World")
        XCTAssertEqual(h.snapshot.files, 1) // session.lock is excluded
    }

    func testDeletedHereAsksThenDownloadAgainOrStop() async throws {
        let (_, a, _) = try await inSync(folders: true)
        try FileManager.default.removeItem(at: a.root.appendingPathComponent("World"))
        let o = try await a.sync(a.world("World"))
        XCTAssertEqual(kind(o), "deletedHere")
        try await assertKind(await a.engine.downloadAgain(a.game, a.world("World")), "pulled")
        XCTAssertEqual(readFile(a.root, "World/level.dat"), "lvl-1")
        try FileManager.default.removeItem(at: a.root.appendingPathComponent("World"))
        try a.engine.stopSyncing(a.game, a.world("World"))
        try await assertEq(await a.syncAll(), ["ignored"])
    }

    func testGarbageCollectionKeepsThreeAndSparesYoungObjects() async throws {
        let bucket = FakeBucket()
        let a = try Device(bucket, "A", folders: false)
        for i in 0..<4 {
            writeFile(a.root, "progress.json", String(repeating: "x", count: i + 1))
            try await assertKind(await a.sync(), "pushed")
        }
        XCTAssertEqual(snapshots(bucket).count, 4) // all younger than 1 hour
        bucket.now += 7200
        writeFile(a.root, "progress.json", "fifth")
        try await assertKind(await a.sync(), "pushed")
        let h = try head(bucket)
        XCTAssertEqual(h.history.count, 5)
        let kept = snapshots(bucket).map { String($0.split(separator: "/").last!.dropLast(4)) }
        XCTAssertEqual(Set(kept), Set(h.history.prefix(3)))
    }

    func testMultipartUploadAndPull() async throws {
        let bucket = FakeBucket()
        let a = try Device(bucket, "A", folders: false)
        let b = try Device(bucket, "B", folders: false)
        a.engine.s3.multipartThreshold = 100
        a.engine.s3.partSize = 64
        let big = String(repeating: "0123456789", count: 30)
        writeFile(a.root, "progress.json", big)
        try await assertKind(await a.sync(), "pushed")
        XCTAssertTrue(bucket.log.contains { $0.hasPrefix("POST ") && $0.hasSuffix("?uploads=") })
        XCTAssertEqual(bucket.log.filter { $0.contains("partNumber=") }.count, Int((try head(bucket).snapshot.size + 63) / 64))
        XCTAssertTrue(bucket.uploads.isEmpty)
        try await assertKind(await b.sync(), "pulled")
        XCTAssertEqual(readFile(b.root, "progress.json"), big)
    }

    func testMultipartCompleteHonoursCondition() async throws {
        let bucket = FakeBucket()
        let a = try Device(bucket, "A", folders: false)
        a.engine.s3.multipartThreshold = 10
        a.engine.s3.partSize = 8
        let file = tempDir().appendingPathComponent("f")
        try Data(repeating: 1, count: 30).write(to: file)
        try await a.engine.s3.putFile("k", file: file, condition: .ifNoneMatchAny)
        do { try await a.engine.s3.putFile("k", file: file, condition: .ifNoneMatchAny); XCTFail() } catch SyncError.preconditionFailed(412) {}
        XCTAssertTrue(bucket.uploads.isEmpty) // aborted
    }

    func testDiscoversRemoteWorlds() async throws {
        let bucket = FakeBucket()
        let a = try Device(bucket, "A", folders: true)
        let b = try Device(bucket, "B", folders: true)
        writeFile(a.root, "One/level.dat", "1")
        writeFile(a.root, "Two words/level.dat", "2")
        try await assertEq(await a.syncAll(), ["pushed", "pushed"])
        let streams = try await b.engine.streams(b.game)
        XCTAssertEqual(streams.count, 2)
        XCTAssertTrue(streams.allSatisfy { $0.folder.isEmpty })
        try await assertEq(await b.syncAll(), ["pulled", "pulled"])
        XCTAssertEqual(readFile(b.root, "Two words/level.dat"), "2")
    }

    func testRefusesNewerHeadFormat() async throws {
        let (bucket, a, _) = try await inSync()
        var obj = try JSONSerialization.jsonObject(with: bucket.objects[testHead]!.data) as! [String: Any]
        obj["format"] = 2
        bucket.objects[testHead]!.data = try JSONSerialization.data(withJSONObject: obj)
        do { _ = try await a.sync(); XCTFail() } catch let e as SyncError {
            XCTAssertEqual(e.description, "Update Crow")
        }
    }

    func testRejectsTraversalWorldNameFromServer() async throws {
        let (bucket, _, b) = try await inSync(folders: true)
        let key = "worc/crow/v1/minecraft-horizon.worlds/\(streamKey(folder: "World"))/head.json"
        var h = try head(bucket, key)
        h.name = "../../evil"
        bucket.objects[key]!.data = try h.encoded()
        try FileManager.default.removeItem(at: b.root.appendingPathComponent("World"))
        let fresh = StreamRef(key: streamKey(folder: "World"), folder: "")
        do { _ = try await b.engine.sync(b.game, fresh); XCTFail() } catch SyncError.unsafeZip {}
    }
}

final class ProbeTests: XCTestCase {
    func client(_ bucket: FakeBucket) throws -> S3Client {
        try S3Client(endpoint: URL(string: "https://fake.example")!, bucket: "bucket",
                     signer: SigV4(accessKeyId: "AKID", secretKey: "secret", region: "auto"), transport: bucket)
    }

    func testProbePassesAndCleansUp() async throws {
        let bucket = FakeBucket()
        bucket.objects["p/crow/v1/.probe/dev1"] = .init(data: Data("stale".utf8), etag: "\"old\"", modified: Date())
        let r = try await client(bucket).connectionTest(prefix: "p", deviceId: "dev1")
        XCTAssertEqual(r, .ok)
        XCTAssertTrue(bucket.objects.isEmpty)
        XCTAssertTrue(bucket.log.contains("PUT p/crow/v1/.probe/dev1"))
    }

    func testProbeRefusesStorageWithoutConditionalWrites() async throws {
        let bucket = FakeBucket()
        bucket.ignoreConditions = true
        guard case .unsupported = try await client(bucket).connectionTest(prefix: "", deviceId: "d") else { return XCTFail() }
        XCTAssertTrue(bucket.objects.isEmpty)
    }

    func testProbeReportsBadKeyAndOffline() async throws {
        let bucket = FakeBucket()
        bucket.forbidden = true
        let r1 = try await client(bucket).connectionTest(prefix: "", deviceId: "d")
        XCTAssertEqual(r1, .failed(.forbidden))
        bucket.forbidden = false
        bucket.offline = true
        guard case .failed(.network) = try await client(bucket).connectionTest(prefix: "", deviceId: "d") else { return XCTFail() }
    }

    func testListFollowsContinuationTokens() async throws {
        let bucket = FakeBucket()
        bucket.pageSize = 2
        for i in 0..<5 { bucket.objects["a/\(i)"] = .init(data: Data(), etag: "\"e\"", modified: Date()) }
        bucket.objects["a/sub/x"] = .init(data: Data(), etag: "\"e\"", modified: Date())
        let r = try await client(bucket).list(prefix: "a/", delimiter: "/")
        XCTAssertEqual(r.objects.map(\.key), ["a/0", "a/1", "a/2", "a/3", "a/4"])
        XCTAssertEqual(r.commonPrefixes, ["a/sub/"])
        XCTAssertNotNil(r.objects.first?.lastModified)
    }
}
