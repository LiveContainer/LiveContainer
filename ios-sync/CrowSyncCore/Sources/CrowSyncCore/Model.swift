import Foundation

public enum SyncError: Error, Equatable, CustomStringConvertible {
    case network(String)
    case server(Int)
    case forbidden
    case notFound
    /// 412 (or 409 from AWS for racing conditional writes).
    case preconditionFailed(Int)
    case http(Int, String)
    /// head.json this Crow cannot read (format, encryption, snapshot format): "Update Crow".
    case unsupported(String)
    case corruptSnapshot(String)
    case unsafeZip(String)
    case badConfig(String)
    case io(String)
    case cancelled

    /// Network and 5xx errors retry with backoff (section 6).
    public var isRetryable: Bool {
        switch self {
        case .network, .server: return true
        default: return false
        }
    }

    /// Short text for the `Error: <short reason>` badge.
    public var description: String {
        switch self {
        case .network: return "Offline"
        case .server(let code): return "Server error \(code)"
        case .forbidden: return "Check your key"
        case .notFound: return "Not found"
        case .preconditionFailed: return "Changed on another device"
        case .http(let code, _): return "HTTP \(code)"
        case .unsupported: return "Update Crow"
        case .corruptSnapshot: return "Damaged download"
        case .unsafeZip: return "Damaged snapshot"
        case .badConfig(let why): return why
        case .io(let why): return why
        case .cancelled: return "Cancelled"
        }
    }

    static func wrap(_ error: Error) -> SyncError {
        if let e = error as? SyncError { return e }
        if error is CancellationError { return .cancelled }
        if let u = error as? URLError {
            return u.code == .cancelled ? .cancelled : .network(u.localizedDescription)
        }
        return .io((error as NSError).localizedDescription)
    }
}

/// Retry schedule while Crow is open: 5 s, 15 s, 60 s, then 5 min (capped). `attempt` starts at 0.
public enum Backoff {
    public static let delays: [TimeInterval] = [5, 15, 60, 300]
    public static func delay(attempt: Int) -> TimeInterval {
        delays[min(max(attempt, 0), delays.count - 1)]
    }
}

public struct DeviceInfo: Codable, Equatable {
    public var id: String
    public var name: String
    public var platform: String
    public init(id: String, name: String, platform: String = "ios") {
        self.id = id
        self.name = name
        self.platform = platform
    }
}

/// head.json (section 2). `parent` and `encryption` are always written, as null when empty.
public struct Head: Codable, Equatable {
    public struct Snapshot: Codable, Equatable {
        public var key: String
        public var format: String
        public var sha256: String
        public var size: Int64
        public var files: Int
    }
    public struct Game: Codable, Equatable {
        public var build: String?
        public var dataVersion: Int?
        public var mods: [String]?
    }
    public struct Pin: Codable, Equatable {
        public var revision: String
        public var reason: String
        public var device: String
        public var createdAt: String
        public var size: Int64
    }

    public var format: Int
    public var gameId: String
    public var stream: String
    public var name: String
    public var revision: String
    public var parent: String?
    public var device: DeviceInfo
    public var createdAt: String
    public var snapshot: Snapshot
    /// True when the file has a non-null `encryption` (v2): such heads are refused.
    public var encrypted: Bool
    public var game: Game?
    public var history: [String]
    public var pinned: [Pin]

    enum CodingKeys: String, CodingKey {
        case format, gameId, stream, name, revision, parent, device, createdAt, snapshot, encryption, game, history, pinned
    }

