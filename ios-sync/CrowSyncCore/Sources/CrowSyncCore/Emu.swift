import Foundation

// UI-free pieces of Crow's built-in emulator (LiveContainerSwiftUI/Crow/Emu), kept here so `swift test` covers them.

/// Pad buttons in mGBA's key-bit order (GBA_KEY_A = bit 0 ... GBA_KEY_L = bit 9; GB uses the first 8),
/// so the raw value goes to the core's setKeys unchanged.
public struct CrowEmuButtons: OptionSet, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let a = CrowEmuButtons(rawValue: 1 << 0)
    public static let b = CrowEmuButtons(rawValue: 1 << 1)
    public static let select = CrowEmuButtons(rawValue: 1 << 2)
    public static let start = CrowEmuButtons(rawValue: 1 << 3)
    public static let right = CrowEmuButtons(rawValue: 1 << 4)
    public static let left = CrowEmuButtons(rawValue: 1 << 5)
    public static let up = CrowEmuButtons(rawValue: 1 << 6)
    public static let down = CrowEmuButtons(rawValue: 1 << 7)
    public static let r = CrowEmuButtons(rawValue: 1 << 8)
    public static let l = CrowEmuButtons(rawValue: 1 << 9)
    public static let x = CrowEmuButtons(rawValue: 1 << 10)
    public static let y = CrowEmuButtons(rawValue: 1 << 11)

    /// 8-way D-pad from a stick or touch vector (x right, y UP). Inside the deadzone nothing is pressed.
    /// A direction counts when its component passes sin(22.5°) of the length, which splits the circle into 8 equal sectors.
    public static func dpad(x: Double, y: Double, deadzone: Double = 0.25) -> CrowEmuButtons {
        let length = (x * x + y * y).squareRoot()
        guard length.isFinite, length > deadzone else { return [] }
        let edge = length * 0.38268343 // sin(22.5°)
        var out: CrowEmuButtons = []
        if x > edge { out.insert(.right) }
        if x < -edge { out.insert(.left) }
        if y > edge { out.insert(.up) }
        if y < -edge { out.insert(.down) }
        return out
    }
}

/// Which system a ROM is for, from its file extension.
public enum CrowEmuSystem: String, Sendable {
    case gba, gb, gbc, nes, snes, n64, nds

    public init?(fileName: String) {
        switch (fileName as NSString).pathExtension.lowercased() {
        case "gba", "agb": self = .gba
        case "gb", "dmg": self = .gb
        case "gbc", "cgb": self = .gbc
        case "nes": self = .nes
        case "sfc", "smc": self = .snes
        case "n64", "z64", "v64": self = .n64
        case "nds": self = .nds
        default: return nil
        }
    }

    /// Frames per second of the real hardware (GBA 16777216 Hz / 280896 cycles; GB 4194304 / 70224).
    public var frameRate: Double {
        switch self {
        case .gba, .gb, .gbc: return 59.7275
        case .nes, .snes: return 60.0988
        case .n64: return 60.0
        case .nds: return 59.8261
        }
    }
}

/// Fixed-size FIFO of interleaved Int16 audio samples between the emulation loop (writer) and the audio render thread (reader).
/// shortcut: NSLock on the audio thread; the critical section is a memcpy, so priority inversion is unlikely. Upgrade to a lock-free SPSC ring if glitches show up.
public final class CrowAudioRing: @unchecked Sendable {
    private var storage: [Int16]
    private var readIndex = 0
    private var stored = 0
    private let lock = NSLock()

    public init(capacity: Int) {
        storage = [Int16](repeating: 0, count: max(1, capacity))
    }

    public var capacity: Int { storage.count }

    public var available: Int {
        lock.lock(); defer { lock.unlock() }
        return stored
    }

    /// Appends up to `count` samples; samples that do not fit are dropped (keeps latency bounded). Returns how many were kept.
    @discardableResult
    public func write(_ source: UnsafePointer<Int16>, count: Int) -> Int {
        lock.lock(); defer { lock.unlock() }
        let n = min(max(0, count), storage.count - stored)
        guard n > 0 else { return 0 }
        storage.withUnsafeMutableBufferPointer { buf in
            var writeIndex = (readIndex + stored) % buf.count
            var done = 0
            while done < n {
                let chunk = min(n - done, buf.count - writeIndex)
                (buf.baseAddress! + writeIndex).update(from: source + done, count: chunk)
                done += chunk
                writeIndex = (writeIndex + chunk) % buf.count
            }
        }
        stored += n
        return n
    }

    /// Takes up to `count` samples into `destination`. Returns how many were copied; the caller pads the rest with silence.
    @discardableResult
    public func read(into destination: UnsafeMutablePointer<Int16>, count: Int) -> Int {
        lock.lock(); defer { lock.unlock() }
        let n = min(max(0, count), stored)
        guard n > 0 else { return 0 }
        storage.withUnsafeBufferPointer { buf in
            var done = 0
            while done < n {
                let chunk = min(n - done, buf.count - readIndex)
                (destination + done).update(from: buf.baseAddress! + readIndex, count: chunk)
                done += chunk
                readIndex = (readIndex + chunk) % buf.count
            }
        }
        stored -= n
        return n
    }

    public func clear() {
        lock.lock(); defer { lock.unlock() }
        readIndex = 0
        stored = 0
    }
}
