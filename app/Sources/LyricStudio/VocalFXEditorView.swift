import SwiftUI

/// Add or tune a vocal effect layer: reverb, echo, double or backup vocals on a time range.
/// "Preview" mixes it (with the other visible layers) and plays the range, no AI.
struct VocalFXEditorView: View {
    let duration: Double
    let bpm: Double
    /// The lyric line around a time, for "This line" (nil without word timing).
    var lineRange: (Double) -> ClosedRange<Double>?
    /// Mix the take with these layers and return the file to play (no AI).
    var preview: (VocalFXLayer) async throws -> URL
    var layer: VocalFXLayer?
    var startAt: Double
    /// AI harmonies: run `engine.py harmonize` for a range; returns the job (stem path is decided here).
    var harmonize: ((VocalFXLayer, URL) -> RenderJob)? = nil
    /// Where to keep a generated stem for layer `id`.
    var stemURL: (UUID) -> URL = { FileManager.default.temporaryDirectory.appendingPathComponent("\($0).wav") }
    var onDone: (VocalFXLayer) -> Void
    /// A preset was picked: these layers (already on the chosen range) get added.
    var onPreset: (([VocalFXLayer]) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var presets = PresetStore.all

    @State private var fx = VocalFXLayer(kind: .reverb, start: 0, end: 10)
    @State private var busy = false
    @State private var error: String?
    @State private var player = Player()
    @State private var job: RenderJob?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(layer == nil ? "Add an effect" : "Tune effect").font(.title2.weight(.semibold))
                Spacer()
                if let onPreset {
                    Menu("Presets") {
                        Section("Built in") {
                            ForEach(presets.filter(\.builtIn)) { p in
                                Button(p.name) { onPreset(p.apply(start: fx.start, end: fx.end, ranges: fx.ranges, target: fx.target, bpm: bpm)); dismiss() }
                            }
                        }
                        let mine = presets.filter { !$0.builtIn }
                        if !mine.isEmpty {
                            Section("Yours") {
                                ForEach(mine) { p in
                                    Button(p.name) { onPreset(p.apply(start: fx.start, end: fx.end, ranges: fx.ranges, target: fx.target, bpm: bpm)); dismiss() }
                                }
                            }
                        }
                        Divider()
                        Button("Save this effect as a preset…") {
                            if let name = PresetStore.askName(fx.kind.title) {
                                var l = fx
                                l.ranges = nil; l.target = nil; l.stemPath = nil
                                PresetStore.save(FXPreset(name: name, layers: [l]))
                                presets = PresetStore.all
                            }
                        }
                        .disabled(fx.kind == .aiBackup)
                    }
                    .fixedSize()
                    .help("Drop a ready-made set of effects on this range, or save this one to reuse")
                }
            }
            Picker("Effect", selection: $fx.kind) {
                Section("On the vocal") {
                    ForEach(VocalFXLayer.Kind.vocal.filter { $0 != .aiBackup || harmonize != nil }) { Text($0.title).tag($0) }
                }
                Section("On the beat / whole song") {
                    ForEach(VocalFXLayer.Kind.song) { Text($0.title).tag($0) }
                }
            }
            .frame(width: 320)
            .onChange(of: fx.kind) { _, k in
                switch k {   // sensible starting amounts per effect
                case .vocalGain, .volume: fx.amount = 3
                case .beatMute: fx.amount = -60
                case .beatPump: fx.amount = -8
                case .swell: fx.amount = -6; fx.size = 0.6
                case .stutter: if !["32nd", "16th", "8th"].contains(fx.note) { fx.note = "16th" }
                case .echo:
                    fx.amount = fx.amount > 0 || fx.amount < -24 ? -8 : fx.amount
                    if !["16th", "8th-triplet", "8th", "dotted-8th", "quarter"].contains(fx.note) { fx.note = "8th" }
                default: if fx.amount > 0 || fx.amount < -24 { fx.amount = -8 }
                }
            }
            Text(fx.kind.help).font(.caption).foregroundStyle(.secondary)

