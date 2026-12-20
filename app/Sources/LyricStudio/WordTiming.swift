import Foundation

/// When each lyric word is sung in a take (written by `engine.py words`, saved next to the take
/// as "<take>.words.json").
struct WordTiming: Codable, Equatable {
    struct Word: Codable, Equatable {
        var line: Int
        var index: Int
        var word: String
        var start: Double
        var end: Double
        var matched: Bool
        /// A (bracketed) ad-lib, only present when it was actually heard.
        var adlib: Bool?
        /// Sung by the AI but not in your lyrics (an added word, a repeated line).
        var extra: Bool?
        /// In your lyrics but the AI didn't sing it.
        var skipped: Bool?
        var isAdlib: Bool { adlib == true }
        var isExtra: Bool { extra == true }
        var isSkipped: Bool { skipped == true }
        /// Not part of the lyric line's flow: never pushed by a stretch.
        var isFixed: Bool { isAdlib || isExtra || isSkipped }
        /// What Whisper heard, when it differs from your lyric.
        var heard: String?
        /// Your pick for this word: "lyric" (your words) or "sung" (what the AI sang); nil = default.
        var use: String?
        /// 0–1, how sure the word timing is (newer files only). Under 0.6 = "not sure".
        var conf: Double? = nil
        /// true once the word's timing was fixed by hand: nothing may move it later.
        var locked: Bool? = nil
        /// The note it is sung on (MIDI number, may be fractional); nil when spoken or unclear.
        var note: Double? = nil
        /// true when the word start was moved onto the real start of its sound.
        var snapped: Bool? = nil

        /// Timing you can trust: fixed by hand, or measured with enough confidence.
        /// Files from before confidence existed have no `conf` and count as confirmed.
        var isConfirmed: Bool { locked == true || (conf ?? 1) >= 0.6 }
        var isLocked: Bool { locked == true }

        /// Does the AI's version differ from your lyric here? (a different word, left out, or added)
        var differs: Bool { isSkipped || isExtra || (heard != nil && !(heard ?? "").isEmpty) }
        /// The pick in effect: by default what was sung for left-out / added words, your spelling otherwise.
        var usesSung: Bool { use == "sung" || (use == nil && (isSkipped || isExtra)) }
        /// Shown in the karaoke line, TikToks and the exported lyrics?
        var isShown: Bool { isSkipped ? !usesSung : isExtra ? usesSung : true }
        var displayText: String { (use == "sung" && heard != nil) ? heard! : word }
    }

    var words: [Word]
    var lines: [String]
    var match_rate: Double
    var duration: Double
    var stems: [String: String]?
    var take: String
    /// Parts the AI re-sang (bake, redo) whose word timing is still the old take's: relearn them.
    var resung: [[Double]]?
    /// 0–1: share of sung words whose timing is confirmed (newer files only).
    var timing_score: Double? = nil
    /// Absolute path of the take's track folder (`.stems/<Take>/`), newer files only.
    var tracks: String? = nil

    /// Words that are really sung (a word the AI left out has no timing of its own).
    var sungIndices: [Int] { words.indices.filter { !words[$0].isSkipped } }
    /// How many sung words have confirmed timing, out of how many.
    var confirmedCount: (confirmed: Int, total: Int) {
        let sung = sungIndices
        return (sung.filter { words[$0].isConfirmed }.count, sung.count)
    }
    /// Does this file carry timing confidence at all? (older files don't)
    var hasConfidence: Bool { words.contains { $0.conf != nil || $0.locked != nil } || timing_score != nil }

    static func url(for take: URL) -> URL {
        take.deletingPathExtension().appendingPathExtension("words.json")
    }

