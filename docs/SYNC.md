# Crow save sync (spec, v1)

Status: design, not built. Goal: stop playing on one device, continue on another
(iPhone, Linux, Windows, macOS). Backend: any S3-compatible bucket the owner creates
(setup: [SYNC_SETUP.md](SYNC_SETUP.md)). The iOS client (Swift, in Crow) and the desktop client
(Rust, Tauri core) must implement this file exactly, so that each can read the other's data.

Words: **stream** = one thing synced as a unit (one Minecraft world, or the Test App's
`progress.json`). **revision** = one uploaded snapshot of a stream. **head** = the stream's
current revision.

---

## 0. Facts about Horizon saves

Checked in `Worrcc/Horizon-iOS-worc` at `e4b2d1ce4` and in a real Linux game home. Each fact is
marked **[code]** (read in the source), **[disk]** (seen on a real install) or **[inferred]**.

**Game folder ("game home")**
- Desktop: `$HORIZON_HOME` if set, else `<data_dir>/horizon` **[code]**
  (`crates/horizon-client/src/logging.rs` `game_home`, `launcher/src/backend.rs` `game_home`).
  `<data_dir>` is `dirs::data_dir()`:
  - Linux: `$XDG_DATA_HOME` or `~/.local/share`, so the game home is `~/.local/share/horizon`
  - Windows: `%APPDATA%`, so `C:\Users\<you>\AppData\Roaming\horizon`
  - macOS: `~/Library/Application Support/horizon`
- iOS: the app's `Documents` itself (no `horizon/` subfolder). The Files app shows it because
  `UIFileSharingEnabled` is set **[code]**. Under LiveContainer the guest's `HOME` is its data
  container (`LCBootstrap.m` calls `setenv("HOME", …)`) **[code]**. So the full path is
  `<LC Documents>/Data/Application/<container folderName>/Documents/`. A shared container uses
  LC's app-group `Data/Application/` instead (`LCContainer.swift`) **[code]**.
- Worlds are in `<game home>/saves/<World Folder>/` **[code]**. The game resolves `saves/`,
  `options.txt` and packs from the working directory, which is the selected **instance**
  folder:
  - The default instance is the game home itself.
  - Other instances live in `instances/<id>/` (iOS `instance_list.rs`; desktop
    `launcher/src/instances.rs` also has `ports/<pack>/home/` and `horizon-packs/<id>/home/`)
    **[code]**.
  - **v1 syncs only the default instance's `saves/`.**

**World format**
- It is the vanilla 26.3 layout **[code]** (`save.rs` header) **[disk]**:
  - `level.dat`, `level.dat_old`
  - `data/minecraft/*.dat`
  - `players/{data,advancements,stats}/<uuid>.*`
  - `dimensions/minecraft/<dim>/{region,entities,poi}/r.X.Z.mca`
  - `icon.png`, `datapacks.json`, `session.lock`
- The format is the same on every platform **[code]**:
  - NBT and region headers are big-endian through explicit `to_be_bytes`/`from_be_bytes`
    (`horizon-world/src/region.rs`), never native order.
  - Paths are built with `Path::join` and nothing inside a save stores a path. The
    `datapacks.json` file checked holds only pack names **[disk]**.
- World folder names come from `title.rs` `target_folder`. It keeps letters, digits, space,
  `-` and `_`, maps everything else to `_`, trims, and adds ` (n)` to avoid duplicates
  **[code]**. That is safe on Windows, except reserved names (`CON`, `NUL`…) and imported
  worlds, which could have any name.
- `session.lock` is held under an **OS file lock** (`File::try_lock`) for as long as a world is
  open, and released when it closes **[code]** (`save.rs` `SessionLock`). A crash leaves the
  file but not the lock. **"Is the world in use?" = "can I take an exclusive non-blocking lock on
  `<world>/session.lock`?"**, never "does the file exist?".
- How files are written:
  - `.dat` files are written atomically: `<name>_new`, then the old file is renamed to
    `_old`, then `_new` is renamed into place (`save.rs` `write_dat`) **[code]**.
  - Region `.mca` files are patched in place with seek+write (`region.rs`), so they are **not**
    atomic **[code]**.
  - Autosave runs every 6000 ticks, which is 5 min (`game.rs`) **[code]**.
  - So: never snapshot a world that is open. The lock rule above enforces that.

