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

extension View {
    /// Flat crowSurface2 card with a hairline edge: sync card, link rows.
    func crowSurfaceCard(padding: CGFloat = 0) -> some View {
        let shape = RoundedRectangle(cornerRadius: crowRadius, style: .continuous)
        return self
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(Color.crowSurface2))
            .overlay(shape.strokeBorder(Color.white.opacity(0.06), lineWidth: 1))
    }
}

/// Crow mark: template `CrowMark` from the app's asset catalog (Bundle.main), tinted by foregroundColor.
struct CrowMarkView: View {
    var size: CGFloat = 40
    private static let hasAsset = UIImage(named: "CrowMark") != nil

    var body: some View {
        Group {
            if Self.hasAsset {
                Image("CrowMark").renderingMode(.template).resizable().scaledToFit()
                    .frame(width: size, height: size)
            } else {
                Image(systemName: crowMarkSymbol).font(.crowBody(size, relativeTo: .largeTitle))
            }
        }
        .accessibilityHidden(true)
    }

    private var crowMarkSymbol: String {
        if #available(iOS 17.0, *) { return "bird.fill" }
        return "hare.fill"
    }
}

/// Crow's Library tab: Updates / Installed / Available from the manifest.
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
                if !store.apps.isEmpty {
                    footer.crowRow(top: 24, bottom: 24)
                }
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
            await MainActor.run { store.foldPlaytime() }
            // the push after a game session happens here (LC's normal mode ends Crow while the game runs)
            await sync.syncAll(.launch)
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                store.foldPlaytime()
                Task { await sync.syncAll(.foreground) }
            }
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
                Text("Loading your library…").font(.crowBody(15, relativeTo: .subheadline)).foregroundColor(.crowDim)
            } else {
                let failed = store.lastError != nil
                Image(systemName: failed ? "exclamationmark.icloud" : "square.stack.3d.up.slash")
                    .font(.crowBody(40, relativeTo: .largeTitle))
                    .foregroundColor(.crowDim)
                    .accessibilityHidden(true)
                    .padding(.bottom, 4)
                Text(failed ? "Couldn't load your library" : "No apps yet")
                    .font(.crowBody(17, weight: .semibold, relativeTo: .headline)).foregroundColor(.crowTextPrimary)
                Text(store.lastError ?? "The manifest has no apps. Check the manifest URL in Settings.")
                    .font(.crowBody(15, relativeTo: .subheadline)).foregroundColor(.crowDim)
                    .multilineTextAlignment(.center)
                HStack(spacing: 12) {
                    if failed {
                        Button("Try again") { Task { await store.refresh() } }
                            .buttonStyle(CrowButton(kind: .install, compact: true))
                    }
                    Button("Settings") { showSettings = true }
                        .buttonStyle(CrowButton(kind: .outline, compact: true))
                }
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
    }

    private func roundButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.crowBody(18, weight: .medium, relativeTo: .body))
                .foregroundColor(.crowTextPrimary)
                .frame(width: 44, height: 44)
                .background(Circle().fill(Color.crowSurface2))
                .overlay(Circle().strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Library").font(.crowDisplay(34, relativeTo: .largeTitle)).foregroundColor(.crowTextPrimary)
                if let summaryLine {
                    Text(summaryLine).font(.crowBody(15, relativeTo: .subheadline)).foregroundColor(.crowDim)
                }
            }
            Spacer(minLength: 8)
            // + goes to the Sources tab, where sources are added; the gear keeps Crow Settings reachable
            roundButton("plus", label: "Add a source") { sharedModel.selectedTab = .sources }
            roundButton("gearshape", label: "Crow Settings") { showSettings = true }
        }
    }

    private var footer: some View {
        VStack(spacing: 12) {
            CrowMarkView(size: 40).foregroundColor(.crowTextSecondary.opacity(0.18))
            Text("Add more sources to see more apps")
                .font(.crowBody(17, relativeTo: .body)).foregroundColor(.crowDim)
                .multilineTextAlignment(.center)
            Button { sharedModel.selectedTab = .sources } label: {
                Label("Add a source", systemImage: "plus")
            }
            .buttonStyle(CrowButton(kind: .ghost))
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func section(_ title: String, _ status: CrowAppStatus) -> some View {
        let apps = store.apps.filter { store.status($0) == status }
        if !apps.isEmpty {
            CrowSectionHeader(title: title)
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

/// Installed apps are a hero card with a full-width Play; Updates and Available are flat rows.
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
        if store.status(app) == .installed { hero } else { row }
    }

    private var meta: some View {
        HStack(spacing: 6) {
            if let pill = crowStatusPill(app, store) { pill }
            Text(versionLine).font(.crowMono(13, relativeTo: .footnote)).foregroundColor(.crowDim).lineLimit(1)
        }
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 14) {
                CrowIconView(url: app.icon, name: app.name, size: 64)
                VStack(alignment: .leading, spacing: 3) {
                    Text(app.name).font(.crowDisplay(24, relativeTo: .title2)).foregroundColor(.crowTextPrimary).lineLimit(2)
                    Text(app.summary).font(.crowBody(15, relativeTo: .subheadline)).foregroundColor(.crowTextSecondary).lineLimit(2)
                    meta.padding(.top, 2)
                }
            }
            // TODO: mock wants 48pt tall here; .play is 52 and CrowButton has no height override
            if store.active?.id == app.id {
                Button(store.status(app) == .notInstalled ? "Installing…" : "Updating…") {}
                    .buttonStyle(CrowButton(kind: .outline))
                    .disabled(true)
            } else {
                Button { CrowSync.shared.play(app) } label: { Label("Play", systemImage: "play.fill") }
                    .buttonStyle(CrowButton(kind: .play))
                    // launching replaces this process and would kill a running install
                    .disabled(store.installing)
            }
        }
        .crowCard(hero: true)
    }

    private var row: some View {
        HStack(alignment: .center, spacing: 14) {
            CrowIconView(url: app.icon, name: app.name, size: 64)
            VStack(alignment: .leading, spacing: 3) {
                Text(app.name).font(.crowBody(17, weight: .semibold, relativeTo: .headline)).foregroundColor(.crowTextPrimary).lineLimit(1)
                Text(app.summary).font(.crowBody(15, relativeTo: .subheadline)).foregroundColor(.crowTextSecondary).lineLimit(1)
                meta.padding(.top, 2)
            }
            Spacer(minLength: 8)
            button
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var button: some View {
        if store.active?.id == app.id {
            Button(store.status(app) == .notInstalled ? "Installing…" : "Updating…") {}
                .buttonStyle(CrowButton(kind: .outline, compact: true))
                .disabled(true)
        } else {
            let busy = store.active != nil || downloadHelper.isDownloading
            if store.status(app) == .update {
                Button("Update") { Task { await store.install(app, lcDownloader: downloadHelper) } }
                    .buttonStyle(CrowButton(kind: .install, compact: true))
                    .disabled(busy)
            } else {
                Button("Install") { Task { await store.install(app, lcDownloader: downloadHelper) } }
                    .buttonStyle(CrowButton(kind: .install, compact: true))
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

    /// Crow installs of this app, newest first (history has no app id, so match by name).
    private var records: [CrowDownloadRecord] { store.history.filter { $0.name == app.name } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(alignment: .center, spacing: 16) {
                    CrowIconView(url: app.icon, name: app.name, size: 80)
                        .shadow(color: .black.opacity(0.45), radius: 12, y: 6)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(app.name).font(.crowDisplay(24, relativeTo: .title2)).foregroundColor(.crowTextPrimary).lineLimit(3)
                        if let developer = app.developer {
                            Text(developer).font(.crowBody(15, relativeTo: .subheadline)).foregroundColor(.crowDim).lineLimit(1)
                        }
                        if let pill = crowStatusPill(app, store) { pill.padding(.top, 2) }
                    }
                }

                VStack(spacing: 10) { actions }

                stats

                if app.saves != nil && sync.isEnabled && store.lcApp(app) != nil {
                    CrowSyncStatusCard(app: app)
                }

                VStack(alignment: .leading, spacing: 12) {
                    CrowEyebrow("About")
                    Text(app.description).font(.crowBody(15, relativeTo: .subheadline)).foregroundColor(.crowText)
                        .lineSpacing(3)
                        .lineLimit(expanded ? nil : 4)
                    // shortcut: guesses truncation from length, measure the text if short ones show a stray More
                    if !expanded && app.description.count > 160 {
                        Button("More") { expanded = true }
                            .font(.crowBody(15, weight: .semibold, relativeTo: .subheadline))
                            .foregroundColor(.crowTealText)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                            .padding(.vertical, -8)
                    }
                }

                if let changelog = app.changelog {
                    VStack(alignment: .leading, spacing: 12) {
                        CrowEyebrow("What's new")
                        Text(changelog).font(.crowBody(15, relativeTo: .subheadline)).foregroundColor(.crowText)
                    }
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
                            .padding(.horizontal, 20)
                        }
                        .padding(.horizontal, -20)
                    }
                }

                if !records.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline) {
                            CrowEyebrow("Version history")
                            Spacer()
                            NavigationLink(destination: CrowDownloadsView(store: store)) {
                                Text("See all ›").font(.crowBody(14, relativeTo: .footnote)).foregroundColor(.crowTextSecondary)
                            }
                        }
                        let recent = Array(records.prefix(3))
                        ForEach(Array(recent.enumerated()), id: \.element.id) { index, record in
                            HStack(spacing: 10) {
                                Text(record.version).font(.crowMono(14, relativeTo: .footnote)).foregroundColor(.crowMonoText)
                                if index == 0 && record.version == app.version {
                                    Text("CURRENT")
                                        .font(.crowMono(11, weight: .medium, relativeTo: .caption))
                                        .foregroundColor(.crowTealText)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .strokeBorder(Color.crowTeal.opacity(0.55), lineWidth: 1))
                                }
                                Spacer()
                                Text(record.date.formatted(.dateTime.day().month(.abbreviated).year()))
                                    .font(.crowMono(14, relativeTo: .footnote)).foregroundColor(.crowDim)
                            }
                            .frame(minHeight: 44)
                            if index < recent.count - 1 { CrowHairline() }
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            // on top of the safe area (tab bar + download bar inset), so the last block never ends at the glass
            .padding(.bottom, 40)
        }
        .crowChrome()
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarHidden(false)
    }

    /// Version / Size / Last installed. The manifest has no release date, so the third column is the last Crow install.
    private var statItems: [(String, String)] {
        var items = [("Version", app.version)]
        if let size = app.size { items.append(("Size", crowBytes(size))) }
        if let date = records.first?.date {
            items.append(("Last installed", date.formatted(.dateTime.day().month(.abbreviated))))
        }
        return items
    }

    private var stats: some View {
        let items = statItems
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 0) {
                ForEach(items.indices, id: \.self) { i in
                    if i > 0 { Color.crowLine.frame(width: 1, height: 36) }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(items[i].1).font(.crowMono(17, weight: .medium, relativeTo: .body))
                            .foregroundColor(.crowMonoText).lineLimit(1).minimumScaleFactor(0.7)
                        Text(items[i].0.uppercased()).font(.crowBody(12, weight: .medium, relativeTo: .caption))
                            .foregroundColor(.crowDim).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, i > 0 ? 14 : 0)
                }
            }
            if store.status(app) == .update, let lc = store.lcApp(app) {
                let installed = installedVersion(lc) ?? store.installedBuild(app).map { "build \($0)" } ?? "Unknown"
                Text("Installed \(installed)").font(.crowMono(13, relativeTo: .footnote)).foregroundColor(.crowDim)
            }
        }
    }

    @ViewBuilder
    private var actions: some View {
        if store.active?.id == app.id {
            Button {} label: {
                Label(store.status(app) == .notInstalled ? "Installing…" : "Updating…", systemImage: "arrow.clockwise")
            }
            .buttonStyle(CrowButton(kind: .outline))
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
                                    Text(app.name).font(.crowBody(15, weight: .semibold, relativeTo: .subheadline))
                                        .foregroundColor(.crowTextPrimary).lineLimit(1)
                                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundColor(.crowDim)
                                }
                                Text(store.statusLine).font(.crowBody(13, relativeTo: .footnote)).foregroundColor(.crowDim).lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            if !store.installing {
                                Text("\(Int(store.fraction * 100))%")
                                    .font(.crowMono(15, weight: .medium, relativeTo: .subheadline)).foregroundColor(.crowTealText)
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
                Text("Downloads").font(.crowDisplay(34, relativeTo: .largeTitle)).foregroundColor(.crowTextPrimary)
                Text(headerLine).font(.crowBody(15, relativeTo: .subheadline)).foregroundColor(.crowDim)
            }
            .crowRow(top: 4, bottom: 4)

            if let app = store.active {
                CrowSectionHeader(title: "Active", count: 1).crowRow(top: 12, bottom: 12)
                activeItem(app).crowCard().crowRow()
            }

            CrowSectionHeader(title: "Recently completed", count: store.history.count).crowRow(top: 12, bottom: 12)
            VStack(spacing: 0) {
                if store.history.isEmpty {
                    Text("Apps you install from the Library show up here.")
                        .font(.crowBody(15, relativeTo: .subheadline)).foregroundColor(.crowDim)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                }
                ForEach(Array(store.history.enumerated()), id: \.element.id) { index, record in
                    HStack(spacing: 12) {
                        CrowIconView(url: record.icon, name: record.name, size: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(record.name).font(.crowBody(15, weight: .semibold, relativeTo: .subheadline))
                                .foregroundColor(.crowTextPrimary).lineLimit(1)
                            Text(subtitle(record)).font(.crowMono(12, relativeTo: .footnote)).foregroundColor(.crowDim).lineLimit(1)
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
                    Text(app.name).font(.crowBody(17, weight: .semibold, relativeTo: .headline))
                        .foregroundColor(.crowTextPrimary).lineLimit(1)
                    Text(store.status(app) == .notInstalled ? "Installing \(app.version)" : "Updating to \(app.version)")
                        .font(.crowBody(13, relativeTo: .footnote)).foregroundColor(.crowDim)
                }
            }
            HStack {
                Text(store.installing ? "Authenticating…" : "Downloading")
                    .font(.crowBody(15, weight: .semibold, relativeTo: .subheadline)).foregroundColor(.crowText)
                Spacer()
                if !store.installing {
                    Text("\(Int(store.fraction * 100))%")
                        .font(.crowMono(15, weight: .medium, relativeTo: .subheadline))
                        .foregroundColor(.crowTealText)
                }
            }
            CrowProgressLine(value: store.installing ? nil : store.fraction, height: 6)
            if !store.installing {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(store.speed > 0 ? "\(crowBytes(Int64(store.speed)))/s" : "-")
                            .font(.crowMono(20, weight: .medium, relativeTo: .title3)).foregroundColor(.crowMonoText)
                        Text("Download speed").font(.crowBody(13, relativeTo: .footnote)).foregroundColor(.crowDim)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(store.total > 0 ? "\(crowBytes(store.received)) / \(crowBytes(store.total))" : crowBytes(store.received))
                            .font(.crowMono(13, weight: .medium, relativeTo: .footnote)).foregroundColor(.crowText)
                        if let eta = store.eta {
                            Text(remaining(eta)).font(.crowBody(13, relativeTo: .footnote)).foregroundColor(.crowDim)
                        }
                    }
                }
                Button("Cancel") { store.cancelDownload() }
                    .buttonStyle(CrowButton(kind: .outline))
                    .padding(.top, 4)
            } else {
                Text("LiveContainer is signing and installing the app.")
                    .font(.crowBody(13, relativeTo: .footnote)).foregroundColor(.crowDim)
            }
        }
    }
}

