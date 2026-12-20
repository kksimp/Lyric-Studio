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
}
