import AVFoundation
import SwiftUI

/// Live pitch from the mic (YIN on each input buffer), for the range finder, the pitch bar and grading
/// held-note takes. Runs alongside the recorder (both just listen to the same input).
@Observable
final class PitchTracker {
    /// Current note as a MIDI number (60 = middle C), nil when nothing clear is heard.
    private(set) var note: Double?
    private(set) var running = false
    /// (note, seconds) for every buffer heard since `start` (nil = silence or unclear).
    @ObservationIgnored private(set) var samples: [(note: Double?, seconds: Double)] = []

    @ObservationIgnored private var engine: AVAudioEngine?

    func start() {
        stop()
        samples = []
        let e = AVAudioEngine()
        let input = e.inputNode
        let fmt = input.outputFormat(forBus: 0)
        guard fmt.sampleRate > 0, fmt.channelCount > 0 else { return }
        let sr = fmt.sampleRate
        input.installTap(onBus: 0, bufferSize: 2048, format: fmt) { [weak self] buf, _ in
            guard let ch = buf.floatChannelData?[0] else { return }
            let n = Int(buf.frameLength)
            let hz = Pitch.detect(UnsafeBufferPointer(start: ch, count: n), sampleRate: sr)
            let m = hz.map(Pitch.midi)
            let secs = Double(n) / sr
            DispatchQueue.main.async {
                guard let self, self.running else { return }
                self.note = m
                self.samples.append((m, secs))
            }
        }
        do {
            try e.start()
            engine = e
            running = true
        } catch {
            input.removeTap(onBus: 0)
        }
    }

    func stop() {
        guard let e = engine else { return }
        e.inputNode.removeTap(onBus: 0)
        e.stop()
        engine = nil
        running = false
        note = nil
    }

    /// Seconds of clear pitch per semitone (rounded MIDI note) in what was heard.
    var histogram: [Int: Double] {
        var h: [Int: Double] = [:]
        for s in samples { if let m = s.note { h[Int(m.rounded()), default: 0] += s.seconds } }
        return h
    }

    /// The longest stretch held on one note (within ±0.7 semitone of where it started): (seconds, note).
    var longestHold: (seconds: Double, note: Double) {
        var best = (0.0, 0.0)
        var runStart: Double?
        var run = 0.0
        var notes: [Double] = []
        for s in samples {
            if let m = s.note, let r = runStart, abs(m - r) <= 0.7 {
                run += s.seconds
                notes.append(m)
            } else {
                if run > best.0, !notes.isEmpty { best = (run, notes.sorted()[notes.count / 2]) }
                runStart = s.note
                run = s.note == nil ? 0 : s.seconds
                notes = s.note.map { [$0] } ?? []
            }
        }
        if run > best.0, !notes.isEmpty { best = (run, notes.sorted()[notes.count / 2]) }
        return best
    }

    /// Clear-pitch notes heard, for the range finder (only steady ones: next to a neighbour within a semitone).
    var steadyNotes: [Double] {
        let m = samples.map(\.note)
        guard m.count > 2 else { return [] }
        var out: [Double] = []
        for i in 1..<(m.count - 1) {
            if let a = m[i], (m[i - 1].map { abs($0 - a) < 1 } ?? false) || (m[i + 1].map { abs($0 - a) < 1 } ?? false) {
                out.append(a)
            }
        }
        return out
    }
}

enum Pitch {
    static func midi(_ hz: Double) -> Double { 69 + 12 * log2(hz / 440) }

    static let names = ["C", "C♯", "D", "D♯", "E", "F", "F♯", "G", "G♯", "A", "A♯", "B"]
    static func name(_ midi: Double) -> String {
        let m = Int(midi.rounded())
        return names[((m % 12) + 12) % 12] + "\(m / 12 - 1)"
    }

    /// YIN pitch (Hz) of one buffer, or nil for silence / no clear pitch.
    static func detect(_ x: UnsafeBufferPointer<Float>, sampleRate sr: Double, fmin: Double = 65, fmax: Double = 1000) -> Double? {
        let n = x.count
        let w = n / 2
        let tmin = max(2, Int(sr / fmax))
        let tmax = min(w - 2, Int(sr / fmin))
        guard tmax > tmin + 2 else { return nil }
        var energy: Float = 0
        for i in 0..<n { energy += x[i] * x[i] }
        guard sqrt(energy / Float(n)) > 0.004 else { return nil }   // about -48 dB: too quiet to judge
        var d = [Float](repeating: 0, count: tmax + 2)
        for tau in 1...(tmax + 1) {
            var s: Float = 0
            for i in 0..<w {
                let v = x[i] - x[i + tau]
                s += v * v
            }
            d[tau] = s
        }
        // cumulative mean normalised difference
        var cm = [Float](repeating: 1, count: tmax + 2)
        var run: Float = 0
        for tau in 1...(tmax + 1) {
            run += d[tau]
            cm[tau] = run > 0 ? d[tau] * Float(tau) / run : 1
        }
        var tau = tmin
        var found = false
        while tau <= tmax {
            if cm[tau] < 0.15 {
                while tau + 1 <= tmax && cm[tau + 1] < cm[tau] { tau += 1 }
                found = true
                break
            }
            tau += 1
        }
        guard found else { return nil }
        let a = cm[tau - 1], b = cm[tau], c = cm[tau + 1]
        let den = a - 2 * b + c
        let off = den != 0 ? Double((a - c) / (2 * den)) : 0
        let hz = sr / (Double(tau) + max(-1, min(1, off)))
        return hz >= fmin && hz <= fmax ? hz : nil
    }
}

