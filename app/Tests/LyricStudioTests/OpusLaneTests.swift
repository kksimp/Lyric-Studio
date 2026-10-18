import XCTest
@testable import LyricStudio

/// Taste index, render queue wording, engine error wording, lyric line replacement, and chat undo.
final class TasteTests: XCTestCase {
    private func ev(_ take: String, _ style: String, _ s: TasteEvent.Signal, bpm: Int? = nil) -> TasteEvent {
        TasteEvent(take: take, song: "Song", style: style, bpm: bpm, key: nil, signal: s)
    }

    func testRatingsWeighMostAndTheLatestCounts() {
        let events = [ev("A", "punchy 808s, dark piano", .liked, bpm: 140),
                      ev("A", "punchy 808s, dark piano", .liked, bpm: 140),     // twice is still once
                      ev("B", "acoustic guitar, punchy 808s", .disliked, bpm: 90),
                      ev("B", "acoustic guitar, punchy 808s", .cleared, bpm: 90), // taken back
                      ev("C", "acoustic guitar", .trashed),
                      ev("D", "dark piano, distorted guitar", .released, bpm: 150)]
        XCTAssertEqual(TasteStore.weight(of: "A", in: events), 3)
        XCTAssertEqual(TasteStore.weight(of: "B", in: events), 0)
        XCTAssertNil(TasteStore.rating(of: "B", in: events))
        let p = TasteStore.profile(events)
        XCTAssertEqual(p.liked.first, "dark piano")              // 3 + 2
        XCTAssertTrue(p.liked.contains("punchy 808s"))
        XCTAssertTrue(p.liked.contains("distorted guitar"))
        XCTAssertFalse(p.liked.contains("acoustic guitar"))
        XCTAssertEqual(p.bpm, 144)                               // (140*3 + 150*2) / 5
        XCTAssertEqual(p.takes, 3)
    }

    func testNeverSuggestsNamesOrTempos() {
        XCTAssertEqual(TasteStore.phrases("dark piano, in the style of Someone, 128 BPM, sounds like Big Star, heavy 808s"),
                       ["dark piano", "heavy 808s"])
        XCTAssertEqual(TasteStore.phrases("Chicago drill, rap with Famous Name"), ["Chicago drill"])
    }

    func testSuggestionsSkipWhatTheStyleHas() {
        let p = TasteProfile(liked: ["dark piano", "punchy 808s", "distorted guitar"])
        XCTAssertEqual(TasteStore.suggestions(p, for: "Punchy 808s, energetic"), ["dark piano", "distorted guitar"])
    }

    func testStoreSavesAndReloads() throws {
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("taste-\(UUID().uuidString).json")
        let s = TasteStore(file: f)
        s.record(ev("A", "x", .liked))
        XCTAssertEqual(TasteStore(file: f).events.count, 1)
        try? FileManager.default.removeItem(at: f)
    }
}

final class QueueAndErrorTests: XCTestCase {
    func testQueueSummary() {
        func item(_ t: String, _ s: RenderQueue.Status) -> RenderQueue.Item {
            var i = RenderQueue.Item(songPath: "/x", title: t, mode: "final", style: "")
            i.status = s
            return i
        }
        XCTAssertEqual(RenderQueue.summary([item("Rising", .done), item("Rising", .done), item("Von", .failed)]),
                       "2 takes ready: Rising. 1 didn't finish: Von.")
        XCTAssertEqual(RenderQueue.summary([]), "Nothing was rendered.")
    }

    func testTonightIsInTheFuture() {
        let now = Date()
        let t = RenderQueue.tonight(now: now)
        XCTAssertGreaterThan(t, now)
        XCTAssertLessThanOrEqual(t.timeIntervalSince(now), 24 * 3600 + 60)
        XCTAssertEqual(Calendar.current.component(.hour, from: t), 1)
    }

    func testQueueAgainAsDraft() {
        let q = RenderQueue(file: nil)
        XCTAssertTrue(q.items.isEmpty)
        q.again(UUID())   // unknown id: nothing happens
        XCTAssertTrue(q.items.isEmpty)
    }

    func testExitExplanations() {
        XCTAssertEqual(Engine.explainExit(status: 1, signaled: false, cancelled: false,
                                          output: ["Traceback (most recent call last):", "ModuleNotFoundError: No module named 'mlx_lm'"]).kind,
                       "missing")
        XCTAssertTrue(Engine.explainExit(status: 1, signaled: false, cancelled: false,
                                         output: ["ModuleNotFoundError: No module named 'mlx_lm'"]).message.contains("mlx_lm"))
        XCTAssertEqual(Engine.explainExit(status: 9, signaled: true, cancelled: false, output: []).kind, "memory")
        XCTAssertEqual(Engine.explainExit(status: 15, signaled: true, cancelled: true, output: []).message, "Cancelled.")
        let crash = Engine.explainExit(status: 2, signaled: false, cancelled: false, output: ["something odd happened"])
        XCTAssertEqual(crash.kind, "crash")
        XCTAssertTrue(crash.message.contains("something odd happened"))
        XCTAssertFalse(crash.message.contains("exit"))
    }

