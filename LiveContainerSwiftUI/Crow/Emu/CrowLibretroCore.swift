import Foundation
import Darwin
import CrowRetroAPI
import CrowSyncCore

// Libretro callbacks have no context: one core runs at a time, on the main thread.
private weak var crowLibretroActive: CrowLibretroCore?

private let crowLibretroEnvironment: retro_environment_t = { command, data in
    crowLibretroActive?.environment(command, data: data) ?? false
}
private let crowLibretroVideo: retro_video_refresh_t = { data, width, height, pitch in
    crowLibretroActive?.refresh(data, width: width, height: height, pitch: pitch)
}
private let crowLibretroAudio: retro_audio_sample_t = { left, right in
    crowLibretroActive?.sample(left, right: right)
}
private let crowLibretroAudioBatch: retro_audio_sample_batch_t = { data, frames in
    crowLibretroActive?.samples(data, frames: frames) ?? 0
}
private let crowLibretroInputPoll: retro_input_poll_t = {}
private let crowLibretroInputState: retro_input_state_t = { port, device, index, id in
    crowLibretroActive?.input(port: port, device: device, index: index, id: id) ?? 0
}

/// Software-rendered libretro core through the statically linked core's function table.
final class CrowLibretroCore: CrowEmuCore {
    private let table: CrowRetroCore
    private var initialized = false
    private var loaded = false
    private var batteryURL: URL?
    private var systemDirectory: UnsafeMutablePointer<CChar>?
    private var saveDirectory: UnsafeMutablePointer<CChar>?
    private var romPath: UnsafeMutablePointer<CChar>?
    private var romData: UnsafeMutableRawPointer?
    private var geometry = retro_game_geometry()
    private var pixelFormat = RETRO_PIXEL_FORMAT_0RGB1555
    private var pixels = UnsafeMutablePointer<UInt8>.allocate(capacity: 4)
    private var frameWidth = 1, frameHeight = 1, bytesPerRow = 4
    private var audioSamples: [Int16] = []
    private var buttons: CrowEmuButtons = []
    private(set) var audioSampleRate = 48000.0

    init(table: CrowRetroCore) {
        self.table = table
        pixels.initialize(repeating: 0, count: 4)
        // Debug self-checks for the native-endian libretro to R,G,B,X conversion.
        assert(Self.rgbx(0x00123456, format: RETRO_PIXEL_FORMAT_XRGB8888) == 0x123456FF)
        assert(Self.rgbx(0xF800, format: RETRO_PIXEL_FORMAT_RGB565) == 0xFF0000FF)
        assert(Self.rgbx(0x07E0, format: RETRO_PIXEL_FORMAT_RGB565) == 0x00FF00FF)
        assert(Self.rgbx(0x001F, format: RETRO_PIXEL_FORMAT_RGB565) == 0x0000FFFF)
        assert(Self.rgbx(0x7FFF, format: RETRO_PIXEL_FORMAT_0RGB1555) == 0xFFFFFFFF)
    }

    deinit {
        close()
        pixels.deallocate()
    }

