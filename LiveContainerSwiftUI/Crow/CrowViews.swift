import SwiftUI

/// Status chip, only for states that need attention: Update and live Installing/Updating.
/// Installed (Play says it) and Not installed (Install says it) get none. See docs/DESIGN_PASS.md.
@MainActor
private func crowStatusPill(_ app: CrowAppEntry, _ store: CrowStore) -> CrowPill? {
    let status = store.status(app)
    if store.active?.id == app.id {
        let verb = status == .notInstalled ? "Installing" : "Updating"
        if store.installing { return CrowPill(text: "\(verb)…", color: .crowBlue) }
        return CrowPill(text: "\(verb) \(Int(store.fraction * 100))%", color: .crowBlue)
    }
    switch status {
    case .update: return CrowPill(text: "Update", color: .crowBlue)
    case .installed, .notInstalled: return nil
    }
}

/// CFBundleShortVersionString of LC's installed copy, if any.
private func installedVersion(_ lc: LCAppModel?) -> String? {
    guard let lc else { return nil }
    let version: String? = lc.appInfo.version()
    return version?.isEmpty == false ? version : nil
}

/// Crow's Library tab: Updates / Installed / Available cards from the manifest.
struct CrowLibraryView: View {
    @ObservedObject private var store = CrowStore.shared
    // observed so status refreshes when LC's app list changes
    @EnvironmentObject private var sharedModel: SharedModel
    @ObservedObject private var sync = CrowSync.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var showSettings = false
    @State private var showDownloads = false

