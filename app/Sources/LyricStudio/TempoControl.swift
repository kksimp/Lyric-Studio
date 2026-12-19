import SwiftUI

// MARK: - Pure logic (tested in TempoControlTests)

enum TempoLogic {
    /// What the BPM box takes: "92" -> 92, "" or "auto" -> 0 (Auto), out of range -> clamped to 50...200,
    /// nonsense -> nil (leave the tempo as it was).
    static func typed(_ text: String) -> Int? {
        let t = text.trimmingCharacters(in: .whitespaces).lowercased()
        if t.isEmpty || t == "auto" { return 0 }
        let digits = t.replacingOccurrences(of: "bpm", with: "").trimmingCharacters(in: .whitespaces)
        guard let v = Double(digits), v > 0 else { return nil }
        let r = BeatLogic.tempoRange
        return min(max(Int(v.rounded()), r.lowerBound), r.upperBound)
    }

    /// Tap tempo: the BPM from the times of the last taps (seconds), using up to the last 8. A pause of more
    /// than 2 seconds starts over. Needs 2 taps; more taps settle it (the median gap ignores one sloppy tap).
    static func tapped(_ times: [Double]) -> Int? {
        var run: [Double] = []
        for t in times {
            if let last = run.last, t - last > 2 { run = [] }
            run.append(t)
        }
        run = Array(run.suffix(8))
        guard run.count >= 2 else { return nil }
        let gaps = zip(run.dropFirst(), run).map { $0 - $1 }.sorted()
        let gap = gaps[gaps.count / 2]
        guard gap > 0 else { return nil }
        let r = BeatLogic.tempoRange
        return min(max(Int((60 / gap).rounded()), r.lowerBound), r.upperBound)
    }

    /// Where the slider sits when the tempo is Auto: the middle of the profile's range, else 100.
    static func sliderValue(tempo: Int, range: String?) -> Double {
        if tempo > 0 { return Double(tempo) }
        let n = (range ?? "").split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        return n.count == 2 ? Double(n[0] + n[1]) / 2 : 100
    }
}

/// Which verses the Double time switch speeds up. The same rule as the engine's `lyric2req.plan_double_time`
/// (the engine decides at render time; this is the preview under the switch).
enum DoubleTime {
    static let maxBPM = 135.0
    static let dense = 13.0
    static let fallback = 10.0

    struct Plan: Equatable {
        var verses: [String]
        var why: String
    }

    private struct Section { var name: String; var own: String; var kind: String?; var lines: [String] }

    static func kind(_ name: String) -> String? {
        let words = name.lowercased().replacingOccurrences(of: "-", with: " ")
            .split(whereSeparator: { $0.isWhitespace || $0.isNumber }).map(String.init)
        guard let first = words.first else { return nil }
        let map = ["verse": "verse", "chorus": "chorus", "hook": "chorus", "refrain": "chorus", "bridge": "bridge",
                   "intro": "intro", "outro": "outro", "prechorus": "pre-chorus"]
        if first == "pre" { return "pre-chorus" }
        if first == "final" || first == "last" { return words.count > 1 ? map[words.last!] : nil }
        return map[first]
    }

    private static func sections(_ lyrics: String) -> [Section] {
        var out: [Section] = []
        for row in lyrics.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if let tag = LyricFile.tagName(row) {
                let parts = tag.components(separatedBy: " - ")
                let name = parts[0].trimmingCharacters(in: .whitespaces)
                let own = parts.dropFirst().joined(separator: " - ").trimmingCharacters(in: .whitespaces)
                out.append(Section(name: name, own: own, kind: kind(name), lines: []))
            } else if !row.trimmingCharacters(in: .whitespaces).isEmpty, !out.isEmpty {
                out[out.count - 1].lines.append(row)
            }
        }
        return out
    }

    private static func medianSyllables(_ lines: [String]) -> Double {
        let c = lines.map { line -> Int in
            // ad-libs in (parentheses) don't count for flow
            let sung = line.replacingOccurrences(of: #"\(.*?\)"#, with: " ", options: .regularExpression)
            return LyricFile.syllables(in: sung)
        }.filter { $0 > 0 }.sorted()
        guard !c.isEmpty else { return 0 }
        return c.count % 2 == 1 ? Double(c[c.count / 2]) : Double(c[c.count / 2 - 1] + c[c.count / 2]) / 2
    }

    static func plan(lyrics: String, bpm: Double?) -> Plan {
        if let bpm, bpm > maxBPM {
            return Plan(verses: [], why: "\(Int(bpm)) BPM is too fast for double time (it works up to \(Int(maxBPM)))")
        }
        let secs = sections(lyrics)
        if secs.isEmpty { return Plan(verses: [], why: "split the lyrics into parts first, then the AI can pick a verse") }
        let chorus = secs.filter { $0.kind == "chorus" }.flatMap(\.lines)
        let chorusD = chorus.isEmpty ? 0 : medianSyllables(chorus)
        let verses = secs.filter { $0.kind == "verse" && $0.own.isEmpty && !$0.lines.isEmpty }
            .map { ($0.name, medianSyllables($0.lines)) }
        if verses.isEmpty { return Plan(verses: [], why: "no verses to speed up") }
        let picked = verses.filter { $0.1 >= dense && (chorusD == 0 || $0.1 >= chorusD * 1.25) }.map { $0.0 }
        if !picked.isEmpty { return Plan(verses: picked, why: "wordy verses") }
        var best = verses[0]
        for v in verses where v.1 >= best.1 { best = v }       // ties: the later verse
        if best.1 >= fallback && (chorusD == 0 || best.1 > chorusD) { return Plan(verses: [best.0], why: "the wordiest verse") }
        return Plan(verses: [], why: "no verse is wordy enough yet (write about 13 to 16 syllables a line for a double-time verse)")
    }

    /// The line under the switch: what the AI picks from the lyrics as they are now (it picks again on every edit
    /// and at render time), so it never reads like a fixed setting.
    static func summary(_ p: Plan) -> String {
        guard !p.verses.isEmpty else { return "With your lyrics right now, the AI won't use double time: \(p.why)." }
        let one = p.verses.count == 1
        let who = one ? p.verses[0] : p.verses.dropLast().joined(separator: ", ") + " and " + p.verses.last!
        let reason = one && p.why == "the wordiest verse" ? "it's your wordiest verse" : (one ? "it's written wordy" : "they're written wordy")
        return "With your lyrics right now, the AI picks \(who) for double time (\(reason)) and slows the chorus "
            + "to half-time. It picks again whenever you change the lyrics."
    }
}

