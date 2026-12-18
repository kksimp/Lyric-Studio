import XCTest
@testable import LyricStudio

final class OutputDelayTests: XCTestCase {
    func testFramesAtARateBecomeSeconds() {
        XCTAssertEqual(OutputDelay.seconds(frames: 48000, sampleRate: 48000), 1, accuracy: 1e-9)
        XCTAssertEqual(OutputDelay.seconds(frames: 512, sampleRate: 44100), 512.0 / 44100, accuracy: 1e-9)
        XCTAssertEqual(OutputDelay.seconds(frames: 512, sampleRate: 0), 0)
        XCTAssertEqual(OutputDelay.seconds(frames: 512, sampleRate: .nan), 0)
        XCTAssertEqual(OutputDelay.seconds(frames: 0, sampleRate: 48000), 0)
    }

    func testDelayIsClampedToHalfASecond() {
        XCTAssertEqual(OutputDelay.clamp(-0.1), 0)
        XCTAssertEqual(OutputDelay.clamp(0.2), 0.2, accuracy: 1e-9)
        XCTAssertEqual(OutputDelay.clamp(3), 0.5)
        XCTAssertEqual(OutputDelay.clamp(.nan), 0)
        XCTAssertEqual(OutputDelay.clamp(.infinity), 0)
    }

    func testDeviceAndEngineHardwareCountsAreNotAddedTwice() {
        // Bluetooth-like device: 9600 frames at 48 kHz = 0.2 s; engine says 0.15 s for the same path.
        let d = OutputDelay.combine(deviceFrames: 9600, sampleRate: 48000, presentationLatency: 0.15,
                                    pipelineLatency: 0.02, nodeOutputLatency: 0)
        XCTAssertEqual(d, 0.22, accuracy: 1e-9)
        // The engine reports more than the device: it wins.
        let e = OutputDelay.combine(deviceFrames: 480, sampleRate: 48000, presentationLatency: 0.03,
                                    pipelineLatency: 0, nodeOutputLatency: 0)
        XCTAssertEqual(e, 0.03, accuracy: 1e-9)
        // The player's own downstream total wins when it is larger.
        let n = OutputDelay.combine(deviceFrames: 480, sampleRate: 48000, presentationLatency: 0,
                                    pipelineLatency: 0, nodeOutputLatency: 0.1)
        XCTAssertEqual(n, 0.1, accuracy: 1e-9)
        // Never beyond the clamp.
        let big = OutputDelay.combine(deviceFrames: 480000, sampleRate: 48000, presentationLatency: 0,
                                      pipelineLatency: 0, nodeOutputLatency: 0)
        XCTAssertEqual(big, 0.5)
    }

    func testHeardTimeTrailsTheClockByTheDelayAndTheFineTune() {
        let t = OutputDelay.heardTime(current: 10, delay: 0.2, manualOffset: 0, rate: 1, floor: 0)
        XCTAssertEqual(t, 9.8, accuracy: 1e-9)
        let later = OutputDelay.heardTime(current: 10, delay: 0.2, manualOffset: 0.05, rate: 1, floor: 0)
        XCTAssertEqual(later, 9.75, accuracy: 1e-9)
        // A negative fine-tune can light words up earlier than the clock.
        let earlier = OutputDelay.heardTime(current: 10, delay: 0, manualOffset: -0.1, rate: 1, floor: 0)
        XCTAssertEqual(earlier, 10.1, accuracy: 1e-9)
    }

    func testFineTuneIsKeptInsideTheSliderRange() {
        let t = OutputDelay.heardTime(current: 10, delay: 0, manualOffset: 2, rate: 1, floor: 0)
        XCTAssertEqual(t, 9.75, accuracy: 1e-9)
        let u = OutputDelay.heardTime(current: 10, delay: 0, manualOffset: -2, rate: 1, floor: 0)
        XCTAssertEqual(u, 10.15, accuracy: 1e-9)
    }

    func testSpeedScalesTheDelayInSongTime() {
        // 0.2 real seconds late at half speed is 0.1 s of song; at double speed it is 0.4 s.
        let half = OutputDelay.heardTime(current: 10, delay: 0.2, manualOffset: 0, rate: 0.5, floor: 0)
        XCTAssertEqual(half, 9.9, accuracy: 1e-9)
        let double = OutputDelay.heardTime(current: 10, delay: 0.2, manualOffset: 0, rate: 2, floor: 0)
        XCTAssertEqual(double, 9.6, accuracy: 1e-9)
        // A bad rate counts as normal speed.
        let bad = OutputDelay.heardTime(current: 10, delay: 0.2, manualOffset: 0, rate: 0, floor: 0)
        XCTAssertEqual(bad, 9.8, accuracy: 1e-9)
    }

    func testNeverBeforeWherePlaybackStartedNorBelowZero() {
        // Just pressed play at 5 s: the highlight waits at 5 s instead of jumping back.
        let start = OutputDelay.heardTime(current: 5.05, delay: 0.2, manualOffset: 0, rate: 1, floor: 5)
        XCTAssertEqual(start, 5, accuracy: 1e-9)
        let zero = OutputDelay.heardTime(current: 0.1, delay: 0.2, manualOffset: 0, rate: 1, floor: 0)
        XCTAssertEqual(zero, 0)
        // A floor ahead of the clock never pushes the highlight past the clock.
        let odd = OutputDelay.heardTime(current: 3, delay: 0.2, manualOffset: 0, rate: 1, floor: 8)
        XCTAssertEqual(odd, 3, accuracy: 1e-9)
    }
}
