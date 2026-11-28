import Foundation

/// Exclusive non-blocking OS lock (`flock`), the same lock Horizon holds on `session.lock` while a world is open.
public final class FileLock {
    private var fd: Int32

    private init(fd: Int32) { self.fd = fd }

    /// nil when someone else holds the lock. Creates the file if it is missing, like the game does.
    public static func tryLock(_ url: URL) throws -> FileLock? {
        let fd = open(url.path, O_RDWR | O_CREAT, 0o644)
        guard fd >= 0 else { throw SyncError.io("cannot open \(url.lastPathComponent) (errno \(errno))") }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            let err = errno
            close(fd)
            if err == EWOULDBLOCK { return nil }
            throw SyncError.io("cannot lock \(url.lastPathComponent) (errno \(err))")
        }
        return FileLock(fd: fd)
    }

    public func unlock() {
        guard fd >= 0 else { return }
        flock(fd, LOCK_UN)
        close(fd)
        fd = -1
    }

    deinit { unlock() }
}

/// The `saves` entry of one app, resolved on this device.
public struct GameConfig {
    public enum Split: String { case folders, none }
    public let appId: String
    public let savesId: String
    public let split: Split
    public let lock: String?
    public let globs: GlobSet
    /// The synced root folder (`paths.ios` inside the guest's container HOME).
    public let root: URL

    public var gameId: String { appId + "." + savesId }

