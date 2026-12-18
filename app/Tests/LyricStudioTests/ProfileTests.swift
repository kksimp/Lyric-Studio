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

    func testKeyChoicesFromMeasuredSongs() {
        var p = SoundProfile(name: "Mix")
        let keys = ["C minor", "A# minor", "A# major", "A# minor", "A major", "A minor", "A# minor", "E minor", "D# major", "A# minor"]
        p.measured = keys.enumerated().map { .init(file: "s\($0.offset)", words: [], key: $0.element) }
        XCTAssertEqual(p.keyChoices, ["A# minor", "C minor", "A minor"])
        p.keys = ["F minor"]
        XCTAssertEqual(p.keyChoices, ["F minor"])
    }

    func testSongFollowsProfileLabels() {
        var f = LyricFile()
        f.setHeader("key_choices", "A# minor|C minor|A minor")
        f.setHeader("bpm_range", "107-125")
        XCTAssertEqual(f.keyChoicesLabel, "A# minor, C minor or A minor")
        XCTAssertEqual(f.tempoRangeLabel, "107–125")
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

    func testTempoAndKeyWordsNeverReachTheDescription() {
        let p = SoundProfile(name: "Mix", style: "dark, minor key, 808 bass")
        XCTAssertEqual(SoundProfile.merged(profile: p, song: "117 BPM, A# minor, piano"), "dark, 808 bass, piano")
        XCTAssertFalse(SoundProfile.isTempoOrKeyWord("dark minor key trap"))
    }

    func testWrittenDescriptionReplacesTheWordList() {
        var p = SoundProfile(name: "Hard", style: "trap, gritty", avoid: "piano")
        p.portrait = "Dark aggressive trap with hard 808 bass"
        XCTAssertEqual(SoundProfile.merged(profile: p, song: ""), "Dark aggressive trap with hard 808 bass")
        XCTAssertEqual(SoundProfile.merged(profile: p, song: "808 bass, christmas bells, piano"),
                       "Dark aggressive trap with hard 808 bass. Also: christmas bells.")
    }

    func testSectionDirectionsGoIntoTheSong() {
        var p = SoundProfile(name: "Blend")
        XCTAssertNil(p.sectionStyleHeader)
        p.sections = ["chorus": "melodic sung", "verse": "aggressive rap", "bridge": " "]
        XCTAssertEqual(p.sectionStyleHeader, "verse=aggressive rap|chorus=melodic sung")
    }

    func testNewFieldsRoundTripAndOldFilesLoad() throws {
        var p = SoundProfile(name: "Blend")
        p.portrait = "Dark."; p.sections = ["verse": "aggressive rap"]
        XCTAssertEqual(try JSONDecoder().decode(SoundProfile.self, from: JSONEncoder().encode(p)), p)
        let old = try JSONDecoder().decode(SoundProfile.self, from: Data(#"{"name":"Old"}"#.utf8))
        XCTAssertEqual(old.portrait, ""); XCTAssertEqual(old.sections, [:])
    }
}
