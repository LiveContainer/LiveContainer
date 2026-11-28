import XCTest
import CryptoKit
@testable import CrowSyncCore

final class SigV4Tests: XCTestCase {
    // AWS SigV4 test suite (awslabs/aws-c-auth tests/aws-signing-test-suite/v4), credentials from context.json.
    let suite = SigV4(accessKeyId: "AKIDEXAMPLE", secretKey: "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY", region: "us-east-1", service: "service")
    let empty = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
    let date = "20150830T123600Z"

    func testGetVanilla() {
        let s = suite.sign(method: "GET", encodedPath: "/", query: [], headers: [("Host", "example.amazonaws.com"), ("X-Amz-Date", date)],
                           payloadHash: empty, amzDate: date)
        XCTAssertEqual(s.canonicalRequest, "GET\n/\n\nhost:example.amazonaws.com\nx-amz-date:20150830T123600Z\n\nhost;x-amz-date\n\(empty)")
        XCTAssertEqual(s.stringToSign, "AWS4-HMAC-SHA256\n20150830T123600Z\n20150830/us-east-1/service/aws4_request\nbb579772317eb040ac9ed261061d46c1f17a8133879d6129b6e1c25292927e63")
        XCTAssertEqual(s.signature, "5fa00fa31553b73ebf1942676e86291e8372ff2a2260956d9b8aae1d763fbf31")
        XCTAssertEqual(s.authorization, "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20150830/us-east-1/service/aws4_request, SignedHeaders=host;x-amz-date, Signature=5fa00fa31553b73ebf1942676e86291e8372ff2a2260956d9b8aae1d763fbf31")
    }

    func testQueryOrderKeyCase() {
        let s = suite.sign(method: "GET", encodedPath: "/", query: [("Param2", "value2"), ("Param1", "value1")],
                           headers: [("Host", "example.amazonaws.com"), ("X-Amz-Date", date)], payloadHash: empty, amzDate: date)
        XCTAssertEqual(s.canonicalQuery, "Param1=value1&Param2=value2")
        XCTAssertEqual(s.signature, "b97d918cfa904a5beff61c982a1b6f458b799221646efd99d3219ec94cdf2500")
    }

    func testUTF8Path() {
        let path = "/" + SigV4.uriEncode("ሴ")
        XCTAssertEqual(path, "/%E1%88%B4")
        let s = suite.sign(method: "GET", encodedPath: path, query: [], headers: [("Host", "example.amazonaws.com"), ("X-Amz-Date", date)],
                           payloadHash: empty, amzDate: date)
        XCTAssertEqual(s.signature, "8318018e0b0f223aa2bbf98705b62bb787dc9c0e678f255a891fd03141be5d85")
    }

    func testHeaderValueTrim() {
        let s = suite.sign(method: "GET", encodedPath: "/", query: [],
                           headers: [("Host", "example.amazonaws.com"), ("My-Header1", " value1"), ("My-Header2", " \"a   b   c\""), ("X-Amz-Date", date)],
                           payloadHash: empty, amzDate: date)
        XCTAssertTrue(s.canonicalRequest.contains("my-header2:\"a b c\"\n"))
        XCTAssertEqual(s.signature, "acc3ed3afb60bb290fc8d2dd0098b9911fcaa05412b367055dee359757a9c736")
    }

    func testPostFormWithPayloadHash() {
        let hash = "9095672bbd1f56dfc5b65f3e153adc8731a4a654192329106275f4c7b24d0b6e"
        XCTAssertEqual(sha256Hex(Data("Param1=value1".utf8)), hash)
        let s = suite.sign(method: "POST", encodedPath: "/", query: [],
                           headers: [("Content-Type", "application/x-www-form-urlencoded"), ("Host", "example.amazonaws.com"),
                                     ("Content-Length", "13"), ("X-Amz-Date", date), ("X-Amz-Content-Sha256", hash)],
                           payloadHash: hash, amzDate: date)
        XCTAssertEqual(s.signature, "d3875051da38690788ef43de4db0d8f280229d82040bfac253562e56c3f20e0b")
    }

