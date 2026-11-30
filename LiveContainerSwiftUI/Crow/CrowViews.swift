import SwiftUI
import CrowSyncCore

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

/// Library sort order, persisted under `crow.librarySort`.
private enum CrowLibrarySort: String, CaseIterable {
    case recentlyPlayed, mostPlaytime, name, recentlyInstalled, recentlyUpdated

    var title: String {
        switch self {
        case .recentlyPlayed: return "Recently played"
        case .mostPlaytime: return "Most playtime"
        case .name: return "Name A-Z"
        case .recentlyInstalled: return "Recently installed"
        case .recentlyUpdated: return "Recently updated"
        }
    }
}

/// One Library row: a manifest app, or an LC app that is installed but not in the manifest.
enum CrowRowItem: Identifiable {
    case crow(CrowAppEntry)
    case local(LCAppModel)

    var id: String {
        switch self {
        case .crow(let app): return app.bundleID
        case .local(let lc): return lc.appInfo.bundleIdentifier() ?? ""
        }
    }

    var name: String {
        switch self {
        case .crow(let app): return app.name
        case .local(let lc): return lc.appInfo.displayName() ?? id
        }
    }
}

/// 44pt circle icon for header and toolbar buttons (Library header, Detail page star and menu).
func crowRoundIcon(_ symbol: String, tint: Color = .crowTextPrimary, bare: Bool = false) -> some View {
    Image(systemName: symbol)
        .font(.crowBody(18, weight: .medium, relativeTo: .body))
        .foregroundColor(tint)
        .frame(width: 44, height: 44)
        .background(Circle().fill(bare ? Color.clear : Color.crowSurface2))
        .overlay(Circle().strokeBorder(bare ? Color.clear : Color.white.opacity(0.1), lineWidth: 1))
        .contentShape(Circle())
}

