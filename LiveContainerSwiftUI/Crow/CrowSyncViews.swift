import SwiftUI
import CrowSyncCore

private func syncDate(_ d: Date?) -> String {
    d.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "Unknown time"
}

private func syncDate(iso: String) -> String {
    let f = ISO8601DateFormatter()
    return syncDate(f.date(from: iso))
}

/// Full-screen cover while Crow syncs saves before Play and while LC launches the app (DESIGN_PASS finding 27).
struct CrowLaunchCover: View {
    /// LC's "Launching <name>…" text, nil while only syncing.
    let launching: String?
    let hide: () -> Void
    @ObservedObject private var sync = CrowSync.shared
    @ObservedObject private var store = CrowStore.shared

    var body: some View {
        let syncing = sync.play
        let app = syncing?.app ?? store.launching
        ZStack {
            CrowBackground()
            CrowMarkView(size: 28).foregroundColor(.crowTextSecondary.opacity(0.35))
                .frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 32)
            VStack(spacing: 16) {
                CrowIconView(url: app?.icon, name: app?.name ?? "", size: 72)
                    .shadow(color: .black.opacity(0.45), radius: 12, y: 6)
                if let s = syncing {
                    Text("Launching \(s.app.name)…").font(.crowDisplay(20, weight: .semibold, relativeTo: .headline)).foregroundColor(.crowTextPrimary)
                        .multilineTextAlignment(.center)
                    Text("Syncing saves…").font(.crowBody(15, relativeTo: .subheadline)).foregroundColor(.crowText)
                    CrowProgressLine(value: s.total > 0 && s.phase != .applying ? min(1, Double(s.done) / Double(s.total)) : nil, height: 6)
                        .frame(maxWidth: 240)
                    Text(detail(s)).font(.crowMono(12, relativeTo: .footnote)).foregroundColor(.crowDim).monospacedDigit()
                    VStack(spacing: 8) {
                        if s.canSkip {
                            Button("Play without syncing") { sync.playWithoutSyncing() }
                                .buttonStyle(CrowButton(kind: .install))
                                .disabled(s.phase == .applying)
                        }
                        Button("Cancel") { sync.cancelPlay() }
                            .font(.crowBody(17, weight: .semibold, relativeTo: .body))
                            .foregroundColor(.crowTealText)
                            .frame(minWidth: 120, minHeight: 44)
                            .contentShape(Rectangle())
                            .disabled(s.phase == .applying)
                    }
                    .frame(maxWidth: 280)
                    .padding(.top, 8)
                } else {
                    Text(launching ?? "Launching \(app?.name ?? "")…").font(.crowDisplay(20, weight: .semibold, relativeTo: .headline)).foregroundColor(.crowTextPrimary)
                        .multilineTextAlignment(.center)
                    ProgressView().tint(.crowTeal)
                    Button("Hide", action: hide)
                        .font(.crowBody(17, weight: .semibold, relativeTo: .body))
                        .foregroundColor(.crowTealText)
                        .frame(minWidth: 120, minHeight: 44)
                        .contentShape(Rectangle())
                        .padding(.top, 8)
                        .accessibilityHint("Hides this screen; the app keeps launching")
                }
            }
            .padding(.horizontal, 32)
        }
        .environment(\.colorScheme, .dark)
    }

    private func detail(_ s: CrowPlaySync) -> String {
        switch s.phase {
        case .checking: return "Checking \(s.app.name)…"
        case .applying: return "Putting the new save in place…"
        case .uploading, .downloading:
            let verb = s.phase == .uploading ? "Uploading" : "Downloading"
            return s.total > 0 ? "\(verb) · \(crowBytes(s.done)) of \(crowBytes(s.total))" : verb
        }
    }
}

/// Sync line on the app page: badge text, Sync now, Older versions; tapping a conflict opens the choice.
struct CrowSyncStatusCard: View {
    let app: CrowAppEntry
    /// Extra row inside the same card (the Detail page's Container row).
    var footer: AnyView? = nil
    @ObservedObject private var sync = CrowSync.shared
    @State private var showOlder = false

