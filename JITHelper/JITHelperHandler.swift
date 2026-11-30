//
//  JITHelperHandler.swift
//  Crow
//
//  Runs StikJIT (https://github.com/StikDebug/StikJIT, MPL-2.0) in a separate process, because a
//  process cannot attach a debugger to itself. The host sends one request through the private
//  NSExtension API and reads progress from a JSON file in the shared app group.
//

import UIKit
import StikJIT

final class JITHelperHandler: UIViewController {
    // StikJIT's calls block, so they all run on this one serial queue.
    private static let queue = DispatchQueue(label: "crow.jit.helper", qos: .userInitiated)

    override func beginRequest(with context: NSExtensionContext) {
        guard let info = (context.inputItems.first as? NSExtensionItem)?.userInfo,
              let statusPath = info["status"] as? String else {
            context.completeRequest(returningItems: nil)
            return
        }
        Self.queue.async {
            let status = Status(path: statusPath)
            do {
                try Self.run(info, status)
                status.write("done", info["op"] as? String == "prepare" ? "Ready" : "JIT enabled")
            } catch {
                status.write("failed", error.localizedDescription)
            }
            context.completeRequest(returningItems: nil)
        }
    }

    private static func run(_ info: [AnyHashable: Any], _ status: Status) throws {
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        let paths = DDIPaths.default(in: library.appendingPathComponent("StikJIT"))
        let op = info["op"] as? String ?? "enable"

        if op == "reset" {
            try StikJIT.resetCachedDDI(at: paths)
            return
        }

        guard let pairing = info["pairing"] as? Data else {
            throw NSError(domain: "Crow", code: 1, userInfo: [NSLocalizedDescriptionKey: "No pairing file was sent to the helper."])
        }
        // Written for this call only, and removed straight after.
        let pairingURL = FileManager.default.temporaryDirectory.appendingPathComponent("pairing-\(UUID().uuidString).plist")
        try pairing.write(to: pairingURL, options: .atomic)
        defer { try? FileManager.default.removeItem(at: pairingURL) }

        func describe(_ stage: StikJIT.PreparationStage) -> String {
            switch stage {
            case .checkingReachability: return "Checking the device tunnel…"
            case .checkingDDI: return "Checking the Developer Disk Image…"
            case .downloadingDDI(let f, let s): return "Downloading Developer Disk Image \(Int(f * 100))% \(s)"
            case .mountingDDI(let f): return "Mounting Developer Disk Image \(Int(f * 100))%"
            case .verifyingDDI: return "Verifying…"
            case .ready: return "Device ready"
            }
        }

        if op == "prepare" {
            switch StikJIT.prepareDevice(pairingFile: pairingURL, paths: paths, progress: { status.write("running", describe($0)) }) {
            case .ready: return
            case .unreachable(let reason): throw NSError(domain: "Crow", code: 2, userInfo: [NSLocalizedDescriptionKey: "Unreachable: \(reason). Is LocalDevVPN connected?"])
            case .preparationFailed(let reason): throw NSError(domain: "Crow", code: 3, userInfo: [NSLocalizedDescriptionKey: "Not ready: \(reason)"])
            }
        }

        let script: StikJIT.Script
        if let b64 = info["script"] as? String, !b64.isEmpty { script = .customBase64(b64) } else { script = .universal }
        try StikJIT.enableJIT(
            targetPID: Int32(truncatingIfNeeded: info["pid"] as? Int ?? 0),
            pairingFile: pairingURL,
            ddiPaths: paths,
            script: script,
            forceScript: info["force"] as? Bool ?? false,
            preparationProgress: { status.write("running", describe($0)) },
            progress: { status.write("running", $0) }
        )
    }

    private struct Status {
        let path: String
        func write(_ state: String, _ message: String) {
            let json: [String: Any] = ["state": state, "message": message, "txm": StikJIT.isTXMPresent.map { $0 as Any } ?? NSNull()]
            guard let data = try? JSONSerialization.data(withJSONObject: json) else { return }
            try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
        }
    }
}
