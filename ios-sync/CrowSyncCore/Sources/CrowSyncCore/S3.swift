import Foundation

public struct HTTPResponse {
    public var status: Int
    /// Lower-cased header names.
    public var headers: [String: String]
    public var body: Data
    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }
}

public enum HTTPBody {
    case none
    case data(Data)
    case file(URL)
}

/// The only network seam: URLSession in the app, an in-memory bucket in tests.
public protocol HTTPTransport: AnyObject {
    /// With `downloadTo`, a 2xx body is written to that file (the response body is then empty).
    /// `progress` gets bytes sent (uploads) or received (downloads) so far.
    func send(_ request: URLRequest, body: HTTPBody, downloadTo: URL?, progress: ((Int64) -> Void)?) async throws -> HTTPResponse
}

public final class URLSessionTransport: HTTPTransport {
    private let session: URLSession

    public init(session: URLSession = URLSession(configuration: .ephemeral)) {
        self.session = session
    }

    private final class Box {
        private let lock = NSLock()
        private var task: URLSessionTask?
        private var cancelled = false
        var observation: NSKeyValueObservation?

        func start(_ task: URLSessionTask) {
            lock.lock()
            self.task = task
            let shouldCancel = cancelled
            lock.unlock()
            if shouldCancel { task.cancel() } else { task.resume() }
        }

        func cancel() {
            lock.lock()
            cancelled = true
            let active = task
            lock.unlock()
            active?.cancel()
        }

        func finish() {
            lock.lock()
            task = nil
            lock.unlock()
            observation = nil
        }
    }

    public func send(_ request: URLRequest, body: HTTPBody, downloadTo: URL?, progress: ((Int64) -> Void)?) async throws -> HTTPResponse {
        try Task.checkCancellation()
        let box = Box()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<HTTPResponse, Error>) in
                func finish(_ data: Data?, _ response: URLResponse?, _ error: Error?) {
                    box.finish()
                    if let error { return cont.resume(throwing: error) }
                    guard let http = response as? HTTPURLResponse else { return cont.resume(throwing: URLError(.badServerResponse)) }
                    var headers = [String: String]()
                    for (k, v) in http.allHeaderFields {
                        if let k = k as? String { headers[k.lowercased()] = "\(v)" }
                    }
                    cont.resume(returning: HTTPResponse(status: http.statusCode, headers: headers, body: data ?? Data()))
                }
                let task: URLSessionTask
                if let dest = downloadTo {
                    task = session.downloadTask(with: request) { tmp, response, error in
                        guard let tmp, error == nil else { return finish(nil, response, error) }
                        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                        if (200..<300).contains(status) {
                            do {
                                try? FileManager.default.removeItem(at: dest)
                                try FileManager.default.moveItem(at: tmp, to: dest)
                                finish(Data(), response, nil)
                            } catch {
                                finish(nil, response, error)
                            }
                        } else {
                            finish(try? Data(contentsOf: tmp), response, nil)
                        }
                    }
                    if let progress {
                        box.observation = task.observe(\.countOfBytesReceived) { t, _ in progress(t.countOfBytesReceived) }
                    }
                } else {
                    let done: (Data?, URLResponse?, Error?) -> Void = { finish($0, $1, $2) }
                    switch body {
                    case .none: task = session.dataTask(with: request, completionHandler: done)
                    case .data(let d): task = session.uploadTask(with: request, from: d, completionHandler: done)
                    case .file(let f): task = session.uploadTask(with: request, fromFile: f, completionHandler: done)
                    }
                    if let progress {
                        box.observation = task.observe(\.countOfBytesSent) { t, _ in progress(t.countOfBytesSent) }
                    }
                }
                box.start(task)
            }
        } onCancel: {
            box.cancel()
        }
    }
}

public enum WriteCondition: Equatable {
    case none
    /// `If-None-Match: *`: create only.
    case ifNoneMatchAny
    /// `If-Match: <etag>`: replace only that version (etag sent back exactly as received).
    case ifMatch(String)
}

public struct ObjectInfo: Equatable {
    public let key: String
    public let size: Int64
    public let lastModified: Date?
}

public struct ListResult: Equatable {
    public var objects: [ObjectInfo] = []
    public var commonPrefixes: [String] = []
}

