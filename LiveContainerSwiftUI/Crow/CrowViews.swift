import SwiftUI

/// Status chip for an app, including live download progress.
@MainActor
private func crowStatusPill(_ app: CrowAppEntry, _ store: CrowStore) -> CrowPill {
    let status = store.status(app)
    if store.active?.id == app.id {
        if store.installing { return CrowPill(text: "Installing", color: .crowBlue) }
        let verb = status == .notInstalled ? "Downloading" : "Updating"
        return CrowPill(text: "\(verb) \(Int(store.fraction * 100))%", color: .crowBlue)
    }
    switch status {
    case .update: return CrowPill(text: "Update", color: .crowBlue)
    case .installed: return CrowPill(text: "Installed", color: .crowGreen)
    case .notInstalled: return CrowPill(text: "Not installed", color: .crowDim)
    }
}

/// Crow's Library tab: Updates / Installed / Available from the manifest.
struct CrowLibraryView: View {
    @ObservedObject private var store = CrowStore.shared
    // observed so status refreshes when LC's app list changes
    @EnvironmentObject private var sharedModel: SharedModel
    @State private var showSettings = false
    @State private var showDownloads = false

    var body: some View {
        NavigationView {
            List {
                header.crowRow(.crowTop)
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
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) { Text("") }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { showSettings = true } label: { Image(systemName: "gearshape") }
                        .accessibilityLabel("Crow Settings")
                }
            }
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
        VStack(alignment: .leading, spacing: 4) {
            Text("Library").font(.title.weight(.semibold)).foregroundColor(.white)
            Text(store.apps.count == 1 ? "1 app in your library" : "\(store.apps.count) apps in your library")
                .font(.subheadline)
                .foregroundColor(.crowDim)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 4)
        .padding(.bottom, 16)
    }

    @ViewBuilder
    private func section(_ title: String, _ status: CrowAppStatus) -> some View {
        let apps = store.apps.filter { store.status($0) == status }
        if !apps.isEmpty {
            CrowCaps(text: "\(title) - \(apps.count)")
                .padding(.top, 20)
                .padding(.bottom, 4)
                .crowRow()
            ForEach(apps) { app in
                CrowAppRow(app: app, store: store)
                    // hidden link: whole row opens the page, no chevron, row button still taps on its own
                    .background(NavigationLink(destination: CrowAppPage(app: app, store: store)) { EmptyView() }.opacity(0))
                    .crowRow()
            }
        }
    }
}

private struct CrowAppRow: View {
    let app: CrowAppEntry
    @ObservedObject var store: CrowStore
    @EnvironmentObject private var downloadHelper: DownloadHelper

    private var secondary: String {
        [app.version, app.size.map(crowBytes)].compactMap { $0 }.joined(separator: " - ")
    }

    var body: some View {
        HStack(spacing: 12) {
            CrowIconView(url: app.icon, size: 60)
            VStack(alignment: .leading, spacing: 3) {
                Text(app.name).font(.subheadline.weight(.semibold)).foregroundColor(.white).lineLimit(1)
                Text(secondary).font(.footnote).foregroundColor(.crowDim).lineLimit(1)
                crowStatusPill(app, store).padding(.top, 2)
            }
            Spacer(minLength: 8)
            if store.active?.id != app.id {
                switch store.status(app) {
                case .update:
                    Button("Update") {
                        Task { await store.install(app, replace: true, lcDownloader: downloadHelper) }
                    }
                    .buttonStyle(CrowButton(kind: .install, compact: true))
                    .disabled(store.active != nil || downloadHelper.isDownloading)
                case .installed:
                    Button("Play") { store.play(app) }
                        .buttonStyle(CrowButton(kind: .play, compact: true))
                case .notInstalled:
                    EmptyView()
                }
            }
        }
        .padding(.vertical, 8)
        .frame(minHeight: 72)
        .overlay(CrowHairline(), alignment: .bottom)
    }
}

