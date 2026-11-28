//! AWS Signature Version 4, hand-rolled (about the size of the Swift version, SYNC.md section 7),
//! checked against AWS's published examples in the tests below.

use hmac::{Hmac, Mac};
use sha2::{Digest, Sha256};

pub const UNSIGNED: &str = "UNSIGNED-PAYLOAD";

fn hmac(key: &[u8], data: &str) -> Vec<u8> {
    let mut m = Hmac::<Sha256>::new_from_slice(key).expect("any key length");
    m.update(data.as_bytes());
    m.finalize().into_bytes().to_vec()
}

pub fn sha256_hex(b: &[u8]) -> String {
    hex::encode(Sha256::digest(b))
}

/// RFC 3986 encoding; `/` is kept only when `keep_slash` (object key paths).
pub fn uri_encode(s: &str, keep_slash: bool) -> String {
    let mut o = String::new();
    for b in s.bytes() {
        match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'.' | b'_' | b'~' => o.push(b as char),
            b'/' if keep_slash => o.push('/'),
            _ => o.push_str(&format!("%{b:02X}")),
        }
    }
    o
}

/// Canonical (and wire) query string: each name and value encoded, sorted.
pub fn canonical_query(q: &[(&str, &str)]) -> String {
    let mut v: Vec<(String, String)> = q.iter().map(|(k, v)| (uri_encode(k, false), uri_encode(v, false))).collect();
    v.sort();
    v.iter().map(|(k, v)| format!("{k}={v}")).collect::<Vec<_>>().join("&")
}

pub struct Request<'a> {
    pub method: &'a str,
    /// Already encoded path, e.g. `/bucket/crow/v1/x/head.json`.
    pub path: &'a str,
    pub query: &'a [(&'a str, &'a str)],
    /// Lower-case names. Must include `host`, `x-amz-date` and `x-amz-content-sha256`.
    pub headers: &'a [(&'a str, String)],
    pub payload_hash: &'a str,
}

pub struct Creds<'a> {
    pub access_key: &'a str,
    pub secret: &'a str,
    pub region: &'a str,
    pub service: &'a str,
}

/// Returns the `Authorization` header value. `amz_date` is `YYYYMMDDTHHMMSSZ`.
pub fn authorization(r: &Request, c: &Creds, amz_date: &str) -> String {
    let mut h: Vec<(String, String)> = r.headers.iter().map(|(k, v)| (k.to_ascii_lowercase(), v.trim().to_string())).collect();
    h.sort();
    let signed = h.iter().map(|(k, _)| k.as_str()).collect::<Vec<_>>().join(";");
    let canon_headers: String = h.iter().map(|(k, v)| format!("{k}:{v}\n")).collect();
    let creq = format!("{}\n{}\n{}\n{}\n{}\n{}", r.method, r.path, canonical_query(r.query), canon_headers, signed, r.payload_hash);
    let date = &amz_date[..8];
    let scope = format!("{date}/{}/{}/aws4_request", c.region, c.service);
    let sts = format!("AWS4-HMAC-SHA256\n{amz_date}\n{scope}\n{}", sha256_hex(creq.as_bytes()));
    let k = hmac(format!("AWS4{}", c.secret).as_bytes(), date);
    let k = hmac(&k, c.region);
    let k = hmac(&k, c.service);
    let k = hmac(&k, "aws4_request");
    let sig = hex::encode(hmac(&k, &sts));
    format!("AWS4-HMAC-SHA256 Credential={}/{scope}, SignedHeaders={signed}, Signature={sig}", c.access_key)
}

#[cfg(test)]
mod tests {
    use super::*;

    const EMPTY: &str = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855";

    fn s3() -> Creds<'static> {
        Creds { access_key: "AKIAIOSFODNN7EXAMPLE", secret: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY", region: "us-east-1", service: "s3" }
    }

    fn sig(a: &str) -> &str {
        a.rsplit("Signature=").next().unwrap()
    }