// MARK: - The Tempo field of Song settings

/// Type a BPM, drag the slider, nudge with the arrows or tap along; Auto goes back to the profile's range.
/// Under it, the Double time switch.
struct TempoControl: View {
    @Bindable var song: Song
    @State private var text = ""
    @State private var taps: [Double] = []
    @FocusState private var typing: Bool

    private var tempo: Int { Int(song.file.header("bpm") ?? "") ?? 0 }

    private func setTempo(_ n: Int) {
        song.file.setHeader("bpm", n == 0 ? nil : "\(n)")
        if !typing { text = n == 0 ? "" : "\(n)" }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            topRow
            slider
            DoubleTimeSwitch(song: song)
        }
        .onAppear { text = tempo == 0 ? "" : "\(tempo)" }
        .onChange(of: tempo) { _, v in if !typing { text = v == 0 ? "" : "\(v)" } }
    }

    private var topRow: some View {
        HStack(spacing: 6) {
            TextField(song.file.tempoRangeLabel ?? "Auto", text: $text)
                .focused($typing)
                .frame(width: 84).textFieldStyle(.roundedBorder).monospacedDigit()
                .onSubmit { commitTyped() }
                .onChange(of: typing) { _, now in if !now { commitTyped() } }
                .help("Type a tempo and press Return. Leave it empty for Auto.")
            Text("BPM").font(.caption).foregroundStyle(.secondary)
            Stepper("Tempo", value: Binding(get: { tempo }, set: { setTempo(BeatLogic.normalizedTempo($0, from: tempo)) }),
                    in: 0...BeatLogic.tempoRange.upperBound).labelsHidden()
                .help("One BPM at a time")
            Button("Tap") { tap() }
                .controlSize(.small)
                .help("Tap along to a beat in your head (or a song): after 2 taps the tempo follows your taps")
            if tempo != 0 {
                Button(song.file.tempoRangeLabel.map { "Use \($0)" } ?? "Auto") { setTempo(0) }
                    .controlSize(.small)
                    .help(song.file.tempoRangeLabel != nil
                          ? "Go back to the sound profile's range: each take picks a tempo in it"
                          : "Let the AI pick the tempo")
            }
        }
    }

    private var slider: some View {
        HStack(spacing: 6) {
            Text("60").font(.caption2).foregroundStyle(.tertiary)
            Slider(value: Binding(get: { TempoLogic.sliderValue(tempo: tempo, range: song.file.header("bpm_range")) },
                                  set: { setTempo(Int($0.rounded())) }),
                   in: 60...180, step: 1)
                .frame(width: 200)
                .opacity(tempo == 0 ? 0.5 : 1)
                .help(tempo == 0 ? "Drag to fix one tempo (now Auto)" : "Drag to change the tempo")
            Text("180").font(.caption2).foregroundStyle(.tertiary)
        }
    }

    private func commitTyped() {
        guard let n = TempoLogic.typed(text) else { text = tempo == 0 ? "" : "\(tempo)"; return }
        setTempo(n)
        text = n == 0 ? "" : "\(n)"
    }

    private func tap() {
        let now = Date().timeIntervalSinceReferenceDate
        taps = Array((taps + [now]).suffix(12))
        if let n = TempoLogic.tapped(taps) { setTempo(n) }
    }
}

/// "Double time" switch: wordy verses rap twice as fast over the same beat and the chorus slows to half-time.
/// The AI only uses it where the words are written for it (see `DoubleTime.plan`).
struct DoubleTimeSwitch: View {
    @Bindable var song: Song

    private var on: Bool { ["on", "yes", "true", "1", "auto"].contains((song.file.header("double_time") ?? "").lowercased()) }

    /// The tempo the switch judges by: the fixed one, else the top of the profile's range (a take can land there).
    private var judgedBPM: Double? {
        if let b = song.file.bpm { return b }
        let n = (song.file.header("bpm_range") ?? "").split(whereSeparator: { !$0.isNumber }).compactMap { Double($0) }
        return n.count == 2 ? max(n[0], n[1]) : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Toggle("Double time", isOn: Binding(get: { on }, set: { song.file.setHeader("double_time", $0 ? "on" : nil) }))
                .toggleStyle(.switch).controlSize(.small)
                .help("Fast double-time rap on your wordiest verses, slower half-time chorus. Same beat, same tempo: "
                      + "the AI only speeds up verses written with lots of syllables per line.")
            if on {
                Text(DoubleTime.summary(DoubleTime.plan(lyrics: song.file.lyrics, bpm: judgedBPM)))
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: 300, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