    var body: some View {
        let badge = sync.badge(app)
        if !sync.isOn(app) {
            VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "icloud.slash").foregroundColor(.crowDim).frame(width: 24).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Save sync").font(.footnote).foregroundColor(.crowDim)
                    Text("Off for this game").font(.subheadline.weight(.medium)).foregroundColor(.crowText)
                }
                Spacer(minLength: 8)
                Button("Turn on") { sync.setOn(app, true) }
                    .buttonStyle(CrowButton(kind: .install, compact: true))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            if let footer { CrowHairline().padding(.horizontal, 16); footer }
            }
            .crowCard(padding: 0)
        } else {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: badge.icon)
                    .foregroundColor(badge.color)
                    .frame(width: 24)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Save sync").font(.footnote).foregroundColor(.crowDim)
                    Text(badge.text).font(.subheadline.weight(.medium)).foregroundColor(badge == .conflict ? .crowWarning : .crowText)
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
                if badge == .syncing {
                    ProgressView().tint(.crowBlue).frame(minWidth: 44, minHeight: 44)
                } else {
                    Button("Sync now") { Task { await sync.syncApp(app, reason: .manual) } }
                        .buttonStyle(CrowButton(kind: .ghost, compact: true))
                        .disabled(sync.play != nil)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
            .onTapGesture {
                if let c = sync.conflicts.first(where: { $0.app.id == app.id }) { sync.shownConflict = c }
            }
            .accessibilityAddTraits(badge == .conflict ? .isButton : [])
            CrowHairline().padding(.horizontal, 16)
            Button { showOlder = true } label: {
                HStack {
                    Text("Older versions").foregroundColor(.crowText)
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundColor(.crowDim)
                }
                .font(.subheadline)
                .padding(.horizontal, 16)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if let footer { CrowHairline().padding(.horizontal, 16); footer }
        }
        .crowCard(padding: 0)
        .sheet(isPresented: $showOlder) {
            CrowOlderVersionsView(app: app).environment(\.colorScheme, .dark)
        }
        }
    }
}

/// CONFLICT: both sides side by side; nothing changes until the user picks.
struct CrowConflictSheet: View {
    let item: CrowPendingConflict
    @ObservedObject private var sync = CrowSync.shared
    @Environment(\.presentationMode) private var presentationMode
    @State private var working = false
    @State private var message: String?
    @State private var confirmDropPin = false
    @State private var pinChoice = ConflictChoice.keepThis

    private var c: Conflict { item.conflict }
    private var isWorld: Bool { item.game.split == .folders }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Choose which save to keep").font(.title3.bold()).foregroundColor(.crowTextPrimary)
                        Text(isWorld ? "\(item.app.name) · \(c.stream.folder)" : item.app.name)
                            .font(.subheadline).foregroundColor(.crowDim)
                        Text("Both devices changed it since the last sync. Nothing changes until you choose.")
                            .font(.footnote).foregroundColor(.crowDim).padding(.top, 4)
                    }
                    side(title: "This device", device: c.localDevice, time: syncDate(c.localModified), size: c.localSize, build: nil)
                    side(title: "Other device", device: c.remote.device.name, time: syncDate(iso: c.remote.createdAt),
                         size: c.remote.snapshot.size, build: c.remote.game?.build)
                    if let message {
                        Text(message).font(.footnote).foregroundColor(.crowWarning)
                    }
                    VStack(spacing: 8) {
                        Button("Keep this device") {
                            pinChoice = .keepThis
                            if c.remote.pinned.count >= SyncEngine.maxPins { confirmDropPin = true } else { choose(.keepThis) }
                        }
                        .buttonStyle(CrowButton(kind: .install))
                        Button("Keep other device") { choose(.keepOther) }
                            .buttonStyle(CrowButton(kind: .install))
                        if isWorld {
                            Button("Keep both") {
                                pinChoice = .keepBoth
                                if c.remote.pinned.count >= SyncEngine.maxPins { confirmDropPin = true } else { choose(.keepBoth) }
                            }
                                .buttonStyle(CrowButton(kind: .ghost))
                        }
                    }
                    .disabled(working)
                    Text(isWorld
                         ? "Keep this device uploads yours; the other one stays under Older versions. Keep other device downloads theirs; yours is kept as a local backup first. Keep both downloads theirs as a separate world."
                         : "Keep this device uploads yours; the other one stays under Older versions. Keep other device downloads theirs; yours is kept as a local backup first.")
                        .font(.footnote).foregroundColor(.crowDim)
                    if working {
                        HStack { Spacer(); ProgressView().tint(.crowBlue); Spacer() }
                    }
                }
                .padding(16)
            }
            .crowChrome()
            .navigationTitle("Save conflict")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Later") { presentationMode.wrappedValue.dismiss() }.disabled(working)
                }
            }
            .alert("Drop the oldest older version?", isPresented: $confirmDropPin) {
                Button("Continue", role: .destructive) { choose(pinChoice) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Crow keeps at most \(SyncEngine.maxPins) older versions. The oldest one will be deleted from your storage.")
            }
        }
        .navigationViewStyle(.stack)
        .tint(.crowBlue)
        .interactiveDismissDisabled(working)
    }

    private func side(title: String, device: String, time: String, size: Int64, build: String?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline).foregroundColor(.crowTextPrimary)
            row("Device", device)
            row("Changed", time)
            row("Size", crowBytes(size))
            if let build { row("Game build", build) }
        }
        .crowCard()
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundColor(.crowDim)
            Spacer()
            Text(value).fontWeight(.medium).foregroundColor(.crowText).lineLimit(1)
        }
        .font(.subheadline)
    }

    private func choose(_ choice: ConflictChoice) {
        working = true
        message = nil
        Task {
            let result = await sync.resolve(item, choice)
            working = false
            if let result {
                message = result
            } else {
                presentationMode.wrappedValue.dismiss()
            }
        }
    }
}

