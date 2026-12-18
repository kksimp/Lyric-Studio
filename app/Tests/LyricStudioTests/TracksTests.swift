import XCTest
@testable import LyricStudio

/// The track files the engine writes (docs/plan/09-track-layout.md) and the new optional
/// word-timing fields: they must load, and older files must keep loading.
final class TracksTests: XCTestCase {
    private func data(_ s: String) -> Data { Data(s.utf8) }

    // MARK: tracks.json

    func testTracksJSONFromTheContract() throws {
        let json = """
        {"version": 1, "take": "/abs/Take.wav", "sample_rate": 44100, "duration": 187.42,
         "tracks": {"vocals": "vocals.wav", "drums": "drums.wav", "bass": "bass.wav", "music": "other.wav"},
         "bpm": 117.0, "beat": 0.5128, "beat_phase": 0.213, "bar_phase": 0.213, "beats_per_bar": 4,
         "residual_db": -71.3, "resung": false}
        """
        let t = try XCTUnwrap(TrackFiles.decodeInfo(data(json)))
        XCTAssertEqual(t.tracks["music"], "other.wav")
        XCTAssertEqual(t.duration ?? 0, 187.42, accuracy: 1e-9)
        let g = try XCTUnwrap(t.grid)
        XCTAssertEqual(g.beat, 0.5128, accuracy: 1e-9)
        XCTAssertEqual(g.barPhase, 0.213, accuracy: 1e-9)
        XCTAssertEqual(g.beatsPerBar, 4)
        XCTAssertEqual(t.resung, false)
    }

