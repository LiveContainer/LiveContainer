//! S3 operations behind a trait: `HttpStore` (path-style, SigV4, reqwest) and `FakeStore` (in
//! memory, honours If-Match / If-None-Match, for tests).

use super::sigv4::{self, Creds, Request, UNSIGNED};
use chrono::{DateTime, Utc};
use std::collections::BTreeMap;
use std::io::Read;
use std::path::Path;
use std::sync::Mutex;
use std::time::Duration;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum StoreError {
    NotFound,
    /// 412 (or 409 ConditionalRequestConflict): a conditional write lost.
    Precondition,
    /// 401/403.
    Forbidden(String),
    /// No connection, timeout or 5xx: retry later.
    Network(String),
    Other(String),
}

impl std::fmt::Display for StoreError {
    fn fmt(&self, f: &mut std::fmt::Formatter) -> std::fmt::Result {
        match self {
            StoreError::NotFound => write!(f, "not found"),
            StoreError::Precondition => write!(f, "precondition failed"),
            StoreError::Forbidden(m) => write!(f, "access denied: {m}"),
            StoreError::Network(m) => write!(f, "network: {m}"),
            StoreError::Other(m) => write!(f, "{m}"),
        }
    }
}

pub type SResult<T> = Result<T, StoreError>;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Cond {
    None,
    /// `If-Match: <etag as returned>`
    IfMatch(String),
    /// `If-None-Match: *`
    IfNoneMatch,
}

#[derive(Debug, Clone)]
pub struct ObjMeta {
    pub key: String,
    pub size: u64,
    pub last_modified: Option<DateTime<Utc>>,
}

/// Keys are full bucket keys (user prefix included).
pub trait Store: Send + Sync {
    /// Body and ETag.
    fn get(&self, key: &str) -> SResult<(Vec<u8>, String)>;
    /// Streams the object into `dest`, calling `progress(bytes so far)`.
    fn get_to_file(&self, key: &str, dest: &Path, progress: &mut dyn FnMut(u64)) -> SResult<u64>;
    /// Returns the new ETag.
    fn put(&self, key: &str, body: Vec<u8>, cond: &Cond) -> SResult<String>;
    fn delete(&self, key: &str) -> SResult<()>;
    /// All objects under `prefix` (paginated internally); with `delimiter` also the common prefixes.
    fn list(&self, prefix: &str, delimiter: Option<&str>) -> SResult<(Vec<ObjMeta>, Vec<String>)>;
    fn create_multipart(&self, key: &str) -> SResult<String>;
    fn upload_part(&self, key: &str, upload_id: &str, part: u32, body: Vec<u8>) -> SResult<String>;
    fn complete_multipart(&self, key: &str, upload_id: &str, parts: &[(u32, String)], cond: &Cond) -> SResult<()>;
    fn abort_multipart(&self, key: &str, upload_id: &str) -> SResult<()>;
}

pub const SINGLE_PUT_MAX: u64 = 64 << 20;
pub const PART_SIZE: u64 = 16 << 20;

/// PUT of a local file: one PutObject up to 64 MiB, else multipart with 16 MiB parts and the
/// condition on CompleteMultipartUpload (SYNC.md section 5, PUSH step 2).
pub fn put_file(store: &dyn Store, key: &str, path: &Path, cond: &Cond, progress: &mut dyn FnMut(u64)) -> SResult<()> {
    let io = |e: std::io::Error| StoreError::Other(e.to_string());
    let size = std::fs::metadata(path).map_err(io)?.len();
    if size <= SINGLE_PUT_MAX {
        store.put(key, std::fs::read(path).map_err(io)?, cond)?;
        progress(size);
        return Ok(());
    }
    let id = store.create_multipart(key)?;
    let mut run = || -> SResult<()> {
        let mut f = std::fs::File::open(path).map_err(io)?;
        let (mut parts, mut done, mut n) = (Vec::new(), 0u64, 1u32);
        while done < size {
            let mut buf = Vec::with_capacity(PART_SIZE as usize);
            (&mut f).take(PART_SIZE).read_to_end(&mut buf).map_err(io)?;
            done += buf.len() as u64;
            parts.push((n, store.upload_part(key, &id, n, buf)?));
            progress(done);
            n += 1;
        }
        store.complete_multipart(key, &id, &parts, cond)
    };
    run().inspect_err(|_| {
        let _ = store.abort_multipart(key, &id);
    })
}