**Sizes and what to exclude**
- Sizes seen on a real install **[disk]**: 10 MB, 22 MB, 59 MB, 97 MB and 594 MB. Almost all of
  it is `dimensions/` (region files). Region chunks are already zlib-compressed, so zip
  compression gains little **[inferred]**.
- Not in `saves/`, so **not synced**:
  - shared and regenerable files: `resources/`, `assets/`, `logs/`, `crash-reports/`,
    `telemetry/`, `downloads/`, `mod-browser/`, `screenshots/`
  - settings: `options.txt`, `horizon-graphics.txt`, `horizon-extras.txt`. These are per device
    (touch vs. keyboard, graphics).
  - mods: `horizon-mods.txt`, `.hmod`, and `.hnmod`, which is native and per platform
  - mod data: `.horizon-mod-data/<mod>/`, stored next to the mod file
    (`horizon-mods/src/runtime.rs`) **[code]**, so mod storage does not travel with a world.
- Inside a world, exclude `session.lock`, `*_new` (write temp files) and OS clutter
  (`.DS_Store`, `._*`, `Thumbs.db`).

**Player identity** **[inferred, must test]**
- Singleplayer loads the player from `players/data/<singleplayer_uuid>.dat`, or else the newest
  `.dat` there (`save.rs`).
- The integrated server's owner is `offline_uuid(<player name or signed-in account>)`
  (`game/integrated.rs`).
- A test world has two player files with different UUIDs. That suggests that playing under a
  different name creates a second player.
- **Use the same player name or account on both devices.** The test plan checks that the
  inventory comes across.

---

## 1. Manifest: `saves` in `apps.json`

This is an optional key on an app entry. Clients ignore apps without it. It holds no secrets
and no bucket names.

```json
"saves": {
  "id": "worlds",
  "split": "folders",
  "lock": "session.lock",
  "include": ["**"],
  "exclude": ["session.lock", "**/*_new", "**/.DS_Store", "**/._*", "**/Thumbs.db"],
  "paths": {
    "ios":     "Documents/saves",
    "linux":   "{data}/horizon/saves",
    "windows": "{data}/horizon/saves",
    "macos":   "{data}/horizon/saves"
  }
}
```

Test App:

```json
"saves": { "id": "progress", "split": "none", "include": ["progress.json"], "exclude": [],
           "paths": { "ios": "Documents", "linux": "{home}/crow-test-saves",
                      "windows": "{home}/crow-test-saves", "macos": "{home}/crow-test-saves" } }
```

| field | meaning |
|---|---|
| `id` | `[a-z0-9-]{1,32}`, unique within the app. |
| `split` | `"folders"`: each direct child folder of the root is its own stream (one per world). `"none"`: the whole root is one stream with key `main`. |
| `lock` | Optional. A path relative to each stream's folder. If present, the stream may be read or written only while Crow holds an exclusive non-blocking OS lock on it (see section 7). |
| `include` / `exclude` | Globs, matched as described below. |
| `paths.ios` | Relative to the guest's container HOME: the selected LC container of the app with that `bundleID`. |
| `paths.<desktop>` | `{data}` = `dirs::data_dir()`, `{home}` = the home folder. Always written with `/`. The user can override the path per device in Crow settings, for example when `HORIZON_HOME` is set. |

**Glob rules** (both clients must produce the same file set):
- Match against the path relative to the stream folder, with `/` separators and the name as
  stored on disk.
- `*` matches any run of characters except `/`. `?` matches one character except `/`. `**` as a
  whole segment matches zero or more segments. There are no character classes or braces.
  Matching is case-sensitive.
- A pattern without `/` matches at the root only (`session.lock`). Use `**/x` for any depth.
- A file is synced if it matches at least one `include` and no `exclude`.
- Only regular files are synced. Symlinks and special files are skipped. Empty folders are not
  stored.

---

## 2. Bucket layout

```
<prefix>crow/v1/<gameId>/<streamKey>/head.json
<prefix>crow/v1/<gameId>/<streamKey>/snapshots/<revision>.zip
<prefix>crow/v1/.probe/<deviceId>             (connection test only, deleted afterwards)
```