    /// The S3 "GET Object" example of the Amazon S3 API reference (sig-v4-header-based-auth).
    func testS3GetObjectExample() {
        let s3 = SigV4(accessKeyId: "AKIAIOSFODNN7EXAMPLE", secretKey: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY", region: "us-east-1")
        let d = "20130524T000000Z"
        let s = s3.sign(method: "GET", encodedPath: "/test.txt", query: [],
                        headers: [("Host", "examplebucket.s3.amazonaws.com"), ("Range", "bytes=0-9"), ("x-amz-content-sha256", empty), ("x-amz-date", d)],
                        payloadHash: empty, amzDate: d)
        XCTAssertEqual(s.signature, "f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41")
        XCTAssertTrue(s.authorization.contains("SignedHeaders=host;range;x-amz-content-sha256;x-amz-date"))
    }

    func testS3ClientRequestShape() throws {
        let client = try S3Client(endpoint: URL(string: "https://acct.r2.cloudflarestorage.com")!, bucket: "crow-saves",
                                  signer: SigV4(accessKeyId: "k", secretKey: "s", region: "auto"), transport: FakeBucket())
        let r = client.request("PUT", "worc/crow/v1/a.b/main/head.json", headers: [("if-match", "\"abc\"")])
        XCTAssertEqual(r.url?.absoluteString, "https://acct.r2.cloudflarestorage.com/crow-saves/worc/crow/v1/a.b/main/head.json")
        let auth = r.value(forHTTPHeaderField: "Authorization") ?? ""
        XCTAssertTrue(auth.contains("/auto/s3/aws4_request, SignedHeaders=host;if-match;x-amz-content-sha256;x-amz-date, Signature="), auth)
        XCTAssertEqual(r.value(forHTTPHeaderField: "x-amz-content-sha256"), "UNSIGNED-PAYLOAD")
        let list = client.request("GET", nil, query: [("prefix", "crow/v1/a b/"), ("list-type", "2"), ("delimiter", "/")])
        XCTAssertEqual(list.url?.absoluteString, "https://acct.r2.cloudflarestorage.com/crow-saves?delimiter=%2F&list-type=2&prefix=crow%2Fv1%2Fa%20b%2F")
        XCTAssertThrowsError(try S3Client(endpoint: URL(string: "http://x")!, bucket: "b", signer: SigV4(accessKeyId: "", secretKey: "", region: ""), transport: FakeBucket()))
    }
}

final class GlobTests: XCTestCase {
    func testRules() {
        XCTAssertTrue(GlobSet.match("session.lock", "session.lock"))
        XCTAssertFalse(GlobSet.match("session.lock", "a/session.lock"))
        XCTAssertTrue(GlobSet.match("**/*_new", "level.dat_new"))
        XCTAssertTrue(GlobSet.match("**/*_new", "data/minecraft/raids.dat_new"))
        XCTAssertTrue(GlobSet.match("**", "a/b/c"))
        XCTAssertTrue(GlobSet.match("**/._*", "._x"))
        XCTAssertTrue(GlobSet.match("a/**/b", "a/b"))
        XCTAssertTrue(GlobSet.match("a/**/b", "a/x/y/b"))
        XCTAssertFalse(GlobSet.match("*", "a/b"))
        XCTAssertTrue(GlobSet.match("r.?.?.mca", "r.0.1.mca"))
        XCTAssertFalse(GlobSet.match("?", "/"))
        XCTAssertFalse(GlobSet.match("Progress.json", "progress.json"))
        XCTAssertTrue(GlobSet.match("progress.json", "progress.json"))
        XCTAssertFalse(GlobSet.match("[ab]", "a")) // no character classes
        XCTAssertTrue(GlobSet.match("[ab]", "[ab]"))
        // NFC and NFD are different names on disk
        XCTAssertFalse(GlobSet.match("caf\u{e9}", "cafe\u{301}"))
        let set = GlobSet(include: ["**"], exclude: ["session.lock", "**/*_new", "**/.DS_Store", "**/._*", "**/Thumbs.db"])
        XCTAssertTrue(set.matches("level.dat"))
        XCTAssertFalse(set.matches(".DS_Store"))
        XCTAssertFalse(set.matches("x/Thumbs.db"))
        XCTAssertTrue(set.matches("x/session.lock"))
    }

    func testStreamKey() {
        let k = streamKey(folder: "New World (1)")
        XCTAssertEqual(k, "w-" + String(sha256Hex(Data("New World (1)".utf8)).prefix(16)))
        XCTAssertEqual(streamKey(folder: "cafe\u{301}"), streamKey(folder: "caf\u{e9}"))
        XCTAssertTrue(SyncEngine.isStreamKey(k))
    }

