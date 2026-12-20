import XCTest
@testable import LyricStudio

final class LineLayoutTests: XCTestCase {
    /// 120 BPM (a beat is 0.5 s, a bar 2 s), the first bar starting at 0.2 s.
    private let grid = BeatGrid(beat: 0.5, beatPhase: 0.2, barPhase: 0.2, beatsPerBar: 4)

    // MARK: Card spans

    func testCardSpansWholeBarsAroundTheLine() {
        let s = LineLayout.cardSpan(lineStart: 4.5, lineEnd: 7.9, grid: grid)
        XCTAssertEqual(s.start, 4.2, accuracy: 1e-9)
        XCTAssertEqual(s.end, 8.2, accuracy: 1e-9)
        XCTAssertEqual(s.firstBar, 2)
        XCTAssertEqual(s.lastBar, 3)
        XCTAssertEqual(s.label, "bars 3–4")
    }

    func testALineEndingOnABarLineDoesNotTakeTheNextBar() {
        let s = LineLayout.cardSpan(lineStart: 4.5, lineEnd: 6.2, grid: grid)
        XCTAssertEqual(s.end, 6.2, accuracy: 1e-9)
        XCTAssertEqual(s.label, "bar 3")
    }

    func testWithoutATempoTheCardIsTheLinePaddedALittle() {
        let s = LineLayout.cardSpan(lineStart: 10, lineEnd: 12, grid: nil, duration: 100)
        XCTAssertEqual(s.start, 10 - LineLayout.looseLead, accuracy: 1e-9)
        XCTAssertEqual(s.end, 12 + LineLayout.looseLead, accuracy: 1e-9)
        XCTAssertNil(s.firstBar)
        // never before the song starts
        XCTAssertEqual(LineLayout.cardSpan(lineStart: 0.1, lineEnd: 1, grid: nil).start, 0)
    }

    // MARK: Time to x

    func testTimeMapsAcrossTheCardAndIsClamped() {
        let s = LineLayout.cardSpan(lineStart: 4.5, lineEnd: 7.9, grid: grid)   // 4.2 … 8.2
        XCTAssertEqual(s.fraction(6.2), 0.5, accuracy: 1e-9)
        XCTAssertEqual(s.fraction(4.2), 0, accuracy: 1e-9)
        XCTAssertEqual(s.fraction(1), 0)
        XCTAssertEqual(s.fraction(20), 1)
        XCTAssertEqual(s.time(at: 0.25), 5.2, accuracy: 1e-9)
    }

    func testGridLinesAreBeatsWithBarsStrong() {
        let s = LineLayout.cardSpan(lineStart: 4.5, lineEnd: 7.9, grid: grid)
        let g = LineLayout.gridLines(s, grid: grid)
        XCTAssertEqual(g.count, 9)                       // 4.2, 4.7 … 8.2
        XCTAssertEqual(g.filter(\.strong).count, 3)      // 4.2, 6.2, 8.2
        XCTAssertEqual(g.first?.x ?? -1, 0, accuracy: 1e-9)
        XCTAssertTrue(LineLayout.gridLines(s, grid: nil).isEmpty)
    }

    func testBarAndBeatLabel() {
        let t = grid.barStart(11) + 1.75 * grid.beat
        XCTAssertEqual(LineLayout.barBeatLabel(t, grid: grid), "bar 12 · 2.75")
        XCTAssertEqual(LineLayout.barBeatLabel(grid.barStart(0), grid: grid), "bar 1 · 1")
        XCTAssertEqual(LineLayout.barBeatLabel(1.5, grid: nil), "1.50 s")
    }

    func testSnapToASixteenth() {
        XCTAssertEqual(LineLayout.snap(1.0, grid: grid), 0.95, accuracy: 1e-9)
        XCTAssertEqual(LineLayout.snap(1.0, grid: nil), 1.0)
        XCTAssertEqual(LineLayout.nudgeStep(grid: grid), 0.125, accuracy: 1e-9)
        XCTAssertEqual(LineLayout.nudgeStep(grid: nil), 0.01, accuracy: 1e-9)
    }

    // MARK: Word blocks

    private func assertNoOverlap(_ f: [LineLayout.WordFrame], width: Double, file: StaticString = #filePath, line: UInt = #line) {
        let sorted = f.sorted { $0.x < $1.x }
        for k in 1..<max(1, sorted.count) {
            XCTAssertLessThanOrEqual(sorted[k - 1].maxX, sorted[k].x + 1e-9, "blocks overlap", file: file, line: line)
        }
        for b in f {
            XCTAssertGreaterThanOrEqual(b.x, -1e-9, file: file, line: line)
            XCTAssertLessThanOrEqual(b.maxX, width + 1e-9, file: file, line: line)
        }
    }

