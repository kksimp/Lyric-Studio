import XCTest
@testable import LyricStudio

final class WordEditsTests: XCTestCase {
    /// Two lines: words back to back inside a line, a 1 s pause between lines.
    private func timing() -> WordTiming {
        let w: [(Int, Double, Double)] = [(0, 1.0, 1.2), (0, 1.2, 1.5), (0, 1.5, 1.8), (1, 2.8, 3.0), (1, 3.0, 3.3)]
        return WordTiming(words: w.enumerated().map { i, x in
            .init(line: x.0, index: i, word: "w\(i)", start: x.1, end: x.2, matched: true)
        }, lines: ["a b c", "d e"], match_rate: 1, duration: 10, stems: nil, take: "/tmp/x.wav")
    }

    func testLengtheningPushesRestOfLineAndStopsAtThePause() {
        var e = WordEdits(timing())
        XCTAssertTrue(e.setEnd(0, to: 1.5))   // +0.3 s
        XCTAssertEqual(e.spans[1].start, 1.5, accuracy: 1e-9)
        XCTAssertEqual(e.spans[2].end, 2.1, accuracy: 1e-9)
        // the next line is untouched: the 1 s pause absorbed the 0.3 s
        XCTAssertEqual(e.spans[3].start, 2.8, accuracy: 1e-9)
        XCTAssertEqual(e.changedIndices, [0, 1, 2])
    }

    func testShorteningLeavesAPauseAndMovesNothingElse() {
        var e = WordEdits(timing())
        e.setEnd(1, to: 1.3)
        XCTAssertEqual(e.spans[1].end, 1.3, accuracy: 1e-9)
        XCTAssertEqual(e.spans[2].start, 1.5, accuracy: 1e-9)
        XCTAssertEqual(e.changedIndices, [1])
    }

    func testWordsNeverGetShorterThanTheMinimum() {
        var e = WordEdits(timing())
        e.setEnd(0, to: 0.0)
        XCTAssertEqual(e.spans[0].end - e.spans[0].start, WordEdits.minWord, accuracy: 1e-9)
    }

    func testStartCanOnlyGrowIntoThePauseBefore() {
        var e = WordEdits(timing())
        e.setStart(3, to: 1.0)                // would overlap word 2
        XCTAssertEqual(e.spans[3].start, 1.8, accuracy: 1e-9)
    }

    func testCurrentWordLookup() {
        let t = timing()
        XCTAssertEqual(t.index(at: 1.25), 1)
        XCTAssertNil(t.index(at: 2.4))        // in the pause
        XCTAssertEqual(t.index(at: 3.1), 4)
    }
}
