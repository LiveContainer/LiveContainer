#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]
//! Crow desktop: Tauri commands around crow-core. All network and disk work runs on plain
//! threads (crow-core is blocking); the UI gets `changed`, `download` and `sync-progress` events.

use crow_core::install::{self, InstallDb, Phase};
use crow_core::manifest::{self, App, Manifest, Source};
use crow_core::sync::engine::{self, ConflictInfo, Engine, ErrorKind, Game, Outcome, Resolution, StreamRef};
use crow_core::sync::head::Device;
use crow_core::sync::s3::{HttpStore, S3Config};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::{BTreeMap, HashMap, HashSet};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::sync::{Arc, Mutex};
use tauri::{AppHandle, Emitter, Manager, State};

const BUNDLED: &str = include_str!("../../../apps.json");
const KEYRING_SERVICE: &str = "crow.sync";

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
struct AppSync {
    enabled: bool,
    /// Per-device override of `saves.paths.<platform>`.
    path: Option<String>,
    /// For an app installed outside Crow: program and arguments to start it (empty = no Play).
    launch: String,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
struct SyncSettings {
    endpoint: String,
    region: String,
    bucket: String,
    prefix: String,
    device_name: String,
    device_id: String,
    /// Set only after a passing connection test.
    enabled: bool,
    apps: BTreeMap<String, AppSync>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
struct Settings {
    manifest_url: String,
    sync: SyncSettings,
}

impl Settings {
    fn path() -> PathBuf {
        crow_core::crow_dir().join("settings.json")
    }
    fn load() -> Settings {
        let mut s: Settings = std::fs::read(Self::path()).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default();
        if s.manifest_url.is_empty() {
            s.manifest_url = manifest::DEFAULT_MANIFEST_URL.into();
        }
        if s.sync.device_id.is_empty() {
            s.sync.device_id = uuid::Uuid::new_v4().to_string();
        }
        if s.sync.device_name.is_empty() {
            s.sync.device_name = hostname();
        }
        if s.sync.region.is_empty() {
            s.sync.region = "auto".into();
        }
        s
    }
    fn save(&self) -> Result<(), String> {
        let p = Self::path();
        std::fs::create_dir_all(p.parent().unwrap()).map_err(|e| e.to_string())?;
        std::fs::write(&p, serde_json::to_vec_pretty(self).unwrap()).map_err(|e| e.to_string())
    }
}

fn hostname() -> String {
    std::env::var("COMPUTERNAME")
        .ok()
        .or_else(|| std::fs::read_to_string("/etc/hostname").ok())
        .or_else(|| std::process::Command::new("hostname").output().ok().and_then(|o| String::from_utf8(o.stdout).ok()))
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| format!("{} computer", manifest::platform()))
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
struct Badge {
    /// synced | offline | inUse | conflict | error | syncing
    state: String,
    text: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
struct Pending {
    app_id: String,
    app_name: String,
    stream: StreamRef,
    /// conflict | deleted
    kind: String,
    conflict: Option<ConflictInfo>,
    name: String,
}

#[derive(Default)]
struct Inner {
    settings: Settings,
    manifest: Option<Manifest>,
    source: Option<Source>,
    manifest_error: Option<String>,
    download: Option<(String, Arc<AtomicBool>)>,
    running: HashSet<String>,
    badges: HashMap<String, Badge>,
    pending: Vec<Pending>,
    /// Cached so `state()` never waits on the OS keyring.
    has_keys: bool,
    /// (app id, stream key) whose first sync the user confirmed in this session.
    // shortcut: kept in memory only, so a first sync that did not finish asks again after a restart
    approved: HashSet<(String, String)>,
}

struct Shared {
    inner: Mutex<Inner>,
    /// One sync at a time.
    sync_gate: Mutex<()>,
    retry_attempt: AtomicU32,
    retry_scheduled: AtomicBool,
}

type S<'a> = State<'a, Arc<Shared>>;

fn keyring(user: &str) -> Result<keyring::Entry, String> {
    keyring::Entry::new(KEYRING_SERVICE, user).map_err(|e| format!("OS keyring: {e}"))
}

fn secrets() -> Option<(String, String)> {
    Some((keyring("access-key-id").ok()?.get_password().ok()?, keyring("secret-access-key").ok()?.get_password().ok()?))
}

fn store_from(s: &SyncSettings) -> Result<HttpStore, String> {
    let (access_key, secret) = secrets().ok_or("Enter the access key ID and secret first")?;
    HttpStore::new(S3Config { endpoint: s.endpoint.clone(), region: s.region.clone(), bucket: s.bucket.clone(), access_key, secret })
}

fn prefix_of(s: &SyncSettings) -> String {
    let p = s.prefix.trim().trim_matches('/');
    if p.is_empty() {
        String::new()
    } else {
        format!("{p}/")
    }
}

/// The app's save folder on this device: per-app override, else the manifest path ($HORIZON_HOME honoured).
fn save_root(a: &App, cfg: Option<&AppSync>) -> Option<PathBuf> {
    a.saves.as_ref().filter(|s| s.valid())?.root_for(cfg.and_then(|c| c.path.as_deref()))
}

fn changed(app: &AppHandle) {
    let _ = app.emit("changed", ());
}

// ------------------------------------------------------------------ state for the UI

#[tauri::command]
fn state(st: S) -> Value {
    let g = st.inner.lock().unwrap();
    let db = InstallDb::load(&crow_core::crow_dir());
    let apps: Vec<Value> = g
        .manifest
        .as_ref()
        .map(|m| {
            m.apps
                .iter()
                .map(|a| {
                    let rec = db.apps.get(&a.id);
                    let sync = g.settings.sync.apps.get(&a.id).cloned().unwrap_or_default();
                    let root = save_root(a, Some(&sync));
                    json!({
                        "app": a,
                        "status": install::status(a, rec),
                        "installed": rec,
                        "running": g.running.contains(&a.id),
                        "hasSaves": a.saves.as_ref().is_some_and(|s| s.valid()),
                        // a save folder for this system: the app can sync even when Crow did not install it
                        "syncable": root.is_some(),
                        "saveRootExists": root.as_ref().is_some_and(|r| r.is_dir()),
                        "savePath": root.map(|p| p.display().to_string()),
                        "sync": sync,
                        "badge": g.badges.get(&a.id),
                    })
                })
                .collect()
        })
        .unwrap_or_default();
    json!({
        "platform": manifest::platform(),
        "apps": apps,
        "source": g.source,
        "manifestError": g.manifest_error,
        "settings": g.settings,
        "hasKeys": g.has_keys,
        "download": g.download.as_ref().map(|d| d.0.clone()),
        "history": db.history,
        "pending": g.pending,
    })
}

#[tauri::command]
async fn reload(app: AppHandle) -> Result<(), String> {
    tauri::async_runtime::spawn_blocking(move || load_manifest(&app)).await.map_err(|e| e.to_string())
}

fn load_manifest(app: &AppHandle) {
    let st = app.state::<Arc<Shared>>();
    let url = st.inner.lock().unwrap().settings.manifest_url.clone();
    let (m, src, err) = manifest::load(&url, &crow_core::crow_dir().join("cache/apps.json"), BUNDLED);
    {
        let mut g = st.inner.lock().unwrap();
        g.manifest = Some(m);
        g.source = Some(src);
        g.manifest_error = err;
    }
    changed(app);
}

fn find_app(st: &Shared, id: &str) -> Result<App, String> {
    st.inner.lock().unwrap().manifest.as_ref().and_then(|m| m.apps.iter().find(|a| a.id == id).cloned()).ok_or_else(|| format!("unknown app {id}"))
}

// ------------------------------------------------------------------ install / launch

#[tauri::command]
fn install_app(app: AppHandle, st: S, id: String) -> Result<(), String> {
    let a = find_app(&st, &id)?;
    let cancel = Arc::new(AtomicBool::new(false));
    {
        let mut g = st.inner.lock().unwrap();
        if g.download.is_some() {
            return Err("Another download is running".into());
        }
        if g.running.contains(&id) {
            return Err(format!("Close {} before updating it", a.name));
        }
        g.download = Some((id.clone(), cancel.clone()));
    }
    changed(&app);
    std::thread::spawn(move || {
        let started = std::time::Instant::now();
        let mut last: Option<std::time::Instant> = None;
        let r = install::install(&crow_core::crow_dir(), &a, &cancel, &mut |phase, done, total| {
            if !matches!(phase, Phase::Downloading) || last.is_none_or(|l| l.elapsed().as_millis() >= 150) || done == total {
                last = Some(std::time::Instant::now());
                let speed = done as f64 / started.elapsed().as_secs_f64().max(0.001);
                let _ = app.emit("download", json!({ "id": a.id, "name": a.name, "version": a.version, "icon": a.icon, "phase": phase, "done": done, "total": total, "speed": speed }));
            }
        });
        app.state::<Arc<Shared>>().inner.lock().unwrap().download = None;
        let _ = app.emit("download", json!({ "id": a.id, "finished": true, "error": r.as_ref().err() }));
        changed(&app);
    });
    Ok(())
}

#[tauri::command]
fn cancel_download(st: S) {
    if let Some((_, c)) = &st.inner.lock().unwrap().download {
        c.store(true, Ordering::Relaxed);
    }
}

#[tauri::command]
fn play(app: AppHandle, st: S, id: String, approve: Option<Vec<String>>) -> Result<(), String> {
    let a = find_app(&st, &id)?;
    let rec = InstallDb::load(&crow_core::crow_dir()).apps.get(&id).cloned();
    let (launch, root) = {
        let g = st.inner.lock().unwrap();
        let cfg = g.settings.sync.apps.get(&id).cloned().unwrap_or_default();
        (cfg.launch.trim().to_string(), save_root(&a, Some(&cfg)))
    };
    if rec.is_none() && launch.is_empty() {
        return Err("not installed".into());
    }
    if !st.inner.lock().unwrap().running.insert(id.clone()) {
        return Err(format!("{} is already running", a.name));
    }
    if let Some(keys) = approve {
        st.inner.lock().unwrap().approved.extend(keys.into_iter().map(|k| (id.clone(), k)));
    }
    changed(&app);
    std::thread::spawn(move || {
        // sync before launch; sync errors never block play
        run_sync(&app, Some(vec![id.clone()]), None);
        let st = app.state::<Arc<Shared>>();
        let child = match &rec {
            Some(rec) => install::launch(&crow_core::crow_dir(), &id, rec),
            // installed outside Crow: start in the game home (the folder holding the save folder)
            None => install::launch_command(&launch, root.as_deref().and_then(|r| r.parent())),
        };
        match child {
            Ok(mut child) => {
                let _ = child.wait();
                st.inner.lock().unwrap().running.remove(&id);
                changed(&app);
                run_sync(&app, Some(vec![id]), None);
            }
            Err(e) => {
                st.inner.lock().unwrap().running.remove(&id);
                let _ = app.emit("error", format!("Could not start {}: {e}", a.name));
                changed(&app);
            }
        }
    });
    Ok(())
}

// ------------------------------------------------------------------ settings

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct SettingsIn {
    manifest_url: String,
    endpoint: String,
    region: String,
    bucket: String,
    prefix: String,
    device_name: String,
}

#[tauri::command]
async fn save_settings(app: AppHandle, s: SettingsIn) -> Result<(), String> {
    let reload_needed = {
        let st = app.state::<Arc<Shared>>();
        let mut g = st.inner.lock().unwrap();
        let old = g.settings.clone();
        let mut n = old.clone();
        n.manifest_url = if s.manifest_url.trim().is_empty() { manifest::DEFAULT_MANIFEST_URL.into() } else { s.manifest_url.trim().into() };
        n.sync.endpoint = s.endpoint.trim().into();
        n.sync.region = if s.region.trim().is_empty() { "auto".into() } else { s.region.trim().into() };
        n.sync.bucket = s.bucket.trim().into();
        n.sync.prefix = s.prefix.trim().into();
        n.sync.device_name = if s.device_name.trim().is_empty() { hostname() } else { s.device_name.trim().into() };
        let key = |x: &Settings| (x.sync.endpoint.clone(), x.sync.bucket.clone(), x.sync.prefix.clone(), x.sync.region.clone());
        if key(&n) != key(&old) {
            n.sync.enabled = false; // another bucket needs a new connection test
            n.sync.apps.values_mut().for_each(|a| a.enabled = false);
            g.approved.clear();
        }
        n.save()?;
        let r = n.manifest_url != old.manifest_url;
        g.settings = n;
        r
    };
    if reload_needed {
        tauri::async_runtime::spawn_blocking(move || load_manifest(&app)).await.map_err(|e| e.to_string())?;
    } else {
        changed(&app);
    }
    Ok(())
}

#[tauri::command]
fn set_keys(app: AppHandle, st: S, access_key_id: String, secret: String) -> Result<(), String> {
    keyring("access-key-id")?.set_password(access_key_id.trim()).map_err(|e| format!("OS keyring: {e}"))?;
    keyring("secret-access-key")?.set_password(secret.trim()).map_err(|e| format!("OS keyring: {e}"))?;
    if secrets().is_none() {
        return Err("The OS keyring did not keep the key. Is a keyring service running?".into());
    }
    let mut g = st.inner.lock().unwrap();
    g.has_keys = true;
    g.settings.sync.enabled = false;
    g.settings.save()?;
    drop(g);
    changed(&app);
    Ok(())
}

#[tauri::command]
async fn test_connection(app: AppHandle) -> Result<String, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let st = app.state::<Arc<Shared>>();
        let s = st.inner.lock().unwrap().settings.sync.clone();
        let r = store_from(&s).and_then(|store| engine::test_connection(&store, &prefix_of(&s), &s.device_id));
        let mut g = st.inner.lock().unwrap();
        g.settings.sync.enabled = r.is_ok();
        g.settings.save()?;
        drop(g);
        changed(&app);
        if r.is_ok() {
            let h = app.clone();
            std::thread::spawn(move || run_sync(&h, None, None));
        }
        r.map(|_| "Connection works. Sync is on.".to_string())
    })
    .await
    .map_err(|e| e.to_string())?
}