    var body: some View {
        NavigationView {
            List {
                header.crowRow(top: 8, bottom: 12)
                if store.apps.isEmpty {
                    emptyState.crowRow(top: 48)
                }
                section("Updates", .update)
                section("Installed", .installed)
                section("Available", .notInstalled)
            }
            .listStyle(.plain)
            .refreshable { await store.refresh() }
            .background(
                NavigationLink(destination: CrowDownloadsView(store: store), isActive: $showDownloads) { EmptyView() }
                    .hidden()
            )
            .navigationTitle("Library")
            .navigationBarHidden(true)
            .crowChrome()
            .sheet(item: $sync.shownConflict) { item in
                CrowConflictSheet(item: item).environment(\.colorScheme, .dark)
            }
            .alert(deletedTitle, isPresented: Binding(get: { sync.deleted.first != nil }, set: { _ in })) {
                if let item = sync.deleted.first {
                    Button("Download again") { Task { await sync.downloadAgain(item) } }
                    Button("Stop syncing it", role: .destructive) { Task { await sync.stopSyncing(item) } }
                }
            } message: {
                Text("It is still in your storage. Nothing is deleted there.")
            }
        }
        .navigationViewStyle(.stack)
        // on the NavigationView so it stays above the tab bar on pushed pages too
        .safeAreaInset(edge: .bottom, spacing: 0) {
            CrowDownloadBar(store: store) { showDownloads = true }
        }
        .sheet(isPresented: $showSettings) {
            CrowSettingsView(store: store)
                .environment(\.colorScheme, .dark)
        }
        .environment(\.colorScheme, .dark)
        .tint(.crowBlue)
        .task {
            await store.refresh()
            // the push after a game session happens here (LC's normal mode ends Crow while the game runs)
            await sync.syncAll(.launch)
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active { Task { await sync.syncAll(.foreground) } }
        }
        .alert("Crow", isPresented: Binding(
            get: { store.message != nil },
            set: { if !$0 { store.message = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(store.message ?? "")
        }
    }

    private var deletedTitle: String {
        guard let item = sync.deleted.first else { return "" }
        return item.game.split == .folders ? "\"\(item.head.name)\" was deleted here" : "\(item.app.name) save was deleted here"
    }

    /// "3 apps · 1 update · offline"
    private var summaryLine: String? {
        guard !store.apps.isEmpty else { return nil }
        let n = store.apps.count
        let updates = store.apps.filter { store.status($0) == .update }.count
        var parts = ["\(n) app\(n == 1 ? "" : "s")"]
        if updates > 0 { parts.append("\(updates) update\(updates == 1 ? "" : "s")") }
        if store.source != "remote" { parts.append("offline") }
        return parts.joined(separator: " · ")
    }

    /// Loading (nothing loaded yet), error (load failed, no saved copy) or empty manifest.
    private var emptyState: some View {
        VStack(spacing: 12) {
            if store.lastError == nil && store.source == "nothing" {
                ProgressView().tint(.crowBlue)
                Text("Loading your library…").font(.subheadline).foregroundColor(.crowDim)
            } else {
                let failed = store.lastError != nil
                Image(systemName: failed ? "exclamationmark.icloud" : "square.stack.3d.up.slash")
                    .font(.system(size: 40, weight: .regular))
                    .foregroundColor(.crowDim)
                    .accessibilityHidden(true)
                    .padding(.bottom, 4)
                Text(failed ? "Couldn't load your library" : "No apps yet")
                    .font(.headline).foregroundColor(.white)
                Text(store.lastError ?? "The manifest has no apps. Check the manifest URL in Settings.")
                    .font(.subheadline).foregroundColor(.crowDim)
                    .multilineTextAlignment(.center)
                HStack(spacing: 12) {
                    if failed {
                        Button("Try again") { Task { await store.refresh() } }
                            .buttonStyle(CrowButton(kind: .install, compact: true))
                    }
                    Button("Settings") { showSettings = true }
                        .buttonStyle(CrowButton(kind: .plain, compact: true))
                }
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center) {
                Text("Library").font(.largeTitle.bold()).foregroundColor(.white)
                Spacer()
                Button { showSettings = true } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundColor(.crowText)
                        .frame(width: 40, height: 40)
                        .background(RoundedRectangle(cornerRadius: crowRadius, style: .continuous).fill(Color.crowCard))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Crow Settings")
            }
            if let summaryLine {
                Text(summaryLine).font(.subheadline).foregroundColor(.crowDim)
            }
        }
    }

    @ViewBuilder
    private func section(_ title: String, _ status: CrowAppStatus) -> some View {
        let apps = store.apps.filter { store.status($0) == status }
        if !apps.isEmpty {
            CrowSectionHeader(title: title, count: apps.count)
                // 12pt card gap + 12 = 24pt between sections
                .crowRow(top: 12, bottom: 12)
            ForEach(apps) { app in
                CrowAppCard(app: app, store: store)
                    // hidden link: whole card opens the page, no chevron, card button still taps on its own
                    .background(NavigationLink(destination: CrowAppPage(app: app, store: store)) { EmptyView() }.opacity(0))
                    .crowRow(bottom: 12)
            }
        }
    }
}

private struct CrowAppCard: View {
    let app: CrowAppEntry
    @ObservedObject var store: CrowStore
    @EnvironmentObject private var downloadHelper: DownloadHelper

    /// "0.2.0.91 -> 0.2.0.95 - 34.2 MB" for updates, else "0.2.0.95 - 34.2 MB".
    private var versionLine: String {
        var version = app.version
        if store.status(app) == .update, let old = installedVersion(store.lcApp(app)), old != app.version {
            version = "\(old) → \(app.version)"
        }
        return [version, app.size.map(crowBytes)].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        // one row: icon | name / summary / meta | action
        HStack(alignment: .center, spacing: 12) {
            CrowIconView(url: app.icon, name: app.name, size: 56)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name).font(.headline).foregroundColor(.white).lineLimit(1)
                Text(app.summary).font(.footnote).foregroundColor(.crowDim).lineLimit(1)
                HStack(spacing: 6) {
                    if let pill = crowStatusPill(app, store) { pill }
                    Text(versionLine).font(.footnote).foregroundColor(.crowDim).lineLimit(1)
                }
                .padding(.top, 4)
            }
            Spacer(minLength: 8)
            button
        }
        .crowCard()
    }

    @ViewBuilder
    private var button: some View {
        if store.active?.id == app.id {
            Button(store.status(app) == .notInstalled ? "Installing…" : "Updating…") {}
                .buttonStyle(CrowButton(kind: .plain, compact: true))
                .disabled(true)
        } else {
            let busy = store.active != nil || downloadHelper.isDownloading
            switch store.status(app) {
            case .update:
                Button("Update") { Task { await store.install(app, lcDownloader: downloadHelper) } }
                    .buttonStyle(CrowButton(kind: .install, compact: true))
                    .disabled(busy)
            case .installed:
                Button("Play") { CrowSync.shared.play(app) }
                    .buttonStyle(CrowButton(kind: .play, compact: true))
                    // launching replaces this process and would kill a running install
                    .disabled(store.installing)
            case .notInstalled:
                Button("Install") { Task { await store.install(app, lcDownloader: downloadHelper) } }
                    .buttonStyle(CrowButton(kind: .tinted, compact: true))
                    .disabled(busy)
            }
        }
    }
}

struct CrowAppPage: View {
    let app: CrowAppEntry
    @ObservedObject var store: CrowStore
    @EnvironmentObject private var sharedModel: SharedModel
    @EnvironmentObject private var downloadHelper: DownloadHelper
    @ObservedObject private var sync = CrowSync.shared
    @State private var expanded = false