// ---------------------------------------------------------------- HTTP

#[derive(Debug, Clone, Default, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct S3Config {
    /// `https://<account>.r2.cloudflarestorage.com` (scheme optional, https assumed).
    pub endpoint: String,
    pub region: String,
    pub bucket: String,
    #[serde(skip)]
    pub access_key: String,
    #[serde(skip)]
    pub secret: String,
}

pub struct HttpStore {
    cfg: S3Config,
    base: String,
    host: String,
    client: reqwest::blocking::Client,
}

impl HttpStore {
    pub fn new(cfg: S3Config) -> Result<Self, String> {
        let ep = cfg.endpoint.trim().trim_end_matches('/');
        let ep = if ep.contains("://") { ep.to_string() } else { format!("https://{ep}") };
        let url = reqwest::Url::parse(&ep).map_err(|e| format!("endpoint: {e}"))?;
        // Only https (SYNC.md section 7); plain http is allowed for localhost test servers.
        let host = url.host_str().ok_or("endpoint has no host")?.to_string();
        if url.scheme() != "https" && !(host == "localhost" || host == "127.0.0.1") {
            return Err("the endpoint must use https".into());
        }
        let host = match url.port() {
            Some(p) => format!("{host}:{p}"),
            None => host,
        };
        if cfg.bucket.is_empty() || cfg.access_key.is_empty() || cfg.secret.is_empty() {
            return Err("bucket, access key and secret are required".into());
        }
        let client = reqwest::blocking::Client::builder()
            .connect_timeout(Duration::from_secs(15))
            // shortcut: one total timeout per request (big parts are 16 MiB); a stalled GET of a huge snapshot waits up to this long
            .timeout(Duration::from_secs(30 * 60))
            .build()
            .map_err(|e| e.to_string())?;
        let base = format!("{}://{host}", url.scheme());
        Ok(HttpStore { cfg, base, host, client })
    }

    fn send(&self, method: &str, key: &str, query: &[(&str, &str)], extra: &[(&str, String)], body: Option<Vec<u8>>) -> SResult<reqwest::blocking::Response> {
        let path = format!("/{}/{}", sigv4::uri_encode(&self.cfg.bucket, false), sigv4::uri_encode(key, true));
        let path = if key.is_empty() { format!("/{}", sigv4::uri_encode(&self.cfg.bucket, false)) } else { path };
        let date = Utc::now().format("%Y%m%dT%H%M%SZ").to_string();
        let mut headers: Vec<(&str, String)> = vec![("host", self.host.clone()), ("x-amz-content-sha256", UNSIGNED.into()), ("x-amz-date", date.clone())];
        headers.extend(extra.iter().cloned());
        let region = if self.cfg.region.is_empty() { "auto" } else { &self.cfg.region };
        let auth = sigv4::authorization(
            &Request { method, path: &path, query, headers: &headers, payload_hash: UNSIGNED },
            &Creds { access_key: &self.cfg.access_key, secret: &self.cfg.secret, region, service: "s3" },
            &date,
        );
        let q = sigv4::canonical_query(query);
        let url = if q.is_empty() { format!("{}{path}", self.base) } else { format!("{}{path}?{q}", self.base) };
        let m = reqwest::Method::from_bytes(method.as_bytes()).unwrap();
        let mut rb = self.client.request(m, url).header("authorization", auth);
        for (k, v) in &headers {
            if *k != "host" {
                rb = rb.header(*k, v);
            }
        }
        if let Some(b) = body {
            rb = rb.body(b);
        }
        let resp = rb.send().map_err(|e| StoreError::Network(e.to_string()))?;
        let st = resp.status().as_u16();
        match st {
            200..=299 => Ok(resp),
            404 => Err(StoreError::NotFound),
            409 | 412 => Err(StoreError::Precondition),
            401 | 403 => Err(StoreError::Forbidden(xml_tag(&resp.text().unwrap_or_default(), "Code").unwrap_or_default())),
            500..=599 => Err(StoreError::Network(format!("HTTP {st}"))),
            _ => {
                let t = resp.text().unwrap_or_default();
                Err(StoreError::Other(format!("HTTP {st} {}", xml_tag(&t, "Message").or_else(|| xml_tag(&t, "Code")).unwrap_or_default())))
            }
        }
    }
}