/// Your comfortable range (MIDI notes), saved per voice.
struct VoiceRange: Equatable {
    var low: Double
    var high: Double

    static func load(_ voice: String) -> VoiceRange? {
        let p = (UserDefaults.standard.string(forKey: "voice.range.\(voice)") ?? "").split(separator: ",").compactMap { Double($0) }
        return p.count == 2 && p[1] > p[0] ? VoiceRange(low: p[0], high: p[1]) : nil
    }

    func save(_ voice: String) { UserDefaults.standard.set("\(low),\(high)", forKey: "voice.range.\(voice)") }

    var text: String { "\(Pitch.name(low)) to \(Pitch.name(high))" }
    var span: Double { high - low }

    enum Zone { case low, high, any }

    /// green = in the range (and the part asked for), yellow = within 2 semitones of it, red = further off.
    func color(_ m: Double, zone: Zone = .any) -> Color {
        let (a, b): (Double, Double) = {
            switch zone {
            case .any: return (low, high)
            case .low: return (low - 1, low + span / 3)
            case .high: return (high - span / 3, high + 1)
            }
        }()
        if m >= a && m <= b { return .green }
        if m >= a - 2 && m <= b + 2 { return .yellow }
        return .red
    }
}

/// A horizontal note bar: your range in green, a dot for the note you're on now.
struct PitchBar: View {
    var note: Double?
    var range: VoiceRange?
    var zone: VoiceRange.Zone = .any

    var body: some View {
        let lo = (range?.low ?? 40) - 6, hi = (range?.high ?? 76) + 6
        HStack(spacing: 8) {
            GeometryReader { g in
                let x = { (m: Double) in g.size.width * CGFloat((min(hi, max(lo, m)) - lo) / (hi - lo)) }
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    if let r = range {
                        Capsule().fill(Color.green.opacity(0.25))
                            .frame(width: max(4, x(r.high) - x(r.low)))
                            .offset(x: x(r.low))
                    }
                    if let m = note {
                        Circle().fill(range?.color(m, zone: zone) ?? .accentColor)
                            .frame(width: 14, height: 14)
                            .offset(x: x(m) - 7)
                            .animation(.linear(duration: 0.08), value: m)
                    }
                }
            }
            .frame(height: 14)
            Text(note.map(Pitch.name) ?? "–").font(.callout.monospacedDigit()).frame(width: 40, alignment: .leading)
        }
        .help(range == nil ? "Find your range in step 1 to see it in green" : "Green band: your range (\(range!.text))")
    }
}

/// Seconds recorded on each note of your range: where the copy has plenty to learn from, and where not.
struct RangeCoverage: View {
    var range: VoiceRange
    var seconds: [Int: Double]

    private var notes: [Int] { Array(Int(range.low.rounded())...Int(range.high.rounded())) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(notes, id: \.self) { m in
                    let s = seconds[m] ?? 0
                    VStack(spacing: 2) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(s >= 20 ? Color.green : s >= 5 ? Color.yellow : Color.red.opacity(0.7))
                            .frame(height: 4 + 30 * CGFloat(min(1, s / 40)))
                        Text(Pitch.name(Double(m))).font(.system(size: 8)).foregroundStyle(.secondary).fixedSize()
                    }
                    .frame(maxWidth: .infinity)
                    .help(String(format: "%@: %.0f s", Pitch.name(Double(m)), s))
                }
            }
            .frame(height: 48)
            Text(advice).font(.caption).foregroundStyle(.secondary)
        }
    }

    private var advice: String {
        let thin = notes.filter { (seconds[$0] ?? 0) < 5 }
        guard !thin.isEmpty else { return "Your whole range is covered. Nice." }
        let mid = (range.low + range.high) / 2
        let highThin = thin.filter { Double($0) > mid }.count, lowThin = thin.count - highThin
        let where_ = highThin >= lowThin ? "higher" : "lower"
        return "Thin on the \(where_) notes. Do more held notes and sing-along lines up/down there (any words are fine)."
    }
}
