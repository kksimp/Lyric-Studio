import XCTest
@testable import LyricStudio

final class ExportUITests: XCTestCase {
    func testSafeNames() {
        XCTAssertEqual(ExportNaming.safe("AC/DC: Live"), "AC-DC- Live")
        XCTAssertEqual(ExportNaming.safe("  ..hidden  "), "hidden")
        XCTAssertEqual(ExportNaming.safe("two\nlines"), "two lines")
        XCTAssertEqual(ExportNaming.safe(" . "), "Untitled")
        XCTAssertEqual(ExportNaming.safe("Fuck This Shit"), "Fuck This Shit")
    }

    func testSameSecondBackupsSortByNumber() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("LS-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let b = SongBackups(folder: dir)
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        for n in 0..<12 { XCTAssertTrue(b.record(previousText: "#title: \(n)\n", now: t, force: true)) }
        XCTAssertEqual(b.list().map(\.title), (0..<12).reversed().map(String.init))
    }
}
