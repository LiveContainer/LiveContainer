# Save sync on iOS (Crow)

The iOS side of [SYNC.md](SYNC.md). Setup of the bucket: [SYNC_SETUP.md](SYNC_SETUP.md).

## Where the code is

| Part | Path |
|---|---|
| Sync core, no UI (SwiftPM package) | `ios-sync/CrowSyncCore` |
| Tests (fake bucket, AWS vectors, zip fixture) | `ios-sync/CrowSyncCore/Tests/CrowSyncCoreTests` |
| Shared zip determinism fixture | `sync-fixtures/zip-store-v1` (`world/`, `expected.sha256`, `expected.zip`, `make_expected.py`) |
| Rust byte-compatibility fixture (read only) | `desktop/crates/crow-core/tests/vectors/zip-store-v1` |
| App glue: settings, timing, badges, Keychain | `LiveContainerSwiftUI/Crow/CrowSync.swift` |
| App screens: Sync settings, conflict sheet, Older versions, status card, launch cover | `LiveContainerSwiftUI/Crow/CrowSyncViews.swift` |
| CI | `.github/workflows/ios-sync-tests.yml` (every push: `swift test`, then an iOS build of the package) |

The app target links the package as a local Swift package: `LiveContainer.xcodeproj` has an
`XCLocalSwiftPackageReference` to `ios-sync/CrowSyncCore`, and the `LiveContainerSwiftUI` framework target
depends on the `CrowSyncCore` product. New `Crow/*.swift` files need no project edits, because
`LiveContainerSwiftUI/` is a file-system-synchronized group.

## What is implemented

**Core (`CrowSyncCore`)**
- SigV4: hand-rolled with CryptoKit. It is generic over headers and payload hash, so the AWS test vectors run
  as tests:
  - `get-vanilla`, `get-vanilla-query-order-key-case`, `get-utf8`, `get-header-value-trim` and
    `post-x-www-form-urlencoded` from the AWS SigV4 test suite;
  - the S3 "GET Object" example.
  - Crow's own requests sign `host;x-amz-content-sha256;x-amz-date` plus `if-match`/`if-none-match`, with
    `UNSIGNED-PAYLOAD`.
- S3 client: path-style URLs over `URLSession`, behind an `HTTPTransport` protocol. It does GET, PUT
  (conditional), DELETE and ListObjectsV2 with continuation tokens. Multipart kicks in above 64 MiB: 16 MiB
  parts, the condition goes on Complete, and a failure aborts the upload. A 200 response with an `<Error>` body
  is treated as an error.
