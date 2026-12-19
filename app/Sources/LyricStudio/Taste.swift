import Foundation
import Observation

/// One thing you did with a take that says something about your taste.
struct TasteEvent: Codable, Equatable {
    enum Signal: String, Codable {
        case liked, disliked, cleared   // thumbs up / down / taken back (the latest one counts)
        case edited                     // opened in Edit mix
        case released                   // opened Export & release
        case trashed                    // moved to the Trash
    }

    var date = Date()
    /// The take's file name without extension ("Final 2026-10-18 21.04.53").
    var take: String
    var song: String
    /// The style words the take was made with.
    var style: String
    var bpm: Int?
    var key: String?
    var signal: Signal
}

/// What your taste looks like so far: style phrases you keep going back to, ones you skip, and the
/// tempo you like. Ratings weigh most, then releasing, editing and deleting takes.
struct TasteProfile: Equatable {
    var liked: [String] = []
    var disliked: [String] = []
    var bpm: Int?
    /// Takes with any signal at all.
    var takes = 0
}

/// The taste index: a small log of keep/skip/thumbs per take, in "<Lyric Studio>/Taste.json".
/// It only ever suggests style words you typed yourself (never anything that looks like a name).
@Observable
final class TasteStore {
    static let shared = TasteStore()

    private(set) var events: [TasteEvent] = []
    @ObservationIgnored private let file: URL?

    /// `file: nil` keeps it in memory only (tests).
    init(file: URL? = Library.shared.folder.deletingLastPathComponent().appendingPathComponent("Taste.json")) {
        self.file = file
        if let file, let d = try? Data(contentsOf: file), let e = try? JSONDecoder().decode([TasteEvent].self, from: d) {
            events = e
        }
    }

    func record(_ e: TasteEvent) {
        events.append(e)
        if events.count > 5000 { events.removeFirst(events.count - 5000) }
        guard let file else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(events) { try? d.write(to: file, options: .atomic) }
    }

    /// Record `signal` for a take, reading the style, tempo and key it was really made with from its
    /// plan (falls back to the song's style box).
    func record(_ signal: TasteEvent.Signal, take: URL, song: Song) {
        let plan = Self.plan(for: take)
        // "style" = the words you typed (newer takes); "caption" may be the planner's rewrite of them
        let style = [plan["style"], plan["caption"]].compactMap { $0 as? String }.first { !$0.isEmpty } ?? song.file.style
        let bpm = (plan["bpm"] as? Int) ?? (plan["bpm"] as? Double).map { Int($0) }
        record(TasteEvent(take: take.deletingPathExtension().lastPathComponent, song: song.file.title, style: style,
                          bpm: (bpm ?? 0) > 0 ? bpm : nil, key: (plan["keyscale"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                          signal: signal))
    }

    /// Thumbs up/down currently on a take (nil = none).
    func rating(of take: URL) -> TasteEvent.Signal? {
        Self.rating(of: take.deletingPathExtension().lastPathComponent, in: events)
    }

    var profile: TasteProfile { Self.profile(events) }

    // MARK: The index itself (pure, tested)

    static func rating(of take: String, in events: [TasteEvent]) -> TasteEvent.Signal? {
        let last = events.last { $0.take == take && [.liked, .disliked, .cleared].contains($0.signal) }
        return last?.signal == .cleared ? nil : last?.signal
    }

    /// How much one take says, from everything you did with it: its latest rating (±3), released
    /// (+2), edited (+1), trashed (−1.5). Each kind of signal counts once per take.
    static func weight(of take: String, in events: [TasteEvent]) -> Double {
        let mine = events.filter { $0.take == take }
        var w = 0.0
        switch rating(of: take, in: events) {
        case .liked?: w += 3
        case .disliked?: w -= 3
        default: break
        }
        if mine.contains(where: { $0.signal == .released }) { w += 2 }
        if mine.contains(where: { $0.signal == .edited }) { w += 1 }
        if mine.contains(where: { $0.signal == .trashed }) { w -= 1.5 }
        return w
    }

    static func profile(_ events: [TasteEvent]) -> TasteProfile {
        var takes: [String: TasteEvent] = [:]   // take -> its latest event (for style, bpm)
        for e in events { takes[e.take] = e }
        var score: [String: Double] = [:]
        var shown: [String: String] = [:]
        var bpmSum = 0.0, bpmWeight = 0.0
        for (take, e) in takes {
            let w = weight(of: take, in: events)
            guard w != 0 else { continue }
            for p in phrases(e.style) {
                let k = p.lowercased()
                score[k, default: 0] += w
                if shown[k] == nil { shown[k] = p }
            }
            if w > 0, let b = e.bpm { bpmSum += Double(b) * w; bpmWeight += w }
        }
        let ranked = score.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
        return TasteProfile(liked: ranked.filter { $0.value >= 2 }.map { shown[$0.key] ?? $0.key },
                            disliked: ranked.reversed().filter { $0.value <= -2 }.map { shown[$0.key] ?? $0.key },
                            bpm: bpmWeight > 0 ? Int((bpmSum / bpmWeight).rounded()) : nil,
                            takes: takes.keys.filter { weight(of: $0, in: events) != 0 }.count)
    }

    /// Style text -> phrases ("punchy 808s", "distorted guitar"). Leaves out tempos (the tempo is
    /// tracked on its own) and anything that looks like an artist or song name.
    static func phrases(_ style: String) -> [String] {
        style.split(whereSeparator: { ",;\n".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "  ", with: " ") }
            .filter { p in
                let l = p.lowercased()
                guard !p.isEmpty, p.count <= 60 else { return false }
                if l.range(of: #"^\d+\s*bpm$"#, options: .regularExpression) != nil { return false }
                if ["style of", "like ", "type beat", "inspired by", "in the vein", " feat", "ft."].contains(where: { l.contains($0) }) {
                    return false
                }
                // a capital letter after the first word usually means a name
                return !p.split(separator: " ").dropFirst().contains { $0.first?.isUppercase == true }
            }
    }

    /// Up to `limit` liked phrases that aren't in `style` yet: what the style box offers to add.
    static func suggestions(_ profile: TasteProfile, for style: String, limit: Int = 4) -> [String] {
        let have = Set(phrases(style).map { $0.lowercased() })
        return Array(profile.liked.filter { !have.contains($0.lowercased()) }.prefix(limit))
    }

    static func plan(for take: URL) -> [String: Any] {
        let dir = take.deletingLastPathComponent()
        var name = take.deletingPathExtension().lastPathComponent
        for _ in 0..<8 {   // "Final … + layers (AI blend)" -> its source take's plan
            if let d = try? Data(contentsOf: dir.appendingPathComponent(name + ".plan.json")),
               let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] { return o }
            guard let r = name.range(of: " + ", options: .backwards) else { break }
            name = String(name[..<r.lowerBound])
        }
        return [:]
    }
}
