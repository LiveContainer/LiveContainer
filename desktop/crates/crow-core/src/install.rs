//! Desktop installs: download (progress, cancel, sha256) -> extract into
//! `<data_dir>/crow/apps/<id>/` -> record. Launch and update detection.

use crate::manifest::{App, Archive, DesktopBuild};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::collections::BTreeMap;
use std::fs::{self, File};
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, Command};
use std::sync::atomic::{AtomicBool, Ordering};

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Installed {
    pub build: u64,
    pub version: String,
    pub exec: String,
    #[serde(default)]
    pub args: Vec<String>,
    pub installed_at: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct HistoryEntry {
    pub id: String,
    pub name: String,
    pub version: String,
    pub at: String,
}

/// `<data_dir>/crow/installed.json`.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct InstallDb {
    #[serde(default)]
    pub apps: BTreeMap<String, Installed>,
    /// Newest first, at most 20.
    #[serde(default)]
    pub history: Vec<HistoryEntry>,
}

impl InstallDb {
    pub fn load(crow_dir: &Path) -> InstallDb {
        fs::read(crow_dir.join("installed.json")).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default()
    }
    pub fn save(&self, crow_dir: &Path) -> std::io::Result<()> {
        fs::create_dir_all(crow_dir)?;
        let tmp = crow_dir.join("installed.json.tmp");
        fs::write(&tmp, serde_json::to_vec_pretty(self).unwrap())?;
        fs::rename(tmp, crow_dir.join("installed.json"))
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Status {
    /// No download for this platform.
    Unavailable,
    NotInstalled,
    Installed,
    UpdateAvailable,
}

/// Same rule as iOS: integer `build`, update when the manifest's build is higher.
pub fn status(app: &App, rec: Option<&Installed>) -> Status {
    match (app.desktop_build(), rec) {
        (_, Some(r)) if app.build > r.build && app.desktop_build().is_some() => Status::UpdateAvailable,
        (_, Some(_)) => Status::Installed,
        (None, None) => Status::Unavailable,
        (Some(_), None) => Status::NotInstalled,
    }
}

pub fn app_dir(crow_dir: &Path, id: &str) -> PathBuf {
    crow_dir.join("apps").join(id)
}

#[derive(Debug, Clone, Copy, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Phase {
    Downloading,
    Verifying,
    Installing,
}

fn safe_id(id: &str) -> bool {
    !id.is_empty() && id.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_' || b == b'.') && !id.starts_with('.')
}

/// Downloads and installs `app` for this platform. `progress(phase, done, total)`.
pub fn install(crow_dir: &Path, app: &App, cancel: &AtomicBool, progress: &mut dyn FnMut(Phase, u64, u64)) -> Result<Installed, String> {
    let b = app.desktop_build().ok_or("no download for this platform")?;
    if !safe_id(&app.id) || !crate::sync::zipstore::safe_name(&b.exec) {
        return Err("bad app id or exec path in apps.json".into());
    }
    let dl = crow_dir.join("downloads");
    fs::create_dir_all(&dl).map_err(|e| e.to_string())?;
    let part = dl.join(format!("{}.part", app.id));
    let res = download(&b.url, &part, cancel, progress).and_then(|sha| {
        progress(Phase::Verifying, 0, 0);
        if let Some(want) = &b.sha256 {
            if !want.eq_ignore_ascii_case(&sha) {
                return Err("the download failed its checksum".into());
            }
        }
        progress(Phase::Installing, 0, 0);
        place(crow_dir, &app.id, b, &part)
    });
    let _ = fs::remove_file(&part);
    res?;
    let rec = Installed { build: app.build, version: app.version.clone(), exec: b.exec.clone(), args: b.args.clone(), installed_at: chrono::Utc::now().to_rfc3339() };
    let mut db = InstallDb::load(crow_dir);
    db.apps.insert(app.id.clone(), rec.clone());
    db.history.insert(0, HistoryEntry { id: app.id.clone(), name: app.name.clone(), version: app.version.clone(), at: rec.installed_at.clone() });
    db.history.truncate(20);
    db.save(crow_dir).map_err(|e| e.to_string())?;
    Ok(rec)
}

/// Streams `url` to `dest`; returns its sha256.
fn download(url: &str, dest: &Path, cancel: &AtomicBool, progress: &mut dyn FnMut(Phase, u64, u64)) -> Result<String, String> {
    let client = reqwest::blocking::Client::builder()
        .connect_timeout(std::time::Duration::from_secs(15))
        .timeout(None)
        .build()
        .map_err(|e| e.to_string())?;
    let mut r = client.get(url).send().and_then(|r| r.error_for_status()).map_err(|e| format!("download failed: {e}"))?;
    let total = r.content_length().unwrap_or(0);
    let mut f = File::create(dest).map_err(|e| e.to_string())?;
    let (mut h, mut buf, mut n) = (Sha256::new(), vec![0u8; 256 << 10], 0u64);
    loop {
        if cancel.load(Ordering::Relaxed) {
            return Err("cancelled".into());
        }
        let k = r.read(&mut buf).map_err(|e| format!("download failed: {e}"))?;
        if k == 0 {
            break;
        }
        f.write_all(&buf[..k]).map_err(|e| e.to_string())?;
        h.update(&buf[..k]);
        n += k as u64;
        progress(Phase::Downloading, n, total);
    }
    f.sync_all().map_err(|e| e.to_string())?;
    Ok(hex::encode(h.finalize()))
}

/// Extracts into `apps/<id>.new`, checks `exec`, then swaps it in for `apps/<id>`.
pub fn place(crow_dir: &Path, id: &str, b: &DesktopBuild, file: &Path) -> Result<(), String> {
    let e = |e: std::io::Error| e.to_string();
    let dir = app_dir(crow_dir, id);
    let new = dir.with_file_name(format!("{id}.new"));
    let old = dir.with_file_name(format!("{id}.old"));
    for d in [&new, &old] {
        if d.exists() {
            fs::remove_dir_all(d).map_err(e)?;
        }
    }
    fs::create_dir_all(&new).map_err(e)?;
    let r = (|| -> Result<(), String> {
        match b.archive {
            // `extract` refuses entries that escape the folder and keeps unix modes and symlinks
            Archive::Zip => zip::ZipArchive::new(File::open(file).map_err(e)?).and_then(|mut z| z.extract(&new)).map_err(|x| format!("bad zip: {x}"))?,
            // `unpack` skips `..` and absolute entries
            Archive::TarGz => tar::Archive::new(flate2::read::GzDecoder::new(File::open(file).map_err(e)?)).unpack(&new).map_err(|x| format!("bad tar.gz: {x}"))?,
            Archive::None => {
                let target = new.join(&b.exec);
                fs::create_dir_all(target.parent().unwrap()).map_err(e)?;
                fs::copy(file, &target).map_err(e)?;
            }
        }
        let exec = new.join(&b.exec);
        if !exec.is_file() {
            return Err(format!("{} is not in the download", b.exec));
        }
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            // zips made on Windows carry no unix modes
            let mut p = fs::metadata(&exec).map_err(e)?.permissions();
            p.set_mode(p.mode() | 0o755);
            fs::set_permissions(&exec, p).map_err(e)?;
        }
        Ok(())
    })();
    if let Err(x) = r {
        let _ = fs::remove_dir_all(&new);
        return Err(x);
    }
    if dir.exists() {
        fs::rename(&dir, &old).map_err(e)?;
    }
    fs::rename(&new, &dir).map_err(e)?;
    let _ = fs::remove_dir_all(&old);
    Ok(())
}

