//! The sync algorithm of SYNC.md section 5: decide, push, pull, adopt, conflict, GC, crash
//! recovery and the connection test.

use super::head::{Device, Head, Pin, Snapshot, State, SNAPSHOT_FORMAT};
use super::s3::{put_file, Cond, Store, StoreError};
use super::zipstore::{self, FileEntry};
use crate::manifest::Saves;
use chrono::{DateTime, Utc};
use serde::Serialize;
use sha2::{Digest, Sha256};
use std::collections::{BTreeMap, HashSet};
use std::fs::{self, File};
use std::io::Read;
use std::path::{Path, PathBuf};
use std::time::Duration;
use unicode_normalization::UnicodeNormalization;

// ------------------------------------------------------------ errors and results

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum ErrorKind {
    /// Network or 5xx: retry with backoff.
    Offline,
    /// 401/403: "Check your key".
    Forbidden,
    /// head.json from a newer Crow.
    UpdateCrow,
    Other,
}

#[derive(Debug, Clone, Serialize)]
pub struct SyncError {
    pub kind: ErrorKind,
    pub message: String,
}

impl std::fmt::Display for SyncError {
    fn fmt(&self, f: &mut std::fmt::Formatter) -> std::fmt::Result {
        f.write_str(&self.message)
    }
}

fn other(m: impl Into<String>) -> SyncError {
    SyncError { kind: ErrorKind::Other, message: m.into() }
}

impl From<StoreError> for SyncError {
    fn from(e: StoreError) -> Self {
        match e {
            StoreError::Network(m) => SyncError { kind: ErrorKind::Offline, message: format!("Offline – will retry ({m})") },
            StoreError::Forbidden(m) => SyncError { kind: ErrorKind::Forbidden, message: format!("Check your key ({m})") },
            e => other(e.to_string()),
        }
    }
}

impl From<std::io::Error> for SyncError {
    fn from(e: std::io::Error) -> Self {
        other(e.to_string())
    }
}

type R<T> = Result<T, SyncError>;

/// One side of a conflict, for the dialog.
#[derive(Debug, Clone, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Side {
    pub device: String,
    pub time: String,
    pub size: u64,
    pub build: Option<String>,
}

#[derive(Debug, Clone, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ConflictInfo {
    pub stream: String,
    pub name: String,
    pub remote_revision: String,
    pub this: Side,
    pub other: Side,
}

#[derive(Debug, Clone, Serialize, PartialEq)]
#[serde(tag = "kind", rename_all = "camelCase")]
pub enum Outcome {
    Nothing,
    UpToDate,
    Pushed { revision: String },
    Pulled { revision: String },
    Adopted,
    InUse,
    /// Missing here but synced before: ask "Download again / Stop syncing it".
    DeletedHere { name: String },
    Conflict(ConflictInfo),
    Ignored,
    /// Never synced on this device and not confirmed yet (`sync_game_gated`): nothing was done.
    FirstSync,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Resolution {
    KeepThis,
    KeepOther,
    KeepBoth,
    DownloadAgain,
    StopSyncing,
}

// ------------------------------------------------------------ pure decision (section 5 table)

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Action {
    Nothing,
    Push,
    Pull,
    AskDeleted,
    /// Snapshot locally: same sha256 as remote -> ADOPT, else CONFLICT.
    CheckAdopt,
    UpToDate,
}

pub fn decide(local_exists: bool, state_exists: bool, remote_exists: bool, local_changed: bool, remote_changed: bool) -> Action {
    match (local_exists, state_exists, remote_exists) {
        (false, _, false) => Action::Nothing,
        (true, _, false) => Action::Push,
        (false, false, true) => Action::Pull,
        (false, true, true) => Action::AskDeleted,
        (true, false, true) => Action::CheckAdopt,
        (true, true, true) => match (local_changed, remote_changed) {
            (false, false) => Action::UpToDate,
            (true, false) => Action::Push,
            (false, true) => Action::Pull,
            (true, true) => Action::CheckAdopt,
        },
    }
}

/// Retry delays after a network error: 5 s, 15 s, 60 s, then 5 min.
pub fn backoff(attempt: u32) -> Duration {
    Duration::from_secs(match attempt {
        0 => 5,
        1 => 15,
        2 => 60,
        _ => 300,
    })
}

/// `main` for split none, else `w-` + 16 hex of sha256(NFC(name)).
pub fn stream_key(saves: &Saves, folder: &str) -> String {
    if saves.split == "none" {
        return "main".into();
    }
    let nfc: String = folder.nfc().collect();
    format!("w-{}", &hex::encode(Sha256::digest(nfc.as_bytes()))[..16])
}

/// Horizon's `target_folder` rule: letters, digits, space, `-`, `_`; everything else `_`.
pub fn sanitize(s: &str) -> String {
    s.chars().map(|c| if c.is_alphanumeric() || c == ' ' || c == '-' || c == '_' { c } else { '_' }).collect::<String>().trim().to_string()
}

fn valid_folder(name: &str) -> bool {
    const RESERVED: [&str; 22] = ["CON", "PRN", "AUX", "NUL", "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9", "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9"];
    zipstore::safe_name(name) && !name.contains('/') && !name.starts_with('.') && !RESERVED.contains(&name.to_ascii_uppercase().as_str()) && name.len() <= 200
}

// ------------------------------------------------------------ engine

/// One app's saves on this device.
pub struct Game<'a> {
    pub app_id: &'a str,
    pub saves: &'a Saves,
    /// The save root on this device (per-device override already applied).
    pub root: PathBuf,
}