/// "Older versions": pinned revisions on the server, with Restore and Delete.
struct CrowOlderVersionsView: View {
    let app: CrowAppEntry
    @ObservedObject private var sync = CrowSync.shared
    @Environment(\.presentationMode) private var presentationMode
    @State private var versions: [CrowOlderVersion]?
    @State private var error: String?
    @State private var busy = false
    @State private var confirmDelete: CrowOlderVersion?

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Copies kept after a conflict. Restore puts one back on this device and uploads it as the newest version.")
                        .font(.footnote).foregroundColor(.crowDim)
                    if let error {
                        Text(error).font(.footnote).foregroundColor(.crowWarning)
                    }
                    if let versions {
                        if versions.isEmpty {
                            Text("No older versions.").font(.subheadline).foregroundColor(.crowDim).crowCard()
                        }
                        ForEach(versions) { v in
                            VStack(alignment: .leading, spacing: 8) {
                                if v.game.split == .folders {
                                    Text(v.stream.folder).font(.headline).foregroundColor(.crowTextPrimary)
                                }
                                Text("\(v.pin.device) · \(syncDate(iso: v.pin.createdAt)) · \(crowBytes(v.pin.size))")
                                    .font(.subheadline).foregroundColor(.crowText)
                                HStack(spacing: 8) {
                                    Button("Restore") { run { try await sync.restore(app, v) } }
                                        .buttonStyle(CrowButton(kind: .install))
                                    Button("Delete") { confirmDelete = v }
                                        .buttonStyle(CrowButton(kind: .ghost))
                                }
                                .disabled(busy)
                            }
                            .crowCard()
                        }
                    } else if error == nil {
                        HStack { Spacer(); ProgressView().tint(.crowBlue); Spacer() }.padding(.top, 24)
                    }
                }
                .padding(16)
            }
            .crowChrome()
            .navigationTitle("Older versions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { presentationMode.wrappedValue.dismiss() }
                }
            }
            .alert("Delete this version?", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
                Button("Delete", role: .destructive) {
                    if let v = confirmDelete { run { try await sync.unpin(v) } }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("It is removed from your storage and cannot be restored.")
            }
        }
        .navigationViewStyle(.stack)
        .tint(.crowBlue)
        .task { await load() }
    }

    private func load() async {
        do {
            versions = try await sync.olderVersions(app)
            error = nil
        } catch {
            self.error = (error as? SyncError)?.description ?? error.localizedDescription
        }
    }

    private func run(_ work: @escaping () async throws -> Void) {
        busy = true
        Task {
            do {
                try await work()
            } catch {
                self.error = (error as? SyncError)?.description ?? error.localizedDescription
            }
            await load()
            busy = false
        }
    }
}

