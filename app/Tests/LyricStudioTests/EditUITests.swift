import XCTest
@testable import LyricStudio

final class EditUITests: XCTestCase {
    /// The last word already ends a hair past the reported duration: editing an earlier word must still work.
    func testEditsStillWorkWhenLastWordEndsPastDuration() {
        let w: [(Double, Double)] = [(1.0, 1.2), (3.0, 3.3), (9.9, 10.05)]
        let t = WordTiming(words: w.enumerated().map { i, x in
            .init(line: i, index: 0, word: "w\(i)", start: x.0, end: x.1, matched: true)
        }, lines: ["a", "b", "c"], match_rate: 1, duration: 10, stems: nil, take: "/tmp/x.wav")
        var e = WordEdits(t)
        XCTAssertTrue(e.setEnd(0, to: 1.5))
        // but pushing a word off the end is still refused
        XCTAssertFalse(e.setEnd(2, to: 10.5))
    }

    func testLayerStackSaveIsReadable() throws {
        let take = FileManager.default.temporaryDirectory.appendingPathComponent("EditUITests-\(UUID().uuidString).wav")
        var s = LayerStack()
        s.words = [.init(i: 0, start: 1, end: 2, group: 0)]
        s.save(for: take)
        defer { try? FileManager.default.removeItem(at: LayerStack.url(for: take)) }
        XCTAssertEqual(LayerStack.load(for: take), s)
    }
}
