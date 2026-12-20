import Foundation

/// The take split into its tracks (vocal, drums, bass, music) and the ready-to-draw rows under each
/// lyric line. Written by `engine.py tracks split` next to the take, in `.stems/<Take>/`
/// (see docs/plan/09-track-layout.md). Every field is optional: a missing or odd key never stops a
/// file from loading, it just leaves that part out.

/// The beat grid: beat k is at `beatPhase + k * beat`, bar b starts at `barPhase + b * beatsPerBar * beat`.
struct BeatGrid: Equatable {
    var beat: Double
    var beatPhase: Double
    var barPhase: Double
    var beatsPerBar: Int

    init(beat: Double, beatPhase: Double, barPhase: Double, beatsPerBar: Int = 4) {
        self.beat = beat
        self.beatPhase = beatPhase
        self.barPhase = barPhase
        self.beatsPerBar = max(1, beatsPerBar)
    }

    var bar: Double { beat * Double(beatsPerBar) }

    /// The bar that holds time `t` (bar 0 starts at `barPhase`; a pickup before it is bar -1).
    func barIndex(at t: Double) -> Int { Int(((t - barPhase) / bar).rounded(.down)) }

    func barStart(_ b: Int) -> Double { barPhase + Double(b) * bar }
}

/// tracks.json: what is in the track folder, and the beat grid.
struct TrackInfo: Decodable, Equatable {
    var version: Int?
    var take: String?
    var sampleRate: Double?
    var duration: Double?
    /// Row name ("vocals", "drums", "bass", "music") -> file name in the track folder.
    var tracks: [String: String]
    var bpm: Double?
    var beat: Double?
    var beatPhase: Double?
    var barPhase: Double?
    var beatsPerBar: Double?
    var residualDB: Double?
    var resung: Bool?

    enum CodingKeys: String, CodingKey {
        case version, take, sample_rate, duration, tracks, bpm, beat, beat_phase, bar_phase, beats_per_bar, residual_db, resung
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try? c.decodeIfPresent(Int.self, forKey: .version)
        take = try? c.decodeIfPresent(String.self, forKey: .take)
        sampleRate = try? c.decodeIfPresent(Double.self, forKey: .sample_rate)
        duration = try? c.decodeIfPresent(Double.self, forKey: .duration)
        tracks = (try? c.decodeIfPresent([String: String].self, forKey: .tracks)) ?? [:]
        bpm = try? c.decodeIfPresent(Double.self, forKey: .bpm)
        beat = try? c.decodeIfPresent(Double.self, forKey: .beat)
        beatPhase = try? c.decodeIfPresent(Double.self, forKey: .beat_phase)
        barPhase = try? c.decodeIfPresent(Double.self, forKey: .bar_phase)
        beatsPerBar = try? c.decodeIfPresent(Double.self, forKey: .beats_per_bar)
        residualDB = try? c.decodeIfPresent(Double.self, forKey: .residual_db)
        resung = try? c.decodeIfPresent(Bool.self, forKey: .resung)
    }

    /// The beat grid, or nil when the tempo is unknown (then the rows are drawn in seconds).
    var grid: BeatGrid? {
        guard let bpm, bpm > 0 else { return nil }
        let b = (beat ?? 0) > 0 ? beat! : 60 / bpm
        let beatP = beatPhase ?? barPhase ?? 0
        let barP = barPhase ?? beatP
        let per = Int((beatsPerBar ?? 4).rounded())
        return BeatGrid(beat: b, beatPhase: beatP, barPhase: barP, beatsPerBar: per > 0 ? per : 4)
    }
}

/// rows.json: the data drawn in the rows under each line.
struct TrackRows: Decodable, Equatable {
    /// A drum hit: kind is "kick", "snare" or "hat"; level 0–1.
    struct Hit: Decodable, Equatable {
        var t: Double
        var kind: String
        var level: Double

        init(t: Double, kind: String, level: Double) { self.t = t; self.kind = kind; self.level = level }