fn cond_headers(c: &Cond) -> Vec<(&'static str, String)> {
    match c {
        Cond::None => vec![],
        Cond::IfMatch(e) => vec![("if-match", e.clone())],
        Cond::IfNoneMatch => vec![("if-none-match", "*".into())],
    }
}

fn etag(r: &reqwest::blocking::Response) -> String {
    r.headers().get("etag").and_then(|v| v.to_str().ok()).unwrap_or("").to_string()
}

/// shortcut: minimal XML reading for the few S3 responses used (no namespaces, no CDATA); a real parser if more responses are needed.
fn xml_tags(s: &str, tag: &str) -> Vec<String> {
    let (open, close) = (format!("<{tag}>"), format!("</{tag}>"));
    let mut out = Vec::new();
    let mut rest = s;
    while let Some(i) = rest.find(&open) {
        let after = &rest[i + open.len()..];
        let Some(j) = after.find(&close) else { break };
        out.push(xml_unescape(&after[..j]));
        rest = &after[j + close.len()..];
    }
    out
}

fn xml_tag(s: &str, tag: &str) -> Option<String> {
    xml_tags(s, tag).into_iter().next()
}

fn xml_unescape(s: &str) -> String {
    s.replace("&lt;", "<").replace("&gt;", ">").replace("&quot;", "\"").replace("&apos;", "'").replace("&amp;", "&")
}

fn xml_escape(s: &str) -> String {
    s.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;").replace('"', "&quot;")
}

impl Store for HttpStore {
    fn get(&self, key: &str) -> SResult<(Vec<u8>, String)> {
        let r = self.send("GET", key, &[], &[], None)?;
        let e = etag(&r);
        Ok((r.bytes().map_err(|e| StoreError::Network(e.to_string()))?.to_vec(), e))
    }

    fn get_to_file(&self, key: &str, dest: &Path, progress: &mut dyn FnMut(u64)) -> SResult<u64> {
        let mut r = self.send("GET", key, &[], &[], None)?;
        let mut f = std::fs::File::create(dest).map_err(|e| StoreError::Other(e.to_string()))?;
        let (mut buf, mut n) = (vec![0u8; 1 << 20], 0u64);
        loop {
            let k = r.read(&mut buf).map_err(|e| StoreError::Network(e.to_string()))?;
            if k == 0 {
                return Ok(n);
            }
            std::io::Write::write_all(&mut f, &buf[..k]).map_err(|e| StoreError::Other(e.to_string()))?;
            n += k as u64;
            progress(n);
        }
    }

    fn put(&self, key: &str, body: Vec<u8>, cond: &Cond) -> SResult<String> {
        Ok(etag(&self.send("PUT", key, &[], &cond_headers(cond), Some(body))?))
    }

    fn delete(&self, key: &str) -> SResult<()> {
        self.send("DELETE", key, &[], &[], None).map(|_| ())
    }