    private let iconSize: CGFloat = 72
    @ScaledMetric(relativeTo: .title2) private var titleSize: CGFloat = 24

    /// Full height only for real art; the designed fallbacks are shorter.
    private var heroHeight: CGFloat {
        if app.hero != nil { return 260 }
        return app.screenshots?.isEmpty == false ? 200 : 180
    }

    /// Crow installs of this app, newest first (history has no app id, so match by name).
    private var records: [CrowDownloadRecord] { store.history.filter { $0.name == app.name } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                hero
                VStack(alignment: .leading, spacing: 24) {
                    HStack(alignment: .bottom, spacing: 16) {
                        CrowIconView(url: app.icon, name: app.name, size: iconSize)
                            .shadow(color: .black.opacity(0.45), radius: 12, y: 6)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(app.name).font(.system(size: titleSize, weight: .bold)).foregroundColor(.white).lineLimit(2)
                            HStack(spacing: 8) {
                                if let developer = app.developer {
                                    Text(developer).font(.subheadline).foregroundColor(.crowDim).lineLimit(1)
                                }
                                if let pill = crowStatusPill(app, store) { pill }
                            }
                        }
                        .padding(.bottom, 4)
                    }
                    // pull the icon up so it overlaps the bottom of the hero
                    .padding(.top, -iconSize / 2)
                    // actions sit 16 under the title, not the 24 between blocks
                    .padding(.bottom, -8)

                    HStack(spacing: 8) { actions }

                    if app.saves != nil && sync.isEnabled && store.lcApp(app) != nil {
                        CrowSyncStatusCard(app: app)
                    }

                    infoCard

                    VStack(alignment: .leading, spacing: 8) {
                        Text(app.summary).font(.headline).foregroundColor(.white).lineLimit(2)
                        Text(app.description).font(.subheadline).foregroundColor(.crowDim)
                            .lineSpacing(3)
                            .lineLimit(expanded ? nil : 4)
                        // shortcut: guesses truncation from length, measure the text if short ones show a stray More
                        if !expanded && app.description.count > 160 {
                            Button("More") { expanded = true }
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(.crowBlue)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                                .padding(.vertical, -8)
                        }
                    }

                    if let changelog = app.changelog {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .firstTextBaseline) {
                                Text("What's new").font(.headline).foregroundColor(.white)
                                Spacer()
                                Text(app.version).font(.footnote).foregroundColor(.crowDim)
                            }
                            Text(changelog).font(.subheadline).foregroundColor(.crowText)
                        }
                        .crowCard()
                    }