impl Game<'_> {
    pub fn game_id(&self) -> String {
        format!("{}.{}", self.app_id, self.saves.id)
    }
    fn split(&self) -> bool {
        self.saves.split == "folders"
    }
    fn dir(&self, name: &str) -> PathBuf {
        if self.split() {
            self.root.join(name)
        } else {
            self.root.clone()
        }
    }
    fn staging(&self) -> PathBuf {
        self.root.parent().unwrap_or(&self.root).join(".crow-sync")
    }
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, serde::Deserialize)]
pub struct StreamRef {
    pub key: String,
    /// Folder name if known locally (split folders).
    pub folder: Option<String>,
}

pub type ProgressFn = dyn Fn(&str, u64, u64) + Send + Sync;

pub struct Engine<'a> {
    pub store: &'a dyn Store,
    /// User prefix: empty or ending with `/`.
    pub prefix: String,
    pub device: Device,
    /// `<data_dir>/crow`.
    pub data_dir: PathBuf,
    /// Shown in head.json `game.build` and the conflict dialog.
    pub game_build: Option<String>,
    pub now: Box<dyn Fn() -> DateTime<Utc> + Send + Sync + 'a>,
    /// (phase, done, total)
    pub progress: Box<ProgressFn>,
}

enum Step {
    Done(Outcome),
    Retry,
}