    func load(romURL: URL, batterySaveURL: URL) throws {
        guard crowLibretroActive == nil || crowLibretroActive === self else {
            throw CrowEmuError.failed("Another emulator core is already running.")
        }
        close()
        guard table.api_version?() == UInt32(RETRO_API_VERSION) else {
            throw CrowEmuError.failed("This emulator core uses an unsupported API version.")
        }
        do {
            let fm = FileManager.default
            let systemURL = CrowEmuStorage.baseDir.appendingPathComponent("System", isDirectory: true)
            try fm.createDirectory(at: systemURL, withIntermediateDirectories: true)
            try fm.createDirectory(at: CrowEmuStorage.savesDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: batterySaveURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            systemDirectory = strdup(systemURL.path)
            saveDirectory = strdup(CrowEmuStorage.savesDir.path)
            romPath = strdup(romURL.path)
            guard systemDirectory != nil, saveDirectory != nil, romPath != nil else {
                throw CrowEmuError.failed("Could not allocate the emulator paths.")
            }

            crowLibretroActive = self
            pixelFormat = RETRO_PIXEL_FORMAT_0RGB1555
            table.set_environment?(crowLibretroEnvironment)
            table.set_video_refresh?(crowLibretroVideo)
            table.set_audio_sample?(crowLibretroAudio)
            table.set_audio_sample_batch?(crowLibretroAudioBatch)
            table.set_input_poll?(crowLibretroInputPoll)
            table.set_input_state?(crowLibretroInputState)
            table.`init`?()
            initialized = true

            var info = retro_system_info()
            table.get_system_info?(&info)
            var game = retro_game_info()
            if let romPath { game.path = UnsafePointer(romPath) }
            if !info.need_fullpath {
                let data = try Data(contentsOf: romURL)
                guard !data.isEmpty else { throw CrowEmuError.notARom }
                let buffer = UnsafeMutableRawPointer.allocate(byteCount: data.count, alignment: 16)
                data.withUnsafeBytes { source in
                    buffer.copyMemory(from: source.baseAddress!, byteCount: data.count)
                }
                // Some cores retain these pointers until unload_game.
                romData = buffer
                game.data = UnsafeRawPointer(buffer)
                game.size = data.count
            }
            guard table.load_game?(&game) == true else { throw CrowEmuError.notARom }
            loaded = true
            table.set_controller_port_device?(0, UInt32(RETRO_DEVICE_JOYPAD))
            var av = retro_system_av_info()
            table.get_system_av_info?(&av)
            guard configureVideo(av.geometry), av.timing.sample_rate.isFinite, av.timing.sample_rate > 0 else {
                throw CrowEmuError.failed("This emulator core reported invalid video or audio settings.")
            }
            audioSampleRate = av.timing.sample_rate

            if fm.fileExists(atPath: batterySaveURL.path) {
                let data = try Data(contentsOf: batterySaveURL)
                let size = table.get_memory_size?(UInt32(RETRO_MEMORY_SAVE_RAM)) ?? 0
                guard data.count == size else { throw CrowEmuError.failed("This battery save does not match the game.") }
                if size > 0 {
                    guard let memory = table.get_memory_data?(UInt32(RETRO_MEMORY_SAVE_RAM)) else {
                        throw CrowEmuError.failed("This emulator core could not restore the battery save.")
                    }
                    data.withUnsafeBytes { memory.copyMemory(from: $0.baseAddress!, byteCount: size) }
                }
            }
            // Do not overwrite an existing save if restoring it failed.
            batteryURL = batterySaveURL
            try writeBatterySave()
        } catch {
            close()
            throw error
        }
    }

    private func close() {
        if loaded {
            flushBatterySave()
            table.unload_game?()
            loaded = false
        }
        if initialized {
            table.`deinit`?()
            initialized = false
        }
        if crowLibretroActive === self { crowLibretroActive = nil }
        free(systemDirectory); systemDirectory = nil
        free(saveDirectory); saveDirectory = nil
        free(romPath); romPath = nil
        romData?.deallocate(); romData = nil
        batteryURL = nil
        buttons = []
        audioSamples.removeAll(keepingCapacity: true)
    }

    func runFrame() {
        guard loaded else { return }
        table.run?()
    }

    var videoFrame: CrowVideoFrame {
        CrowVideoFrame(pixels: UnsafeRawPointer(pixels), width: frameWidth, height: frameHeight, bytesPerRow: bytesPerRow)
    }

    func drainAudio(into ring: CrowAudioRing) {
        audioSamples.withUnsafeBufferPointer { buffer in
            if let samples = buffer.baseAddress { ring.write(samples, count: buffer.count) }
        }
        audioSamples.removeAll(keepingCapacity: true)
    }

    func setInput(_ buttons: CrowEmuButtons) { self.buttons = buttons }

    private func writeBatterySave() throws {
        guard loaded, let batteryURL else { return }
        let size = table.get_memory_size?(UInt32(RETRO_MEMORY_SAVE_RAM)) ?? 0
        guard size > 0 else { return }
        guard let memory = table.get_memory_data?(UInt32(RETRO_MEMORY_SAVE_RAM)) else {
            throw CrowEmuError.failed("This emulator core could not read the battery save.")
        }
        try Data(bytes: memory, count: size).write(to: batteryURL, options: .atomic)
    }

    func flushBatterySave() {
        do { try writeBatterySave() } catch { NSLog("Crow libretro battery save failed: %@", error.localizedDescription) }
    }

    func saveState() throws -> Data {
        guard loaded else { throw CrowEmuError.failed("No game is running.") }
        let size = table.serialize_size?() ?? 0
        guard size > 0 else { throw CrowEmuError.failed("This emulator core does not support save states.") }
        var data = Data(count: size)
        let ok = data.withUnsafeMutableBytes { table.serialize?($0.baseAddress, size) ?? false }
        guard ok else { throw CrowEmuError.failed("This emulator core could not save the state.") }
        return data
    }

    func loadState(_ data: Data) throws {
        guard loaded else { throw CrowEmuError.failed("No game is running.") }
        guard !data.isEmpty, data.count == table.serialize_size?() else {
            throw CrowEmuError.failed("This save state is from another game or version.")
        }
        let ok = data.withUnsafeBytes { table.unserialize?($0.baseAddress, data.count) ?? false }
        guard ok else { throw CrowEmuError.failed("This emulator core could not load the state.") }
        audioSamples.removeAll(keepingCapacity: true)
    }

    func reset() {
        guard loaded else { return }
        table.reset?()
        audioSamples.removeAll(keepingCapacity: true)
    }

    fileprivate func environment(_ command: UInt32, data: UnsafeMutableRawPointer?) -> Bool {
        guard let data else { return false }
        switch command {
        case UInt32(RETRO_ENVIRONMENT_SET_PIXEL_FORMAT):
            let format = data.assumingMemoryBound(to: retro_pixel_format.self).pointee
            guard format == RETRO_PIXEL_FORMAT_XRGB8888 || format == RETRO_PIXEL_FORMAT_RGB565 || format == RETRO_PIXEL_FORMAT_0RGB1555 else { return false }
            pixelFormat = format
            return true
        case UInt32(RETRO_ENVIRONMENT_GET_SYSTEM_DIRECTORY), UInt32(RETRO_ENVIRONMENT_GET_SAVE_DIRECTORY):
            let path = command == UInt32(RETRO_ENVIRONMENT_GET_SYSTEM_DIRECTORY) ? systemDirectory : saveDirectory
            guard let path else { return false }
            data.assumingMemoryBound(to: UnsafePointer<CChar>?.self).pointee = UnsafePointer(path)
            return true
        case UInt32(RETRO_ENVIRONMENT_GET_VARIABLE):
            data.assumingMemoryBound(to: retro_variable.self).pointee.value = nil
            return false
        case UInt32(RETRO_ENVIRONMENT_SET_GEOMETRY):
            let next = data.assumingMemoryBound(to: retro_game_geometry.self).pointee
            guard next.base_width > 0, next.base_height > 0,
                  next.base_width <= geometry.max_width, next.base_height <= geometry.max_height else { return false }
            // SET_GEOMETRY cannot change the maximum buffer size.
            geometry.base_width = next.base_width
            geometry.base_height = next.base_height
            geometry.aspect_ratio = next.aspect_ratio
            return true
        case UInt32(RETRO_ENVIRONMENT_GET_CAN_DUPE):
            data.assumingMemoryBound(to: Bool.self).pointee = true
            return true
        case UInt32(RETRO_ENVIRONMENT_GET_LOG_INTERFACE):
            // Swift cannot supply libretro's variadic C logger; leave logging disabled.
            memset(data, 0, MemoryLayout<retro_log_callback>.size)
            return false
        default: return false
        }
    }

    private func configureVideo(_ next: retro_game_geometry) -> Bool {
        let width = Int(next.max_width), height = Int(next.max_height)
        guard next.base_width > 0, next.base_height > 0, width > 0, height > 0,
              next.base_width <= next.max_width, next.base_height <= next.max_height,
              width <= Int.max / height / 4 else { return false }
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: width * height * 4)
        buffer.initialize(repeating: 0, count: width * height * 4)
        pixels.deallocate()
        pixels = buffer
        geometry = next
        frameWidth = Int(next.base_width)
        frameHeight = Int(next.base_height)
        bytesPerRow = width * 4
        return true
    }

