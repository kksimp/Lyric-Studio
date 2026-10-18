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

final class SongEffectTests: XCTestCase {
    func testSongEffectsGoToTheSongListWithEngineNames() throws {
        var st = LayerStack()
        st.vocalFX = [VocalFXLayer(kind: .beatMute, start: 70, end: 76, amount: -60),
                      VocalFXLayer(kind: .filterSweep, start: 60, end: 76),
                      VocalFXLayer(kind: .vocalGain, start: 40, end: 46, amount: 6),
                      VocalFXLayer(kind: .echo, start: 23, end: 23.4, delayMs: 180)]
        let spec = try JSONSerialization.jsonObject(with: st.engineSpec(take: URL(fileURLWithPath: "/tmp/t.wav"), timing: nil, plan: nil)) as! [String: Any]
        let song = spec["song_fx"] as! [[String: Any]]
        let vocal = spec["vocal_fx"] as! [[String: Any]]
        XCTAssertEqual(song.map { $0["kind"] as! String }, ["beat_mute", "filter_sweep"])
        XCTAssertEqual(song[0]["depth"] as? Double, -60)
        XCTAssertEqual(song[1]["from_hz"] as? Double, 300)
        XCTAssertEqual(vocal.map { $0["kind"] as! String }, ["vocal_gain", "echo"])
        XCTAssertEqual(vocal[0]["gain_db"] as? Double, 6)
        XCTAssertEqual(vocal[1]["delay_ms"] as? Double, 180)
    }

    func testOlderEffectLayersStillLoad() throws {
        let old = #"{"vocalFX":[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","kind":"echo","start":1,"end":2,"amount":-8,"size":0.5,"note":"8th","feedback":0.45,"interval":"third-up","bpm":81,"enabled":true}]}"#
        let st = try JSONDecoder().decode(LayerStack.self, from: Data(old.utf8))
        XCTAssertEqual(st.vocalFX.first?.kind, .echo)
        XCTAssertNil(st.vocalFX.first?.delayMs)
    }
}

final class AdlibTests: XCTestCase {
    func testStretchSkipsOverAdlibs() {
        // word 1 is an ad-lib sung over words 0 and 2
        let ws: [WordTiming.Word] = [
            .init(line: 0, index: 0, word: "a", start: 1.0, end: 1.4, matched: true),
            .init(line: 0, index: 0, word: "(yeah)", start: 1.2, end: 1.6, matched: true, adlib: true),
            .init(line: 0, index: 1, word: "b", start: 1.4, end: 1.8, matched: true),
            .init(line: 1, index: 0, word: "c", start: 3.0, end: 3.4, matched: true)]
        let t = WordTiming(words: ws, lines: ["a b", "c"], match_rate: 1, duration: 10, stems: nil, take: "/tmp/x.wav")
        var e = WordEdits(t)
        XCTAssertTrue(e.setEnd(0, to: 1.6))
        XCTAssertEqual(e.spans[1].start, 1.2, accuracy: 1e-9)   // the ad-lib stays put
        XCTAssertEqual(e.spans[2].start, 1.6, accuracy: 1e-9)   // the next main word is pushed
        XCTAssertEqual(e.spans[3].start, 3.0, accuracy: 1e-9)
    }
}

final class OverlapTests: XCTestCase {
    func testOriginallyOverlappingWordsDontRippleOnShorten() {
        let ws: [WordTiming.Word] = [
            .init(line: 0, index: 0, word: "a", start: 1.0, end: 1.5, matched: true),
            .init(line: 0, index: 1, word: "b", start: 1.4, end: 1.8, matched: true)]
        let t = WordTiming(words: ws, lines: ["a b"], match_rate: 1, duration: 10, stems: nil, take: "/tmp/x.wav")
        var e = WordEdits(t)
        XCTAssertTrue(e.setEnd(0, to: 1.45))
        XCTAssertEqual(e.spans[1].start, 1.4, accuracy: 1e-9)
        XCTAssertTrue(e.setEnd(0, to: 1.6))
        XCTAssertEqual(e.spans[1].start, 1.5, accuracy: 1e-9)   // pushed by the extra 0.1 only
        XCTAssertFalse(e.setEnd(5, to: 2))
    }
}

final class PresetTests: XCTestCase {
    func testFindAndApply() {
        XCTAssertEqual(PresetStore.find("spacey ad-lib")?.name, "Spacey ad-lib")
        XCTAssertEqual(PresetStore.find("big hook preset")?.name, "Big hook")
        XCTAssertNil(PresetStore.find("zzz"))
        let p = PresetStore.find("Big hook")!
        let ls = p.apply(start: 10, end: 20, bpm: 81)
        XCTAssertEqual(ls.count, 3)
        XCTAssertTrue(ls.allSatisfy { $0.start == 10 && $0.end == 20 && $0.bpm == 81 })
        XCTAssertNotEqual(ls[0].id, p.layers[0].id)
    }

    func testNewKindsSpec() {
        var f = VocalFXLayer(kind: .beatPump, start: 1, end: 5)
        f.amount = -8
        XCTAssertTrue(f.kind.isSong)
        XCTAssertEqual(f.engineSpec["kind"] as? String, "beat_pump")
        XCTAssertEqual(f.engineSpec["depth"] as? Double, -8)
        let a = VocalFXLayer(kind: .autotune, start: 1, end: 5)
        XCTAssertFalse(a.kind.isSong)
        XCTAssertEqual(a.engineSpec["strength"] as? Double, 0.8)
    }
}

final class RepeatTests: XCTestCase {
    func testExpandRepeats() {
        XCTAssertEqual(LyricFile.expandRepeats("Lets get drunk [x3]"), "Lets get drunk\nLets get drunk\nLets get drunk")
        XCTAssertEqual(LyricFile.expandRepeats("So meet me (x2)\nnext"), "So meet me\nSo meet me\nnext")
        XCTAssertEqual(LyricFile.expandRepeats("[Chorus x2]\na\nb\n\n[Verse]\nc"), "[Chorus]\na\nb\n\n[Chorus]\na\nb\n\n[Verse]\nc")
        XCTAssertEqual(LyricFile.expandRepeats("[Chorus]\na\nb\n[x2]\n[Verse]\nc"), "[Chorus]\na\nb\n\n[Chorus]\na\nb\n[Verse]\nc")
        XCTAssertEqual(LyricFile.expandRepeats("Go hard x2"), "Go hard\nGo hard")
        XCTAssertEqual(LyricFile.expandRepeats("Go hard x2", bare: false), "Go hard x2")
        let plain = "Max2 is my name\nSix x six\n[Intro]\nWe got 2x the fun"
        XCTAssertEqual(LyricFile.expandRepeats(plain), plain)
    }
}
