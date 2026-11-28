import SwiftUI

/// Status chip for an app, including live download progress.
@MainActor
private func crowStatusPill(_ app: CrowAppEntry, _ store: CrowStore) -> CrowPill {
    let status = store.status(app)
    if store.active?.id == app.id {
        let verb = status == .notInstalled ? "Installing" : "Updating"
        if store.installing { return CrowPill(text: "\(verb)…", color: .crowBlue) }
        return CrowPill(text: "\(verb) \(Int(store.fraction * 100))%", color: .crowBlue)
    }
    switch status {
    case .update: return CrowPill(text: "Update", color: .crowBlue)
    case .installed: return CrowPill(text: "Installed", color: .crowGreenText)
    case .notInstalled: return CrowPill(text: "Not installed", color: Color(crowHex: 0xB0BAC4))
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
    @State private var showSettings = false
    @State private var showDownloads = false

    var body: some View {
        NavigationView {
            List {
                header.crowRow(top: 8, bottom: 4)
                if store.apps.isEmpty {
                    Text(store.lastError ?? "Loading…")
                        .foregroundColor(.crowDim)
                        .padding(.vertical, 24)
                        .crowRow()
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
        .task { await store.refresh() }
        .alert("Crow", isPresented: Binding(
            get: { store.message != nil },
            set: { if !$0 { store.message = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(store.message ?? "")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center) {
                Text("Library").font(.largeTitle.bold()).foregroundColor(.white)
                Spacer()
                Button { showSettings = true } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundColor(.crowText)
                        .frame(width: 40, height: 40)
                        .background(RoundedRectangle(cornerRadius: crowRadius, style: .continuous).fill(Color(crowHex: 0x243347)))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Crow Settings")
            }
            Text("Your apps. Ready when you are.")
                .font(.subheadline)
                .foregroundColor(.crowDim)
        }
    }

    @ViewBuilder
    private func section(_ title: String, _ status: CrowAppStatus) -> some View {
        let apps = store.apps.filter { store.status($0) == status }
        if !apps.isEmpty {
            CrowSectionHeader(title: title, count: apps.count)
                // 12pt card gap + 8 = 20pt between sections
                .crowRow(top: 8, bottom: 10)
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
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 14) {
                CrowIconView(url: app.icon, name: app.name, size: 64)
                VStack(alignment: .leading, spacing: 4) {
                    Text(app.name).font(.headline).foregroundColor(.white).lineLimit(1)
                    Text(app.summary).font(.system(size: 13)).foregroundColor(.crowDim).lineLimit(1)
                    crowStatusPill(app, store).padding(.top, 2)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                Text(versionLine).font(.system(size: 13)).foregroundColor(.crowDim).lineLimit(1)
                Spacer(minLength: 8)
                button
            }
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
                Button("Play") { store.play(app) }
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
    @State private var expanded = false

    private let heroHeight: CGFloat = 260
    private let iconSize: CGFloat = 72

    /// Crow installs of this app, newest first (history has no app id, so match by name).
    private var records: [CrowDownloadRecord] { store.history.filter { $0.name == app.name } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                hero
                VStack(alignment: .leading, spacing: 20) {
                    HStack(alignment: .bottom, spacing: 14) {
                        CrowIconView(url: app.icon, name: app.name, size: iconSize)
                            .shadow(color: .black.opacity(0.45), radius: 12, y: 6)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(app.name).font(.system(size: 24, weight: .bold)).foregroundColor(.white).lineLimit(2)
                            HStack(spacing: 8) {
                                if let developer = app.developer {
                                    Text(developer).font(.subheadline).foregroundColor(.crowDim).lineLimit(1)
                                }
                                // Play already says it's installed
                                if store.active?.id == app.id || store.status(app) != .installed {
                                    crowStatusPill(app, store)
                                }
                            }
                        }
                        .padding(.bottom, 4)
                    }
                    // pull the icon up so it overlaps the bottom of the hero
                    .padding(.top, -iconSize / 2)

                    HStack(spacing: 8) { actions }

                    infoCard

                    VStack(alignment: .leading, spacing: 6) {
                        Text(app.summary).font(.system(size: 17, weight: .semibold)).foregroundColor(.crowText).lineLimit(2)
                        Text(app.description).font(.system(size: 15)).foregroundColor(.crowDim)
                            .lineSpacing(3)
                            .lineLimit(expanded ? nil : 4)
                        // shortcut: guesses truncation from length, measure the text if short ones show a stray More
                        if !expanded && app.description.count > 160 {
                            Button("More") { expanded = true }
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(.crowBlue)
                        }
                    }

                    if let changelog = app.changelog {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .firstTextBaseline) {
                                Text("What's new").font(.system(size: 17, weight: .semibold)).foregroundColor(.white)
                                Spacer()
                                if let date = records.first?.date {
                                    Text(date.formatted(date: .abbreviated, time: .omitted))
                                        .font(.system(size: 13)).foregroundColor(.crowDim)
                                }
                            }
                            Text(changelog).font(.system(size: 15)).foregroundColor(.crowText)
                        }
                        .crowCard()
                    }

                    if let shots = app.screenshots, !shots.isEmpty {
                        CrowSectionHeader(title: "Screenshots", count: shots.count).padding(.top, 8)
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

                    if !records.isEmpty {
                        CrowSectionHeader(title: "Version history").padding(.top, 8)
                        VStack(spacing: 0) {
                            let recent = Array(records.prefix(3))
                            ForEach(Array(recent.enumerated()), id: \.element.id) { index, record in
                                HStack {
                                    Text(record.version).fontWeight(.medium).foregroundColor(.crowText)
                                    Spacer()
                                    Text(record.date.formatted(.dateTime.month(.abbreviated).day())).foregroundColor(.crowDim)
                                }
                                .font(.system(size: 15))
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                                if index < recent.count - 1 {
                                    CrowHairline().padding(.horizontal, 16)
                                }
                            }
                        }
                        .crowCard(padding: 0)
                    }
                }
                .padding(.horizontal, 16)
            }
            // clear the (floating) tab bar by more than 24pt
            .padding(.bottom, 32)
        }
        .ignoresSafeArea(edges: .top)
        .crowChrome(transparentBar: true)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarHidden(false)
    }

    /// Hero art (or a blurred screenshot / icon) fading into the page; runs under the status bar.
    private var hero: some View {
        Color.crowBG
            .frame(height: heroHeight)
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
            .overlay(LinearGradient(colors: [.clear, .crowBG], startPoint: UnitPoint(x: 0.5, y: 0.6), endPoint: .bottom))
            .clipped()
    }

    private var infoRows: [(String, String)] {
        var rows = [("Version", app.version)]
        if let lc = store.lcApp(app) {
            let installed = installedVersion(lc) ?? store.installedBuild(app).map { "build \($0)" } ?? "Unknown"
            if installed != app.version { rows.append(("Installed", "\(installed) → \(app.version)")) }
        }
        if let size = app.size { rows.append(("Size", crowBytes(size))) }
        let manifest = UserDefaults.standard.string(forKey: CrowDefaults.manifestKey) ?? CrowDefaults.manifestURL
        if let host = URL(string: manifest.trimmingCharacters(in: .whitespacesAndNewlines))?.host {
            rows.append(("Source", host))
        }
        if let date = records.first?.date {
            rows.append(("Updated", date.formatted(date: .abbreviated, time: .omitted)))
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
        Button { store.play(app) } label: { Label("Play", systemImage: "play.fill") }
            .buttonStyle(CrowButton(kind: .play))
            // launching replaces this process and would kill a running install
            .disabled(store.installing)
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
            .font(.system(size: 15))
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            if !last {
                CrowHairline().padding(.horizontal, 16)
            }
        }
    }
}

/// Bar docked above the tab bar while Crow downloads or installs an app.
struct CrowDownloadBar: View {
    @ObservedObject var store: CrowStore
    let open: () -> Void

    var body: some View {
        if let app = store.active {
            VStack(spacing: 0) {
                CrowProgressLine(value: store.installing ? nil : store.fraction)
                    .clipShape(Rectangle())
                HStack(spacing: 4) {
                    Button(action: open) {
                        HStack(spacing: 12) {
                            CrowIconView(url: app.icon, name: app.name, size: 36)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 4) {
                                    Text(app.name).font(.footnote.weight(.bold)).foregroundColor(.white).lineLimit(1)
                                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundColor(.crowDim)
                                }
                                Text(store.statusLine).font(.caption).foregroundColor(.crowDim).lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            if !store.installing {
                                Text("\(Int(store.fraction * 100))%").font(.footnote.weight(.medium).monospacedDigit()).foregroundColor(.crowText)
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
                .frame(height: 53)
            }
            .background(Color.crowPanel)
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
        guard store.active != nil else { return "Nothing active" }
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

            CrowSectionHeader(title: "Active", count: store.active == nil ? 0 : 1).crowRow(top: 20, bottom: 10)
            Group {
                if let app = store.active {
                    activeItem(app)
                } else {
                    Text("Nothing is downloading.").font(.subheadline).foregroundColor(.crowDim)
                }
            }
            .crowCard()
            .crowRow()

            CrowSectionHeader(title: "Recently completed", count: store.history.count).crowRow(top: 20, bottom: 10)
            VStack(spacing: 0) {
                if store.history.isEmpty {
                    Text("Finished installs show up here.").font(.subheadline).foregroundColor(.crowDim)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                }
                ForEach(Array(store.history.enumerated()), id: \.element.id) { index, record in
                    HStack(spacing: 12) {
                        CrowIconView(url: record.icon, name: record.name, size: 36)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(record.name).font(.subheadline.weight(.bold)).foregroundColor(.white).lineLimit(1)
                            Text(subtitle(record)).font(.caption).foregroundColor(.crowDim).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "checkmark")
                            .font(.caption.weight(.bold))
                            .foregroundColor(.crowGreen)
                            .frame(width: 22, height: 22)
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
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                CrowIconView(url: app.icon, name: app.name, size: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text(app.name).font(.headline).foregroundColor(.white).lineLimit(1)
                    Text(store.status(app) == .notInstalled ? "Installing \(app.version)" : "Updating to \(app.version)")
                        .font(.footnote).foregroundColor(.crowDim)
                }
            }
            HStack {
                Text(store.installing ? "Authenticating…" : "Downloading").font(.subheadline.weight(.medium)).foregroundColor(.crowText)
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
                            .font(.title3.weight(.medium)).foregroundColor(.white)
                        Text("Download speed").font(.caption2).foregroundColor(.crowDim)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(store.total > 0 ? "\(crowBytes(store.received)) / \(crowBytes(store.total))" : crowBytes(store.received))
                            .font(.subheadline.weight(.medium)).foregroundColor(.crowText)
                        if let eta = store.eta {
                            Text(remaining(eta)).font(.caption2).foregroundColor(.crowDim)
                        }
                    }
                }
                Button("Cancel") { store.cancelDownload() }
                    .buttonStyle(CrowButton(kind: .plain, compact: true))
                    .frame(maxWidth: .infinity)
            } else {
                Text("LiveContainer is signing and installing the app.").font(.footnote).foregroundColor(.crowDim)
            }
        }
    }
}

struct CrowSettingsView: View {
    @ObservedObject var store: CrowStore
    @AppStorage(CrowDefaults.manifestKey) private var manifestURL = CrowDefaults.manifestURL
    @Environment(\.presentationMode) private var presentationMode

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    CrowSectionHeader(title: "Manifest URL").padding(.top, 8)
                    TextField("https://…/apps.json", text: $manifestURL)
                        .font(.system(size: 15))
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                        .foregroundColor(.crowText)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .background(RoundedRectangle(cornerRadius: crowRadius, style: .continuous).fill(Color.crowTrack))
                    HStack(spacing: 16) {
                        Button("Reload") { Task { await store.refresh() } }
                            .buttonStyle(CrowButton(kind: .install, compact: true))
                        Button("Use default") { manifestURL = CrowDefaults.manifestURL }
                            .font(.system(size: 15))
                            .foregroundColor(.crowBlue)
                            .frame(minHeight: 44)
                        Spacer()
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: "checkmark.circle").foregroundColor(.crowGreen)
                            Text("Loaded \(store.apps.count) app(s) from \(store.source).")
                        }
                        if let error = store.lastError {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Image(systemName: "xmark.circle")
                                Text(error)
                            }
                            .foregroundColor(.orange)
                        }
                    }
                    .font(.caption)
                    .foregroundColor(.crowDim)

                    Text("Crow is a fork of LiveContainer (AGPL-3.0). The Apps, Sources, Tweaks and Settings tabs are LiveContainer's own.")
                        .font(.caption)
                        .foregroundColor(.crowDim)
                        .padding(.top, 28)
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