struct CrowAppPage: View {
    let app: CrowAppEntry
    @ObservedObject var store: CrowStore
    @EnvironmentObject private var sharedModel: SharedModel
    @EnvironmentObject private var downloadHelper: DownloadHelper

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Color.crowPanel
                    .aspectRatio(460.0 / 215.0, contentMode: .fit)
                    .overlay(Group {
                        if let hero = app.hero {
                            AsyncImage(url: hero) { image in
                                image.resizable().scaledToFill()
                            } placeholder: {
                                CrowHeroPlaceholder(app: app)
                            }
                        } else {
                            CrowHeroPlaceholder(app: app)
                        }
                    })
                    .overlay(LinearGradient(colors: [.clear, .crowBG],
                                            startPoint: UnitPoint(x: 0.5, y: 0.75), endPoint: .bottom))
                    .clipped()

                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(app.name).font(.title2.bold()).foregroundColor(.white)
                        if let developer = app.developer {
                            Text(developer).font(.subheadline).foregroundColor(.crowBlue)
                        }
                    }

                    HStack(spacing: 8) {
                        actions
                        crowStatusPill(app, store)
                    }

                    VStack(spacing: 0) {
                        CrowHairline()
                        info("Version", "\(app.version) (build \(app.build))")
                        if store.lcApp(app) != nil {
                            info("Installed", store.installedBuild(app).map { "build \($0)" } ?? "unknown build")
                        }
                        if let size = app.size {
                            info("Size", crowBytes(size))
                        }
                    }

                    Text(app.description).foregroundColor(.crowText)

                    if let changelog = app.changelog {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                CrowCaps(text: "What's new")
                                Spacer()
                                Text(app.version).font(.caption).foregroundColor(.crowDim)
                            }
                            Text(changelog).foregroundColor(.crowText)
                        }
                    }

                    if let shots = app.screenshots, !shots.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            CrowCaps(text: "Screenshots")
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(shots, id: \.self) { url in
                                        AsyncImage(url: url) { image in
                                            image.resizable().scaledToFit()
                                        } placeholder: {
                                            Color.crowPanel.frame(width: 300)
                                        }
                                        .frame(height: 200)
                                        .clipShape(RoundedRectangle(cornerRadius: crowRadius, style: .continuous))
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(16)
            }
            .padding(.bottom, 24)
        }
        .crowChrome()
        .navigationTitle(app.name)
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private var actions: some View {
        if store.active?.id == app.id {
            let verb = store.status(app) == .notInstalled ? "Downloading" : "Updating"
            Button {} label: {
                Text(store.installing ? "Installing…" : "\(verb)… \(Int(store.fraction * 100))%")
            }
            .buttonStyle(CrowButton(kind: .plain))
            .disabled(true)
        } else {
            let busy = store.active != nil || downloadHelper.isDownloading
            switch store.status(app) {
            case .notInstalled:
                Button { install(replace: false) } label: { Label("Install", systemImage: "arrow.down.circle.fill") }
                    .buttonStyle(CrowButton(kind: .install))
                    .disabled(busy)
            case .update:
                Button { install(replace: true) } label: { Label("Update", systemImage: "arrow.triangle.2.circlepath") }
                    .buttonStyle(CrowButton(kind: .install))
                    .disabled(busy)
                // the installed (older) build stays playable
                Button { store.play(app) } label: { Image(systemName: "play.fill") }
                    .buttonStyle(CrowButton(kind: .play))
                    .frame(width: 56)
                    .accessibilityLabel("Play")
            case .installed:
                Button { store.play(app) } label: { Label("Play", systemImage: "play.fill") }
                    .buttonStyle(CrowButton(kind: .play))
            }
        }
    }

    private func install(replace: Bool) {
        Task { await store.install(app, replace: replace, lcDownloader: downloadHelper) }
    }

    private func info(_ label: String, _ value: String) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(label).foregroundColor(.crowDim)
                Spacer()
                Text(value).foregroundColor(.crowText)
            }
            .font(.subheadline)
            .padding(.vertical, 10)
            CrowHairline()
        }
    }
}

/// Steam-style strip above the tab bar while Crow downloads or installs an app.
struct CrowDownloadBar: View {
    @ObservedObject var store: CrowStore
    let open: () -> Void