- `zip-store-v1`: a streaming writer (two passes per file, CRC-32 then data, sha256 of the whole zip) and a
  strict reader.
  - The reader rejects: absolute paths, `..`, `.`, empty segments, `\`, NUL, duplicates, names that collide
    ignoring case (after NFC), methods other than 0, CRC mismatches, files outside include/exclude, archives
    over 16 GiB, and truncated archives.
  - ZIP64 is used only when needed, with the same rules as the Rust writer (see the header comment of
    `desktop/crates/crow-core/src/sync/zipstore.rs`).
- Globs per SYNC.md, matched on Unicode scalars (case-sensitive, no canonical equivalence). Fingerprint per
  section 4. Stream keys use NFC.
- `head.json` model: `parent` and `encryption` are always written, null when empty. Readers refuse
  `format > 1`, a non-null `encryption`, or an unknown `snapshot.format`, and the app shows "Update Crow".
- Sync engine (section 5):
  - the full decision table: nothing / push / pull / ask (deleted here) / adopt / conflict / up to date;
  - PUSH: `If-None-Match: *` on the snapshot, `If-Match` or `If-None-Match: *` on head.json. On a 412 the
    engine deletes the orphan snapshot and decides again.
  - PULL: size and sha256 check, a safety backup (the newest 3 are kept), extraction to
    `<root>/../.crow-sync/new-<rev>/`, then the swap.
  - Crash recovery: puts back `old-<rev>` and deletes `new-*`. It runs before each game's sync, including
    after a failed swap in the same Crow process.
  - GC: keeps `history[0..<3]` plus pins, and skips objects younger than 1 hour.
  - Conflict choices, "Download again" / "Stop syncing it", Restore and Delete for pinned versions.
  - World-in-use check: `flock(LOCK_EX|LOCK_NB)` on `<world>/<lock>`; the lock file is created if missing.
- Connection test (section 5):
  1. delete any stale probe;
  2. `If-None-Match: *` must succeed;
  3. a repeat must give 412;
  4. `If-Match: "0000"` must give 412;
  5. GET, List, DELETE.

  Anything else gives "does not support safe writes" and sync stays off.
- Retry schedule: 5 s, 15 s, 60 s, then 5 min.
- Remote revisions and lock paths are validated before they become local paths. Malformed ZIP64 fields,
  overflowing integers, encrypted entries and inconsistent local headers are refused. Single-stream pulls
  refuse existing directory symlinks instead of following them to unsynced files.

**App**
- Manifest: an optional `saves` key on each app (`CrowSaves`). It is additive and decoded leniently, so a
  malformed `saves` never breaks the library.
- Save path: `paths.ios` under the app's selected LC data container (`LCContainer.containerURL`). That covers
  private and shared (app-group) containers. The Test App's root is therefore
  `…/Data/Application/<container>/Documents`.
- Crow Settings → **Save sync**:
  - endpoint, region (default `auto`), bucket, path prefix, access key ID, secret, device name (default:
    the device's name);
  - **Test connection**, per-game toggles, **Sync now**, the last status per game, and **Turn sync off**.
  - The access key ID and secret go only in the Keychain: `kSecClassGenericPassword`, service `crow.sync`,
    `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`.
  - Sync turns on only after the test passes, and it turns off again when any setting or the key changes.
  - The device ID is a UUIDv4 made once, kept in `UserDefaults`.
- App page: a **Save sync** card with the badge and **Sync now**, an **Older versions** list (Restore /
  Delete), and **Turn on** while the game's sync is off.
  - Badges: `Synced <time>`, `Waiting to upload`, `Offline – will retry`, `In use`,
    `Conflict – tap to choose` (tapping opens the choice), `Error: <reason>`.
- Conflict sheet:
  - both sides: device name, time, size, and the game build when the head has one;
  - **Keep this device**, **Keep other device**, and **Keep both** (worlds only);
  - a confirmation before a sixth pin would drop the oldest one.
- Timing:
  - **Play**:
    - syncs the app's streams first, behind the launch cover ("Syncing saves…", MB of total);
    - **Play without syncing** appears after 3 s. It stops only the network part: a swap that has started
      finishes first, because launching ends Crow's process;
    - an offline or failed sync launches anyway;
    - when the network monitor reports no connection, Play launches immediately;
    - a conflict opens the choice instead of launching.
  - **Crow launch and foreground**: syncs all enabled games, which pushes after a game session. Background
    time is used only through `beginBackgroundTask`.
  - **Multitask mode**: a stream without a `lock` (the Test App) is skipped while LC shows the app running.
  - Automatic sync, manual sync and conflict/restore choices serialize per app. Skipping Play cancels a
    shared network operation and waits for any file swap already applying. Cancelling an older Play
    request cannot launch it after a newer request starts.
- Launch cover (DESIGN_PASS finding 27): the app icon, "Launching <name>…" or "Syncing saves…", a progress
  line, and **Hide** / **Cancel** / **Play without syncing** buttons, all at least 44 pt.

## Configure with the Crow Test App (SYNC.md test plan)

1. Install **Crow Test App** (`com.worrcc.crowtest`) from the Library. Open it once so it writes
   `Documents/progress.json`.
2. Crow → Library → gear → **Save sync**. Enter the values from SYNC_SETUP.md A.4 and tap
   **Test connection**. It must say "Connected. Sync is on."
   - Test plan step 1: a read-only key must fail with "Check your key".
3. Under **Games**, turn on **Crow Test App**, or tap **Turn on** on its page. Sync runs at once.
   - Step 2: the bucket then holds `crow/v1/crow-test-app.progress/main/head.json` and
     `snapshots/<rev>.zip`. Check that `unzip -l` lists `progress.json` and that `sha256sum` matches
     `snapshot.sha256`.
4. Steps 3 and 4: sync on the desktop, edit `taps`, and push. On the phone, press **Play**: the cover shows
   "Syncing saves…", then the app shows the desktop's numbers.
5. Step 5, conflict:
   1. open the Test App in airplane mode;
   2. edit and push on the desktop;
   3. turn airplane mode off and open Crow (or tap **Sync now**). The badge shows
      `Conflict – tap to choose`.
   - Try **Keep this device**, then **Older versions → Restore**, and **Keep other device**.
   - **Keep both** is shown only for games with one folder per save (Horizon worlds), as on desktop.
6. Step 7, offline: in airplane mode, Play is not blocked and the badge shows `Offline – will retry`.
7. Automated cases exercise steps 8 to 10 (interrupted pull, corrupt snapshot, determinism), using the
   fake bucket and both ZIP fixtures. Repeat them on a device before using valuable saves.

## Choices where SYNC.md was open (literal reading, matched to the Rust client where it exists)

- **"Local folder exists"** means the synced file set is not empty. For `split: none` the root is the app's
  whole `Documents`, which exists even when `progress.json` does not.
- **Head `name`** for `split: none` is `"main"`, the same as the Rust client.
- **Keep both** for `split: none` is refused: one folder cannot hold two saves. The Rust client does the same.
  SYNC.md test plan step 5 asks to try it on the Test App. **Owner decision:** keep this, or make Keep both
  save the other side as a local backup.
- **Keep both copy name**: `<name> (<device> <yyyy-mm-dd>)`. The device name is cleaned with Horizon's
  `target_folder` rule. If the name is taken, ` (2)`, ` (3)` … is appended, as in the Rust client.
- **PULL for `split: none`**: renames each file over the old one, and also removes synced files that the
  snapshot lacks (they are in the safety backup), so the folder matches the snapshot.
- **PUSH**: the state stores the fingerprint taken under the lock at snapshot time, not after the upload, so
  edits made during an upload stay "changed".
- **Crash recovery**: a sidecar `.crow-sync/old-<rev>.name` records which world `old-<rev>` was. It is
  device-local.
- **State file**: also stores `ignored: true` for "Stop syncing it" (device-local, and the Rust client does
  the same). `pending` is `"retry"` after a network error.
- **Backup file name**: `yyyyMMddTHHmmssSSSZ.zip` in UTC.
- **409 from S3** (AWS's answer to racing conditional writes) is treated like 412 during sync. The connection
  test still requires 412.
- **Remote world names** must be one plain path component that hashes to the stream key. Anything else is
  refused, so a hostile head cannot write outside `saves/`.
- **Keychain**: the brief said `kSecAttrAccessibleAfterFirstUnlock`. SYNC.md §7 says the stricter
  `…AfterFirstUnlockThisDeviceOnly`, which is used. The access key ID is in the Keychain too.
- **Per-game sync is off by default.** Turn it on per game. The manifest has `saves` for Horizon as well, and a
  world can be hundreds of MB.

## Verified vs. not

- **Configured CI checks** (`ios-sync-tests.yml`, macOS runner): `swift test` exercises:
  - the AWS vectors;
  - zip determinism against the independent Python writer (`sync-fixtures/zip-store-v1/expected.sha256`)
    and exact bytes, sha256, file lists and stream keys from the Rust client's
    `desktop/crates/crow-core/tests/vectors/zip-store-v1/expected.zip` and `expected.json`;
  - the reader reject rules and ZIP64 (forced with small limits);
  - the sync table with two simulated devices over an in-memory bucket that honours conditional writes:
    first push, pull, up to date, adopt, the conflict choices, the 412 race (orphan deleted, ends in
    CONFLICT), offline then retry, interrupted download, interrupted swap then recovery, corrupt snapshot
    refused, world in use, deleted here, GC (3 kept, young objects spared), multipart, a newer head refused,
    a traversal name refused, and the connection test (pass, no conditional writes, bad key, offline);
  - cancellation after download leaves the existing save intact; safety backups retain the newest three;
  - unsafe revision and lock paths, existing directory symlinks, malformed ZIP64 extras and integer
    overflows are refused.
- The same workflow builds the package for iOS; `build.yml` archives the whole app and publishes
  `Crow.ipa`. A green run verifies compilation, not device behavior. Check the run for the exact commit
  being installed; this document does not assert a CI result for future edits.
- **Not verified**:
  - any real bucket (R2, B2): the owner has none yet;
  - the app UI on a device;
  - Keychain behaviour under LiveContainer;
  - a real multipart upload;
  - real `URLSession` progress callbacks;
  - the recorded R2 request vector that SYNC.md §7 mentions (there is no bucket to record one from).

## Known gaps

- External-folder containers (LC containers with a storage bookmark) are skipped: no security-scoped access.
- There is no **Backups** browser in settings yet. Safety backups are in Crow's
  `Library/Application Support/sync-backups/<gameId>/<streamKey>/`.
- The `game` field of head.json (`build`, `dataVersion`, `mods`) is not filled in yet. The conflict sheet shows
  the build when the other client wrote one.
- A stream marked "Stop syncing it" has no "resume" button yet. Deleting the app's sync state brings it back.
- Security note: guest apps run inside Crow's process and sandbox, so a malicious guest could read the Keychain
  item. Use a key scoped to the one bucket with Object Read & Write only, as SYNC_SETUP.md says.
