import AVFoundation
import SwiftUI

/// "Add a sound" to a take: pick a drum or effect, place it as one hit or as a pattern on the
/// song's beat for a number of bars, tune it by ear (instant previews, no AI), then keep it as a
/// plain layer or let the AI blend it into the mix (re-renders only the part around it).
struct SoundEditorView: View {
    enum Kind: String, CaseIterable, Identifiable {
        case kick, snare, clap, hihat, openhat, crash, eight08 = "808", bassdrop, impact, riser
        var id: String { rawValue }
        static let drums: [Kind] = [.kick, .snare, .clap, .hihat, .openhat, .crash, .eight08]
        static let effects: [Kind] = [.bassdrop, .impact, .riser]

        var title: String {
            switch self {
            case .kick: return "Kick"
            case .snare: return "Snare"
            case .clap: return "Clap"
            case .hihat: return "Hi-hat"
            case .openhat: return "Open hat"
            case .crash: return "Crash"
            case .eight08: return "808"
            case .bassdrop: return "Bass drop"
            case .impact: return "Impact"
            case .riser: return "Riser"
            }
        }
        var help: String {
            switch self {
            case .kick: return "Punchy kick drum."
            case .snare: return "Snare: a tight body plus rattle."
            case .clap: return "Hand clap, three quick hits."
            case .hihat: return "Closed hi-hat. Try a pattern: 8ths, 16ths or trap rolls."
            case .openhat: return "Open hi-hat that rings. Works well on the off-beats."
            case .crash: return "Crash cymbal: marks the start of a new section."
            case .eight08: return "Tuned 808 bass note with a little slide."
            case .bassdrop: return "808-style punch, then a deep note that slides down."
            case .impact: return "One big hit with a low boom."
            case .riser: return "Noise that builds up and ends right on the spot you pick."
            }
        }
        /// Words for the AI so it knows what was added.
        var describe: String {
            switch self {
            case .kick: return "punchy kick drum"
            case .snare: return "crisp snare"
            case .clap: return "layered claps"
            case .hihat: return "crisp trap hi-hats"
            case .openhat: return "open hi-hats"
            case .crash: return "crash cymbal"
            case .eight08: return "deep 808 bass"
            case .bassdrop: return "heavy 808 bass drop"
            case .impact: return "big cinematic impact hit"
            case .riser: return "white noise riser build-up"
            }
        }
        // knob ranges and defaults (match engine/sounds.py)
        var pitchRange: ClosedRange<Double> {
            switch self {
            case .kick, .eight08, .bassdrop, .impact: return 30...110
            case .snare: return 120...320
            case .clap: return 600...2500
            case .hihat, .openhat: return 4000...12000
            case .crash: return 2500...9000
            case .riser: return 150...1200
            }
        }
        var defaultPitch: Double {
            ["kick": 50, "snare": 190, "clap": 1200, "hihat": 8000, "openhat": 7500, "crash": 5000,
             "808": 50, "bassdrop": 55, "impact": 45, "riser": 400][rawValue]!
        }
        var lengthRange: ClosedRange<Double> {
            switch self {
            case .hihat: return 0.02...0.25
            case .openhat, .snare, .clap: return 0.1...1.0
            case .kick: return 0.15...1.2
            case .eight08: return 0.3...3
            case .crash: return 0.8...5
            case .riser: return 1...10
            case .bassdrop, .impact: return 0.5...6
            }
        }
        var defaultLength: Double {
            ["kick": 0.45, "snare": 0.22, "clap": 0.3, "hihat": 0.06, "openhat": 0.4, "crash": 2.2,
             "808": 0.9, "bassdrop": 2.5, "impact": 1.5, "riser": 4][rawValue]!
        }
        var defaultDrive: Double { ["kick": 0.3, "snare": 0.2, "clap": 0.1, "808": 0.4, "bassdrop": 0.5, "impact": 0.3][rawValue] ?? 0 }
        var hasSlide: Bool { self == .bassdrop || self == .eight08 }
        var defaultSlide: Double { self == .bassdrop ? 12 : 2 }
        var defaultRhythm: Rhythm {
            switch self {
            case .hihat: return .eighths
            case .openhat: return .offbeat
            case .snare, .clap: return .backbeat
            case .kick, .eight08: return .everyBeat
            default: return .everyBeat
            }
        }
        /// Effects default to a single hit; drums default to a pattern.
        var defaultMode: Mode { Kind.drums.contains(self) && self != .crash ? .pattern : .oneHit }
    }