#[tauri::command]
fn set_app_sync(app: AppHandle, st: S, id: String, enabled: bool, path: Option<String>) -> Result<(), String> {
    let a = find_app(&st, &id)?;
    if save_root(&a, None).is_none() {
        return Err("No save folder for this system".into());
    }
    let path = path.map(|p| p.trim().to_string()).filter(|p| !p.is_empty());
    if let Some(p) = &path {
        engine::check_root(&manifest::expand(p).ok_or("cannot read that folder name")?)?;
    }
    {
        let mut g = st.inner.lock().unwrap();
        let mut settings = g.settings.clone();
        let e = settings.sync.apps.entry(id.clone()).or_default();
        e.enabled = enabled;
        e.path = path;
        settings.save()?;
        g.settings = settings;
        g.approved.retain(|(app_id, _)| app_id != &id);
        g.badges.remove(&id);
        g.pending.retain(|p| p.app_id != id);
    }
    changed(&app);
    if enabled {
        std::thread::spawn(move || run_sync(&app, Some(vec![id]), None));
    }
    Ok(())
}

#[tauri::command]
fn set_app_launch(app: AppHandle, st: S, id: String, launch: String) -> Result<(), String> {
    find_app(&st, &id)?;
    if !launch.trim().is_empty() {
        install::split_command(&launch).map_err(|e| e.to_string())?;
    }
    let mut g = st.inner.lock().unwrap();
    g.settings.sync.apps.entry(id).or_default().launch = launch.trim().to_string();
    g.settings.save()?;
    drop(g);
    changed(&app);
    Ok(())
}

