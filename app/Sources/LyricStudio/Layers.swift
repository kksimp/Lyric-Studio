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
    /// Optional total length (e.g. until the next verse) and fades, in seconds.
    var span: Double? = nil
    var fadeIn: Double? = nil
    var fadeOut: Double? = nil
    /// Beats into the song's bar where the pattern starts, so it locks to the real downbeats.
    var phaseBeats: Double? = nil

    var title: String {
        let name = SoundEditorView.Kind(rawValue: kind)?.title ?? kind
        let pattern = rhythm == "one" ? "" : " · \(SoundEditorView.Rhythm(rawValue: rhythm)?.title ?? rhythm) ×\(bars)"
        return name + pattern
    }

    var engineSpec: [String: Any] {
        var d: [String: Any] = ["kind": kind, "rhythm": rhythm, "bars": bars, "bpm": bpm, "swing": swing, "at": at,
                                "pitch": pitch, "length": length, "drop": drop, "punch": punch, "drive": drive, "gain": gain]
        if let span { d["span"] = span }
        if let fadeIn { d["fade_in"] = fadeIn }
        if let fadeOut { d["fade_out"] = fadeOut }
        if let phaseBeats { d["phase_beats"] = phaseBeats }
        return d
    }
}

/// A vocal effect on a time range of the separated vocal (reverb, echo, double, backup vocals).
struct VocalFXLayer: Codable, Identifiable, Equatable {
    enum Kind: String, Codable, CaseIterable, Identifiable {
        case reverb, echo, double, backup, aiBackup, radio, vocalGain
        case autotune, stutter, swell, pan, tone
        case beatMute, filterSweep, tapeStop, fadeIn, fadeOut, beatPump, volume
        var id: String { rawValue }
        static let vocal: [Kind] = [.reverb, .echo, .double, .aiBackup, .backup, .autotune, .stutter, .swell, .pan, .tone,
                                    .radio, .vocalGain]
        static let song: [Kind] = [.beatMute, .filterSweep, .beatPump, .volume, .tapeStop, .fadeIn, .fadeOut]
        var isSong: Bool { Kind.song.contains(self) }
        var title: String {
            ["reverb": "Reverb", "echo": "Echo", "double": "Double", "backup": "Quick backup (robotic)", "aiBackup": "AI backup vocals",
             "radio": "Radio voice", "vocalGain": "Vocal volume", "beatMute": "Beat drop-out", "filterSweep": "Filter build-up",
             "tapeStop": "Tape stop", "fadeIn": "Fade in", "fadeOut": "Fade out", "autotune": "Auto-tune",
             "stutter": "Stutter", "swell": "Swell (reverse reverb)", "pan": "Pan", "tone": "Vocal tone",
             "beatPump": "Beat pump", "volume": "Song volume"][rawValue]!
        }
        /// The engine's name for it.
        var engineName: String {
            ["vocalGain": "vocal_gain", "beatMute": "beat_mute", "filterSweep": "filter_sweep", "tapeStop": "tape_stop",
             "fadeIn": "fade_in", "fadeOut": "fade_out", "beatPump": "beat_pump"][rawValue] ?? rawValue
        }
        var help: String {
            switch self {
            case .reverb: return "Puts the vocal in a room or hall."
            case .echo: return "Repeats that bounce left and right, on the beat. Add Wash for reverb on the repeats."
            case .double: return "Two slightly different copies left and right: a thicker, wider vocal."
            case .backup: return "Quick harmony copies of your vocal, pitched up or down (can sound a bit robotic)."
            case .aiBackup: return "The AI sings real backing vocals for this part (base model, about a minute to make)."
            case .radio: return "Thin telephone / radio voice on this part."
            case .vocalGain: return "Turn the vocal up or down here (the beat stays the same)."
            case .beatMute: return "The beat drops out and leaves just the vocal, e.g. right before a drop."
            case .filterSweep: return "The beat starts muffled and opens up across the range: a build-up into the next part."
            case .tapeStop: return "Everything slows down to a stop, ending at the end of the range."
            case .fadeIn: return "The song fades in over the range (silent before it)."
            case .fadeOut: return "The song fades out over the range (silent after it)."
            case .autotune: return "Snaps the vocal onto the song's key. Hard = the robotic T-Pain sound, soft = natural pitch fixing."
            case .stutter: return "Repeats the first slice of the range on the beat: “s-s-s-stop”."
            case .swell: return "A reverse-reverb rush that builds up into the start of the range."
            case .pan: return "Moves the vocal left or right, or sweeps it side to side."
            case .tone: return "More or less bass and treble on the vocal (warmer or brighter)."
            case .beatPump: return "The beat ducks on every beat and swells back (sidechain pumping); the vocal stays steady."
            case .volume: return "Turns the whole song, or just the beat, up or down here."
            }
        }
        var describe: String {
            ["reverb": "vocal reverb", "echo": "vocal delay echoes", "double": "doubled vocals", "backup": "backing vocal harmonies",
             "aiBackup": "backing vocal harmonies"][rawValue] ?? ""
        }
    }