    fileprivate func refresh(_ data: UnsafeRawPointer?, width: UInt32, height: UInt32, pitch: Int) {
        // NULL duplicates the last owned frame; hardware framebuffers are unsupported.
        guard let data, data != UnsafeRawPointer(bitPattern: -1), width > 0, height > 0,
              width <= geometry.max_width, height <= geometry.max_height else { return }
        let sourceBytes = pixelFormat == RETRO_PIXEL_FORMAT_XRGB8888 ? 4 : 2
        guard pitch >= Int(width) * sourceBytes, pitch <= Int.max / Int(height) else { return }
        for y in 0..<Int(height) {
            let row = data.advanced(by: y * pitch)
            let output = pixels.advanced(by: y * bytesPerRow)
            for x in 0..<Int(width) {
                let pixel: UInt32
                if sourceBytes == 4 {
                    pixel = row.loadUnaligned(fromByteOffset: x * 4, as: UInt32.self)
                } else {
                    pixel = UInt32(row.loadUnaligned(fromByteOffset: x * 2, as: UInt16.self))
                }
                let rgbx = Self.rgbx(pixel, format: pixelFormat)
                output[x * 4] = UInt8(truncatingIfNeeded: rgbx >> 24)
                output[x * 4 + 1] = UInt8(truncatingIfNeeded: rgbx >> 16)
                output[x * 4 + 2] = UInt8(truncatingIfNeeded: rgbx >> 8)
                output[x * 4 + 3] = 255
            }
        }
        frameWidth = Int(width)
        frameHeight = Int(height)
    }

