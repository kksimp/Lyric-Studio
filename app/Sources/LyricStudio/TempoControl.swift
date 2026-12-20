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

/// Two Double time switches, each saved in the .lyric file:
/// - lyrics (`#double_time:`): wordy verses rap twice as fast and the chorus slows to half-time; the AI picks the
///   verses from the lyrics at render time (`lyric2req.plan_double_time`).
/// - bass (`#double_time_beat:`): the drums and 808s run at double speed under vocals at a normal pace.
struct DoubleTimeSwitch: View {
    @Bindable var song: Song

    private func isOn(_ key: String) -> Bool {
        ["on", "yes", "true", "1", "auto"].contains((song.file.header(key) ?? "").lowercased())
    }

    private func row(_ title: String, key: String, line: String, help: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Toggle(title, isOn: Binding(get: { isOn(key) }, set: { song.file.setHeader(key, $0 ? "on" : nil) }))
                .toggleStyle(.switch).controlSize(.small)
                .help(help)
            Text(line)
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: 300, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            row("Double time bass", key: "double_time_beat",
                line: "Drums and 808s at double speed, vocals at a normal pace.",
                help: "Fast rolling hi-hats and rapid 808 hits under a normal-pace vocal. Same tempo; the words don't change.")
            row("Double time lyrics", key: "double_time",
                line: "Enables double time based on your lyrics: the AI speeds up wordy verses and slows the chorus.",
                help: "Fast double-time rap on your wordiest verses, slower half-time chorus. Same beat, same tempo: "
                      + "the AI only speeds up verses written with lots of syllables per line.")
        }
    }
}