                    if let shots = app.screenshots, !shots.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            CrowSectionHeader(title: "Screenshots", count: shots.count)
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 12) {
                                    ForEach(shots, id: \.self) { url in
                                        AsyncImage(url: url) { image in
                                            image.resizable().scaledToFit()
                                        } placeholder: {
                                            Color.crowCard.frame(width: 300)
                                        }
                                        .frame(height: 170)
                                        .clipShape(RoundedRectangle(cornerRadius: crowRadius, style: .continuous))
                                    }
                                }
                                .padding(.horizontal, 16)
                            }
                            .padding(.horizontal, -16)
                        }
                    }

                    if !records.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            CrowSectionHeader(title: "Version history")
                            VStack(spacing: 0) {
                                let recent = Array(records.prefix(3))
                                ForEach(Array(recent.enumerated()), id: \.element.id) { index, record in
                                    HStack {
                                        Text(record.version).fontWeight(.medium).foregroundColor(.crowText)
                                        Spacer()
                                        Text(record.date.formatted(.dateTime.month(.abbreviated).day())).foregroundColor(.crowDim)
                                    }
                                    .font(.subheadline)
                                    .padding(.horizontal, 16)
                                    .frame(minHeight: 44)
                                    if index < recent.count - 1 {
                                        CrowHairline().padding(.horizontal, 16)
                                    }
                                }
                            }
                            .crowCard(padding: 0)
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
            // on top of the safe area (tab bar + download bar inset), so the last card never ends at the glass
            .padding(.bottom, 40)
        }
        .ignoresSafeArea(edges: .top)
        .crowChrome(transparentBar: true)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarHidden(false)
    }

    /// Hero art (or the designed backdrop) dissolving into the page; runs under the status bar.
    private var hero: some View {
        Color.crowBG
            .frame(height: heroHeight)
            .frame(maxWidth: .infinity)
            .overlay(Group {
                if let hero = app.hero {
                    AsyncImage(url: hero) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        CrowHeroBackdrop(app: app)
                    }
                } else {
                    CrowHeroBackdrop(app: app)
                }
            })
            .clipped()
            // fade to transparent, not to crowBG: the page gradient behind is darker here and a colour fade leaves a seam
            .mask(LinearGradient(colors: [.black, .clear], startPoint: UnitPoint(x: 0.5, y: 0.55), endPoint: .bottom))
    }

    private var infoRows: [(String, String)] {
        var rows = [("Version", app.version)]
        if let lc = store.lcApp(app) {
            let installed = installedVersion(lc) ?? store.installedBuild(app).map { "build \($0)" } ?? "Unknown"
            if installed != app.version { rows.append(("Installed", "\(installed) → \(app.version)")) }
        }
        if let size = app.size { rows.append(("Size", crowBytes(size))) }
        if let date = records.first?.date {
            rows.append(("Last installed", date.formatted(date: .abbreviated, time: .omitted)))
        }
        return rows
    }

    private var infoCard: some View {
        let rows = infoRows
        return VStack(spacing: 0) {
            ForEach(rows.indices, id: \.self) { i in
                info(rows[i].0, rows[i].1, last: i == rows.count - 1)
            }
        }
        .crowCard(padding: 0)
    }

    @ViewBuilder
    private var actions: some View {
        if store.active?.id == app.id {
            Button {} label: {
                Label(store.status(app) == .notInstalled ? "Installing…" : "Updating…", systemImage: "arrow.clockwise")
            }
            .buttonStyle(CrowButton(kind: .plain))
            .disabled(true)
            if store.status(app) != .notInstalled {
                playButton
            }
        } else {
            let busy = store.active != nil || downloadHelper.isDownloading
            switch store.status(app) {
            case .notInstalled:
                Button { install() } label: { Label("Install", systemImage: "arrow.down.circle.fill") }
                    .buttonStyle(CrowButton(kind: .install))
                    .disabled(busy)
            case .update:
                Button { install() } label: { Label("Update", systemImage: "arrow.triangle.2.circlepath") }
                    .buttonStyle(CrowButton(kind: .install))
                    .disabled(busy)
                // the installed (older) build stays playable
                playButton
            case .installed:
                playButton
            }
        }
    }

    private var playButton: some View {
        Button { sync.play(app) } label: { Label("Play", systemImage: "play.fill") }
            .buttonStyle(CrowButton(kind: .play))
            // launching replaces this process and would kill a running install
            .disabled(store.installing || sync.play != nil)
    }

    private func install() {
        Task { await store.install(app, lcDownloader: downloadHelper) }
    }

    private func info(_ label: String, _ value: String, last: Bool) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(label).foregroundColor(.crowDim)
                Spacer()
                Text(value).fontWeight(.medium).foregroundColor(.crowText).lineLimit(1)
            }
            .font(.subheadline)
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            if !last {
                CrowHairline().padding(.horizontal, 16)
            }
        }
    }
}

/// Bar above the tab bar while Crow downloads or installs an app: a floating card on iOS 26 (floating tab bar),
/// a docked strip before. Failures clear it and raise the Library alert, so it has no error state.
struct CrowDownloadBar: View {
    @ObservedObject var store: CrowStore
    let open: () -> Void

