//! `apps.json` model (shared with iOS) plus the desktop extension, and loading with
//! remote -> cache -> bundled fallback.

use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

pub const DEFAULT_MANIFEST_URL: &str = "https://raw.githubusercontent.com/Worrcc/crow-lc/main/apps.json";

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Manifest {
    pub schema: u32,
    pub apps: Vec<App>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct App {
    pub id: String,
    pub name: String,
    #[serde(default)]
    pub developer: String,
    #[serde(default)]
    pub summary: String,
    #[serde(default)]
    pub description: String,
    #[serde(default)]
    pub screenshots: Vec<String>,
    pub version: String,
    pub build: u64,
    #[serde(default, rename = "bundleID")]
    pub bundle_id: String,
    #[serde(default)]
    pub ipa: String,
    #[serde(default)]
    pub size: Option<u64>,
    #[serde(default)]
    pub changelog: String,
    #[serde(default)]
    pub icon: String,
    /// Desktop extension (ignored by iOS): downloads per platform (`linux`, `windows`, `macos`).
    #[serde(default)]
    pub desktop: BTreeMap<String, DesktopBuild>,
    #[serde(default)]
    pub saves: Option<Saves>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum Archive {
    #[serde(rename = "zip")]
    Zip,
    #[serde(rename = "tar.gz")]
    TarGz,
    #[serde(rename = "none")]
    None,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DesktopBuild {
    pub url: String,
    #[serde(default)]
    pub sha256: Option<String>,
    pub archive: Archive,
    /// Path of the program to start, relative to the app folder, `/`-separated.
    pub exec: String,
    #[serde(default)]
    pub args: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Saves {
    pub id: String,
    /// `folders` or `none`.
    pub split: String,
    #[serde(default)]
    pub lock: Option<String>,
    #[serde(default = "all")]
    pub include: Vec<String>,
    #[serde(default)]
    pub exclude: Vec<String>,
    #[serde(default)]
    pub paths: BTreeMap<String, String>,
}

fn all() -> Vec<String> {
    vec!["**".into()]
}

/// `linux`, `windows` or `macos`.
pub fn platform() -> &'static str {
    if cfg!(target_os = "windows") {
        "windows"
    } else if cfg!(target_os = "macos") {
        "macos"
    } else {
        "linux"
    }
}

impl App {
    pub fn desktop_build(&self) -> Option<&DesktopBuild> {
        self.desktop.get(platform())
    }
}

impl Saves {
    pub fn valid(&self) -> bool {
        (1..=32).contains(&self.id.len())
            && self.id.bytes().all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-')
            && (self.split == "folders" || self.split == "none")
    }

    /// This platform's save folder: the per-device override if set, else the manifest path with
    /// `$HORIZON_HOME` honoured. `None` if the manifest has no path for this system.
    pub fn root_for(&self, override_path: Option<&str>) -> Option<PathBuf> {
        resolve_root(self.paths.get(platform())?, override_path, std::env::var_os("HORIZON_HOME").as_deref())
    }

    /// This platform's save folder with `{data}` / `{home}` expanded.
    pub fn local_root(&self) -> Option<PathBuf> {
        expand(self.paths.get(platform())?)
    }
}

/// `override_path` (expanded) if not empty; else `template`, where a leading `{data}/horizon` becomes
/// `horizon_home` when that is set, because Horizon itself uses `$HORIZON_HOME` as its game home.
pub fn resolve_root(template: &str, override_path: Option<&str>, horizon_home: Option<&std::ffi::OsStr>) -> Option<PathBuf> {
    if let Some(o) = override_path.map(str::trim).filter(|o| !o.is_empty()) {
        return expand(o);
    }
    if let (Some(h), Some(rest)) = (horizon_home.filter(|h| !h.is_empty()), template.strip_prefix("{data}/horizon")) {
        if rest.is_empty() || rest.starts_with('/') {
            return Some(rest.split('/').filter(|s| !s.is_empty()).fold(PathBuf::from(h), |p, s| p.join(s)));
        }
    }
    expand(template)
}

/// Expands `{data}` (`dirs::data_dir()`) and `{home}`; `/` separators are fine on every OS.
pub fn expand(t: &str) -> Option<PathBuf> {
    let (base, rest) = if let Some(r) = t.strip_prefix("{data}") {
        (dirs::data_dir()?, r)
    } else if let Some(r) = t.strip_prefix("{home}") {
        (dirs::home_dir()?, r)
    } else {
        return Some(PathBuf::from(t));
    };
    Some(rest.split('/').filter(|s| !s.is_empty()).fold(base, |p, s| p.join(s)))
}

pub fn parse(b: &[u8]) -> Result<Manifest, String> {
    let m: Manifest = serde_json::from_slice(b).map_err(|e| format!("bad apps.json: {e}"))?;
    if m.schema != 1 {
        return Err(format!("apps.json schema {} is not supported; update Crow", m.schema));
    }
    Ok(m)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Source {
    Remote,
    Cache,
    Bundled,
}

/// Remote URL, then the cached copy, then the copy built into Crow.
pub fn load(url: &str, cache: &Path, bundled: &str) -> (Manifest, Source, Option<String>) {
    let remote = reqwest::blocking::Client::builder()
        .timeout(std::time::Duration::from_secs(15))
        .build()
        .map_err(|e| e.to_string())
        .and_then(|c| c.get(url).send().map_err(|e| e.to_string()))
        .and_then(|r| r.error_for_status().map_err(|e| e.to_string()))
        .and_then(|r| r.bytes().map_err(|e| e.to_string()))
        .and_then(|b| parse(&b).map(|m| (m, b)));
    match remote {
        Ok((m, b)) => {
            if let Some(p) = cache.parent() {
                let _ = std::fs::create_dir_all(p);
            }
            let _ = std::fs::write(cache, &b);
            (m, Source::Remote, None)
        }
        Err(e) => match std::fs::read(cache).map_err(|e| e.to_string()).and_then(|b| parse(&b)) {
            Ok(m) => (m, Source::Cache, Some(e)),
            Err(_) => (parse(bundled.as_bytes()).unwrap_or(Manifest { schema: 1, apps: vec![] }), Source::Bundled, Some(e)),
        },
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_repo_manifest_and_extension() {
        let m = parse(include_bytes!("../../../../apps.json")).unwrap();
        assert!(m.apps.iter().any(|a| a.id == "minecraft-horizon"));
        let j = r#"{"schema":1,"apps":[{"id":"t","name":"T","version":"1.0","build":3,
          "desktop":{"linux":{"url":"https://x/t.tar.gz","archive":"tar.gz","exec":"t/bin/t","args":["--x"]},
                     "windows":{"url":"https://x/t.zip","sha256":"ab","archive":"zip","exec":"t/t.exe"}},
          "saves":{"id":"progress","split":"none","include":["progress.json"],"exclude":[],
                   "paths":{"ios":"Documents","linux":"{home}/crow-test-saves","windows":"{home}/crow-test-saves","macos":"{home}/crow-test-saves"}},
          "unknownKey":1}]}"#;
        let m = parse(j.as_bytes()).unwrap();
        let a = &m.apps[0];
        assert_eq!(a.desktop["linux"].archive, Archive::TarGz);
        assert_eq!(a.desktop["windows"].sha256.as_deref(), Some("ab"));
        assert!(a.saves.as_ref().unwrap().valid());
        assert!(a.saves.as_ref().unwrap().local_root().unwrap().ends_with("crow-test-saves"));
    }

    #[test]
    fn external_install_root() {
        use std::ffi::OsStr;
        let data = dirs::data_dir().unwrap();
        let home = dirs::home_dir().unwrap();
        let t = "{data}/horizon/saves";
        assert_eq!(resolve_root(t, None, None).unwrap(), data.join("horizon").join("saves"));
        assert_eq!(resolve_root("{home}/crow-test-saves", None, None).unwrap(), home.join("crow-test-saves"));
        // $HORIZON_HOME replaces the game home, also with a trailing slash in the env value
        assert_eq!(resolve_root(t, None, Some(OsStr::new("/opt/hz"))).unwrap(), PathBuf::from("/opt/hz").join("saves"));
        assert_eq!(resolve_root(t, None, Some(OsStr::new(""))).unwrap(), data.join("horizon").join("saves"));
        // but only for Horizon's folder
        assert_eq!(resolve_root("{data}/horizonx/saves", None, Some(OsStr::new("/opt/hz"))).unwrap(), data.join("horizonx").join("saves"));
        assert_eq!(resolve_root("{home}/crow-test-saves", None, Some(OsStr::new("/opt/hz"))).unwrap(), home.join("crow-test-saves"));
        // the per-app override wins over both
        assert_eq!(resolve_root(t, Some(" /srv/worlds "), Some(OsStr::new("/opt/hz"))).unwrap(), PathBuf::from("/srv/worlds"));
        assert_eq!(resolve_root(t, Some("{home}/w"), None).unwrap(), home.join("w"));
        assert_eq!(resolve_root(t, Some("  "), None).unwrap(), data.join("horizon").join("saves"));
        // no path for this system = not syncable
        let s: Saves = serde_json::from_str(r#"{"id":"w","split":"folders","paths":{"ios":"Documents/saves"}}"#).unwrap();
        assert!(s.root_for(Some("/x")).is_none());
    }

    #[test]
    fn fallback_order() {
        let d = tempfile::tempdir().unwrap();
        let cache = d.path().join("apps.json");
        let bundled = r#"{"schema":1,"apps":[{"id":"b","name":"B","version":"1","build":1}]}"#;
        let (m, s, err) = load("http://127.0.0.1:9/apps.json", &cache, bundled);
        assert_eq!((s, m.apps[0].id.as_str()), (Source::Bundled, "b"));
        assert!(err.is_some());
        std::fs::write(&cache, r#"{"schema":1,"apps":[{"id":"c","name":"C","version":"1","build":1}]}"#).unwrap();
        let (m, s, _) = load("http://127.0.0.1:9/apps.json", &cache, bundled);
        assert_eq!((s, m.apps[0].id.as_str()), (Source::Cache, "c"));
    }
}
