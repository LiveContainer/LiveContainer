# Testing Crow end to end (install, play, update)

You will install Crow itself through SideStore, then use Crow to install, launch and update **Crow Test App**, a tiny app that exists only for this. No Horizon needed.

## 1. What you need

- An iPhone (iOS 15+) and a **free Apple ID**. A paid $99 Apple Developer account is **not** required. It would add TestFlight, 1-year certificates instead of 7-day ones, and iCloud entitlements.
- On the iPhone: **SideStore**, its **pairing file**, and **LocalDevVPN** (StosVPN) from the App Store.
- A computer, only for the first-time SideStore setup (to create the pairing file). After that the phone works alone.

## 2. Install SideStore

Follow the official guide at https://docs.sidestore.io (install SideStore with your Apple ID, import the pairing file, enable LocalDevVPN). When SideStore opens without errors and shows "My Apps", you are done. Keep LocalDevVPN **on** whenever you install or refresh.

## 3. Install Crow

In SideStore: Sources -> **+** -> paste

```
https://raw.githubusercontent.com/Worrcc/crow-lc/main/source.json
```

(or open `sidestore://source?url=https://raw.githubusercontent.com/Worrcc/crow-lc/main/source.json` on the phone). Open the source, tap **Free / Get** on Crow, wait for it to appear in My Apps.

## 4. See and install Crow Test App

1. Open **Crow**. Pull down to refresh. **Crow Test App** appears in the store list (it comes from `apps.json` in this repo).
2. Open it and tap **Install**. A download bar shows, then it changes to **Authenticating...** while LiveContainer unpacks and signs the IPA. Wait for it to finish.
3. Tap **Play**. You see a navy (#1b2838) screen with `v1.0.0`, `build 1`, "Launched 1 times" and a **Taps** button.
4. Tap the button a few times, then close the app and play again: launches goes to 2, taps stay.

The app writes `Documents/progress.json` (`{launches, taps, updated}`) inside its LiveContainer data container.

## 5. Test an update

Run the build workflow with a higher version and build number:

```
gh workflow run testapp.yml -R Worrcc/crow-lc -f version=1.0.1 -f build=2
```

(or GitHub -> Actions -> "Build Crow Test App" -> Run workflow). It takes a few minutes; it replaces the `testapp` release IPA and updates the `crow-test-app` entry in `apps.json` (raw.githubusercontent can lag about a minute behind).

Then in Crow: pull to refresh -> **Update** appears on Crow Test App -> tap it (same download / Authenticating steps) -> Play. The screen should now say `v1.0.1`, `build 2`.

**Did progress survive?** Expected: yes. Crow installs by replacing the existing app in LiveContainer (it always picks the "replace" option), and LiveContainer keeps data containers separate from the app bundle, so `progress.json` should remain: launches increments from where it was, taps unchanged. Verify by comparing the numbers before and after the update. **Not verified on a device by the author**; if the counters reset, that is a real finding to report.

## 6. Troubleshooting

| Problem | Cause / fix |
|---|---|
| Crow stops opening after ~7 days | Free-account certs last 7 days. Open SideStore with LocalDevVPN on and refresh (SideStore can also auto-refresh in the background). |
| "Maximum of 3 active apps" | Free Apple IDs allow 3 sideloaded apps. LiveContainer sidesteps this: apps installed through Crow live inside Crow/LiveContainer, so only Crow (and SideStore) count. |
| SideStore install/refresh fails | LocalDevVPN is off, or the pairing file is missing/stale. Turn the VPN on, re-import the pairing file. |
| Crow install fails or hangs on "Authenticating" | Check the VPN and wifi; retry. Crow gives up waiting after about 3 minutes. |
| Store list does not show the app / no Update | Pull to refresh; wait a minute after the workflow finishes for the raw GitHub cache; confirm `version`/`build` in the apps.json entry is higher than what is installed. |
| "installed, but its bundle id is not ..." | `bundleID` in apps.json must match the IPA's bundle id: `com.worrcc.crowtest`. |
| Download fails (404) | The release `testapp` is recreated on every workflow run; if a run failed midway the asset can be missing. Re-run the workflow. |
| Uninstall | Test app: long-press it in Crow's/LiveContainer's app list -> remove (this also deletes its data). Crow: delete it from SideStore's My Apps or the home screen. |

## Not verified

The author could not compile or run on a device. The CI build passing proves it compiles, not that the data-survives-update behaviour holds.
