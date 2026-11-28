//! `zip-store-v1` (SYNC.md section 3): deterministic store-only zip writer and a strict reader,
//! plus the synced-file listing and the fingerprint of section 4.
//!
//! ZIP64 details the spec leaves open, fixed here so the Swift writer can match byte for byte:
//! - an entry gets a ZIP64 extra (in both headers) iff its size is >= 0xFFFFFFFF; the central
//!   header also gets one iff its local header offset is >= 0xFFFFFFFF. Extra fields are in the
//!   APPNOTE order (size, compressed size, offset) and only for fields that overflow; the local
//!   extra always holds both sizes. Version needed is 45 for such an entry, else 20.
//! - the ZIP64 end records are written iff entries >= 0xFFFF or the central directory size or
//!   offset >= 0xFFFFFFFF; the classic end record then holds 0xFFFF/0xFFFFFFFF only in the fields
//!   that overflow.

use super::glob::selected;
use sha2::{Digest, Sha256};
use std::collections::HashSet;
use std::fs::{self, File};
use std::io::{self, BufReader, Read, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};

const MAX_TOTAL: u64 = 16 << 30;
const U32M: u64 = 0xFFFF_FFFF;

/// One regular file of a stream's synced set.
#[derive(Debug, Clone)]
pub struct FileEntry {
    /// Relative path with `/` separators, as stored on disk.
    pub rel: String,
    pub path: PathBuf,
    pub size: u64,
    pub mtime_ns: u128,
}

/// The synced file set of a stream folder, sorted by UTF-8 path bytes. Missing root = empty.
pub fn list_files(root: &Path, include: &[String], exclude: &[String]) -> io::Result<Vec<FileEntry>> {
    let mut out = Vec::new();
    if root.is_dir() {
        walk(root, "", include, exclude, &mut out)?;
    }
    out.sort_by(|a, b| a.rel.as_bytes().cmp(b.rel.as_bytes()));
    Ok(out)
}

fn walk(dir: &Path, prefix: &str, inc: &[String], exc: &[String], out: &mut Vec<FileEntry>) -> io::Result<()> {
    for e in fs::read_dir(dir)? {
        let e = e?;
        let name = e.file_name().into_string().map_err(|n| bad(format!("file name is not UTF-8: {n:?}")))?;
        let rel = if prefix.is_empty() { name } else { format!("{prefix}/{name}") };
        let md = fs::symlink_metadata(e.path())?;
        if md.is_dir() {
            walk(&e.path(), &rel, inc, exc, out)?;
        } else if md.is_file() && selected(inc, exc, &rel) {
            let mtime_ns = md.modified()?.duration_since(std::time::UNIX_EPOCH).map(|d| d.as_nanos()).unwrap_or(0);
            out.push(FileEntry { rel, path: e.path(), size: md.len(), mtime_ns });
        }
    }
    Ok(())
}

