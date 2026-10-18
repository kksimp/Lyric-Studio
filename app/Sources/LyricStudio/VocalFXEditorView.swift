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
    @Environment(\.dismiss) private var dismiss

    @State private var fx = VocalFXLayer(kind: .reverb, start: 0, end: 10)
    @State private var busy = false
    @State private var error: String?
    @State private var player = Player()
    @State private var job: RenderJob?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(layer == nil ? "Add a vocal effect" : "Tune vocal effect").font(.title2.weight(.semibold))
            Picker("", selection: $fx.kind) {
                ForEach(VocalFXLayer.Kind.allCases.filter { $0 != .aiBackup || harmonize != nil }) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden()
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
                        Slider(value: $fx.start, in: 0...max(duration, 1)) { _ in fx.end = max(fx.end, fx.start + 0.5) }
                        Text(time(fx.start)).monospacedDigit().frame(width: 56, alignment: .trailing)
                    }
                    HStack {
                        Text("To").frame(width: 70, alignment: .leading)
                        Slider(value: $fx.end, in: 0...max(duration, 1)) { _ in fx.start = min(fx.start, fx.end - 0.5) }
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
                            Text("Repeat on").frame(width: 70, alignment: .leading)
                            Picker("", selection: $fx.note) {
                                Text("8th notes").tag("8th")
                                Text("Quarter notes").tag("quarter")
                            }
                            .pickerStyle(.segmented).labelsHidden().frame(width: 240)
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
                    case .double:
                        EmptyView()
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
                    knob("Amount", $fx.amount, -24...0, label: String(format: "%.0f dB", fx.amount))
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
