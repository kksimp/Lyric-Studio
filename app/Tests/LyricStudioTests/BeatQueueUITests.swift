import XCTest
@testable import LyricStudio

final class BeatQueueUITests: XCTestCase {
    func testProgressNeverGoesBackwardsOrPastOne() {
        let job = RenderJob(mode: .final)
        job.handle(["event": "progress", "overall": 0.6, "message": "a"])
        job.handle(["event": "progress", "overall": 0.2, "message": "retry"])
        XCTAssertEqual(job.overall, 0.6)
        job.handle(["event": "progress", "overall": 1.7])
        XCTAssertEqual(job.overall, 1)
    }

    func testVoiceFolderNameIsSafe() {
        XCTAssertEqual(VoiceView.folderName(for: ""), "My voice")
        XCTAssertEqual(VoiceView.folderName(for: ".."), "My voice")
        XCTAssertEqual(VoiceView.folderName(for: " a/b "), "a-b")
        XCTAssertEqual(VoiceView.folderName(for: "Kaleb"), "Kaleb")
    }
}
