import Foundation
import CryptoKit

extension GitReleaseImport {
    // A checksum companion is untrusted text. Accept one hash, optionally
    // followed by the exact asset filename; reject multiple or mismatched lines.
    static func parseCompanion(_ data: Data, filename: String) -> Integrity {
        guard data.count <= 4096, let text = String(data: data, encoding: .utf8) else {
            return Integrity(publishedDigest: "invalid")
        }
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.contains("\n"), !line.contains("\r"), line.count >= 64 else {
            return Integrity(publishedDigest: "invalid")
        }
        let hash = String(line.prefix(64))
        let tail = String(line.dropFirst(64))
        let expected = tail.trimmingCharacters(in: .whitespaces)
        guard tail.isEmpty || (tail.first?.isWhitespace == true && (expected == filename || expected == "*" + filename)) else {
            return Integrity(publishedDigest: "invalid")
        }
        return Integrity(publishedDigest: "sha256:" + hash)
    }

    private final class ChecksumRedirectGuard: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func resolveIntegrity(_ asset: Asset, session: URLSession = GitProviderAPI.session) async throws -> Integrity {
        guard let url = asset.checksumURL, asset.digest == nil else { return asset.integrity }
        guard let origin = asset.originalURL, url.scheme == "https", url.host == "gitlab.com",
              url.user == nil, url.password == nil, url.port == nil, url.query == nil, url.fragment == nil,
              url.deletingLastPathComponent() == origin.deletingLastPathComponent(),
              url.lastPathComponent == origin.lastPathComponent + ".sha256" else {
            return Integrity(publishedDigest: "invalid")
        }
        if session === GitProviderAPI.session { try await GitProviderAPI.cooldowns.check(.gitlab, authenticated: false) }
        let (bytes, response) = try await session.bytes(for: URLRequest(url: url, timeoutInterval: 15),
                                                        delegate: ChecksumRedirectGuard())
        if session === GitProviderAPI.session { await GitProviderAPI.cooldowns.observe(response, provider: .gitlab, authenticated: false) }
        try checkResponse(response)
        var data = Data()
        for try await byte in bytes {
            guard data.count < 4096 else { return Integrity(publishedDigest: "invalid") }
            data.append(byte)
        }
        return parseCompanion(data, filename: asset.originalURL?.lastPathComponent ?? asset.name)
    }

    struct Integrity: Codable, Equatable {
        let publishedDigest: String?

        enum Requirement: Equatable {
            case missing, sha256(String), invalid
        }

        enum VerificationError: Error {
            case mismatch
        }

        var requirement: Requirement {
            guard let publishedDigest else { return .missing }
            let normalized = publishedDigest.lowercased()
            guard normalized.hasPrefix("sha256:") else { return .invalid }
            let hex = String(normalized.dropFirst(7))
            guard hex.utf8.count == 64, hex.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
                return .invalid
            }
            return .sha256(hex)
        }

        static func verify(file: URL, expectedSHA256: String) throws {
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            var hasher = SHA256()
            while let bytes = try handle.read(upToCount: 1_048_576), !bytes.isEmpty {
                try Task.checkCancellation()
                hasher.update(data: bytes)
            }
            let actual = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            guard actual == expectedSHA256 else { throw VerificationError.mismatch }
        }
    }
}
