# Crow design: how the launcher hooks into LiveContainer

Crow is this LiveContainer fork with one extra tab, **Library**, that installs, updates and launches the
apps listed in a JSON manifest. Crow is LC's own host UI, not a guest app. So none of the guest-side limits in
the old standalone Crow apply: no URL-scheme round trip through iOS, no clipboard, no "Please restart
LiveContainer to install apps" guard. That guard lives in `TweakLoader/UIKit+GuestHooks.m` and only fires
when a *guest* opens `livecontainer://install`, so it stays unchanged.

All line numbers refer to upstream commit `f7965ef`.

## LC call sites Crow uses

| Need | LC code | Notes |
|---|---|---|
| Install IPA (file or URL) | `LCAppListView.installFromUrl(urlStr:)` (L835) calls `installIpaFile(_:)` (L590) | `installIpaFile` unzips, picks the folder `<bundleID>.app`, asks "replace / install as new" if the bundle id exists (L659-685), moves, signs with ZSign (`patchExecAndSignIfNeed`), copies settings from the replaced app, and appends a new `LCAppModel` to `sharedModel.apps`. |
| Entry point into the above | `LCAppListView.handleURL(url:)` (L1164), driven by `sharedModel.deepLink` in `.onAppear` / `.onChange(of: deepLink)` (L399-415), guarded by `selectedTab == .apps` | This is what `LCTabView.dispatchURL` uses for `livecontainer://` URLs. A `file://` deep link goes straight to `installFromUrl`. |
| Download with progress/cancel | `DownloadHelper` (`Views/AppList/LCDownloadView.swift`), created once in `LCTabView` and passed down as an `EnvironmentObject`; its progress/cancel overlay (`downloadAlert`) covers the whole tab view | |
| Installed apps | `DataManager.shared.model.apps` and `.hiddenApps` (`[LCAppModel]`), loaded at startup in `LiveContainerSwiftUIApp.swift` (L68). `appInfo.bundleIdentifier()`, `appInfo.relativeBundlePath` (folder name), `appInfo.bundlePath()`, `appInfo.installationDate` | `appInfo.version()` returns `CFBundleShortVersionString` first, so Crow reads `CFBundleVersion` from `bundlePath()/Info.plist` itself. |
| Launch | `handleURL` for `livecontainer-launch?bundle-name=<relativeBundlePath>` calls `launchAppWithBundleId` (L985), which calls `LCAppModel.runApp(...)` | Handles locked/hidden apps (Face ID), JIT, multitask and the container-in-use check. Crow does **not** call `runApp` itself: `app.delegate` is only set in `LCAppListView.onAppear`, so a direct call before the Apps tab has been shown would silently skip the JIT and multitask prompts. |

LC's own Sources tab works the same way: it switches `selectedTab` to `.apps` and posts an install request
(`LCAltStoreSourcesView.install`, L690).

## How Crow hooks in

The hook is an in-process message through `SharedModel`; LC's `View` methods are never called directly.
`installIpaFile` and the rest depend on `@State`, `@StateObject` alerts and environment objects of the
`LCAppListView` instance, and those alerts only show while that tab is on screen.

1. **Install / Update**
   1. Crow checks that it may install: no download already running, and `multiLCStatus != 2` (a secondary LC
      refuses installs).
   2. Crow downloads the manifest's `ipa` URL with LC's shared `DownloadHelper` to
      `tmp/Crow-<id>.ipa`. The Library page shows the percentage, LC's overlay shows the progress bar and
      **Cancel**, and Crow reports HTTP errors and cancels itself.
   3. Crow stores a pending record `{id, bundleID, build, startDate}`. For **Update** it also sets
      `sharedModel.crowAutoReplaceBundleID = bundleID`.
   4. Crow sets `sharedModel.selectedTab = .apps`, then `sharedModel.deepLink = file://…/Crow-<id>.ipa`, in that
      order, because the deep-link guard checks the tab. From there it is LC's normal install: progress bar,
      signing, error alerts.
   5. **Only change to LC's install code** (`installIpaFile`, about 6 lines): when
      `crowAutoReplaceBundleID` equals the new bundle id and an app with that id exists, LC skips the
      "replace / install as new" alert and takes the first *replace* option. The flag is read and cleared at
      the top of `installIpaFile`, so it applies to one install only. Without it, LC's alert offers "install as
      new", which would create a `<bundleID>_<timestamp>.app` duplicate with a separate container.
   6. Crow watches `sharedModel.apps`. When a model with the pending bundle id appears with
      `installationDate >= startDate`, Crow records the build, deletes the temporary IPA and switches back to
      the Library tab. If LC refuses, the user cancels, or signing fails, no such model appears: LC's own
      error alert stays on screen and Crow records nothing.
2. **Play**: `selectedTab = .apps`, then
   `deepLink = livecontainer://livecontainer-launch?bundle-name=<relativeBundlePath of the matched model>`.
   Crow uses the real folder name, not `bundleID + ".app"`.
3. **Status** (Updates / Installed / Available): the first model in `apps + hiddenApps` whose
   `bundleIdentifier()` equals the manifest's `bundleID`. Its build is `CFBundleVersion` from its Info.plist
   when that is an integer, otherwise the build Crow recorded in `UserDefaults` (`crow.installedBuilds`) when
   it installed it. Crow observes `SharedModel`, so status updates by itself when an install lands or the
   user deletes an app in the Apps tab.

## UI

- New `LCTabIdentifier.crow` tab, **Library**, placed first and now the default tab. Sources, Apps, Tweaks and
  Settings are unchanged, so every LC feature is still there.
- Library has sections Updates / Installed / Available, app pages (hero, Install / Update / Play, version
  info, changelog, screenshots), and a gear button that opens Crow settings (manifest URL, reload, source).
- The Steam-style dark theme is applied only to the Crow subtree (`.environment(\.colorScheme, .dark)`), so LC's
  tabs keep the system appearance. The views use only iOS 15 APIs (the deployment target is 15.0).
- Manifest loading order: remote URL, then cache (`Caches/crow-apps.json`), then the copy of the repo-root
  `apps.json` that CI places in the app bundle.

## Identity

The bundle id stays `com.kdt.livecontainer`. Keychain groups (`com.kdt.livecontainer.shared.N`, checked in
`LCJITLessDiagnoseView`), the SideStore app-group path `Apps/com.kdt.livecontainer/App.app`
(`LCUtils.changeMainExecutableTo`) and the `sidestore-com.kdt.livecontainer` scheme all depend on it. Only
the display name changes to "Crow". `livecontainer` must stay the first `CFBundleURLTypes` entry, because
`LCUtils.appUrlScheme` reads index 0 and anything else marks the app as a secondary LC. `crow://` is a second
entry and is handled like `livecontainer://`.

Consequence: sideloading Crow with the same SideStore account replaces an existing stock LiveContainer install
and keeps its data and apps.
