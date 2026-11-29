import SwiftUI
import UniformTypeIdentifiers
import CrowSyncCore

/// Where the built-in emulator keeps ROMs (copied in by the user) and saves.
enum CrowEmuStorage {
    static var baseDir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Crow", isDirectory: true)
    }
    static var romsDir: URL { baseDir.appendingPathComponent("Roms", isDirectory: true) }
    static var savesDir: URL { baseDir.appendingPathComponent("Saves", isDirectory: true) }

    /// Every ROM saved in Roms/, by title.
    static func library() -> [CrowEmuGame] {
        let files = (try? FileManager.default.contentsOfDirectory(at: romsDir, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { CrowEmuGame(romURL: $0) }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    /// Removes a ROM and its saves.
    static func delete(_ game: CrowEmuGame) {
        for url in [game.romURL, game.batteryURL, game.stateURL] { try? FileManager.default.removeItem(at: url) }
    }

    /// Copies a picked file into Roms/, replacing a file of the same name.
    static func importROM(from picked: URL) throws -> CrowEmuGame {
        let name = picked.lastPathComponent
        guard CrowEmuSystem(fileName: name) != nil else {
            throw CrowEmuError.failed("Pick a .gba, .gb or .gbc file. Zipped ROMs are not supported yet.")
        }
        let scoped = picked.startAccessingSecurityScopedResource()
        defer { if scoped { picked.stopAccessingSecurityScopedResource() } }
        let size = (try? picked.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= 64 * 1024 * 1024 else { throw CrowEmuError.failed("This file is too big to be a GBA ROM.") }
        let fm = FileManager.default
        try fm.createDirectory(at: romsDir, withIntermediateDirectories: true)
        let dest = romsDir.appendingPathComponent(name)
        if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
        try fm.copyItem(at: picked, to: dest)
        guard let game = CrowEmuGame(romURL: dest) else { throw CrowEmuError.notARom }
        return game
    }
}

/// A ROM in Roms/ and the save files that go with it (named after the ROM file).
struct CrowEmuGame: Identifiable {
    let romURL: URL
    let system: CrowEmuSystem

    init?(romURL: URL) {
        guard let system = CrowEmuSystem(fileName: romURL.lastPathComponent) else { return nil }
        self.romURL = romURL
        self.system = system
    }

    var id: String { romURL.path }
    var title: String { romURL.deletingPathExtension().lastPathComponent }
    var batteryURL: URL { CrowEmuStorage.savesDir.appendingPathComponent(title + ".sav") }
    var stateURL: URL { CrowEmuStorage.savesDir.appendingPathComponent(title + ".state1") }
}

/// Adds the "Play GBA ROM…" flow: file picker, copy into Roms/, then the full-screen player.
/// Each presenter sits on its own background view so iOS 15 doesn't drop one of them.
struct CrowEmuLauncher: ViewModifier {
    @Binding var picking: Bool
    @Binding var game: CrowEmuGame?
    /// Called after a picked ROM is saved, so the library list refreshes.
    var onImported: () -> Void = {}
    @State private var errorText: String?

    func body(content: Content) -> some View {
        content
            .background(
                Color.clear.fileImporter(isPresented: $picking, allowedContentTypes: [.item]) { result in
                    switch result {
                    case .success(let url):
                        do { game = try CrowEmuStorage.importROM(from: url); onImported() } catch { errorText = error.localizedDescription }
                    case .failure(let error):
                        errorText = error.localizedDescription
                    }
                }
            )
            .background(
                Color.clear.fullScreenCover(item: $game) { game in
                    CrowEmuView(game: game).environment(\.colorScheme, .dark)
                }
            )
            .background(
                Color.clear.alert("Can't open this ROM", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
                    Button("OK") {}
                } message: {
                    Text(errorText ?? "")
                }
            )
    }
}