            GroupBox {
                VStack(alignment: .leading, spacing: 9) {
                    if let target = fx.target, let n = fx.ranges?.count {
                        HStack {
                            Text("On").frame(width: 70, alignment: .leading)
                            Text("\(target) (\(n)×)").font(.callout.weight(.semibold))
                            Spacer()
                            Button("Use a time range instead") { fx.ranges = nil; fx.target = nil }.controlSize(.small)
                        }
                    } else {
                    HStack {
                        Text("From").frame(width: 70, alignment: .leading)
                        Slider(value: Binding(get: { fx.start }, set: { v in
                            fx.start = v
                            if fx.end < v + 0.5 { fx.end = min(max(duration, 1), v + 0.5) }   // never an upside-down range
                        }), in: 0...max(duration, 1))
                        Text(time(fx.start)).monospacedDigit().frame(width: 56, alignment: .trailing)
                    }
                    HStack {
                        Text("To").frame(width: 70, alignment: .leading)
                        Slider(value: Binding(get: { fx.end }, set: { v in
                            fx.end = v
                            if fx.start > v - 0.5 { fx.start = max(0, v - 0.5) }
                        }), in: 0...max(duration, 1))
                        Text(time(fx.end)).monospacedDigit().frame(width: 56, alignment: .trailing)
                    }
                    HStack(spacing: 6) {
                        Spacer().frame(width: 70)
                        Button("This line") { if let r = lineRange(startAt) { fx.start = r.lowerBound; fx.end = r.upperBound } }
                            .controlSize(.small).disabled(lineRange(startAt) == nil)
                        Button("Next 4 bars") { fx.start = startAt; fx.end = min(duration, startAt + 16 * 60 / max(bpm, 1)) }
                            .controlSize(.small)
                        Button("Whole song") { fx.start = 0; fx.end = duration }.controlSize(.small)
                        Spacer()
                        Text("\(String(format: "%.1f", fx.end - fx.start)) s").font(.caption).foregroundStyle(.secondary)
                    }
                    }
                    Divider()
                    switch fx.kind {
                    case .reverb:
                        knob("Room size", $fx.size, 0...1, label: fx.size < 0.33 ? "small room" : fx.size < 0.7 ? "hall" : "huge")
                    case .echo:
                        HStack {
                            Text("Repeat every").frame(width: 70, alignment: .leading)
                            Picker("", selection: Binding(get: { fx.delayMs == nil ? fx.note : "free" },
                                                          set: { v in if v == "free" { fx.delayMs = fx.delayMs ?? 250 } else { fx.delayMs = nil; fx.note = v } })) {
                                Text("1/16 (fast)").tag("16th")
                                Text("1/8 triplet").tag("8th-triplet")
                                Text("1/8").tag("8th")
                                Text("Dotted 1/8").tag("dotted-8th")
                                Text("1/4 (slow)").tag("quarter")
                                Text("Free (ms)").tag("free")
                            }
                            .labelsHidden().frame(width: 150)
                            Text(String(format: "= %.0f ms", fx.delayMs ?? 60000 / max(bpm, 1) * (["16th": 0.25, "8th-triplet": 1.0 / 3, "8th": 0.5, "dotted-8th": 0.75, "quarter": 1.0][fx.note] ?? 0.5)))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if fx.delayMs != nil {
                            knob("Delay", Binding(get: { fx.delayMs ?? 250 }, set: { fx.delayMs = $0 }), 40...1500,
                                 label: String(format: "%.0f ms", fx.delayMs ?? 250))
                        }
                        knob("Repeats", $fx.feedback, 0.1...0.8, label: fx.feedback < 0.3 ? "few" : fx.feedback < 0.6 ? "some" : "lots")
                        knob("Wash", Binding(get: { fx.wash ?? 0 }, set: { fx.wash = $0 > 0.02 ? $0 : nil }), 0...1,
                             label: (fx.wash ?? 0) < 0.02 ? "dry repeats" : (fx.wash ?? 0) < 0.6 ? "reverb on repeats" : "big wash")
                    case .backup:
                        HStack {
                            Text("Harmony").frame(width: 70, alignment: .leading)
                            Picker("", selection: $fx.interval) {
                                ForEach(VocalFXLayer.intervals, id: \.0) { Text($0.1).tag($0.0) }
                            }
                            .labelsHidden().frame(width: 180)
                        }
                    case .double, .radio, .tapeStop, .fadeIn, .fadeOut:
                        EmptyView()
                    case .autotune:
                        knob("Retune", Binding(get: { fx.strength ?? 0.8 }, set: { fx.strength = $0 }), 0...1,
                             label: (fx.strength ?? 0.8) < 0.4 ? "natural" : (fx.strength ?? 0.8) < 0.85 ? "tight" : "hard (T-Pain)")
                        Text("Snaps to the song's key from its plan.").font(.caption).foregroundStyle(.secondary)
                    case .stutter:
                        HStack {
                            Text("Slice").frame(width: 70, alignment: .leading)
                            Picker("", selection: $fx.note) {
                                Text("1/32 (buzz)").tag("32nd")
                                Text("1/16").tag("16th")
                                Text("1/8").tag("8th")
                            }
                            .pickerStyle(.segmented).labelsHidden().frame(width: 260)
                        }
                    case .swell:
                        knob("Size", $fx.size, 0...1, label: fx.size < 0.4 ? "short rush" : fx.size < 0.75 ? "swell" : "huge")
                    case .pan:
                        knob("Side", Binding(get: { fx.position ?? -0.6 }, set: { fx.position = $0 }), -1...1,
                             label: abs(fx.position ?? -0.6) < 0.1 ? "center" : String(format: "%.0f%% %@", abs(fx.position ?? -0.6) * 100,
                                                                                         (fx.position ?? -0.6) < 0 ? "left" : "right"))
                        HStack {
                            Text("").frame(width: 70)
                            Toggle("Sweep side to side", isOn: Binding(get: { fx.autoPan ?? false }, set: { fx.autoPan = $0 }))
                            if fx.autoPan == true {
                                Picker("", selection: $fx.note) {
                                    Text("Fast (1/4)").tag("quarter")
                                    Text("Slow (1/2)").tag("half")
                                }
                                .labelsHidden().frame(width: 130)
                                .onAppear { if !["quarter", "half"].contains(fx.note) { fx.note = "half" } }
                            }
                        }
                    case .tone:
                        knob("Bass", Binding(get: { fx.bass ?? 0 }, set: { fx.bass = $0 }), -12...12,
                             label: String(format: "%+.0f dB", fx.bass ?? 0))
                        knob("Treble", Binding(get: { fx.treble ?? 0 }, set: { fx.treble = $0 }), -12...12,
                             label: String(format: "%+.0f dB", fx.treble ?? 0))
                    case .beatPump, .volume:
                        EmptyView()   // uses the knob below
                    case .vocalGain, .beatMute:
                        EmptyView()   // uses the Amount knob below
                    case .filterSweep:
                        Picker("Direction", selection: Binding(get: { (fx.fromHz ?? 300) < (fx.toHz ?? 18000) },
                                                                set: { up in fx.fromHz = up ? 300 : 18000; fx.toHz = up ? 18000 : 300 })) {
                            Text("Opens up (build-up)").tag(true)
                            Text("Closes down (fade into muffled)").tag(false)
                        }
                        .pickerStyle(.segmented).frame(width: 420)
                    case .aiBackup:
                        HStack(spacing: 10) {
                            Text("Harmonies").frame(width: 70, alignment: .leading)
                            if let job, job.isRunning {
                                ProgressView(value: job.overall).frame(width: 160)
                                Text(job.message).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            } else if fx.stemIsCurrent {
                                Label("Ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.callout)
                                Button("Make new ones") { generate() }.controlSize(.small)
                            } else {
                                Button(fx.ranges == nil ? "Generate harmonies (about 1 min)" : "Generate backing vocals (a few min)") { generate() }
                                    .buttonStyle(.borderedProminent).controlSize(.small)
                                if fx.stemPath != nil { Text("Range changed: make them again").font(.caption).foregroundStyle(.orange) }
                            }
                            if let e = job?.error { Text(e).font(.caption).foregroundStyle(.red).lineLimit(2) }
                        }
                    }
                    switch fx.kind {
                    case .vocalGain:
                        knob("Change", $fx.amount, -12...12, label: String(format: "%+.0f dB", fx.amount))
                    case .beatMute:
                        knob("Beat level", $fx.amount, -60...0, label: fx.amount <= -59 ? "gone" : String(format: "%.0f dB", fx.amount))
                    case .beatPump:
                        knob("Duck", $fx.amount, -18...(-2), label: String(format: "%.0f dB", fx.amount))
                    case .volume:
                        knob("Change", $fx.amount, -12...12, label: String(format: "%+.0f dB", fx.amount))
                        Picker("Turn up", selection: Binding(get: { fx.part ?? "all" }, set: { fx.part = $0 })) {
                            Text("The whole song").tag("all")
                            Text("Just the beat").tag("beat")
                        }
                        .pickerStyle(.segmented).frame(width: 320)
                    case .radio, .tapeStop, .fadeIn, .fadeOut, .filterSweep, .autotune, .stutter, .pan, .tone:
                        EmptyView()
                    default:
                        knob("Amount", $fx.amount, -24...0, label: String(format: "%.0f dB", fx.amount))
                    }
                }
                .padding(4)
            }

            HStack {
                Button { Task { await runPreview() } } label: { Label("Preview", systemImage: "play.fill") }
                    .keyboardShortcut(.space, modifiers: [])
                if player.playing != nil { Button("Stop") { player.stop() } }
                if busy { ProgressView().controlSize(.small); Text("Mixing…").font(.caption).foregroundStyle(.secondary) }
                Spacer()
            }
            if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red).font(.callout) }

            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                Button(layer == nil ? "Add as layer" : "Update layer") { onDone(fx); dismiss() }
                    .buttonStyle(.borderedProminent)
                    .disabled(fx.kind == .aiBackup && !fx.stemIsCurrent)
                    .help(fx.kind == .aiBackup && !fx.stemIsCurrent ? "Generate the harmonies first" : "")
            }
        }
        .padding(20)
        .frame(width: 560)
        .onAppear {
            if let layer { fx = layer; return }
            fx.bpm = bpm
            if let r = lineRange(startAt) { fx.start = r.lowerBound; fx.end = r.upperBound }
            else { fx.start = startAt; fx.end = min(duration, startAt + 8) }
        }
        .onDisappear { player.stop() }
    }

    private func knob(_ title: String, _ v: Binding<Double>, _ r: ClosedRange<Double>, label: String) -> some View {
        HStack {
            Text(title).frame(width: 70, alignment: .leading)
            Slider(value: v, in: r)
            Text(label).font(.caption).foregroundStyle(.secondary).frame(width: 80, alignment: .trailing)
        }
    }

    private func time(_ s: Double) -> String { String(format: "%d:%04.1f", Int(s) / 60, s.truncatingRemainder(dividingBy: 60)) }

    private func generate() {
        guard let harmonize else { return }
        let out = stemURL(fx.id)
        let range = (fx.start, fx.end)
        let j = harmonize(fx, out)
        job = j
        let spots = fx.ranges
        j.onFinish = { j in
            guard j.error == nil else { return }
            fx.stemPath = out.path
            fx.stemStart = range.0
            fx.stemEnd = range.1
            fx.stemRanges = spots
        }
    }

    private func runPreview() async {
        error = nil
        busy = true
        defer { busy = false }
        do {
            let url = try await preview(fx)
            player.play(url, from: max(0, fx.start - 1))
        } catch { self.error = error.localizedDescription }
    }
}
