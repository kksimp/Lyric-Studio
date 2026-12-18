import XCTest
@testable import LyricStudio

final class WordStepperTests: XCTestCase {
    private func step(_ starts: [Double], _ selected: Int?, _ playhead: Double = 0, forward: Bool) -> Int? {
        WordStepper.neighbor(starts: starts, selected: selected, playhead: playhead, forward: forward)
    }

    func testStepsFromTheSelectedWordAndStopsAtTheEnds() {
        let starts = [1.0, 2.0, 3.0]
        XCTAssertEqual(step(starts, 0, forward: true), 1)
        XCTAssertEqual(step(starts, 1, forward: false), 0)
        XCTAssertNil(step(starts, 2, forward: true))
        XCTAssertNil(step(starts, 0, forward: false))
    }

    func testWithNothingSelectedItStartsFromThePlayhead() {
        let starts = [1.0, 2.0, 3.0]
        XCTAssertEqual(step(starts, nil, 2.0, forward: true), 2)
        XCTAssertEqual(step(starts, nil, 2.0, forward: false), 0)
        XCTAssertEqual(step(starts, nil, 0, forward: true), 0)
        XCTAssertNil(step(starts, nil, 0, forward: false))
        XCTAssertNil(step(starts, nil, 9, forward: true))
    }

    func testFollowsSungOrderEvenWhenWordsAreListedOutOfOrder() {
        // an ad-lib listed last but sung in the middle
        let starts = [5.0, 1.0, 3.0]
        XCTAssertEqual(step(starts, 1, forward: true), 2)
        XCTAssertEqual(step(starts, 2, forward: true), 0)
    }

    func testWordsStartingTogetherStepInListOrder() {
        XCTAssertEqual(step([1.0, 1.0], 0, forward: true), 1)
        XCTAssertEqual(step([1.0, 1.0], 1, forward: false), 0)
    }

    func testNoWords() {
        XCTAssertNil(step([], nil, forward: true))
        XCTAssertNil(step([], 0, forward: false))
    }
}