    private static func rgbx(_ pixel: UInt32, format: retro_pixel_format) -> UInt32 {
        if format == RETRO_PIXEL_FORMAT_XRGB8888 { return (pixel << 8) | 255 }
        let is565 = format == RETRO_PIXEL_FORMAT_RGB565
        let r = (pixel >> (is565 ? 11 : 10)) & 31
        let g = (pixel >> 5) & (is565 ? 63 : 31)
        let b = pixel & 31
        let red = (r << 3) | (r >> 2)
        let green = is565 ? (g << 2) | (g >> 4) : (g << 3) | (g >> 2)
        let blue = (b << 3) | (b >> 2)
        return (red << 24) | (green << 16) | (blue << 8) | 255
    }

    fileprivate func sample(_ left: Int16, right: Int16) {
        guard audioSamples.count < 96000 else { return }
        audioSamples.append(left)
        audioSamples.append(right)
    }

    fileprivate func samples(_ data: UnsafePointer<Int16>?, frames: Int) -> Int {
        guard let data, frames > 0 else { return 0 }
        let count = min(frames, (96000 - audioSamples.count) / 2) * 2
        audioSamples.append(contentsOf: UnsafeBufferPointer(start: data, count: count))
        return frames
    }

    fileprivate func input(port: UInt32, device: UInt32, index: UInt32, id: UInt32) -> Int16 {
        guard port == 0, device & UInt32(RETRO_DEVICE_MASK) == UInt32(RETRO_DEVICE_JOYPAD), index == 0 else { return 0 }
        let button: CrowEmuButtons
        switch id {
        case UInt32(RETRO_DEVICE_ID_JOYPAD_A): button = .a
        case UInt32(RETRO_DEVICE_ID_JOYPAD_B): button = .b
        case UInt32(RETRO_DEVICE_ID_JOYPAD_X): button = .x
        case UInt32(RETRO_DEVICE_ID_JOYPAD_Y): button = .y
        case UInt32(RETRO_DEVICE_ID_JOYPAD_L): button = .l
        case UInt32(RETRO_DEVICE_ID_JOYPAD_R): button = .r
        case UInt32(RETRO_DEVICE_ID_JOYPAD_SELECT): button = .select
        case UInt32(RETRO_DEVICE_ID_JOYPAD_START): button = .start
        case UInt32(RETRO_DEVICE_ID_JOYPAD_UP): button = .up
        case UInt32(RETRO_DEVICE_ID_JOYPAD_DOWN): button = .down
        case UInt32(RETRO_DEVICE_ID_JOYPAD_LEFT): button = .left
        case UInt32(RETRO_DEVICE_ID_JOYPAD_RIGHT): button = .right
        default: return 0
        }
        return buttons.contains(button) ? 1 : 0
    }
}