struct CrowSettingsView: View {
    @ObservedObject var store: CrowStore
    @ObservedObject private var sync = CrowSync.shared
    @AppStorage(CrowDefaults.manifestKey) private var manifestURL = CrowDefaults.manifestURL
    @Environment(\.presentationMode) private var presentationMode

    private var versionText: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "Version \(short) (\(build))"
    }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .center) {
                        Text("Crow Settings").font(.crowDisplay(24, relativeTo: .title2)).foregroundColor(.crowTextPrimary)
                        Spacer()
                        Button { presentationMode.wrappedValue.dismiss() } label: {
                            Text("Done").font(.crowBody(17, weight: .semibold, relativeTo: .headline)).foregroundColor(.crowViolet)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                    }
                    .padding(.bottom, 4)

                    CrowEyebrow("Manifest URL")
                    HStack(spacing: 8) {
                        TextField("https://…/apps.json", text: $manifestURL)
                            .font(.crowMono(13, relativeTo: .footnote))
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .disableAutocorrection(true)
                            .submitLabel(.go)
                            .onSubmit { Task { await store.refresh() } }
                            .foregroundColor(.crowMonoText)
                        Button { UIPasteboard.general.string = manifestURL } label: {
                            Image(systemName: "doc.on.doc").foregroundColor(.crowTextSecondary).frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("Copy manifest URL")
                    }
                    .padding(.leading, 14)
                    .padding(.trailing, 2)
                    .frame(minHeight: 56)
                    .background(RoundedRectangle(cornerRadius: crowRadius, style: .continuous).fill(Color.crowTrack))
                    .overlay(RoundedRectangle(cornerRadius: crowRadius, style: .continuous).strokeBorder(Color.crowLine, lineWidth: 1))

                    HStack(spacing: 8) {
                        Button { Task { await store.refresh() } } label: { Label("Reload", systemImage: "arrow.clockwise") }
                            .buttonStyle(CrowButton(kind: .outline))
                        Button { manifestURL = CrowDefaults.manifestURL } label: { Label("Use default", systemImage: "arrow.uturn.backward") }
                            .buttonStyle(CrowButton(kind: .outline))
                            .disabled(manifestURL == CrowDefaults.manifestURL)
                    }

                    if store.source == "remote" {
                        HStack(spacing: 8) {
                            Circle().fill(Color.crowTeal).frame(width: 7, height: 7).accessibilityHidden(true)
                            Text(statusText).font(.crowBody(14, relativeTo: .footnote)).foregroundColor(.crowText)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(Color.crowSurface2))
                        .overlay(Capsule().strokeBorder(Color.crowLine, lineWidth: 1))
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.crowWarning).accessibilityHidden(true)
                            Text(statusText)
                        }
                        .font(.crowBody(13, relativeTo: .footnote))
                        .foregroundColor(.crowDim)
                        .padding(.horizontal, 4)
                    }

                    CrowEyebrow("Sync").padding(.top, 16)
                    NavigationLink(destination: CrowSyncSettingsView()) {
                        HStack(spacing: 12) {
                            Image(systemName: "arrow.triangle.2.circlepath.icloud")
                                .font(.title3).foregroundColor(.crowTextSecondary).frame(width: 28)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Sync saves between devices").font(.crowBody(17, weight: .semibold, relativeTo: .headline))
                                    .foregroundColor(.crowTextPrimary)
                                Text(sync.isEnabled ? "On" : "Off").font(.crowBody(14, relativeTo: .footnote)).foregroundColor(.crowDim)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundColor(.crowDim)
                        }
                        .padding(16)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .crowSurfaceCard()

                    CrowEyebrow("About").padding(.top, 16)
                    HStack(alignment: .top, spacing: 14) {
                        CrowMarkView(size: 36) // mock: glyph ~64% of the tile
                            .foregroundColor(.crowTextPrimary)
                            .frame(width: 56, height: 56)
                            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.crowCard))
                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.crowLine, lineWidth: 1))
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Crow").font(.crowDisplay(20, weight: .semibold, relativeTo: .title3)).foregroundColor(.crowTextPrimary)
                            Text(versionText).font(.crowMono(13, relativeTo: .footnote)).foregroundColor(.crowTextSecondary)
                            Text("Crow is a fork of LiveContainer, licensed AGPL-3.0.")
                                .font(.crowBody(14, relativeTo: .footnote)).foregroundColor(.crowDim)
                        }
                    }
                    .padding(.top, 4)

                    VStack(spacing: 0) {
                        Link(destination: URL(string: "https://github.com/Worrcc/crow-lc")!) {
                            linkRow("Source code", systemImage: "arrow.up.right.square")
                        }
                        CrowHairline().padding(.horizontal, 16)
                        NavigationLink(destination: CrowLicensesView()) {
                            linkRow("Licenses", systemImage: "chevron.right")
                        }
                    }
                    .buttonStyle(.plain)
                    .crowSurfaceCard()
                    .padding(.top, 8)

                    Text("Made with care")
                        .font(.crowMono(12, relativeTo: .footnote)).foregroundColor(.crowDim)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 16)
                }
                .padding(20)
            }
            .crowChrome()
            .navigationBarHidden(true)
        }
        .navigationViewStyle(.stack)
        .tint(.crowViolet)
    }

    private func linkRow(_ title: String, systemImage: String) -> some View {
        HStack {
            Text(title).font(.crowBody(17, relativeTo: .body)).foregroundColor(.crowTextPrimary)
            Spacer()
            Image(systemName: systemImage).font(.callout).foregroundColor(.crowDim)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 52)
        .contentShape(Rectangle())
    }

    private var statusText: String {
        let n = store.apps.count
        let loaded = "\(n) app\(n == 1 ? "" : "s") loaded"
        switch store.source {
        case "remote": return loaded
        case "cache": return "Offline – showing the saved list (\(loaded)). \(store.lastError ?? "")"
        case "bundled": return "Offline – showing the built-in list (\(loaded)). \(store.lastError ?? "")"
        default: return store.lastError ?? "Not loaded yet."
        }
    }
}

/// Licence notes behind Crow Settings > Licenses.
private struct CrowLicensesView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                note("Crow and LiveContainer", "GNU Affero General Public License v3.0 (AGPL-3.0). Source: github.com/Worrcc/crow-lc.")
                note("Inter, Space Grotesk, JetBrains Mono", "SIL Open Font License 1.1.")
            }
            .padding(20)
        }
        .crowChrome()
        .navigationTitle("Licenses")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func note(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.crowBody(17, weight: .semibold, relativeTo: .headline)).foregroundColor(.crowTextPrimary)
            Text(text).font(.crowBody(15, relativeTo: .subheadline)).foregroundColor(.crowText)
        }
    }
}