struct Lock(#[allow(dead_code)] Option<File>);

/// Exclusive non-blocking OS lock on `<dir>/<lock>` (created if missing). `None` = in use.
pub fn try_lock(dir: &Path, lock: Option<&str>) -> std::io::Result<Option<Option<File>>> {
    let (Some(l), true) = (lock, dir.is_dir()) else { return Ok(Some(None)) };
    let f = fs::OpenOptions::new().create(true).truncate(false).write(true).open(dir.join(l))?;
    match f.try_lock() {
        Ok(()) => Ok(Some(Some(f))),
        Err(fs::TryLockError::WouldBlock) => Ok(None),
        Err(fs::TryLockError::Error(e)) => Err(e),
    }
}

fn rfc3339(t: DateTime<Utc>) -> String {
    t.format("%Y-%m-%dT%H:%M:%SZ").to_string()
}

impl Engine<'_> {
    fn base(&self, g: &Game, key: &str) -> String {
        format!("{}crow/v1/{}/{key}/", self.prefix, g.game_id())
    }
    fn state_path(&self, g: &Game, key: &str) -> PathBuf {
        self.data_dir.join("sync").join(g.game_id()).join(format!("{key}.json"))
    }
    pub fn load_state(&self, g: &Game, key: &str) -> State {
        let value: serde_json::Value = fs::read(self.state_path(g, key)).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default();
        // An override (or HORIZON_HOME change) points at a different save set: ask again.
        if value.get("localRoot").is_some_and(|r| r != &serde_json::json!(g.root)) {
            return State::default();
        }
        serde_json::from_value(value).unwrap_or_default()
    }
    fn save_state(&self, g: &Game, key: &str, s: &State) -> R<()> {
        let p = self.state_path(g, key);
        fs::create_dir_all(p.parent().unwrap())?;
        let tmp = p.with_extension("json.tmp");
        let mut value = serde_json::to_value(s).unwrap();
        value["localRoot"] = serde_json::json!(g.root);
        fs::write(&tmp, serde_json::to_vec_pretty(&value).unwrap())?;
        fs::rename(tmp, p)?;
        Ok(())
    }
    fn cache(&self, name: &str) -> R<PathBuf> {
        let d = self.data_dir.join("cache");
        fs::create_dir_all(&d)?;
        Ok(d.join(name))
    }
    fn files(&self, g: &Game, dir: &Path) -> R<Vec<FileEntry>> {
        Ok(zipstore::list_files(dir, &g.saves.include, &g.saves.exclude)?)
    }

    fn get_head(&self, g: &Game, key: &str) -> R<Option<(Head, String)>> {
        match self.store.get(&format!("{}head.json", self.base(g, key))) {
            Ok((b, etag)) => {
                let h = Head::parse(&b).map_err(|m| SyncError { kind: ErrorKind::UpdateCrow, message: m })?;
                if h.stream != key || h.game_id != g.game_id() {
                    return Err(other("head.json belongs to another stream"));
                }
                Ok(Some((h, etag)))
            }
            Err(StoreError::NotFound) => Ok(None),
            Err(e) => Err(e.into()),
        }
    }

    /// Local folders, remote streams and local state, merged by stream key.
    pub fn streams(&self, g: &Game) -> R<Vec<StreamRef>> {
        if !g.split() {
            return Ok(vec![StreamRef { key: "main".into(), folder: None }]);
        }
        let mut m: BTreeMap<String, Option<String>> = BTreeMap::new();
        if g.root.is_dir() {
            for e in fs::read_dir(&g.root)? {
                let e = e?;
                if let (true, Ok(n)) = (e.file_type()?.is_dir(), e.file_name().into_string()) {
                    if valid_folder(&n) {
                        m.insert(stream_key(g.saves, &n), Some(n));
                    }
                }
            }
        }
        if let Ok(rd) = fs::read_dir(self.data_dir.join("sync").join(g.game_id())) {
            for e in rd.flatten() {
                if let Some(k) = e.file_name().to_str().and_then(|n| n.strip_suffix(".json")) {
                    let f = self.load_state(g, k).folder;
                    m.entry(k.to_string()).or_insert(f);
                }
            }
        }
        let (_, prefixes) = self.store.list(&format!("{}crow/v1/{}/", self.prefix, g.game_id()), Some("/"))?;
        for p in prefixes {
            if let Some(k) = p.trim_end_matches('/').rsplit('/').next() {
                if k.starts_with("w-") {
                    m.entry(k.to_string()).or_insert(None);
                }
            }
        }
        Ok(m.into_iter().map(|(key, folder)| StreamRef { key, folder }).collect())
    }

    /// Syncs every stream of the game; one result per stream.
    pub fn sync_game(&self, g: &Game) -> R<Vec<(StreamRef, R<Outcome>)>> {
        self.recover(g);
        Ok(self.streams(g)?.into_iter().map(|s| {
            let r = self.sync_stream(g, &s);
            (s, r)
        }).collect())
    }

    /// Like `sync_game`, but a stream never synced on this device runs only if its key is in
    /// `approved` (else `Outcome::FirstSync`), and `only` limits the run to one stream key.
    pub fn sync_game_gated(&self, g: &Game, approved: &HashSet<String>, only: Option<&str>) -> R<Vec<(StreamRef, R<Outcome>)>> {
        self.recover(g);
        Ok(self
            .streams(g)?
            .into_iter()
            .filter(|s| only.is_none_or(|k| k == s.key))
            .map(|s| {
                let r = if in_use(&g.dir(s.folder.as_deref().unwrap_or("main")), g.saves.lock.as_deref()) {
                    Ok(Outcome::InUse)
                } else if never_synced(&self.load_state(g, &s.key)) && !approved.contains(&s.key) {
                    self.get_head(g, &s.key).and_then(|head| {
                        let name = self.name_for(g, &s, &State::default(), head.as_ref().map(|h| &h.0))?;
                        Ok(if head.is_none() && self.files(g, &g.dir(&name))?.is_empty() { Outcome::Nothing } else { Outcome::FirstSync })
                    })
                } else {
                    self.sync_stream(g, &s)
                };
                (s, r)
            })
            .collect())
    }

    /// Every save of the game with its size and sync status, without changing anything.
    pub fn worlds(&self, g: &Game) -> R<Vec<World>> {
        let local = local_worlds(g.saves, &g.root)?;
        let mut out = vec![];
        for s in self.streams(g)? {
            let st = self.load_state(g, &s.key);
            let head = self.get_head(g, &s.key)?.map(|h| h.0);
            let mut w = match local.iter().find(|w| w.stream.key == s.key) {
                Some(w) => w.clone(),
                None if head.is_none() => continue, // empty folder or stale state: nothing to show
                None => World {
                    stream: s.clone(),
                    name: s.folder.clone().or_else(|| st.folder.clone()).or_else(|| head.as_ref().map(|h| h.name.clone())).unwrap_or_default(),
                    ..Default::default()
                },
            };
            w.name = self.name_for(g, &s, &st, head.as_ref())?;
            let local_exists = w.files > 0;
            w.remote_size = head.as_ref().map(|h| h.snapshot.size);
            w.remote_device = head.as_ref().map(|h| h.device.name.clone());
            w.status = if st.ignored {
                "ignored"
            } else if in_use(&g.dir(&w.name), g.saves.lock.as_deref()) {
                "inUse"
            } else if never_synced(&st) {
                w.first = Some(match (local_exists, head.is_some()) {
                    (true, false) => "push",
                    (false, _) => "pull",
                    (true, true) => "adopt",
                }.into());
                "neverSynced"
            } else {
                let local_changed = local_exists && st.fingerprint.as_deref() != Some(w.fingerprint.as_str());
                let remote_changed = head.as_ref().is_some_and(|h| Some(&h.revision) != st.last_synced_revision.as_ref());
                match (local_exists, head.is_some(), local_changed, remote_changed) {
                    (false, _, _, _) => "deletedHere",
                    (true, false, _, _) => "localChanges",
                    (_, _, false, false) => "inSync",
                    (_, _, true, false) => "localChanges",
                    (_, _, false, true) => "remoteChanges",
                    (_, _, true, true) => "conflict",
                }
            }
            .into();
            out.push(w);
        }
        Ok(out)
    }

    /// Section 5 for one stream, rerun after a lost race (412).
    pub fn sync_stream(&self, g: &Game, s: &StreamRef) -> R<Outcome> {
        for _ in 0..4 {
            match self.sync_once(g, s) {
                Ok(Step::Done(o)) => return Ok(o),
                Ok(Step::Retry) => continue,
                Err(e) => {
                    if e.kind == ErrorKind::Offline {
                        let mut st = self.load_state(g, &s.key);
                        st.pending = Some("retry".into());
                        let _ = self.save_state(g, &s.key, &st);
                    }
                    return Err(e);
                }
            }
        }
        Err(other("another device keeps writing this save; try again"))
    }

    fn name_for(&self, g: &Game, s: &StreamRef, st: &State, head: Option<&Head>) -> R<String> {
        if !g.split() {
            return Ok("main".into());
        }
        let name = s.folder.clone().or_else(|| st.folder.clone()).or_else(|| head.map(|h| h.name.clone())).ok_or_else(|| other("stream has no name"))?;
        if !valid_folder(&name) || stream_key(g.saves, &name) != s.key {
            return Err(other(format!("refusing unsafe save name {name:?}")));
        }
        Ok(name)
    }

    fn sync_once(&self, g: &Game, s: &StreamRef) -> R<Step> {
        let st = self.load_state(g, &s.key);
        if st.ignored {
            return Ok(Step::Done(Outcome::Ignored));
        }
        let head = self.get_head(g, &s.key)?;
        let name = self.name_for(g, s, &st, head.as_ref().map(|h| &h.0))?;
        let dir = g.dir(&name);
        let Some(lock) = try_lock(&dir, g.saves.lock.as_deref())? else { return Ok(Step::Done(Outcome::InUse)) };
        let lock = Lock(lock);
        let files = self.files(g, &dir)?;
        let fp = zipstore::fingerprint(&files);
        let state_exists = st.last_synced_revision.is_some();
        let local_changed = !files.is_empty() && (!state_exists || st.fingerprint.as_deref() != Some(&fp));
        let remote_changed = head.as_ref().is_some_and(|(h, _)| Some(&h.revision) != st.last_synced_revision.as_ref());
        match decide(!files.is_empty(), state_exists, head.is_some(), local_changed, remote_changed) {
            Action::Nothing => Ok(Step::Done(Outcome::Nothing)),
            Action::UpToDate => {
                if st.pending.is_some() {
                    self.save_state(g, &s.key, &State { pending: None, ..st })?;
                }
                Ok(Step::Done(Outcome::UpToDate))
            }
            Action::AskDeleted => Ok(Step::Done(Outcome::DeletedHere { name })),
            Action::Push => self.push(g, &s.key, &name, files, fp, head, None, lock),
            Action::Pull => {
                let (h, _) = head.unwrap();
                self.pull(g, &s.key, &name, &h, None, lock).map(Step::Done)
            }
            Action::CheckAdopt => {
                let (h, _) = head.unwrap();
                let info = zipstore::snapshot_info(&files)?;
                if info.sha256 == h.snapshot.sha256 {
                    self.save_state(g, &s.key, &State { last_synced_revision: Some(h.revision), last_synced_sha256: Some(info.sha256), fingerprint: Some(fp), folder: Some(name), pending: None, ignored: false })?;
                    return Ok(Step::Done(Outcome::Adopted));
                }
                let newest = files.iter().map(|f| f.mtime_ns).max().unwrap_or(0);
                let local_time = DateTime::<Utc>::from_timestamp((newest / 1_000_000_000) as i64, 0).map(rfc3339).unwrap_or_default();
                Ok(Step::Done(Outcome::Conflict(ConflictInfo {
                    stream: s.key.clone(),
                    name,
                    remote_revision: h.revision.clone(),
                    this: Side { device: self.device.name.clone(), time: local_time, size: info.size, build: self.game_build.clone() },
                    other: Side { device: h.device.name.clone(), time: h.created_at.clone(), size: h.snapshot.size, build: h.game_build() },
                })))
            }
        }
    }

    #[allow(clippy::too_many_arguments)]
    fn push(&self, g: &Game, key: &str, name: &str, files: Vec<FileEntry>, fp: String, head: Option<(Head, String)>, pin: Option<Pin>, lock: Lock) -> R<Step> {
        if pin.is_some() && head.as_ref().is_some_and(|(h, _)| h.pinned.len() >= 5) {
            return Err(other("5 older versions are already kept. Delete one under Older versions first."));
        }
        let rev = uuid::Uuid::new_v4().to_string();
        let cache = self.cache(&format!("{rev}.zip"))?;
        (self.progress)("Preparing", 0, 0);
        let info = zipstore::write_snapshot_file(&files, &cache);
        drop(lock);
        let info = info?;
        let base = self.base(g, key);
        let snap_key = format!("{base}snapshots/{rev}.zip");
        let up = put_file(self.store, &snap_key, &cache, &Cond::IfNoneMatch, &mut |d| (self.progress)("Uploading", d, info.size));
        let _ = fs::remove_file(&cache);
        up?;
        let now = rfc3339((self.now)());
        let (old, etag) = match head {
            Some((h, e)) => (Some(h), Some(e)),
            None => (None, None),
        };
        let mut history = vec![rev.clone()];
        history.extend(old.as_ref().map(|h| h.history.clone()).unwrap_or_default());
        history.truncate(5);
        let mut pinned = old.as_ref().map(|h| h.pinned.clone()).unwrap_or_default();
        pinned.extend(pin);
        let new = Head {
            format: 1,
            game_id: g.game_id(),
            stream: key.to_string(),
            name: name.to_string(),
            revision: rev.clone(),
            parent: old.as_ref().map(|h| h.revision.clone()),
            device: self.device.clone(),
            created_at: now,
            snapshot: Snapshot { key: format!("snapshots/{rev}.zip"), format: SNAPSHOT_FORMAT.into(), sha256: info.sha256.clone(), size: info.size, files: info.files, extra: Default::default() },
            encryption: serde_json::Value::Null,
            game: self.game_build.as_ref().map(|b| serde_json::json!({ "build": b })),
            history,
            pinned,
            extra: old.map(|h| h.extra).unwrap_or_default(),
        };
        let cond = etag.map_or(Cond::IfNoneMatch, Cond::IfMatch);
        match self.store.put(&format!("{base}head.json"), serde_json::to_vec_pretty(&new).unwrap(), &cond) {
            Ok(_) => {
                self.save_state(g, key, &State { last_synced_revision: Some(rev.clone()), last_synced_sha256: Some(info.sha256), fingerprint: Some(fp), folder: Some(name.into()), pending: None, ignored: false })?;
                self.gc(&base, &new);
                Ok(Step::Done(Outcome::Pushed { revision: rev }))
            }
            Err(StoreError::Precondition) => {
                let _ = self.store.delete(&snap_key);
                Ok(Step::Retry)
            }
            Err(e) => {
                let _ = self.store.delete(&snap_key);
                Err(e.into())
            }
        }
    }

    /// Downloads, verifies, backs up, extracts to staging and swaps. `only` = (revision, size) for a
    /// pinned revision (no sha256 known: zip CRCs protect it); `into` = another folder (Keep both).
    fn pull_into(&self, g: &Game, key: &str, name: &str, h: &Head, only: Option<(&str, u64)>, lock: Lock, backup: bool) -> R<String> {
        let (rev, snap_key) = match only {
            Some((r, _)) => (r.to_string(), format!("snapshots/{r}.zip")),
            None => (h.revision.clone(), h.snapshot.key.clone()),
        };
        if !zipstore::safe_name(&snap_key) {
            return Err(other("bad snapshot key"));
        }
        let cache = self.cache(&format!("dl-{rev}.zip"))?;
        let total = only.map_or(h.snapshot.size, |o| o.1);
        let res = (|| -> R<()> {
            self.store.get_to_file(&format!("{}{snap_key}", self.base(g, key)), &cache, &mut |d| (self.progress)("Downloading", d, total))?;
            (self.progress)("Verifying", total, total);
            let size = fs::metadata(&cache)?.len();
            if size != total {
                return Err(other("downloaded save has the wrong size; refusing it"));
            }
            if only.is_none() && sha256_file(&cache)? != h.snapshot.sha256 {
                return Err(other("downloaded save failed its checksum; refusing it"));
            }
            let dir = g.dir(name);
            let old_files = self.files(g, &dir)?;
            if backup && !old_files.is_empty() {
                self.backup(g, key, &old_files)?;
            }
            let staging = g.staging();
            fs::create_dir_all(&staging)?;
            let new = staging.join(format!("new-{rev}"));
            if new.exists() {
                fs::remove_dir_all(&new)?;
            }
            let entries = zipstore::extract_snapshot(&cache, &new, &g.saves.include, &g.saves.exclude).inspect_err(|_| {
                let _ = fs::remove_dir_all(&new);
            })?;
            (self.progress)("Installing", total, total);
            if g.split() {
                fs::create_dir_all(&g.root)?;
                let old = staging.join(format!("old-{rev}"));
                let marker = staging.join(format!("old-{rev}.world"));
                fs::write(&marker, name)?;
                if dir.exists() {
                    #[cfg(windows)]
                    drop(lock);
                    fs::rename(&dir, &old)?;
                }
                fs::rename(&new, &dir)?;
                let _ = fs::remove_dir_all(&old);
                let _ = fs::remove_file(&marker);
            } else {
                let keep: HashSet<&str> = entries.iter().map(|e| e.name.as_str()).collect();
                for e in &entries {
                    let t = dir.join(&e.name);
                    fs::create_dir_all(t.parent().unwrap())?;
                    fs::rename(new.join(&e.name), t)?; // MoveFileEx REPLACE_EXISTING on Windows
                }
                for f in old_files.iter().filter(|f| !keep.contains(f.rel.as_str())) {
                    let _ = fs::remove_file(&f.path);
                }
                let _ = fs::remove_dir_all(&new);
            }
            Ok(())
        })();
        #[cfg(not(windows))]
        drop(lock); // held through the swap on Unix
        let _ = fs::remove_file(&cache);
        res.map(|_| rev)
    }

    fn pull(&self, g: &Game, key: &str, name: &str, h: &Head, only: Option<(&str, u64)>, lock: Lock) -> R<Outcome> {
        let rev = self.pull_into(g, key, name, h, only, lock, true)?;
        let fp = zipstore::fingerprint(&self.files(g, &g.dir(name))?);
        let st = if only.is_some() {
            // restored an older version: count it as a local change so the next sync pushes it
            State { last_synced_revision: Some(h.revision.clone()), last_synced_sha256: Some(h.snapshot.sha256.clone()), fingerprint: None, folder: Some(name.into()), pending: None, ignored: false }
        } else {
            State { last_synced_revision: Some(rev.clone()), last_synced_sha256: Some(h.snapshot.sha256.clone()), fingerprint: Some(fp), folder: Some(name.into()), pending: None, ignored: false }
        };
        self.save_state(g, key, &st)?;
        Ok(Outcome::Pulled { revision: rev })
    }

    fn backup(&self, g: &Game, key: &str, files: &[FileEntry]) -> R<()> {
        let d = self.data_dir.join("sync-backups").join(g.game_id()).join(key);
        let stamp = (self.now)().format("%Y%m%dT%H%M%SZ");
        let mut p = d.join(format!("{stamp}.zip"));
        let mut n = 1;
        while p.exists() {
            n += 1;
            p = d.join(format!("{stamp}-{n}.zip"));
        }
        zipstore::write_snapshot_file(files, &p)?;
        let mut all: Vec<PathBuf> = fs::read_dir(&d)?.flatten().map(|e| e.path()).filter(|p| p.extension().is_some_and(|e| e == "zip")).collect();
        all.sort();
        for old in all.iter().rev().skip(3) {
            let _ = fs::remove_file(old);
        }
        Ok(())
    }

    /// Delete snapshots not in history[0..3] or pinned and older than 1 hour. Errors are ignored.
    fn gc(&self, base: &str, h: &Head) {
        let keep: HashSet<&str> = h.history.iter().take(3).map(String::as_str).chain(h.pinned.iter().map(|p| p.revision.as_str())).collect();
        let Ok((objs, _)) = self.store.list(&format!("{base}snapshots/"), None) else { return };
        let now = (self.now)();
        for o in objs {
            let rev = o.key.rsplit('/').next().unwrap_or("").trim_end_matches(".zip");
            let old = o.last_modified.is_some_and(|t| now - t >= chrono::Duration::hours(1));
            if !keep.contains(rev) && old {
                let _ = self.store.delete(&o.key);
            }
        }
    }

    /// Applies the user's choice for a conflict or a stream deleted here.
    pub fn resolve(&self, g: &Game, s: &StreamRef, choice: Resolution, remote_revision: Option<&str>) -> R<Outcome> {
        let mut st = self.load_state(g, &s.key);
        if choice == Resolution::StopSyncing {
            st.ignored = true;
            self.save_state(g, &s.key, &st)?;
            return Ok(Outcome::Ignored);
        }
        let Some((h, etag)) = self.get_head(g, &s.key)? else { return self.sync_stream(g, s) };
        if remote_revision.is_some_and(|r| r != h.revision) {
            // the remote moved on while the dialog was open: decide again
            return self.sync_stream(g, s);
        }
        let name = self.name_for(g, s, &st, Some(&h))?;
        let dir = g.dir(&name);
        let Some(lock) = try_lock(&dir, g.saves.lock.as_deref())? else { return Ok(Outcome::InUse) };
        let lock = Lock(lock);
        match choice {
            Resolution::KeepOther | Resolution::DownloadAgain => self.pull(g, &s.key, &name, &h, None, lock),
            Resolution::KeepThis => self.keep_this(g, s, &name, h, etag, lock),
            Resolution::KeepBoth => {
                if !g.split() {
                    return Err(other("Keep both needs one folder per save; choose Keep this or Keep other"));
                }
                let date = DateTime::parse_from_rfc3339(&h.created_at).map(|d| d.format("%Y-%m-%d").to_string()).unwrap_or_default();
                let base_name = format!("{name} ({} {date})", sanitize(&h.device.name));
                let mut copy = base_name.clone();
                let mut n = 1;
                while g.root.join(&copy).exists() {
                    n += 1;
                    copy = format!("{base_name} ({n})");
                }
                if !valid_folder(&copy) {
                    return Err(other("cannot make a name for the copy"));
                }
                self.pull_into(g, &s.key, &copy, &h, None, Lock(None), false)?;
                // the user chose this copy, so its first push needs no extra confirmation
                self.save_state(g, &stream_key(g.saves, &copy), &State { folder: Some(copy.clone()), pending: Some("push".into()), ..Default::default() })?;
                self.keep_this(g, s, &name, h, etag, lock)
            }
            Resolution::StopSyncing => unreachable!(),
        }
    }

    fn keep_this(&self, g: &Game, s: &StreamRef, name: &str, h: Head, etag: String, lock: Lock) -> R<Outcome> {
        let files = self.files(g, &g.dir(name))?;
        if files.is_empty() {
            return Err(other("nothing to keep on this device"));
        }
        let fp = zipstore::fingerprint(&files);
        let pin = Pin { revision: h.revision.clone(), reason: "conflict".into(), device: h.device.name.clone(), created_at: h.created_at.clone(), size: h.snapshot.size, extra: Default::default() };
        match self.push(g, &s.key, name, files, fp, Some((h, etag)), Some(pin), lock)? {
            Step::Done(o) => Ok(o),
            Step::Retry => self.sync_stream(g, s),
        }
    }

    /// PULL of a pinned revision, then a sync that pushes it as the new head.
    pub fn restore(&self, g: &Game, s: &StreamRef, revision: &str) -> R<Outcome> {
        let st = self.load_state(g, &s.key);
        let (h, _) = self.get_head(g, &s.key)?.ok_or_else(|| other("no remote save"))?;
        let pin = h.pinned.iter().find(|p| p.revision == revision).ok_or_else(|| other("that version is not kept any more"))?.clone();
        let name = self.name_for(g, s, &st, Some(&h))?;
        let dir = g.dir(&name);
        let Some(lock) = try_lock(&dir, g.saves.lock.as_deref())? else { return Ok(Outcome::InUse) };
        self.pull(g, &s.key, &name, &h, Some((&pin.revision, pin.size)), Lock(lock))?;
        self.sync_stream(g, &StreamRef { key: s.key.clone(), folder: Some(name) })
    }

    /// Removes a pin (conditional head write), then GC.
    pub fn unpin(&self, g: &Game, s: &StreamRef, revision: &str) -> R<()> {
        for _ in 0..3 {
            let (mut h, etag) = self.get_head(g, &s.key)?.ok_or_else(|| other("no remote save"))?;
            h.pinned.retain(|p| p.revision != revision);
            match self.store.put(&format!("{}head.json", self.base(g, &s.key)), serde_json::to_vec_pretty(&h).unwrap(), &Cond::IfMatch(etag)) {
                Ok(_) => {
                    self.gc(&self.base(g, &s.key), &h);
                    return Ok(());
                }
                Err(StoreError::Precondition) => continue,
                Err(e) => return Err(e.into()),
            }
        }
        Err(other("another device keeps writing this save; try again"))
    }

    /// Remote heads of the game (for "Older versions").
    pub fn head(&self, g: &Game, key: &str) -> R<Option<Head>> {
        Ok(self.get_head(g, key)?.map(|(h, _)| h))
    }

    /// Crash recovery: put back `old-*` whose world is missing, delete leftover `new-*`.
    pub fn recover(&self, g: &Game) {
        let staging = g.staging();
        let Ok(rd) = fs::read_dir(&staging) else { return };
        for e in rd.flatten() {
            let n = e.file_name().to_string_lossy().to_string();
            let p = e.path();
            if n.starts_with("new-") {
                let _ = fs::remove_dir_all(&p);
            } else if n.starts_with("old-") && p.is_dir() {
                let marker = staging.join(format!("{n}.world"));
                match fs::read_to_string(&marker) {
                    Ok(world) if valid_folder(&world) && !g.root.join(&world).exists() => {
                        let _ = fs::rename(&p, g.root.join(&world));
                    }
                    Ok(_) => {
                        let _ = fs::remove_dir_all(&p);
                    }
                    Err(_) => {} // unknown origin: leave it for a human
                }
                let _ = fs::remove_file(marker);
            }
        }
    }
}

