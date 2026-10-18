import XCTest
@testable import LyricStudio

final class LyricFileTests: XCTestCase {
    func testRoundTripKeepsHeadersAndLyrics() {
        let text = "#title: Test Song\n#status: released\n#style: drill, piano\n#bpm: 90\n\n[Chorus]\nline one\nline two\n"
        let f = LyricFile(text: text)
        XCTAssertEqual(f.title, "Test Song")
        XCTAssertEqual(f.status, .released)
        XCTAssertEqual(f.style, "drill, piano")
        XCTAssertEqual(f.otherHeaders.first?.key, "bpm")
        XCTAssertEqual(f.lyrics, "[Chorus]\nline one\nline two")
        XCTAssertEqual(LyricFile(text: f.text), f)
    }

    func testPlainLyricsWithoutHeader() {
        let f = LyricFile(text: "Von, Von, uh\nHuh? What?\n")
        XCTAssertEqual(f.title, "Untitled Song")
        XCTAssertEqual(f.lyricLines, ["Von, Von, uh", "Huh? What?"])
    }

    func testApplySectionInsertsAndReplacesTags() {
        var f = LyricFile()
        f.lyrics = "a\nb\nc\nd"
        f.applySection("Intro", startingAt: 0)
        f.applySection("Chorus", startingAt: 2)
        XCTAssertEqual(f.lyrics, "[Intro]\na\nb\n\n[Chorus]\nc\nd")
        // indices ignore tags and blank lines, and an existing tag above is replaced
        f.applySection("Hook", startingAt: 2)
        XCTAssertEqual(f.lyrics, "[Intro]\na\nb\n\n[Hook]\nc\nd")
        XCTAssertEqual(f.sections, ["Intro", "Hook"])
        XCTAssertEqual(f.lyricLines, ["a", "b", "c", "d"])
    }
}