    func testShortWordsGetAMinimumWidthWithoutOverlapping() {
        let span = LineLayout.CardSpan(start: 0, end: 10, firstBar: nil, lastBar: nil)
        let items: [(start: Double, end: Double)] = [(1.0, 1.1), (1.2, 1.3), (1.4, 1.5)]
        let f = LineLayout.wordFrames(items, span: span, width: 100, minWidth: 28, gap: 2)
        XCTAssertEqual(f.map(\.width), [28, 28, 28])
        XCTAssertEqual(f[0].x, 10, accuracy: 1e-9)       // the first word starts where it is sung
        XCTAssertEqual(f[1].x, 40, accuracy: 1e-9)       // the next ones make room
        XCTAssertEqual(f[2].x, 70, accuracy: 1e-9)
        assertNoOverlap(f, width: 100)
    }

    func testLongWordsKeepTheirSungLengthAndPosition() {
        let span = LineLayout.CardSpan(start: 0, end: 10, firstBar: nil, lastBar: nil)
        let f = LineLayout.wordFrames([(start: 2, end: 5), (start: 6, end: 9)], span: span, width: 100)
        XCTAssertEqual(f[0].x, 20, accuracy: 1e-9)
        XCTAssertEqual(f[0].width, 30, accuracy: 1e-9)
        XCTAssertEqual(f[1].x, 60, accuracy: 1e-9)
    }

    func testWordsAtTheRightEdgeArePulledBackIn() {
        let span = LineLayout.CardSpan(start: 0, end: 10, firstBar: nil, lastBar: nil)
        let f = LineLayout.wordFrames([(start: 9.8, end: 9.9), (start: 9.9, end: 10)], span: span, width: 100, minWidth: 28, gap: 2)
        XCTAssertEqual(f[1].maxX, 100, accuracy: 1e-9)
        assertNoOverlap(f, width: 100)
    }

    func testTooManyWordsShareTheWidth() {
        let span = LineLayout.CardSpan(start: 0, end: 10, firstBar: nil, lastBar: nil)
        var items: [(start: Double, end: Double)] = []
        for k in 0..<10 {
            let a: Double = 5 + Double(k) * 0.05
            items.append((start: a, end: a + 0.04))
        }
        let f = LineLayout.wordFrames(items, span: span, width: 100, minWidth: 28, gap: 2)
        XCTAssertEqual(f.count, 10)
        assertNoOverlap(f, width: 100)
        XCTAssertTrue(f.allSatisfy { $0.width > 0 })
    }

    func testFramesComeBackInTheOrderGiven() {
        let span = LineLayout.CardSpan(start: 0, end: 10, firstBar: nil, lastBar: nil)
        let f = LineLayout.wordFrames([(start: 6, end: 7), (start: 1, end: 2)], span: span, width: 100)
        XCTAssertEqual(f[0].x, 60, accuracy: 1e-9)
        XCTAssertEqual(f[1].x, 10, accuracy: 1e-9)
    }

    // MARK: Melody

    func testMelodyIsScaledToTheLinesOwnRange() {
        let l = LineLayout.melodyLevels([48, 72, nil, 60])
        XCTAssertEqual(l[0], 0.1, accuracy: 1e-9)        // lowest note at the bottom
        XCTAssertEqual(l[1], 0.9, accuracy: 1e-9)        // highest at the top
        XCTAssertEqual(l[2], 0.5, accuracy: 1e-9)        // rapped: the middle line
        XCTAssertEqual(l[3], 0.5, accuracy: 1e-9)
    }

    func testASmallWiggleIsNotDrawnAsALeap() {
        let l = LineLayout.melodyLevels([60, 61])
        XCTAssertGreaterThan(l[0], 0.3)
        XCTAssertLessThan(l[1], 0.7)
        XCTAssertLessThan(l[0], l[1])
        XCTAssertEqual(LineLayout.melodyLevels([nil, nil]), [0.5, 0.5])
    }