/// Not synced on this device yet and not waiting on an approved first sync (a pending retry or a
/// Keep both copy counts as approved).
fn never_synced(st: &State) -> bool {
    st.last_synced_revision.is_none() && st.pending.is_none() && !st.ignored
}

/// One save (a world, or `main` for `split: none`) for the app page.
#[derive(Debug, Clone, Default, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct World {
    pub stream: StreamRef,
    pub name: String,
    /// Bytes of the synced files only (excludes `session.lock`, `*_new`...).
    pub size: u64,
    pub files: usize,
    /// Newest synced file, RFC 3339.
    pub modified: Option<String>,
    /// `local` (no bucket asked), `inSync`, `localChanges`, `remoteChanges`, `conflict`,
    /// `neverSynced`, `inUse`, `deletedHere` or `ignored`.
    pub status: String,
    /// For `neverSynced`: `push`, `pull` or `adopt` (if identical, else the conflict dialog).
    pub first: Option<String>,
    pub remote_size: Option<u64>,
    pub remote_device: Option<String>,
    #[serde(skip)]
    pub fingerprint: String,
}

/// The save folder must exist and be a folder.
pub fn check_root(root: &Path) -> Result<(), String> {
    match fs::metadata(root) {
        Ok(m) if m.is_dir() => Ok(()),
        Ok(_) => Err(format!("{} is not a folder", root.display())),
        Err(_) => Err(format!("{} does not exist", root.display())),
    }
}