/// Starts the installed app; working directory = the folder of `exec`.
pub fn launch(crow_dir: &Path, id: &str, rec: &Installed) -> std::io::Result<Child> {
    let exec = rec.exec.split('/').fold(app_dir(crow_dir, id), |p, s| p.join(s));
    let mut c = Command::new(&exec);
    c.args(&rec.args);
    if let Some(d) = exec.parent() {
        c.current_dir(d);
    }
    c.spawn()
}

/// Splits a launch command into program and arguments: whitespace separates, `"` groups (so
/// `"C:\Program Files\x.exe" --a` works). No other escapes.
pub fn split_command(s: &str) -> std::io::Result<Vec<String>> {
    let (mut out, mut cur, mut quoted, mut any) = (vec![], String::new(), false, false);
    for c in s.chars() {
        match c {
            '"' => {
                quoted = !quoted;
                any = true;
            }
            c if c.is_whitespace() && !quoted => {
                if any {
                    out.push(std::mem::take(&mut cur));
                    any = false;
                }
            }
            c => {
                cur.push(c);
                any = true;
            }
        }
    }
    if any {
        out.push(cur);
    }
    if quoted {
        return Err(std::io::Error::new(std::io::ErrorKind::InvalidInput, "Unclosed double quote in launch command"));
    }
    if out.first().is_none_or(|s| s.is_empty()) {
        return Err(std::io::Error::new(std::io::ErrorKind::InvalidInput, "The launch command is empty"));
    }
    Ok(out)
}

