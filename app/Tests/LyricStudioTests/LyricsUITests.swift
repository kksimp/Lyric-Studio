import XCTest
@testable import LyricStudio

final class LyricsUITests: XCTestCase {
    private func apply(_ old: String, _ new: String) -> String {
        let e = LyricTextView.minimalEdit(from: old, to: new)
        return (old as NSString).replacingCharacters(in: e.range, with: e.replacement)
    }

    func testMinimalEditRoundTrips() {
        let cases = [("", "abc"), ("abc", ""), ("abc", "abc"), ("a\nb\nc", "a\nX\nb\nc"), ("hello", "help"),
                     ("aa", "aaa"), ("go 😀 now", "go 😁 now"), ("[x2]", "line\nline")]
        for (a, b) in cases { XCTAssertEqual(apply(a, b), b, "\(a) -> \(b)") }
    }

    func testMinimalEditKeepsCommonText() {
        let e = LyricTextView.minimalEdit(from: "one\ntwo\nthree", to: "one\ntwo\nTWO AND A HALF\nthree")
        XCTAssertEqual(e.range.length, 0)
        XCTAssertEqual(e.range.location, 8)
    }

    func testSongRemovedNeverWritesAgain() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ui-\(UUID().uuidString).lyric")
        let song = Song(url: url, file: LyricFile())
        song.removed = true
        song.file.lyrics = "changed"
        try song.save()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    // MARK: stats, sections, syllables

    func testTagNameAndSectionMap() {
        XCTAssertEqual(LyricFile.tagName("  [Verse 1] "), "Verse 1")
        XCTAssertNil(LyricFile.tagName("not a tag"))
        let rows = ["intro?", "[Verse 1]", "a", "", "b", "[Chorus]", "c"]
        XCTAssertEqual(LyricFile.sectionNames(forRows: rows), [nil, "Verse 1", "Verse 1", "Verse 1", "Verse 1", "Chorus", "Chorus"])
    }

    func testStatsSummary() {
        var f = LyricFile()
        f.lyrics = "[Verse 1]\none two three\nfour five\n\n[Chorus]\nsix"
        f.style = "chicago drill"
        let st = f.stats
        XCTAssertEqual(st.lines, 3)
        XCTAssertEqual(st.words, 6)
        XCTAssertEqual(st.sections, 2)
        XCTAssertEqual(st.seconds, 2)   // 6 / 2.6
        XCTAssertEqual(st.summary, "3 lines · 6 words · 2 sections · about 0:02")
        XCTAssertEqual(LyricFile().stats.summary, "No lyrics yet")
    }

    func testEstimateUsesBpmAndStyle() {
        XCTAssertEqual(LyricFile.estimatedSeconds(words: 260, bpm: nil, rap: true), 100)
        XCTAssertEqual(LyricFile.estimatedSeconds(words: 180, bpm: nil, rap: false), 100)
        XCTAssertLessThan(LyricFile.estimatedSeconds(words: 260, bpm: 120, rap: true), 100)
        XCTAssertEqual(LyricFile.estimatedSeconds(words: 0, bpm: 90, rap: true), 0)
        var f = LyricFile(text: "#bpm: 0\n\nhi")
        XCTAssertNil(f.bpm)
        f = LyricFile(text: "#bpm: 95\n\nhi")
        XCTAssertEqual(f.bpm, 95)
    }

    func testSyllables() {
        XCTAssertEqual(LyricFile.syllables(in: ""), 0)
        XCTAssertEqual(LyricFile.syllables(in: "love"), 1)
        XCTAssertEqual(LyricFile.syllables(in: "happy"), 2)
        XCTAssertEqual(LyricFile.syllables(in: "beautiful"), 3)
        XCTAssertEqual(LyricFile.syllables(in: "table"), 2)
        XCTAssertEqual(LyricFile.syllables(in: "I don't know why"), 4)
        XCTAssertEqual(LyricFile.syllables(in: "fuck the world"), 3)
    }

    func testHistoryRelativeDate() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        XCTAssertTrue(HistoryView.relativeDate(now, now: now, calendar: cal).hasPrefix("Today, "))
        XCTAssertTrue(HistoryView.relativeDate(now.addingTimeInterval(-86_400), now: now, calendar: cal).hasPrefix("Yesterday, "))
        XCTAssertFalse(HistoryView.relativeDate(now.addingTimeInterval(-5 * 86_400), now: now, calendar: cal).hasPrefix("Yesterday"))
    }
}
