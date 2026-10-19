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
}