- `<prefix>` is the optional user prefix from settings. If not empty, it ends with `/`.
- `<gameId>` = the app's `id` + `.` + `saves.id`, e.g. `minecraft-horizon.worlds`.
- `<streamKey>`:
  - `main` for `split: none`
  - for `split: folders`: `w-` + the first 16 hex characters of `sha256(UTF-8(NFC(folder name)))`.
    The real name is kept in head.json. Keys therefore stay `[a-z0-9.-/]` and need no
    escaping, and APFS normalization differences cannot fork a stream.
- To find streams, run `ListObjectsV2` with `prefix=<prefix>crow/v1/<gameId>/` and
  `delimiter=/`. There is no index file.
- `<revision>` is a random UUIDv4 in lowercase. Clocks are never used for ordering; timestamps
  are for display only.

### head.json

```json
{
  "format": 1,
  "gameId": "minecraft-horizon.worlds",
  "stream": "w-3f9c2a1b7e4d0c55",
  "name": "New World (1)",
  "revision": "6b1e2c1e-8f0a-4d7e-9a51-0c3d2b7f9e10",
  "parent": "0f4a9d3c-1b2e-4c5d-8e6f-7a8b9c0d1e2f",
  "device": { "id": "a3c1…", "name": "Worc's iPhone", "platform": "ios" },
  "createdAt": "2026-11-27T18:04:11Z",
  "snapshot": { "key": "snapshots/6b1e2c1e-….zip", "format": "zip-store-v1",
                "sha256": "9f86d0…", "size": 61833216, "files": 412 },
  "encryption": null,
  "game": { "build": "0.2.0.95", "dataVersion": 4671, "mods": ["jei@1.2.0"] },
  "history": ["6b1e2c1e-…", "0f4a9d3c-…", "c2d3…"],
  "pinned": [ { "revision": "c2d3…", "reason": "conflict", "device": "Linux PC",
                "createdAt": "2026-11-27T17:50:00Z", "size": 60011520 } ]
}
```

- `parent` is `null` on the first push.
- `history` lists the newest revisions first, at most 5, and includes `revision`.
- `game` is optional and informational. A client fills in what it can read cheaply
  (`level.dat` `DataVersion`, the enabled mods list).
- Readers must **refuse** a head with `format > 1`, or with an `encryption` or
  `snapshot.format` they do not know, and show "Update Crow".
- The S3 ETag of head.json is used only for conditional writes, never as a content hash.

---

## 3. Snapshot format `zip-store-v1`

The goal is that the same files give the same bytes and the same sha256 on any platform.

- The archive holds the synced file set (section 1). Entries are sorted by their UTF-8 path
  bytes, use `/` separators, and have no folder entries.
- Every entry uses method 0 (STORED); region files are already compressed. CRC-32 is zlib's
  (`crc32()` in Swift via libz, the `crc32fast` crate in Rust).
- Fixed fields in every local and central header:
  - modification time and date: 1980-01-01 00:00 (time `0x0000`, date `0x0021`)
  - general purpose flags: `0x0800` (UTF-8 names)
  - version made by: `0x0314`; version needed: 20 (45 when ZIP64 is used)
  - internal and external attributes: 0
  - no comment, and no extra fields except ZIP64
- Sizes and CRC go in the local header; there is no data descriptor. The writer therefore
  hashes and CRCs each file first, or streams it twice.
- ZIP64 is used only when needed: an entry or offset of 4 GiB or more, or 65,535 or more
  entries.
- `sha256` and `size` in head.json cover the whole `.zip` file.
- A store-only writer and reader is about 200 lines in each language. Hand-roll it rather than
  depend on a zip library whose output might change. Zip tools can still open the files, which
  makes debugging easy.
- Readers must reject:
  - absolute paths, `..` segments, `\`, NUL, and duplicate names
  - names that collide when case is ignored (Windows and macOS)
  - any method other than 0
  - entries that fail the include and exclude rules
  - a total size above 16 GiB
  - a CRC mismatch

---

## 4. Local state and change detection

The state is stored per stream in Crow's own data. On iOS that is Crow's
`Library/Application Support/sync/`, not the guest's folder. On desktop it is
`<data_dir>/crow/sync/`. It is one JSON file per `<gameId>/<streamKey>`:

```json
{ "lastSyncedRevision": "6b1e…", "lastSyncedSha256": "9f86…",
  "fingerprint": "e3b0…", "folder": "New World (1)", "pending": null }
