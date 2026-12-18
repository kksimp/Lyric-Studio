import XCTest
@testable import LyricStudio

final class ProfileTests: XCTestCase {
    func testMergePutsProfileFirstWithoutRepeats() {
        let p = SoundProfile(name: "Rap mix", style: "heavy bass, dark, trap hi-hats")
        XCTAssertEqual(SoundProfile.merged(profile: p, song: "Dark, piano"), "heavy bass, dark, trap hi-hats, piano")
    }

    func testAvoidWordsAreDropped() {
        let p = SoundProfile(name: "Rock", style: "distorted guitar", avoid: "acoustic guitar")
        XCTAssertEqual(SoundProfile.merged(profile: p, song: "acoustic guitar, anthemic"), "distorted guitar, anthemic")
    }

    func testNoProfileKeepsSongStyle() {
        XCTAssertEqual(SoundProfile.merged(profile: nil, song: "pop, 808"), "pop, 808")
    }

    func testFileNameIsSafe() {
        XCTAssertEqual(ProfileStore.fileName("Rap/Rock: mix"), "Rap-Rock- mix.json")
    }

    func testCodableRoundTrip() throws {
        var p = SoundProfile(name: "Kaleb's pop mix", style: "bright synths", bpm: 120)
        p.measured = [.init(file: "demo", words: ["sung vocals"], bpm: 120, key: "C major", delivery: "sung vocals")]
        let back = try JSONDecoder().decode(SoundProfile.self, from: JSONEncoder().encode(p))
        XCTAssertEqual(back, p)
    }
}
