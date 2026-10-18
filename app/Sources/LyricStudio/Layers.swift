import Foundation

/// A sound placed on a take as a switchable layer (same knobs as the sound editor).
struct SoundLayer: Codable, Identifiable, Equatable {
    var id = UUID()
    var kind: String          // engine sound name: kick, hihat, bassdrop, ...
    var rhythm: String        // "one" or a pattern name (8ths, trap-rolls, ...)
    var bars: Int
    var bpm: Double
    var swing: Double
    var at: Double            // seconds (a riser *ends* here)
    var pitch: Double
    var length: Double
    var drop: Double
    var punch: Double
    var drive: Double
    var gain: Double
    var enabled = true
    /// Words for the AI blend ("crisp trap hi-hats playing 8ths").
    var describe: String

    var title: String {
        let name = SoundEditorView.Kind(rawValue: kind)?.title ?? kind
        let pattern = rhythm == "one" ? "" : " · \(SoundEditorView.Rhythm(rawValue: rhythm)?.title ?? rhythm) ×\(bars)"
        return name + pattern
    }

    var engineSpec: [String: Any] {
        ["kind": kind, "rhythm": rhythm, "bars": bars, "bpm": bpm, "swing": swing, "at": at,
         "pitch": pitch, "length": length, "drop": drop, "punch": punch, "drive": drive, "gain": gain]
    }
}

/// A take's stack of rough changes, like layers in Photoshop: word edits plus any number of sound
/// layers, each switchable. Saved next to the take as "<take>.layers.json".
struct LayerStack: Codable, Equatable {
    struct WordChange: Codable, Equatable {
        var i: Int
        var start: Double
        var end: Double
        /// The word you dragged that caused this change (words it pushed share its group).
        var group: Int?
    }

    /// Word changes that are switched on (in the mix and on the timeline).
    var words: [WordChange] = []
    /// Word-edit layers that are switched off, kept so they can come back.
    var hiddenWords: [WordChange] = []
    var wordsEnabled = true
    var sounds: [SoundLayer] = []

    init() {}

    init(from decoder: Decoder) throws {  // tolerate older files without newer keys
        let c = try decoder.container(keyedBy: CodingKeys.self)
        words = try c.decodeIfPresent([WordChange].self, forKey: .words) ?? []
        hiddenWords = try c.decodeIfPresent([WordChange].self, forKey: .hiddenWords) ?? []
        wordsEnabled = try c.decodeIfPresent(Bool.self, forKey: .wordsEnabled) ?? true
        sounds = try c.decodeIfPresent([SoundLayer].self, forKey: .sounds) ?? []
    }

    /// One layer per word you edited: (group word index, its changes, visible?), in song order.
    var wordLayers: [(group: Int, changes: [WordChange], visible: Bool)] {
        func groups(_ list: [WordChange], visible: Bool) -> [(Int, [WordChange], Bool)] {
            Dictionary(grouping: list) { $0.group ?? $0.i }.map { ($0.key, $0.value.sorted { $0.i < $1.i }, visible) }
        }
        return (groups(words, visible: true) + groups(hiddenWords, visible: false)).sorted { $0.0 < $1.0 }
            .map { (group: $0.0, changes: $0.1, visible: $0.2) }
    }

    static func url(for take: URL) -> URL {
        take.deletingPathExtension().appendingPathExtension("layers.json")
    }

    static func load(for take: URL) -> LayerStack {
        guard let d = try? Data(contentsOf: url(for: take)),
              let s = try? JSONDecoder().decode(LayerStack.self, from: d) else { return LayerStack() }
        return s
    }

    func save(for take: URL) {
        let u = Self.url(for: take)
        if isEmpty { try? FileManager.default.removeItem(at: u); return }
        if let d = try? JSONEncoder().encode(self) { try? d.write(to: u) }
    }

    var isEmpty: Bool { words.isEmpty && hiddenWords.isEmpty && sounds.isEmpty }

    /// Something audible would change if we composed now.
    var hasActiveChanges: Bool { (wordsEnabled && !words.isEmpty) || sounds.contains { $0.enabled } }

    /// JSON for `engine.py compose` / `bake` (only enabled layers).
    func engineSpec(take: URL, timing: URL?, plan: URL?) -> Data {
        var spec: [String: Any] = ["take": take.path]
        if wordsEnabled, !words.isEmpty, let timing {
            spec["timing"] = timing.path
            spec["words"] = words.map { ["i": $0.i, "start": $0.start, "end": $0.end] }
        }
        spec["sounds"] = sounds.filter(\.enabled).map(\.engineSpec)
        if let plan { spec["plan"] = plan.path }
        spec["describe"] = sounds.filter(\.enabled).map(\.describe).joined(separator: ", ")
        return (try? JSONSerialization.data(withJSONObject: spec, options: [.prettyPrinted])) ?? Data()
    }
}

extension WordEdits {
    /// Changed words as word-edit layers; `groupOf` says which dragged word caused each change.
    func layerChanges(groupOf: [Int: Int]) -> [LayerStack.WordChange] {
        changedIndices.map { .init(i: $0, start: spans[$0].start, end: spans[$0].end, group: groupOf[$0] ?? $0) }
    }

    /// Put words back to where they were sung originally.
    mutating func revert(_ indices: [Int]) {
        for i in indices where i < spans.count { setSpan(i, start: original[i].start, end: original[i].end) }
    }

    /// Re-apply a saved word-edit layer.
    mutating func apply(_ changes: [LayerStack.WordChange]) {
        for c in changes where c.i < spans.count { setSpan(c.i, start: c.start, end: c.end) }
    }
}