```

- `fingerprint` = sha256 of the lines `"<path>\t<size>\t<mtime_ns>\n"` for the synced file
  set, sorted by path. It is compared only with itself on the same device, so filesystem
  differences do not matter. It is cheap: no file contents are read.
- `localChanged` = there is no state while local files exist, or the current fingerprint
  differs from `fingerprint`.
- `remoteChanged` = head.json `revision` differs from `lastSyncedRevision`.
- After every successful push or pull, store the new revision, sha256, and the fingerprint
  **recomputed from disk**, so that extracted files' new mtimes count as the baseline.

---

## 5. Sync algorithm

Run it per stream. The stream must first be **idle**: if it has a `lock`, Crow takes that lock
and fails if it cannot. If the lock is taken, the stream is `IN_USE` and is skipped with no
error. Then `GET head.json`, keeping its ETag; a 404 means there is no remote.

| local folder | state | remote head | localChanged | remoteChanged | action |
|---|---|---|---|---|---|
| missing | none | none | – | – | nothing |
| exists | – | none | – | – | **PUSH** (first, `If-None-Match: *`) |
| missing | none | exists | – | – | **PULL** (new world from another device) |
| missing | exists | exists | – | – | **ASK**: "Deleted here. Download again / Stop syncing it". v1 never deletes anything remotely on its own. |
| exists | none | exists | – | – | Snapshot locally. If `sha256 == remote` then **ADOPT** (store state), else **CONFLICT** |
| exists | exists | exists | no | no | **UP_TO_DATE** |
| exists | exists | exists | yes | no | **PUSH** |
| exists | exists | exists | no | yes | **PULL** |
| exists | exists | exists | yes | yes | Snapshot locally. If `sha256 == remote` then **ADOPT**, else **CONFLICT** |

### PUSH
1. Hold the lock, compute the fingerprint, write the snapshot to Crow's cache folder, compute
   its sha256, then release the lock.
2. `rev = uuid4()`. Upload `snapshots/<rev>.zip` with `If-None-Match: *`.
   - At 64 MiB or less, use one `PutObject`.
   - Above that, use multipart with **16 MiB parts**. R2 requires every part except the last
     to have the same size and to be at least 5 MiB. Send `If-None-Match: *` on
     `CompleteMultipartUpload`. On failure, call `AbortMultipartUpload`.
3. `PUT head.json` with `If-Match: <etag seen>`, or `If-None-Match: *` if there was no head.
   Set `parent` = the previous revision, `history` = `[rev] + old history`, keep at most 5,
   and carry over `pinned`.
4. **200**: save the state, then run GC. **412**: someone else pushed first. Delete your orphan
   snapshot, then run section 5 again; it will now land on ADOPT or CONFLICT.

### PULL
1. Download `snapshot.key` to Crow's cache. Check `size` and `sha256`, and refuse on mismatch.
2. Take the stream lock if the world exists. Make a **safety backup**: a `zip-store-v1` of the
   current local files, saved as
   `<Crow data>/sync-backups/<gameId>/<streamKey>/<UTC time>.zip`. Keep the newest 3.
3. Extract to a staging folder on the **same volume**, as a sibling of the root:
   `<root>/../.crow-sync/new-<rev>/`. For Horizon that is `horizon/.crow-sync/`; it is never
   inside `saves/`, so the game never lists it.
4. Swap:
   1. rename `<world>` to `.crow-sync/old-<rev>`
   2. rename `new-<rev>` to `<world>`
   3. delete `old-<rev>`
   - On Windows, release the lock just before step 1, because a folder holding an open file
     cannot be renamed.
   - For `split: none`, swap file by file. Rename each one over the old file; on Windows use
     `MoveFileEx` with `MOVEFILE_REPLACE_EXISTING`.
5. Save the state with a fresh fingerprint.
- **Crash recovery** at Crow startup: if `.crow-sync/old-*` exists and its world is missing,
  rename it back. Delete any leftover `new-*`.

### CONFLICT (never automatic)
Nothing is changed locally or remotely until the user picks. The dialog shows both sides:
device name, time, size, and game build.

| choice | effect |
|---|---|
| **Keep this device** | PUSH with `parent` = the remote revision. The remote revision is added to `pinned` with `reason: "conflict"`, so GC keeps it. |
| **Keep other device** | PULL. The safety backup happens as usual. |
| **Keep both** | Pull the remote into a new folder `<name> (<device> <yyyy-mm-dd>)`. It becomes a new stream and is pushed on the next sync. Then do **Keep this device** on the original. |

Pinned entries show under "Older versions" with **Restore** (a PULL of that revision) and
**Delete** (unpin, then GC). At most 5 pins are kept; above that, Crow asks before dropping the
oldest.

### GC (only by a device whose head PUT just succeeded)
- List `snapshots/` and delete every key that is not in `history[0..3] ∪ pinned`.
- Skip objects younger than 1 hour, because another device may be in the middle of a push.
- At most 3 revisions per stream plus pins: a 600 MB world costs about 1.8 GB in the bucket.

### Connection test (required before sync is enabled)
1. `PUT .probe/<deviceId>` with `If-None-Match: *`. It must return 200.
2. Repeat it. It must return **412**.
3. `PUT` with `If-Match: "0000"`. It must return **412**.
4. `GET`, `ListObjectsV2`, then `DELETE` the probe.

If any step fails, show "This storage does not support safe writes. Sync stays off." Cloudflare
R2 and AWS S3 document both conditional headers. Backblaze B2 is **unverified**: one
third-party client has reported that B2 rejects `If-None-Match`. The probe decides.

---

## 6. When sync runs

**iOS (Crow)**
- **Play**: sync every stream of that app first. Pull and push both run. Play is disabled and a
  progress bar shows MB/total. A **Play without syncing** button appears after 3 s.
  - Reason: in LC's normal mode the guest replaces Crow's process (`CrowStore.play`), so
    nothing can run afterwards.
- **Crow launch or foreground**: sync all streams. This is where the push happens after a game
  session.
- **Sync now** button in the app's page and in settings.
- **Multitask mode**: LC can run the guest in its own window or process while Crow stays alive
  (`MultitaskWindowManager`). The `lock` rule keeps Horizon safe.
  - For streams without a `lock`, such as the Test App, Crow skips the auto-push while LC lists
    the app as running.
- **Background**: use at most `beginBackgroundTask` to finish an upload that is already running.
  Never rely on it. v1 has no background URLSession.

**Desktop (Rust)**
- Sync before launch, like iOS. Then `Child::wait()` on the game process and sync after it
  exits.
- Also sync at Crow startup and on **Sync now**. That covers games started outside Crow; the
  lock check protects open worlds.

**Offline and errors**
- Local play is never blocked.
- A network or 5xx error sets `pending` and retries after 5 s, 15 s, 60 s, then 5 min (capped)
  while Crow is open. A 403 shows "Check your key".
- Per-app badge states: `Synced <time>`, `Waiting to upload`, `Offline – will retry`,
  `In use`, `Conflict – tap to choose`, `Error: <short reason>`.
- Playing offline when the other device has pushed leads to a CONFLICT later. That is
  expected, and nothing is lost.

---

## 7. Implementation notes (same behaviour on both clients)

**HTTP**
- Path-style URLs `https://<endpoint>/<bucket>/<key>`. R2 and B2 both accept them.
- Operations: `GET`, `PUT`, `HEAD`, `DELETE`, `ListObjectsV2`, and multipart
  (`CreateMultipartUpload`, `UploadPart`, `CompleteMultipartUpload`, `AbortMultipartUpload`).