/// iOS 26 wraps toolbar buttons in its own glass capsule, so the custom circle would double up there.
var crowToolbarBare: Bool { if #available(iOS 26.0, *) { return true } else { return false } }

/// Library rows: Favorites, Installed and Available from the manifest plus LC-only apps.
struct CrowLibraryView: View {
    @ObservedObject private var store = CrowStore.shared
    // observed so status refreshes when LC's app list changes
    @EnvironmentObject private var sharedModel: SharedModel
    @EnvironmentObject private var downloadHelper: DownloadHelper
    @ObservedObject private var sync = CrowSync.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var showDownloads = false
    @State private var confirming: CrowAppEntry?
    @AppStorage("crow.librarySort") private var sortRaw = CrowLibrarySort.recentlyPlayed.rawValue
    @State private var favorites = CrowFavorites.load()
    @State private var radial: (item: CrowRowItem, frame: CGRect)?
    @State private var shareItem: CrowRowItem?
    @State private var pickingROM = false
    @State private var playingROM: CrowEmuGame?
    @State private var roms = CrowEmuStorage.library()
    @StateObject private var uninstallAlert = YesNoHelper()
    @StateObject private var deleteDataAlert = YesNoHelper()
    @State private var uninstallError: String?

    private var sort: CrowLibrarySort { CrowLibrarySort(rawValue: sortRaw) ?? .recentlyPlayed }

    var body: some View {
        NavigationView {
            List {
                header.crowRow(top: 8, bottom: 12)
                if store.apps.isEmpty && items.isEmpty {
                    emptyState.crowRow(top: 48)
                }
                let installed = sorted(items.filter(isInstalled))
                section("Favorites", installed.filter { favorites.contains($0.id) })
                section("Installed", installed.filter { !favorites.contains($0.id) })
                gamesSection
                section("Available", sorted(items.filter { !isInstalled($0) }))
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
            .onAppear { favorites = CrowFavorites.load() }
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
        .modifier(CrowEmuLauncher(picking: $pickingROM, game: $playingROM, onImported: { roms = CrowEmuStorage.library() }))
        // on the NavigationView so it stays above the tab bar on pushed pages too
        .safeAreaInset(edge: .bottom, spacing: 0) {
            CrowDownloadBar(store: store) { showDownloads = true }
        }
        .overlay {
            if let r = radial {
                CrowRadialMenu(anchor: r.frame, actions: radialActions(r.item)) { radial = nil }
                    .transition(.opacity)
            }
        }
        .alert("lc.appBanner.confirmUninstallTitle".loc, isPresented: $uninstallAlert.show) {
            Button("lc.appBanner.uninstall".loc, role: .destructive) { uninstallAlert.close(result: true) }
            Button("lc.common.cancel".loc, role: .cancel) { uninstallAlert.close(result: false) }
        }
        .background(
            Color.clear.alert("lc.appBanner.deleteDataTitle".loc, isPresented: $deleteDataAlert.show) {
                Button("lc.common.delete".loc, role: .destructive) { deleteDataAlert.close(result: true) }
                Button("lc.common.no".loc, role: .cancel) { deleteDataAlert.close(result: false) }
            }
        )
        .alert("Couldn't uninstall", isPresented: Binding(get: { uninstallError != nil }, set: { if !$0 { uninstallError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(uninstallError ?? "") }
        .sheet(item: $shareItem) { item in
            ActivityViewController(activityItems: shareItems(item))
        }
        .sheet(item: $confirming) { app in
            CrowInstallSheet(app: app, store: store, downloadHelper: downloadHelper)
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

    // MARK: rows

    /// Manifest apps, then LC-only apps (matched by bundle id, so nothing is listed twice).
    private var items: [CrowRowItem] {
        store.apps.map(CrowRowItem.crow) + store.localApps.map(CrowRowItem.local)
    }

    private func isInstalled(_ item: CrowRowItem) -> Bool {
        if case .crow(let app) = item { return store.status(app) != .notInstalled }
        return true
    }

    private func lc(_ item: CrowRowItem) -> LCAppModel? {
        switch item {
        case .crow(let app): return store.lcApp(app)
        case .local(let lc): return lc
        }
    }

    private func sorted(_ list: [CrowRowItem]) -> [CrowRowItem] {
        func key(_ item: CrowRowItem) -> Double {
            let info = lc(item)?.appInfo
            switch sort {
            case .recentlyPlayed: return info?.crowLastPlayed?.timeIntervalSince1970 ?? 0
            case .mostPlaytime: return info?.crowPlaySeconds ?? 0
            // shortcut: LC keeps one date and a replace-install refreshes it, so installed and updated sort alike
            case .recentlyInstalled, .recentlyUpdated: return info?.installationDate?.timeIntervalSince1970 ?? 0
            case .name: return 0
            }
        }
        return list.sorted {
            let a = key($0), b = key($1)
            return a != b ? a > b : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    private func toggleFavorite(_ id: String) {
        if favorites.contains(id) { favorites.remove(id) } else { favorites.insert(id) }
        CrowFavorites.save(favorites)
    }

    private func open(_ item: CrowRowItem) {
        switch item {
        case .crow(let app): CrowSync.shared.play(app)
        case .local(let lc): store.play(local: lc)
        }
    }

    @ViewBuilder
    private var gamesSection: some View {
        if !roms.isEmpty {
            CrowSectionHeader(title: "Games").crowRow(top: 12, bottom: 12)
            ForEach(roms) { game in
                Button { playingROM = game } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "gamecontroller.fill")
                            .font(.system(size: 26))
                            .foregroundColor(.crowTealText)
                            .frame(width: 64, height: 64)
                            .background(RoundedRectangle(cornerRadius: 64 * 0.22, style: .continuous).fill(Color.crowBG))
                        VStack(alignment: .leading, spacing: 4) {
                            Text(game.title).font(.crowBody(17, weight: .semibold, relativeTo: .headline)).foregroundColor(.crowTextPrimary).lineLimit(1)
                            Text(game.system.rawValue.uppercased()).font(.crowMono(13, relativeTo: .footnote)).foregroundColor(.crowDim)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "play.fill").foregroundColor(.crowTealText)
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 96)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: crowRadius, style: .continuous).fill(Color.crowSurface2))
                    .overlay(RoundedRectangle(cornerRadius: crowRadius, style: .continuous).strokeBorder(Color.white.opacity(0.06), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .crowRow(bottom: 12)
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) {
                        CrowEmuStorage.delete(game)
                        roms = CrowEmuStorage.library()
                    } label: { Label("Delete", systemImage: "trash") }
                }
            }
        }
    }

    @ViewBuilder
    private func section(_ title: String, _ list: [CrowRowItem]) -> some View {
        if !list.isEmpty {
            CrowSectionHeader(title: title)
                // 12pt row gap + 12 = 24pt between sections
                .crowRow(top: 12, bottom: 12)
            ForEach(list) { item in
                let installed = isInstalled(item)
                CrowLibraryRow(item: item, store: store, onOpen: { open(item) }, onInstall: {
                    if case .crow(let app) = item { confirming = app }
                })
                    // hidden link: whole row opens the page
                    .background(link(item))
                    .crowRow(bottom: 12)
                    .crowLongPress { frame in
                        if installed { withAnimation(.easeOut(duration: 0.15)) { radial = (item, frame) } }
                    }
                    .swipeActions(edge: .leading) {
                        if installed {
                            Button { toggleFavorite(item.id) } label: {
                                Label(favorites.contains(item.id) ? "Unfavorite" : "Favorite",
                                      systemImage: favorites.contains(item.id) ? "star.slash" : "star")
                            }
                            .tint(.crowWarning)
                        }
                    }
                    .swipeActions(edge: .trailing) {
                        if installed {
                            Button { open(item) } label: { Label("Open", systemImage: "play.fill") }
                                .tint(.crowTeal)
                        }
                    }
            }
        }
    }

    private func radialActions(_ item: CrowRowItem) -> [CrowRadialAction] {
        let fav = favorites.contains(item.id)
        var list = [
            CrowRadialAction(symbol: "play.fill", label: "Open", tint: .crowTeal) { open(item) },
            CrowRadialAction(symbol: fav ? "star.slash" : "star", label: fav ? "Unfavorite" : "Favorite", tint: .crowWarning) { toggleFavorite(item.id) },
        ]
        if let folder = lc(item)?.uiSelectedContainer?.folderName,
           let url = URL(string: "shareddocuments://\(LCPath.dataPath.path)/\(folder)") {
            list.append(CrowRadialAction(symbol: "folder", label: "Container", tint: .crowTextPrimary) { UIApplication.shared.open(url) })
        }
        list.append(CrowRadialAction(symbol: "square.and.arrow.up", label: "Share", tint: .crowTextPrimary) { shareItem = item })
        if let lc = lc(item), !lc.uiIsShared {
            list.append(CrowRadialAction(symbol: "trash", label: "Uninstall", tint: .crowWarning) { Task { await uninstall(lc, id: item.id) } })
        }
        return list
    }

    /// Same steps as the Detail page's uninstall: confirm, optional data delete, remove.
    private func uninstall(_ lc: LCAppModel, id: String) async {
        guard await uninstallAlert.open() == true else { return }
        let appInfo = lc.appInfo
        let containers = appInfo.containers
        var removeData = false
        if !containers.isEmpty { removeData = await deleteDataAlert.open() == true }
        do {
            guard let bundlePath = appInfo.bundlePath() else { throw CocoaError(.fileNoSuchFile) }
            let fm = FileManager.default
            try fm.removeItem(atPath: bundlePath)
            sharedModel.apps.removeAll { $0 == lc }
            sharedModel.hiddenApps.removeAll { $0 == lc }
            favorites.remove(id)
            CrowFavorites.save(favorites)
            if removeData {
                for container in containers {
                    let dataUUID = container.folderName
                    try fm.removeItem(at: LCPath.dataPath.appendingPathComponent(dataUUID))
                    LCUtils.removeAppKeychain(dataUUID: dataUUID)
                    DataManager.shared.model.appDataFolderNames.removeAll { $0 == dataUUID }
                }
            }
        } catch {
            uninstallError = error.localizedDescription
        }
    }

    private func shareItems(_ item: CrowRowItem) -> [Any] {
        var items: [Any] = [item.name]
        if case .crow(let app) = item { items.append(app.ipa) }
        return items
    }

    private func link(_ item: CrowRowItem) -> some View {
        NavigationLink(destination: CrowAppPage(item: item, store: store)) { EmptyView() }.opacity(0)
    }

    /// "16 apps · 8 installed · offline"
    private var summaryLine: String? {
        guard !items.isEmpty else { return nil }
        let n = items.count
        var parts = ["\(n) app\(n == 1 ? "" : "s")", "\(items.filter(isInstalled).count) installed"]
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
                    Button("Settings") { sharedModel.selectedTab = .settings }
                        .buttonStyle(CrowButton(kind: .outline, compact: true))
                }
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
    }

    private func roundIcon(_ symbol: String) -> some View { crowRoundIcon(symbol) }

    private var sortMenu: some View {
        Menu {
            ForEach(CrowLibrarySort.allCases, id: \.self) { mode in
                Button { sortRaw = mode.rawValue } label: {
                    if mode == sort { Label(mode.title, systemImage: "checkmark") } else { Text(mode.title) }
                }
            }
        } label: { roundIcon("arrow.up.arrow.down") }
        .accessibilityLabel("Sort")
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
            sortMenu
            // Settings is a tab now, so no gear here
            if sharedModel.multiLCStatus != 2 {
                addMenu
            }
        }
    }

    /// Add a source (Sources tab) or install an IPA with LC's own picker and install path.
    private var addMenu: some View {
        Menu {
            Button { sharedModel.selectedTab = .sources } label: { Label("Add a source", systemImage: "tray") }
            Button {
                NotificationCenter.default.post(name: NSNotification.CrowPickIPANotification, object: nil)
            } label: { Label("Install IPA from file", systemImage: "doc.badge.plus") }
            Button { pickingROM = true } label: { Label("Add a game (ROM)…", systemImage: "gamecontroller") }
        } label: { roundIcon("plus") }
        .accessibilityLabel("Add")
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

}

/// 96pt row: icon, title, one-line summary, version + playtime pill, fixed 44pt action column.
private struct CrowLibraryRow: View {
    let item: CrowRowItem
    @ObservedObject var store: CrowStore
    let onOpen: () -> Void
    let onInstall: () -> Void
    @EnvironmentObject private var downloadHelper: DownloadHelper

    private var lc: LCAppModel? {
        switch item {
        case .crow(let app): return store.lcApp(app)
        case .local(let lc): return lc
        }
    }

    private var summary: String {
        switch item {
        case .crow(let app): return app.summary
        case .local: return item.id
        }
    }

    private var version: String {
        switch item {
        case .crow(let app): return installedVersion(lc) ?? app.version
        case .local: return installedVersion(lc) ?? ""
        }
    }

    private var label: String {
        item.name
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            icon
            VStack(alignment: .leading, spacing: 4) {
                Text(item.name).font(.crowBody(17, weight: .semibold, relativeTo: .headline)).foregroundColor(.crowTextPrimary).lineLimit(1)
                Text(summary).font(.crowBody(15, relativeTo: .subheadline)).foregroundColor(.crowTextSecondary).lineLimit(1)
                HStack(spacing: 8) {
                    if case .crow(let app) = item, let pill = crowStatusPill(app, store) { pill }
                    Text(version).font(.crowMono(13, relativeTo: .footnote)).foregroundColor(.crowDim).lineLimit(1)
                    Spacer(minLength: 0)
                    if let lc { playtime(lc.appInfo.crowPlaySeconds) }
                }
            }
            action.frame(width: 44)
        }
        .padding(.horizontal, 12)
        .frame(height: 96)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: crowRadius, style: .continuous).fill(Color.crowSurface2))
        .overlay(RoundedRectangle(cornerRadius: crowRadius, style: .continuous).strokeBorder(Color.white.opacity(0.06), lineWidth: 1))
    }

    @ViewBuilder
    private var icon: some View {
        switch item {
        case .crow(let app):
            CrowIconView(url: app.icon, name: app.name, size: 64)
        case .local(let lc):
            Image(uiImage: lc.appInfo.iconIsDarkIcon(true) ?? UIImage())
                .resizable().scaledToFill()
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 64 * 0.22, style: .continuous))
                .accessibilityHidden(true)
        }
    }

    private func playtime(_ seconds: Double) -> some View {
        Text(playtimeText(seconds: seconds))
            .font(.crowBody(13, weight: .medium, relativeTo: .footnote))
            .foregroundColor(.crowTextSecondary)
            .lineLimit(1)
            .frame(width: 116, height: 24)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.crowBG))
    }

    @ViewBuilder
    private var action: some View {
        if case .crow(let app) = item, store.status(app) == .notInstalled {
            if store.active?.id == app.id {
                ProgressView().tint(.crowBlue).frame(width: 44, height: 44)
            } else {
                Button(action: onInstall) {
                    Image(systemName: "arrow.down")
                        .font(.crowBody(14, weight: .semibold, relativeTo: .body))
                        .foregroundColor(.crowTealText)
                        .frame(width: 32, height: 32)
                        .overlay(Circle().strokeBorder(Color.crowTealText, lineWidth: 1.5))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(store.active != nil || downloadHelper.isDownloading)
                .accessibilityLabel("Install \(label)")
            }
        } else {
            Button(action: onOpen) {
                Image(systemName: "play.fill")
                    .font(.crowBody(13, weight: .semibold, relativeTo: .body))
                    .foregroundColor(.crowTextPrimary)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(Color.crowBG))
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // launching replaces this process and would kill a running install
            .disabled(store.installing)
            .accessibilityLabel("Open \(label)")
        }
    }
}

