import Foundation
import CrowMGBA
import CrowSyncCore

/// mGBA (MPL-2.0, ios-emu/CrowMGBA) through its C shim. Runs GBA, GB and GBC ROMs.
final class CrowMGBACore: CrowEmuCore {
    private var emu: OpaquePointer?
    private let audioScratchFrames = 4096
    private let audioScratch: UnsafeMutablePointer<Int16>

    let audioSampleRate = 48000.0

    init() {
        audioScratch = .allocate(capacity: audioScratchFrames * 2)
    }

    deinit {
        crow_mgba_destroy(emu)
        audioScratch.deallocate()
    }

    func load(romURL: URL, batterySaveURL: URL) throws {
        crow_mgba_destroy(emu)
        emu = crow_mgba_create(romURL.path, batterySaveURL.path, UInt32(audioSampleRate))
        if emu == nil { throw CrowEmuError.notARom }
    }

    func runFrame() {
        guard let emu else { return }
        crow_mgba_run_frame(emu)
    }

    var videoFrame: CrowVideoFrame {
        var width: UInt32 = 0, height: UInt32 = 0
        var bytesPerRow = 0
        guard let emu, let pixels = crow_mgba_video(emu, &width, &height, &bytesPerRow) else {
            return CrowVideoFrame(pixels: UnsafeRawPointer(audioScratch), width: 1, height: 1, bytesPerRow: 4)
        }
        return CrowVideoFrame(pixels: pixels, width: Int(width), height: Int(height), bytesPerRow: bytesPerRow)
    }

    func drainAudio(into ring: CrowAudioRing) {
        guard let emu else { return }
        while true {
            let frames = crow_mgba_read_audio(emu, audioScratch, audioScratchFrames)
            if frames == 0 { break }
            ring.write(audioScratch, count: frames * 2)
            if frames < audioScratchFrames { break }
        }
    }

    func setInput(_ buttons: CrowEmuButtons) {
        guard let emu else { return }
        crow_mgba_set_keys(emu, buttons.rawValue)
    }

    func flushBatterySave() {
        guard let emu else { return }
        crow_mgba_flush_save(emu)
    }

    func saveState() throws -> Data {
        guard let emu else { throw CrowEmuError.failed("No game is running.") }
        var data = Data(count: crow_mgba_state_size(emu))
        let ok = data.withUnsafeMutableBytes { crow_mgba_save_state(emu, $0.baseAddress) }
        guard ok else { throw CrowEmuError.failed("mGBA could not save the state.") }
        return data
    }

    func loadState(_ data: Data) throws {
        guard let emu else { throw CrowEmuError.failed("No game is running.") }
        guard data.count == crow_mgba_state_size(emu) else { throw CrowEmuError.failed("This save state is from another game or version.") }
        let ok = data.withUnsafeBytes { crow_mgba_load_state(emu, $0.baseAddress) }
        guard ok else { throw CrowEmuError.failed("mGBA could not load the state.") }
    }

    func reset() {
        guard let emu else { return }
        crow_mgba_reset(emu)
    }
}