    public init(appId: String, savesId: String, split: String, lock: String?, include: [String], exclude: [String], root: URL) throws {
        guard (1...32).contains(savesId.count), savesId.unicodeScalars.allSatisfy({ ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" })
        else { throw SyncError.badConfig("saves.id \"\(savesId)\" is not [a-z0-9-]{1,32}") }
        guard let split = Split(rawValue: split) else { throw SyncError.badConfig("saves.split \"\(split)\" is unknown") }
        guard !appId.isEmpty, !appId.contains("/") else { throw SyncError.badConfig("app id is not valid") }
        if let lock {
            let parts = lock.split(separator: "/", omittingEmptySubsequences: false)
            guard !lock.contains("\\"), !lock.utf8.contains(0),
                  !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else {
                throw SyncError.badConfig("Lock must be a relative path inside the save")
            }
        }
        self.appId = appId
        self.savesId = savesId
        self.split = split
        self.lock = lock
        self.globs = GlobSet(include: include, exclude: exclude)
        self.root = root
    }
}

public enum SyncPhase: Equatable {
    case checking, uploading, downloading, applying
}

public typealias SyncProgress = (_ phase: SyncPhase, _ done: Int64, _ total: Int64) -> Void

/// What CONFLICT shows: both sides (section 5 CONFLICT).
public struct Conflict: Equatable {
    public let stream: StreamRef
    public let remote: Head
    public let localSize: Int64
    public let localFiles: Int
    public let localModified: Date?
    public let localDevice: String
}

public enum SyncOutcome: Equatable {
    case nothing
    case upToDate
    case pushed(String)
    case pulled(String)
    case adopted(String)
    /// The world is open (its lock is held): skipped, not an error.
    case inUse
    case conflict(Conflict)
    /// Deleted here but on the server: ask "Download again / Stop syncing it".
    case deletedHere(Head)
    /// The user chose "Stop syncing it".
    case ignored
}

public enum ConflictChoice {
    case keepThis, keepOther, keepBoth
}

/// Horizon's `target_folder` rule (letters, digits, space, `-`, `_`; anything else `_`), trimmed. Same as the Rust client.
public func sanitizeFolderName(_ s: String) -> String {
    String(s.map { $0.isLetter || $0.isNumber || $0 == " " || $0 == "-" || $0 == "_" ? $0 : "_" }).trimmingCharacters(in: .whitespaces)
}

/// The sync algorithm of docs/SYNC.md section 5, one stream at a time.
public final class SyncEngine {
    public let s3: S3Client
    public let prefix: String
    public let device: DeviceInfo
    let dataDir: URL
    let cacheDir: URL
    public var now: () -> Date = Date.init
    /// Test seam, awaited at named points: afterDownload, afterExtract, afterMoveOld, beforeHeadPut.
    public var hook: ((String) async throws -> Void)?
    public var keepBackups = 3
    public static let maxPins = 5

    private let fm = FileManager.default

    /// `dataDir` is Crow's own data (state in `sync/`, backups in `sync-backups/`), `cacheDir` holds snapshot temp files.
    public init(s3: S3Client, prefix: String, device: DeviceInfo, dataDir: URL, cacheDir: URL) throws {
        let p = prefix.trimmingCharacters(in: .whitespaces)
        self.prefix = p.isEmpty || p.hasSuffix("/") ? p : p + "/"
        guard !self.prefix.hasPrefix("/") else { throw SyncError.badConfig("Prefix must not start with /") }
        self.s3 = s3
        self.device = device
        self.dataDir = dataDir
        self.cacheDir = cacheDir
    }

    // MARK: paths

    func gameBase(_ g: GameConfig) -> String { prefix + "crow/v1/" + g.gameId + "/" }
    func streamBase(_ g: GameConfig, _ key: String) -> String { gameBase(g) + key + "/" }

    public func folderURL(_ g: GameConfig, _ folder: String) -> URL {
        g.split == .none ? g.root : g.root.appendingPathComponent(folder)
    }

    var stagingDir: (GameConfig) -> URL = { $0.root.deletingLastPathComponent().appendingPathComponent(".crow-sync") }

    func stateURL(_ g: GameConfig, _ key: String) -> URL {
        dataDir.appendingPathComponent("sync").appendingPathComponent(g.gameId).appendingPathComponent(key + ".json")
    }

    public func backupsDir(_ g: GameConfig, _ key: String) -> URL {
        dataDir.appendingPathComponent("sync-backups").appendingPathComponent(g.gameId).appendingPathComponent(key)
    }

    // MARK: state

    public func state(_ g: GameConfig, _ key: String) -> StreamState? {
        (try? Data(contentsOf: stateURL(g, key))).flatMap { try? JSONDecoder().decode(StreamState.self, from: $0) }
    }

    func saveState(_ g: GameConfig, _ key: String, _ s: StreamState) throws {
        let url = stateURL(g, key)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        try e.encode(s).write(to: url, options: .atomic)
    }

    /// True when local files differ from the last synced baseline ("Waiting to upload").
    public func hasLocalChanges(_ g: GameConfig, _ s: StreamRef) -> Bool {
        guard let files = try? scanFiles(folderURL(g, s.folder), g.globs), !files.isEmpty else { return false }
        return state(g, s.key)?.fingerprint != fingerprint(files)
    }

    // MARK: discovery

    /// Local world folders, streams known from local state, and streams on the server (folder "" until its head is read).
    public func streams(_ g: GameConfig) async throws -> [StreamRef] {
        if g.split == .none { return [StreamRef(key: "main", folder: "main")] }
        var byKey = [String: String]()
        var order = [String]()
        func add(_ key: String, _ folder: String) {
            if byKey[key] == nil { order.append(key) }
            if byKey[key]?.isEmpty ?? true { byKey[key] = folder }
        }
        for name in ((try? fm.contentsOfDirectory(atPath: g.root.path)) ?? []).sorted(by: utf8Less) where !name.hasPrefix(".") {
            var st = stat()
            if lstat(g.root.appendingPathComponent(name).path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR {
                add(streamKey(folder: name), name)
            }
        }
        let stateDir = stateURL(g, "x").deletingLastPathComponent()
        for file in (try? fm.contentsOfDirectory(atPath: stateDir.path)) ?? [] where file.hasSuffix(".json") {
            let key = String(file.dropLast(5))
            if let s = state(g, key) { add(key, s.folder) }
        }
        let base = gameBase(g)
        for p in try await s3.list(prefix: base, delimiter: "/").commonPrefixes where p.hasPrefix(base) && p.hasSuffix("/") {
            let key = String(p.dropFirst(base.count).dropLast())
            if Self.isStreamKey(key) { add(key, "") }
        }
        return order.map { StreamRef(key: $0, folder: byKey[$0] ?? "") }
    }

    static func isStreamKey(_ k: String) -> Bool {
        k.count == 18 && k.hasPrefix("w-") && k.dropFirst(2).allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }

    /// A folder name from a head (untrusted): one plain path component that hashes to the stream key.
    func checkedFolder(_ g: GameConfig, _ name: String, key: String) throws -> String {
        if g.split == .none { return "main" }
        guard !name.isEmpty, name != ".", name != "..", !name.hasPrefix("."), !name.contains("/"), !name.contains("\\"),
              !name.unicodeScalars.contains("\0"), streamKey(folder: name) == key
        else { throw SyncError.unsafeZip("bad world name in head.json") }
        return name
    }

    // MARK: sync

    private enum Retry: Error { case inUse, changed }

    public func sync(_ g: GameConfig, _ s: StreamRef, progress: SyncProgress? = nil) async throws -> SyncOutcome {
        do {
            try Task.checkCancellation()
            return try await run(g, s, progress, depth: 0)
        } catch let e as SyncError where e.isRetryable {
            if var st = state(g, s.key) {
                st.pending = "retry"
                try? saveState(g, s.key, st)
            }
            throw e
        }
    }

    /// The stream's current head on the server, nil if there is none ("Older versions" lists its `pinned`).
    public func remoteHead(_ g: GameConfig, _ key: String) async throws -> Head? {
        try await getHead(g, key)?.head
    }

    func getHead(_ g: GameConfig, _ key: String) async throws -> (head: Head, etag: String)? {
        guard let got = try await s3.get(streamBase(g, key) + "head.json") else { return nil }
        let head = try Head.decode(got.data)
        guard head.gameId == g.gameId, head.stream == key else { throw SyncError.corruptSnapshot("head belongs to another stream") }
        _ = try checkedFolder(g, head.name, key: key)
        return (head, got.etag)
    }

    /// Lock state of a stream folder: `.busy` when the game holds it.
    private enum LockResult { case none, held(FileLock), busy }

    private func takeLock(_ g: GameConfig, _ dir: URL) throws -> LockResult {
        guard let name = g.lock, fm.fileExists(atPath: dir.path) else { return .none }
        guard let l = try FileLock.tryLock(dir.appendingPathComponent(name)) else { return .busy }
        return .held(l)
    }

    private func run(_ g: GameConfig, _ s: StreamRef, _ progress: SyncProgress?, depth: Int) async throws -> SyncOutcome {
        guard depth < 4 else { throw SyncError.preconditionFailed(412) }
        let state = self.state(g, s.key)
        if state?.ignored == true { return .ignored }
        progress?(.checking, 0, 0)
        let remote = try await getHead(g, s.key)
        var folder = s.folder
        if folder.isEmpty {
            guard let remote else { return .nothing }
            folder = try checkedFolder(g, remote.head.name, key: s.key)
        }
        let stream = StreamRef(key: s.key, folder: folder)
        let dir = folderURL(g, folder)

        var lock: FileLock?
        switch try takeLock(g, dir) {
        case .busy: return .inUse
        case .held(let l): lock = l
        case .none: break
        }
        defer { lock?.unlock() }
        let files = try scanFiles(dir, g.globs)
        let fp = fingerprint(files)
        let local = !files.isEmpty

        guard let remote else {
            if !local { return .nothing }
            return try await push(g, stream, lock: lock, head: nil, etag: nil, pin: nil, progress, depth: depth)
        }
        guard local else {
            if state == nil {
                lock?.unlock()
                return try await pullRetrying(g, stream, remote.head, expect: nil, progress, depth: depth)
            }
            return .deletedHere(remote.head)
        }
        if let state {
            let localChanged = fp != state.fingerprint
            let remoteChanged = remote.head.revision != state.lastSyncedRevision
            switch (localChanged, remoteChanged) {
            case (false, false):
                if state.pending != nil {
                    var st = state
                    st.pending = nil
                    try saveState(g, s.key, st)
                }
                return .upToDate
            case (true, false):
                return try await push(g, stream, lock: lock, head: remote.head, etag: remote.etag, pin: nil, progress, depth: depth)
            case (false, true):
                lock?.unlock()
                return try await pullRetrying(g, stream, remote.head, expect: fp, progress, depth: depth)
            case (true, true):
                break
            }
        }
        // no state, or both changed: same bytes means ADOPT, else CONFLICT
        let zip = cacheDir.appendingPathComponent("compare-\(UUID().uuidString.lowercased()).zip")
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: zip) }
        let sum = try ZipStore.write(files, to: zip)
        lock?.unlock()
        if sum.sha256 == remote.head.snapshot.sha256 {
            try saveState(g, s.key, StreamState(lastSyncedRevision: remote.head.revision, lastSyncedSha256: sum.sha256,
                                                fingerprint: fp, folder: folder))
            return .adopted(remote.head.revision)
        }
        let newest = files.map(\.mtimeNs).max().map { Date(timeIntervalSince1970: Double($0) / 1e9) }
        return .conflict(Conflict(stream: stream, remote: remote.head, localSize: sum.size, localFiles: sum.files,
                                  localModified: newest, localDevice: device.name))
    }

    // MARK: PUSH

    private func push(_ g: GameConfig, _ s: StreamRef, lock: FileLock?, head: Head?, etag: String?, pin: Head.Pin?,
                      _ progress: SyncProgress?, depth: Int) async throws -> SyncOutcome {
        let dir = folderURL(g, s.folder)
        let files = try scanFiles(dir, g.globs)
        // the fingerprint of what is in the snapshot: edits made during the upload stay "changed"
        let fp = fingerprint(files)
        let rev = UUID().uuidString.lowercased()
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let zip = cacheDir.appendingPathComponent("push-\(rev).zip")
        defer { try? fm.removeItem(at: zip) }
        let sum = try ZipStore.write(files, to: zip)
        lock?.unlock()

        let base = streamBase(g, s.key)
        let snapKey = base + "snapshots/\(rev).zip"
        progress?(.uploading, 0, sum.size)
        try await s3.putFile(snapKey, file: zip, condition: .ifNoneMatchAny) { progress?(.uploading, $0, sum.size) }

        var pinned = head?.pinned ?? []
        if let pin, !pinned.contains(where: { $0.revision == pin.revision }) {
            pinned.append(pin)
            // the UI asked before dropping the oldest
            if pinned.count > Self.maxPins { pinned.removeFirst(pinned.count - Self.maxPins) }
        }
        let newHead = Head(gameId: g.gameId, stream: s.key, name: g.split == .none ? "main" : s.folder, revision: rev,
                           parent: head?.revision, device: device, createdAt: isoNow(now()),
                           snapshot: .init(key: "snapshots/\(rev).zip", format: "zip-store-v1", sha256: sum.sha256, size: sum.size, files: sum.files),
                           history: Array(([rev] + (head?.history ?? [])).prefix(5)), pinned: pinned)
        try await hook?("beforeHeadPut")
        do {
            try await s3.put(base + "head.json", data: try newHead.encoded(), condition: head == nil ? .ifNoneMatchAny : .ifMatch(etag ?? ""))
        } catch SyncError.preconditionFailed {
            // someone pushed first: drop the orphan and decide again (ADOPT or CONFLICT)
            try? await s3.delete(snapKey)
            return try await run(g, s, progress, depth: depth + 1)
        }
        try saveState(g, s.key, StreamState(lastSyncedRevision: rev, lastSyncedSha256: sum.sha256, fingerprint: fp, folder: s.folder))
        await gc(g, s.key, newHead)
        return .pushed(rev)
    }

    // MARK: PULL

    private func pullRetrying(_ g: GameConfig, _ s: StreamRef, _ head: Head, expect: String?, _ progress: SyncProgress?, depth: Int) async throws -> SyncOutcome {
        do {
            return try await pull(g, s, head, expect: expect, progress)
        } catch Retry.inUse {
            return .inUse
        } catch Retry.changed {
            return try await run(g, s, progress, depth: depth + 1)
        }
    }

    private func pull(_ g: GameConfig, _ s: StreamRef, _ head: Head, expect: String?, _ progress: SyncProgress?) async throws -> SyncOutcome {
        let zip = try await fetch(g, s.key, snapshotKey: head.snapshot.key, tag: head.revision, size: head.snapshot.size,
                                  sha256: head.snapshot.sha256, progress)
        defer { try? fm.removeItem(at: zip) }
        try Task.checkCancellation()
        progress?(.applying, 0, 0)
        let appliedFingerprint = try await apply(g, s, zip: zip, tag: head.revision, expect: expect)
        try saveState(g, s.key, StreamState(lastSyncedRevision: head.revision, lastSyncedSha256: head.snapshot.sha256,
                                            fingerprint: appliedFingerprint, folder: s.folder))
        return .pulled(head.revision)
    }

    /// Downloads a snapshot to the cache and checks its size (and sha256 when known).
    private func fetch(_ g: GameConfig, _ key: String, snapshotKey: String, tag: String, size: Int64, sha256: String?,
                       _ progress: SyncProgress?) async throws -> URL {
        guard snapshotKey.hasPrefix("snapshots/"), !snapshotKey.contains("..") else { throw SyncError.corruptSnapshot("bad snapshot key") }
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let zip = cacheDir.appendingPathComponent("pull-\(UUID().uuidString.lowercased()).zip")
        do {
            progress?(.downloading, 0, size)
            try await s3.download(streamBase(g, key) + snapshotKey, to: zip) { progress?(.downloading, $0, size) }
            try await hook?("afterDownload")
            let got = try fileSHA256(zip)
            guard got.size == size else { throw SyncError.corruptSnapshot("size \(got.size), expected \(size)") }
            if let sha256, got.sha256 != sha256 { throw SyncError.corruptSnapshot("sha256 mismatch") }
            return zip
        } catch {
            try? fm.removeItem(at: zip)
            throw error
        }
    }

    /// Steps 2-4 of PULL: lock, safety backup, extract to staging on the same volume, swap.
    private func apply(_ g: GameConfig, _ s: StreamRef, zip: URL, tag: String, expect: String?) async throws -> String {
        let dir = folderURL(g, s.folder)
        var lock: FileLock?
        switch try takeLock(g, dir) {
        case .busy: throw Retry.inUse
        case .held(let l): lock = l
        case .none: break
        }
        defer { lock?.unlock() }
        let current = try scanFiles(dir, g.globs)
        if let expect, fingerprint(current) != expect { throw Retry.changed }
        if !current.isEmpty { try backup(g, s.key, current) }

        let staging = stagingDir(g)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        let new = staging.appendingPathComponent("new-\(tag)")
        try? fm.removeItem(at: new)
        do {
            try ZipStore.extract(zip, to: new, globs: g.globs)
        } catch {
            try? fm.removeItem(at: new)
            throw error
        }
        try await hook?("afterExtract")
        let appliedFingerprint = fingerprint(try scanFiles(new, g.globs))

        switch g.split {
        case .folders:
            try fm.createDirectory(at: g.root, withIntermediateDirectories: true)
            if fm.fileExists(atPath: dir.path) {
                let old = staging.appendingPathComponent("old-\(tag)")
                let marker = staging.appendingPathComponent("old-\(tag).name")
                try? fm.removeItem(at: old)
                // crash recovery needs to know which world old-<rev> was
                try Data(s.folder.utf8).write(to: marker, options: .atomic)
                try fm.moveItem(at: dir, to: old)
                try await hook?("afterMoveOld")
                try fm.moveItem(at: new, to: dir)
                try? fm.removeItem(at: old)
                try? fm.removeItem(at: marker)
            } else {
                try fm.moveItem(at: new, to: dir)
            }
        case .none:
            // file by file: rename each over the old one; synced files the snapshot lacks are removed (they are in the backup)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let incoming = try scanFiles(new, g.globs)
            // Existing guest symlinks must not redirect a downloaded path outside the save.
            for f in incoming {
                var parent = dir
                for component in f.path.split(separator: "/").dropLast() {
                    parent.appendPathComponent(String(component))
                    var st = stat()
                    if lstat(parent.path, &st) == 0, st.st_mode & S_IFMT != S_IFDIR {
                        throw SyncError.unsafeZip("save path is not a directory")
                    }
                }
            }
            for f in incoming {
                let target = dir.appendingPathComponent(f.path)
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                guard rename(f.url.path, target.path) == 0 else { throw SyncError.io("cannot replace \(f.path) (errno \(errno))") }
            }
            let keep = Set(incoming.map { Array($0.path.utf8) })
            for f in current where !keep.contains(Array(f.path.utf8)) { try? fm.removeItem(at: f.url) }
            try? fm.removeItem(at: new)
        }
        return appliedFingerprint
    }

    /// `zip-store-v1` of the current local files in `sync-backups/<gameId>/<streamKey>/<UTC time>.zip`; keeps the newest few.
    func backup(_ g: GameConfig, _ key: String, _ files: [LocalFile]) throws {
        let dir = backupsDir(g, key)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd'T'HHmmssSSS'Z'"
        try ZipStore.write(files, to: dir.appendingPathComponent(f.string(from: now()) + ".zip"))
        let all = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".zip") }.sorted(by: >)
        for old in all.dropFirst(keepBackups) { try? fm.removeItem(at: dir.appendingPathComponent(old)) }
    }

    /// Safety backups of a stream, newest first.
    public func backups(_ g: GameConfig, _ key: String) -> [URL] {
        let dir = backupsDir(g, key)
        return ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".zip") }.sorted(by: >)
            .map { dir.appendingPathComponent($0) }
    }

    // MARK: crash recovery

    /// Run at Crow startup before any sync: puts back a world whose swap was interrupted, deletes leftover `new-*`.
    public func recover(_ g: GameConfig) {
        let staging = stagingDir(g)
        for name in (try? fm.contentsOfDirectory(atPath: staging.path)) ?? [] {
            let url = staging.appendingPathComponent(name)
            if name.hasPrefix("new-") {
                try? fm.removeItem(at: url)
            } else if name.hasPrefix("old-"), !name.hasSuffix(".name") {
                let marker = staging.appendingPathComponent(name + ".name")
                guard let folder = try? String(contentsOf: marker, encoding: .utf8),
                      !folder.isEmpty, !folder.contains("/"), folder != ".", folder != ".." else { continue }
                let world = g.root.appendingPathComponent(folder)
                if fm.fileExists(atPath: world.path) {
                    try? fm.removeItem(at: url)
                } else {
                    try? fm.createDirectory(at: g.root, withIntermediateDirectories: true)
                    guard (try? fm.moveItem(at: url, to: world)) != nil else { continue }
                }
                try? fm.removeItem(at: marker)
            }
        }
    }

    // MARK: GC

    /// Deletes snapshots not in history[0..<3] or pinned, older than 1 hour. Best effort.
    func gc(_ g: GameConfig, _ key: String, _ head: Head) async {
        let keep = Set(head.history.prefix(3)).union(head.pinned.map(\.revision))
        let base = streamBase(g, key) + "snapshots/"
        guard let list = try? await s3.list(prefix: base) else { return }
        for o in list.objects where o.key.hasPrefix(base) && o.key.hasSuffix(".zip") {
            let rev = String(o.key.dropFirst(base.count).dropLast(4))
            guard !keep.contains(rev), let modified = o.lastModified, now().timeIntervalSince(modified) >= 3600 else { continue }
            try? await s3.delete(o.key)
        }
    }

    // MARK: user choices

    /// CONFLICT resolution. If the server moved on since the dialog, sync runs again and may return a new conflict.
    public func resolve(_ g: GameConfig, _ c: Conflict, _ choice: ConflictChoice, progress: SyncProgress? = nil) async throws -> SyncOutcome {
        guard let remote = try await getHead(g, c.stream.key), remote.head.revision == c.remote.revision else {
            return try await run(g, c.stream, progress, depth: 0)
        }
        let s = c.stream
        switch choice {
        case .keepOther:
            return try await pullRetrying(g, s, remote.head, expect: nil, progress, depth: 0)
        case .keepBoth where g.split == .folders:
            // remote copy into "<name> (<device> <yyyy-mm-dd>)": a new stream, pushed on the next sync
            let zip = try await fetch(g, s.key, snapshotKey: remote.head.snapshot.key, tag: remote.head.revision,
                                      size: remote.head.snapshot.size, sha256: remote.head.snapshot.sha256, progress)
            defer { try? fm.removeItem(at: zip) }
            guard let created = remote.head.createdDate else { throw SyncError.corruptSnapshot("invalid creation time") }
            let date = DateFormatter()
            date.locale = Locale(identifier: "en_US_POSIX")
            date.timeZone = TimeZone(identifier: "UTC")
            date.dateFormat = "yyyy-MM-dd"
            let base = "\(s.folder) (\(sanitizeFolderName(remote.head.device.name)) \(date.string(from: created)))"
            var name = base
            var n = 2
            while fm.fileExists(atPath: g.root.appendingPathComponent(name).path) {
                name = "\(base) (\(n))"
                n += 1
            }
            let staging = stagingDir(g)
            let new = staging.appendingPathComponent("new-both-\(remote.head.revision)")
            try? fm.removeItem(at: new)
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            try ZipStore.extract(zip, to: new, globs: g.globs)
            try fm.moveItem(at: new, to: g.root.appendingPathComponent(name))
            return try await keepThis(g, s, remote, progress)
        case .keepBoth:
            // like the desktop client: one folder cannot hold both
            throw SyncError.badConfig("Keep both needs one folder per save; choose Keep this or Keep other")
        case .keepThis:
            return try await keepThis(g, s, remote, progress)
        }
    }

    private func keepThis(_ g: GameConfig, _ s: StreamRef, _ remote: (head: Head, etag: String), _ progress: SyncProgress?) async throws -> SyncOutcome {
        let dir = folderURL(g, s.folder)
        var lock: FileLock?
        switch try takeLock(g, dir) {
        case .busy: return .inUse
        case .held(let l): lock = l
        case .none: break
        }
        defer { lock?.unlock() }
        let h = remote.head
        let pin = Head.Pin(revision: h.revision, reason: "conflict", device: h.device.name, createdAt: h.createdAt, size: h.snapshot.size)
        return try await push(g, s, lock: lock, head: h, etag: remote.etag, pin: pin, progress, depth: 0)
    }

    /// "Download again" for a stream deleted here.
    public func downloadAgain(_ g: GameConfig, _ s: StreamRef, progress: SyncProgress? = nil) async throws -> SyncOutcome {
        guard let remote = try await getHead(g, s.key) else { return .nothing }
        let stream = StreamRef(key: s.key, folder: try checkedFolder(g, remote.head.name, key: s.key))
        return try await pullRetrying(g, stream, remote.head, expect: nil, progress, depth: 0)
    }

    /// "Stop syncing it" for a stream deleted here. Nothing is deleted on the server.
    public func stopSyncing(_ g: GameConfig, _ s: StreamRef) throws {
        var st = state(g, s.key) ?? StreamState(folder: s.folder)
        st.ignored = true
        try saveState(g, s.key, st)
    }

    /// "Older versions" > Restore: a PULL of a pinned revision, then a push of it as the new head.
    public func restore(_ g: GameConfig, _ s: StreamRef, pin: Head.Pin, progress: SyncProgress? = nil) async throws -> SyncOutcome {
        guard let remote = try await getHead(g, s.key) else { return .nothing }
        let stream = StreamRef(key: s.key, folder: try checkedFolder(g, remote.head.name, key: s.key))
        let zip = try await fetch(g, s.key, snapshotKey: "snapshots/\(pin.revision).zip", tag: pin.revision, size: pin.size, sha256: nil, progress)
        defer { try? fm.removeItem(at: zip) }
        do {
            _ = try await apply(g, stream, zip: zip, tag: pin.revision, expect: nil)
        } catch Retry.inUse {
            return .inUse
        }
        // baseline = the head we restored over, fingerprint unknown: the next step sees a local change and pushes
        try saveState(g, s.key, StreamState(lastSyncedRevision: remote.head.revision, lastSyncedSha256: remote.head.snapshot.sha256,
                                            fingerprint: "", folder: stream.folder))
        return try await run(g, stream, progress, depth: 0)
    }

    /// "Older versions" > Delete: unpin, then GC.
    public func unpin(_ g: GameConfig, _ s: StreamRef, revision: String) async throws {
        for _ in 0..<3 {
            guard let remote = try await getHead(g, s.key) else { return }
            var h = remote.head
            guard h.pinned.contains(where: { $0.revision == revision }) else { return }
            h.pinned.removeAll { $0.revision == revision }
            do {
                try await s3.put(streamBase(g, s.key) + "head.json", data: try h.encoded(), condition: .ifMatch(remote.etag))
                await gc(g, s.key, h)
                return
            } catch SyncError.preconditionFailed {
                continue
            }
        }
        throw SyncError.preconditionFailed(412)
    }
}

