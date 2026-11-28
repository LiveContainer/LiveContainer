//! End-to-end sync scenarios of SYNC.md section 8 against the in-memory bucket.

use chrono::{DateTime, Duration, TimeZone, Utc};
use crow_core::manifest::Saves;
use crow_core::sync::engine::{test_connection, Engine, ErrorKind, Game, Outcome, Resolution, StreamRef};
use crow_core::sync::head::{Device, Head};
use crow_core::sync::s3::{FakeStore, Store};
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};

fn saves_none() -> Saves {
    serde_json::from_str(r#"{"id":"progress","split":"none","include":["progress.json"],"exclude":[]}"#).unwrap()
}
fn saves_worlds() -> Saves {
    serde_json::from_str(r#"{"id":"worlds","split":"folders","lock":"session.lock","include":["**"],
        "exclude":["session.lock","**/*_new","**/.DS_Store","**/._*","**/Thumbs.db"]}"#)
    .unwrap()
}

struct Dev {
    dir: tempfile::TempDir,
    name: &'static str,
    clock: Arc<Mutex<DateTime<Utc>>>,
}

impl Dev {
    fn new(name: &'static str) -> Dev {
        Dev { dir: tempfile::tempdir().unwrap(), name, clock: Arc::new(Mutex::new(Utc.with_ymd_and_hms(2026, 11, 27, 12, 0, 0).unwrap())) }
    }
    fn root(&self) -> PathBuf {
        self.dir.path().join("home/saves")
    }
    fn engine<'a>(&self, store: &'a FakeStore) -> Engine<'a> {
        let c = self.clock.clone();
        Engine {
            store,
            prefix: "p/".into(),
            device: Device { id: format!("id-{}", self.name), name: self.name.into(), platform: "linux".into() },
            data_dir: self.dir.path().join("crow"),
            game_build: Some("0.2.0.95".into()),
            now: Box::new(move || *c.lock().unwrap()),
            progress: Box::new(|_, _, _| {}),
        }
    }
    fn game<'a>(&self, saves: &'a Saves) -> Game<'a> {
        Game { app_id: "app", saves, root: self.root() }
    }
}

fn write(p: &Path, s: &str) {
    fs::create_dir_all(p.parent().unwrap()).unwrap();
    fs::write(p, s).unwrap();
}

fn main_stream() -> StreamRef {
    StreamRef { key: "main".into(), folder: None }
}

fn sync1(d: &Dev, store: &FakeStore, saves: &Saves) -> Outcome {
    d.engine(store).sync_stream(&d.game(saves), &main_stream()).unwrap()
}