#[tauri::command]
async fn browse_save_folder() -> Result<Option<String>, String> {
    tauri::async_runtime::spawn_blocking(|| {
        #[cfg(target_os = "windows")]
        let choices = vec![("powershell.exe", vec!["-NoProfile", "-STA", "-Command", "[Console]::OutputEncoding = [System.Text.Encoding]::UTF8; Add-Type -AssemblyName System.Windows.Forms; $picker = New-Object System.Windows.Forms.FolderBrowserDialog; $picker.Description = 'Choose the saves folder'; if ($picker.ShowDialog() -eq 'OK') { $picker.SelectedPath }"])];
        #[cfg(target_os = "macos")]
        let choices = vec![("osascript", vec!["-e", "POSIX path of (choose folder with prompt \"Choose the saves folder\")"])];
        #[cfg(not(any(target_os = "windows", target_os = "macos")))]
        // shortcut: Linux uses the desktop's picker command; Edit works without zenity/kdialog.
        let choices = vec![("zenity", vec!["--file-selection", "--directory", "--title=Choose the saves folder"]), ("kdialog", vec!["--getexistingdirectory", ".", "--title", "Choose the saves folder"])];
        for (program, args) in choices {
            let output = match std::process::Command::new(program).args(args).output() {
                Ok(o) => o,
                Err(e) if e.kind() == std::io::ErrorKind::NotFound => continue,
                Err(e) => return Err(e.to_string()),
            };
            if !output.status.success() {
                let error = String::from_utf8_lossy(&output.stderr);
                if error.trim().is_empty() || error.contains("-128") {
                    return Ok(None);
                }
                return Err(format!("Could not browse folders: {error}. Enter the path with Edit."));
            }
            let path = String::from_utf8(output.stdout).map_err(|e| e.to_string())?.trim().to_string();
            if path.is_empty() { return Ok(None); }
            engine::check_root(&PathBuf::from(&path))?;
            return Ok(Some(path));
        }
        Err("No folder picker found. Install zenity or kdialog on Linux, or enter the path with Edit.".into())
    }).await.map_err(|e| e.to_string())?
}