    fn list(&self, prefix: &str, delimiter: Option<&str>) -> SResult<(Vec<ObjMeta>, Vec<String>)> {
        let (mut objs, mut prefixes, mut token) = (Vec::new(), Vec::new(), None::<String>);
        loop {
            let mut q: Vec<(&str, &str)> = vec![("list-type", "2"), ("prefix", prefix)];
            if let Some(d) = delimiter {
                q.push(("delimiter", d));
            }
            if let Some(t) = &token {
                q.push(("continuation-token", t));
            }
            let body = self.send("GET", "", &q, &[], None)?.text().map_err(|e| StoreError::Network(e.to_string()))?;
            for c in xml_tags(&body, "Contents") {
                objs.push(ObjMeta {
                    key: xml_tag(&c, "Key").unwrap_or_default(),
                    size: xml_tag(&c, "Size").and_then(|s| s.parse().ok()).unwrap_or(0),
                    last_modified: xml_tag(&c, "LastModified").and_then(|s| DateTime::parse_from_rfc3339(&s).ok()).map(|d| d.with_timezone(&Utc)),
                });
            }
            for p in xml_tags(&body, "CommonPrefixes") {
                prefixes.extend(xml_tag(&p, "Prefix"));
            }
            token = xml_tag(&body, "NextContinuationToken");
            if xml_tag(&body, "IsTruncated").as_deref() != Some("true") || token.is_none() {
                return Ok((objs, prefixes));
            }
        }
    }

    fn create_multipart(&self, key: &str) -> SResult<String> {
        let t = self.send("POST", key, &[("uploads", "")], &[], None)?.text().map_err(|e| StoreError::Network(e.to_string()))?;
        xml_tag(&t, "UploadId").ok_or_else(|| StoreError::Other("no UploadId".into()))
    }

    fn upload_part(&self, key: &str, upload_id: &str, part: u32, body: Vec<u8>) -> SResult<String> {
        let n = part.to_string();
        Ok(etag(&self.send("PUT", key, &[("partNumber", &n), ("uploadId", upload_id)], &[], Some(body))?))
    }

    fn complete_multipart(&self, key: &str, upload_id: &str, parts: &[(u32, String)], cond: &Cond) -> SResult<()> {
        let mut x = String::from("<CompleteMultipartUpload>");
        for (n, e) in parts {
            x.push_str(&format!("<Part><PartNumber>{n}</PartNumber><ETag>{}</ETag></Part>", xml_escape(e)));
        }
        x.push_str("</CompleteMultipartUpload>");
        let t = self.send("POST", key, &[("uploadId", upload_id)], &cond_headers(cond), Some(x.into_bytes()))?.text().unwrap_or_default();
        // S3 can answer 200 with an <Error> body for CompleteMultipartUpload
        match xml_tag(&t, "Code") {
            Some(c) if c == "PreconditionFailed" || c == "ConditionalRequestConflict" => Err(StoreError::Precondition),
            Some(c) => Err(StoreError::Other(c)),
            None => Ok(()),
        }
    }

    fn abort_multipart(&self, key: &str, upload_id: &str) -> SResult<()> {
        self.send("DELETE", key, &[("uploadId", upload_id)], &[], None).map(|_| ())
    }
}

// ---------------------------------------------------------------- fake

struct FakeObj {
    body: Vec<u8>,
    etag: String,
    modified: DateTime<Utc>,
}

#[derive(Default)]
struct FakeInner {
    objs: BTreeMap<String, FakeObj>,
    uploads: BTreeMap<String, (String, BTreeMap<u32, Vec<u8>>)>,
    counter: u64,
    offline: bool,
    supports_conditions: bool,
    now: Option<DateTime<Utc>>,
    /// Called before each conditional PUT of the given key, once (to simulate a racing device).
    race: Option<(String, Vec<u8>)>,
}

/// In-memory bucket for tests. Conditional writes behave like S3/R2 unless disabled.
pub struct FakeStore(Mutex<FakeInner>);

impl Default for FakeStore {
    fn default() -> Self {
        FakeStore(Mutex::new(FakeInner { supports_conditions: true, ..Default::default() }))
    }
}