/// Path-style S3 client (section 7): `https://<endpoint>/<bucket>/<key>`, SigV4 with UNSIGNED-PAYLOAD.
public final class S3Client {
    public let endpoint: URL
    public let bucket: String
    let signer: SigV4
    let transport: HTTPTransport
    /// Single PutObject up to this size; multipart above (section 5 PUSH).
    public var multipartThreshold: Int64 = 64 << 20
    public var partSize = 16 << 20
    public var now: () -> Date = Date.init

    public init(endpoint: URL, bucket: String, signer: SigV4, transport: HTTPTransport) throws {
        guard endpoint.scheme == "https", endpoint.host != nil else { throw SyncError.badConfig("Endpoint must be an https:// URL") }
        guard !bucket.isEmpty, !bucket.contains("/") else { throw SyncError.badConfig("Bucket name is not valid") }
        self.endpoint = endpoint
        self.bucket = bucket
        self.signer = signer
        self.transport = transport
    }

    func request(_ method: String, _ key: String?, query: [(String, String)] = [], headers extra: [(String, String)] = []) -> URLRequest {
        var host = endpoint.host!
        if let port = endpoint.port { host += ":\(port)" }
        let encodedPath = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? ""
        var path = encodedPath.hasSuffix("/") ? String(encodedPath.dropLast()) : encodedPath
        path += "/" + SigV4.uriEncode(bucket)
        if let key {
            path += "/" + key.split(separator: "/", omittingEmptySubsequences: false).map { SigV4.uriEncode(String($0)) }.joined(separator: "/")
        }
        let amz = SigV4.amzDate(now())
        let headers = [("host", host), ("x-amz-content-sha256", "UNSIGNED-PAYLOAD"), ("x-amz-date", amz)] + extra
        let signed = signer.sign(method: method, encodedPath: path, query: query, headers: headers, payloadHash: "UNSIGNED-PAYLOAD", amzDate: amz)
        let url = URL(string: "https://\(host)\(path)\(signed.canonicalQuery.isEmpty ? "" : "?" + signed.canonicalQuery)")!
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        req.httpMethod = method
        for (k, v) in headers where k != "host" { req.setValue(v, forHTTPHeaderField: k) }
        req.setValue(signed.authorization, forHTTPHeaderField: "Authorization")
        return req
    }

    static func conditionHeaders(_ c: WriteCondition) -> [(String, String)] {
        switch c {
        case .none: return []
        case .ifNoneMatchAny: return [("if-none-match", "*")]
        case .ifMatch(let etag): return [("if-match", etag)]
        }
    }

    func send(_ req: URLRequest, body: HTTPBody = .none, downloadTo: URL? = nil, progress: ((Int64) -> Void)? = nil) async throws -> HTTPResponse {
        try Task.checkCancellation()
        let r: HTTPResponse
        do {
            r = try await transport.send(req, body: body, downloadTo: downloadTo, progress: progress)
        } catch {
            throw SyncError.wrap(error)
        }
        switch r.status {
        case 200..<300: return r
        case 412, 409: throw SyncError.preconditionFailed(r.status)
        case 404: throw SyncError.notFound
        case 401, 403: throw SyncError.forbidden
        case 500...: throw SyncError.server(r.status)
        default: throw SyncError.http(r.status, String(decoding: r.body.prefix(300), as: UTF8.self))
        }
    }

    /// Object body and ETag, or nil on 404.
    public func get(_ key: String) async throws -> (data: Data, etag: String)? {
        do {
            let r = try await send(request("GET", key))
            return (r.body, r.headers["etag"] ?? "")
        } catch SyncError.notFound {
            return nil
        }
    }

    public func download(_ key: String, to file: URL, progress: ((Int64) -> Void)? = nil) async throws {
        _ = try await send(request("GET", key), downloadTo: file, progress: progress)
    }

    @discardableResult
    public func put(_ key: String, data: Data, condition: WriteCondition = .none) async throws -> String {
        let r = try await send(request("PUT", key, headers: Self.conditionHeaders(condition)), body: .data(data))
        return r.headers["etag"] ?? ""
    }