/// Crow Settings > Save sync: storage, key (Keychain), device name, Test connection, per-game toggles, Sync now.
struct CrowSyncSettingsView: View {
    @ObservedObject private var sync = CrowSync.shared
    @ObservedObject private var store = CrowStore.shared
    @State private var endpoint = ""
    @State private var region = ""
    @State private var bucket = ""
    @State private var prefix = ""
    @State private var deviceName = ""
    @State private var keyId = ""
    @State private var secret = ""
    @State private var testing = false
    @State private var result: (ok: Bool, message: String)?
    @State private var loaded = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: sync.isEnabled ? "checkmark.circle.fill" : "pause.circle")
                        .foregroundColor(sync.isEnabled ? .crowGreenText : .crowDim)
                        .accessibilityHidden(true)
                    Text(sync.isEnabled ? "Sync is on." : "Sync is off. Enter your storage and tap Test connection.")
                }
                .font(.footnote)
                .foregroundColor(.crowDim)
                .padding(.horizontal, 4)

                CrowSectionHeader(title: "Storage")
                VStack(alignment: .leading, spacing: 12) {
                    field("Endpoint", "https://<account>.r2.cloudflarestorage.com", $endpoint, keyboard: .URL)
                    field("Region", "auto", $region)
                    field("Bucket", "crow-saves", $bucket)
                    field("Path prefix (optional)", "worc/", $prefix)
                }
                .crowCard()

                CrowSectionHeader(title: "Key").padding(.top, 12)
                VStack(alignment: .leading, spacing: 12) {
                    field("Access key ID", "", $keyId)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Secret access key").font(.footnote).foregroundColor(.crowDim)
                        SecureField("Stored in the Keychain", text: $secret)
                            .textContentType(.password)
                            .modifier(CrowFieldStyle())
                    }
                }
                .crowCard()

                CrowSectionHeader(title: "This device").padding(.top, 12)
                field("Device name", UIDevice.current.name, $deviceName)
                    .crowCard()
                Text("Shown in conflict dialogs on your other devices, so give each device its own name.")
                    .font(.footnote).foregroundColor(.crowDim).padding(.horizontal, 4)

                Button {
                    testing = true
                    result = nil
                    Task {
                        result = await sync.testConnection(endpoint: endpoint, region: region, bucket: bucket, prefix: prefix,
                                                           deviceName: deviceName, keyId: keyId, secret: secret)
                        testing = false
                    }
                } label: {
                    if testing { ProgressView().tint(.crowTextPrimary) } else { Text("Test connection") }
                }
                .buttonStyle(CrowButton(kind: .install))
                .disabled(testing)
                .padding(.top, 4)
                if let result {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: result.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundColor(result.ok ? .crowGreenText : .crowWarning)
                            .accessibilityHidden(true)
                        Text(result.message)
                    }
                    .font(.footnote).foregroundColor(.crowText).padding(.horizontal, 4)
                }

                let games = store.apps.filter { $0.saves != nil }
                if !games.isEmpty {
                    CrowSectionHeader(title: "Games", count: games.count).padding(.top, 12)
                    VStack(spacing: 0) {
                        ForEach(Array(games.enumerated()), id: \.element.id) { index, app in
                            gameRow(app)
                            if index < games.count - 1 { CrowHairline().padding(.horizontal, 16) }
                        }
                    }
                    .crowCard(padding: 0)
                    Button("Sync now") { Task { await sync.syncAll(.manual) } }
                        .buttonStyle(CrowButton(kind: .ghost))
                        .disabled(!sync.isEnabled)
                }
                if sync.isEnabled {
                    Button("Turn sync off") { sync.disable() }
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.crowWarning)
                        .frame(minHeight: 44)
                        .padding(.top, 4)
                }
                Text("Setup guide: docs/SYNC_SETUP.md in the Crow repository. Your key stays on this device.")
                    .font(.footnote).foregroundColor(.crowDim).padding(.horizontal, 4)
            }
            .padding(16)
        }
        .crowChrome()
        .navigationTitle("Save sync")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            guard !loaded else { return }
            loaded = true
            endpoint = sync.setting(CrowSyncKeys.endpoint)
            region = sync.setting(CrowSyncKeys.region)
            bucket = sync.setting(CrowSyncKeys.bucket)
            prefix = sync.setting(CrowSyncKeys.prefix)
            deviceName = sync.setting(CrowSyncKeys.deviceName)
            keyId = CrowKeychain.get(CrowKeychain.keyIdAccount) ?? ""
            secret = CrowKeychain.get(CrowKeychain.secretAccount) ?? ""
        }
    }

    private func gameRow(_ app: CrowAppEntry) -> some View {
        let installed = store.lcApp(app) != nil
        return HStack(spacing: 12) {
            CrowIconView(url: app.icon, name: app.name, size: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name).font(.subheadline.weight(.semibold)).foregroundColor(.crowTextPrimary).lineLimit(1)
                Text(installed ? sync.badge(app).text : "Not installed").font(.footnote).foregroundColor(.crowDim).lineLimit(1)
            }
            Spacer(minLength: 8)
            Toggle("", isOn: Binding(get: { sync.isOn(app) }, set: { sync.setOn(app, $0) }))
                .labelsHidden()
                .tint(.crowTeal)
                .accessibilityLabel("Sync \(app.name)")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(minHeight: 52)
    }

    private func field(_ label: String, _ placeholder: String, _ text: Binding<String>, keyboard: UIKeyboardType = .default) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.footnote).foregroundColor(.crowDim)
            TextField(placeholder, text: text)
                .keyboardType(keyboard)
                .modifier(CrowFieldStyle())
        }
    }
}

private struct CrowFieldStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.subheadline)
            .textInputAutocapitalization(.never)
            .disableAutocorrection(true)
            .foregroundColor(.crowText)
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(RoundedRectangle(cornerRadius: crowRadius, style: .continuous).fill(Color.crowTrack))
    }
}