/// Starts a user-set launch command for an app installed outside Crow, in `cwd` if it exists.
pub fn launch_command(cmd: &str, cwd: Option<&Path>) -> std::io::Result<Child> {
    let parts = split_command(cmd)?;
    let (exe, args) = parts.split_first().ok_or_else(|| std::io::Error::new(std::io::ErrorKind::InvalidInput, "the launch command is empty"))?;
    let mut c = Command::new(crate::manifest::expand(exe).unwrap_or_else(|| exe.into()));
    c.args(args);
    if let Some(d) = cwd.filter(|d| d.is_dir()) {
        c.current_dir(d);
    }
    c.spawn()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::manifest::parse;

    fn app(build: u64, desktop: bool) -> App {
        let d = if desktop { r#","desktop":{"linux":{"url":"u","archive":"none","exec":"a"},"windows":{"url":"u","archive":"none","exec":"a"},"macos":{"url":"u","archive":"none","exec":"a"}}"# } else { "" };
        parse(format!(r#"{{"schema":1,"apps":[{{"id":"a","name":"A","version":"1","build":{build}{d}}}]}}"#).as_bytes()).unwrap().apps.remove(0)
    }

    #[test]
    fn launch_command_split() {
        assert_eq!(split_command(r#"  "C:\Program Files\Horizon\horizon.exe" --play  "a b"  x "" "#).unwrap(), vec![r"C:\Program Files\Horizon\horizon.exe", "--play", "a b", "x", ""]);
        assert_eq!(split_command("/usr/bin/horizon").unwrap(), vec!["/usr/bin/horizon"]);
        assert!(split_command("   ").is_err());
        assert!(split_command("\"\" --arg").is_err());
        assert!(split_command("\"unfinished path").is_err());
        assert!(launch_command(" ", None).is_err());
    }

    #[test]
    fn status_rules() {
        let rec = Installed { build: 2, version: "1".into(), exec: "a".into(), args: vec![], installed_at: String::new() };
        assert_eq!(status(&app(2, false), None), Status::Unavailable);
        assert_eq!(status(&app(2, true), None), Status::NotInstalled);
        assert_eq!(status(&app(2, true), Some(&rec)), Status::Installed);
        assert_eq!(status(&app(3, true), Some(&rec)), Status::UpdateAvailable);
        assert_eq!(status(&app(1, true), Some(&rec)), Status::Installed);
    }

    #[test]
    fn place_targz_and_zip() {
        let d = tempfile::tempdir().unwrap();
        // tar.gz with a nested exec
        let tgz = d.path().join("a.tar.gz");
        {
            let enc = flate2::write::GzEncoder::new(File::create(&tgz).unwrap(), flate2::Compression::fast());
            let mut t = tar::Builder::new(enc);
            let mut h = tar::Header::new_gnu();
            h.set_size(2);
            h.set_mode(0o644);
            h.set_cksum();
            t.append_data(&mut h, "pkg/bin/run", &b"hi"[..]).unwrap();
            t.into_inner().unwrap().finish().unwrap();
        }
        let b = DesktopBuild { url: String::new(), sha256: None, archive: Archive::TarGz, exec: "pkg/bin/run".into(), args: vec![] };
        place(d.path(), "x", &b, &tgz).unwrap();
        let exec = app_dir(d.path(), "x").join("pkg/bin/run");
        assert_eq!(fs::read(&exec).unwrap(), b"hi");
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            assert_eq!(fs::metadata(&exec).unwrap().permissions().mode() & 0o111, 0o111);
        }
        // missing exec is refused and the old install stays
        let bad = DesktopBuild { exec: "nope".into(), ..b.clone() };
        assert!(place(d.path(), "x", &bad, &tgz).is_err());
        assert!(exec.exists());

        // zip-slip entry is refused
        let z = d.path().join("a.zip");
        {
            let mut w = zip::ZipWriter::new(File::create(&z).unwrap());
            w.start_file("../evil", zip::write::SimpleFileOptions::default()).unwrap();
            w.write_all(b"x").unwrap();
            w.finish().unwrap();
        }
        let zb = DesktopBuild { archive: Archive::Zip, exec: "evil".into(), ..b };
        assert!(place(d.path(), "y", &zb, &z).is_err());
        assert!(!d.path().join("apps/evil").exists() && !d.path().join("evil").exists());
    }
}