**SigV4**
- Service `s3`; region from settings (R2: `auto`).
- `x-amz-content-sha256: UNSIGNED-PAYLOAD`. The connection is HTTPS only, and integrity comes
  from the sha256 in head.json.
- Signed headers: `host;x-amz-content-sha256;x-amz-date`, plus `if-match`/`if-none-match` when
  sent.
- Keys contain only `[a-z0-9.-/]`. If the user prefix has other characters, URI-encode each
  segment as RFC 3986 unreserved.

**Libraries**
- Swift: hand-roll SigV4 (about 120 lines) with CryptoKit `HMAC<SHA256>`/`SHA256` and
  `URLSession`.
- Rust: the `aws-sigv4` crate (official and sans-IO, signs an `http::Request`) with `reqwest`.
  This avoids the full AWS SDK.
- Both clients must pass the same test vectors: AWS's published SigV4 examples, plus one
  recorded R2 request.

**Locks**
- Swift: `open` + `flock(fd, LOCK_EX|LOCK_NB)`.
- Rust: `std::fs::File::try_lock`, the same call the game uses (`flock` on Unix, `LockFileEx`
  on Windows).
- If the lock file is missing, create it, the way the game does.

**Secrets and settings**
- Secrets: the access key ID and secret go in the iOS Keychain (`kSecClassGenericPassword`,
  service `crow.sync`, `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`) and in the OS
  keyring on desktop (`keyring` crate). They never go in `apps.json`, logs or head.json.