        enum CodingKeys: String, CodingKey { case t, kind, level }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            t = (try? c.decodeIfPresent(Double.self, forKey: .t)) ?? -1
            kind = (try? c.decodeIfPresent(String.self, forKey: .kind)) ?? "hat"
            level = (try? c.decodeIfPresent(Double.self, forKey: .level)) ?? 1
        }
    }

    /// A note from start to end (MIDI number: 60 = middle C, may be fractional).
    struct Note: Decodable, Equatable {
        var start: Double
        var end: Double
        var midi: Double

        init(start: Double, end: Double, midi: Double) { self.start = start; self.end = end; self.midi = midi }

        enum CodingKeys: String, CodingKey { case start, end, midi }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            start = (try? c.decodeIfPresent(Double.self, forKey: .start)) ?? -1
            end = (try? c.decodeIfPresent(Double.self, forKey: .end)) ?? -1
            midi = (try? c.decodeIfPresent(Double.self, forKey: .midi)) ?? 0
        }
    }

    var version: Int?
    /// Seconds between two envelope samples.
    var hop: Double
    /// Peak level 0–1 every `hop` seconds, per track ("vocals", "drums", "bass", "music").
    var env: [String: [Double]]
    var drums: [Hit]
    var bass: [Note]
    var melody: [Note]

    init(hop: Double = 0.02, env: [String: [Double]] = [:], drums: [Hit] = [], bass: [Note] = [], melody: [Note] = []) {
        version = 1
        self.hop = hop
        self.env = env
        self.drums = drums
        self.bass = bass
        self.melody = melody
    }

    enum CodingKeys: String, CodingKey { case version, hop, env, drums, bass, melody }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try? c.decodeIfPresent(Int.self, forKey: .version)
        let h = (try? c.decodeIfPresent(Double.self, forKey: .hop)) ?? 0.02
        hop = h > 0 ? h : 0.02
        env = (try? c.decodeIfPresent([String: [Double]].self, forKey: .env)) ?? [:]
        let hits = (try? c.decodeIfPresent([Hit].self, forKey: .drums)) ?? []
        drums = hits.filter { $0.t >= 0 }
        let b = (try? c.decodeIfPresent([Note].self, forKey: .bass)) ?? []
        bass = b.filter { $0.start >= 0 && $0.end > $0.start }
        let m = (try? c.decodeIfPresent([Note].self, forKey: .melody)) ?? []
        melody = m.filter { $0.start >= 0 && $0.end > $0.start }
    }
}

/// lines/lines.json: the takes of each re-sung lyric line.
struct LineTakes: Decodable, Equatable {
    struct Take: Decodable, Equatable, Identifiable {
        var id: String
        var file: String?
        var seed: Int?
        /// 0–1 (words right, fit, on the beat); higher is better.
        var score: Double?
        var wordsRight: Int?
        var words: Int?
        /// What the checker heard.
        var heard: String?
        var made: String?

        init(id: String, score: Double? = nil, wordsRight: Int? = nil, words: Int? = nil) {
            self.id = id
            self.score = score
            self.wordsRight = wordsRight
            self.words = words
        }

        enum CodingKeys: String, CodingKey { case id, file, seed, score, words_right, words, heard, made }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? "original"
            file = try? c.decodeIfPresent(String.self, forKey: .file)
            seed = try? c.decodeIfPresent(Int.self, forKey: .seed)
            score = try? c.decodeIfPresent(Double.self, forKey: .score)
            wordsRight = try? c.decodeIfPresent(Int.self, forKey: .words_right)
            words = try? c.decodeIfPresent(Int.self, forKey: .words)
            heard = try? c.decodeIfPresent(String.self, forKey: .heard)
            made = try? c.decodeIfPresent(String.self, forKey: .made)
        }