/// Plain sheet before an install: "version · size · source" and a confirm button.
private struct CrowInstallSheet: View {
    let app: CrowAppEntry
    @ObservedObject var store: CrowStore
    let downloadHelper: DownloadHelper
    @Environment(\.presentationMode) private var presentation

    private var detail: String {
        [app.version, app.size.map(crowBytes), app.ipa.host].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        VStack(spacing: 16) {
            CrowIconView(url: app.icon, name: app.name, size: 80)
            Text(app.name).font(.crowDisplay(24, relativeTo: .title2)).foregroundColor(.crowTextPrimary)
            Text(detail).font(.crowMono(13, relativeTo: .footnote)).foregroundColor(.crowDim)
            Button("Install") {
                presentation.wrappedValue.dismiss()
                Task { await store.install(app, lcDownloader: downloadHelper) }
            }
            .buttonStyle(CrowButton(kind: .install))
            .padding(.top, 8)
            Button("Cancel") { presentation.wrappedValue.dismiss() }
                .buttonStyle(CrowButton(kind: .outline))
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(CrowBackground())
    }
}

/// Detail page for a manifest app or an LC-only app. LC-only apps have no manifest data, so no About / What's new.
struct CrowAppPage: View {
    let item: CrowRowItem
    @ObservedObject var store: CrowStore
    @EnvironmentObject private var sharedModel: SharedModel
    @EnvironmentObject private var downloadHelper: DownloadHelper
    @ObservedObject private var sync = CrowSync.shared
    @Environment(\.presentationMode) private var presentationMode
    @State private var expanded = false
    @State private var favorites = CrowFavorites.load()
    @State private var sharing = false
    @State private var showMods = false
    @State private var errorText: String?
    @StateObject private var uninstallAlert = YesNoHelper()
    @StateObject private var deleteDataAlert = YesNoHelper()

