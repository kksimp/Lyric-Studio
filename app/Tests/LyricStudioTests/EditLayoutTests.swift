import XCTest
@testable import LyricStudio

final class EditLayoutTests: XCTestCase {
    private let lyrics = """
    [Verse]
    one two
    three

    [Chorus]
    four five
    [Verse]
    six
    """

    func testGroupsLinesUnderTheirSectionsAndNumbersRepeats() {
        let g = EditLayout.groups(lyrics: lyrics, fallbackLines: [], wordLines: [0, 0, 1, 2, 2, 3])
        XCTAssertEqual(g.map(\.label), ["Verse 1", "Chorus", "Verse 2"])
        XCTAssertEqual(g.map { $0.lines.map(\.id) }, [[0, 1], [2], [3]])
        XCTAssertEqual(g[0].lines[0].words, [0, 1])
        XCTAssertEqual(g[2].lines[0].text, "six")
    }

    func testLinesBeforeAnyTagHaveNoName() {
        let g = EditLayout.groups(lyrics: "a\nb\n[Bridge]\nc", fallbackLines: [], wordLines: [0, 1, 2])
        XCTAssertNil(g[0].name)
        XCTAssertEqual(g[1].label, "Bridge")
    }

    func testShortLyricsTextIsFilledFromTheTimingsLines() {
        let g = EditLayout.groups(lyrics: "[Verse]\na", fallbackLines: ["a", "b", "c"], wordLines: [0, 1, 2])
        XCTAssertEqual(g.flatMap(\.lines).map(\.text), ["a", "b", "c"])
    }

    func testPositionIsTheLastWordStarted() {
        let starts = [1.0, 2.0, 4.0]
        let lines = [0, 0, 1]
        XCTAssertNil(EditLayout.position(at: 0.5, starts: starts, wordLines: lines))
        XCTAssertEqual(EditLayout.position(at: 2.5, starts: starts, wordLines: lines)?.word, 1)
        XCTAssertEqual(EditLayout.position(at: 9, starts: starts, wordLines: lines)?.line, 1)
    }

    func testBandsSpanTheirSectionsWords() {
        let g = EditLayout.groups(lyrics: lyrics, fallbackLines: [], wordLines: [0, 0, 1, 2, 2, 3])
        let spans = (0..<6).map { WordEdits.Span(start: Double($0), end: Double($0) + 0.5) }
        let b = EditLayout.bands(g, spans: spans)
        XCTAssertEqual(b.map(\.label), ["Verse 1", "Chorus", "Verse 2"])
        XCTAssertEqual(b[0].start, 0); XCTAssertEqual(b[0].end, 2.5)
        XCTAssertEqual(b[1].start, 3)
    }

    func testFirstWordPrefersAShownOne() {
        let l = EditLayout.Line(id: 0, text: "", words: [4, 5])
        XCTAssertEqual(EditLayout.firstWord(of: l, shown: { $0 == 5 }), 5)
        XCTAssertEqual(EditLayout.firstWord(of: l, shown: { _ in false }), 4)
    }
}