/// sha256 of `"<path>\t<size>\t<mtime_ns>\n"` lines, sorted by path (section 4).
pub fn fingerprint(files: &[FileEntry]) -> String {
    let mut h = Sha256::new();
    for f in files {
        h.update(format!("{}\t{}\t{}\n", f.rel, f.size, f.mtime_ns).as_bytes());
    }
    hex::encode(h.finalize())
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SnapInfo {
    pub sha256: String,
    pub size: u64,
    pub files: u64,
}

struct HashWriter<W: Write> {
    inner: W,
    hash: Sha256,
    n: u64,
}

impl<W: Write> Write for HashWriter<W> {
    fn write(&mut self, b: &[u8]) -> io::Result<usize> {
        let k = self.inner.write(b)?;
        self.hash.update(&b[..k]);
        self.n += k as u64;
        Ok(k)
    }
    fn flush(&mut self) -> io::Result<()> {
        self.inner.flush()
    }
}

fn bad(msg: impl Into<String>) -> io::Error {
    io::Error::new(io::ErrorKind::InvalidData, msg.into())
}

fn crc_and_size(path: &Path) -> io::Result<(u32, u64)> {
    let mut r = BufReader::with_capacity(1 << 20, File::open(path)?);
    let (mut crc, mut n, mut buf) = (crc32fast::Hasher::new(), 0u64, vec![0u8; 1 << 20]);
    loop {
        let k = r.read(&mut buf)?;
        if k == 0 {
            return Ok((crc.finalize(), n));
        }
        crc.update(&buf[..k]);
        n += k as u64;
    }
}

/// Writes the snapshot of `files` to `out`. Returns sha256/size of the whole archive.
pub fn write_snapshot<W: Write>(files: &[FileEntry], out: W) -> io::Result<SnapInfo> {
    let mut w = HashWriter { inner: io::BufWriter::with_capacity(1 << 20, out), hash: Sha256::new(), n: 0 };
    let mut central = Vec::new();
    let mut last: Option<&str> = None;
    for f in files {
        if last.is_some_and(|l| l.as_bytes() >= f.rel.as_bytes()) {
            return Err(bad("entries must be sorted and unique"));
        }
        last = Some(&f.rel);
        let (crc, size) = crc_and_size(&f.path)?;
        let offset = w.n;
        let name = f.rel.as_bytes();
        let big = size >= U32M;
        let mut lextra = Vec::new();
        if big {
            lextra.extend(1u16.to_le_bytes());
            lextra.extend(16u16.to_le_bytes());
            lextra.extend(size.to_le_bytes());
            lextra.extend(size.to_le_bytes());
        }
        let needed: u16 = if big || offset >= U32M { 45 } else { 20 };
        let s32 = if big { U32M as u32 } else { size as u32 };
        let mut h = Vec::with_capacity(30 + name.len() + lextra.len());
        h.extend(0x04034b50u32.to_le_bytes());
        h.extend(needed.to_le_bytes());
        h.extend(0x0800u16.to_le_bytes());
        h.extend(0u16.to_le_bytes()); // method STORED
        h.extend(0u16.to_le_bytes()); // time 00:00
        h.extend(0x0021u16.to_le_bytes()); // date 1980-01-01
        h.extend(crc.to_le_bytes());
        h.extend(s32.to_le_bytes());
        h.extend(s32.to_le_bytes());
        h.extend((name.len() as u16).to_le_bytes());
        h.extend((lextra.len() as u16).to_le_bytes());
        h.extend(name);
        h.extend(&lextra);
        w.write_all(&h)?;
        let copied = io::copy(&mut File::open(&f.path)?.take(size + 1), &mut w)?;
        if copied != size {
            return Err(bad(format!("{} changed while it was being saved", f.rel)));
        }
        let mut cextra = Vec::new();
        if big {
            cextra.extend(size.to_le_bytes());
            cextra.extend(size.to_le_bytes());
        }
        if offset >= U32M {
            cextra.extend(offset.to_le_bytes());
        }
        if !cextra.is_empty() {
            let mut x = Vec::new();
            x.extend(1u16.to_le_bytes());
            x.extend((cextra.len() as u16).to_le_bytes());
            x.extend(cextra);
            cextra = x;
        }
        central.extend(0x02014b50u32.to_le_bytes());
        central.extend(0x0314u16.to_le_bytes());
        central.extend(needed.to_le_bytes());
        central.extend(0x0800u16.to_le_bytes());
        central.extend(0u16.to_le_bytes());
        central.extend(0u16.to_le_bytes());
        central.extend(0x0021u16.to_le_bytes());
        central.extend(crc.to_le_bytes());
        central.extend(s32.to_le_bytes());
        central.extend(s32.to_le_bytes());
        central.extend((name.len() as u16).to_le_bytes());
        central.extend((cextra.len() as u16).to_le_bytes());
        central.extend(0u16.to_le_bytes()); // comment
        central.extend(0u16.to_le_bytes()); // disk start
        central.extend(0u16.to_le_bytes()); // internal attrs
        central.extend(0u32.to_le_bytes()); // external attrs
        central.extend((offset.min(U32M) as u32).to_le_bytes());
        central.extend(name);
        central.extend(cextra);
    }
    let n = files.len() as u64;
    let cd_off = w.n;
    let cd_size = central.len() as u64;
    w.write_all(&central)?;
    let mut e = Vec::new();
    if n >= 0xFFFF || cd_off >= U32M || cd_size >= U32M {
        let z64 = w.n;
        e.extend(0x06064b50u32.to_le_bytes());
        e.extend(44u64.to_le_bytes());
        e.extend(0x0314u16.to_le_bytes());
        e.extend(45u16.to_le_bytes());
        e.extend(0u32.to_le_bytes());
        e.extend(0u32.to_le_bytes());
        e.extend(n.to_le_bytes());
        e.extend(n.to_le_bytes());
        e.extend(cd_size.to_le_bytes());
        e.extend(cd_off.to_le_bytes());
        e.extend(0x07064b50u32.to_le_bytes());
        e.extend(0u32.to_le_bytes());
        e.extend(z64.to_le_bytes());
        e.extend(1u32.to_le_bytes());
    }
    e.extend(0x06054b50u32.to_le_bytes());
    e.extend(0u16.to_le_bytes());
    e.extend(0u16.to_le_bytes());
    e.extend((n.min(0xFFFF) as u16).to_le_bytes());
    e.extend((n.min(0xFFFF) as u16).to_le_bytes());
    e.extend((cd_size.min(U32M) as u32).to_le_bytes());
    e.extend((cd_off.min(U32M) as u32).to_le_bytes());
    e.extend(0u16.to_le_bytes());
    w.write_all(&e)?;
    w.flush()?;
    Ok(SnapInfo { sha256: hex::encode(w.hash.finalize()), size: w.n, files: n })
}

/// Writes the snapshot of `files` to a file.
pub fn write_snapshot_file(files: &[FileEntry], dest: &Path) -> io::Result<SnapInfo> {
    if let Some(p) = dest.parent() {
        fs::create_dir_all(p)?;
    }
    let mut f = File::create(dest)?;
    let info = write_snapshot(files, &mut f)?;
    f.sync_all()?;
    Ok(info)
}

/// sha256/size of the snapshot without writing it anywhere (ADOPT check).
pub fn snapshot_info(files: &[FileEntry]) -> io::Result<SnapInfo> {
    write_snapshot(files, io::sink())
}

#[derive(Debug, Clone)]
pub struct ZipEntry {
    pub name: String,
    pub size: u64,
    pub crc: u32,
    offset: u64,
}

/// Rejects absolute paths, drive letters, `..`/`.`/empty segments, `\` and NUL.
pub fn safe_name(name: &str) -> bool {
    !name.is_empty()
        && !name.starts_with('/')
        && !name.contains('\\')
        && !name.contains('\0')
        && !name.split('/').next().unwrap_or("").contains(':')
        && name.split('/').all(|s| !s.is_empty() && s != "." && s != "..")
}

fn u16_at(b: &[u8], i: usize) -> u16 {
    u16::from_le_bytes([b[i], b[i + 1]])
}
fn u32_at(b: &[u8], i: usize) -> u32 {
    u32::from_le_bytes(b[i..i + 4].try_into().unwrap())
}
fn u64_at(b: &[u8], i: usize) -> u64 {
    u64::from_le_bytes(b[i..i + 8].try_into().unwrap())
}

/// Reads and validates the central directory (every rule of section 3 except CRC).
pub fn read_entries(path: &Path, include: &[String], exclude: &[String]) -> io::Result<Vec<ZipEntry>> {
    let mut f = File::open(path)?;
    let len = f.metadata()?.len();
    let tail_len = len.min(22 + 0xFFFF);
    f.seek(SeekFrom::Start(len - tail_len))?;
    let mut tail = vec![0u8; tail_len as usize];
    f.read_exact(&mut tail)?;
    let eocd = (0..tail.len().saturating_sub(21)).rev().find(|&i| u32_at(&tail, i) == 0x06054b50).ok_or_else(|| bad("not a zip file"))?;
    let (mut n, mut cd_size, mut cd_off) = (u16_at(&tail, eocd + 10) as u64, u32_at(&tail, eocd + 12) as u64, u32_at(&tail, eocd + 16) as u64);
    if eocd >= 20 && u32_at(&tail, eocd - 20) == 0x07064b50 {
        let z64 = u64_at(&tail, eocd - 12);
        let mut r = [0u8; 56];
        f.seek(SeekFrom::Start(z64))?;
        f.read_exact(&mut r)?;
        if u32_at(&r, 0) != 0x06064b50 {
            return Err(bad("bad ZIP64 end record"));
        }
        n = u64_at(&r, 32);
        cd_size = u64_at(&r, 40);
        cd_off = u64_at(&r, 48);
    }
    if cd_size > len || cd_off > len - cd_size.min(len) {
        return Err(bad("central directory out of range"));
    }
    let mut cd = vec![0u8; cd_size as usize];
    f.seek(SeekFrom::Start(cd_off))?;
    f.read_exact(&mut cd)?;
    let (mut out, mut i, mut total) = (Vec::new(), 0usize, 0u64);
    let (mut names, mut folded) = (HashSet::new(), HashSet::new());
    for _ in 0..n {
        if i + 46 > cd.len() || u32_at(&cd, i) != 0x02014b50 {
            return Err(bad("bad central directory"));
        }
        let method = u16_at(&cd, i + 10);
        let crc = u32_at(&cd, i + 16);
        let (mut csize, mut size) = (u32_at(&cd, i + 20) as u64, u32_at(&cd, i + 24) as u64);
        let (nl, xl, cl) = (u16_at(&cd, i + 28) as usize, u16_at(&cd, i + 30) as usize, u16_at(&cd, i + 32) as usize);
        let mut offset = u32_at(&cd, i + 42) as u64;
        if i + 46 + nl + xl + cl > cd.len() {
            return Err(bad("bad central directory"));
        }
        let name = std::str::from_utf8(&cd[i + 46..i + 46 + nl]).map_err(|_| bad("entry name is not UTF-8"))?.to_string();
        let extra = &cd[i + 46 + nl..i + 46 + nl + xl];
        let mut j = 0;
        while j + 4 <= extra.len() {
            let (id, sz) = (u16_at(extra, j), u16_at(extra, j + 2) as usize);
            if id == 1 {
                let mut k = j + 4;
                for v in [&mut size, &mut csize, &mut offset] {
                    if *v == U32M && k + 8 <= j + 4 + sz && k + 8 <= extra.len() {
                        *v = u64_at(extra, k);
                        k += 8;
                    }
                }
            }
            j += 4 + sz;
        }
        i += 46 + nl + xl + cl;
        if method != 0 || csize != size {
            return Err(bad(format!("{name}: only stored entries are allowed")));
        }
        if !safe_name(&name) {
            return Err(bad(format!("unsafe path in snapshot: {name:?}")));
        }
        if !names.insert(name.clone()) || !folded.insert(name.to_lowercase()) {
            return Err(bad(format!("duplicate path in snapshot: {name}")));
        }
        if !selected(include, exclude, &name) {
            return Err(bad(format!("{name} is not part of this save")));
        }
        total += size;
        if total > MAX_TOTAL {
            return Err(bad("snapshot is larger than 16 GiB"));
        }
        out.push(ZipEntry { name, size, crc, offset });
    }
    Ok(out)
}

/// Validates and extracts a snapshot into `dest` (which must not exist yet). CRCs are checked.
pub fn extract_snapshot(zip: &Path, dest: &Path, include: &[String], exclude: &[String]) -> io::Result<Vec<ZipEntry>> {
    let entries = read_entries(zip, include, exclude)?;
    let mut f = File::open(zip)?;
    fs::create_dir_all(dest)?;
    for e in &entries {
        let mut h = [0u8; 30];
        f.seek(SeekFrom::Start(e.offset))?;
        f.read_exact(&mut h)?;
        if u32_at(&h, 0) != 0x04034b50 {
            return Err(bad(format!("{}: bad local header", e.name)));
        }
        let skip = u16_at(&h, 26) as i64 + u16_at(&h, 28) as i64;
        f.seek(SeekFrom::Current(skip))?;
        let target = dest.join(&e.name);
        fs::create_dir_all(target.parent().unwrap())?;
        let mut out = io::BufWriter::new(File::create(&target)?);
        let mut crc = crc32fast::Hasher::new();
        let mut left = e.size;
        let mut buf = vec![0u8; 1 << 20];
        while left > 0 {
            let k = f.read(&mut buf[..left.min(1 << 20) as usize])?;
            if k == 0 {
                return Err(bad(format!("{}: truncated", e.name)));
            }
            crc.update(&buf[..k]);
            out.write_all(&buf[..k])?;
            left -= k as u64;
        }
        out.flush()?;
        if crc.finalize() != e.crc {
            return Err(bad(format!("{}: CRC mismatch", e.name)));
        }
    }
    Ok(entries)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn all() -> (Vec<String>, Vec<String>) {
        (vec!["**".into()], vec!["session.lock".into(), "**/*_new".into()])
    }

    #[test]
    fn roundtrip_and_reject() {
        let d = tempfile::tempdir().unwrap();
        let src = d.path().join("w");
        fs::create_dir_all(src.join("data/minecraft")).unwrap();
        fs::write(src.join("level.dat"), b"abc").unwrap();
        fs::write(src.join("data/minecraft/raids.dat"), vec![7u8; 100_000]).unwrap();
        fs::write(src.join("session.lock"), b"").unwrap();
        fs::write(src.join("level.dat_new"), b"tmp").unwrap();
        let (inc, exc) = all();
        let files = list_files(&src, &inc, &exc).unwrap();
        assert_eq!(files.iter().map(|f| f.rel.as_str()).collect::<Vec<_>>(), ["data/minecraft/raids.dat", "level.dat"]);
        let z = d.path().join("s.zip");
        let info = write_snapshot_file(&files, &z).unwrap();
        assert_eq!(info, snapshot_info(&files).unwrap());
        let out = d.path().join("out");
        extract_snapshot(&z, &out, &inc, &exc).unwrap();
        assert_eq!(fs::read(out.join("level.dat")).unwrap(), b"abc");
        assert_eq!(fs::read(out.join("data/minecraft/raids.dat")).unwrap().len(), 100_000);

        // corrupt one data byte -> CRC mismatch
        let mut bytes = fs::read(&z).unwrap();
        let pos = bytes.windows(3).position(|w| w == b"abc").unwrap();
        bytes[pos] = b'x';
        fs::write(&z, &bytes).unwrap();
        let err = extract_snapshot(&z, &d.path().join("out2"), &inc, &exc).unwrap_err();
        assert!(err.to_string().contains("CRC"), "{err}");

        // an entry the exclude rules forbid is refused
        let only = vec!["level.dat".to_string()];
        fs::write(&z, {
            let mut v = Vec::new();
            write_snapshot(&files, &mut v).unwrap();
            v
        })
        .unwrap();
        assert!(read_entries(&z, &only, &[]).is_err());
    }

    #[test]
    fn unsafe_names() {
        for n in ["/etc/passwd", "../x", "a/../b", "a\\b", "C:/x", "a//b", "a/", "./a", "a\0b", ""] {
            assert!(!safe_name(n), "{n:?}");
        }
        assert!(safe_name("New World (1)/level.dat"));
        assert!(!safe_name("a:b/c"), "a colon in the first segment could be a drive letter");
        assert!(safe_name("a/b:c"));
    }

    /// Hand-built zip with chosen names, to test the reader's refusals.
    fn raw_zip(names: &[&str]) -> Vec<u8> {
        let d = tempfile::tempdir().unwrap();
        let mut files = Vec::new();
        for (i, n) in names.iter().enumerate() {
            let p = d.path().join(format!("f{i}"));
            fs::write(&p, n.as_bytes()).unwrap();
            files.push(FileEntry { rel: format!("{i:04}"), path: p, size: n.len() as u64, mtime_ns: 0 });
        }
        let mut v = Vec::new();
        write_snapshot(&files, &mut v).unwrap();
        // swap the placeholder names (same length) for the wanted ones is not possible in general,
        // so patch names of equal length only
        for (i, n) in names.iter().enumerate() {
            let ph = format!("{i:04}");
            assert_eq!(n.len(), 4);
            let mut k = 0;
            while let Some(p) = v[k..].windows(4).position(|w| w == ph.as_bytes()) {
                v[k + p..k + p + 4].copy_from_slice(n.as_bytes());
                k += p + 4;
            }
        }
        v
    }

    #[test]
    fn reader_refusals() {
        let d = tempfile::tempdir().unwrap();
        let z = d.path().join("z.zip");
        let inc = vec!["**".to_string()];
        for names in [vec!["../a"], vec!["/abc"], vec!["a\\bc"], vec!["abcd", "abcd"], vec!["abcd", "ABCD"]] {
            fs::write(&z, raw_zip(&names)).unwrap();
            assert!(read_entries(&z, &inc, &[]).is_err(), "{names:?}");
        }
        fs::write(&z, raw_zip(&["abcd", "abce"])).unwrap();
        assert_eq!(read_entries(&z, &inc, &[]).unwrap().len(), 2);
    }

    #[test]
    fn many_entries_use_zip64_end() {
        let d = tempfile::tempdir().unwrap();
        let p = d.path().join("one");
        fs::write(&p, b"x").unwrap();
        let files: Vec<FileEntry> = (0..0x10000).map(|i| FileEntry { rel: format!("{i:05}"), path: p.clone(), size: 1, mtime_ns: 0 }).collect();
        let z = d.path().join("big.zip");
        write_snapshot_file(&files, &z).unwrap();
        let bytes = fs::read(&z).unwrap();
        assert_eq!(u16_at(&bytes, bytes.len() - 22 + 8), 0xFFFF);
        assert_eq!(read_entries(&z, &["**".into()], &[]).unwrap().len(), 0x10000);
    }
}
