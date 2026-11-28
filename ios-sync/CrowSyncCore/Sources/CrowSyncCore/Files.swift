import Foundation
import CryptoKit

/// include/exclude globs from the manifest (docs/SYNC.md section 1). Matching is case-sensitive and
/// works on Unicode scalars, never on canonically-equivalent Characters.
public struct GlobSet: Equatable {
    public var include: [String]
    public var exclude: [String]

    public init(include: [String], exclude: [String]) {
        self.include = include
        self.exclude = exclude
    }

    public func matches(_ path: String) -> Bool {
        include.contains { Self.match($0, path) } && !exclude.contains { Self.match($0, path) }
    }

    /// `*` any run except `/`, `?` one character except `/`, `**` as a whole segment = zero or more segments.
    public static func match(_ pattern: String, _ path: String) -> Bool {
        let p = pattern.split(separator: "/", omittingEmptySubsequences: false).map { Array($0.unicodeScalars) }
        let s = path.split(separator: "/", omittingEmptySubsequences: false).map { Array($0.unicodeScalars) }
        return matchSegments(p[...], s[...])
    }

    private static let starstar = Array("**".unicodeScalars)

    private static func matchSegments(_ p: ArraySlice<[Unicode.Scalar]>, _ s: ArraySlice<[Unicode.Scalar]>) -> Bool {
        guard let first = p.first else { return s.isEmpty }
        if first == starstar {
            var rest = s
            while true {
                if matchSegments(p.dropFirst(), rest) { return true }
                if rest.isEmpty { return false }
                rest = rest.dropFirst()
            }
        }
        guard let seg = s.first, matchSegment(first[...], seg[...]) else { return false }
        return matchSegments(p.dropFirst(), s.dropFirst())
    }

    private static func matchSegment(_ p: ArraySlice<Unicode.Scalar>, _ s: ArraySlice<Unicode.Scalar>) -> Bool {
        guard let c = p.first else { return s.isEmpty }
        if c == "*" {
            var rest = s
            while true {
                if matchSegment(p.dropFirst(), rest) { return true }
                if rest.isEmpty { return false }
                rest = rest.dropFirst()
            }
        }
        guard let x = s.first, c == "?" || c == x else { return false }
        return matchSegment(p.dropFirst(), s.dropFirst())
    }
}

/// One regular file of a stream's synced set.
public struct LocalFile: Equatable {
    /// Relative to the stream folder, `/` separators, name as stored on disk.
    public let path: String
    public let url: URL
    public let size: Int64
    public let mtimeNs: Int64
}

/// Byte order of the UTF-8 path, as the zip and the fingerprint require (Swift's String `<` is not byte order).
func utf8Less(_ a: String, _ b: String) -> Bool {
    Array(a.utf8).lexicographicallyPrecedes(Array(b.utf8))
}

/// Synced file set of a stream folder: regular files only (no symlinks), sorted by UTF-8 bytes.
/// A missing folder gives an empty set.
public func scanFiles(_ root: URL, _ globs: GlobSet) throws -> [LocalFile] {
    var out = [LocalFile]()
    func walk(_ dir: URL, _ rel: String) throws {
        for name in try FileManager.default.contentsOfDirectory(atPath: dir.path) {
            let url = dir.appendingPathComponent(name)
            let path = rel.isEmpty ? name : rel + "/" + name
            var st = stat()
            guard lstat(url.path, &st) == 0 else { continue }
            switch st.st_mode & S_IFMT {
            case S_IFDIR:
                try walk(url, path)
            case S_IFREG:
                if globs.matches(path) {
                    let ns = Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec)
                    out.append(LocalFile(path: path, url: url, size: Int64(st.st_size), mtimeNs: ns))
                }
            default:
                continue // symlinks, sockets, ...
            }
        }
    }
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else { return [] }
    try walk(root, "")
    return out.sorted { utf8Less($0.path, $1.path) }
}

/// sha256 of "<path>\t<size>\t<mtime_ns>\n" per file, sorted by path (section 4).
public func fingerprint(_ files: [LocalFile]) -> String {
    var h = SHA256()
    for f in files {
        h.update(data: Data("\(f.path)\t\(f.size)\t\(f.mtimeNs)\n".utf8))
    }
    return hex(Data(h.finalize()))
}

/// `w-` + first 16 hex of sha256(UTF-8(NFC(name))) for split "folders"; section 2.
public func streamKey(folder name: String) -> String {
    "w-" + String(sha256Hex(Data(name.precomposedStringWithCanonicalMapping.utf8)).prefix(16))
}