impl FakeStore {
    pub fn set_offline(&self, v: bool) {
        self.0.lock().unwrap().offline = v;
    }
    /// Make conditional headers be ignored (like a store without support).
    pub fn set_ignore_conditions(&self) {
        self.0.lock().unwrap().supports_conditions = false;
    }
    pub fn set_now(&self, t: DateTime<Utc>) {
        self.0.lock().unwrap().now = Some(t);
    }
    /// Before the next conditional write to `key`, overwrite it with `body` (another device wins).
    pub fn race_once(&self, key: &str, body: Vec<u8>) {
        self.0.lock().unwrap().race = Some((key.to_string(), body));
    }
    pub fn keys(&self) -> Vec<String> {
        self.0.lock().unwrap().objs.keys().cloned().collect()
    }
    pub fn raw(&self, key: &str) -> Option<Vec<u8>> {
        self.0.lock().unwrap().objs.get(key).map(|o| o.body.clone())
    }
    pub fn put_raw(&self, key: &str, body: Vec<u8>) {
        let mut g = self.0.lock().unwrap();
        Self::store(&mut g, key, body);
    }
    /// Pretend the object was written at `t` (GC age tests).
    pub fn set_modified(&self, key: &str, t: DateTime<Utc>) {
        if let Some(o) = self.0.lock().unwrap().objs.get_mut(key) {
            o.modified = t;
        }
    }

    fn store(g: &mut FakeInner, key: &str, body: Vec<u8>) -> String {
        g.counter += 1;
        let etag = format!("\"{:x}-{}\"", g.counter, body.len());
        let modified = g.now.unwrap_or_else(Utc::now);
        g.objs.insert(key.to_string(), FakeObj { body, etag: etag.clone(), modified });
        etag
    }

    fn check(g: &mut FakeInner, key: &str, cond: &Cond) -> SResult<()> {
        if g.offline {
            return Err(StoreError::Network("offline".into()));
        }
        if let Some((k, b)) = g.race.take() {
            if k == key {
                Self::store(g, &k, b);
            } else {
                g.race = Some((k, b));
            }
        }
        if !g.supports_conditions {
            return Ok(());
        }
        let cur = g.objs.get(key).map(|o| o.etag.clone());
        match (cond, cur) {
            (Cond::IfNoneMatch, Some(_)) => Err(StoreError::Precondition),
            (Cond::IfMatch(_), None) => Err(StoreError::Precondition),
            (Cond::IfMatch(e), Some(c)) if *e != c => Err(StoreError::Precondition),
            _ => Ok(()),
        }
    }

    fn online(g: &FakeInner) -> SResult<()> {
        if g.offline {
            Err(StoreError::Network("offline".into()))
        } else {
            Ok(())
        }
    }
}