- Settings, stored locally and outside the keychain:
  - endpoint, region, bucket and prefix
  - device name (default: the device's name)
  - device ID (a UUIDv4 made once)
- Use a key scoped to one bucket with Object Read & Write only (see SYNC_SETUP.md).

**Encryption**
- v1 has none. The bucket is private and the key is scoped, but the provider can read worlds.
- The `encryption` field is reserved for v2. A likely shape is
  `{"alg":"xchacha20poly1305-stream","kdf":"argon2id",…}` with a passphrase per user.
  Old clients refuse such heads, as section 2 says.

---

## 8. Test plan (Crow Test App first, Horizon later)

The Test App (`com.worrcc.crowtest`) writes `Documents/progress.json` on every launch and tap
(`testapp/Sources/CrowTestApp.swift`), so every launch is a local change. The desktop side is a
plain folder `~/crow-test-saves/` with a hand-edited `progress.json`.

1. **Connection test** against R2 passes. Against a read-only key it fails with a clear
   message.
2. **First push** from the iPhone: head.json and one snapshot appear. Run `unzip -l`, and
   `sha256sum` must match head.json.
3. **Pull to desktop**: the folder gets the iPhone's file. A second sync gives `UP_TO_DATE`.
4. **Edit on the desktop and push**. Open Crow on the iPhone, press Play: it pulls before
   launch, and the app shows the desktop's numbers.
5. **Conflict**: change both sides offline, then sync. Check each choice: keep this, keep
   other, keep both. Afterwards the pinned revision restores.
6. **Race**: two desktop clients push at the same moment. Exactly one wins; the other reports
   CONFLICT (the 412 path).
7. **Offline**: in airplane mode, Play is not blocked. The badge shows `Offline`, and the
   upload happens later.
8. **Interrupted pull**: kill Crow during the download, and again during the swap. Local data
   stays intact, and recovery runs on the next start.
9. **Corrupt snapshot**: overwrite a zip in the bucket. The pull refuses on the sha256
   mismatch.
10. **Determinism**: the Swift and Rust writers zip the same folder to the same sha256.
11. **Horizon**, only after steps 1 to 10 pass. Use a **copy** of a small world (about 10 MB):
    - Sync it to iOS. Check that it opens with the same inventory and position (player
      identity).
    - Play, return to Crow, then pull on desktop.
    - With the world open on desktop, sync shows `In use`.
    - Then try a 600 MB world and time it.

---

## 9. Risks and open questions for the owner

- **Size and time.** Each push uploads the whole world: 600 MB at 20 Mbit/s up takes about
  4 min, and Play waits for the pull. A later snapshot `format` (v2) could upload only changed
  region files by content hash. Is whole-world v1 acceptable?
- **Player identity.** Will you use the same player name or account on iPhone and PC? If not,
  the inventory may not follow the world.
- **Instances.** v1 syncs only the default instance's `saves/`. Do you need instances, mod
  packs or ports synced? If so, they need a mapping between desktop `instances/`, `ports/` and
  `horizon-packs/` and iOS `instances/<id>/`.
- **Game versions.** An older build cannot open a world that a newer build has upgraded:
  `upgrade_older_world` only moves forward. Should Crow warn (planned) or refuse a pull when
  `game.dataVersion` is newer than the local game?
- **Mods.** Worlds that use content mods need the same mods on both sides; v1 only warns, using
  `game.mods`. Mod storage (`.horizon-mod-data`) is not synced. Is that OK?
- **Settings.** Should `options.txt` stay unsynced in v1? It is per device: touch vs. keyboard.
- **Deletes.** v1 never deletes worlds remotely on its own. Do you want a "delete everywhere"
  action?
- **B2.** Its conditional-write support is unverified. Use R2 unless the probe passes on B2.
- **Encryption.** Is v1 without encryption acceptable for game saves?
- **A world killed mid-save.** If iOS kills the game during an autosave, a damaged world can be
  pushed. History (3 revisions) and the local backups make it recoverable, not prevented.