    enum Mode: String, CaseIterable, Identifiable {
        case oneHit, pattern
        var id: String { rawValue }
        var title: String { self == .oneHit ? "One hit" : "Pattern" }
    }

    enum Rhythm: String, CaseIterable, Identifiable {
        case everyBeat = "every-beat", half, whole, eighths = "8ths", sixteenths = "16ths", triplets, trapRolls = "trap-rolls"
        case backbeat, offbeat
        var id: String { rawValue }
        var title: String {
            switch self {
            case .everyBeat: return "Every beat"
            case .half: return "Half notes (boom … boom)"
            case .whole: return "Once per bar"
            case .eighths: return "8ths"
            case .sixteenths: return "16ths"
            case .triplets: return "Triplets"
            case .trapRolls: return "Trap rolls"
            case .backbeat: return "On 2 and 4"
            case .offbeat: return "Off-beats"
            }
        }
    }

    enum Strength: String, CaseIterable, Identifiable {
        case light, medium, strong
        var id: String { rawValue }
        var title: String { rawValue.capitalized }
    }

    let take: URL
    let outFolder: URL
    let style: String
    var onSaved: (URL) -> Void
    /// Layer mode (from the Layers panel): edit/add a layer instead of saving a take.
    var layer: SoundLayer? = nil
    var onLayer: ((SoundLayer) -> Void)? = nil
    /// Where the scrubber is: new sounds start here (snapped to the beat).
    var startAt: Double? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var restoring = false

    @State private var kind: Kind = .hihat
    @State private var mode: Mode = .pattern
    @State private var rhythm: Rhythm = .eighths
    @State private var bars: Int = 4
    @State private var swing: Double = 0
    @State private var at: Double = 0
    @State private var pitch: Double = 8000
    @State private var length: Double = 0.06
    @State private var drop: Double = 12
    @State private var punch: Double = 0.5
    @State private var drive: Double = 0
    @State private var gain: Double = -6
    @State private var strength: Strength = .medium
    @State private var fadeOut: Double = 0
    @State private var span: Double?

    @State private var bpm: Double = 0
    @State private var gridPhase: Double?
    @State private var barPhase: Double?
    @State private var snapToBeat = true
    @State private var duration: Double = 0
    @State private var busy: String?
    @State private var error: String?
    @State private var blendJob: RenderJob?
    @State private var player = Player()
    @State private var work = FileManager.default.temporaryDirectory
        .appendingPathComponent("LyricStudio-sound-\(UUID().uuidString)", isDirectory: true)

