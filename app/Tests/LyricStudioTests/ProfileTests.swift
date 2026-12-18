import XCTest
@testable import LyricStudio

final class ProfileTests: XCTestCase {
    func testMergePutsProfileFirstWithoutRepeats() {
        let p = SoundProfile(name: "Rap mix", style: "heavy bass, dark, trap hi-hats")
        XCTAssertEqual(SoundProfile.merged(profile: p, song: "Dark, piano"), "heavy bass, dark, trap hi-hats, piano")
    }

    func testAvoidWordsAreDropped() {
        let p = SoundProfile(name: "Rock", style: "distorted guitar", avoid: "acoustic guitar")
        XCTAssertEqual(SoundProfile.merged(profile: p, song: "acoustic guitar, anthemic"), "distorted guitar, anthemic")
    }

    func testNoProfileKeepsSongStyle() {
        XCTAssertEqual(SoundProfile.merged(profile: nil, song: "pop, 808"), "pop, 808")
    }

    func testTempoRangeIsMiddleOfMeasuredSongs() {
        var p = SoundProfile(name: "Mix")
        p.measured = [149, 120, 115, 125, 106, 108, 125, 130, 107, 95].map { .init(file: "s\($0)", words: [], bpm: $0) }
        XCTAssertEqual(p.tempoRange, 107...125)
        p.bpmLow = 100; p.bpmHigh = 110
        XCTAssertEqual(p.tempoRange, 100...110)
    }

    func testNoTempoRangeWithoutData() {
        XCTAssertNil(SoundProfile(name: "Empty").tempoRange)
        XCTAssertEqual(SoundProfile(name: "Old", bpm: 117).tempoRange, 109...125)
    }

    func testFileNameIsSafe() {
        XCTAssertEqual(ProfileStore.fileName("Rap/Rock: mix"), "Rap-Rock- mix.json")
    }

    func testOldProfileFilesStillLoad() throws {
        let old = #"{"name":"Old","style":"dark","avoid":"","notes":"","measured":[]}"#
        let p = try JSONDecoder().decode(SoundProfile.self, from: Data(old.utf8))
        XCTAssertEqual(p.style, "dark")
        XCTAssertEqual(p.effects, [])
    }

    func testCodableRoundTrip() throws {
        var p = SoundProfile(name: "Kaleb's pop mix", style: "bright synths", bpm: 120)
        p.measured = [.init(file: "demo", words: ["sung vocals"], bpm: 120, key: "C major", delivery: "sung vocals", effects: ["echo"])]
        p.effects = ["echo", "stutter"]
        let back = try JSONDecoder().decode(SoundProfile.self, from: JSONEncoder().encode(p))
        XCTAssertEqual(back, p)
    }
}