    var body: some View {
        if let app = store.active {
            let content = VStack(spacing: 0) {
                CrowProgressLine(value: store.installing ? nil : store.fraction)
                    .clipShape(Rectangle())
                HStack(spacing: 4) {
                    Button(action: open) {
                        HStack(spacing: 12) {
                            CrowIconView(url: app.icon, name: app.name, size: 40)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 4) {
                                    Text(app.name).font(.subheadline.weight(.semibold)).foregroundColor(.white).lineLimit(1)
                                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundColor(.crowDim)
                                }
                                Text(store.statusLine).font(.footnote).foregroundColor(.crowDim).lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            if !store.installing {
                                Text("\(Int(store.fraction * 100))%").font(.subheadline.weight(.semibold).monospacedDigit()).foregroundColor(.crowText)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Shows downloads")
                    if !store.installing {
                        Button { store.cancelDownload() } label: {
                            Image(systemName: "xmark").font(.body.weight(.medium)).frame(width: 44, height: 44)
                        }
                        .foregroundColor(.crowText)
                        .accessibilityLabel("Cancel download")
                    }
                }
                .padding(.leading, 12)
                .padding(.trailing, 4)
                .padding(.vertical, 6)
                .frame(minHeight: 56)
            }
            .background(Color.crowPanel)

            if #available(iOS 26.0, *) {
                content
                    .clipShape(RoundedRectangle(cornerRadius: crowCardRadius, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: crowCardRadius, style: .continuous).strokeBorder(Color.crowCardEdge, lineWidth: 1))
                    .shadow(color: .black.opacity(0.35), radius: 12, y: 4)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
            } else {
                content.overlay(CrowHairline(), alignment: .top)
            }
        }
    }
}

struct CrowDownloadsView: View {
    @ObservedObject var store: CrowStore

    private func remaining(_ seconds: TimeInterval) -> String {
        let f = DateComponentsFormatter()
        f.unitsStyle = .full
        f.maximumUnitCount = 1
        f.allowedUnits = seconds < 60 ? [.second] : [.hour, .minute]
        return "About \(f.string(from: max(1, seconds)) ?? "") remaining"
    }

    private var headerLine: String {
        guard store.active != nil else { return "Nothing downloading" }
        if store.installing { return "1 active · Authenticating" }
        return store.speed > 0 ? "1 active · \(crowBytes(Int64(store.speed)))/s" : "1 active"
    }

    var body: some View {
        List {
            VStack(alignment: .leading, spacing: 6) {
                Text("Downloads").font(.largeTitle.bold()).foregroundColor(.white)
                Text(headerLine).font(.subheadline).foregroundColor(.crowDim)
            }
            .crowRow(top: 4, bottom: 4)

            if let app = store.active {
                CrowSectionHeader(title: "Active", count: 1).crowRow(top: 12, bottom: 12)
                activeItem(app).crowCard().crowRow()
            }

            CrowSectionHeader(title: "Recently completed", count: store.history.count).crowRow(top: 12, bottom: 12)
            VStack(spacing: 0) {
                if store.history.isEmpty {
                    Text("Apps you install from the Library show up here.").font(.subheadline).foregroundColor(.crowDim)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                }
                ForEach(Array(store.history.enumerated()), id: \.element.id) { index, record in
                    HStack(spacing: 12) {
                        CrowIconView(url: record.icon, name: record.name, size: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(record.name).font(.subheadline.weight(.semibold)).foregroundColor(.white).lineLimit(1)
                            Text(subtitle(record)).font(.footnote).foregroundColor(.crowDim).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "checkmark")
                            .font(.caption.weight(.bold))
                            .foregroundColor(.crowGreenText)
                            .frame(width: 24, height: 24)
                            .background(Circle().fill(Color.crowGreen.opacity(0.18)))
                            .accessibilityLabel("Completed")
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    if index < store.history.count - 1 {
                        CrowHairline().padding(.horizontal, 16)
                    }
                }
            }
            .crowCard(padding: 0)
            .crowRow()
        }
        .listStyle(.plain)
        .crowChrome()
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarHidden(false)
    }

    private func subtitle(_ record: CrowDownloadRecord) -> String {
        var parts = [record.version]
        if let size = record.size { parts.append(crowBytes(size)) }
        parts.append(record.date.formatted(date: .abbreviated, time: .shortened))
        return parts.joined(separator: " · ")
    }

    private func activeItem(_ app: CrowAppEntry) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                CrowIconView(url: app.icon, name: app.name, size: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Text(app.name).font(.headline).foregroundColor(.white).lineLimit(1)
                    Text(store.status(app) == .notInstalled ? "Installing \(app.version)" : "Updating to \(app.version)")
                        .font(.footnote).foregroundColor(.crowDim)
                }
            }
            HStack {
                Text(store.installing ? "Authenticating…" : "Downloading").font(.subheadline.weight(.semibold)).foregroundColor(.crowText)
                Spacer()
                if !store.installing {
                    Text("\(Int(store.fraction * 100))%").font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundColor(Color(crowHex: 0x73C3FF))
                }
            }
            CrowProgressLine(value: store.installing ? nil : store.fraction, height: 6)
            if !store.installing {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(store.speed > 0 ? "\(crowBytes(Int64(store.speed)))/s" : "-")
                            .font(.title3.weight(.semibold).monospacedDigit()).foregroundColor(.white)
                        Text("Download speed").font(.footnote).foregroundColor(.crowDim)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(store.total > 0 ? "\(crowBytes(store.received)) / \(crowBytes(store.total))" : crowBytes(store.received))
                            .font(.subheadline.weight(.medium).monospacedDigit()).foregroundColor(.crowText)
                        if let eta = store.eta {
                            Text(remaining(eta)).font(.footnote).foregroundColor(.crowDim)
                        }
                    }
                }
                Button("Cancel") { store.cancelDownload() }
                    .buttonStyle(CrowButton(kind: .plain))
                    .padding(.top, 4)
            } else {
                Text("LiveContainer is signing and installing the app.").font(.footnote).foregroundColor(.crowDim)
            }
        }
    }
}

