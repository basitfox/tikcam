import AVFoundation
import XCTest
@testable import TikCam

final class CaptureTimingTests: XCTestCase {
    func testInvalidValuesAreCorrected() {
        XCTAssertEqual(CaptureTiming(countdown: 7, duration: 9999), CaptureTiming(countdown: 0, duration: 600))
        var timing = CaptureTiming(countdown: 5, duration: 90)
        XCTAssertEqual(timing.duration, 90)
        timing.duration = -3
        XCTAssertEqual(timing, CaptureTiming(countdown: 5, duration: 0))
    }

    func testChoicesAreRemembered() throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertEqual(CaptureTiming.saved(in: defaults), CaptureTiming())
        CaptureTiming(countdown: 10, duration: 95).save(in: defaults)
        XCTAssertEqual(CaptureTiming.saved(in: defaults), CaptureTiming(countdown: 10, duration: 95))
    }

    func testLabels() {
        XCTAssertEqual([0, 15, 60, 120, 95].map(CaptureTiming.durationLabel),
                       ["Bebas", "15 detik", "60 detik", "2 menit", "1 menit 35 detik"])
        XCTAssertEqual([15, 14.2, 0.1, 0, -1].map(CaptureTiming.remainingLabel),
                       ["0:15", "0:15", "0:01", "0:00", "0:00"])
    }

    func testBeepIsPlayableAndEndsWithinItsSecond() throws {
        let player = try AVAudioPlayer(data: CountdownSound.tone(frequency: 1320, duration: 0.25))
        XCTAssertEqual(player.duration, 0.25, accuracy: 0.01)
    }
}
