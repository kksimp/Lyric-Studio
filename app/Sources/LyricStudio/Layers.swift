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
    }

    var words: [WordChange] = []
    var wordsEnabled = true
    var sounds: [SoundLayer] = []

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

    var isEmpty: Bool { words.isEmpty && sounds.isEmpty }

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
    /// Changed words as a word-edit layer.
    var layerChanges: [LayerStack.WordChange] {
        changedIndices.map { .init(i: $0, start: spans[$0].start, end: spans[$0].end) }
    }

    /// Re-apply a saved word-edit layer.
    mutating func apply(_ changes: [LayerStack.WordChange]) {
        for c in changes where c.i < spans.count { setSpan(c.i, start: c.start, end: c.end) }
    }
}
