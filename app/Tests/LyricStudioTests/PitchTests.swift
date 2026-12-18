import XCTest
@testable import LyricStudio

final class PitchTests: XCTestCase {
    private func sine(_ hz: Double, sr: Double = 48000, seconds: Double = 0.1) -> [Float] {
        (0..<Int(sr * seconds)).map { Float(0.5 * sin(2 * Double.pi * hz * Double($0) / sr)) }
    }

    func testDetectsA3() {
        let x = sine(220)
        let hz = x.withUnsafeBufferPointer { Pitch.detect($0, sampleRate: 48000) }
        XCTAssertNotNil(hz)
        XCTAssertEqual(hz ?? 0, 220, accuracy: 2)
        XCTAssertEqual(Pitch.midi(hz ?? 0).rounded(), 57)
        XCTAssertEqual(Pitch.name(Pitch.midi(hz ?? 0)), "A3")
    }

    func testLowAndHighVoices() {
        for f in [82.4, 146.8, 440.0, 659.3] {
            let hz = sine(f).withUnsafeBufferPointer { Pitch.detect($0, sampleRate: 48000) } ?? 0
            XCTAssertEqual(hz, f, accuracy: f * 0.01, "\(f) Hz")
        }
    }

    func testSilenceHasNoPitch() {
        let x = [Float](repeating: 0, count: 4800)
        XCTAssertNil(x.withUnsafeBufferPointer { Pitch.detect($0, sampleRate: 48000) })
    }
}