public enum ProbeResult: Equatable {
    case ok
    /// Conditional writes are not honoured: sync stays off.
    case unsupported(String)
    case failed(SyncError)
}

extension S3Client {
    /// Connection test (section 5): sync may be enabled only after `.ok`.
    public func connectionTest(prefix: String, deviceId: String) async -> ProbeResult {
        var p = prefix.trimmingCharacters(in: .whitespaces)
        if !p.isEmpty && !p.hasSuffix("/") { p += "/" }
        let key = p + "crow/v1/.probe/" + deviceId
        let body = Data("crow probe".utf8)
        func expect412(_ condition: WriteCondition, _ step: String) async throws -> ProbeResult? {
            do {
                try await put(key, data: body, condition: condition)
                return .unsupported("\(step) was accepted; it must be refused")
            } catch SyncError.preconditionFailed(let code) {
                return code == 412 ? nil : .unsupported("\(step) returned \(code), not 412")
            }
        }
        do {
            // a probe left by an earlier, interrupted test would make step 1 fail
            try await delete(key)
            try await put(key, data: body, condition: .ifNoneMatchAny)
            if let r = try await expect412(.ifNoneMatchAny, "A second create-only write") { try? await delete(key); return r }
            if let r = try await expect412(.ifMatch("\"0000\""), "A write with a wrong If-Match") { try? await delete(key); return r }
            guard try await get(key)?.data == body else { try? await delete(key); return .unsupported("Reading the probe back failed") }
            guard try await list(prefix: key).objects.contains(where: { $0.key == key }) else {
                try? await delete(key)
                return .unsupported("Listing did not show the probe")
            }
            try await delete(key)
            return .ok
        } catch let e as SyncError {
            try? await delete(key)
            if case .preconditionFailed = e { return .unsupported("A create-only write was refused") }
            return .failed(e)
        } catch {
            return .failed(SyncError.wrap(error))
        }
    }
}
