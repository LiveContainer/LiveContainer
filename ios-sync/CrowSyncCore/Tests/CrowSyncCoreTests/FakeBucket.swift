import Foundation
@testable import CrowSyncCore

/// In-memory S3 bucket behind the HTTPTransport seam. Honours If-None-Match: * and If-Match like R2/S3,
/// supports ListObjectsV2 (with paging) and multipart uploads. Tests drive offline/forbidden/no-conditions modes.
final class FakeBucket: HTTPTransport {
    struct Object {
        var data: Data
        var etag: String
        var modified: Date
    }

    var objects = [String: Object]()
    var uploads = [String: [Int: Data]]()
    /// Time stamped on writes (LastModified).
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    var offline = false
    var forbidden = false
    /// Simulates storage that ignores conditional headers (the probe must refuse it).
    var ignoreConditions = false
    var pageSize = 1000
    var log = [String]()
    /// Awaited before every object PUT / multipart complete is applied (races).
    var beforeWrite: ((String) async throws -> Void)?
    private var counter = 0

    func send(_ request: URLRequest, body: HTTPBody, downloadTo: URL?, progress: ((Int64) -> Void)?) async throws -> HTTPResponse {
        if offline { throw URLError(.notConnectedToInternet) }
        guard let auth = request.value(forHTTPHeaderField: "Authorization"), auth.hasPrefix("AWS4-HMAC-SHA256 Credential="),
              request.value(forHTTPHeaderField: "x-amz-content-sha256") == "UNSIGNED-PAYLOAD",
              request.value(forHTTPHeaderField: "x-amz-date") != nil
        else { return HTTPResponse(status: 400) }
        if forbidden { return HTTPResponse(status: 403, body: Data("<Error><Code>AccessDenied</Code></Error>".utf8)) }

        let comps = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
        let path = comps.percentEncodedPath.removingPercentEncoding!
        var parts = path.dropFirst().split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.first == "bucket" else { return HTTPResponse(status: 404) }
        parts.removeFirst()
        let key = parts.first.map(String.init) ?? ""
        var query = [String: String]()
        for item in comps.queryItems ?? [] { query[item.name] = item.value ?? "" }
        let method = request.httpMethod ?? "GET"
        log.append("\(method) \(key)\(comps.percentEncodedQuery.map { "?" + $0 } ?? "")")

        let data: Data
        switch body {
        case .none: data = Data()
        case .data(let d): data = d
        case .file(let u): data = try Data(contentsOf: u)
        }
        progress?(Int64(data.count))

        switch method {
        case "GET" where key.isEmpty:
            return list(query)
        case "GET":
            guard let o = objects[key] else { return HTTPResponse(status: 404, body: Data("<Error><Code>NoSuchKey</Code></Error>".utf8)) }
            if let downloadTo {
                try o.data.write(to: downloadTo)
                progress?(Int64(o.data.count))
                return HTTPResponse(status: 200, headers: ["etag": o.etag])
            }
            return HTTPResponse(status: 200, headers: ["etag": o.etag], body: o.data)
        case "PUT" where query["uploadId"] != nil:
            guard let id = query["uploadId"], uploads[id] != nil, let n = Int(query["partNumber"] ?? "") else { return HTTPResponse(status: 404) }
            uploads[id]![n] = data
            return HTTPResponse(status: 200, headers: ["etag": "\"part\(n)\""])
        case "PUT":
            try await beforeWrite?(key)
            return write(key, data, request)
        case "POST" where query["uploads"] != nil:
            counter += 1
            let id = "upload-\(counter)"
            uploads[id] = [:]
            return HTTPResponse(status: 200, body: Data("<InitiateMultipartUploadResult><Bucket>bucket</Bucket><Key>\(key)</Key><UploadId>\(id)</UploadId></InitiateMultipartUploadResult>".utf8))
        case "POST" where query["uploadId"] != nil:
            guard let id = query["uploadId"], let partsData = uploads[id] else { return HTTPResponse(status: 404) }
            try await beforeWrite?(key)
            let joined = partsData.keys.sorted().reduce(into: Data()) { $0 += partsData[$1]! }
            let r = write(key, joined, request)
            if r.status == 200 { uploads[id] = nil }
            return r
        case "DELETE" where query["uploadId"] != nil:
            uploads[query["uploadId"]!] = nil
            return HTTPResponse(status: 204)
        case "DELETE":
            objects[key] = nil
            return HTTPResponse(status: 204)
        default:
            return HTTPResponse(status: 405)
        }
    }

    private func write(_ key: String, _ data: Data, _ request: URLRequest) -> HTTPResponse {
        let existing = objects[key]
        if !ignoreConditions {
            if request.value(forHTTPHeaderField: "If-None-Match") == "*", existing != nil {
                return HTTPResponse(status: 412, body: Data("<Error><Code>PreconditionFailed</Code></Error>".utf8))
            }
            if let want = request.value(forHTTPHeaderField: "If-Match"), existing?.etag != want {
                return HTTPResponse(status: 412, body: Data("<Error><Code>PreconditionFailed</Code></Error>".utf8))
            }
        }
        counter += 1
        let etag = "\"etag-\(counter)\""
        objects[key] = Object(data: data, etag: etag, modified: now)
        return HTTPResponse(status: 200, headers: ["etag": etag])
    }

    private func list(_ q: [String: String]) -> HTTPResponse {
        let prefix = q["prefix"] ?? ""
        let delimiter = q["delimiter"]
        var keys = [String]()
        var prefixes = [String]()
        for k in objects.keys.sorted() where k.hasPrefix(prefix) {
            let rest = k.dropFirst(prefix.count)
            if let d = delimiter, let r = rest.range(of: d) {
                let p = prefix + rest[..<r.upperBound]
                if !prefixes.contains(p) { prefixes.append(p) }
            } else {
                keys.append(k)
            }
        }
        let start = Int(q["continuation-token"] ?? "0") ?? 0
        let page = Array(keys.dropFirst(start).prefix(pageSize))
        let truncated = start + page.count < keys.count
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><ListBucketResult xmlns=\"http://s3.amazonaws.com/doc/2006-03-01/\">"
        xml += "<Name>bucket</Name><Prefix>\(prefix)</Prefix><IsTruncated>\(truncated)</IsTruncated>"
        if truncated { xml += "<NextContinuationToken>\(start + page.count)</NextContinuationToken>" }
        for k in page {
            let o = objects[k]!
            xml += "<Contents><Key>\(k)</Key><LastModified>\(f.string(from: o.modified))</LastModified><ETag>\(o.etag)</ETag><Size>\(o.data.count)</Size></Contents>"
        }
        if start == 0 {
            for p in prefixes { xml += "<CommonPrefixes><Prefix>\(p)</Prefix></CommonPrefixes>" }
        }
        xml += "</ListBucketResult>"
        return HTTPResponse(status: 200, body: Data(xml.utf8))
    }
}