impl Store for FakeStore {
    fn get(&self, key: &str) -> SResult<(Vec<u8>, String)> {
        let g = self.0.lock().unwrap();
        Self::online(&g)?;
        g.objs.get(key).map(|o| (o.body.clone(), o.etag.clone())).ok_or(StoreError::NotFound)
    }
    fn get_to_file(&self, key: &str, dest: &Path, progress: &mut dyn FnMut(u64)) -> SResult<u64> {
        let (b, _) = self.get(key)?;
        std::fs::write(dest, &b).map_err(|e| StoreError::Other(e.to_string()))?;
        progress(b.len() as u64);
        Ok(b.len() as u64)
    }
    fn put(&self, key: &str, body: Vec<u8>, cond: &Cond) -> SResult<String> {
        let mut g = self.0.lock().unwrap();
        Self::check(&mut g, key, cond)?;
        Ok(Self::store(&mut g, key, body))
    }
    fn delete(&self, key: &str) -> SResult<()> {
        let mut g = self.0.lock().unwrap();
        Self::online(&g)?;
        g.objs.remove(key);
        Ok(())
    }
    fn list(&self, prefix: &str, delimiter: Option<&str>) -> SResult<(Vec<ObjMeta>, Vec<String>)> {
        let g = self.0.lock().unwrap();
        Self::online(&g)?;
        let (mut objs, mut prefixes) = (Vec::new(), Vec::new());
        for (k, o) in g.objs.range(prefix.to_string()..).take_while(|(k, _)| k.starts_with(prefix)) {
            let rest = &k[prefix.len()..];
            match delimiter.and_then(|d| rest.find(d).map(|i| (i, d))) {
                Some((i, d)) => {
                    let p = format!("{prefix}{}{d}", &rest[..i]);
                    if prefixes.last() != Some(&p) {
                        prefixes.push(p);
                    }
                }
                None => objs.push(ObjMeta { key: k.clone(), size: o.body.len() as u64, last_modified: Some(o.modified) }),
            }
        }
        Ok((objs, prefixes))
    }
    fn create_multipart(&self, key: &str) -> SResult<String> {
        let mut g = self.0.lock().unwrap();
        Self::online(&g)?;
        g.counter += 1;
        let id = format!("up{}", g.counter);
        g.uploads.insert(id.clone(), (key.to_string(), BTreeMap::new()));
        Ok(id)
    }
    fn upload_part(&self, _key: &str, upload_id: &str, part: u32, body: Vec<u8>) -> SResult<String> {
        let mut g = self.0.lock().unwrap();
        Self::online(&g)?;
        let u = g.uploads.get_mut(upload_id).ok_or(StoreError::NotFound)?;
        u.1.insert(part, body);
        Ok(format!("\"p{part}\""))
    }
    fn complete_multipart(&self, key: &str, upload_id: &str, parts: &[(u32, String)], cond: &Cond) -> SResult<()> {
        let mut g = self.0.lock().unwrap();
        Self::check(&mut g, key, cond)?;
        let (_, data) = g.uploads.remove(upload_id).ok_or(StoreError::NotFound)?;
        let sizes: Vec<usize> = parts.iter().map(|(n, _)| data.get(n).map_or(0, |b| b.len())).collect();
        if sizes.len() > 1 && sizes[..sizes.len() - 1].iter().any(|&s| s != sizes[0] || (s as u64) < 5 << 20) {
            return Err(StoreError::Other("parts must be equal and >= 5 MiB (R2 rule)".into()));
        }
        let body: Vec<u8> = parts.iter().flat_map(|(n, _)| data.get(n).cloned().unwrap_or_default()).collect();
        Self::store(&mut g, key, body);
        Ok(())
    }
    fn abort_multipart(&self, _key: &str, upload_id: &str) -> SResult<()> {
        self.0.lock().unwrap().uploads.remove(upload_id);
        Ok(())
    }
}

#[cfg(test)]
mod http_tests {
    use super::*;
    use std::io::{BufRead, BufReader, Write};
    use std::net::TcpListener;