    init(format: Int = 1, gameId: String, stream: String, name: String, revision: String, parent: String?, device: DeviceInfo,
         createdAt: String, snapshot: Snapshot, game: Game? = nil, history: [String], pinned: [Pin]) {
        self.format = format
        self.gameId = gameId
        self.stream = stream
        self.name = name
        self.revision = revision
        self.parent = parent
        self.device = device
        self.createdAt = createdAt
        self.snapshot = snapshot
        self.encrypted = false
        self.game = game
        self.history = history
        self.pinned = pinned
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decode(Int.self, forKey: .format)
        gameId = try c.decode(String.self, forKey: .gameId)
        stream = try c.decode(String.self, forKey: .stream)
        name = try c.decode(String.self, forKey: .name)
        revision = try c.decode(String.self, forKey: .revision)
        parent = try c.decodeIfPresent(String.self, forKey: .parent)
        device = try c.decode(DeviceInfo.self, forKey: .device)
        createdAt = try c.decode(String.self, forKey: .createdAt)
        snapshot = try c.decode(Snapshot.self, forKey: .snapshot)
        encrypted = try c.contains(.encryption) && !c.decodeNil(forKey: .encryption)
        game = try? c.decodeIfPresent(Game.self, forKey: .game)
        history = try c.decodeIfPresent([String].self, forKey: .history) ?? []
        pinned = try c.decodeIfPresent([Pin].self, forKey: .pinned) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(format, forKey: .format)
        try c.encode(gameId, forKey: .gameId)
        try c.encode(stream, forKey: .stream)
        try c.encode(name, forKey: .name)
        try c.encode(revision, forKey: .revision)
        if let parent { try c.encode(parent, forKey: .parent) } else { try c.encodeNil(forKey: .parent) }
        try c.encode(device, forKey: .device)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(snapshot, forKey: .snapshot)
        try c.encodeNil(forKey: .encryption)
        try c.encodeIfPresent(game, forKey: .game)
        try c.encode(history, forKey: .history)
        try c.encode(pinned, forKey: .pinned)
    }

    public static func decode(_ data: Data) throws -> Head {
        let head: Head
        do {
            head = try JSONDecoder().decode(Head.self, from: data)
        } catch {
            // a head we cannot even parse may be from a newer format
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let f = obj["format"] as? Int, f > 1 {
                throw SyncError.unsupported("head.json format \(f)")
            }
            throw SyncError.corruptSnapshot("head.json is not valid: \(error.localizedDescription)")
        }
        guard head.format <= 1 else { throw SyncError.unsupported("head.json format \(head.format)") }
        guard !head.encrypted else { throw SyncError.unsupported("encrypted head") }
        guard head.snapshot.format == "zip-store-v1" else { throw SyncError.unsupported("snapshot format \(head.snapshot.format)") }
        // Revisions become staging directory names and snapshot paths; never accept path separators.
        let revisions = [head.revision] + head.history + head.pinned.map(\.revision) + (head.parent.map { [$0] } ?? [])
        guard revisions.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 } }) else {
            throw SyncError.corruptSnapshot("unsafe revision")
        }
        return head
    }

    public func encoded() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes, .prettyPrinted]
        return try e.encode(self)
    }

    /// Display date of `createdAt` (ISO 8601 UTC).
    public var createdDate: Date? { parseISO(createdAt) }
}

func isoNow(_ date: Date) -> String {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime]
    return f.string(from: date)
}

func parseISO(_ s: String) -> Date? {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let d = f.date(from: s) { return d }
    f.formatOptions = [.withInternetDateTime]
    return f.date(from: s)
}

/// Per-stream local state (section 4), one JSON file per `<gameId>/<streamKey>` in Crow's own data.
public struct StreamState: Codable, Equatable {
    public var lastSyncedRevision: String?
    public var lastSyncedSha256: String?
    public var fingerprint: String?
    public var folder: String
    /// "retry" after a network/5xx error, else nil.
    public var pending: String?
    /// Device-local extension: the user chose "Stop syncing it" for a stream deleted here.
    public var ignored: Bool?
}

/// One sync unit of a game.
public struct StreamRef: Equatable, Hashable {
    public let key: String
    /// Folder name for split "folders" (the world), "main" for split "none".
    public let folder: String
    public init(key: String, folder: String) { self.key = key; self.folder = folder }
}
