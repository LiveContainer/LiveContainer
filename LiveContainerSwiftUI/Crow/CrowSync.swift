import Foundation
import SwiftUI
import Security
import CryptoKit
import CrowSyncCore

/// The manifest's optional `saves` key (docs/SYNC.md section 1). Decoding is lenient so a bad entry never breaks the library.
struct CrowSaves: Codable, Hashable {
    let id: String
    let split: String
    let lock: String?
    let include: [String]
    let exclude: [String]
    let paths: [String: String]

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? ""
        split = (try? c.decodeIfPresent(String.self, forKey: .split)) ?? ""
        lock = (try? c.decodeIfPresent(String.self, forKey: .lock)) ?? nil
        include = (try? c.decodeIfPresent([String].self, forKey: .include)) ?? []
        exclude = (try? c.decodeIfPresent([String].self, forKey: .exclude)) ?? []
        paths = (try? c.decodeIfPresent([String: String].self, forKey: .paths)) ?? [:]
    }
}

/// Access key id and secret live in the Keychain only (service `crow.sync`, this device, after first unlock).
enum CrowKeychain {
    static let service = "crow.sync"
    static let keyIdAccount = "accessKeyId"
    static let secretAccount = "secretAccessKey"

    static func get(_ account: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func set(_ account: String, _ value: String) -> Bool {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
        SecItemDelete(q as CFDictionary)
        guard !value.isEmpty else { return true }
        var add = q
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
}

enum CrowSyncKeys {
    static let endpoint = "crow.sync.endpoint"
    static let region = "crow.sync.region"
    static let bucket = "crow.sync.bucket"
    static let prefix = "crow.sync.prefix"
    static let deviceName = "crow.sync.deviceName"
    static let deviceId = "crow.sync.deviceId"
    /// Hash of the settings the connection test passed with; sync is on only while they are unchanged.
    static let verified = "crow.sync.verified"
    /// Games with sync turned on (off by default: a Horizon world can be hundreds of MB).
    static let enabledApps = "crow.sync.enabledApps"
    static let lastSynced = "crow.sync.lastSynced"
}

/// Per-app badge (docs/SYNC.md section 6).
enum CrowSyncBadge: Equatable {
    case notYet, syncing, synced(Date), waiting, offline, inUse, conflict, error(String)

    var text: String {
        switch self {
        case .notYet: return "Not synced yet"
        case .syncing: return "Syncing…"
        case .synced(let d):
            if Date().timeIntervalSince(d) < 60 { return "Synced just now" }
            let f = RelativeDateTimeFormatter()
            f.unitsStyle = .short
            return "Synced \(f.localizedString(for: d, relativeTo: Date()))"
        case .waiting: return "Waiting to upload"
        case .offline: return "Offline – will retry"
        case .inUse: return "In use"
        case .conflict: return "Conflict – tap to choose"
        case .error(let why): return "Error: \(why)"
        }
    }

    var icon: String {
        switch self {
        case .notYet, .waiting: return "icloud.and.arrow.up"
        case .syncing: return "arrow.triangle.2.circlepath"
        case .synced: return "checkmark.icloud"
        case .offline: return "icloud.slash"
        case .inUse: return "lock"
        case .conflict, .error: return "exclamationmark.triangle.fill"
        }
    }

    var color: Color {
        switch self {
        case .synced: return .crowGreenText
        case .conflict, .error: return .orange
        case .syncing: return .crowBlue
        default: return .crowDim
        }
    }

    /// Higher wins when several streams report.
    var rank: Int {
        switch self {
        case .notYet, .syncing, .synced: return 0
        case .waiting: return 1
        case .inUse: return 2
        case .offline: return 3
        case .error: return 4
        case .conflict: return 5
        }
    }
}

/// Pre-Play sync shown by the launch cover.
struct CrowPlaySync: Equatable {
    let app: CrowAppEntry
    var phase: SyncPhase = .checking
    var done: Int64 = 0
    var total: Int64 = 0
    var canSkip = false
}

struct CrowPendingConflict: Identifiable {
    let id = UUID()
    let app: CrowAppEntry
    let game: GameConfig
    let conflict: Conflict
}

struct CrowPendingDeleted: Identifiable {
    let id = UUID()
    let app: CrowAppEntry
    let game: GameConfig
    let stream: StreamRef
    let head: Head
}

struct CrowOlderVersion: Identifiable {
    var id: String { stream.key + "/" + pin.revision }
    let game: GameConfig
    let stream: StreamRef
    let pin: Head.Pin
}

/// Save sync in Crow: settings, timing rules (pull before Play, push on launch/foreground, Sync now), badges and choices.
/// The algorithm itself is CrowSyncCore (ios-sync/CrowSyncCore).
@MainActor
final class CrowSync: ObservableObject {
    static let shared = CrowSync()

    enum Reason { case launch, foreground, play, manual, retry }

    @Published private(set) var badges: [String: CrowSyncBadge] = [:]
    @Published var conflicts: [CrowPendingConflict] = []
    /// The conflict sheet on screen.
    @Published var shownConflict: CrowPendingConflict?
    @Published var deleted: [CrowPendingDeleted] = []
    @Published private(set) var play: CrowPlaySync?
    /// Bumped when settings change, so views re-read `isEnabled`.
    @Published private(set) var settingsVersion = 0

    private var inFlight = Set<String>()
    private var recovered = Set<String>()
    private var playTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var retryAttempt = 0
    private let defaults = UserDefaults.standard

    private init() {
        for (id, t) in defaults.dictionary(forKey: CrowSyncKeys.lastSynced) as? [String: Double] ?? [:] {
            badges[id] = .synced(Date(timeIntervalSince1970: t))
        }
    }

    // MARK: settings

    var deviceId: String {
        if let id = defaults.string(forKey: CrowSyncKeys.deviceId) { return id }
        let id = UUID().uuidString.lowercased()
        defaults.set(id, forKey: CrowSyncKeys.deviceId)
        return id
    }

    var deviceName: String {
        let n = setting(CrowSyncKeys.deviceName)
        return n.isEmpty ? UIDevice.current.name : n
    }

    func setting(_ key: String) -> String {
        defaults.string(forKey: key)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private func signature(endpoint: String, region: String, bucket: String, prefix: String, keyId: String, secret: String) -> String {
        let s = [endpoint, region, bucket, prefix, keyId, secret].joined(separator: "\n")
        return SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private var currentSignature: String? {
        guard let keyId = CrowKeychain.get(CrowKeychain.keyIdAccount), let secret = CrowKeychain.get(CrowKeychain.secretAccount) else { return nil }
        return signature(endpoint: setting(CrowSyncKeys.endpoint), region: setting(CrowSyncKeys.region), bucket: setting(CrowSyncKeys.bucket),
                         prefix: setting(CrowSyncKeys.prefix), keyId: keyId, secret: secret)
    }

    private var enabledCache: (version: Int, value: Bool)?

    /// Sync runs only after the connection test passed with exactly the current settings.
    var isEnabled: Bool {
        if let c = enabledCache, c.version == settingsVersion { return c.value }
        let value = currentSignature.map { defaults.string(forKey: CrowSyncKeys.verified) == $0 } ?? false
        enabledCache = (settingsVersion, value)
        return value
    }

    func isOn(_ app: CrowAppEntry) -> Bool {
        app.saves != nil && (defaults.stringArray(forKey: CrowSyncKeys.enabledApps) ?? []).contains(app.id)
    }

    func setOn(_ app: CrowAppEntry, _ on: Bool) {
        var set = Set(defaults.stringArray(forKey: CrowSyncKeys.enabledApps) ?? [])
        if on { set.insert(app.id) } else { set.remove(app.id) }
        defaults.set(Array(set).sorted(), forKey: CrowSyncKeys.enabledApps)
        settingsVersion += 1
        if on { Task { await syncApp(app, reason: .manual) } }
    }

    func badge(_ app: CrowAppEntry) -> CrowSyncBadge {
        if conflicts.contains(where: { $0.app.id == app.id }) { return .conflict }
        return badges[app.id] ?? .notYet
    }

    /// Saves the form, stores the key in the Keychain and runs the connection test; sync turns on only if it passes.
    func testConnection(endpoint: String, region: String, bucket: String, prefix: String, deviceName: String,
                        keyId: String, secret: String) async -> (ok: Bool, message: String) {
        let t = { (s: String) in s.trimmingCharacters(in: .whitespacesAndNewlines) }
        var endpoint = t(endpoint)
        while endpoint.hasSuffix("/") { endpoint.removeLast() }
        let region = t(region).isEmpty ? "auto" : t(region)
        let bucket = t(bucket), prefix = t(prefix), keyId = t(keyId), secret = t(secret)
        defaults.set(endpoint, forKey: CrowSyncKeys.endpoint)
        defaults.set(region, forKey: CrowSyncKeys.region)
        defaults.set(bucket, forKey: CrowSyncKeys.bucket)
        defaults.set(prefix, forKey: CrowSyncKeys.prefix)
        defaults.set(t(deviceName), forKey: CrowSyncKeys.deviceName)
        defaults.removeObject(forKey: CrowSyncKeys.verified)
        defer { settingsVersion += 1 }
        guard CrowKeychain.set(CrowKeychain.keyIdAccount, keyId), CrowKeychain.set(CrowKeychain.secretAccount, secret) else {
            return (false, "Could not save the key in the Keychain.")
        }
        guard !endpoint.isEmpty, !bucket.isEmpty, !keyId.isEmpty, !secret.isEmpty else {
            return (false, "Fill in the endpoint, bucket, access key ID and secret.")
        }
        let client: S3Client
        do {
            client = try makeClient()
        } catch {
            return (false, (error as? SyncError)?.description ?? error.localizedDescription)
        }
        switch await client.connectionTest(prefix: prefix, deviceId: deviceId) {
        case .ok:
            defaults.set(signature(endpoint: endpoint, region: region, bucket: bucket, prefix: prefix, keyId: keyId, secret: secret),
                         forKey: CrowSyncKeys.verified)
            Task { await syncAll(.manual) }
            return (true, "Connected. Sync is on.")
        case .unsupported(let why):
            return (false, "This storage does not support safe writes. Sync stays off. (\(why))")
        case .failed(.forbidden):
            return (false, "Check your key: the storage refused it. It needs Object Read & Write on this bucket.")
        case .failed(.network):
            return (false, "Could not reach the storage. Check the endpoint and your connection.")
        case .failed(.notFound):
            return (false, "The bucket was not found. Check the bucket name and the endpoint.")
        case .failed(let e):
            return (false, "The connection test failed: \(e.description).")
        }
    }

    /// Turns sync off (the settings and key stay; Test connection turns it on again).
    func disable() {
        defaults.removeObject(forKey: CrowSyncKeys.verified)
        settingsVersion += 1
    }

    private func makeClient() throws -> S3Client {
        guard let url = URL(string: setting(CrowSyncKeys.endpoint)), url.scheme == "https", url.host != nil else {
            throw SyncError.badConfig("Endpoint must start with https://")
        }
        guard let keyId = CrowKeychain.get(CrowKeychain.keyIdAccount), let secret = CrowKeychain.get(CrowKeychain.secretAccount) else {
            throw SyncError.badConfig("No key saved")
        }
        let region = setting(CrowSyncKeys.region)
        return try S3Client(endpoint: url, bucket: setting(CrowSyncKeys.bucket),
                            signer: SigV4(accessKeyId: keyId, secretKey: secret, region: region.isEmpty ? "auto" : region),
                            transport: URLSessionTransport())
    }

    private func makeEngine() throws -> SyncEngine {
        let fm = FileManager.default
        // Crow's own data, never the guest's folder: Library/Application Support/{sync,sync-backups}
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("crow-sync")
        try fm.createDirectory(at: support, withIntermediateDirectories: true)
        return try SyncEngine(s3: try makeClient(), prefix: setting(CrowSyncKeys.prefix),
                              device: DeviceInfo(id: deviceId, name: deviceName, platform: "ios"), dataDir: support, cacheDir: caches)
    }

    // MARK: paths

    /// `paths.ios` inside the guest's container HOME (the app's selected LC data container).
    /// nil when the app has no container yet or uses an external (bookmarked) folder.
    func saveRoot(_ app: CrowAppEntry) -> URL? {
        guard let saves = app.saves, let rel = saves.paths["ios"], let lc = CrowStore.shared.lcApp(app) else { return nil }
        let parts = rel.split(separator: "/")
        guard !rel.hasPrefix("/"), !parts.contains(where: { $0 == ".." || $0 == "." }) else { return nil }
        guard let container = lc.uiSelectedContainer ?? lc.uiContainers.first(where: { $0.folderName == lc.uiDefaultDataFolder }) ?? lc.uiContainers.first,
              container.storageBookMark == nil else { return nil }
        return parts.reduce(container.containerURL) { $0.appendingPathComponent(String($1)) }
    }

    func game(_ app: CrowAppEntry) throws -> GameConfig? {
        guard let saves = app.saves, let root = saveRoot(app) else { return nil }
        return try GameConfig(appId: app.id, savesId: saves.id, split: saves.split, lock: saves.lock,
                              include: saves.include, exclude: saves.exclude, root: root)
    }

    /// Apps this device can sync now.
    var syncableApps: [CrowAppEntry] {
        CrowStore.shared.apps.filter { isOn($0) && saveRoot($0) != nil }
    }

    // MARK: running

    /// Crow launch / foreground / retry: sync every enabled app (the push after a game session happens here).
    func syncAll(_ reason: Reason) async {
        guard isEnabled else { return }
        let box = BackgroundTaskBox()
        box.begin()
        defer { box.end() }
        for app in syncableApps {
            await syncApp(app, reason: reason)
        }
    }

    /// Syncs every stream of one app. Never throws: the outcome lands in `badges`, `conflicts` and `deleted`.
    func syncApp(_ app: CrowAppEntry, reason: Reason) async {
        guard isEnabled, isOn(app) else { return }
        while inFlight.contains(app.id) {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        inFlight.insert(app.id)
        defer { inFlight.remove(app.id) }
        let previous = badges[app.id]
        var badge = CrowSyncBadge.synced(Date())
        func worse(_ b: CrowSyncBadge) { if b.rank > badge.rank { badge = b } }
        do {
            guard let game = try game(app) else { return }
            let engine = try makeEngine()
            if !recovered.contains(game.gameId) {
                engine.recover(game) // crash recovery before this run's first sync of the game
                recovered.insert(game.gameId)
            }
            badges[app.id] = .syncing
            let running = CrowStore.shared.lcApp(app)?.isAppRunning ?? false
            let progress = reason == .play ? playProgress() : nil
            for stream in try await engine.streams(game) {
                // multitask mode: a stream without a lock is skipped while LC runs the app
                if game.lock == nil && running && reason != .play {
                    if engine.hasLocalChanges(game, stream) { worse(.waiting) }
                    continue
                }
                switch try await engine.sync(game, stream, progress: progress) {
                case .conflict(let c):
                    conflicts.removeAll { $0.app.id == app.id && $0.conflict.stream.key == c.stream.key }
                    conflicts.append(CrowPendingConflict(app: app, game: game, conflict: c))
                    worse(.conflict)
                case .deletedHere(let head):
                    if !deleted.contains(where: { $0.app.id == app.id && $0.stream.key == stream.key }) {
                        deleted.append(CrowPendingDeleted(app: app, game: game, stream: stream, head: head))
                    }
                case .inUse:
                    worse(.inUse)
                default:
                    conflicts.removeAll { $0.app.id == app.id && $0.conflict.stream.key == stream.key }
                }
            }
            retryAttempt = 0
        } catch SyncError.cancelled {
            badges[app.id] = previous
            return
        } catch let e as SyncError {
            if e.isRetryable {
                worse(.offline)
                scheduleRetry()
            } else {
                worse(.error(e.description))
            }
        } catch {
            worse(.error(error.localizedDescription))
        }
        if case .synced(let d) = badge {
            var all = defaults.dictionary(forKey: CrowSyncKeys.lastSynced) as? [String: Double] ?? [:]
            all[app.id] = d.timeIntervalSince1970
            defaults.set(all, forKey: CrowSyncKeys.lastSynced)
        }
        badges[app.id] = badge
    }

    private func scheduleRetry() {
        guard retryTask == nil else { return }
        let delay = Backoff.delay(attempt: retryAttempt)
        retryAttempt += 1
        retryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self else { return }
            self.retryTask = nil
            await self.syncAll(.retry)
        }
    }

    /// Progress for the launch cover, at most ~10 updates a second.
    private func playProgress() -> SyncProgress {
        let throttle = CrowThrottle()
        return { [weak self] phase, done, total in
            guard throttle.pass(phase) else { return }
            Task { @MainActor in
                guard let self, self.play != nil else { return }
                self.play?.phase = phase
                self.play?.done = done
                self.play?.total = total
            }
        }
    }

    // MARK: Play

    /// Syncs this app's saves before launching it. In LC's normal mode the guest replaces Crow's process,
    /// so this is the last chance. Offline or failing sync never blocks the game.
    func play(_ app: CrowAppEntry) {
        guard play == nil else { return }
        guard isEnabled, isOn(app), saveRoot(app) != nil else {
            CrowStore.shared.play(app)
            return
        }
        play = CrowPlaySync(app: app)
        let skip = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if !Task.isCancelled { self?.play?.canSkip = true }
        }
        playTask = Task { [weak self] in
            guard let self else { return }
            await self.syncApp(app, reason: .play)
            skip.cancel()
            guard self.play != nil else { return } // the user skipped or cancelled
            self.play = nil
            if let c = self.conflicts.first(where: { $0.app.id == app.id }) {
                self.shownConflict = c // choose first, then press Play again
                return
            }
            CrowStore.shared.play(app)
        }
    }

    /// "Play without syncing": stops the network part; a swap already running finishes first (launching ends Crow).
    func playWithoutSyncing() {
        guard let p = play else { return }
        play = nil
        let task = playTask
        task?.cancel()
        Task {
            _ = await task?.value
            CrowStore.shared.play(p.app)
        }
    }

    func cancelPlay() {
        play = nil
        playTask?.cancel()
    }

    // MARK: choices

    /// Returns a message to show, or nil when done.
    func resolve(_ item: CrowPendingConflict, _ choice: ConflictChoice) async -> String? {
        do {
            let outcome = try await makeEngine().resolve(item.game, item.conflict, choice)
            conflicts.removeAll { $0.id == item.id }
            switch outcome {
            case .conflict(let c):
                conflicts.append(CrowPendingConflict(app: item.app, game: item.game, conflict: c))
                return "The other device changed it again. Choose again."
            case .inUse:
                return "The save is in use. Close the game and try again."
            default:
                await syncApp(item.app, reason: .manual)
                return nil
            }
        } catch {
            return "Could not finish: \((error as? SyncError)?.description ?? error.localizedDescription)"
        }
    }

    func downloadAgain(_ item: CrowPendingDeleted) async {
        deleted.removeAll { $0.id == item.id }
        _ = try? await makeEngine().downloadAgain(item.game, item.stream)
        await syncApp(item.app, reason: .manual)
    }

    func stopSyncing(_ item: CrowPendingDeleted) {
        deleted.removeAll { $0.id == item.id }
        try? makeEngine().stopSyncing(item.game, item.stream)
    }

    /// Pinned revisions of every stream of an app, for "Older versions".
    func olderVersions(_ app: CrowAppEntry) async throws -> [CrowOlderVersion] {
        guard let game = try game(app) else { return [] }
        let engine = try makeEngine()
        var out = [CrowOlderVersion]()
        for s in try await engine.streams(game) {
            guard let head = try await engine.remoteHead(game, s.key) else { continue }
            let stream = StreamRef(key: s.key, folder: game.split == .none ? "main" : head.name)
            for pin in head.pinned.reversed() { out.append(CrowOlderVersion(game: game, stream: stream, pin: pin)) }
        }
        return out
    }

    func restore(_ app: CrowAppEntry, _ v: CrowOlderVersion) async throws {
        _ = try await makeEngine().restore(v.game, v.stream, pin: v.pin)
        await syncApp(app, reason: .manual)
    }

    func unpin(_ v: CrowOlderVersion) async throws {
        try await makeEngine().unpin(v.game, v.stream, revision: v.pin.revision)
    }
}

/// Lets an upload that is already running finish when Crow goes to the background. Never relied on.
@MainActor
private final class BackgroundTaskBox {
    private var id = UIBackgroundTaskIdentifier.invalid

    func begin() {
        id = UIApplication.shared.beginBackgroundTask(withName: "crow.sync") { [weak self] in
            Task { @MainActor in self?.end() }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

private final class CrowThrottle {
    private var last = Date.distantPast
    private var phase: SyncPhase?
    private let lock = NSLock()

    func pass(_ p: SyncPhase) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let now = Date()
        guard p != phase || now.timeIntervalSince(last) >= 0.1 else { return false }
        last = now
        phase = p
        return true
    }
}