        var isOriginal: Bool { id == "original" }
    }

    struct Entry: Decodable, Equatable {
        /// The take in use ("original" or "t1", "t2"…).
        var active: String
        var start: Double?
        var end: Double?
        var takes: [Take]

        init(active: String = "original", start: Double? = nil, end: Double? = nil, takes: [Take] = []) {
            self.active = active
            self.start = start
            self.end = end
            self.takes = takes
        }

        enum CodingKeys: String, CodingKey { case active, start, end, takes }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            active = (try? c.decodeIfPresent(String.self, forKey: .active)) ?? "original"
            start = try? c.decodeIfPresent(Double.self, forKey: .start)
            end = try? c.decodeIfPresent(Double.self, forKey: .end)
            takes = (try? c.decodeIfPresent([Take].self, forKey: .takes)) ?? []
        }

        /// The takes to list: always with the original first, even when the file leaves it out.
        var listed: [Take] {
            var out = takes
            if !out.contains(where: { $0.isOriginal }) { out.insert(Take(id: "original"), at: 0) }
            return out
        }
    }

    var version: Int?
    /// Lyric line number (as in words.json, counted from 0) -> its takes.
    var lines: [Int: Entry]

    init(lines: [Int: Entry] = [:]) {
        version = 1
        self.lines = lines
    }

    enum CodingKeys: String, CodingKey { case version, lines }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try? c.decodeIfPresent(Int.self, forKey: .version)
        let raw = (try? c.decodeIfPresent([String: Entry].self, forKey: .lines)) ?? [:]
        var out: [Int: Entry] = [:]
        for (k, v) in raw {
            if let n = Int(k.trimmingCharacters(in: .whitespaces)) { out[n] = v }
        }
        lines = out
    }

    /// How many takes line `line` has (1 = only the original).
    func count(for line: Int) -> Int {
        guard let e = lines[line] else { return 1 }
        return max(1, e.listed.count)
    }
}

/// Where a take's track files live: `<renders>/.stems/<take name>/`, the same folder the word
/// finder already splits the vocal into.
enum TrackFiles {
    static func folder(for take: URL, timing: WordTiming? = nil) -> URL {
        if let p = timing?.tracks, !p.isEmpty, FileManager.default.fileExists(atPath: p) {
            return URL(fileURLWithPath: p, isDirectory: true)
        }
        return take.deletingLastPathComponent()
            .appendingPathComponent(".stems", isDirectory: true)
            .appendingPathComponent(take.deletingPathExtension().lastPathComponent, isDirectory: true)
    }

    static func tracksURL(for take: URL, timing: WordTiming? = nil) -> URL {
        folder(for: take, timing: timing).appendingPathComponent("tracks.json")
    }

    static func rowsURL(for take: URL, timing: WordTiming? = nil) -> URL {
        folder(for: take, timing: timing).appendingPathComponent("rows.json")
    }

    static func linesURL(for take: URL, timing: WordTiming? = nil) -> URL {
        folder(for: take, timing: timing).appendingPathComponent("lines", isDirectory: true).appendingPathComponent("lines.json")
    }

    /// Both tracks.json and rows.json are there.
    static func hasTracks(for take: URL, timing: WordTiming? = nil) -> Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: tracksURL(for: take, timing: timing).path)
            && fm.fileExists(atPath: rowsURL(for: take, timing: timing).path)
    }

    static func decodeInfo(_ data: Data) -> TrackInfo? { try? JSONDecoder().decode(TrackInfo.self, from: data) }
    static func decodeRows(_ data: Data) -> TrackRows? { try? JSONDecoder().decode(TrackRows.self, from: data) }
    static func decodeLines(_ data: Data) -> LineTakes? { try? JSONDecoder().decode(LineTakes.self, from: data) }

    static func loadInfo(for take: URL, timing: WordTiming? = nil) -> TrackInfo? {
        guard let d = try? Data(contentsOf: tracksURL(for: take, timing: timing)) else { return nil }
        return decodeInfo(d)
    }

    static func loadRows(for take: URL, timing: WordTiming? = nil) -> TrackRows? {
        guard let d = try? Data(contentsOf: rowsURL(for: take, timing: timing)) else { return nil }
        return decodeRows(d)
    }

    static func loadLines(for take: URL, timing: WordTiming? = nil) -> LineTakes? {
        guard let d = try? Data(contentsOf: linesURL(for: take, timing: timing)) else { return nil }
        return decodeLines(d)
    }
}