    // AWS docs, "Signature Calculations for the Authorization Header: Transferring Payload in a
    // Single Chunk (AWS Signature Version 4)", examples on examplebucket.
    #[test]
    fn aws_s3_get_object() {
        let d = "20130524T000000Z";
        let h = [("host", "examplebucket.s3.amazonaws.com".to_string()), ("range", "bytes=0-9".into()), ("x-amz-content-sha256", EMPTY.into()), ("x-amz-date", d.into())];
        let r = Request { method: "GET", path: "/test.txt", query: &[], headers: &h, payload_hash: EMPTY };
        let a = authorization(&r, &s3(), d);
        assert_eq!(sig(&a), "f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41");
        assert!(a.contains("Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request, SignedHeaders=host;range;x-amz-content-sha256;x-amz-date,"));
    }

    #[test]
    fn aws_s3_put_object() {
        let d = "20130524T000000Z";
        let body = "Welcome to Amazon S3.";
        let ph = sha256_hex(body.as_bytes());
        assert_eq!(ph, "44ce7dd67c959e0d3524ffac1771dfbba87d2b6b4b4e99e42034a8b803f8b072");
        let h = [
            ("date", "Fri, 24 May 2013 00:00:00 GMT".to_string()),
            ("host", "examplebucket.s3.amazonaws.com".into()),
            ("x-amz-content-sha256", ph.clone()),
            ("x-amz-date", d.into()),
            ("x-amz-storage-class", "REDUCED_REDUNDANCY".into()),
        ];
        let path = format!("/{}", uri_encode("test$file.text", true));
        let r = Request { method: "PUT", path: &path, query: &[], headers: &h, payload_hash: &ph };
        assert_eq!(sig(&authorization(&r, &s3(), d)), "98ad721746da40c64f1a55b78f14c238d841ea1380cd77a1b5971af0ece108bd");
    }

    #[test]
    fn aws_s3_get_lifecycle_and_list() {
        let d = "20130524T000000Z";
        let h = [("host", "examplebucket.s3.amazonaws.com".to_string()), ("x-amz-content-sha256", EMPTY.into()), ("x-amz-date", d.into())];
        let r = Request { method: "GET", path: "/", query: &[("lifecycle", "")], headers: &h, payload_hash: EMPTY };
        assert_eq!(sig(&authorization(&r, &s3(), d)), "fea454ca298b7da1c68078a5d1bdbfbbe0d65c699e0f91ac7a200a0136783543");
        let r = Request { method: "GET", path: "/", query: &[("prefix", "J"), ("max-keys", "2")], headers: &h, payload_hash: EMPTY };
        assert_eq!(sig(&authorization(&r, &s3(), d)), "34b48302e7b5fa45bde8084f4b7868a86f0a534bc59db6670ed5711ef69dc6f7");
    }

    // aws-sig-v4-test-suite "get-vanilla".
    #[test]
    fn aws_suite_get_vanilla() {
        let c = Creds { access_key: "AKIDEXAMPLE", secret: "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY", region: "us-east-1", service: "service" };
        let d = "20150830T123600Z";
        let h = [("host", "example.amazonaws.com".to_string()), ("x-amz-date", d.into())];
        let r = Request { method: "GET", path: "/", query: &[], headers: &h, payload_hash: EMPTY };
        assert_eq!(sig(&authorization(&r, &c, d)), "5fa00fa31553b73ebf1942676e86291e8372ff2a2260956d9b8aae1d763fbf31");
    }

    #[test]
    fn encoding() {
        assert_eq!(uri_encode("a b/c~d", true), "a%20b/c~d");
        assert_eq!(canonical_query(&[("prefix", "crow/v1/x/"), ("delimiter", "/"), ("list-type", "2")]), "delimiter=%2F&list-type=2&prefix=crow%2Fv1%2Fx%2F");
    }
}