    /// Serves one canned (status, body) per connection and returns the request heads it saw.
    fn serve(replies: Vec<(u16, &'static str)>) -> (String, std::thread::JoinHandle<Vec<String>>) {
        let l = TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = format!("http://{}", l.local_addr().unwrap());
        let h = std::thread::spawn(move || {
            let mut seen = Vec::new();
            for (status, body) in replies {
                let (mut s, _) = l.accept().unwrap();
                let mut r = BufReader::new(s.try_clone().unwrap());
                let (mut head, mut len) = (String::new(), 0usize);
                loop {
                    let mut line = String::new();
                    r.read_line(&mut line).unwrap();
                    if let Some(v) = line.to_ascii_lowercase().strip_prefix("content-length:") {
                        len = v.trim().parse().unwrap();
                    }
                    if line == "\r\n" {
                        break;
                    }
                    head.push_str(&line);
                }
                let mut b = vec![0u8; len];
                std::io::Read::read_exact(&mut r, &mut b).unwrap();
                head.push_str(&String::from_utf8_lossy(&b));
                seen.push(head);
                write!(s, "HTTP/1.1 {status} X\r\nETag: \"e{status}\"\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}", body.len()).unwrap();
            }
            seen
        });
        (addr, h)
    }

    fn store(ep: &str) -> HttpStore {
        HttpStore::new(S3Config { endpoint: ep.into(), region: "auto".into(), bucket: "crow-saves".into(), access_key: "AK".into(), secret: "SK".into() }).unwrap()
    }

    #[test]
    fn requests_and_status_mapping() {
        let page1 = "<ListBucketResult><IsTruncated>true</IsTruncated><NextContinuationToken>t/1</NextContinuationToken>\
            <Contents><Key>p/a&amp;b.zip</Key><Size>5</Size><LastModified>2026-11-27T18:04:11.000Z</LastModified></Contents>\
            <CommonPrefixes><Prefix>p/w-1/</Prefix></CommonPrefixes></ListBucketResult>";
        let page2 = "<ListBucketResult><IsTruncated>false</IsTruncated><CommonPrefixes><Prefix>p/w-2/</Prefix></CommonPrefixes></ListBucketResult>";
        let (ep, h) = serve(vec![
            (200, page1),
            (200, page2),
            (200, ""),
            (412, "<Error><Code>PreconditionFailed</Code></Error>"),
            (409, "<Error><Code>ConditionalRequestConflict</Code></Error>"),
            (404, ""),
            (403, "<Error><Code>AccessDenied</Code></Error>"),
            (503, ""),
            (200, "<Error><Code>PreconditionFailed</Code></Error>"),
        ]);
        let s = store(&ep);
        let (objs, prefixes) = s.list("p/", Some("/")).unwrap();
        assert_eq!(objs[0].key, "p/a&b.zip");
        assert_eq!(objs[0].size, 5);
        assert!(objs[0].last_modified.is_some());
        assert_eq!(prefixes, ["p/w-1/", "p/w-2/"]);
        assert_eq!(s.put("p/x y.json", b"{}".to_vec(), &Cond::IfNoneMatch).unwrap(), "\"e200\"");
        assert_eq!(s.put("k", vec![], &Cond::IfMatch("\"abc\"".into())), Err(StoreError::Precondition));
        assert_eq!(s.put("k", vec![], &Cond::IfNoneMatch), Err(StoreError::Precondition));
        assert_eq!(s.get("k").unwrap_err(), StoreError::NotFound);
        assert_eq!(s.get("k").unwrap_err(), StoreError::Forbidden("AccessDenied".into()));
        assert!(matches!(s.get("k").unwrap_err(), StoreError::Network(_)));
        assert_eq!(s.complete_multipart("k", "u", &[(1, "\"p1\"".into())], &Cond::IfNoneMatch), Err(StoreError::Precondition));

        let seen = h.join().unwrap();
        assert!(seen[0].starts_with("GET /crow-saves?delimiter=%2F&list-type=2&prefix=p%2F HTTP/1.1"), "{}", seen[0]);
        assert!(seen[1].contains("continuation-token=t%2F1"), "{}", seen[1]);
        let put = seen[2].to_ascii_lowercase();
        assert!(put.starts_with("put /crow-saves/p/x%20y.json http/1.1"), "{put}");
        assert!(put.contains("if-none-match: *"));
        assert!(put.contains("x-amz-content-sha256: unsigned-payload"));
        assert!(put.contains("signedheaders=host;if-none-match;x-amz-content-sha256;x-amz-date,"), "{put}");
        assert!(put.contains("credential=ak/") && put.contains("/auto/s3/aws4_request"));
        assert!(seen[3].to_ascii_lowercase().contains("if-match: \"abc\""));
        assert!(seen[8].starts_with("POST /crow-saves/k?uploadId=u HTTP/1.1"));
        assert!(seen[8].contains("<Part><PartNumber>1</PartNumber><ETag>&quot;p1&quot;</ETag></Part>"));
    }

    #[test]
    fn only_https_except_loopback() {
        let cfg = |ep: &str| S3Config { endpoint: ep.into(), region: String::new(), bucket: "b".into(), access_key: "a".into(), secret: "s".into() };
        assert!(HttpStore::new(cfg("http://example.com")).is_err());
        assert!(HttpStore::new(cfg("abc.r2.cloudflarestorage.com")).is_ok());
    }
}
