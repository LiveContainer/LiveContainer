import SwiftUI

// MARK: mod set hook

/// What a profile needs from the mods feature. The integrator replaces `CrowProfiles.mods` with a type
/// forwarding to CrowMods.enabledSet(in:) / CrowMods.setEnabledSet(_:in:). A mod is its base filename without ".disabled".
protocol CrowModSetApplying {
    func enabledSet(in container: URL) -> Set<String>
    func setEnabledSet(_ names: Set<String>, in container: URL)
}

extension CrowModSetApplying {
    func enabledSet(in container: URL) -> Set<String> { [] }
    func setEnabledSet(_ names: Set<String>, in container: URL) {}
}

struct CrowNoModSet: CrowModSetApplying {}

// MARK: persistence

struct CrowProfile: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    /// LC container folder name; empty until the container exists.
    var container: String
    /// Enabled mod names saved when this profile was last left; nil = never saved, leave mods alone.
    var mods: [String]?
}

struct CrowProfileSet: Codable {
    var active: String
    var profiles: [CrowProfile]
}

enum CrowProfiles {
    static let key = "crow.profiles"
    static var mods: CrowModSetApplying = CrowRealModSet()

    private static func loadAll() -> [String: CrowProfileSet] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let all = try? JSONDecoder().decode([String: CrowProfileSet].self, from: data) else { return [:] }
        return all
    }

    /// Saved set for an app, or a fresh one with a "Default" profile on the app's current container.
    static func load(bundleID: String, currentContainer: String?) -> CrowProfileSet {
        if let set = loadAll()[bundleID], !set.profiles.isEmpty { return set }
        let first = CrowProfile(id: UUID().uuidString, name: "Default", container: currentContainer ?? "", mods: nil)
        return CrowProfileSet(active: first.id, profiles: [first])
    }

    static func save(_ set: CrowProfileSet, bundleID: String) {
        var all = loadAll()
        all[bundleID] = set
        if let data = try? JSONEncoder().encode(all) { UserDefaults.standard.set(data, forKey: key) }
    }
}

// MARK: card

struct CrowProfilesCard: View {
    @ObservedObject var model: LCAppModel
    @EnvironmentObject private var sharedModel: SharedModel
    @State private var ps: CrowProfileSet
    @State private var errorText: String?
    @State private var pending: CrowProfile?
    @StateObject private var nameInput = InputHelper()
    @StateObject private var deleteAlert = YesNoHelper()
    @StateObject private var deleteDataAlert = YesNoHelper()

    private let bundleID: String

    init(model: LCAppModel) {
        self.model = model
        let id = model.appInfo.bundleIdentifier() ?? model.appInfo.relativeBundlePath ?? ""
        bundleID = id
        _ps = State(initialValue: CrowProfiles.load(bundleID: id, currentContainer: model.uiSelectedContainer?.folderName))
    }