/// Local saves under `root` with synced files, sorted by name. Read only: no lock file is created.
pub fn local_worlds(saves: &Saves, root: &Path) -> std::io::Result<Vec<World>> {
    let mut dirs = vec![];
    if saves.split == "none" {
        dirs.push(("main".to_string(), root.to_path_buf()));
    } else if root.is_dir() {
        for e in fs::read_dir(root)? {
            let e = e?;
            if let (true, Ok(n)) = (e.file_type()?.is_dir(), e.file_name().into_string()) {
                if valid_folder(&n) {
                    dirs.push((n, e.path()));
                }
            }
        }
    }
    let mut out = vec![];
    for (name, dir) in dirs {
        let files = zipstore::list_files(&dir, &saves.include, &saves.exclude)?;
        let busy = in_use(&dir, saves.lock.as_deref());
        if files.is_empty() && !busy {
            continue;
        }
        let newest = files.iter().map(|f| f.mtime_ns).max().unwrap_or(0);
        out.push(World {
            stream: StreamRef { key: stream_key(saves, &name), folder: (saves.split != "none").then(|| name.clone()) },
            size: files.iter().map(|f| f.size).sum(),
            files: files.len(),
            modified: DateTime::<Utc>::from_timestamp((newest / 1_000_000_000) as i64, 0).map(rfc3339),
            status: if busy { "inUse" } else { "local" }.into(),
            fingerprint: zipstore::fingerprint(&files),
            name,
            ..Default::default()
        });
    }
    out.sort_by(|a, b| a.name.cmp(&b.name));
    Ok(out)
}

