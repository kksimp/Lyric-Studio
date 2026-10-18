import XCTest
@testable import LyricStudio

/// Feeds a recorded engine.py draft render (JSON lines) through the app's parsing.
final class RenderJobTests: XCTestCase {
    func testRecordedDraftRenderUpdatesJob() throws {
        let url = Bundle.module.url(forResource: "draft-render", withExtension: "jsonl", subdirectory: "Fixtures")!
        let data = try Data(contentsOf: url)
        let job = RenderJob(mode: .draft)
        var overall: [Double] = []
        let splitter = LineSplitter { obj in
            job.handle(obj)
            overall.append(job.overall)
        }
        // Feed in odd-sized chunks, like a pipe would.
        var i = 0
        while i < data.count {
            let n = min(97, data.count - i)
            splitter.feed(data.subdata(in: i..<i + n))
            i += n
        }
        XCTAssertGreaterThan(overall.count, 50)
        XCTAssertEqual(overall, overall.sorted(), "progress never goes backwards")
        XCTAssertEqual(job.overall, 1)
        XCTAssertNil(job.error)
        XCTAssertEqual(job.planSummary?.contains("BPM"), true)
        XCTAssertEqual(job.finishedFile?.pathExtension, "mp3")
    }

    func testErrorEventIsShown() {
        let job = RenderJob(mode: .final)
        job.handle(["event": "error", "message": "Stopped: the planner went over the memory limit."])
        XCTAssertEqual(job.error, "Stopped: the planner went over the memory limit.")
    }
}