#[tauri::command]
fn open_save_folder(st: S, id: String) -> Result<(), String> {
    let a = find_app(&st, &id)?;
    let root = save_root(&a, st.inner.lock().unwrap().settings.sync.apps.get(&id)).ok_or("No save folder for this system")?;
    engine::check_root(&root)?;
    let opener = if cfg!(windows) { "explorer" } else if cfg!(target_os = "macos") { "open" } else { "xdg-open" };
    let mut child = std::process::Command::new(opener).arg(&root).spawn().map_err(|e| format!("Could not open the folder: {e}"))?;
    std::thread::spawn(move || child.wait());
    Ok(())
}

/// The app's saves with size, last change and sync status. Asks the bucket only when sync is on
/// for the app; otherwise (or offline) lists the local saves alone. Changes nothing.
#[tauri::command]
async fn app_worlds(app: AppHandle, id: String) -> Result<Value, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let st = app.state::<Arc<Shared>>();
        let _gate = st.sync_gate.lock().unwrap();
        let a = find_app(&st, &id)?;
        let (cfg, settings) = {
            let g = st.inner.lock().unwrap();
            (g.settings.sync.apps.get(&id).cloned().unwrap_or_default(), g.settings.sync.clone())
        };
        let saves = a.saves.clone().filter(|s| s.valid()).ok_or("This app has no saves to sync")?;
        let root = saves.root_for(cfg.path.as_deref()).ok_or("No save folder for this system")?;
        if root.exists() && !root.is_dir() {
            return Err(format!("{} is not a folder", root.display()));
        }
        let local = || engine::local_worlds(&saves, &root).map_err(|e| e.to_string());
        let checked = settings.enabled && cfg.enabled;
        let (worlds, remote_error) = if checked {
            match store_from(&settings) {
                Ok(store) => {
                    let eng = engine_for(&app, &settings, &store, &a);
                    match eng.worlds(&Game { app_id: &a.id, saves: &saves, root: root.clone() }) {
                        Ok(w) => (w, None),
                        Err(e) => (local()?, Some(e.message)),
                    }
                }
                Err(e) => (local()?, Some(e)),
            }
        } else {
            (local()?, None)
        };
        Ok(json!({ "root": root.display().to_string(), "missing": !root.is_dir(), "worlds": worlds, "checked": checked && remote_error.is_none(), "remoteError": remote_error }))
    })
    .await
    .map_err(|e| e.to_string())?
}

