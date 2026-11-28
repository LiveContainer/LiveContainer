# Crow

Crow is a Steam-style launcher, installer and updater for your own sideloaded iOS apps. It is also the
container that runs them. Crow is a fork of [LiveContainer](https://github.com/LiveContainer/LiveContainer)
(forked at upstream commit `f7965ef`). LiveContainer's runtime is unchanged: guest loading, ZSign signing, path
and bundle redirection, multitasking, JIT. On top of it, Crow adds a **Library** tab that reads a JSON manifest
(`apps.json`) and installs, updates and plays the apps listed there.

Sideload `Crow.ipa` once with SideStore. You don't need stock LiveContainer as well.

- Download: <https://github.com/Worrcc/crow-lc/releases/download/latest/Crow.ipa>. This is an unsigned
  rolling build: CI rebuilds it from `main`, and SideStore signs it.
- Source: <https://github.com/Worrcc/crow-lc>
- How Crow hooks into LiveContainer: [docs/CROW_DESIGN.md](docs/CROW_DESIGN.md)

## Install

1. Install SideStore on the device.
2. In SideStore, tap **+** and pick `Crow.ipa`. Choose **Keep App Extensions** if you want multitasking.
3. Open Crow. The **Library** tab is first. LiveContainer's own **Sources / Apps / Tweaks / Settings** tabs are
   still there and work as in LiveContainer.

Crow keeps LiveContainer's bundle id (`com.kdt.livecontainer`), because keychain groups, the SideStore app group
and SideStore's refresh scheme depend on it. As a result, installing Crow from the same SideStore account
**replaces an existing stock LiveContainer**. LiveContainer's apps and data stay in place and show up in Crow.

## Using it

- **Library** has three sections: **Updates**, **Installed** and **Available**. Pull down to reload the
  manifest. The gear button opens Crow settings, where you set the manifest URL.
- **Install**: Crow downloads the IPA, showing progress with a Cancel button. It then passes the file to
  LiveContainer's own installer, so you see LiveContainer's install progress, signing and any error in the
  **Apps** tab.
- **Update**: same as Install, but it replaces the installed app without asking. The app's containers and
  settings are kept.
- **Play**: starts the app through LiveContainer's normal launch path, including Face ID for locked apps, JIT
  and multitask settings.
- Installed state comes from LiveContainer's own app list, matched by `bundleID`. The installed build is the
  app's `CFBundleVersion` when that is an integer. Otherwise Crow uses the build it recorded when it installed
  the app.

## The manifest (`apps.json`)

The repo-root [`apps.json`](apps.json) is the only copy. CI bundles it into the app as the offline fallback, and
it is also the hosted file. The default URL is
`https://raw.githubusercontent.com/Worrcc/crow-lc/main/apps.json`. Crow loads the remote file first, then its
cached copy, then the bundled one.

| field | required | meaning |
|---|---|---|
| `id` | yes | stable unique id |
| `name`, `summary`, `description`, `version` | yes | display text |
| `build` | yes | integer that only goes up and drives updates. **Make it equal to the IPA's `CFBundleVersion`.** |
| `bundleID` | yes | `CFBundleIdentifier` inside the IPA |
| `ipa` | yes | direct https download URL of the IPA |
| `developer`, `icon`, `hero` (460x215), `screenshots`, `size` (bytes), `changelog` | no | display |

To add an app, append an entry to `apps` and push. Here is Slime Rancher 2 as an example (replace the URLs and
bundle id with your real ones):

```json
{
  "id": "slime-rancher-2",
  "name": "Slime Rancher 2",
  "developer": "Worrcc",
  "summary": "Slime Rancher 2 on iPhone.",
  "description": "Port of Slime Rancher 2 for iOS. Requires your own copy of the game data.",
  "icon": "https://github.com/Worrcc/ranchport/raw/main/assets/icon.png",
  "hero": "https://github.com/Worrcc/ranchport/raw/main/assets/hero.png",
  "screenshots": [],
  "version": "0.1.0",
  "build": 1,
  "bundleID": "io.github.worrcc.ranchport",
  "ipa": "https://github.com/Worrcc/ranchport/releases/download/latest/RanchPort.ipa",
  "size": 0,
  "changelog": "First build."
}
```

To ship an update, upload the new IPA, then raise `version` and `build`. Crow lists the app under Updates the
next time it reloads. GitHub's raw CDN can serve an old copy for a few minutes.

## Known limits

- Not yet tested on a device. CI only proves that it compiles and packages.
- Install and Play switch to the **Apps** tab, because that is where LiveContainer's installer and launcher run
  and show their prompts. Tap **Library** to go back.
- An app whose `CFBundleVersion` is not an integer, and that Crow did not install, shows as "Update" until Crow
  installs it once.
- Apps that don't run in LiveContainer don't run in Crow either. See LiveContainer's compatibility list below.
- A secondary LiveContainer ("multiple LiveContainers") refuses installs, as upstream does.
- If LiveContainer is already installing something, it ignores Crow's request. Wait for that install to finish,
  then tap Install or Update again.

## Building

Push to `main` or run the **Build Crow** workflow (`.github/workflows/build.yml`). It archives on a macOS
runner, packages `Payload/LiveContainer.app` with `apps.json` into `Crow.ipa`, and replaces the `latest`
release.

## License and attribution

Crow is a fork of LiveContainer by the LiveContainer contributors and is licensed under the
[GNU Affero General Public License v3.0](LICENSE), like upstream. The full source of this fork is at
<https://github.com/Worrcc/crow-lc>. Crow's own code is in `LiveContainerSwiftUI/Crow/`.

---

# LiveContainer (upstream documentation)

The rest of this file is upstream LiveContainer's README. It still describes the runtime that Crow is built on.

## Requirements

- iOS/iPadOS 15+
   + Multitasking requires iOS/iPadOS 16.0+
- AltStore 2.0+ / SideStore 0.6.0+


# Features & Guides

### Installing Apps
- Open LiveContainer, tap the plus icon in the upper right hand corner and select IPA files to install.
- Choose the app you want to open in the next launch.
- You can long-press the app to manage it.

### [Add Apps to Home Screen](https://livecontainer.github.io/docs/guides/add-to-home-screen)

### [Multiple LiveContainers](https://livecontainer.github.io/docs/guides/multiple-livecontainers)
Using multiple LiveContainers allows you to run multiples different apps simultaneously, with *almost* seamless data transfer between the LiveContainers.

### [Multitasking](https://livecontainer.github.io/docs/guides/multitask)
You can now launch multiple apps simultaneously in in-app virtual windows. These windows can be resized, scaled, and even displayed using the native Picture-in-Picture (PiP) feature. On iPads, apps can run in native window mode, displaying each app in a separate system window. And if you wish, you can choose to run apps in multitasking mode by default in settings.

To use multitasking, hold its banner and tap **"Multitask"**. You can also make Multitask the default launch mode in settings.

>[!Note]
>1. To use multitasking, ensure you select **"Keep App Extensions"** when installing via SideStore/AltStore.  
>2. If you want to enable JIT for multitasked apps, you’ll need a JIT enabler that supports attaching by PID. (StikDebug)

### [JIT Support](https://livecontainer.github.io/docs/guides/jit-support)
### [Installing external tweaks](https://livecontainer.github.io/docs/guides/tweaks)
### [Multiple Containers/External Containers](https://livecontainer.github.io/docs/guides/containers-and-external-data)
### [Hiding Apps](https://livecontainer.github.io/docs/guides/lock-app)

### Fix File Picker & Local Notification
Some apps may experience issues with their file pickers or not be able to apply for notification permission in LiveContainer. To resolve this, enable "Fix File Picker" & "Fix Local Notifications" accordingly in the app-specific settings.

### "Open In App" Support
- You can simply share a URL or a file to app simply by using iOS's native share sheet. In share sheet, select LiveContainer, and LiveContainer will ask you which app you'd like to open that URL/file in.
- What's more, you also can tap the link icon in the top-right corner of the "Apps" tab and input the URL. LiveContainer will detect the appropriate app and ask if you want to launch it.

## Compatibility
Unfortunately, not all apps work in LiveContainer, so we have a [compatibility list](https://github.com/LiveContainer/LiveContainer/labels/compatibility) to tell if there is apps that have issues. If they aren't on this list, then it's likely going run. However, if it doesn't work, please make an [issue](https://github.com/LiveContainer/LiveContainer/issues/new/choose) about it.

## Building
Download [OpenSSL xcframework](https://github.com/krzyzanowskim/OpenSSL/releases), decompress and put it in Depencencies.

Open Xcode, edit `DEVELOPMENT_TEAM[config=Debug]` in `xcconfigs/Global.xcconfig` to your team id and compile.

## Project structure
### Main executable
- Core of LiveContainer
- Contains the logic of setting up guest environment and loading guest app.
- If no app is selected, it loads LiveContainerSwiftUI.

### LiveContainerSwiftUI
- SwiftUI rewrite of LiveContainerUI (by @hugeBlack)
- Language file `Localizable.xcstrings` is in here for multilingual support. To help us translate LiveContainer, please visit [our crowdin project](https://crowdin.com/project/livecontainer)

### MultitaskSupport
- Contains the implementation of multitasking feature.
- Based on [FrontBoardAppLauncher](https://github.com/khanhduytran0/FrontBoardAppLauncher)

### SideStore
- Supporting code for SideStore's app refreshing integration

### TweakLoader
- A simple tweak injector, which loads CydiaSubstrate and loads tweaks.
- Injected to every app you install in LiveContainer.

### ZSign
- The app signer shipped with LiveContainer.
- Originally made by [zhlynn](https://github.com/zhlynn/zsign).
- LiveContainer uses [Feather's](https://github.com/khcrysalis/Feather) version of ZSign modified by khcrysalis.
- Changes are made to meet LiveContainer's needs.

## How does it work?

### Patching guest executable
- Patch `__PAGEZERO` segment:
  + Change `vmaddr` to `0xFFFFC000` (`0x100000000 - 0x4000`)
  + Change `vmsize` to `0x4000`
- Change `MH_EXECUTE` to `MH_DYLIB`.
- Inject a load command to load `TweakLoader.dylib`

### Patching `@executable_path`
- Hook `dyld4::APIs::_NSGetExecutablePath`
- Call `_NSGetExecutablePath`
- Replace `config.process.mainExecutablePath`
  - Calculate address of `config.process.mainExecutablePath` using `dyld4::APIs` instance (passed as first parameter)
  - Use `builtin_vm_protect` or TPRO unlock to make it writable
  - Replace the address with one we have control of
- Put the original `dyld4::APIs::_NSGetExecutablePath` back

> Old Method
>- Call `_NSGetExecutablePath` with an invalid buffer pointer input -> SIGSEGV
>- Do some [magic stuff](https://github.com/khanhduytran0/LiveContainer/blob/5ef1e6a/main.m#L74-L115) to overwrite the contents of executable_path.

### Patching `NSBundle.mainBundle`
- This property is overwritten with the guest app's bundle.

### Bypassing Library Validation
- JIT is optional to bypass codesigning. In JIT-less mode, all executables are signed so this does not apply.
- Derived from [Restoring Dyld Memory Loading](https://blog.xpnsec.com/restoring-dyld-memory-loading)

### dlopening the executable
- Call `dlopen` with the guest app's executable
- TweakLoader loads all tweaks in the selected folder
- Find the entry point
- Jump to the entry point
- The guest app's entry point calls `UIApplicationMain` and start up like any other iOS apps.

### Multi-Account support & Keychain Semi-Separation
[128 keychain access groups](./entitlements.xml) are created and LiveContainer allocates them randomly to each container of the same app. So you can create 128 container with different keychain access groups.

## Limitations
- Entitlements from the guest app are not applied to the host app. This isn't a big deal since sideloaded apps requires only basic entitlements.
- App Permissions are globally applied.
- Guest app containers are not sandboxed. This means one guest app can access other guest apps' data.
- App extensions aren't supported. they cannot be registered because: LiveContainer is sandboxed, SpringBoard doesn't know what apps are installed in LiveContainer, and they take up App ID.
- Multitasking can be achieved by using multiple LiveContainer and the multitasking feature. However, while we were able to fix physical keyboard input issue on iPadOS (https://github.com/LiveContainer/LiveContainer/issues/524), iPhone Mirroring uses different checks which still broke it (https://github.com/LiveContainer/LiveContainer/issues/793).
- Remote push notification will not work
- Querying custom URL schemes might not work(?)

## TODO
- Use ChOma instead of custom MachO parser

## License
[GNU Affero General Public License v3.0](https://github.com/LiveContainer/LiveContainer/blob/main/LICENSE)

## Credits
- [xpn's blogpost: Restoring Dyld Memory Loading](https://blog.xpnsec.com/restoring-dyld-memory-loading)
- [LinusHenze's CFastFind](https://github.com/pinauten/PatchfinderUtils/blob/master/Sources/CFastFind/CFastFind.c): [MIT license](https://github.com/pinauten/PatchfinderUtils/blob/master/LICENSE)
- [litehook](https://github.com/opa334/litehook): [MIT license](https://github.com/opa334/litehook/blob/main/LICENSE)
- @haxi0 & @m1337v for icon
- @Vishram1123 for the initial shortcut implementation.
- @hugeBlack for SwiftUI contribution
- @Staubgeborener for automatic AltStore/SideStore source updater
- @fkunn1326 for improved app hiding
- @slds1 for dynamic color feature
- @Vishram1123 for iOS 26+ JIT Script Support
- @StephenDev0 for AltStore source support

## Update Crow from SideStore

Add the source in SideStore (Sources → +): `https://raw.githubusercontent.com/Worrcc/crow-lc/main/source.json`
(or open `sidestore://source?url=https://raw.githubusercontent.com/Worrcc/crow-lc/main/source.json`).
Every CI build on `main` stamps a new version (`<LC version>.<run number>`) and rewrites `source.json`.
