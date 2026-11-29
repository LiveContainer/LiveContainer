import Foundation
import Combine
import SwiftUI
import CrowSyncCore

struct CrowManifest: Codable {
    var schema: Int
    var apps: [CrowAppEntry]
}

struct CrowAppEntry: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let developer: String?
    let summary: String
    let description: String
    let icon: URL?
    let hero: URL?
    let screenshots: [URL]?
    let version: String
    /// Integer that only goes up. Should equal the IPA's CFBundleVersion.
    let build: Int
    /// CFBundleIdentifier inside the IPA; matched against LiveContainer's installed apps.
    let bundleID: String
    let ipa: URL
    let size: Int64?
    let changelog: String?
    /// Optional save sync description (docs/SYNC.md section 1); apps without it are never synced.
    let saves: CrowSaves?
}

enum CrowAppStatus { case notInstalled, installed, update }

/// A finished Crow install, shown under Downloads > Recently completed.
struct CrowDownloadRecord: Codable, Identifiable {
    let name: String
    let version: String
    let size: Int64?
    let icon: URL?
    let date: Date
    var id: Date { date }
}

func crowBytes(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

enum CrowDefaults {
    static let manifestKey = "crow.manifestURL"
    static let manifestURL = "https://raw.githubusercontent.com/Worrcc/crow-lc/main/apps.json"
    static let installedKey = "crow.installedBuilds"
    static let historyKey = "crow.downloadHistory"
}

/// Manifest loading plus the hooks into LiveContainer. See docs/CROW_DESIGN.md.
@MainActor
final class CrowStore: ObservableObject {
    static let shared = CrowStore()

    @Published private(set) var apps: [CrowAppEntry] = []
    @Published private(set) var source = "nothing"
    @Published private(set) var lastError: String?
    /// Error or info shown as an alert in the Library.
    @Published var message: String?
    /// App in the download bar: downloading, then installing until LC adds it.
    @Published private(set) var active: CrowAppEntry?
    /// App the launch cover shows while LC starts it.
    @Published private(set) var launching: CrowAppEntry?
    @Published private(set) var installing = false
    @Published private(set) var received: Int64 = 0
    @Published private(set) var total: Int64 = 0
    /// Bytes per second, smoothed.
    @Published private(set) var speed: Double = 0
    @Published private(set) var history: [CrowDownloadRecord] = UserDefaults.standard.data(forKey: CrowDefaults.historyKey)
        .flatMap { try? JSONDecoder().decode([CrowDownloadRecord].self, from: $0) } ?? []

    /// Crow's own helper, so LC's download alert (bound to LC's helper) stays out of Crow installs.
    let downloader = DownloadHelper()
    private var lastSample: (date: Date, bytes: Int64)?
    private var byteWatcher: AnyCancellable?

    /// Builds Crow installed, keyed by bundle id (used when CFBundleVersion is not an integer).
    private var recorded: [String: Int] = UserDefaults.standard.dictionary(forKey: CrowDefaults.installedKey) as? [String: Int] ?? [:]
    /// Install handed to LC that has not shown up in LC's app list yet.
    private var pending: (app: CrowAppEntry, start: Date, file: URL)?
    private var refreshing = false
    private var watcher: AnyCancellable?

    private var model: SharedModel { DataManager.shared.model }

    private var cacheFile: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("crow-apps.json")
    }

    private init() {
        watcher = model.$apps.combineLatest(model.$hiddenApps)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] apps, hidden in self?.checkPending(apps + hidden) }
        byteWatcher = downloader.$downloadedSize.combineLatest(downloader.$totalSize)
            .receive(on: DispatchQueue.main) // RunLoop.main pauses while a scroll view is dragged
            .sink { [weak self] bytes, expected in self?.sample(bytes, expected) }
    }

    // MARK: manifest

    func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        do {
            let text = (UserDefaults.standard.string(forKey: CrowDefaults.manifestKey) ?? CrowDefaults.manifestURL)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: text), url.scheme == "https" || url.scheme == "http" else {
                throw "Manifest URL is not a valid http(s) URL."
            }
            let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw "Manifest download failed (HTTP \(http.statusCode))."
            }
            let manifest = try Self.decode(data)
            try? data.write(to: cacheFile, options: .atomic)
            apply(manifest, from: "remote")
            lastError = nil
        } catch {
            lastError = error.localizedDescription
            if let data = try? Data(contentsOf: cacheFile), let manifest = try? Self.decode(data) {
                apply(manifest, from: "cache")
            } else if let url = Bundle.main.url(forResource: "apps", withExtension: "json"),
                      let data = try? Data(contentsOf: url), let manifest = try? Self.decode(data) {
                apply(manifest, from: "bundled")
            }
        }
    }

    private static func decode(_ data: Data) throws -> CrowManifest {
        let manifest = try JSONDecoder().decode(CrowManifest.self, from: data)
        guard manifest.schema == 1 else { throw "Unsupported manifest schema \(manifest.schema)." }
        return manifest
    }

    private func apply(_ manifest: CrowManifest, from source: String) {
        apps = manifest.apps
        self.source = source
    }

    // MARK: LiveContainer state

    /// LC's installed app with this bundle id (visible or hidden).
    func lcApp(_ app: CrowAppEntry) -> LCAppModel? {
        visibleLCApps.first { $0.appInfo.bundleIdentifier() == app.bundleID }
    }

    /// LC apps Crow may show. Respects LC's strict hiding: locked hidden apps stay invisible (LC can't launch them by name either).
    private var visibleLCApps: [LCAppModel] {
        let showHidden = !LCUtils.appGroupUserDefault.bool(forKey: "LCStrictHiding") || model.isHiddenAppUnlocked
        return model.apps + (showHidden ? model.hiddenApps : [])
    }

    /// Installed LC apps that are not in the manifest (sideloaded, AltStore, hidden).
    var localApps: [LCAppModel] {
        let ids = Set(apps.map(\.bundleID))
        return visibleLCApps.filter { !ids.contains($0.appInfo.bundleIdentifier() ?? "") }
    }

    /// Adds finished guest sessions (written by the heartbeat in LCBootstrap.m) to each app's crowPlaySeconds.
    /// Records the guest may still be writing (multitask) are left for a later fold.
    func foldPlaytime() {
        let defaults = LCUtils.appGroupUserDefault
        let now = Date().timeIntervalSince1970
        for lc in model.apps + model.hiddenApps {
            guard let id = lc.appInfo.bundleIdentifier() else { continue }
            let sessionKey = "crow.session.\(id)"
            let pendingKey = "crow.pending.\(id)"
            let session = defaults.dictionary(forKey: sessionKey)
            let extra = defaults.double(forKey: pendingKey)
            guard session != nil || defaults.object(forKey: pendingKey) != nil else { continue }
            var played = extra.isFinite && extra > 0 ? extra : 0
            if let session {
                let lastBeat = session["lastBeat"] as? Double ?? .nan
                if isSessionLive(lastBeat: lastBeat, ended: session["ended"] as? Bool ?? false, now: now) { continue }
                played += foldSession(start: session["start"] as? Double ?? .nan, lastBeat: lastBeat)
            }
            if played > 0 { lc.appInfo.crowPlaySeconds += played }
            defaults.removeObject(forKey: sessionKey)
            defaults.removeObject(forKey: pendingKey)
        }
    }

    /// Highest of: CFBundleVersion / CFBundleShortVersionString ("0.2.0.95" -> 95) and the build Crow recorded installing.
    /// Horizon ships CFBundleVersion "0", so the plist alone would report an update forever.
    func installedBuild(_ app: CrowAppEntry) -> Int? {
        guard let lc = lcApp(app) else { return nil }
        var found = [Int]()
        if let path = lc.appInfo.bundlePath(),
           let info = NSDictionary(contentsOfFile: (path as NSString).appendingPathComponent("Info.plist")) {
            for key in ["CFBundleVersion", "CFBundleShortVersionString"] {
                if let v = info[key] as? String, let n = Int(v) ?? Int(v.split(separator: ".").last ?? "") { found.append(n) }
            }
        }
        if let r = recorded[app.bundleID] { found.append(r) }
        return found.max()
    }

    func status(_ app: CrowAppEntry) -> CrowAppStatus {
        guard lcApp(app) != nil else { return .notInstalled }
        // Unknown build (not installed by Crow, non-numeric CFBundleVersion): offer the update so the state becomes known.
        guard let build = installedBuild(app) else { return .update }
        return build < app.build ? .update : .installed
    }

    // MARK: actions

    /// Downloads the IPA with Crow's DownloadHelper, then installs it with LC's own install routine
    /// (`lcInstallIpa`) in the background: the user stays on Crow's screens. An installed copy of the
    /// bundle id is replaced without asking.
    func install(_ app: CrowAppEntry, lcDownloader: DownloadHelper) async {
        guard active == nil, !downloader.isDownloading else { return }
        if model.multiLCStatus == 2 {
            message = "This is a secondary LiveContainer. Install apps from the primary one."
            return
        }
        if model.ipaInstallRunning || lcDownloader.isDownloading {
            message = "LiveContainer is already installing an app. Try again when it has finished."
            return
        }
        active = app
        installing = false
        received = 0
        total = app.size ?? 0
        speed = 0
        lastSample = nil

        let fm = FileManager.default
        // the manifest id ends up in a file name: keep it to safe characters
        let safeID = String(app.id.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" })
        let file = fm.temporaryDirectory.appendingPathComponent("Crow-\(safeID.isEmpty ? "app" : safeID).ipa")
        try? fm.removeItem(at: file)
        do {
            try await downloader.download(url: app.ipa, to: file)
        } catch {
            if !downloader.cancelled {
                message = "Download of \(app.name) failed: \(error.localizedDescription)"
            }
            try? fm.removeItem(at: file)
            active = nil
            return
        }
        if downloader.cancelled {
            try? fm.removeItem(at: file)
            active = nil
            return
        }
        guard fm.fileExists(atPath: file.path) else {
            message = "Download of \(app.name) failed: no file was saved."
            active = nil
            return
        }
        if model.ipaInstallRunning {
            try? fm.removeItem(at: file)
            active = nil
            message = "LiveContainer is already installing an app. Try again when it has finished."
            return
        }

        let start = Date()
        pending = (app, start, file)
        installing = true
        // never stuck: unblock the bar if LC hangs (pending stays, so a late install still gets recorded)
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 180_000_000_000)
            guard let self = self, self.pending?.start == start, self.active?.id == app.id else { return }
            self.active = nil
            self.installing = false
            self.message = "Installing \(app.name) is taking unusually long. It may still finish in the background."
        }
        do {
            let outcome = try await lcInstallIpa(file, sharedModel: model, progress: Progress.discreteProgress(totalUnitCount: 100), delegate: nil) { options in
                // never ask: replace the installed copy (also a locked hidden one Crow can't see), else a new folder
                options.first(where: { $0.isReplace }) ?? options.first
            }
            switch outcome {
            case .installed(let signWarning):
                // checkPending records the build once LC's app list has the new app
                if let signWarning {
                    message = "\(app.name) was installed, but signing reported a problem:\n\n\(signWarning)"
                }
                // LC appends the app asynchronously; if it never matches the manifest's bundle id, don't hang
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                if pending?.start == start {
                    finishFailed(start)
                    message = "\(app.name) was installed, but its bundle id is not \(app.bundleID) as the manifest says."
                }
            case .cancelled:
                finishFailed(start)
            }
        } catch {
            message = "LiveContainer could not install \(app.name): \(error.localizedDescription)"
            finishFailed(start)
        }
    }

    private func finishFailed(_ start: Date) {
        guard let p = pending, p.start == start else { return }
        try? FileManager.default.removeItem(at: p.file)
        pending = nil
        if active?.id == p.app.id {
            active = nil
            installing = false
        }
    }

    func cancelDownload() {
        guard !installing else { return }
        downloader.cancel()
    }

    var fraction: Double {
        total > 0 ? min(1, Double(received) / Double(total)) : 0
    }

    /// Seconds left at the current speed.
    var eta: TimeInterval? {
        speed > 0 && total > received ? Double(total - received) / speed : nil
    }

    var statusLine: String {
        if installing { return "Authenticating…" }
        var line = "Downloading · \(crowBytes(received))"
        if total > 0 { line += " of \(crowBytes(total))" }
        if speed > 0 { line += " · \(crowBytes(Int64(speed)))/s" }
        return line
    }

    /// Byte counts from the helper; speed is an EMA over >=0.5s windows (about 1s of smoothing).
    private func sample(_ bytes: Int64, _ expected: Int64) {
        guard active != nil, !installing else { return }
        if expected > 0 { total = expected } // -1 without Content-Length: keep the manifest size
        received = bytes
        let now = Date()
        guard let last = lastSample else {
            lastSample = (now, bytes)
            return
        }
        let dt = now.timeIntervalSince(last.date)
        guard dt >= 0.5 else { return }
        if bytes >= last.bytes { // callbacks hop through Task, so ignore out-of-order samples
            let current = Double(bytes - last.bytes) / dt
            speed = speed == 0 ? current : speed * 0.5 + current * 0.5
        }
        lastSample = (now, bytes)
    }

    /// LC's own launch path (Face ID for locked apps, JIT, multitask), via the Apps tab.
    func play(_ app: CrowAppEntry) {
        guard let lc = lcApp(app) else {
            message = "\(app.name) is not installed in LiveContainer."
            return
        }
        launch(lc, name: app.name, entry: app)
    }

    /// Same launch path for an LC-only app (no manifest entry, so no save sync).
    func play(local lc: LCAppModel) {
        launch(lc, name: lc.appInfo.displayName() ?? "app", entry: nil)
    }

    private func launch(_ lc: LCAppModel, name: String, entry: CrowAppEntry?) {
        guard let folder = lc.appInfo.relativeBundlePath else {
            message = "\(name) is not installed in LiveContainer."
            return
        }
        var c = URLComponents()
        c.scheme = "livecontainer"
        c.host = "livecontainer-launch"
        c.queryItems = [URLQueryItem(name: "bundle-name", value: folder)]
        guard let url = c.url else { return }
        model.crowLaunching = "Launching \(name)…"
        launching = entry
        model.selectedTab = .apps
        model.deepLink = url
        // LC replaces this process when the guest starts; this only matters if the launch is cancelled or fails
        let m = model
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            m.crowLaunching = nil
            self?.launching = nil
        }
    }

    /// Records the build once LC has added the app; if LC refused or the user cancelled, this never fires.
    private func checkPending(_ installed: [LCAppModel]) {
        guard let p = pending else { return }
        let landed = installed.contains {
            $0.appInfo.bundleIdentifier() == p.app.bundleID && ($0.appInfo.installationDate ?? .distantPast) >= p.start
        }
        guard landed else { return }
        recorded[p.app.bundleID] = p.app.build
        history.insert(CrowDownloadRecord(name: p.app.name, version: p.app.version, size: p.app.size, icon: p.app.icon, date: Date()), at: 0)
        history = Array(history.prefix(10))
        if let data = try? JSONEncoder().encode(history) {
            UserDefaults.standard.set(data, forKey: CrowDefaults.historyKey)
        }
        if active?.id == p.app.id {
            active = nil
            installing = false
        }
        UserDefaults.standard.set(recorded, forKey: CrowDefaults.installedKey)
        try? FileManager.default.removeItem(at: p.file)
        pending = nil
    }
}

/// Favorite bundle ids in UserDefaults; the Library and the Detail page both read and write it.
enum CrowFavorites {
    static let key = "crow.favorites"
    static func load() -> Set<String> { Set(UserDefaults.standard.stringArray(forKey: key) ?? []) }
    static func save(_ ids: Set<String>) { UserDefaults.standard.set(Array(ids), forKey: key) }
}
