import XCTest
@testable import CrowSyncCore

final class EmuTests: XCTestCase {
    func testButtonBitsMatchMGBAKeyOrder() {
        // GBA_KEY_A..GBA_KEY_L in mGBA's include/mgba/internal/gba/input.h
        let order: [CrowEmuButtons] = [.a, .b, .select, .start, .right, .left, .up, .down, .r, .l]
        for (bit, button) in order.enumerated() {
            XCTAssertEqual(button.rawValue, 1 << UInt32(bit))
        }
        XCTAssertEqual(([.a, .start, .l] as CrowEmuButtons).rawValue, 0b10_0000_1001)
        XCTAssertEqual(CrowEmuButtons.x.rawValue, 1 << 10)
        XCTAssertEqual(CrowEmuButtons.y.rawValue, 1 << 11)
    }

    func testDpadDeadzoneAndCardinals() {
        XCTAssertEqual(CrowEmuButtons.dpad(x: 0, y: 0), [])
        XCTAssertEqual(CrowEmuButtons.dpad(x: 0.1, y: -0.1), [])
        XCTAssertEqual(CrowEmuButtons.dpad(x: .nan, y: 1), [])
        XCTAssertEqual(CrowEmuButtons.dpad(x: 1, y: 0), .right)
        XCTAssertEqual(CrowEmuButtons.dpad(x: -1, y: 0), .left)
        XCTAssertEqual(CrowEmuButtons.dpad(x: 0, y: 1), .up)
        XCTAssertEqual(CrowEmuButtons.dpad(x: 0, y: -1), .down)
        // 20° off axis is still a cardinal, 45° is a diagonal
        XCTAssertEqual(CrowEmuButtons.dpad(x: cos(0.35), y: sin(0.35)), .right)
        XCTAssertEqual(CrowEmuButtons.dpad(x: 0.7, y: 0.7), [.right, .up])
        XCTAssertEqual(CrowEmuButtons.dpad(x: -0.7, y: -0.7), [.left, .down])
    }

    func testSystemFromExtension() {
        XCTAssertEqual(CrowEmuSystem(fileName: "Pokemon FireRed.gba"), .gba)
        XCTAssertEqual(CrowEmuSystem(fileName: "EMERALD.GBA"), .gba)
        XCTAssertEqual(CrowEmuSystem(fileName: "red.gb"), .gb)
        XCTAssertEqual(CrowEmuSystem(fileName: "crystal.gbc"), .gbc)
        let extensions: [(CrowEmuSystem, [String])] = [
            (.gba, ["gba", "agb"]), (.gb, ["gb", "dmg"]), (.gbc, ["gbc", "cgb"]),
            (.nes, ["nes"]), (.snes, ["sfc", "smc"]), (.n64, ["n64", "z64", "v64"]), (.nds, ["nds"])
        ]
        for (system, suffixes) in extensions {
            for suffix in suffixes {
                XCTAssertEqual(CrowEmuSystem(fileName: "game.\(suffix)"), system)
                XCTAssertEqual(CrowEmuSystem(fileName: "game.\(suffix.uppercased())"), system)
            }
        }
        XCTAssertNil(CrowEmuSystem(fileName: "game.zip"))
        XCTAssertNil(CrowEmuSystem(fileName: "noext"))
    }

    func testSystemFrameRatesAndRawValues() {
        let systems: [(CrowEmuSystem, String, Double)] = [
            (.gba, "gba", 59.7275), (.gb, "gb", 59.7275), (.gbc, "gbc", 59.7275),
            (.nes, "nes", 60.0988), (.snes, "snes", 60.0988), (.n64, "n64", 60.0), (.nds, "nds", 59.8261)
        ]
        for (system, rawValue, frameRate) in systems {
            XCTAssertEqual(system.rawValue, rawValue)
            XCTAssertEqual(CrowEmuSystem(rawValue: rawValue), system)
            XCTAssertEqual(system.frameRate, frameRate, accuracy: 0.000001)
        }
        XCTAssertNil(CrowEmuSystem(rawValue: "unknown"))
    }

    func testRingWrapsAndKeepsOrder() {
        let ring = CrowAudioRing(capacity: 5)
        var out = [Int16](repeating: 0, count: 5)
        XCTAssertEqual(ring.write([1, 2, 3, 4], count: 4), 4)
        XCTAssertEqual(ring.read(into: &out, count: 3), 3)
        XCTAssertEqual(Array(out.prefix(3)), [1, 2, 3])
        XCTAssertEqual(ring.write([5, 6, 7, 8], count: 4), 4) // wraps past the end
        XCTAssertEqual(ring.available, 5)
        XCTAssertEqual(ring.read(into: &out, count: 10), 5)
        XCTAssertEqual(out, [4, 5, 6, 7, 8])
        XCTAssertEqual(ring.available, 0)
    }

    func testRingDropsOverflowAndUnderrunReturnsShort() {
        let ring = CrowAudioRing(capacity: 4)
        XCTAssertEqual(ring.write([1, 2, 3, 4, 5, 6], count: 6), 4)
        var out = [Int16](repeating: 0, count: 6)
        XCTAssertEqual(ring.read(into: &out, count: 6), 4)
        XCTAssertEqual(Array(out.prefix(4)), [1, 2, 3, 4])
        XCTAssertEqual(ring.read(into: &out, count: 6), 0)
        ring.write([9], count: 1)
        ring.clear()
        XCTAssertEqual(ring.available, 0)
    }
}