    /// Writes the timing back (keeps your per-word picks with the take).
    func save(for take: URL) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted]
        if let d = try? enc.encode(self) { try? d.write(to: Self.url(for: take), options: .atomic) }
    }

    static func load(for take: URL) -> WordTiming? {
        guard let d = try? Data(contentsOf: url(for: take)) else { return nil }
        return try? JSONDecoder().decode(WordTiming.self, from: d)
    }

    func index(at time: Double) -> Int? {
        // last word that started at or before `time`, if we're still inside it (or its tail)
        var lo = 0, hi = words.count - 1, found: Int?
        while lo <= hi {
            let mid = (lo + hi) / 2
            if words[mid].start <= time { found = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        guard let i = found else { return nil }
        let next = i + 1 < words.count ? words[i + 1].start : duration
        return time < max(words[i].end, min(next, words[i].end + 0.25)) ? i : nil
    }
}

/// Word edits with "ripple": the beat never moves, so when a word gets longer the rest of its
/// line slides later and the change is soaked up by the next pause.
struct WordEdits: Equatable {
    struct Span: Equatable { var start: Double; var end: Double }

    let original: [Span]
    private(set) var spans: [Span]
    let duration: Double
    /// Words a stretch never pushes (ad-libs: often sung over the main line).
    let fixed: Set<Int>

    static let minWord = 0.08
    /// How far a lengthening may push later words before we say no (seconds of push left over
    /// after 12 words means there is no pause nearby to absorb it).
    static let maxRippleWords = 12

    init(_ timing: WordTiming) {
        original = timing.words.map { Span(start: $0.start, end: $0.end) }
        spans = original
        duration = timing.duration
        fixed = Set(timing.words.indices.filter { timing.words[$0].isFixed })
    }

    var changedIndices: [Int] {
        spans.indices.filter { abs(spans[$0].start - original[$0].start) > 1e-3 || abs(spans[$0].end - original[$0].end) > 1e-3 }
    }

    var hasChanges: Bool { !changedIndices.isEmpty }

    mutating func reset() { spans = original }

    /// Move word `i`'s end. Longer pushes following words until pauses absorb it; shorter just
    /// leaves a pause after the word. Returns false (and changes nothing) if it can't fit.
    @discardableResult
    mutating func setEnd(_ i: Int, to newEnd: Double) -> Bool {
        guard spans.indices.contains(i) else { return false }
        var s = spans
        s[i].end = max(newEnd, s[i].start + Self.minWord)
        // Each following word moves by however much the word before it now overlaps it;
        // the first pause big enough ends the ripple. Ad-libs (fixed) are skipped over.
        var prev = i
        var j = i + 1
        var moved = 0
        while j < s.count {
            if fixed.contains(j) { j += 1; continue }
            // words the singer already ran together (overlapping in the original) may keep that
            // overlap: only the extra overlap the edit made pushes the next word
            let allowed = max(0, original[prev].end - original[j].start)
            let overlap = s[prev].end - s[j].start - allowed
            if overlap <= 1e-9 { break }
            moved += 1
            if moved > Self.maxRippleWords { return false }
            s[j].start += overlap
            s[j].end += overlap
            prev = j
            j += 1
        }
        // only a word this edit moved can run off the end (a song whose last word already ends past `duration` stays editable)
        if s[prev].end > duration && s[prev].end > original[prev].end + 1e-9 { return false }
        spans = s
        return true
    }

    /// Move word `i`'s start (lengthen into the pause before it, or shorten). Never pushes the
    /// previous word.
    @discardableResult
    mutating func setStart(_ i: Int, to newStart: Double) -> Bool {
        guard spans.indices.contains(i) else { return false }
        let before = (0..<i).last { !fixed.contains($0) }
        let floor = before.map { spans[$0].end - max(0, original[$0].end - original[i].start) } ?? 0
        let start = min(max(newStart, floor), spans[i].end - Self.minWord)
        spans[i].start = start
        return true
    }

    /// Restore a saved span exactly (no ripple; the saved layer already contains it).
    mutating func setSpan(_ i: Int, start: Double, end: Double) {
        spans[i] = Span(start: start, end: end)
    }

    /// Edits for `engine.py wordedit` (only words that changed).
    var engineJSON: Data {
        let items = changedIndices.map { ["i": Double($0), "start": spans[$0].start, "end": spans[$0].end] }
        return (try? JSONSerialization.data(withJSONObject: items)) ?? Data("[]".utf8)
    }
}