    private var app: CrowAppEntry? {
        if case .crow(let app) = item { return app }
        return nil
    }

    private var lc: LCAppModel? {
        switch item {
        case .crow(let app): return store.lcApp(app)
        case .local(let lc): return lc
        }
    }

    /// Crow installs of this app, newest first (history has no app id, so match by name).
    private var records: [CrowDownloadRecord] { store.history.filter { $0.name == item.name } }

    private var isFavorite: Bool { favorites.contains(item.id) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(alignment: .center, spacing: 16) {
                    icon
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.name).font(.crowDisplay(24, relativeTo: .title2)).foregroundColor(.crowTextPrimary).lineLimit(3)
                        if let app {
                            if let developer = app.developer {
                                Text(developer).font(.crowBody(15, relativeTo: .subheadline)).foregroundColor(.crowDim).lineLimit(1)
                            }
                            if let pill = crowStatusPill(app, store) { pill.padding(.top, 2) }
                        } else {
                            Text(item.id).font(.crowBody(15, relativeTo: .subheadline)).foregroundColor(.crowDim).lineLimit(1)
                        }
                    }
                }

                VStack(spacing: 10) { actions }

                stats

                syncAndContainer
                if let lc { CrowProfilesCard(model: lc) }

                if let app {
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
                                if index == 0 && record.version == app?.version {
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

                // last: the least used block
                if let lc { CrowTweaksCard(model: lc) }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            // on top of the safe area (tab bar + download bar inset), so the last block never ends at the glass
            .padding(.bottom, 120)
        }
        .crowChrome()
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarHidden(false)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                if lc != nil {
                    Button { toggleFavorite() } label: {
                        crowRoundIcon(isFavorite ? "star.fill" : "star", tint: isFavorite ? .crowWarning : .crowTextPrimary, bare: crowToolbarBare)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isFavorite ? "Unfavorite" : "Favorite")
                }
                moreMenu
            }
        }
        .onAppear { favorites = CrowFavorites.load() }
        .sheet(isPresented: $sharing) {
            ActivityViewController(activityItems: shareItems)
        }
        .alert("lc.appBanner.confirmUninstallTitle".loc, isPresented: $uninstallAlert.show) {
            Button("lc.appBanner.uninstall".loc, role: .destructive) { uninstallAlert.close(result: true) }
            Button("lc.common.cancel".loc, role: .cancel) { uninstallAlert.close(result: false) }
        } message: {
            Text("lc.appBanner.confirmUninstallMsg %@".localizeWithFormat(item.name))
        }
        .background(
            Color.clear.alert("lc.appBanner.deleteDataTitle".loc, isPresented: $deleteDataAlert.show) {
                Button("lc.common.delete".loc, role: .destructive) { deleteDataAlert.close(result: true) }
                Button("lc.common.no".loc, role: .cancel) { deleteDataAlert.close(result: false) }
            } message: {
                Text("lc.appBanner.deleteDataMsg %@".localizeWithFormat(item.name))
            }
        )
        .background(
            Color.clear.alert("Error", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorText ?? "")
            }
        )
    }

    @ViewBuilder
    private var icon: some View {
        Group {
            switch item {
            case .crow(let app):
                CrowIconView(url: app.icon, name: app.name, size: 80)
            case .local(let lc):
                Image(uiImage: lc.appInfo.iconIsDarkIcon(true) ?? UIImage())
                    .resizable().scaledToFill()
                    .frame(width: 80, height: 80)
                    .clipShape(RoundedRectangle(cornerRadius: 80 * 0.22, style: .continuous))
                    .accessibilityHidden(true)
            }
        }
        .shadow(color: .black.opacity(0.45), radius: 12, y: 6)
    }

    // MARK: toolbar menu

    private var moreMenu: some View {
        Menu {
            if lc != nil {
                Button { play() } label: { Label("Open", systemImage: "play.fill") }
                Button { toggleFavorite() } label: {
                    Label(isFavorite ? "Unfavorite" : "Favorite", systemImage: isFavorite ? "star.slash" : "star")
                }
            }
            Button { sharing = true } label: { Label("Share", systemImage: "square.and.arrow.up") }
            if let folder = lc?.uiSelectedContainer?.folderName,
               let url = URL(string: "shareddocuments://\(LCPath.dataPath.path)/\(folder)") {
                Button { UIApplication.shared.open(url) } label: { Label("Reveal container", systemImage: "folder") }
            }
            if let lc, !lc.uiIsShared {
                Divider()
                Button(role: .destructive) { Task { await uninstall(lc) } } label: {
                    Label("Uninstall", systemImage: "trash").foregroundColor(.crowWarning)
                }
            }
        } label: { crowRoundIcon("ellipsis", bare: crowToolbarBare) }
        .accessibilityLabel("More")
    }

    private var shareItems: [Any] {
        var items: [Any] = [item.name]
        if let app { items.append(app.ipa) }
        return items
    }

    private func play() {
        if let app { sync.play(app) } else if let lc { store.play(local: lc) }
    }

    private func toggleFavorite() {
        favorites = CrowFavorites.load()
        if favorites.contains(item.id) { favorites.remove(item.id) } else { favorites.insert(item.id) }
        CrowFavorites.save(favorites)
    }

    /// Same steps as LCAppBannerViewController.uninstall (that one is tied to UIKit alerts): confirm, optional data delete, remove.
    private func uninstall(_ lc: LCAppModel) async {
        guard await uninstallAlert.open() == true else { return }
        let appInfo = lc.appInfo
        let containers = appInfo.containers
        var removeData = false
        if !containers.isEmpty {
            removeData = await deleteDataAlert.open() == true
        }
        do {
            guard let bundlePath = appInfo.bundlePath() else { throw CocoaError(.fileNoSuchFile) }
            let fm = FileManager.default
            try fm.removeItem(atPath: bundlePath)
            sharedModel.apps.removeAll { $0 == lc }
            sharedModel.hiddenApps.removeAll { $0 == lc }
            var ids = CrowFavorites.load()
            ids.remove(item.id)
            CrowFavorites.save(ids)
            if removeData {
                for container in containers {
                    let dataUUID = container.folderName
                    try fm.removeItem(at: LCPath.dataPath.appendingPathComponent(dataUUID))
                    LCUtils.removeAppKeychain(dataUUID: dataUUID)
                    DataManager.shared.model.appDataFolderNames.removeAll { $0 == dataUUID }
                }
            }
            presentationMode.wrappedValue.dismiss()
        } catch {
            errorText = error.localizedDescription
        }
    }

    // MARK: stats

    /// Only entries with data; the manifest has no release date, so Updated is the last Crow install (else LC's install date).
    private var statItems: [(String, String)] {
        var items: [(String, String)] = []
        let info = lc?.appInfo
        if let app {
            items.append(("Version", app.version))
            if let size = app.size { items.append(("Size", crowBytes(size))) }
        } else if let version = installedVersion(lc) {
            items.append(("Version", version))
        }
        if let date = records.first?.date ?? info?.installationDate {
            items.append(("Updated", date.formatted(.dateTime.day().month(.abbreviated))))
        }
        if let info {
            if app != nil || info.crowPlaySeconds > 0 { items.append(("Playtime", playtimeText(seconds: info.crowPlaySeconds))) }
            if let last = info.crowLastPlayed {
                items.append(("Last played", RelativeDateTimeFormatter().localizedString(for: last, relativeTo: Date())))
            } else if app != nil {
                items.append(("Last played", "Never"))
            }
            if app != nil || info.crowLaunchCount > 0 { items.append(("Launches", "\(info.crowLaunchCount)")) }
        }
        return items
    }

    private var stats: some View {
        let all = statItems
        // rows of three
        let rows = stride(from: 0, to: all.count, by: 3).map { Array(all[$0..<min($0 + 3, all.count)]) }
        return VStack(alignment: .leading, spacing: 12) {
            ForEach(rows.indices, id: \.self) { r in
                HStack(alignment: .top, spacing: 0) {
                    ForEach(0..<3, id: \.self) { i in
                        if i > 0 { Color.crowLine.frame(width: 1, height: 36).opacity(i < rows[r].count ? 1 : 0) }
                        if i < rows[r].count {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(rows[r][i].1).font(.crowMono(17, weight: .medium, relativeTo: .body))
                                    .foregroundColor(.crowMonoText).lineLimit(1).minimumScaleFactor(0.7)
                                Text(rows[r][i].0.uppercased()).font(.crowBody(12, weight: .medium, relativeTo: .caption))
                                    .foregroundColor(.crowDim).lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.leading, i > 0 ? 14 : 0)
                        } else {
                            Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                        }
                    }
                }
            }
            if let app, store.status(app) == .update, let lc {
                let installed = installedVersion(lc) ?? store.installedBuild(app).map { "build \($0)" } ?? "Unknown"
                Text("Installed \(installed)").font(.crowMono(13, relativeTo: .footnote)).foregroundColor(.crowDim)
            }
        }
    }

    // MARK: sync + container

    /// One card: Save sync (manifest apps with saves) over Container (installed apps).
    @ViewBuilder
    private var syncAndContainer: some View {
        if let app, app.saves != nil, sync.isEnabled, let lc {
            CrowSyncStatusCard(app: app, footer: AnyView(containerRow(lc)))
        } else if let lc {
            containerRow(lc).crowCard(padding: 0)
        }
    }

    private func containerRow(_ lc: LCAppModel) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "shippingbox").foregroundColor(.crowDim).frame(width: 24).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Container").font(.footnote).foregroundColor(.crowDim)
                Text(lc.uiSelectedContainer.map { $0.name == $0.folderName ? $0.name : "\($0.name) · \($0.folderName)" } ?? "None yet")
                    .font(.subheadline.weight(.medium)).foregroundColor(.crowText).lineLimit(1)
            }
            Spacer(minLength: 8)
            NavigationLink(destination: LCAppSettingsView(model: lc)) {
                Text("Manage").font(.crowBody(15, weight: .semibold, relativeTo: .subheadline)).foregroundColor(.crowTealText)
                    .frame(minHeight: 44)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }

    // MARK: actions

    @ViewBuilder
    private var actions: some View {
        if let app {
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
                    Button { install(app) } label: { Label("Install", systemImage: "arrow.down.circle.fill") }
                        .buttonStyle(CrowButton(kind: .install))
                        .disabled(busy)
                case .update:
                    Button { install(app) } label: { Label("Update", systemImage: "arrow.triangle.2.circlepath") }
                        .buttonStyle(CrowButton(kind: .install))
                        .disabled(busy)
                    // the installed (older) build stays playable
                    playButton
                case .installed:
                    playButton
                }
            }
        } else {
            playButton
        }
    }

    private var playButton: some View {
        HStack(spacing: 10) {
            Button { play() } label: { Label("Play", systemImage: "play.fill") }
                .buttonStyle(CrowButton(kind: .play))
                // launching replaces this process and would kill a running install
                .disabled(store.installing || sync.play != nil)
            if lc != nil && CrowMods.supportsMods(lc, name: item.name) {
                Button { showMods = true } label: { Image(systemName: "puzzlepiece.extension").frame(height: 52) }
                    .buttonStyle(CrowButton(kind: .outline))
                    .frame(width: 52)
                    .accessibilityLabel("Mods")
                    .sheet(isPresented: $showMods) {
                        CrowModsView(appName: item.name, container: lc?.uiSelectedContainer?.containerURL)
                    }
            }
        }
    }

    private func install(_ app: CrowAppEntry) {
        Task { await store.install(app, lcDownloader: downloadHelper) }
    }
}