#[test]
fn push_pull_up_to_date_and_back() {
    let store = FakeStore::default();
    let s = saves_none();
    let (a, b) = (Dev::new("iPhone"), Dev::new("Linux PC"));
    write(&a.root().join("progress.json"), r#"{"launches":1}"#);
    write(&a.root().join("other.txt"), "not synced");

    assert!(matches!(sync1(&a, &store, &s), Outcome::Pushed { .. }));
    let head = Head::parse(&store.raw("p/crow/v1/app.progress/main/head.json").unwrap()).unwrap();
    assert_eq!(head.parent, None);
    assert_eq!(head.history.len(), 1);
    assert_eq!(head.snapshot.files, 1);
    let zip = store.raw(&format!("p/crow/v1/app.progress/main/{}", head.snapshot.key)).unwrap();
    assert_eq!(crow_core::sync::sigv4::sha256_hex(&zip), head.snapshot.sha256);
    assert_eq!(sync1(&a, &store, &s), Outcome::UpToDate);

    // pull to the other device
    assert!(matches!(sync1(&b, &store, &s), Outcome::Pulled { .. }));
    assert_eq!(fs::read_to_string(b.root().join("progress.json")).unwrap(), r#"{"launches":1}"#);
    assert_eq!(sync1(&b, &store, &s), Outcome::UpToDate);

    // edit on b, push; a pulls
    write(&b.root().join("progress.json"), r#"{"launches":22}"#);
    assert!(matches!(sync1(&b, &store, &s), Outcome::Pushed { .. }));
    let h2 = Head::parse(&store.raw("p/crow/v1/app.progress/main/head.json").unwrap()).unwrap();
    assert_eq!(h2.parent.as_deref(), Some(head.revision.as_str()));
    assert_eq!(h2.history, vec![h2.revision.clone(), head.revision.clone()]);
    assert!(matches!(sync1(&a, &store, &s), Outcome::Pulled { .. }));
    assert_eq!(fs::read_to_string(a.root().join("progress.json")).unwrap(), r#"{"launches":22}"#);
    assert_eq!(fs::read_to_string(a.root().join("other.txt")).unwrap(), "not synced");
    // a safety backup of the old local file exists
    let backups: Vec<_> = fs::read_dir(a.dir.path().join("crow/sync-backups/app.progress/main")).unwrap().collect();
    assert_eq!(backups.len(), 1);
}

#[test]
fn adopt_identical_files() {
    let store = FakeStore::default();
    let s = saves_none();
    let (a, b) = (Dev::new("A"), Dev::new("B"));
    write(&a.root().join("progress.json"), "same");
    write(&b.root().join("progress.json"), "same");
    assert!(matches!(sync1(&a, &store, &s), Outcome::Pushed { .. }));
    assert_eq!(sync1(&b, &store, &s), Outcome::Adopted);
    assert_eq!(sync1(&b, &store, &s), Outcome::UpToDate);
}

#[test]
fn conflict_keep_this_pins_remote_and_restore() {
    let store = FakeStore::default();
    let s = saves_none();
    let (a, b) = (Dev::new("A"), Dev::new("B"));
    write(&a.root().join("progress.json"), "base");
    sync1(&a, &store, &s);
    sync1(&b, &store, &s);
    // both change offline
    write(&a.root().join("progress.json"), "a-change");
    write(&b.root().join("progress.json"), "b-change!!");
    assert!(matches!(sync1(&a, &store, &s), Outcome::Pushed { .. }));
    let Outcome::Conflict(c) = sync1(&b, &store, &s) else { panic!("expected conflict") };
    assert_eq!((c.this.device.as_str(), c.other.device.as_str()), ("B", "A"));
    assert_eq!(c.other.build.as_deref(), Some("0.2.0.95"));
    // nothing changed locally yet
    assert_eq!(fs::read_to_string(b.root().join("progress.json")).unwrap(), "b-change!!");

    let eb = b.engine(&store);
    let out = eb.resolve(&b.game(&s), &main_stream(), Resolution::KeepThis, Some(&c.remote_revision)).unwrap();
    assert!(matches!(out, Outcome::Pushed { .. }));
    let h = Head::parse(&store.raw("p/crow/v1/app.progress/main/head.json").unwrap()).unwrap();
    assert_eq!(h.parent.as_deref(), Some(c.remote_revision.as_str()));
    assert_eq!(h.pinned.len(), 1);
    assert_eq!((h.pinned[0].revision.as_str(), h.pinned[0].reason.as_str(), h.pinned[0].device.as_str()), (c.remote_revision.as_str(), "conflict", "A"));

    // a now pulls b's version (a has no change since its push)
    assert!(matches!(sync1(&a, &store, &s), Outcome::Pulled { .. }));
    assert_eq!(fs::read_to_string(a.root().join("progress.json")).unwrap(), "b-change!!");

    // restore the pinned revision on a: it pulls it and pushes it as the new head
    let out = a.engine(&store).restore(&a.game(&s), &main_stream(), &c.remote_revision).unwrap();
    assert!(matches!(out, Outcome::Pushed { .. }), "{out:?}");
    assert_eq!(fs::read_to_string(a.root().join("progress.json")).unwrap(), "a-change");
    // unpin
    a.engine(&store).unpin(&a.game(&s), &main_stream(), &c.remote_revision).unwrap();
    let h = Head::parse(&store.raw("p/crow/v1/app.progress/main/head.json").unwrap()).unwrap();
    assert!(h.pinned.is_empty());
}

#[test]
fn conflict_keep_other() {
    let store = FakeStore::default();
    let s = saves_none();
    let (a, b) = (Dev::new("A"), Dev::new("B"));
    write(&a.root().join("progress.json"), "a");
    write(&b.root().join("progress.json"), "bb");
    sync1(&a, &store, &s);
    let Outcome::Conflict(c) = sync1(&b, &store, &s) else { panic!() };
    let out = b.engine(&store).resolve(&b.game(&s), &main_stream(), Resolution::KeepOther, Some(&c.remote_revision)).unwrap();
    assert!(matches!(out, Outcome::Pulled { .. }));
    assert_eq!(fs::read_to_string(b.root().join("progress.json")).unwrap(), "a");
    assert_eq!(sync1(&b, &store, &s), Outcome::UpToDate);
    // stale dialog: the remote moved on -> decide again instead of applying the old choice
    write(&a.root().join("progress.json"), "a2");
    sync1(&a, &store, &s);
    let out = b.engine(&store).resolve(&b.game(&s), &main_stream(), Resolution::KeepThis, Some(&c.remote_revision)).unwrap();
    assert!(matches!(out, Outcome::Pulled { .. }), "{out:?}");
}

fn world(d: &Dev, name: &str, level: &str) {
    let w = d.root().join(name);
    write(&w.join("level.dat"), level);
    write(&w.join("dimensions/minecraft/overworld/region/r.0.0.mca"), "region");
    write(&w.join("session.lock"), "");
    write(&w.join("level.dat_new"), "temp");
}

#[test]
fn worlds_new_world_keep_both_and_in_use() {
    let store = FakeStore::default();
    let s = saves_worlds();
    let (a, b) = (Dev::new("Worc's iPhone"), Dev::new("Linux PC"));
    world(&a, "New World (1)", "L1");
    let ea = a.engine(&store);
    let r = ea.sync_game(&a.game(&s)).unwrap();
    assert_eq!(r.len(), 1);
    assert!(matches!(r[0].1, Ok(Outcome::Pushed { .. })));
    assert!(r[0].0.key.starts_with("w-") && r[0].0.key.len() == 18);

    // b has no worlds: the stream is found remotely and pulled as a new folder
    let eb = b.engine(&store);
    let r = eb.sync_game(&b.game(&s)).unwrap();
    assert!(matches!(r[0].1, Ok(Outcome::Pulled { .. })), "{:?}", r[0].1);
    let w = b.root().join("New World (1)");
    assert_eq!(fs::read_to_string(w.join("level.dat")).unwrap(), "L1");
    assert!(!w.join("session.lock").exists() && !w.join("level.dat_new").exists());
    assert!(!b.dir.path().join("home/.crow-sync").read_dir().unwrap().any(|_| true), "staging is cleaned");

    // world open in the game (lock held) -> In use
    let lockf = fs::OpenOptions::new().create(true).truncate(false).write(true).open(w.join("session.lock")).unwrap();
    lockf.try_lock().unwrap();
    let r = eb.sync_game(&b.game(&s)).unwrap();
    assert_eq!(r[0].1.as_ref().unwrap(), &Outcome::InUse);
    drop(lockf);

    // conflict -> keep both
    write(&a.root().join("New World (1)/level.dat"), "L-a");
    write(&w.join("level.dat"), "L-b!");
    ea.sync_game(&a.game(&s)).unwrap();
    let r = eb.sync_game(&b.game(&s)).unwrap();
    let Ok(Outcome::Conflict(c)) = &r[0].1 else { panic!("{:?}", r[0].1) };
    let out = eb.resolve(&b.game(&s), &r[0].0, Resolution::KeepBoth, Some(&c.remote_revision)).unwrap();
    assert!(matches!(out, Outcome::Pushed { .. }));
    let copy = b.root().join("New World (1) (Worc_s iPhone 2026-11-27)");
    assert_eq!(fs::read_to_string(copy.join("level.dat")).unwrap(), "L-a");
    assert_eq!(fs::read_to_string(w.join("level.dat")).unwrap(), "L-b!");
    // the copy is a new stream, pushed on the next sync
    let r = eb.sync_game(&b.game(&s)).unwrap();
    assert_eq!(r.len(), 2);
    assert!(r.iter().any(|(_, o)| matches!(o, Ok(Outcome::Pushed { .. }))));
    assert!(r.iter().any(|(_, o)| matches!(o, Ok(Outcome::UpToDate))));
}

#[test]
fn race_412_exactly_one_wins() {
    let store = FakeStore::default();
    let s = saves_none();
    let (a, b) = (Dev::new("A"), Dev::new("B"));
    write(&a.root().join("progress.json"), "a");
    write(&b.root().join("progress.json"), "b!");
    // b pushes; keep its head, remove it so a also sees "no remote", then let it reappear
    // right before a's conditional head write
    assert!(matches!(sync1(&b, &store, &s), Outcome::Pushed { .. }));
    let key = "p/crow/v1/app.progress/main/head.json";
    let hb = store.raw(key).unwrap();
    store.delete(key).unwrap();
    store.race_once(key, hb.clone());
    let out = sync1(&a, &store, &s);
    assert!(matches!(out, Outcome::Conflict(_)), "{out:?}");
    assert_eq!(store.raw(key).unwrap(), hb, "b's head stays");
    let snaps = store.keys().into_iter().filter(|k| k.contains("/snapshots/")).count();
    assert_eq!(snaps, 1, "a's orphan snapshot was deleted");
}

#[test]
fn offline_sets_pending_then_recovers() {
    let store = FakeStore::default();
    let s = saves_none();
    let a = Dev::new("A");
    write(&a.root().join("progress.json"), "a");
    store.set_offline(true);
    let e = a.engine(&store).sync_stream(&a.game(&s), &main_stream()).unwrap_err();
    assert_eq!(e.kind, ErrorKind::Offline);
    assert_eq!(a.engine(&store).load_state(&a.game(&s), "main").pending.as_deref(), Some("retry"));
    store.set_offline(false);
    assert!(matches!(sync1(&a, &store, &s), Outcome::Pushed { .. }));
    assert_eq!(a.engine(&store).load_state(&a.game(&s), "main").pending, None);
}

#[test]
fn corrupt_snapshot_is_refused() {
    let store = FakeStore::default();
    let s = saves_none();
    let (a, b) = (Dev::new("A"), Dev::new("B"));
    write(&a.root().join("progress.json"), "a");
    sync1(&a, &store, &s);
    let h = Head::parse(&store.raw("p/crow/v1/app.progress/main/head.json").unwrap()).unwrap();
    let k = format!("p/crow/v1/app.progress/main/{}", h.snapshot.key);
    let mut z = store.raw(&k).unwrap();
    let i = z.len() / 2;
    z[i] ^= 0xff;
    store.put_raw(&k, z);
    write(&b.root().join("keep.txt"), "untouched");
    let e = b.engine(&store).sync_stream(&b.game(&s), &main_stream()).unwrap_err();
    assert!(e.message.contains("checksum"), "{e}");
    assert!(!b.root().join("progress.json").exists());
    assert!(!b.dir.path().join("home/.crow-sync").exists() || b.dir.path().join("home/.crow-sync").read_dir().unwrap().next().is_none());
}

#[test]
fn interrupted_swap_is_recovered() {
    let store = FakeStore::default();
    let s = saves_worlds();
    let a = Dev::new("A");
    // state after a crash between "rename world -> old" and "rename new -> world"
    let staging = a.dir.path().join("home/.crow-sync");
    write(&staging.join("old-r1/level.dat"), "original");
    fs::write(staging.join("old-r1.world"), "My World").unwrap();
    write(&staging.join("new-r1/level.dat"), "half");
    // and one where the swap finished but cleanup did not
    world(&a, "Done", "new");
    write(&staging.join("old-r2/level.dat"), "stale");
    fs::write(staging.join("old-r2.world"), "Done").unwrap();
    a.engine(&store).recover(&a.game(&s));
    assert_eq!(fs::read_to_string(a.root().join("My World/level.dat")).unwrap(), "original");
    assert_eq!(fs::read_to_string(a.root().join("Done/level.dat")).unwrap(), "new");
    assert_eq!(staging.read_dir().unwrap().count(), 0);
}

#[test]
fn deleted_here_ask_then_stop_or_download() {
    let store = FakeStore::default();
    let s = saves_none();
    let a = Dev::new("A");
    write(&a.root().join("progress.json"), "a");
    sync1(&a, &store, &s);
    fs::remove_file(a.root().join("progress.json")).unwrap();
    assert!(matches!(sync1(&a, &store, &s), Outcome::DeletedHere { .. }));
    let e = a.engine(&store);
    assert!(matches!(e.resolve(&a.game(&s), &main_stream(), Resolution::DownloadAgain, None).unwrap(), Outcome::Pulled { .. }));
    assert_eq!(fs::read_to_string(a.root().join("progress.json")).unwrap(), "a");
    fs::remove_file(a.root().join("progress.json")).unwrap();
    assert_eq!(e.resolve(&a.game(&s), &main_stream(), Resolution::StopSyncing, None).unwrap(), Outcome::Ignored);
    assert_eq!(sync1(&a, &store, &s), Outcome::Ignored);
}

#[test]
fn gc_keeps_three_plus_pins_and_young_objects() {
    let store = FakeStore::default();
    let s = saves_none();
    let a = Dev::new("A");
    let t0 = *a.clock.lock().unwrap();
    for i in 0..5 {
        write(&a.root().join("progress.json"), &"x".repeat(i + 1));
        store.set_now(t0 + Duration::hours(i as i64 * 2));
        *a.clock.lock().unwrap() = t0 + Duration::hours(i as i64 * 2);
        assert!(matches!(sync1(&a, &store, &s), Outcome::Pushed { .. }));
    }
    let h = Head::parse(&store.raw("p/crow/v1/app.progress/main/head.json").unwrap()).unwrap();
    assert_eq!(h.history.len(), 5);
    let snaps: Vec<String> = store.keys().into_iter().filter(|k| k.contains("/snapshots/")).collect();
    assert_eq!(snaps.len(), 3, "{snaps:?}");
    for r in &h.history[..3] {
        assert!(snaps.iter().any(|k| k.contains(r.as_str())));
    }
    // a snapshot younger than 1 hour that is not in history survives (someone else's push in flight)
    store.put_raw("p/crow/v1/app.progress/main/snapshots/inflight.zip", vec![1]);
    write(&a.root().join("progress.json"), "yyyyyyyy");
    *a.clock.lock().unwrap() = t0 + Duration::hours(10);
    store.set_modified("p/crow/v1/app.progress/main/snapshots/inflight.zip", t0 + Duration::hours(10) - Duration::minutes(30));
    sync1(&a, &store, &s);
    assert!(store.raw("p/crow/v1/app.progress/main/snapshots/inflight.zip").is_some());
}

#[test]
fn multipart_upload_above_64_mib() {
    let store = FakeStore::default();
    let s = saves_none();
    let (a, b) = (Dev::new("A"), Dev::new("B"));
    fs::create_dir_all(a.root()).unwrap();
    fs::write(a.root().join("progress.json"), vec![b'z'; (64 << 20) + 1234]).unwrap();
    assert!(matches!(sync1(&a, &store, &s), Outcome::Pushed { .. }));
    assert!(matches!(sync1(&b, &store, &s), Outcome::Pulled { .. }));
    assert_eq!(fs::metadata(b.root().join("progress.json")).unwrap().len(), (64 << 20) + 1234);
}

#[test]
fn connection_test_probe() {
    let store = FakeStore::default();
    test_connection(&store, "p/", "dev1").unwrap();
    assert!(store.keys().is_empty(), "probe deleted");
    let bad = FakeStore::default();
    bad.set_ignore_conditions();
    let e = test_connection(&bad, "", "dev1").unwrap_err();
    assert!(e.contains("does not support safe writes"), "{e}");
    let off = FakeStore::default();
    off.set_offline(true);
    assert!(test_connection(&off, "", "d").unwrap_err().contains("Cannot reach"));
}

#[test]
fn newer_head_is_refused() {
    let store = FakeStore::default();
    let s = saves_none();
    let a = Dev::new("A");
    write(&a.root().join("progress.json"), "a");
    sync1(&a, &store, &s);
    let k = "p/crow/v1/app.progress/main/head.json";
    let mut v: serde_json::Value = serde_json::from_slice(&store.raw(k).unwrap()).unwrap();
    v["format"] = 2.into();
    store.put_raw(k, serde_json::to_vec(&v).unwrap());
    let e = a.engine(&store).sync_stream(&a.game(&s), &main_stream()).unwrap_err();
    assert_eq!(e.kind, ErrorKind::UpdateCrow);
}
