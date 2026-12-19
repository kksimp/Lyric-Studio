import XCTest
@testable import LyricStudio

final class TempoControlTests: XCTestCase {
    func testTypedTempo() {
        XCTAssertEqual(TempoLogic.typed("92"), 92)
        XCTAssertEqual(TempoLogic.typed(" 140 bpm "), 140)
        XCTAssertEqual(TempoLogic.typed(""), 0)
        XCTAssertEqual(TempoLogic.typed("Auto"), 0)
        XCTAssertEqual(TempoLogic.typed("20"), 50)
        XCTAssertEqual(TempoLogic.typed("999"), 200)
        XCTAssertEqual(TempoLogic.typed("98.6"), 99)
        XCTAssertNil(TempoLogic.typed("fast"))
    }

    func testTapTempo() {
        XCTAssertNil(TempoLogic.tapped([10]))
        XCTAssertEqual(TempoLogic.tapped([10, 10.5]), 120)
        // one sloppy tap doesn't move it: the median gap wins
        XCTAssertEqual(TempoLogic.tapped([0, 0.6, 1.2, 1.95, 2.4, 3.0]), 100)
        // a pause over 2 s starts over
        XCTAssertEqual(TempoLogic.tapped([0, 1, 2, 10, 10.75]), 80)
        XCTAssertEqual(TempoLogic.tapped([0, 0.1]), 200)
    }

    func testSliderSitsInTheProfileRangeWhenAuto() {
        XCTAssertEqual(TempoLogic.sliderValue(tempo: 92, range: "107-125"), 92)
        XCTAssertEqual(TempoLogic.sliderValue(tempo: 0, range: "107-125"), 116)
        XCTAssertEqual(TempoLogic.sliderValue(tempo: 0, range: nil), 100)
    }

    // the same lyrics as the engine's double-time checks in engine/tests/test_units.py
    private let v1 = ["I came up from nothing now I'm here", "every single night I shed a tear",
                      "they don't know the pain", "walking in the rain"]
    private let v2 = ["Running through the city with the devil on my back and he keep on telling me to go",
                      "never stopping for a second cause the money in the bag and I'm never gonna let it go",
                      "everybody wanna talk about it but they never gonna walk about it, never had a clue",
                      "double up the pressure on the measure when I'm feeling every letter that I'm putting into you"]
    private let ch = ["Hold on to me", "I can't let go", "Hold on to me", "nobody knows"]
    private var lyrics: String {
        var rows: [String] = ["[Verse 1]"]
        rows.append(contentsOf: v1)
        rows.append(contentsOf: ["", "[Chorus]"])
        rows.append(contentsOf: ch)
        rows.append(contentsOf: ["", "[Verse 2]"])
        rows.append(contentsOf: v2)
        rows.append(contentsOf: ["", "[Chorus]"])
        rows.append(contentsOf: ch)
        return rows.joined(separator: "\n")
    }

    func testDoubleTimePicksOnlyTheWordyVerse() {
        let p = DoubleTime.plan(lyrics: lyrics, bpm: 100)
        XCTAssertEqual(p.verses, ["Verse 2"])
        XCTAssertEqual(DoubleTime.summary(p), "With your lyrics right now, the AI picks Verse 2 for double time "
                       + "(it's written wordy) and slows the chorus to half-time. It picks again whenever you change the lyrics.")
    }

    func testDoubleTimeStaysOffWhenItWouldNotFit() {
        XCTAssertEqual(DoubleTime.plan(lyrics: lyrics, bpm: 150).verses, [])
        var plainRows: [String] = ["[Verse 1]"]
        plainRows.append(contentsOf: v1)
        plainRows.append("[Chorus]")
        plainRows.append(contentsOf: ch)
        let plain = plainRows.joined(separator: "\n")
        XCTAssertEqual(DoubleTime.plan(lyrics: plain, bpm: 90).verses, [])
        XCTAssertEqual(DoubleTime.plan(lyrics: lyrics.replacingOccurrences(of: "[Verse 2]", with: "[Verse 2 - whispered]"),
                                       bpm: 100).verses, [])
        XCTAssertTrue(DoubleTime.summary(DoubleTime.plan(lyrics: "no tags here", bpm: nil)).hasPrefix("With your lyrics right now, the AI won't use double time"))
    }

    func testSectionKinds() {
        XCTAssertEqual(DoubleTime.kind("Verse 2"), "verse")
        XCTAssertEqual(DoubleTime.kind("Pre-Chorus"), "pre-chorus")
        XCTAssertEqual(DoubleTime.kind("Final Chorus"), "chorus")
        XCTAssertEqual(DoubleTime.kind("Hook"), "chorus")
        XCTAssertNil(DoubleTime.kind("Drop"))
    }
}
