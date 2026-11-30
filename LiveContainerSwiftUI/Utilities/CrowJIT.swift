// Host side of Crow's built-in JIT. The work is done by the JITHelper app
// extension (StikJIT, MPL-2.0; see Settings > About for credits), because a
// process cannot attach a debugger to itself.
import Foundation
import SwiftUI
import UniformTypeIdentifiers

enum CrowJIT {
    static var pairingURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("StikJIT/pairingFile.plist")
    }

    static func importPairing(from src: URL) throws {
        let access = src.startAccessingSecurityScopedResource()
        defer { if access { src.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: src)
        guard (try? PropertyListSerialization.propertyList(from: data, format: nil)) != nil else {
            throw NSError(domain: "CrowJIT", code: 1, userInfo: [NSLocalizedDescriptionKey: "Not a valid pairing file."])
        }
        try FileManager.default.createDirectory(at: pairingURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: pairingURL, options: .atomic)
    }

    static var hasPairing: Bool { FileManager.default.fileExists(atPath: pairingURL.path) }

    /// get-task-allow is required for the helper to debug us.
    static var hasGetTaskAllow: Bool {
        guard let task = SecTaskCreateFromSelf(nil),
              let v = SecTaskCopyValueForEntitlement(task, "get-task-allow" as CFString, nil) else { return false }
        return (v.takeRetainedValue() as? Bool) ?? false
    }

    private static let queue = DispatchQueue(label: "crow.jit.host")

    /// Runs the helper op ("enable", "prepare", "reset") and returns the final message; true on success.
    static func run(op: String, script: String? = nil, onMessage: ((String) -> Void)?) async -> Bool {
        guard #available(iOS 17.4, *) else { onMessage?("Built-in JIT needs iOS 17.4 or later."); return false }
        if op != "reset" {
            guard hasPairing, let pairing = try? Data(contentsOf: pairingURL) else {
                onMessage?("No pairing file. Import one in Settings > JIT first."); return false
            }
            if op == "enable" && !hasGetTaskAllow {
                onMessage?("Crow was not signed with get-task-allow, so the helper cannot attach. Re-sign with a development certificate."); return false
            }
            return await send(op: op, script: script, pairing: pairing, onMessage: onMessage)
        }
        return await send(op: op, script: nil, pairing: nil, onMessage: onMessage)
    }

    private static func send(op: String, script: String?, pairing: Data?, onMessage: ((String) -> Void)?) async -> Bool {
        guard let group = LCSharedUtils.appGroupPath(), let id = Bundle.main.bundleIdentifier else {
            onMessage?("No app group available."); return false
        }
        let statusURL = group.appendingPathComponent("crow-jit-status.json")
        try? FileManager.default.removeItem(at: statusURL)

        let ext: NSExtension
        do { ext = try NSExtension(identifier: id + ".JITHelper") }
        catch { onMessage?("JIT helper missing (\(error)). Install Crow with all app extensions kept."); return false }

        var info: [String: Any] = ["op": op, "pid": Int(getpid()), "status": statusURL.path, "force": false]
        if let pairing { info["pairing"] = pairing }
        if let script, !script.isEmpty { info["script"] = script }
        let item = NSExtensionItem()
        item.userInfo = info
        await ext.beginRequest(withInputItems: [item])

        var last = ""
        for _ in 0..<240 { // ~2 min
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard let d = try? Data(contentsOf: statusURL),
                  let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let state = j["state"] as? String else { continue }
            let msg = j["message"] as? String ?? state
            if msg != last { last = msg; onMessage?(msg) }
            if state == "done" { return true }
            if state == "failed" { return false }
        }
        onMessage?("JIT helper timed out.")
        return false
    }
}

struct CrowJITSettings: View {
    @State private var importing = false
    @State private var status = CrowJIT.hasPairing ? "Pairing file imported." : "No pairing file yet."
    @State private var busy = false

    var body: some View {
        Group {
            Button("Import pairing file") { importing = true }
            Button("Prepare (mount developer disk image)") { go("prepare") }.disabled(busy)
            Button("Reset cached disk image") { go("reset") }.disabled(busy)
            Text(status).font(.footnote).foregroundStyle(.secondary)
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item]) { r in
            do { try CrowJIT.importPairing(from: try r.get()); status = "Pairing file imported." }
            catch { status = error.localizedDescription }
        }
    }

    private func go(_ op: String) {
        busy = true
        Task {
            _ = await CrowJIT.run(op: op, onMessage: { m in DispatchQueue.main.async { status = m } })
            busy = false
        }
    }
}