    func testNoteFromTheSungMelodyIsWeightedByOverlap() {
        let m = [TrackRows.Note(start: 0, end: 1, midi: 60), TrackRows.Note(start: 1, end: 4, midi: 64)]
        XCTAssertEqual(LineLayout.note(start: 0, end: 4, melody: m) ?? 0, 63, accuracy: 1e-9)
        XCTAssertNil(LineLayout.note(start: 5, end: 6, melody: m))
        XCTAssertEqual(LineLayout.noteName(61), "C#4")
        XCTAssertEqual(LineLayout.delivery([nil, nil, 60]), "rapped")
        XCTAssertEqual(LineLayout.delivery([62, nil, 60]), "sung")
    }

    // MARK: Rows clipped to a card

    func testDrumHitsAreClippedToTheCard() {
        let s = LineLayout.cardSpan(lineStart: 4.5, lineEnd: 7.9, grid: grid)   // 4.2 … 8.2
        let hits = [TrackRows.Hit(t: 3, kind: "kick", level: 1), TrackRows.Hit(t: 4.5, kind: "snare", level: 0.8),
                    TrackRows.Hit(t: 8.3, kind: "kick", level: 1), TrackRows.Hit(t: 9, kind: "hat", level: 0.3)]
        let d = LineLayout.drumDots(hits, span: s)
        XCTAssertEqual(d.count, 1)
        XCTAssertEqual(d[0].kind, "snare")
        XCTAssertEqual(d[0].x, 0.075, accuracy: 1e-9)
    }

    func testCrowdedDrumsAreThinnedOut() {
        let s = LineLayout.CardSpan(start: 0, end: 10, firstBar: nil, lastBar: nil)
        let hits = (0..<1000).map { TrackRows.Hit(t: Double($0) * 0.01, kind: "hat", level: Double($0 % 7) / 7) }
        let d = LineLayout.drumDots(hits, span: s, maxDots: 120)
        XCTAssertLessThanOrEqual(d.count, 120)
        XCTAssertGreaterThan(d.count, 50)
    }

    func testBassNotesAreClippedToTheCardEdges() {
        let s = LineLayout.CardSpan(start: 10, end: 20, firstBar: nil, lastBar: nil)
        let b = LineLayout.bassBars([TrackRows.Note(start: 8, end: 12, midi: 36), TrackRows.Note(start: 15, end: 25, midi: 40),
                                     TrackRows.Note(start: 30, end: 31, midi: 40)], span: s)
        XCTAssertEqual(b.count, 2)
        XCTAssertEqual(b[0].x0, 0, accuracy: 1e-9)
        XCTAssertEqual(b[0].x1, 0.2, accuracy: 1e-9)
        XCTAssertEqual(b[1].x1, 1, accuracy: 1e-9)
        XCTAssertLessThan(b[0].level, b[1].level)
    }

    func testEnvelopeIsDownSampledToTheCard() {
        let samples = (0..<20).map { Double($0) / 20 }
        let s = LineLayout.CardSpan(start: 2, end: 4, firstBar: nil, lastBar: nil)
        let e = LineLayout.envelope(samples, hop: 0.5, span: s, count: 2)
        XCTAssertEqual(e.count, 2)
        XCTAssertEqual(e[0], 0.25, accuracy: 1e-9)
        XCTAssertEqual(e[1], 0.35, accuracy: 1e-9)
        XCTAssertTrue(LineLayout.envelope([], hop: 0.5, span: s, count: 4).isEmpty)
    }

    func testClipAndPlayingLine() {
        let s = LineLayout.CardSpan(start: 10, end: 20, firstBar: nil, lastBar: nil)
        XCTAssertNil(LineLayout.clip(1, 5, span: s))
        XCTAssertEqual(LineLayout.clip(5, 15, span: s)?.x1 ?? -1, 0.5, accuracy: 1e-9)
        let lines: [(id: Int, span: LineLayout.CardSpan)] = [(id: 0, span: LineLayout.CardSpan(start: 0, end: 4, firstBar: nil, lastBar: nil)),
                                                             (id: 1, span: LineLayout.CardSpan(start: 2, end: 6, firstBar: nil, lastBar: nil))]
        XCTAssertEqual(LineLayout.playingLine(at: 1, lines: lines), 0)
        XCTAssertEqual(LineLayout.playingLine(at: 3, lines: lines), 1)
        XCTAssertNil(LineLayout.playingLine(at: 7, lines: lines))
    }

    func testTracksSettingRoundTrips() {
        XCTAssertEqual(LineRow.parse("melody, drums"), [.words, .melody, .drums])
        XCTAssertEqual(LineRow.setting([.drums, .words, .bass]), "words,drums,bass")
        XCTAssertEqual(LineRow.parse(""), [.words])
    }
}