// ------------------------------------------------------------------ sync

/// `stream` limits it to one save; `approve` confirms the first sync of those never synced here
/// (that stream, or every stream of the app).
#[tauri::command]
fn sync_now(app: AppHandle, st: S, id: Option<String>, stream: Option<String>, approve: Option<Vec<String>>) {
    if let (Some(id), Some(keys)) = (&id, approve) {
        st.inner.lock().unwrap().approved.extend(keys.into_iter().map(|k| (id.clone(), k)));
    }
    std::thread::spawn(move || run_sync(&app, id.map(|i| vec![i]), stream));
}

fn engine_for<'a>(app: &AppHandle, s: &SyncSettings, store: &'a HttpStore, a: &App) -> Engine<'a> {
    let h = app.clone();
    let id = a.id.clone();
    Engine {
        store,
        prefix: prefix_of(s),
        device: Device { id: s.device_id.clone(), name: s.device_name.clone(), platform: manifest::platform().into() },
        data_dir: crow_core::crow_dir(),
        game_build: InstallDb::load(&crow_core::crow_dir()).apps.get(&a.id).map(|r| r.version.clone()),
        now: Box::new(chrono::Utc::now),
        progress: Box::new(move |phase, done, total| {
            let _ = h.emit("sync-progress", json!({ "id": id, "phase": phase, "done": done, "total": total }));
        }),
    }
}