    var id = UUID()
    var kind: Kind
    var start: Double
    var end: Double
    var amount: Double = -8          // wet level vs the dry vocal, dB
    var size: Double = 0.5           // reverb
    var note: String = "8th"         // echo: 8th | quarter
    var feedback: Double = 0.45      // echo
    var wash: Double? = nil          // echo: reverb on the repeats (0..1)
    var delayMs: Double? = nil       // echo: free delay in ms (nil = tempo-synced `note`)
    var fromHz: Double? = nil        // filter build-up
    var toHz: Double? = nil
    var interval: String = "third-up" // backup
    var bpm: Double = 90
    var strength: Double? = nil      // auto-tune: 0 natural ... 1 hard
    var position: Double? = nil      // pan: -1 left ... +1 right
    var autoPan: Bool? = nil         // pan: sweep side to side
    var bass: Double? = nil          // tone, dB
    var treble: Double? = nil        // tone, dB
    var part: String? = nil          // song volume: "all" or "beat"
    var enabled = true
    /// AI harmonies: the generated vocal stem and the range it was made for.
    var stemPath: String?
    var stemStart: Double?
    var stemEnd: Double?
    /// Just these spots (e.g. every time a word is sung) instead of start...end.
    var ranges: [[Double]]?
    /// "every “shit”" (what the spots are, for the layer list)
    var target: String?
    var stemRanges: [[Double]]?

    /// The generated harmonies still match the chosen range.
    var stemIsCurrent: Bool {
        guard let p = stemPath, FileManager.default.fileExists(atPath: p) else { return false }
        if let ranges { return stemRanges == ranges }
        guard let a = stemStart, let b = stemEnd else { return false }
        return abs(a - start) < 0.05 && abs(b - end) < 0.05
    }

    /// The stretches of song this effect covers.
    var spans: [ClosedRange<Double>] {
        if let ranges, !ranges.isEmpty { return ranges.compactMap { $0.count >= 2 ? $0[0]...max($0[0], $0[1]) : nil } }
        return [start...max(start, end)]
    }

    static let intervals: [(String, String)] = [("third-up", "3rd above"), ("fifth-up", "5th above"),
                                                ("octave-up", "Octave above"), ("third-down", "3rd below"),
                                                ("octave-down", "Octave below")]

    var title: String { kind.title }

    var engineSpec: [String: Any] {
        if kind == .aiBackup {
            var d: [String: Any] = ["kind": "stem", "path": stemPath ?? "", "offset": ranges != nil ? 0 : (stemStart ?? start), "amount": amount]
            if let ranges { d["ranges"] = ranges }
            return d
        }
        var d: [String: Any] = ["kind": kind.engineName, "start": start, "end": end, "amount": amount]
        if let ranges { d["ranges"] = ranges }
        switch kind {
        case .reverb: d["size"] = size
        case .echo:
            d["note"] = note; d["feedback"] = feedback; d["bpm"] = bpm
            if let wash { d["wash"] = wash }
            if let delayMs { d["delay_ms"] = delayMs }
        case .backup: d["interval"] = interval
        case .vocalGain: d["gain_db"] = amount
        case .beatMute: d["depth"] = amount
        case .filterSweep: d["from_hz"] = fromHz ?? 300; d["to_hz"] = toHz ?? 18000
        case .autotune: d["strength"] = strength ?? 0.8
        case .stutter: d["note"] = note; d["bpm"] = bpm
        case .swell: d["size"] = size
        case .pan:
            d["position"] = position ?? -0.6; d["auto"] = autoPan ?? false; d["bpm"] = bpm
            if autoPan == true { d["note"] = note }
        case .tone: d["bass"] = bass ?? 0; d["treble"] = treble ?? 0
        case .beatPump: d["depth"] = amount; d["bpm"] = bpm
        case .volume: d["gain_db"] = amount; d["part"] = part ?? "all"
        case .double, .aiBackup, .radio, .tapeStop, .fadeIn, .fadeOut: break
        }
        return d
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
    var vocalFX: [VocalFXLayer] = []

    init() {}

    init(from decoder: Decoder) throws {  // tolerate older files without newer keys
        let c = try decoder.container(keyedBy: CodingKeys.self)
        words = try c.decodeIfPresent([WordChange].self, forKey: .words) ?? []
        hiddenWords = try c.decodeIfPresent([WordChange].self, forKey: .hiddenWords) ?? []
        wordsEnabled = try c.decodeIfPresent(Bool.self, forKey: .wordsEnabled) ?? true
        sounds = try c.decodeIfPresent([SoundLayer].self, forKey: .sounds) ?? []
        vocalFX = try c.decodeIfPresent([VocalFXLayer].self, forKey: .vocalFX) ?? []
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
        if let d = try? JSONEncoder().encode(self) { try? d.write(to: u, options: .atomic) }
    }

    var isEmpty: Bool { words.isEmpty && hiddenWords.isEmpty && sounds.isEmpty && vocalFX.isEmpty }

    /// Something audible would change if we composed now.
    var hasActiveChanges: Bool {
        (wordsEnabled && !words.isEmpty) || sounds.contains { $0.enabled } || vocalFX.contains { $0.enabled }
    }

    /// JSON for `engine.py compose` / `bake` (only enabled layers).
    func engineSpec(take: URL, timing: URL?, plan: URL?) -> Data {
        var spec: [String: Any] = ["take": take.path]
        if wordsEnabled, !words.isEmpty, let timing {
            spec["timing"] = timing.path
            spec["words"] = words.map { ["i": $0.i, "start": $0.start, "end": $0.end] }
        }
        spec["sounds"] = sounds.filter(\.enabled).map(\.engineSpec)
        let on = vocalFX.filter { $0.enabled && ($0.kind != .aiBackup || $0.stemIsCurrent) }
        spec["vocal_fx"] = on.filter { !$0.kind.isSong }.map(\.engineSpec)
        spec["song_fx"] = on.filter { $0.kind.isSong }.map(\.engineSpec)
        spec["stems_dir"] = take.deletingLastPathComponent().appendingPathComponent(".stems").path
        if let plan { spec["plan"] = plan.path }
        spec["describe"] = (sounds.filter(\.enabled).map(\.describe) + vocalFX.filter(\.enabled).map(\.kind.describe))
            .joined(separator: ", ")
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