    var body: some View {
        if let app = store.active {
            VStack(spacing: 0) {
                CrowHairline()
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Color.crowTop
                        Color.crowBlue.frame(width: geo.size.width * (store.installing ? 1 : store.fraction))
                    }
                }
                .frame(height: 3)
                HStack(spacing: 4) {
                    Button(action: open) {
                        HStack(spacing: 10) {
                            CrowIconView(url: app.icon, size: 36)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 4) {
                                    Text(app.name).font(.footnote.weight(.semibold)).foregroundColor(.white).lineLimit(1)
                                    Image(systemName: "chevron.right").font(.caption2).foregroundColor(.crowDim)
                                }
                                Text(store.statusLine).font(.caption).foregroundColor(.crowDim).lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            if !store.installing {
                                Text("\(Int(store.fraction * 100))%").font(.footnote.monospacedDigit()).foregroundColor(.crowText)
                            }
                        }
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Shows downloads")
                    if !store.installing {
                        Button { store.cancelDownload() } label: {
                            Image(systemName: "xmark").frame(width: 44, height: 44)
                        }
                        .foregroundColor(.crowText)
                        .accessibilityLabel("Cancel download")
                    }
                }
                .padding(.leading, 12)
                .padding(.trailing, 4)
                .frame(minHeight: 52)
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

    var body: some View {
        List {
            CrowCaps(text: "Downloading").padding(.top, 16).padding(.bottom, 8).crowRow()
            if let app = store.active {
                activeItem(app).crowRow()
            } else {
                Text("Nothing is downloading.").font(.subheadline).foregroundColor(.crowDim).padding(.vertical, 8).crowRow()
            }
            CrowHairline().padding(.top, 8).crowRow()

            CrowCaps(text: "Recently completed").padding(.top, 20).padding(.bottom, 4).crowRow()
            if store.history.isEmpty {
                Text("Finished installs show up here.").font(.subheadline).foregroundColor(.crowDim).padding(.vertical, 8).crowRow()
            }
            ForEach(store.history) { record in
                HStack(spacing: 12) {
                    CrowIconView(url: record.icon, size: 60)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(record.name).font(.subheadline.weight(.semibold)).foregroundColor(.white).lineLimit(1)
                        Text(subtitle(record))
                            .font(.footnote).foregroundColor(.crowDim).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "checkmark").foregroundColor(.crowDim).accessibilityLabel("Completed")
                }
                .padding(.vertical, 8)
                .frame(minHeight: 72)
                .overlay(CrowHairline(), alignment: .bottom)
                .crowRow()
            }
        }
        .listStyle(.plain)
        .crowChrome()
        .navigationTitle("Downloads")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func subtitle(_ record: CrowDownloadRecord) -> String {
        var parts = [record.version]
        if let size = record.size { parts.append(crowBytes(size)) }
        parts.append(RelativeDateTimeFormatter().localizedString(for: record.date, relativeTo: Date()))
        return parts.joined(separator: " - ")
    }

    private func activeItem(_ app: CrowAppEntry) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                CrowIconView(url: app.icon, size: 60)
                VStack(alignment: .leading, spacing: 3) {
                    Text(app.name).font(.subheadline.weight(.semibold)).foregroundColor(.white)
                    Text("Version \(app.version)").font(.footnote).foregroundColor(.crowDim)
                }
            }
            HStack {
                Text(store.installing ? "Installing" : "Downloading").foregroundColor(.crowText)
                Spacer()
                if !store.installing {
                    Text("\(Int(store.fraction * 100))%").font(.subheadline.weight(.semibold).monospacedDigit()).foregroundColor(.white)
                }
            }
            .font(.subheadline)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Color.crowTop
                    Color.crowBlue.frame(width: geo.size.width * (store.installing ? 1 : store.fraction))
                }
            }
            .frame(height: 6)
            if !store.installing {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(store.speed > 0 ? "\(crowBytes(Int64(store.speed)))/s" : "-")
                            .font(.title3.weight(.semibold)).foregroundColor(.white)
                        CrowCaps(text: "Network")
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(store.total > 0 ? "\(crowBytes(store.received)) / \(crowBytes(store.total))" : crowBytes(store.received))
                            .font(.subheadline).foregroundColor(.crowText)
                        if let eta = store.eta {
                            CrowCaps(text: remaining(eta))
                        }
                    }
                }
                Button("Cancel") { store.cancelDownload() }
                    .buttonStyle(CrowButton(kind: .plain))
                    .frame(maxWidth: 160)
            } else {
                Text("LiveContainer is installing the app.").font(.footnote).foregroundColor(.crowDim)
            }
        }
        .padding(.vertical, 8)
    }
}

struct CrowSettingsView: View {
    @ObservedObject var store: CrowStore
    @AppStorage(CrowDefaults.manifestKey) private var manifestURL = CrowDefaults.manifestURL
    @Environment(\.presentationMode) private var presentationMode

    var body: some View {
        NavigationView {
            Form {
                Section {
                    TextField("https://…/apps.json", text: $manifestURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                        .foregroundColor(.crowText)
                    Button("Reload") { Task { await store.refresh() } }
                    Button("Use default URL") { manifestURL = CrowDefaults.manifestURL }
                } header: {
                    CrowCaps(text: "Manifest URL")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Loaded \(store.apps.count) app(s) from \(store.source).")
                        if let error = store.lastError {
                            Text(error).foregroundColor(.orange)
                        }
                    }
                    .foregroundColor(.crowDim)
                }
                .listRowBackground(Color.crowPanel)
                .listRowSeparatorTint(.crowLine)

                Section {
                    Text("Crow is a fork of LiveContainer (AGPL-3.0). The Apps, Sources, Tweaks and Settings tabs are LiveContainer's own.")
                        .font(.footnote)
                        .foregroundColor(.crowDim)
                } header: {
                    CrowCaps(text: "About")
                }
                .listRowBackground(Color.crowPanel)
            }
            .crowChrome()
            .navigationTitle("Crow Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") { presentationMode.wrappedValue.dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
        .tint(.crowBlue)
    }
}
