import SwiftUI
import UniformTypeIdentifiers

struct CrowMod: Identifiable, Equatable {
    /// Base filename without the ".disabled" suffix; this is the mod's identity.
    let name: String
    let enabled: Bool
    let size: Int64
    var id: String { name }
}

/// Per-app mod support. A mod is a file in `<container>/Documents/mods`; disabled mods carry a ".disabled" suffix.
enum CrowMods {
    // assumption: Horizon-iOS keeps mods in Documents/mods of its container; change here if it turns out otherwise.
    static let folderPath = "Documents/mods"
    static let disabledSuffix = ".disabled"
    static let extensions: Set<String> = ["hmod", "hnmod", "zip", "jar"]

    /// Extend this check to support more apps.
    static func supportsMods(_ app: LCAppModel?, name: String) -> Bool {
        if name.lowercased().contains("horizon") || app?.bundleIdentifier.lowercased().contains("horizon") == true { return true }
        guard let c = app?.uiSelectedContainer else { return false }
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: folder(in: c.containerURL).path, isDirectory: &isDir) && isDir.boolValue
    }

    static func folder(in container: URL) -> URL { container.appendingPathComponent(folderPath, isDirectory: true) }

    private static func baseName(_ file: String) -> String {
        file.hasSuffix(disabledSuffix) ? String(file.dropLast(disabledSuffix.count)) : file
    }

    static func list(in container: URL) -> [CrowMod] {
        let dir = folder(in: container)
        let urls = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles])) ?? []
        return urls.compactMap { url -> CrowMod? in
            let file = url.lastPathComponent
            let base = baseName(file)
            guard extensions.contains((base as NSString).pathExtension.lowercased()) else { return nil }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return CrowMod(name: base, enabled: base == file, size: Int64(size))
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func enabledSet(in container: URL) -> Set<String> {
        Set(list(in: container).filter { $0.enabled }.map { $0.name })
    }

    /// Enables exactly the mods named in `enabledNames` and disables the rest.
    static func setEnabledSet(_ enabledNames: Set<String>, in container: URL) {
        for mod in list(in: container) where mod.enabled != enabledNames.contains(mod.name) {
            try? setEnabled(mod.name, enabledNames.contains(mod.name), in: container)
        }
    }

    static func setEnabled(_ name: String, _ on: Bool, in container: URL) throws {
        let dir = folder(in: container)
        let plain = dir.appendingPathComponent(name)
        let off = dir.appendingPathComponent(name + disabledSuffix)
        let fm = FileManager.default
        let (from, to) = on ? (off, plain) : (plain, off)
        guard fm.fileExists(atPath: from.path) else { return }
        if fm.fileExists(atPath: to.path) { try fm.removeItem(at: to) }
        try fm.moveItem(at: from, to: to)
    }

    static func delete(_ name: String, in container: URL) throws {
        let dir = folder(in: container)
        for file in [name, name + disabledSuffix] {
            let url = dir.appendingPathComponent(file)
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        }
    }

    static func add(_ source: URL, in container: URL) throws {
        let dir = folder(in: container)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let started = source.startAccessingSecurityScopedResource()
        defer { if started { source.stopAccessingSecurityScopedResource() } }
        let name = source.lastPathComponent
        // replaces a same-named mod, enabled or disabled
        try? delete(name, in: container)
        try FileManager.default.copyItem(at: source, to: dir.appendingPathComponent(name))
    }
}

@MainActor
final class CrowModsStore: ObservableObject {
    @Published var mods: [CrowMod] = []
    @Published var errorText: String?
    let container: URL?

    init(container: URL?) { self.container = container; reload() }

    func reload() { if let container { mods = CrowMods.list(in: container) } }

    private func run(_ work: (URL) throws -> Void) {
        guard let container else { errorText = "This app has no data container yet. Launch it once first."; return }
        do { try work(container) } catch { errorText = error.localizedDescription }
        reload()
    }

    func toggle(_ mod: CrowMod, _ on: Bool) { run { try CrowMods.setEnabled(mod.name, on, in: $0) } }
    func delete(_ mod: CrowMod) { run { try CrowMods.delete(mod.name, in: $0) } }
    func add(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error): errorText = error.localizedDescription
        case .success(let urls): run { c in for url in urls { try CrowMods.add(url, in: c) } }
        }
    }
}

struct CrowModsView: View {
    let appName: String
    @StateObject private var store: CrowModsStore
    @Environment(\.presentationMode) private var presentationMode
    @State private var importing = false
    @State private var pendingDelete: CrowMod?

    init(appName: String, container: URL?) {
        self.appName = appName
        _store = StateObject(wrappedValue: CrowModsStore(container: container))
    }

    private var importTypes: [UTType] {
        CrowMods.extensions.compactMap { UTType(filenameExtension: $0) } + [.data]
    }

    var body: some View {
        NavigationView {
            Group {
                if store.mods.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "puzzlepiece.extension").font(.largeTitle).foregroundColor(.crowDim)
                        Text("No mods yet").font(.crowBody(17, weight: .semibold, relativeTo: .headline)).foregroundColor(.crowTextPrimary)
                        Text("Add .hmod, .hnmod, .zip or .jar files from the Files app.")
                            .font(.crowBody(15, relativeTo: .subheadline)).foregroundColor(.crowDim).multilineTextAlignment(.center)
                    }
                    .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(store.mods) { mod in
                            Toggle(isOn: Binding(get: { mod.enabled }, set: { store.toggle(mod, $0) })) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(mod.name).font(.crowBody(15, weight: .semibold, relativeTo: .subheadline))
                                        .foregroundColor(.crowTextPrimary).lineLimit(2)
                                    Text(ByteCountFormatter.string(fromByteCount: mod.size, countStyle: .file))
                                        .font(.footnote).foregroundColor(.crowDim)
                                }
                            }
                            .tint(.crowTeal)
                            .accessibilityLabel("\(mod.name), \(ByteCountFormatter.string(fromByteCount: mod.size, countStyle: .file))")
                            .accessibilityValue(mod.enabled ? "On" : "Off")
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) { pendingDelete = mod } label: { Label("Delete", systemImage: "trash") }
                            }
                            .listRowBackground(Color.crowCard)
                        }
                    }
                }
            }
            .crowChrome()
            .navigationTitle("\(appName) mods")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Done") { presentationMode.wrappedValue.dismiss() }.accessibilityLabel("Close mods")
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { importing = true } label: { Image(systemName: "plus") }.accessibilityLabel("Add mod from Files")
                }
            }
        }
        .navigationViewStyle(.stack)
        .fileImporter(isPresented: $importing, allowedContentTypes: importTypes, allowsMultipleSelection: true) { store.add($0) }
        .alert("Delete mod?", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })) {
            Button("Delete", role: .destructive) { if let m = pendingDelete { store.delete(m) }; pendingDelete = nil }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        } message: { Text(pendingDelete?.name ?? "") }
        .alert("Mods", isPresented: Binding(get: { store.errorText != nil }, set: { if !$0 { store.errorText = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(store.errorText ?? "") }
    }
}
