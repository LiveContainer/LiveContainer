import Foundation
import CrowSyncCore

/// One frame of video, valid until the next runFrame(). Pixels are 4 bytes each in memory order R, G, B, X (X is not alpha).
struct CrowVideoFrame {
    let pixels: UnsafeRawPointer
    let width: Int
    let height: Int
    let bytesPerRow: Int
}

/// What Crow's emulator host (CrowEmuView) needs from an emulator core. All calls come from the main thread.
protocol CrowEmuCore: AnyObject {
    /// Loads a ROM and resets. Throws if the file is not a ROM this core can run.
    func load(romURL: URL) throws
    /// Emulates one video frame.
    func runFrame()
    var videoFrame: CrowVideoFrame { get }
    /// Sample rate of the samples drainAudio returns (stereo, interleaved Int16).
    var audioSampleRate: Double { get }
    /// Moves the audio produced so far into `ring` (excess is dropped by the ring).
    func drainAudio(into ring: CrowAudioRing)
    /// Held buttons, CrowEmuButtons raw value (mGBA key-bit order).
    func setInput(_ buttons: CrowEmuButtons)
    /// Backs battery saves (SRAM/flash/EEPROM) with this file: loads it now and keeps writing to it while running.
    /// Call after load(romURL:). The file is created if missing.
    func attachBatterySave(url: URL) throws
    /// Forces pending battery-save writes to disk (pause, background, timer, close).
    func flushBatterySave()
    func saveState() throws -> Data
    func loadState(_ data: Data) throws
    func reset()
}

enum CrowEmuError: LocalizedError {
    case notARom
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .notARom: return "This file is not a Game Boy or Game Boy Advance ROM."
        case .failed(let what): return what
        }
    }
}

/// Stand-in core that draws a moving test pattern and a tone, used when no real core is linked.
final class CrowTestPatternCore: CrowEmuCore {
    private let width = 240, height = 160
    private let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 240 * 160 * 4)
    private var frame = 0
    private var buttons: CrowEmuButtons = []
    private var phase = 0.0
    private var batteryURL: URL?

    init() { buffer.initialize(repeating: 0, count: 240 * 160 * 4) }
    deinit { buffer.deallocate() }

    func load(romURL: URL) throws { reset() }

    func runFrame() {
        frame += 1
        let held = buttons.rawValue
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                buffer[i] = UInt8(truncatingIfNeeded: x + frame)
                buffer[i + 1] = UInt8(truncatingIfNeeded: y + frame / 2)
                // each held button lights one column band so input can be checked by eye
                buffer[i + 2] = held & (1 << UInt32(x / 24)) != 0 ? 255 : 64
                buffer[i + 3] = 255
            }
        }
    }

    var videoFrame: CrowVideoFrame {
        CrowVideoFrame(pixels: UnsafeRawPointer(buffer), width: width, height: height, bytesPerRow: width * 4)
    }

    let audioSampleRate = 48000.0

    func drainAudio(into ring: CrowAudioRing) {
        // a quiet 440 Hz tone while A is held
        let frames = Int(audioSampleRate / CrowEmuSystem.gba.frameRate)
        var samples = [Int16](repeating: 0, count: frames * 2)
        if buttons.contains(.a) {
            for f in 0..<frames {
                phase += 440 * 2 * .pi / audioSampleRate
                let v = Int16(sin(phase) * 3000)
                samples[f * 2] = v
                samples[f * 2 + 1] = v
            }
        }
        ring.write(samples, count: samples.count)
    }

    func setInput(_ buttons: CrowEmuButtons) { self.buttons = buttons }

    func attachBatterySave(url: URL) throws { batteryURL = url }
    func flushBatterySave() {}

    func saveState() throws -> Data {
        withUnsafeBytes(of: frame) { Data($0) }
    }

    func loadState(_ data: Data) throws {
        guard data.count == MemoryLayout<Int>.size else { throw CrowEmuError.failed("This save state does not match.") }
        frame = data.withUnsafeBytes { $0.loadUnaligned(as: Int.self) }
    }

    func reset() { frame = 0 }
}
