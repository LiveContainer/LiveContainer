import XCTest
@testable import CrowSyncCore

final class PlaytimeTests: XCTestCase {
    func testTextNotPlayed() {
        XCTAssertEqual(playtimeText(seconds: 0), "Not played yet")
        XCTAssertEqual(playtimeText(seconds: -5), "Not played yet")
        XCTAssertEqual(playtimeText(seconds: .nan), "Not played yet")
        XCTAssertEqual(playtimeText(seconds: .infinity), "Not played yet")
    }

    func testTextUnderAMinute() {
        XCTAssertEqual(playtimeText(seconds: 0.5), "<1m")
        XCTAssertEqual(playtimeText(seconds: 30), "<1m")
        XCTAssertEqual(playtimeText(seconds: 59.9), "<1m")
    }

    func testTextMinutes() {
        XCTAssertEqual(playtimeText(seconds: 60), "1m")
        XCTAssertEqual(playtimeText(seconds: 119), "1m")
        XCTAssertEqual(playtimeText(seconds: 2880), "48m")
        XCTAssertEqual(playtimeText(seconds: 3599), "59m")
    }

    func testTextHoursAndMinutes() {
        XCTAssertEqual(playtimeText(seconds: 3600), "1h")
        XCTAssertEqual(playtimeText(seconds: 7200), "2h")
        XCTAssertEqual(playtimeText(seconds: 7259), "2h")
        XCTAssertEqual(playtimeText(seconds: 12 * 3600 + 40 * 60), "12h 40m")
        XCTAssertEqual(playtimeText(seconds: 99 * 3600 + 59 * 60 + 59), "99h 59m")
    }

    func testTextHundredHoursAndUp() {
        XCTAssertEqual(playtimeText(seconds: 100 * 3600), "100h")
        XCTAssertEqual(playtimeText(seconds: 126 * 3600 + 59 * 60), "126h")
        XCTAssertEqual(playtimeText(seconds: 1e300), "277777777h")
    }

    func testFoldSession() {
        XCTAssertEqual(foldSession(start: 1000, lastBeat: 1600), 600)
        XCTAssertEqual(foldSession(start: 1000, lastBeat: 1000), 0)
        XCTAssertEqual(foldSession(start: 1000, lastBeat: 1000 + playtimeMaxSession), playtimeMaxSession)
        XCTAssertEqual(foldSession(start: 1000, lastBeat: 1001 + playtimeMaxSession), playtimeMaxSession)
        XCTAssertEqual(foldSession(start: 0, lastBeat: 1e15), playtimeMaxSession)
    }

    func testFoldSessionRejectsBrokenRecords() {
        XCTAssertEqual(foldSession(start: 1600, lastBeat: 1000), 0)
        XCTAssertEqual(foldSession(start: .nan, lastBeat: 1000), 0)
        XCTAssertEqual(foldSession(start: 1000, lastBeat: .infinity), 0)
        XCTAssertEqual(foldSession(start: -.infinity, lastBeat: 1000), 0)
    }

    func testSessionLive() {
        let now = 1_000_000.0
        XCTAssertTrue(isSessionLive(lastBeat: now - 30, ended: false, now: now))
        XCTAssertTrue(isSessionLive(lastBeat: now - 149, ended: false, now: now))
        XCTAssertFalse(isSessionLive(lastBeat: now - 150, ended: false, now: now))
        XCTAssertFalse(isSessionLive(lastBeat: now - 30, ended: true, now: now))
        XCTAssertFalse(isSessionLive(lastBeat: now - 3600, ended: false, now: now))
        XCTAssertFalse(isSessionLive(lastBeat: now + 3600, ended: false, now: now))
        XCTAssertFalse(isSessionLive(lastBeat: .nan, ended: false, now: now))
    }
}
