# Crow desktop (Linux, Windows, macOS)

Crow desktop is the desktop counterpart of the iOS Crow tab. It is a Steam-style launcher: it reads
the same `apps.json`, installs and updates the desktop builds of those apps, starts them, and syncs
their saves with the iPhone through the same S3 bucket ([SYNC.md](SYNC.md)).

It is a [Tauri 2](https://tauri.app) app in [`desktop/`](../desktop):

| part | what it is |
|---|---|
| `desktop/crates/crow-core` | Pure Rust library, no UI. Manifest model and loading, version check, installs, launch, and the whole sync engine (SigV4, S3, `zip-store-v1`, head.json, state machine). All tests live here. |
| `desktop/src-tauri` | The Tauri app: commands that wrap crow-core, events for progress, the OS keyring. |
| `desktop/ui` | Plain HTML, CSS and JavaScript with no build step. `mock.js` lets you open `ui/index.html` in a browser with sample data. |
| `.github/workflows/desktop.yml` | Tests, builds unsigned bundles for the 3 systems, and publishes them to the rolling release `desktop-latest`. |

## Install and run

Download from the [`desktop-latest` release](https://github.com/Worrcc/crow-lc/releases/tag/desktop-latest).
The builds are **unsigned**, so each system warns the first time.

- **Linux (x86-64)**: `Crow-linux.AppImage`. Run `chmod +x Crow-linux.AppImage`, then
  `./Crow-linux.AppImage`. You can also install `Crow-linux.deb` with `sudo apt install ./Crow-linux.deb`
  on Debian or Ubuntu. Sync keys are stored with the Secret Service, so a keyring such as GNOME
  Keyring or KWallet must be running. Without one, "Save keys" reports an error.
- **Windows (x64)**: run `Crow-windows-setup.exe`. SmartScreen shows "Windows protected your PC".
  Click **More info**, then **Run anyway**. Keys go to the Windows Credential Manager.
- **macOS (Apple Silicon only)**: open `Crow-macos.dmg` and drag Crow to Applications. Gatekeeper
  says the app "cannot be opened because the developer cannot be verified" or "is damaged". You
  have two ways past it:
  - Right-click Crow, choose **Open**, then **Open** again.
  - Or run `xattr -dr com.apple.quarantine /Applications/Crow.app`.

  `Crow-macos.app.zip` holds the same app without the disk image. Keys go to the login Keychain.

Crow keeps its own data in `<data_dir>/crow/`, where `<data_dir>` is `~/.local/share` (Linux),
`%APPDATA%` (Windows) or `~/Library/Application Support` (macOS):

| path | content |
|---|---|
| `settings.json` | App list URL, sync settings (no secrets), device id and name, per-app sync switches and folders |
| `installed.json` | Installed builds and the download history |
| `apps/<id>/` | Installed apps |
| `cache/` | `apps.json` copy, snapshots being uploaded or downloaded |
| `sync/<gameId>/<streamKey>.json` | Sync state per stream (SYNC.md section 4) |
| `sync-backups/<gameId>/<streamKey>/` | Safety backups made before each pull (newest 3) |

## Sync an existing Horizon

Crow can sync the Horizon you already run outside Crow; no Crow download or reinstall is needed.

1. Open **Settings → Save sync**. Enter the bucket, endpoint, region, prefix and device name
   from [SYNC_SETUP.md](SYNC_SETUP.md), save, then enter and save the access key ID and secret.
2. Click **Test connection** and wait for success.
3. Open **Minecraft Horizon** in the Library (labelled **Installed outside Crow**). In **Sync**,
   check the resolved save folder and detected worlds. Crow automatically honours `$HORIZON_HOME`;
   otherwise it uses `~/.local/share/horizon/saves` on Linux, `%APPDATA%\horizon\saves` on Windows,
   or `~/Library/Application Support/horizon/saves` on macOS. **Edit → Save folder** or **Browse**
   sets a per-app override; it must already exist and be a directory. An empty override restores
   the automatic path. Linux Browse uses `zenity` or `kdialog`; Edit also works without either.
4. Turn on **Enable sync** (off by default), then click the app's **Sync now**, or one world's
   button. The first-sync dialog lists each world, its action and the total transfer size before
   anything uploads or downloads. **Push** uploads local world files; **pull** downloads a remote
   save; **adopt** compares both and records the shared revision if identical. If they differ,
   the existing conflict dialog waits for your choice. Upload totals count world-file bytes;
   ZIP headers add a little overhead. Confirm to proceed, or cancel to leave first sync pending.
5. Close a world before syncing it. **In use** means Horizon holds its `session.lock` OS lock;
   Crow skips that world. Pulls back up existing synced files under Crow's `sync-backups/` first.

Only the **default instance's saves** are in scope for v1; instance managers and mod storage are
not synced. Use the same player name/account on both devices (see [SYNC.md section 0](SYNC.md#0-facts-about-horizon-saves)).

With no launch command, use **Open save folder** and **Sync now**, and run Horizon as usual.
Optionally save a **Launch command** (executable path plus arguments; double-quote paths containing
spaces). **Play** syncs before starting that process and waits for it to exit before syncing again.
Point it at the game process or a launcher that waits for the game; a launcher that exits early
cannot signal when play finishes. The world lock still protects an open world.

**Desktop additions to SYNC.md:** every previously unseen stream requires first-sync confirmation,
including worlds discovered later. Known streams then sync at startup, around Play and on Sync now
while enabled. The desktop automatically honours `HORIZON_HOME`, stores folder overrides and an
optional launch command per app, and records the local save root in state so a different root asks
again. Changing bucket settings turns app toggles off. These are local safeguards; the bucket
layout and shared wire formats are unchanged. Read-only discovery does not create lock files;
actual sync acquires the exclusive OS lock as required by the spec.

## Screens

- **Library**: Updates, Installed and Available sections. Each card shows the icon, name, version,
  status pill, sync badge, and an Install, Update or Play button. Apps without a build for this
  system but with saves for it show "Installed outside Crow" and remain syncable. Apps with
  neither show "Not on Linux" (or Windows, or macOS).
- **App page**: a hero blurred from the icon, Install/Update/Play, an info card, What's new, About,
  and Save sync (on/off switch, Sync now, Older versions with Restore and Delete).
- **Download bar** at the bottom: progress, MB done of total, speed, "Verifying…", and Cancel. It
  also shows save uploads and downloads.
- **Downloads**: the active download with speed and time left, and recently completed installs.
- **Settings**:
  - the app list URL and Reload
  - sync settings: endpoint, region, bucket, prefix and device name
  - the access key ID and secret, kept only in the OS keyring
  - **Test connection**
  - a switch and an optional save-folder override for each app with `saves`
  - **Sync now**
- **Conflict dialog**: both sides with device, time, size and build, and the choices Keep this
  device, Keep other device and Keep both. A save deleted here shows Download again or Stop
  syncing it.

## Manifest: desktop downloads

This is an optional `desktop` key on an app entry in `apps.json`. It is additive: iOS ignores it.
This file is its reference, since `apps.json` has no other schema document.

```json
"desktop": {
  "linux":   { "url": "https://…/app-linux-x86_64.tar.gz", "sha256": "…", "archive": "tar.gz", "exec": "app-linux-x86_64/app", "args": [] },
  "windows": { "url": "https://…/app-windows-x64.zip", "archive": "zip", "exec": "app-windows-x64/app.exe" },
  "macos":   { "url": "https://…/app-macos-arm64.zip", "archive": "zip", "exec": "App.app/Contents/MacOS/app" }
}
```

| field | meaning |
|---|---|
| key | `linux`, `windows` or `macos`. Without a download, an app with saves for this system shows "Installed outside Crow"; otherwise "Not on <system>". |
| `url` | The download. GitHub release asset URLs work. |
| `sha256` | Optional, lowercase or uppercase hex of the whole download. If present, a mismatch refuses the install. |
| `archive` | `zip`, `tar.gz` or `none` (a single file, saved as `exec`). |
| `exec` | The program to start, relative to the app folder, always with `/`. It must exist after extraction or the install is refused. On Linux and macOS Crow marks it executable. It starts in its own folder. |
| `args` | Optional arguments. |

Rules:

- **Versions.** `version` and `build` are the app's own fields, shared with iOS. The desktop
  install records the `build` it installed, and an update shows when the manifest's `build` is
  higher. This is the same integer rule as iOS. So bump `build` only when a desktop download (or
  the ipa) really changed; there is no separate desktop build number.
- **Install.** Crow downloads to `cache/`, checks `sha256`, then extracts into
  `apps/<id>.new/` and checks `exec`. Only then does it swap the folder into `apps/<id>/`, so a
  failed update keeps the old install. Zip and tar entries that would escape the folder are
  refused.
- **Play.** Crow syncs the app's saves, starts `exec`, waits for the process to exit, then syncs
  again.

**Horizon.** `Worrcc/Horizon-iOS-worc` publishes only iOS releases (`Horizon.ipa`, `block_info.hmod`),
so its `apps.json` entry has no `desktop` key. Upstream Horizon ships desktop game archives
(`horizon-linux-x86_64.tar.gz` holding `horizon-linux-x86_64/horizon-client`, and
`horizon-windows-x64.zip` with `horizon-client.exe`). Those archives need the files that the Horizon
launcher prepares from your own Minecraft copy (`horizon-prepare`), so a bare install would not run
yet. When the fork publishes a desktop asset, the entry would look like this:

```json
"desktop": {
  "linux": { "url": "https://github.com/Worrcc/Horizon-iOS-worc/releases/download/<tag>/horizon-linux-x86_64.tar.gz",
             "archive": "tar.gz", "exec": "horizon-linux-x86_64/horizon-client" }
}
```

**Crow Test App.** It is an iOS-only SwiftUI app with no desktop build, so it has no `desktop` key.
Its saves can still sync from the desktop. On the desktop, `~/crow-test-saves/progress.json` is the
stream (SYNC.md section 8).

## Saves

Crow reads `saves` from `apps.json` exactly as in [SYNC.md](SYNC.md) section 1. The folder is
`saves.paths.<linux|windows|macos>` with `{data}` and `{home}` expanded, and it can be overridden
per device on the app page or in Settings. `HORIZON_HOME` is honoured automatically. Sync stays off
until **Test connection** passes, and each app's switch defaults off. New streams also require
first-sync confirmation. For enabled apps and confirmed streams, sync runs:

- at Crow startup, together with crash recovery
- before Play, and again when the game process exits
- on **Sync now**

After a network or 5xx error it retries after 5 s, 15 s, 60 s, then every 5 min.

## What is shared with iOS

Only data formats are shared, since the iOS client is Swift inside LiveContainer:

- `apps.json`, and its `saves` key
- the sync protocol: bucket layout, head.json, `zip-store-v1`, stream keys, state machine,
  conflict policy and connection test
- test vectors in
  [`desktop/crates/crow-core/tests/vectors/zip-store-v1/`](../desktop/crates/crow-core/tests/vectors/zip-store-v1):
  - zipping `world/` with the rules in `expected.json` must give `expected.zip` byte for byte
  - the stream keys of 4 names, including the NFC and NFD forms of the same name
  - the zip was checked with Python's `zipfile`, and the stream keys were computed separately
    in Python
  - the Swift writer should run the same test
- SigV4: the unit tests in `src/sync/sigv4.rs` use AWS's published examples:
  - S3 GET Object with Range
  - PUT Object
  - GET `?lifecycle`
  - list `?max-keys=2&prefix=J`
  - the `get-vanilla` suite case

  Swift can use the same inputs.

## How the desktop reads SYNC.md where it leaves room

These are choices made where the spec is silent. They are listed so the Swift client can match
them, or the spec can be updated:

1. **SigV4 is hand-rolled** (`sigv4.rs`, about 60 lines with HMAC-SHA256), not the `aws-sigv4`
   crate that section 7 suggests. It signs exactly `host;x-amz-content-sha256;x-amz-date` plus
   `if-match`/`if-none-match` with `UNSIGNED-PAYLOAD`, matching the Swift plan. It passes the AWS
   vectors above.
2. **ZIP64 details.** An entry gets a ZIP64 extra iff its size is >= `0xFFFFFFFF`; the central
   header also gets one iff its offset is >= `0xFFFFFFFF`. Version needed is 45 for that entry
   only. The ZIP64 end records are written iff there are >= 65,535 entries, or the directory size
   or offset is >= `0xFFFFFFFF`. The comment at the top of `zipstore.rs` has the details.
3. **"Local folder exists"** means the synced file set is not empty. An empty or missing folder
   counts as missing, so an empty `~/crow-test-saves` pulls instead of conflicting.
4. **Push fingerprint.** After a push the state stores the fingerprint taken under the lock when
   the snapshot was written, not one recomputed after the upload. An edit made during the upload
   is then still seen as a change. Pulls recompute the fingerprint from disk, as the spec says.
5. **Names.**
   - head.json `name` is `main` for `split: none`.
   - Backups are named `YYYYMMDDTHHMMSSZ.zip`, because `:` is not allowed on Windows.
   - The Keep both folder is `<name> (<device> <yyyy-mm-dd>)`, with the device name cleaned by
     Horizon's `target_folder` rule (for example `Worc_s iPhone`), and ` (n)` added if it already
     exists.
   - A remote stream whose `name` is unsafe is refused: path characters, a leading `.`, Windows
     reserved names, or a name whose `sha256` key does not match its stream.
6. **Keep both** exists only for `split: folders`. With `none` there is no second folder to put
   the other copy in.
7. **Pins.** Above 5 pins, Keep this device stops with "Delete one under Older versions first"
   instead of asking to drop the oldest. Restore pulls the pinned snapshot, checks it by size and
   zip CRCs (pins carry no sha256), and then pushes it as the new head.
8. **`split: none` pull** deletes local files in the synced set that are not in the snapshot, so
   the folder matches the remote. A backup is made first.
9. **Crash recovery** writes `.crow-sync/old-<rev>.world` with the folder name before the swap,
   so recovery knows where `old-<rev>` belongs. Recovery runs at the start of every sync of the app,
   including the one at startup, so only while sync is on for that app. An `old-*` folder with no marker is left alone.
10. **HTTP 409** (S3 `ConditionalRequestConflict`) is treated like 412.
11. **Stop syncing it** stores `"ignored": true` in the local state file. That file is local only.
12. **`game` in head.json** holds only `build`, the installed desktop version. `dataVersion` and
    `mods` are not read on the desktop.
13. **No "Play without syncing".** Desktop Play waits for the sync before starting (errors never
    block). There is no "Play without syncing" button, so a long first pull of a big world delays
    the launch.

## Tradeoffs

- Tauri uses the system webview: WebKitGTK on Linux, WebView2 on Windows and WKWebView on macOS.
  Bundles are small (a few MB), but rendering differs slightly between systems. The UI therefore
  uses plain CSS only.
- The macOS build is Apple Silicon only, because `macos-latest` runners are arm64. An Intel build
  would need a second job with `--target x86_64-apple-darwin`.
- Nothing is signed or notarized. That is free, but every system warns, as described above.
- Each sync uploads the whole world (SYNC.md section 9).

## Build it yourself

```sh
cd desktop
cargo test -p crow-core            # needs no system libraries
npx @tauri-apps/cli@2 build        # needs the Tauri prerequisites (Linux: libwebkit2gtk-4.1-dev etc.)
```

Releases: run the `desktop` workflow by hand, or push a tag `desktop-v*`. Both upload to
`desktop-latest`.