/// True when this process has CS_DEBUGGED (JIT can run). csops is not in Swift's Darwin overlay, so it is looked up.
private func crowJITAvailable() -> Bool {
#if targetEnvironment(simulator)
    return true
#else
    typealias CSOps = @convention(c) (Int32, UInt32, UnsafeMutableRawPointer?, Int) -> Int32
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "csops") else { return false }
    var flags: UInt32 = 0
    _ = unsafeBitCast(symbol, to: CSOps.self)(getpid(), 0, &flags, 4)
    return flags & 0x10000000 != 0
#endif
}

/// Tweaks block at the bottom of the Detail page: this app's tweak folder with a toggle per dylib / framework, and JIT.
private struct CrowTweaksCard: View {
    @ObservedObject var model: LCAppModel
    @EnvironmentObject private var sharedModel: SharedModel
    @State private var tweaks: [LCTweakItem] = []
    @State private var errorText: String?

    private var folderURL: URL? {
        guard let folder = model.uiTweakFolder else { return nil }
        return (model.appInfo.isShared ? LCPath.lcGroupTweakPath : LCPath.tweakPath).appendingPathComponent(folder)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            CrowEyebrow("Tweaks")
            VStack(spacing: 0) {
                if tweaks.isEmpty {
                    VStack(spacing: 12) {
                        Text("No tweaks yet").font(.crowBody(15, relativeTo: .subheadline)).foregroundColor(.crowDim)
                        Button { sharedModel.selectedTab = .sources } label: { Label("Browse sources", systemImage: "magnifyingglass") }
                            .buttonStyle(CrowButton(kind: .outline))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(16)
                }
                ForEach(tweaks, id: \.self) { tweak in
                    HStack(spacing: 12) {
                        Image(systemName: tweak.isFramework ? "shippingbox.fill" : "building.columns.fill")
                            .foregroundColor(.crowDim).frame(width: 24).accessibilityHidden(true)
                        Text(tweak.displayName).font(.crowMono(14, relativeTo: .footnote)).foregroundColor(.crowText)
                            .lineLimit(1).opacity(tweak.isEnabled ? 1 : 0.4)
                        Spacer(minLength: 8)
                        Toggle("", isOn: Binding(get: { tweak.isEnabled }, set: { setEnabled(tweak, $0) }))
                            .tint(.crowViolet).labelsHidden()
                    }
                    .padding(.horizontal, 16)
                    .frame(minHeight: 44)
                    CrowHairline().padding(.horizontal, 16)
                }
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("JIT").font(.subheadline.weight(.medium)).foregroundColor(.crowText)
                        if !crowJITAvailable() {
                            Text("Requires JIT, which is off on this device.").font(.footnote).foregroundColor(.crowDim)
                        }
                    }
                    Spacer(minLength: 8)
                    Toggle("", isOn: $model.uiIsJITNeeded).tint(.crowViolet).labelsHidden()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .frame(minHeight: 44)
            }
            .crowCard(padding: 0)
        }
        .onAppear(perform: reload)
        .onChange(of: model.uiTweakFolder) { _ in reload() }
        .alert("Error", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorText ?? "")
        }
    }

    /// Top level of the folder only; subfolders (other than .framework) are managed in LC's Tweaks tab.
    private func reload() {
        guard let folderURL, let files = try? FileManager().contentsOfDirectory(atPath: folderURL.path) else {
            tweaks = []
            return
        }
        tweaks = files.sorted().compactMap { name in
            var isDir: ObjCBool = false
            let url = folderURL.appendingPathComponent(name)
            FileManager().fileExists(atPath: url.path, isDirectory: &isDir)
            let enabled = !name.hasSuffix(LCTweakItem.disabledSuffix)
            let base = enabled ? name : String(name.dropLast(LCTweakItem.disabledSuffix.count))
            let isFramework = isDir.boolValue && base.hasSuffix(".framework")
            let isTweak = !isDir.boolValue && base.hasSuffix(".dylib")
            guard (isFramework || isTweak), base != "TweakLoader.dylib" else { return nil }
            return LCTweakItem(fileUrl: url, isFolder: isDir.boolValue, isFramework: isFramework, isTweak: isTweak, isEnabled: enabled)
        }
    }

    private func setEnabled(_ tweak: LCTweakItem, _ enabled: Bool) {
        do { _ = try tweak.settingEnabled(enabled) } catch { errorText = error.localizedDescription }
        reload()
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
    @EnvironmentObject private var sharedModel: SharedModel
    @State private var showLCSettings = false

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
                    // tab root now, so no Done button
                    Text("Settings").font(.crowDisplay(34, relativeTo: .largeTitle)).foregroundColor(.crowTextPrimary)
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

                    // LiveContainer's own pages (they used to be the Settings and Tweaks tabs)
                    CrowEyebrow("Advanced").padding(.top, 16)
                    VStack(spacing: 0) {
                        NavigationLink(destination: LCSettingsView().navigationBarHidden(false), isActive: $showLCSettings) {
                            linkRow("Launch, containers & signing", systemImage: "chevron.right")
                        }
                        if sharedModel.multiLCStatus != 2 {
                            CrowHairline().padding(.horizontal, 16)
                            NavigationLink(destination: LCTweakFolderView(baseUrl: LCPath.tweakPath, isRoot: true).navigationBarHidden(false)) {
                                linkRow("Tweaks", systemImage: "chevron.right")
                            }
                        }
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
                            Text("The built-in Game Boy and GBA player uses mGBA by Jeffrey Pfau and contributors (MPL-2.0).")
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
        // a livecontainer://certificate link lands on this tab: open LC's page, whose onAppear consumes the link
        .onAppear { openCertificateLink() }
        .onChange(of: sharedModel.deepLink) { _ in openCertificateLink() }
    }

    private func openCertificateLink() {
        guard sharedModel.selectedTab == .settings, sharedModel.deepLink?.host == "certificate" else { return }
        DispatchQueue.main.async { showLCSettings = true }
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
                note("mGBA 0.10.5", "Mozilla Public License 2.0. © Jeffrey Pfau and contributors. Source: github.com/mgba-emu/mgba; the copy built into Crow is in ios-emu/CrowMGBA.")
                note("blip_buf (part of mGBA)", "GNU Lesser General Public License 2.1. © Shay Green.")
                note("inih (part of mGBA)", "New BSD License. © Ben Hoyt.")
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