    private var active: CrowProfile? { ps.profiles.first { $0.id == ps.active } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            CrowEyebrow("Profiles")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(ps.profiles) { profile in chip(profile) }
                    addMenu
                }
                .padding(.horizontal, 16)
            }
            .padding(.horizontal, -16)
            Text("Each profile keeps its own saves, settings and enabled mods.")
                .font(.crowBody(13, relativeTo: .footnote)).foregroundColor(.crowDim)
        }
        .crowCard()
        .onAppear { syncWithContainer() }
        .textFieldAlert(
            isPresented: $nameInput.show,
            title: "Profile name",
            text: $nameInput.initVal,
            placeholder: "",
            action: { newText in nameInput.close(result: newText ?? "") },
            actionCancel: { _ in nameInput.close(result: "") }
        )
        .alert("Delete profile?", isPresented: $deleteAlert.show) {
            Button("Delete", role: .destructive) { deleteAlert.close(result: true) }
            Button("Cancel", role: .cancel) { deleteAlert.close(result: false) }
        } message: {
            Text("\"\(pending?.name ?? "")\" will be removed from this list.")
        }
        .background(
            Color.clear.alert("Delete its data too?", isPresented: $deleteDataAlert.show) {
                Button("Delete data", role: .destructive) { deleteDataAlert.close(result: true) }
                Button("Keep data", role: .cancel) { deleteDataAlert.close(result: false) }
            } message: {
                Text("This permanently erases the saves and settings in this profile's container. It cannot be undone.")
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

    // MARK: views

    private func chip(_ profile: CrowProfile) -> some View {
        let on = profile.id == ps.active
        return Button { switchTo(profile.id) } label: {
            Text(profile.name)
                .font(.crowBody(15, weight: on ? .semibold : .regular, relativeTo: .subheadline))
                .foregroundColor(on ? .crowTealText : .crowText)
                .lineLimit(1)
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .background(Capsule().fill(on ? Color.crowTeal.opacity(0.18) : Color.crowSurface2))
                .overlay(Capsule().strokeBorder(on ? Color.crowTeal.opacity(0.55) : Color.crowLine, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Profile \(profile.name)")
        .accessibilityAddTraits(on ? .isSelected : [])
        .contextMenu {
            Button { Task { await rename(profile) } } label: { Label("Rename", systemImage: "pencil") }
            Button { Task { await create(from: profile) } } label: { Label("Duplicate", systemImage: "plus.square.on.square") }
            if ps.profiles.count > 1 {
                Button(role: .destructive) { Task { await delete(profile) } } label: { Label("Delete", systemImage: "trash") }
            }
        }
    }

    private var addMenu: some View {
        Menu {
            Button { Task { await create(from: nil, cloneMods: false) } } label: { Label("New empty profile", systemImage: "plus") }
            Button { Task { await create(from: nil, cloneMods: true) } } label: { Label("New from current mods", systemImage: "square.on.square") }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 16, weight: .semibold)).foregroundColor(.crowTealText)
                .frame(width: 44, height: 44)
                .background(Capsule().fill(Color.crowSurface2))
                .overlay(Capsule().strokeBorder(Color.crowLine, lineWidth: 1))
        }
        .accessibilityLabel("Add profile")
    }

    // MARK: logic

    private func persist() { CrowProfiles.save(ps, bundleID: bundleID) }

    private func container(_ folder: String) -> LCContainer? {
        folder.isEmpty ? nil : model.uiContainers.first { $0.folderName == folder }
    }

    /// If the container was changed outside Crow (LC settings), follow it when a profile owns it.
    private func syncWithContainer() {
        guard let folder = model.uiSelectedContainer?.folderName else { return }
        if let owner = ps.profiles.first(where: { $0.container == folder }) {
            if owner.id != ps.active { ps.active = owner.id }
        } else if let i = ps.profiles.firstIndex(where: { $0.id == ps.active && $0.container.isEmpty }) {
            ps.profiles[i].container = folder
        }
        persist()
    }

    private func currentMods() -> [String]? {
        guard let c = active.flatMap({ container($0.container) }) else { return nil }
        return CrowProfiles.mods.enabledSet(in: c.containerURL).sorted()
    }

    /// Existing container of the profile, or a new one when it has none (or it was removed in LC settings).
    private func resolveContainer(_ index: Int) throws -> LCContainer {
        if let c = container(ps.profiles[index].container) { return c }
        let c = try makeContainer(named: ps.profiles[index].name)
        ps.profiles[index].container = c.folderName
        return c
    }

    /// Same steps as LCAppSettingsView.createFolder.
    private func makeContainer(named displayName: String) throws -> LCContainer {
        guard let appID = model.appInfo.bundleIdentifier() else { throw CocoaError(.fileNoSuchFile) }
        var free = Set(0..<SharedModel.keychainAccessGroupCount)
        for c in model.uiContainers { free.remove(c.keychainGroupId) }
        guard let group = free.randomElement() else { throw "lc.container.notEnoughKeychainGroup".loc }
        let folder = UUID().uuidString
        let base = model.uiIsShared ? LCPath.lcGroupDataPath : LCPath.dataPath
        try FileManager.default.createDirectory(at: base.appendingPathComponent(folder), withIntermediateDirectories: false)
        sharedModel.appDataFolderNames.append(folder)
        let c = LCContainer(folderName: folder, name: displayName, isShared: model.uiIsShared)
        model.uiContainers.append(c)
        if model.uiSelectedContainer == nil { model.uiSelectedContainer = c }
        if model.uiDefaultDataFolder == nil {
            model.uiDefaultDataFolder = folder
            model.appInfo.dataUUID = folder
        }
        model.appInfo.containers = model.uiContainers
        c.makeLCContainerInfoPlist(appIdentifier: appID, keychainGroupId: group)
        return c
    }

    private func switchTo(_ id: String) {
        guard id != ps.active, let target = ps.profiles.firstIndex(where: { $0.id == id }) else { return }
        do {
            if let cur = ps.profiles.firstIndex(where: { $0.id == ps.active }), let mods = currentMods() {
                ps.profiles[cur].mods = mods
            }
            let c = try resolveContainer(target)
            model.uiSelectedContainer = c
            model.uiDefaultDataFolder = c.folderName // launch without an explicit container uses dataUUID
            model.appInfo.dataUUID = c.folderName
            if let mods = ps.profiles[target].mods {
                CrowProfiles.mods.setEnabledSet(Set(mods), in: c.containerURL)
            }
            ps.active = id
            persist()
        } catch {
            errorText = error.localizedDescription
            persist()
        }
    }

    private func askName(_ initial: String) async -> String? {
        let name = (await nameInput.open(initVal: initial) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    /// New profile with its own container. `source` set = Duplicate (copies its mod set); otherwise optionally the current one.
    private func create(from source: CrowProfile?, cloneMods: Bool = true) async {
        guard let name = await askName(source.map { "\($0.name) copy" } ?? "") else { return }
        var mods: [String]? = []
        if let source {
            mods = source.id == ps.active ? currentMods() : source.mods
        } else if cloneMods {
            mods = currentMods()
        }
        do {
            let c = try makeContainer(named: name)
            let p = CrowProfile(id: UUID().uuidString, name: name, container: c.folderName, mods: mods)
            ps.profiles.append(p)
            persist()
            switchTo(p.id)
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func rename(_ profile: CrowProfile) async {
        guard let name = await askName(profile.name),
              let i = ps.profiles.firstIndex(where: { $0.id == profile.id }) else { return }
        ps.profiles[i].name = name
        persist()
        if let c = container(profile.container), let appID = model.appInfo.bundleIdentifier() {
            c.name = name
            c.makeLCContainerInfoPlist(appIdentifier: appID, keychainGroupId: c.keychainGroupId)
            model.appInfo.containers = model.uiContainers
        }
    }

    private func delete(_ profile: CrowProfile) async {
        guard ps.profiles.count > 1 else { return }
        pending = profile
        guard await deleteAlert.open() == true else { return }
        let owned = container(profile.container)
        var wipe = false
        if owned != nil { wipe = await deleteDataAlert.open() == true }
        if let owned, wipe, let usingLC = LCSharedUtils.getContainerUsingLCScheme(withFolderName: owned.folderName) {
            errorText = "lc.container.inUseBy %@".localizeWithFormat(usingLC)
            return
        }
        if profile.id == ps.active, let other = ps.profiles.first(where: { $0.id != profile.id }) {
            switchTo(other.id)
            guard ps.active == other.id else { return } // switch failed, error is showing
        }
        ps.profiles.removeAll { $0.id == profile.id }
        persist()
        guard let owned, wipe else { return }
        do {
            try FileManager.default.removeItem(at: owned.containerURL)
            LCUtils.removeAppKeychain(dataUUID: owned.folderName)
            sharedModel.appDataFolderNames.removeAll { $0 == owned.folderName }
            model.uiContainers.removeAll { $0 === owned }
            model.appInfo.containers = model.uiContainers
        } catch {
            errorText = error.localizedDescription
        }
    }
}

/// Forwards profile mod-set changes to the Mods feature.
struct CrowRealModSet: CrowModSetApplying {
    func enabledSet(in container: URL) -> Set<String> { CrowMods.enabledSet(in: container) }
    func setEnabledSet(_ names: Set<String>, in container: URL) { CrowMods.setEnabledSet(names, in: container) }
}