    func testRetryAndErrorEvents() {
        let job = RenderJob(mode: .final)
        job.handle(["event": "retry", "message": "The music step ran out of memory, so I'm trying again."])
        XCTAssertEqual(job.retryNotes.count, 1)
        job.handle(["event": "error", "kind": "memory", "message": "Out of memory.", "detail": ["a", "b"], "log": "/tmp/x.log"])
        XCTAssertEqual(job.errorKind, "memory")
        XCTAssertEqual(job.errorDetail, ["a", "b"])
        XCTAssertTrue(job.canTryDraft)
        let draft = RenderJob(mode: .draft)
        draft.handle(["event": "error", "message": "x"])
        XCTAssertFalse(draft.canTryDraft)
    }

    func testTailBufferKeepsTheLastLines() {
        let t = TailBuffer(limit: 3)
        t.feed(Data("one\ntwo\n\nthree\nfour\nfi".utf8))
        XCTAssertEqual(t.lines, ["two", "three", "four", "fi"])
    }
}

final class LyricToolsTests: XCTestCase {
    func testReplaceLyricLineOnlyWhenUnchanged() {
        var f = LyricFile(text: "#title: T\n\n[Verse]\nfirst line\n\nsecond line\n")
        XCTAssertFalse(f.replaceLyricLine(1, original: "not this", with: "new"))
        XCTAssertTrue(f.replaceLyricLine(1, original: "second line", with: "a better second line"))
        XCTAssertEqual(f.lyricLines, ["first line", "a better second line"])
        XCTAssertEqual(f.sections, ["Verse"])
    }

    func testHeadersAndStyleWords() {
        var f = LyricFile(text: "#title: T\n#bpm: 0\n\nline")
        XCTAssertNil(f.header("bpm"))                 // 0 = let the planner choose
        f.setHeader("bpm", "128")
        f.setHeader("key", "A minor")
        XCTAssertEqual(f.header("bpm"), "128")
        XCTAssertTrue(f.text.contains("#bpm: 128\n#key: A minor"))
        f.setHeader("key", nil)
        XCTAssertNil(f.header("key"))
        f.style = "dark piano"
        f.addStyle(["Dark Piano", "bass-heavy"])
        XCTAssertEqual(f.style, "dark piano, bass-heavy")
    }

    func testReferenceSummary() throws {
        let json = #"{"file": "song.mp3", "bpm": 128, "key": "A minor", "key_confidence": 1.2, "words": ["128 BPM", "upbeat", "minor key", "dark", "bass-heavy"]}"#
        let r = try JSONDecoder().decode(ReferenceInfo.self, from: Data(json.utf8))
        XCTAssertEqual(r.styleWords, ["upbeat", "minor key", "dark", "bass-heavy"])
        XCTAssertEqual(r.summary, "128 BPM · A minor · upbeat · dark · bass-heavy")
    }
}

final class ChatUndoTests: XCTestCase {
    private func sound(_ at: Double, gain: Double = 0) -> SoundLayer {
        SoundLayer(kind: "kick", rhythm: "one", bars: 1, bpm: 90, swing: 0, at: at, pitch: 50, length: 0.4, drop: 0,
                   punch: 0.5, drive: 0, gain: gain, describe: "kick")
    }

    func testLocalIntents() {
        XCTAssertEqual(EditView.localIntent("Undo that!"), .undo)
        XCTAssertEqual(EditView.localIntent("what did you do?"), .explain)
        XCTAssertEqual(EditView.localIntent("What did you change on the chorus"), .explain)
        XCTAssertNil(EditView.localIntent("undo the reverb and add an echo"))
        XCTAssertNil(EditView.localIntent("add a bass drop"))
    }

    func testPutBackOnlyTouchesWhatTheChatDid() {
        let mine = sound(1), chatAdded = sound(5)
        var changedByChat = sound(9)
        let before = [mine, changedByChat]
        changedByChat.gain = 6
        let after = [mine, changedByChat, chatAdded]
        var later = after
        later[0].gain = -3                           // you turned your own layer down afterwards
        let out = EditView.putBack(later, before: before, after: after)
        XCTAssertEqual(out.count, 2)
        XCTAssertEqual(out.first { $0.id == mine.id }?.gain, -3)    // your change stays
        XCTAssertEqual(out.first { $0.id == changedByChat.id }?.gain, 0)
        XCTAssertNil(out.first { $0.id == chatAdded.id })
    }
}
