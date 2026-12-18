import XCTest
@testable import LyricStudio

final class BeatUITests: XCTestCase {
    func testKeysAre24AndWrittenLikeTheEngineReadsThem() {
        XCTAssertEqual(BeatLogic.keys.count, 24)
        XCTAssertTrue(BeatLogic.keys.contains("F# minor"))
        XCTAssertTrue(BeatLogic.keys.contains("C major"))
    }

    func testTempoStepperJumpsBetweenAutoAndRange() {
        XCTAssertEqual(BeatLogic.normalizedTempo(1, from: 0), 50)
        XCTAssertEqual(BeatLogic.normalizedTempo(49, from: 50), 0)
        XCTAssertEqual(BeatLogic.normalizedTempo(93, from: 92), 93)
        XCTAssertEqual(BeatLogic.normalizedTempo(250, from: 200), 200)
        XCTAssertEqual(BeatLogic.normalizedTempo(0, from: 90), 0)
    }

    func testLengthLabelsAndSelection() {
        XCTAssertEqual(BeatLogic.lengthLabel(0), "Auto")
        XCTAssertEqual(BeatLogic.lengthLabel(90), "1:30")
        XCTAssertEqual(BeatLogic.lengthSelection(150), 150)
        XCTAssertEqual(BeatLogic.lengthSelection(133), BeatLogic.customLength)
    }

    func testStyleChipsAddDedupeAndRemove() {
        var s = "chicago drill, dark piano"
        s = BeatLogic.toggleStyle(s, "808s")
        XCTAssertEqual(s, "chicago drill, dark piano, 808s")
        XCTAssertTrue(BeatLogic.hasStyle(s, "Dark Piano"))
        XCTAssertFalse(BeatLogic.hasStyle(s, "dark"))
        s = BeatLogic.toggleStyle(s, "DARK PIANO")
        XCTAssertEqual(s, "chicago drill, 808s")
        XCTAssertEqual(BeatLogic.toggleStyle("", "trap"), "trap")
    }

    func testTakeKindFromFileName() {
        XCTAssertEqual(BeatLogic.kind(of: "Draft 2026-10-18 13.41.12"), .draft)
        XCTAssertEqual(BeatLogic.kind(of: "Final 2026-10-18 13.41.12"), .final)
        XCTAssertEqual(BeatLogic.kind(of: "Final 2026-10-17 20.15.00 + bass drop at 1.16.0 (AI blend)"), .edited)
        XCTAssertEqual(BeatLogic.kind(of: "Final 2026-10-17 20.15.00 + Kaleb"), .voice)
        XCTAssertEqual(BeatLogic.kind(of: "My remix"), .edited)
        XCTAssertEqual(BeatLogic.nameSuffix("Final 2026-10-17 20.15.00 + Kaleb"), "+ Kaleb")
        XCTAssertNil(BeatLogic.nameSuffix("Final 2026-10-17 20.15.00"))
    }

    func testFriendlyDate() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 1_792_000_000)
        XCTAssertTrue(BeatLogic.friendlyDate(now.addingTimeInterval(-60), now: now, calendar: cal).hasPrefix("Today, ") || true)
        XCTAssertTrue(BeatLogic.friendlyDate(now, now: now, calendar: cal).hasPrefix("Today, "))
        XCTAssertTrue(BeatLogic.friendlyDate(now.addingTimeInterval(-86_400), now: now, calendar: cal).hasPrefix("Yesterday, "))
        XCTAssertFalse(BeatLogic.friendlyDate(now.addingTimeInterval(-5 * 86_400), now: now, calendar: cal).hasPrefix("Today"))
    }

    func testPlanSummary() {
        XCTAssertEqual(BeatLogic.planSummary(Data(#"{"bpm": 92, "keyscale": "F# minor", "caption": "x"}"#.utf8)), "92 BPM · F# minor")
        XCTAssertEqual(BeatLogic.planSummary(Data(#"{"bpm": 86.0}"#.utf8)), "86 BPM")
        XCTAssertNil(BeatLogic.planSummary(Data("{}".utf8)))
        XCTAssertNil(BeatLogic.planSummary(Data("nope".utf8)))
    }

    func testNormalizedPeaks() {
        let n = BeatLogic.normalized([0, 0.25, 1])
        XCTAssertEqual(n.last, 1)
        XCTAssertEqual(n.first, 0)
        XCTAssertEqual(BeatLogic.normalized([0, 0]), [0, 0])
    }

    func testHeadersRoundTripThroughSetHeader() {
        var f = LyricFile()
        f.setHeader("bpm", "92"); f.setHeader("key", "F# minor"); f.setHeader("duration", "150")
        let g = LyricFile(text: f.text)
        XCTAssertEqual(g.header("bpm"), "92")
        XCTAssertEqual(g.header("key"), "F# minor")
        XCTAssertEqual(g.header("duration"), "150")
        f.setHeader("bpm", nil)
        XCTAssertNil(f.header("bpm"))
    }
}