    func testBackoff() {
        XCTAssertEqual((0..<6).map { Backoff.delay(attempt: $0) }, [5, 15, 60, 300, 300, 300])
        XCTAssertTrue(SyncError.network("x").isRetryable)
        XCTAssertTrue(SyncError.server(503).isRetryable)
        XCTAssertFalse(SyncError.forbidden.isRetryable)
        XCTAssertEqual(SyncError.forbidden.description, "Check your key")
    }
}

final class ConfigTests: XCTestCase {
    func testLockMustStayInsideSave() throws {
        for path in ["/session.lock", "../session.lock", "a/../../session.lock", "", "a\\b", "a\u{0}b"] {
            XCTAssertThrowsError(try GameConfig(appId: "test", savesId: "save", split: "folders", lock: path,
                                                 include: ["**"], exclude: [], root: tempDir()))
        }
        XCTAssertNoThrow(try GameConfig(appId: "test", savesId: "save", split: "folders", lock: "session.lock",
                                        include: ["**"], exclude: [], root: tempDir()))
    }
}

final class HeadTests: XCTestCase {
    let sample = """
    {
      "format": 1,
      "gameId": "minecraft-horizon.worlds",
      "stream": "w-3f9c2a1b7e4d0c55",
      "name": "New World (1)",
      "revision": "6b1e2c1e-8f0a-4d7e-9a51-0c3d2b7f9e10",
      "parent": "0f4a9d3c-1b2e-4c5d-8e6f-7a8b9c0d1e2f",
      "device": { "id": "a3c1", "name": "Worc's iPhone", "platform": "ios" },
      "createdAt": "2026-11-27T18:04:11Z",
      "snapshot": { "key": "snapshots/6b1e2c1e-8f0a-4d7e-9a51-0c3d2b7f9e10.zip", "format": "zip-store-v1",
                    "sha256": "9f86d0", "size": 61833216, "files": 412 },
      "encryption": null,
      "game": { "build": "0.2.0.95", "dataVersion": 4671, "mods": ["jei@1.2.0"] },
      "history": ["6b1e2c1e-8f0a-4d7e-9a51-0c3d2b7f9e10", "0f4a9d3c-1b2e-4c5d-8e6f-7a8b9c0d1e2f", "c2d3"],
      "pinned": [ { "revision": "c2d3", "reason": "conflict", "device": "Linux PC",
                    "createdAt": "2026-11-27T17:50:00Z", "size": 60011520 } ]
    }
    """

    func testDecodeSpecExampleAndRoundTrip() throws {
        let h = try Head.decode(Data(sample.utf8))
        XCTAssertEqual(h.snapshot.size, 61833216)
        XCTAssertEqual(h.pinned.first?.device, "Linux PC")
        XCTAssertEqual(h.game?.dataVersion, 4671)
        XCTAssertEqual(try Head.decode(try h.encoded()), h)
    }

    func testNullsAreWritten() throws {
        var h = try Head.decode(Data(sample.utf8))
        h.parent = nil
        let obj = try JSONSerialization.jsonObject(with: try h.encoded()) as! [String: Any]
        XCTAssertTrue(obj["parent"] is NSNull)
        XCTAssertTrue(obj["encryption"] is NSNull)
        XCTAssertFalse(String(decoding: try h.encoded(), as: UTF8.self).contains("\\/"))
    }

    func testRejectsUnsafeRevisionPaths() {
        for replacement in ["../other", "x/y", "x\\\\y", ""] {
            let data = Data(sample.replacingOccurrences(of: "c2d3", with: replacement).utf8)
            XCTAssertThrowsError(try Head.decode(data))
        }
    }

    func testRefusesUnknown() {
        for (from, to) in [("\"format\": 1", "\"format\": 2"), ("\"encryption\": null", "\"encryption\": {\"alg\": \"x\"}"),
                           ("\"zip-store-v1\"", "\"zip-delta-v2\"")] {
            XCTAssertThrowsError(try Head.decode(Data(sample.replacingOccurrences(of: from, with: to).utf8))) {
                guard case SyncError.unsupported = $0 else { return XCTFail("\(from): \($0)") }
            }
        }
    }
}
