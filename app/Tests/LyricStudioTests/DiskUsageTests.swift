import XCTest
@testable import LyricStudio

final class DiskUsageTests: XCTestCase {
    private var dir: URL!
    private var engine: URL { dir.appendingPathComponent("engine") }
    private var data: URL { dir.appendingPathComponent("data") }

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("LyricStudioTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    @discardableResult
    private func write(_ bytes: Int, _ url: URL) throws -> URL {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: bytes).write(to: url)
        return url
    }

    private func item(_ url: URL, _ removal: DiskItem.Removal?) -> DiskItem {
        DiskItem(group: .models, title: "t", detail: "", url: url, bytes: 1, removal: removal, consequence: "")
    }

    func testScanListsWhatExistsWithSizesAndHowToRemoveIt() throws {
        try write(100, engine.appendingPathComponent("models/gguf/vae-BF16.gguf"))
        try write(2000, data.appendingPathComponent("Renders/Song A/take.wav"))
        try write(10, data.appendingPathComponent("Renders/Song A/sub/x.json"))
        try write(5, data.appendingPathComponent("Backups/Song A/1.lyric"))
        try write(7, engine.appendingPathComponent(".venv-llm/bin/python"))

        let items = DiskUsage.scan(engine: engine, appData: data, home: dir.appendingPathComponent("home"))
        let take = try XCTUnwrap(items.first { $0.title == "Takes of “Song A”" })
        XCTAssertGreaterThanOrEqual(take.bytes, 2010, "counts files inside sub-folders")
        XCTAssertEqual(take.removal, DiskItem.Removal.trash)
        XCTAssertEqual(take.group, .songs)

        let model = try XCTUnwrap(items.first { $0.title == "Sound decoder" })
        XCTAssertEqual(model.removal, DiskItem.Removal.delete)
        XCTAssertEqual(items.filter { $0.group == .models }.count, 1, "only models that are installed are listed")

        let tools = try XCTUnwrap(items.first { $0.title == "Main Python setup" })
        XCTAssertNil(tools.removal, "tools are shown, not deletable")
        XCTAssertNotNil(items.first { $0.title == "Version history" })
        XCTAssertNil(items.first { $0.title == "Releases" }, "missing folders are left out")
    }

    func testSizeOfAFileAndOfAMissingPath() throws {
        let f = try write(300, dir.appendingPathComponent("a.bin"))
        XCTAssertGreaterThanOrEqual(DiskUsage.size(of: f), 300)
        XCTAssertEqual(DiskUsage.size(of: dir.appendingPathComponent("nope")), 0)
    }

    func testRemoveDeletesInsideAnAllowedFolder() throws {
        let f = try write(10, engine.appendingPathComponent("models/gguf/vae-BF16.gguf"))
        try DiskUsage.remove(item(f, .delete), allowedRoots: [engine])
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.path))
    }

    func testRemoveRefusesAnythingOutsideTheAllowedFolders() throws {
        let outside = try write(10, dir.appendingPathComponent("other/file.txt"))
        let lookAlike = try write(10, dir.appendingPathComponent("engine-old/file.txt"))
        let dotted = URL(fileURLWithPath: engine.path + "/../other/file.txt")
        try FileManager.default.createDirectory(at: engine, withIntermediateDirectories: true)

        for url in [outside, lookAlike, dotted, engine] {
            XCTAssertThrowsError(try DiskUsage.remove(item(url, .delete), allowedRoots: [engine]), url.path)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: lookAlike.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: engine.path))
    }

    func testItemsWithoutARemovalAreLeftAlone() throws {
        let f = try write(10, engine.appendingPathComponent(".venv-llm/x"))
        try DiskUsage.remove(item(f, nil), allowedRoots: [engine])
        XCTAssertTrue(FileManager.default.fileExists(atPath: f.path))
    }
}
