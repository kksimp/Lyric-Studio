import XCTest
@testable import LyricStudio

final class BackupsTests: XCTestCase {
    private var dir: URL!
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("LyricStudioTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func backups() -> SongBackups { SongBackups(folder: dir.appendingPathComponent("Backups/Song")) }

    func testListsCopiesNewestFirstWithASummary() {
        let b = backups()
        XCTAssertTrue(b.record(previousText: "#title: A\n\none\ntwo\n", now: t0))
        XCTAssertTrue(b.record(previousText: "#title: B\n\none\n", now: t0 + 120))
        let list = b.list()
        XCTAssertEqual(list.map(\.title), ["B", "A"])
        XCTAssertEqual(list.map(\.lineCount), [1, 2])
        XCTAssertEqual(list.last?.firstLine, "one")
        XCTAssertEqual(list.first!.date.timeIntervalSince1970, t0.timeIntervalSince1970 + 120, accuracy: 1)
    }

    func testSkipsIdenticalTooSoonAndEmptyCopies() {
        let b = backups()
        XCTAssertTrue(b.record(previousText: "one\n", now: t0))
        XCTAssertFalse(b.record(previousText: "one\n", now: t0 + 600), "same as the newest copy")
        XCTAssertFalse(b.record(previousText: "two\n", now: t0 + 30), "newest copy is under a minute old")
        XCTAssertTrue(b.record(previousText: "two\n", now: t0 + 30, force: true))
        XCTAssertFalse(b.record(previousText: "", now: t0 + 900), "nothing to keep")
        XCTAssertEqual(b.list().count, 2)
    }

    func testTwoCopiesInTheSameSecondBothSurvive() {
        let b = backups()
        XCTAssertTrue(b.record(previousText: "a\n", now: t0))
        XCTAssertTrue(b.record(previousText: "b\n", now: t0, force: true))
        XCTAssertEqual(b.list().count, 2)
    }

    func testKeepsOnlyTheNewestCopies() {
        var b = backups()
        b.keep = 3
        b.minGap = 0
        for n in 0..<5 { b.record(previousText: "#title: \(n)\n", now: t0 + Double(n) * 10) }
        XCTAssertEqual(b.list().map(\.title), ["4", "3", "2"])
    }

    func testSavingCopiesTheVersionItReplaces() throws {
        let url = dir.appendingPathComponent("Song.lyric")
        var file = LyricFile()
        file.title = "Song"
        file.lyrics = "first draft"
        try file.text.write(to: url, atomically: true, encoding: .utf8)
        let song = Song(url: url, file: file)
        let b = backups()

        song.file.lyrics = "second draft"
        try song.save(backups: b)
        XCTAssertEqual(b.list().map(\.firstLine), ["first draft"])
        XCTAssertTrue(try String(contentsOf: url, encoding: .utf8).contains("second draft"))

        try song.save(backups: b)  // nothing changed: no new copy
        XCTAssertEqual(b.list().count, 1)
    }
}
