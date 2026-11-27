import SwiftUI

/// Crow's Library tab: Updates / Installed / Available from the manifest.
struct CrowLibraryView: View {
    @ObservedObject private var store = CrowStore.shared
    // observed so status refreshes when LC's app list changes
    @EnvironmentObject private var sharedModel: SharedModel
    @State private var showSettings = false

    var body: some View {
        NavigationView {
            List {
                section("Updates", .update)
                section("Installed", .installed)
                section("Available", .notInstalled)
            }
            .listStyle(.insetGrouped)
            .overlay(Group {
                if store.apps.isEmpty {
                    Text(store.lastError ?? "Loading…").foregroundColor(.crowDim).padding()
                }
            })
            .refreshable { await store.refresh() }
            .navigationTitle("Library")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { showSettings = true } label: { Image(systemName: "gearshape") }
                }
            }
            .crowChrome()
        }
        .navigationViewStyle(.stack)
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

    @ViewBuilder
    private func section(_ title: String, _ status: CrowAppStatus) -> some View {
        let apps = store.apps.filter { store.status($0) == status }
        if !apps.isEmpty {
            Section(header: Text(title)) {
                ForEach(apps) { app in
                    NavigationLink(destination: CrowAppPage(app: app, store: store)) {
                        CrowAppRow(app: app, status: status)
                    }
                    .listRowBackground(Color.crowPanel)
                }
            }
        }
    }
}

private struct CrowAppRow: View {
    let app: CrowAppEntry
    let status: CrowAppStatus

    var body: some View {
        HStack(spacing: 12) {
            CrowIconView(url: app.icon, size: 52)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name).font(.headline).foregroundColor(.white)
                Text(app.summary).font(.subheadline).foregroundColor(.crowDim).lineLimit(2)
            }
            Spacer(minLength: 0)
            switch status {
            case .update:
                Text("UPDATE").font(.caption.bold()).foregroundColor(.crowBlue)
            case .installed:
                Image(systemName: "checkmark.circle.fill").foregroundColor(.crowGreen)
            case .notInstalled:
                EmptyView()
            }
        }
        .padding(.vertical, 4)
    }
}

struct CrowAppPage: View {
    let app: CrowAppEntry
    @ObservedObject var store: CrowStore
    @EnvironmentObject private var sharedModel: SharedModel
    @EnvironmentObject private var downloadHelper: DownloadHelper

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Color.crowPanel
                    .aspectRatio(460.0 / 215.0, contentMode: .fit)
                    .overlay(
                        AsyncImage(url: app.hero) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            CrowIconView(url: app.icon, size: 96)
                        }
                    )
                    .clipped()

                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(app.name).font(.title.bold()).foregroundColor(.white)
                        if let developer = app.developer {
                            Text(developer).font(.subheadline).foregroundColor(.crowBlue)
                        }
                    }

                    actions

                    panel {
                        info("Version", "\(app.version) (build \(app.build))")
                        if store.lcApp(app) != nil {
                            info("Installed", store.installedBuild(app).map { "build \($0)" } ?? "unknown build")
                        }
                        if let size = app.size {
                            info("Size", ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                        }
                    }

                    Text(app.description).foregroundColor(.crowText)

                    if let changelog = app.changelog {
                        panel {
                            Text("WHAT'S NEW IN \(app.version)").font(.caption.bold()).foregroundColor(.crowDim)
                            Text(changelog).foregroundColor(.crowText)
                        }
                    }

                    if let shots = app.screenshots, !shots.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(shots, id: \.self) { url in
                                    AsyncImage(url: url) { image in
                                        image.resizable().scaledToFit()
                                    } placeholder: {
                                        Color.crowPanel.frame(width: 300)
                                    }
                                    .frame(height: 200)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal)
            }
            .padding(.bottom, 24)
        }
        .crowChrome()
        .navigationTitle(app.name)
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private var actions: some View {
        if store.busyID == app.id {
            VStack(spacing: 8) {
                ProgressView(value: Double(downloadHelper.downloadProgress), total: 1)
                HStack {
                    Text("Downloading \(Int(downloadHelper.downloadProgress * 100))%").foregroundColor(.crowText)
                    Spacer()
                    Button("Cancel", role: .destructive) { downloadHelper.cancel() }
                }
                .font(.subheadline)
            }
        } else {
            let busy = store.busyID != nil || downloadHelper.isDownloading
            let play = Button { store.play(app) } label: { Label("Play", systemImage: "play.fill") }
                .buttonStyle(CrowButton(kind: .play))
            switch store.status(app) {
            case .notInstalled:
                Button { install(replace: false) } label: { Label("Install", systemImage: "arrow.down.circle.fill") }
                    .buttonStyle(CrowButton(kind: .install))
                    .disabled(busy)
            case .update:
                HStack {
                    Button { install(replace: true) } label: { Label("Update", systemImage: "arrow.triangle.2.circlepath") }
                        .buttonStyle(CrowButton(kind: .install))
                        .disabled(busy)
                    play
                }
            case .installed:
                play
            }
        }
    }

    private func install(replace: Bool) {
        Task { await store.install(app, replace: replace, downloader: downloadHelper) }
    }

    private func panel<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            .background(Color.crowPanel)
            .clipShape(RoundedRectangle(cornerRadius: 4))
    }

    private func info(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundColor(.crowDim)
            Spacer()
            Text(value).foregroundColor(.crowText)
        }
        .font(.subheadline)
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
                    Button("Reload") { Task { await store.refresh() } }
                    Button("Use default URL") { manifestURL = CrowDefaults.manifestURL }
                } header: {
                    Text("Manifest URL")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Loaded \(store.apps.count) app(s) from \(store.source).")
                        if let error = store.lastError {
                            Text(error).foregroundColor(.orange)
                        }
                    }
                }
                .listRowBackground(Color.crowPanel)

                Section {
                    Text("Crow is a fork of LiveContainer (AGPL-3.0). The Apps, Sources, Tweaks and Settings tabs are LiveContainer's own.")
                        .font(.footnote)
                        .foregroundColor(.crowDim)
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
