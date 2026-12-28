import Foundation
import CryptoKit

extension GitReleaseImport {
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