    /// Uploads a file: one PutObject up to `multipartThreshold`, else multipart with fixed `partSize` parts and the
    /// condition on CompleteMultipartUpload; aborts the upload on failure.
    public func putFile(_ key: String, file: URL, condition: WriteCondition = .none, progress: ((Int64) -> Void)? = nil) async throws {
        let size = (try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0
        if size <= multipartThreshold {
            _ = try await send(request("PUT", key, headers: Self.conditionHeaders(condition)), body: .file(file), progress: progress)
            return
        }
        let created = try await send(request("POST", key, query: [("uploads", "")]))
        guard let uploadId = S3XML.values("UploadId", in: created.body).first else { throw SyncError.http(created.status, "no UploadId") }
        do {
            let fh = try FileHandle(forReadingFrom: file)
            defer { try? fh.close() }
            var parts = [(Int, String)]()
            var sent: Int64 = 0
            var number = 1
            while true {
                let chunk = try fh.read(upToCount: partSize) ?? Data()
                if chunk.isEmpty { break }
                let base = sent
                let partProgress: ((Int64) -> Void)? = progress.map { p in { (n: Int64) in p(base + n) } }
                let r = try await send(request("PUT", key, query: [("partNumber", "\(number)"), ("uploadId", uploadId)]),
                                       body: .data(chunk), progress: partProgress)
                parts.append((number, r.headers["etag"] ?? ""))
                sent += Int64(chunk.count)
                number += 1
            }
            var xml = "<CompleteMultipartUpload>"
            for (n, etag) in parts {
                xml += "<Part><PartNumber>\(n)</PartNumber><ETag>\(S3XML.escape(etag))</ETag></Part>"
            }
            xml += "</CompleteMultipartUpload>"
            let done = try await send(request("POST", key, query: [("uploadId", uploadId)], headers: Self.conditionHeaders(condition)),
                                      body: .data(Data(xml.utf8)))
            // S3 can answer 200 with an <Error> body
            if let code = S3XML.values("Code", in: done.body).first, String(decoding: done.body, as: UTF8.self).contains("<Error>") {
                throw code == "PreconditionFailed" ? SyncError.preconditionFailed(412) : SyncError.http(done.status, code)
            }
        } catch {
            _ = try? await send(request("DELETE", key, query: [("uploadId", uploadId)]))
            throw error
        }
    }

    public func delete(_ key: String) async throws {
        do {
            _ = try await send(request("DELETE", key))
        } catch SyncError.notFound {}
    }

    /// ListObjectsV2, following continuation tokens.
    public func list(prefix: String, delimiter: String? = nil) async throws -> ListResult {
        var result = ListResult()
        var token: String?
        repeat {
            var q = [("list-type", "2"), ("prefix", prefix)]
            if let delimiter { q.append(("delimiter", delimiter)) }
            if let token { q.append(("continuation-token", token)) }
            let r = try await send(request("GET", nil, query: q))
            let page = S3XML.parseList(r.body)
            result.objects += page.list.objects
            result.commonPrefixes += page.list.commonPrefixes
            token = page.truncated ? page.next : nil
        } while token != nil
        return result
    }
}

/// Minimal XML reading for the few S3 responses Crow uses.
enum S3XML {
    final class Collector: NSObject, XMLParserDelegate {
        var stack = [String]()
        var text = ""
        var onEnd: ([String], String) -> Void = { _, _ in }
        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            stack.append(name)
            text = ""
        }
        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            onEnd(stack, text)
            stack.removeLast()
            text = ""
        }
    }

    static func walk(_ data: Data, _ onEnd: @escaping ([String], String) -> Void) {
        let c = Collector()
        c.onEnd = onEnd
        let p = XMLParser(data: data)
        p.delegate = c
        p.parse()
    }

    static func values(_ element: String, in data: Data) -> [String] {
        var out = [String]()
        walk(data) { stack, text in if stack.last == element { out.append(text) } }
        return out
    }

    static func parseList(_ data: Data) -> (list: ListResult, truncated: Bool, next: String?) {
        var list = ListResult()
        var truncated = false
        var next: String?
        var key = "", size: Int64 = 0, modified: Date?
        walk(data) { stack, text in
            let path = stack.suffix(2).joined(separator: "/")
            switch path {
            case "Contents/Key": key = text
            case "Contents/Size": size = Int64(text) ?? 0
            case "Contents/LastModified": modified = parseISO(text)
            case "CommonPrefixes/Prefix": list.commonPrefixes.append(text)
            default:
                switch stack.last {
                case "Contents":
                    list.objects.append(ObjectInfo(key: key, size: size, lastModified: modified))
                    key = ""; size = 0; modified = nil
                case "IsTruncated": if stack.count == 2 { truncated = text == "true" }
                case "NextContinuationToken": if stack.count == 2 { next = text }
                default: break
                }
            }
        }
        return (list, truncated, next)
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}