/// True if another process holds the OS lock on `<dir>/<lock>`. Opens the file read only and never
/// creates it (a missing lock file means nobody has the world open).
pub fn in_use(dir: &Path, lock: Option<&str>) -> bool {
    let Some(lock) = lock else { return false };
    let f = match File::open(dir.join(lock)) {
        Ok(f) => f,
        Err(e) => return e.kind() != std::io::ErrorKind::NotFound,
    };
    // A permission or unsupported-lock error must never make a world look safe to sync.
    f.try_lock().is_err()
}

pub fn sha256_file(p: &Path) -> std::io::Result<String> {
    let mut f = File::open(p)?;
    let (mut h, mut buf) = (Sha256::new(), vec![0u8; 1 << 20]);
    loop {
        let k = f.read(&mut buf)?;
        if k == 0 {
            return Ok(hex::encode(h.finalize()));
        }
        h.update(&buf[..k]);
    }
}

/// The required connection test (section 5): conditional writes must work, else sync stays off.
pub fn test_connection(store: &dyn Store, prefix: &str, device_id: &str) -> Result<(), String> {
    let key = format!("{prefix}crow/v1/.probe/{device_id}");
    let unsafe_msg = "This storage does not support safe writes. Sync stays off.";
    let fail = |step: &str, e: StoreError| match e {
        StoreError::Forbidden(m) => format!("Check your key: {step} was refused ({m})"),
        StoreError::Network(m) => format!("Cannot reach the storage: {m}"),
        e => format!("{step} failed: {e}"),
    };
    let _ = store.delete(&key);
    store.put(&key, b"crow probe".to_vec(), &Cond::IfNoneMatch).map_err(|e| fail("upload", e))?;
    let r = (|| {
        match store.put(&key, b"crow probe".to_vec(), &Cond::IfNoneMatch) {
            Err(StoreError::Precondition) => {}
            Ok(_) => return Err(unsafe_msg.to_string()),
            Err(e) => return Err(fail("second upload", e)),
        }
        match store.put(&key, b"crow probe".to_vec(), &Cond::IfMatch("\"0000\"".into())) {
            Err(StoreError::Precondition) => {}
            Ok(_) => return Err(unsafe_msg.to_string()),
            Err(e) => return Err(fail("conditional upload", e)),
        }
        store.get(&key).map_err(|e| fail("download", e))?;
        store.list(&format!("{prefix}crow/v1/.probe/"), None).map_err(|e| fail("list", e))?;
        Ok(())
    })();
    let d = store.delete(&key).map_err(|e| fail("delete", e));
    r.and(d)
}