/// The apps whose saves sync on this device, with their save root.
fn sync_targets(g: &Inner, only: Option<&[String]>) -> Vec<(App, PathBuf)> {
    if !g.settings.sync.enabled {
        return vec![];
    }
    let Some(m) = &g.manifest else { return vec![] };
    m.apps
        .iter()
        .filter(|a| only.is_none_or(|o| o.contains(&a.id)))
        .filter_map(|a| {
            let s = a.saves.as_ref().filter(|s| s.valid())?;
            let cfg = g.settings.sync.apps.get(&a.id).filter(|c| c.enabled)?;
            Some((a.clone(), s.root_for(cfg.path.as_deref())?))
        })
        .collect()
}

fn run_sync(app: &AppHandle, only: Option<Vec<String>>, stream: Option<String>) {
    let st = app.state::<Arc<Shared>>().inner().clone();
    let _gate = st.sync_gate.lock().unwrap();
    let (targets, settings, approved) = {
        let g = st.inner.lock().unwrap();
        (sync_targets(&g, only.as_deref()), g.settings.sync.clone(), g.approved.clone())
    };
    if targets.is_empty() {
        return;
    }
    let store = match store_from(&settings) {
        Ok(s) => s,
        Err(e) => {
            let mut g = st.inner.lock().unwrap();
            for (a, _) in &targets {
                g.badges.insert(a.id.clone(), Badge { state: "error".into(), text: format!("Error: {e}") });
            }
            drop(g);
            changed(app);
            return;
        }
    };
    let mut any_offline = false;
    for (a, root) in targets {
        st.inner.lock().unwrap().badges.insert(a.id.clone(), Badge { state: "syncing".into(), text: "Syncing…".into() });
        changed(app);
        let eng = engine_for(app, &settings, &store, &a);
        let saves = a.saves.clone().unwrap();
        let game = Game { app_id: &a.id, saves: &saves, root };
        let ok: HashSet<String> = approved.iter().filter(|(app_id, _)| *app_id == a.id).map(|(_, k)| k.clone()).collect();
        let results = eng.sync_game_gated(&game, &ok, stream.as_deref());
        let mut g = st.inner.lock().unwrap();
        // a one-save sync keeps the other saves' pending choices
        g.pending.retain(|p| p.app_id != a.id || stream.as_ref().is_some_and(|k| *k != p.stream.key));
        let badge = match results {
            Err(e) => {
                any_offline |= e.kind == ErrorKind::Offline;
                badge_for_error(&e)
            }
            Ok(rs) => {
                let mut b = Badge { state: "synced".into(), text: format!("Synced {}", chrono::Local::now().format("%H:%M")) };
                let mut worst = 0;
                for (stream, r) in rs {
                    let (rank, nb) = match r {
                        Ok(Outcome::Conflict(c)) => {
                            g.pending.push(Pending { app_id: a.id.clone(), app_name: a.name.clone(), name: c.name.clone(), stream, kind: "conflict".into(), conflict: Some(c) });
                            (6, Badge { state: "conflict".into(), text: "Conflict – click to choose".into() })
                        }
                        Ok(Outcome::DeletedHere { name }) => {
                            g.pending.push(Pending { app_id: a.id.clone(), app_name: a.name.clone(), name, stream, kind: "deleted".into(), conflict: None });
                            (5, Badge { state: "conflict".into(), text: "Deleted here – click to choose".into() })
                        }
                        Err(e) => {
                            any_offline |= e.kind == ErrorKind::Offline;
                            (if e.kind == ErrorKind::Offline { 3 } else { 4 }, badge_for_error(&e))
                        }
                        Ok(Outcome::FirstSync) => (2, Badge { state: "first".into(), text: "First sync – confirm".into() }),
                        Ok(Outcome::InUse) => (1, Badge { state: "inUse".into(), text: "In use".into() }),
                        Ok(_) => (0, b.clone()),
                    };
                    if rank > worst {
                        worst = rank;
                        b = nb;
                    }
                }
                b
            }
        };
        g.badges.insert(a.id.clone(), badge);
        drop(g);
        changed(app);
    }
    let _ = app.emit("sync-progress", json!({ "finished": true }));
    if any_offline {
        schedule_retry(app, &st);
    } else {
        st.retry_attempt.store(0, Ordering::Relaxed);
    }
}

