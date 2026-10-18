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

final class KaraokeFocusTests: XCTestCase {
    let spans: [WordEdits.Span] = [.init(start: 1.0, end: 1.5), .init(start: 1.5, end: 2.0), .init(start: 4.0, end: 4.5)]
    let lines = [0, 0, 1]

    func testInAPauseShowsTheNextLineWithProgress() {
        let f = KaraokeLine.focus(spans: spans, lines: lines, time: 3.0, current: nil, selected: nil)
        XCTAssertEqual(f.line, 1)
        XCTAssertEqual(f.pause ?? -1, 0.5, accuracy: 1e-9)   // halfway through the 2..4 s pause
    }

    func testBeforeTheFirstWordShowsLineOne() {
        let f = KaraokeLine.focus(spans: spans, lines: lines, time: 0.5, current: nil, selected: nil)
        XCTAssertEqual(f.line, 0)
        XCTAssertEqual(f.pause ?? -1, 0.5, accuracy: 1e-9)
    }

    func testWhileSingingShowsThatLine() {
        let f = KaraokeLine.focus(spans: spans, lines: lines, time: 1.7, current: 1, selected: nil)
        XCTAssertEqual(f.line, 0)
        XCTAssertNil(f.pause)
    }
}

final class KaraokeShortGapTests: XCTestCase {
    func testShortGapInsideALineIsNotAPause() {
        let spans: [WordEdits.Span] = [.init(start: 1.0, end: 1.4), .init(start: 1.6, end: 2.0), .init(start: 4.0, end: 4.5)]
        let f = KaraokeLine.focus(spans: spans, lines: [0, 0, 1], time: 1.5, current: nil, selected: nil)
        XCTAssertEqual(f.line, 0)
        XCTAssertNil(f.pause)
    }
}

final class LayerStackTests: XCTestCase {
    func testWordEditsBecomeOneLayerPerDraggedWord() {
        var st = LayerStack()
        st.words = [.init(i: 5, start: 1, end: 2, group: 5), .init(i: 6, start: 2, end: 3, group: 5),
                    .init(i: 20, start: 9, end: 10, group: 20)]
        st.hiddenWords = [.init(i: 30, start: 12, end: 13, group: 30)]
        let layers = st.wordLayers
        XCTAssertEqual(layers.map(\.group), [5, 20, 30])
        XCTAssertEqual(layers[0].changes.count, 2)       // the dragged word + the one it pushed
        XCTAssertFalse(layers[2].visible)
    }

    func testOlderLayerFilesStillLoad() throws {
        let old = #"{"words":[{"i":2,"start":2.7,"end":3.3}],"wordsEnabled":true,"sounds":[]}"#
        let st = try JSONDecoder().decode(LayerStack.self, from: Data(old.utf8))
        XCTAssertEqual(st.words.count, 1)
        XCTAssertNil(st.words[0].group)
        XCTAssertEqual(st.wordLayers.first?.group, 2)
        XCTAssertTrue(st.hiddenWords.isEmpty)
    }
}

final class VocalFXLayerTests: XCTestCase {
    func testVocalEffectsSaveAndGoToTheEngine() throws {
        var st = LayerStack()
        st.vocalFX = [VocalFXLayer(kind: .reverb, start: 10, end: 20, amount: -6, size: 0.6),
                      VocalFXLayer(kind: .backup, start: 30, end: 40, interval: "fifth-up", enabled: false)]
        let back = try JSONDecoder().decode(LayerStack.self, from: JSONEncoder().encode(st))
        XCTAssertEqual(back.vocalFX, st.vocalFX)
        let spec = try JSONSerialization.jsonObject(with: st.engineSpec(take: URL(fileURLWithPath: "/tmp/t.wav"), timing: nil, plan: nil)) as! [String: Any]
        let fx = spec["vocal_fx"] as! [[String: Any]]
        XCTAssertEqual(fx.count, 1)                     // hidden layers are left out
        XCTAssertEqual(fx[0]["kind"] as? String, "reverb")
        XCTAssertEqual(fx[0]["size"] as? Double, 0.6)
        XCTAssertTrue(st.hasActiveChanges)
    }
}