struct CrowSettingsView: View {
    @ObservedObject var store: CrowStore
    @ObservedObject private var sync = CrowSync.shared
    @AppStorage(CrowDefaults.manifestKey) private var manifestURL = CrowDefaults.manifestURL
    @Environment(\.presentationMode) private var presentationMode

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    CrowSectionHeader(title: "Manifest URL")
                    VStack(alignment: .leading, spacing: 12) {
                        TextField("https://…/apps.json", text: $manifestURL)
                            .font(.subheadline)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .disableAutocorrection(true)
                            .submitLabel(.go)
                            .onSubmit { Task { await store.refresh() } }
                            .foregroundColor(.crowText)
                            .padding(.horizontal, 12)
                            .frame(minHeight: 44)
                            .background(RoundedRectangle(cornerRadius: crowRadius, style: .continuous).fill(Color.crowTrack))
                        HStack(spacing: 8) {
                            Button("Reload") { Task { await store.refresh() } }
                                .buttonStyle(CrowButton(kind: .install))
                            Button("Use default") { manifestURL = CrowDefaults.manifestURL }
                                .buttonStyle(CrowButton(kind: .plain))
                                .disabled(manifestURL == CrowDefaults.manifestURL)
                        }
                    }
                    .crowCard()
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: store.source == "remote" ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundColor(store.source == "remote" ? .crowGreenText : .orange)
                            .accessibilityHidden(true)
                        Text(statusText)
                    }
                    .font(.footnote)
                    .foregroundColor(.crowDim)
                    .padding(.horizontal, 4)

                    CrowSectionHeader(title: "Save sync").padding(.top, 12)
                    NavigationLink(destination: CrowSyncSettingsView()) {
                        HStack(spacing: 12) {
                            Image(systemName: "arrow.triangle.2.circlepath.icloud")
                                .font(.title3).foregroundColor(.crowBlue).frame(width: 28)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Sync saves between devices").font(.subheadline.weight(.semibold)).foregroundColor(.white)
                                Text(sync.isEnabled ? "On" : "Off").font(.footnote).foregroundColor(.crowDim)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundColor(.crowDim)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .crowCard()

                    CrowSectionHeader(title: "About").padding(.top, 12)
                    Text("Crow is a fork of LiveContainer (AGPL-3.0). The Apps, Sources, Tweaks and Settings tabs are LiveContainer's own.")
                        .font(.subheadline)
                        .foregroundColor(.crowDim)
                        .crowCard()
                }
                .padding(16)
            }
            .crowChrome()
            .navigationTitle("Crow Settings")
            .navigationBarTitleDisplayMode(.inline)
            .crowDoneButton { presentationMode.wrappedValue.dismiss() }
        }
        .navigationViewStyle(.stack)
        .tint(.crowBlue)
    }

    private var statusText: String {
        let n = store.apps.count
        let loaded = "\(n) app\(n == 1 ? "" : "s") loaded"
        switch store.source {
        case "remote": return loaded + "."
        case "cache": return "Offline – showing the saved list (\(loaded)). \(store.lastError ?? "")"
        case "bundled": return "Offline – showing the built-in list (\(loaded)). \(store.lastError ?? "")"
        default: return store.lastError ?? "Not loaded yet."
        }
    }
}

private extension View {
    /// Plain-text Done; iOS 26 would otherwise wrap it in a glass capsule.
    @ViewBuilder
    func crowDoneButton(_ done: @escaping () -> Void) -> some View {
        if #available(iOS 26.0, *) {
            toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: done).fontWeight(.semibold)
                }
                .sharedBackgroundVisibility(.hidden)
            }
        } else {
            toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: done).font(.body.weight(.semibold))
                }
            }
        }
    }
}