fn badge_for_error(e: &engine::SyncError) -> Badge {
    let (state, text) = match e.kind {
        ErrorKind::Offline => ("offline", "Offline – will retry".to_string()),
        ErrorKind::Forbidden => ("error", "Error: Check your key".to_string()),
        ErrorKind::UpdateCrow => ("error", "Error: Update Crow".to_string()),
        ErrorKind::Other => ("error", format!("Error: {}", e.message)),
    };
    Badge { state: state.into(), text }
}

/// Retries after 5 s, 15 s, 60 s, then every 5 min while Crow is open.
fn schedule_retry(app: &AppHandle, st: &Shared) {
    if st.retry_scheduled.swap(true, Ordering::SeqCst) {
        return;
    }
    let delay = engine::backoff(st.retry_attempt.fetch_add(1, Ordering::Relaxed));
    let app = app.clone();
    std::thread::spawn(move || {
        std::thread::sleep(delay);
        app.state::<Arc<Shared>>().retry_scheduled.store(false, Ordering::SeqCst);
        run_sync(&app, None, None);
    });
}

#[tauri::command]
async fn resolve(app: AppHandle, app_id: String, stream: StreamRef, choice: Resolution, remote_revision: Option<String>) -> Result<(), String> {
    with_engine(app.clone(), app_id.clone(), move |eng, game| eng.resolve(game, &stream, choice, remote_revision.as_deref()).map(|_| ()).map_err(|e| e.message)).await?;
    std::thread::spawn(move || run_sync(&app, Some(vec![app_id]), None));
    Ok(())
}

