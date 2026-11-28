import Foundation
import CryptoKit

/// AWS Signature Version 4 (header auth), hand-rolled per docs/SYNC.md section 7.
/// Generic over headers and payload hash so AWS's published vectors can be checked.
public struct SigV4 {
    public let accessKeyId: String
    public let secretKey: String
    public let region: String
    public let service: String

    public init(accessKeyId: String, secretKey: String, region: String, service: String = "s3") {
        self.accessKeyId = accessKeyId
        self.secretKey = secretKey
        self.region = region
        self.service = service
    }

    public struct Signed {
        public let canonicalRequest: String
        public let stringToSign: String
        public let signature: String
        public let authorization: String
        /// The exact query string that was signed; send this one.
        public let canonicalQuery: String
    }

    /// RFC 3986 unreserved characters stay, every other UTF-8 byte becomes %XX (upper case).
    public static func uriEncode(_ s: String, encodeSlash: Bool = true) -> String {
        var out = ""
        for b in s.utf8 {
            switch b {
            case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"),
                 UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "."),
                 UInt8(ascii: "_"), UInt8(ascii: "~"):
                out.unicodeScalars.append(UnicodeScalar(b))
            case UInt8(ascii: "/") where !encodeSlash:
                out.append("/")
            default:
                out += String(format: "%%%02X", b)
            }
        }
        return out
    }

    public static func amzDate(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return f.string(from: date)
    }

    /// `encodedPath` is already URI-encoded; `query` is raw (name, value) pairs; `headers` must include
    /// `host` and `x-amz-date` (and `x-amz-content-sha256` for S3). `amzDate` is `yyyyMMddTHHmmssZ`.
    public func sign(method: String, encodedPath: String, query: [(String, String)], headers: [(String, String)],
                     payloadHash: String, amzDate: String) -> Signed {
        let canonicalQuery = query
            .map { (Self.uriEncode($0.0), Self.uriEncode($0.1)) }
            .sorted { Array($0.0.utf8) == Array($1.0.utf8) ? Array($0.1.utf8).lexicographicallyPrecedes(Array($1.1.utf8))
                                                          : Array($0.0.utf8).lexicographicallyPrecedes(Array($1.0.utf8)) }
            .map { "\($0.0)=\($0.1)" }
            .joined(separator: "&")
        let canon = headers
            .map { (name: $0.0.lowercased(), value: $0.1.split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ")) }
            .sorted { Array($0.name.utf8).lexicographicallyPrecedes(Array($1.name.utf8)) }
        let signedHeaders = canon.map(\.name).joined(separator: ";")
        let canonicalRequest = [
            method,
            encodedPath.isEmpty ? "/" : encodedPath,
            canonicalQuery,
            canon.map { "\($0.name):\($0.value)\n" }.joined(),
            signedHeaders,
            payloadHash,
        ].joined(separator: "\n")
        let day = String(amzDate.prefix(8))
        let scope = "\(day)/\(region)/\(service)/aws4_request"
        let stringToSign = ["AWS4-HMAC-SHA256", amzDate, scope, sha256Hex(Data(canonicalRequest.utf8))].joined(separator: "\n")
        var key = SymmetricKey(data: Data("AWS4\(secretKey)".utf8))
        for part in [day, region, service, "aws4_request"] {
            key = SymmetricKey(data: Data(HMAC<SHA256>.authenticationCode(for: Data(part.utf8), using: key)))
        }
        let signature = hex(Data(HMAC<SHA256>.authenticationCode(for: Data(stringToSign.utf8), using: key)))
        let authorization = "AWS4-HMAC-SHA256 Credential=\(accessKeyId)/\(scope), SignedHeaders=\(signedHeaders), Signature=\(signature)"
        return Signed(canonicalRequest: canonicalRequest, stringToSign: stringToSign, signature: signature,
                      authorization: authorization, canonicalQuery: canonicalQuery)
    }
}

func hex(_ data: Data) -> String {
    data.map { String(format: "%02x", $0) }.joined()
}

func sha256Hex(_ data: Data) -> String {
    hex(Data(SHA256.hash(data: data)))
}