    private var beat: Double { bpm > 0 ? 60 / bpm : 0.5 }
    private var patternSeconds: Double { Double(bars * 4) * beat }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Add a sound").font(.title2.weight(.semibold))
                Spacer()
                Text(take.deletingPathExtension().lastPathComponent).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }

            HStack(spacing: 12) {
                Picker("Sound", selection: $kind) {
                    Section("Drums") { ForEach(Kind.drums) { Text($0.title).tag($0) } }
                    Section("Effects") { ForEach(Kind.effects) { Text($0.title).tag($0) } }
                }
                .frame(width: 200)
                Picker("", selection: $mode) {
                    ForEach(Mode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 200)
                .disabled(kind == .riser)
            }
            .onChange(of: kind) { _, k in if !restoring { applyDefaults(k) } }
            Text(kind.help).font(.caption).foregroundStyle(.secondary)

            GroupBox {
                VStack(alignment: .leading, spacing: 9) {
                    // where
                    HStack {
                        Text(kind == .riser ? "Ends at" : (mode == .pattern ? "Starts at" : "At")).frame(width: 82, alignment: .leading)
                        Slider(value: $at, in: 0...max(duration, 1)) { editing in
                            if !editing { snapIfNeeded() }
                        }
                        Text(timeString(at)).monospacedDigit().frame(width: 60, alignment: .trailing)
                    }
                    HStack(spacing: 6) {
                        Spacer().frame(width: 82)
                        if bpm > 0 {
                            Button("−1 beat") { nudge(-beat) }.controlSize(.small)
                            Button("+1 beat") { nudge(beat) }.controlSize(.small)
                        }
                        Button("−0.1s") { nudge(-0.1) }.controlSize(.small)
                        Button("+0.1s") { nudge(0.1) }.controlSize(.small)
                        Spacer()
                        Toggle("Snap to the beat", isOn: $snapToBeat).controlSize(.small).disabled(gridPhase == nil)
                            .onChange(of: snapToBeat) { _, on in if on { snapIfNeeded() } }
                    }
                    // pattern
                    if mode == .pattern && kind != .riser {
                        HStack {
                            Text("Rhythm").frame(width: 82, alignment: .leading)
                            Picker("", selection: $rhythm) {
                                ForEach(Rhythm.allCases) { Text($0.title).tag($0) }
                            }
                            .labelsHidden().frame(width: 150)
                            Stepper("for \(bars) bar\(bars == 1 ? "" : "s")", value: $bars, in: 1...32)
                                .frame(width: 140)
                            Text("≈ \(String(format: "%.1f", patternSeconds)) s, ends \(timeString(at + patternSeconds))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        HStack {
                            Text("Fade out").frame(width: 82, alignment: .leading)
                            Slider(value: $fadeOut, in: 0...6).frame(width: 220)
                            Text(fadeOut < 0.05 ? "none" : String(format: "%.1f s", fadeOut)).monospacedDigit().foregroundStyle(.secondary)
                        }
                        HStack {
                            Text("Tempo").frame(width: 82, alignment: .leading)
                            TextField("BPM", value: $bpm, format: .number.precision(.fractionLength(0...1)))
                                .frame(width: 60).onSubmit { Task { await loadGrid() } }
                            Text("BPM").foregroundStyle(.secondary)
                            Spacer().frame(width: 20)
                            Text("Swing").frame(width: 50, alignment: .leading)
                            Slider(value: $swing, in: 0...0.5).frame(width: 140)
                            Text(String(format: "%.0f%%", swing * 200)).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                    Divider()
                    // tone
                    knob("Tone", $pitch, kind.pitchRange, unit: "Hz", digits: 0)
                    knob("Length", $length, kind.lengthRange, unit: "s", digits: kind == .hihat ? 2 : 1)
                    if kind.hasSlide { knob("Slide down", $drop, 0...24, unit: "semitones", digits: 0) }
                    knob("Punch", $punch, 0...1, unit: "", digits: 2)
                    knob("Grit", $drive, 0...1, unit: "", digits: 2)
                    knob("Volume", $gain, -24...6, unit: "dB", digits: 1)
                }
                .padding(4)
            }

            HStack {
                Button { Task { await preview(soundOnly: true) } } label: {
                    Label(mode == .pattern ? "Pattern only" : "Sound only", systemImage: "speaker.wave.2")
                }
                Button { Task { await preview(soundOnly: false) } } label: { Label("Preview in song", systemImage: "play.fill") }
                    .keyboardShortcut(.space, modifiers: [])
                if player.playing != nil { Button("Stop") { player.stop() } }
                Spacer()
                if let busy { ProgressView().controlSize(.small); Text(busy).font(.caption).foregroundStyle(.secondary) }
            }

            Divider()

            HStack {
                Text("AI blend").frame(width: 82, alignment: .leading)
                Picker("", selection: $strength) {
                    ForEach(Strength.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 240)
                Text("How much the AI may reshape the music around it.").font(.caption).foregroundStyle(.secondary)
            }
            if let job = blendJob {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: job.overall)
                    Text(job.error ?? job.message).font(.caption).foregroundStyle(job.error == nil ? Color.secondary : Color.red)
                }
            }
            if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red).font(.callout) }

            HStack {
                Button("Cancel") { blendJob?.cancel(); dismiss() }
                Spacer()
                if let onLayer {
                    Button(layer == nil ? "Add as layer" : "Update layer") { onLayer(makeLayer()); dismiss() }
                        .buttonStyle(.borderedProminent)
                } else {
                    Button("Add as layer") { addToTakeLayers() }
                        .help("Keep it as a switchable layer on this take; tune or remove it later in Edit › Layers")
                        .disabled(busy != nil || blendJob?.isRunning == true)
                    Button("Save without AI") { Task { await saveLayered() } }
                        .disabled(busy != nil || blendJob?.isRunning == true)
                    Button("Blend with AI (about \(blendEstimate))") { Task { await blend() } }
                        .buttonStyle(.borderedProminent)
                        .disabled(busy != nil || blendJob?.isRunning == true)
                }
            }
        }
        .padding(20)
        .frame(width: 680)
        .task {
            try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            duration = (try? AVAudioPlayer(contentsOf: take).duration) ?? 0
            at = startAt.map { min(max(0, $0), duration) } ?? min(duration / 3, max(0, duration - 8))
            applyDefaults(kind)
            bpm = planBPM ?? 90
            if let layer { restore(layer) }
            await loadGrid()
            if layer == nil { snapIfNeeded() }
        }
        .onDisappear {
            player.stop()
            try? FileManager.default.removeItem(at: work)
        }
    }

    // MARK: Layers

    private func restore(_ l: SoundLayer) {
        restoring = true
        kind = Kind(rawValue: l.kind) ?? .hihat
        mode = l.rhythm == "one" ? .oneHit : .pattern
        rhythm = Rhythm(rawValue: l.rhythm) ?? kind.defaultRhythm
        bars = l.bars; bpm = l.bpm; swing = l.swing; at = l.at
        pitch = l.pitch; length = l.length; drop = l.drop; punch = l.punch; drive = l.drive; gain = l.gain
        fadeOut = l.fadeOut ?? 0; span = l.span
        DispatchQueue.main.async { restoring = false }
    }

    private func makeLayer() -> SoundLayer {
        let isPattern = mode == .pattern && kind != .riser
        let describe = isPattern ? "\(kind.describe) playing \(rhythm.title.lowercased())" : kind.describe
        var l = SoundLayer(kind: kind.rawValue, rhythm: isPattern ? rhythm.rawValue : "one", bars: bars, bpm: bpm > 0 ? bpm : 90,
                           swing: swing, at: at, pitch: pitch, length: length, drop: drop, punch: punch, drive: drive,
                           gain: gain, describe: describe)
        if let id = layer?.id { l.id = id }
        l.fadeOut = fadeOut > 0.05 ? fadeOut : nil
        l.span = isPattern ? span.map { min($0, patternSeconds) } : nil
        l.fadeIn = layer?.fadeIn
        if isPattern, let bar = barPhase ?? gridPhase, bpm > 0 {
            let b = (at - bar) / beat
            l.phaseBeats = ((b.truncatingRemainder(dividingBy: 4)) + 4).truncatingRemainder(dividingBy: 4).rounded()
        }
        return l
    }

    private func addToTakeLayers() {
        var stack = LayerStack.load(for: take)
        stack.sounds.append(makeLayer())
        stack.save(for: take)
        onSaved(take)
        dismiss()
    }

    // MARK: Views & helpers

    private func knob(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, unit: String, digits: Int) -> some View {
        HStack {
            Text(title).frame(width: 82, alignment: .leading)
            Slider(value: value, in: range)
            Text(String(format: "%.\(digits)f", value.wrappedValue) + (unit.isEmpty ? "" : " \(unit)"))
                .monospacedDigit().frame(width: 100, alignment: .trailing).foregroundStyle(.secondary)
        }
    }

    private func applyDefaults(_ k: Kind) {
        pitch = k.defaultPitch
        length = k.defaultLength
        drive = k.defaultDrive
        drop = k.defaultSlide
        punch = 0.5
        mode = k == .riser ? .oneHit : k.defaultMode
        rhythm = k.defaultRhythm
        gain = Kind.drums.contains(k) ? -6 : -4
    }

    private func timeString(_ s: Double) -> String {
        String(format: "%d:%04.1f", Int(max(0, s)) / 60, max(0, s).truncatingRemainder(dividingBy: 60))
    }

    private func nudge(_ d: Double) {
        at = min(max(0, at + d), duration)  // beat nudges stay on the beat grid but may leave the bar start
    }

    /// Patterns snap to a beat and lock to the song's bars (see phaseBeats); single hits to 16ths.
    private func snapIfNeeded() {
        guard snapToBeat, let phase = gridPhase, bpm > 0 else { return }
        let step = beat / (mode == .pattern && kind != .riser ? 1 : 4)
        let snapped = phase + ((at - phase) / step).rounded() * step
        at = min(max(0, snapped), duration)
    }

    private var blendEstimate: String {
        let span = (mode == .pattern ? patternSeconds : length) + 12
        let s = Int(32 + 1.75 * span)  // measured (best/SFT blend is the default): 14.5 s window → ~55 s
        return s < 90 ? "\(s) s" : "\(Int((Double(s) / 60).rounded())) min"
    }

    private var planBPM: Double? {
        guard let p = planURL, let d = try? Data(contentsOf: p),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        return (o["bpm"] as? Double) ?? (o["bpm"] as? Int).map(Double.init)
    }

    // MARK: Engine calls

    private var soundURL: URL { work.appendingPathComponent("sound.wav") }
    private var layeredURL: URL { work.appendingPathComponent("layered.wav") }

    private func quick(_ args: [String]) async throws -> [String: Any] { try await Engine.quick(args) }

    private func loadGrid() async {
        guard bpm > 0 else { return }
        let r = try? await quick(["beatgrid", take.path, "--bpm", "\(bpm)"])
        gridPhase = r?["phase"] as? Double
        barPhase = r?["bar_phase"] as? Double
    }

    private func makeSound() async throws {
        var args = ["sound", "--kind", kind.rawValue, "--pitch", "\(pitch)", "--length", "\(length)",
                    "--punch", "\(punch)", "--drive", "\(drive)", "--out", soundURL.path]
        if kind.hasSlide { args += ["--drop", "\(drop)"] }
        if mode == .pattern && kind != .riser {
            args += ["--rhythm", rhythm.rawValue, "--bpm", "\(bpm > 0 ? bpm : 90)", "--bars", "\(bars)", "--swing", "\(swing)"]
            if let p = makeLayer().phaseBeats { args += ["--phase-beats", "\(p)"] }
        }
        _ = try await quick(args)
    }

    /// Returns the sound's (start, end) in the song.
    @discardableResult
    private func makeLayered(preview: URL?) async throws -> (Double, Double) {
        var args = ["layer", take.path, "--sound", soundURL.path, "--at", "\(at)", "--gain", "\(gain)", "--out", layeredURL.path]
        if kind == .riser { args.append("--ends-at-point") }
        if let preview { args += ["--preview", preview.path] }
        let r = try await quick(args)
        return (r["sound_start"] as? Double ?? at, r["sound_end"] as? Double ?? at + length)
    }

    private func preview(soundOnly: Bool) async {
        error = nil
        busy = "Making the sound…"
        defer { busy = nil }
        do {
            try await makeSound()
            if soundOnly {
                player.play(soundURL)
            } else {
                let clip = work.appendingPathComponent("preview-\(UUID().uuidString).wav")
                try await makeLayered(preview: clip)
                player.play(clip)
            }
        } catch { self.error = error.localizedDescription }
    }

    private var what: String {
        mode == .pattern && kind != .riser
            ? "\(kind.title.lowercased()) \(rhythm.title.lowercased()) ×\(bars) bars"
            : kind.title.lowercased()
    }

    private var outName: String {
        let base = take.deletingPathExtension().lastPathComponent
        return "\(base) + \(what) at \(timeString(at).replacingOccurrences(of: ":", with: "."))"
    }

    private func saveLayered() async {
        error = nil
        busy = "Saving…"
        defer { busy = nil }
        do {
            try await makeSound()
            try await makeLayered(preview: nil)
            let dest = outFolder.appendingPathComponent(outName + ".wav")
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.copyItem(at: layeredURL, to: dest)
            copyPlan(to: outName)
            onSaved(dest)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }

    private func blend() async {
        error = nil
        busy = "Placing the sound…"
        let range: (Double, Double)
        do {
            try await makeSound()
            range = try await makeLayered(preview: nil)
        } catch {
            busy = nil
            self.error = error.localizedDescription
            return
        }
        busy = nil
        let job = RenderJob(mode: .draft)
        blendJob = job
        let describe = mode == .pattern && kind != .riser ? "\(kind.describe) playing \(rhythm.title.lowercased())" : kind.describe
        var args = ["blend", layeredURL.path, "--start", "\(range.0)", "--end", "\(range.1)",
                    "--strength", strength.rawValue, "--describe", describe, "--style", style,
                    "--name", outName + " (AI blend)", "--out", outFolder.path]
        if let plan = planURL { args += ["--plan", plan.path] }
        job.run(args: args) { j in
            if let f = j.finishedFile { onSaved(f); dismiss() }
        }
    }

    /// Renders save "<take>.plan.json" (tempo, key, caption); takes made from takes keep a copy.
    private var planURL: URL? {
        let dir = take.deletingLastPathComponent()
        var name = take.deletingPathExtension().lastPathComponent
        for _ in 0..<8 {
            let u = dir.appendingPathComponent(name + ".plan.json")
            if FileManager.default.fileExists(atPath: u.path) { return u }
            guard let r = name.range(of: " + ", options: .backwards) else { break }
            name = String(name[..<r.lowerBound])
        }
        return nil
    }

    private func copyPlan(to name: String) {
        guard let p = planURL else { return }
        let dest = outFolder.appendingPathComponent(name + ".plan.json")
        try? FileManager.default.removeItem(at: dest)
        try? FileManager.default.copyItem(at: p, to: dest)
    }
}