/// Pinned revisions ("Older versions") per stream of an app.
#[tauri::command]
async fn older_versions(app: AppHandle, app_id: String) -> Result<Value, String> {
    with_engine(app, app_id, |eng, game| {
        let mut out = vec![];
        for s in eng.streams(game).map_err(|e| e.message)? {
            if let Some(h) = eng.head(game, &s.key).map_err(|e| e.message)? {
                if !h.pinned.is_empty() {
                    out.push(json!({ "stream": s, "name": h.name, "pinned": h.pinned }));
                }
            }
        }
        Ok(json!(out))
    })
    .await
}

#[tauri::command]
async fn restore(app: AppHandle, app_id: String, stream: StreamRef, revision: String) -> Result<(), String> {
    with_engine(app.clone(), app_id, move |eng, game| eng.restore(game, &stream, &revision).map(|_| ()).map_err(|e| e.message)).await?;
    changed(&app);
    Ok(())
}

#[tauri::command]
async fn unpin(app: AppHandle, app_id: String, stream: StreamRef, revision: String) -> Result<(), String> {
    with_engine(app, app_id, move |eng, game| eng.unpin(game, &stream, &revision).map_err(|e| e.message)).await
}

async fn with_engine<T: Send + 'static>(app: AppHandle, app_id: String, f: impl FnOnce(&Engine, &Game) -> Result<T, String> + Send + 'static) -> Result<T, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let st = app.state::<Arc<Shared>>().inner().clone();
        let _gate = st.sync_gate.lock().unwrap();
        let (targets, settings) = {
            let g = st.inner.lock().unwrap();
            (sync_targets(&g, Some(std::slice::from_ref(&app_id))), g.settings.sync.clone())
        };
        let (a, root) = targets.into_iter().next().ok_or("Sync is off for this app")?;
        let store = store_from(&settings)?;
        let eng = engine_for(&app, &settings, &store, &a);
        let saves = a.saves.clone().unwrap();
        let r = f(&eng, &Game { app_id: &a.id, saves: &saves, root });
        let _ = app.emit("sync-progress", json!({ "finished": true }));
        r
    })
    .await
    .map_err(|e| e.to_string())?
}

fn main() {
    let settings = Settings::load();
    let _ = settings.save();
    let shared = Arc::new(Shared { inner: Mutex::new(Inner { settings, ..Default::default() }), sync_gate: Mutex::new(()), retry_attempt: AtomicU32::new(0), retry_scheduled: AtomicBool::new(false) });
    tauri::Builder::default()
        .manage(shared)
        .setup(|app| {
            let h = app.handle().clone();
            std::thread::spawn(move || {
                h.state::<Arc<Shared>>().inner.lock().unwrap().has_keys = secrets().is_some();
                load_manifest(&h);
                run_sync(&h, None, None); // sync_game_gated also runs crash recovery of interrupted pulls
            });
            Ok(())
        })
        .invoke_handler(tauri::generate_handler![
            state,
            reload,
            install_app,
            cancel_download,
            play,
            save_settings,
            set_keys,
            test_connection,
            set_app_sync,
            set_app_launch,
            browse_save_folder,
            open_save_folder,
            app_worlds,
            sync_now,
            resolve,
            older_versions,
            restore,
            unpin
        ])
        .run(tauri::generate_context!())
        .expect("error while running Crow");
}