    func testNoTempoMeansNoGrid() throws {
        let t = try XCTUnwrap(TrackFiles.decodeInfo(data(#"{"bpm": null, "beat": 0.5}"#)))
        XCTAssertNil(t.grid)
    }

    func testMissingOrOddKeysStillLoad() throws {
        let t = try XCTUnwrap(TrackFiles.decodeInfo(data("{}")))
        XCTAssertTrue(t.tracks.isEmpty)
        XCTAssertNil(t.grid)
        // a key of the wrong type is skipped, not fatal
        let odd = try XCTUnwrap(TrackFiles.decodeInfo(data(#"{"bpm": "fast", "beats_per_bar": 3, "version": "one"}"#)))
        XCTAssertNil(odd.bpm)
        XCTAssertEqual(odd.beatsPerBar ?? 0, 3, accuracy: 1e-9)
        // bpm alone is enough for a grid
        let g = try XCTUnwrap(TrackFiles.decodeInfo(data(#"{"bpm": 120}"#))?.grid)
        XCTAssertEqual(g.beat, 0.5, accuracy: 1e-9)
        XCTAssertEqual(g.beatsPerBar, 4)
    }

    // MARK: rows.json

    func testRowsJSONFromTheContract() throws {
        let json = """
        {"version": 1, "hop": 0.02,
         "env": {"vocals": [0.0, 0.12], "drums": [0.3], "bass": [], "music": [0.5, 0.6, 0.7]},
         "drums": [{"t": 12.431, "kind": "kick", "level": 0.9}, {"t": 12.69, "kind": "hat", "level": 0.4}],
         "bass": [{"start": 12.43, "end": 12.91, "midi": 34}],
         "melody": [{"start": 12.51, "end": 12.74, "midi": 61.2}]}
        """
        let r = try XCTUnwrap(TrackFiles.decodeRows(data(json)))
        XCTAssertEqual(r.hop, 0.02, accuracy: 1e-9)
        XCTAssertEqual(r.env["music"]?.count, 3)
        XCTAssertEqual(r.drums.map(\.kind), ["kick", "hat"])
        XCTAssertEqual(r.bass.first?.midi ?? 0, 34, accuracy: 1e-9)
        XCTAssertEqual(r.melody.first?.midi ?? 0, 61.2, accuracy: 1e-9)
    }

    func testRowsWithMissingPartsLoad() throws {
        let r = try XCTUnwrap(TrackFiles.decodeRows(data("{}")))
        XCTAssertEqual(r.hop, 0.02, accuracy: 1e-9)
        XCTAssertTrue(r.drums.isEmpty && r.bass.isEmpty && r.melody.isEmpty && r.env.isEmpty)
        // a hit without a level counts as full; one without a time is dropped
        let h = try XCTUnwrap(TrackFiles.decodeRows(data(#"{"drums": [{"t": 1.0, "kind": "snare"}, {"kind": "kick"}]}"#)))
        XCTAssertEqual(h.drums.count, 1)
        XCTAssertEqual(h.drums[0].level, 1, accuracy: 1e-9)
    }

    // MARK: lines.json

    func testLinesJSONFromTheContract() throws {
        let json = """
        {"version": 1, "lines": {
          "12": {"active": "t2", "start": 41.20, "end": 44.85,
                 "takes": [
                   {"id": "original"},
                   {"id": "t1", "file": "L12-1.wav", "seed": 4411, "score": 0.71, "words_right": 6, "words": 8,
                    "heard": "what the checker heard", "made": "2026-12-18T22:10:03Z"},
                   {"id": "t2", "file": "L12-2.wav", "seed": 4412, "score": 0.96, "words_right": 8, "words": 8,
                    "heard": "…", "made": "…"}]}}}
        """
        let l = try XCTUnwrap(TrackFiles.decodeLines(data(json)))
        let e = try XCTUnwrap(l.lines[12])
        XCTAssertEqual(e.active, "t2")
        XCTAssertEqual(e.takes.map(\.id), ["original", "t1", "t2"])
        XCTAssertEqual(e.takes[1].wordsRight, 6)
        XCTAssertEqual(e.takes[2].score ?? 0, 0.96, accuracy: 1e-9)
        XCTAssertEqual(l.count(for: 12), 3)
        XCTAssertEqual(l.count(for: 3), 1)          // a line with no entry has only its original
    }

    func testTheOriginalIsAlwaysListed() throws {
        let l = try XCTUnwrap(TrackFiles.decodeLines(data(#"{"lines": {"0": {"takes": [{"id": "t1", "score": 0.5}]}}}"#)))
        let e = try XCTUnwrap(l.lines[0])
        XCTAssertEqual(e.active, "original")
        XCTAssertEqual(e.listed.map(\.id), ["original", "t1"])
        XCTAssertEqual(LineInspector.title(e.listed[0], number: 1, inUse: true), "Take 1 (original) · in use")
        XCTAssertEqual(LineInspector.detail(e.listed[1]), "score 50%")
    }

    // MARK: words.json

    func testOldWordsFileWithoutTheNewFieldsCountsAsConfirmed() throws {
        let json = """
        {"words": [{"line": 0, "index": 0, "word": "hey", "start": 1.0, "end": 1.3, "matched": true},
                   {"line": 0, "index": 1, "word": "you", "start": 1.3, "end": 1.6, "matched": false, "skipped": true}],
         "lines": ["hey you"], "match_rate": 0.5, "duration": 10, "take": "/tmp/x.wav"}
        """
        let t = try JSONDecoder().decode(WordTiming.self, from: data(json))
        XCTAssertNil(t.words[0].conf)
        XCTAssertNil(t.words[0].note)
        XCTAssertNil(t.timing_score)
        XCTAssertTrue(t.words[0].isConfirmed)
        XCTAssertFalse(t.hasConfidence)
        XCTAssertEqual(t.confirmedCount.total, 1)     // the left-out word isn't counted
        XCTAssertEqual(t.confirmedCount.confirmed, 1)
    }

    func testNewWordsFields() throws {
        let json = """
        {"words": [{"line": 0, "index": 0, "word": "a", "start": 1.0, "end": 1.3, "matched": true, "conf": 0.9, "note": 61.2, "snapped": true},
                   {"line": 0, "index": 1, "word": "b", "start": 1.3, "end": 1.6, "matched": true, "conf": 0.3, "note": null},
                   {"line": 0, "index": 2, "word": "c", "start": 1.6, "end": 1.9, "matched": true, "conf": 0.2, "locked": true}],
         "lines": ["a b c"], "match_rate": 1, "duration": 10, "take": "/tmp/x.wav",
         "timing_score": 0.67, "tracks": "/tmp/.stems/x"}
        """
        let t = try JSONDecoder().decode(WordTiming.self, from: data(json))
        XCTAssertTrue(t.words[0].isConfirmed)
        XCTAssertFalse(t.words[1].isConfirmed)     // not sure: yellow
        XCTAssertTrue(t.words[2].isConfirmed)      // locked by hand wins
        XCTAssertEqual(t.words[0].note ?? 0, 61.2, accuracy: 1e-9)
        XCTAssertNil(t.words[1].note)
        XCTAssertTrue(t.hasConfidence)
        XCTAssertEqual(t.confirmedCount.confirmed, 2)
        XCTAssertEqual(t.confirmedCount.total, 3)
        XCTAssertEqual(t.timing_score ?? 0, 0.67, accuracy: 1e-9)
        XCTAssertEqual(t.tracks, "/tmp/.stems/x")
    }

    // MARK: Where the files are

    func testTrackFolderIsNextToTheTake() {
        let take = URL(fileURLWithPath: "/x/Renders/Song/Final take 2.wav")
        XCTAssertEqual(TrackFiles.folder(for: take).path, "/x/Renders/Song/.stems/Final take 2")
        XCTAssertEqual(TrackFiles.linesURL(for: take).path, "/x/Renders/Song/.stems/Final take 2/lines/lines.json")
        XCTAssertEqual(TrackFiles.rowsURL(for: take).lastPathComponent, "rows.json")
    }
}
