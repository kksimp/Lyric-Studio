import AVFoundation
import SwiftUI

/// "Add a sound" to a take: pick an effect, tune it by ear (instant previews, no AI), then
/// either keep it as a plain layer or let the AI blend it into the mix (~45 s, re-renders only
/// a short window around the sound).
struct SoundEditorView: View {
    enum Kind: String, CaseIterable, Identifiable {
        case bassdrop, impact, riser
        var id: String { rawValue }
        var title: String { ["bassdrop": "Bass drop", "impact": "Impact", "riser": "Riser"][rawValue]! }
        var help: String {
            switch self {
            case .bassdrop: return "808-style punch, then a deep note that slides down."
            case .impact: return "One big hit with a low boom."
            case .riser: return "Noise that builds up and ends right on the spot you pick."
            }
        }
        /// Words for the AI so it knows what was added.
        var describe: String {
            switch self {
            case .bassdrop: return "heavy 808 bass drop"
            case .impact: return "big cinematic impact hit"
            case .riser: return "white noise riser build-up"
            }
        }
        var pitchRange: ClosedRange<Double> { self == .riser ? 150...1200 : 30...110 }
        var defaultPitch: Double { self == .riser ? 400 : (self == .impact ? 45 : 55) }
        var lengthRange: ClosedRange<Double> { self == .riser ? 1...10 : 0.5...6 }
        var defaultLength: Double { self == .riser ? 4 : (self == .impact ? 1.5 : 2.5) }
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
    @Environment(\.dismiss) private var dismiss

    @State private var kind: Kind = .bassdrop
    @State private var at: Double = 0
    @State private var pitch: Double = 55
    @State private var length: Double = 2.5
    @State private var drop: Double = 12
    @State private var punch: Double = 0.6
    @State private var drive: Double = 0.5
    @State private var gain: Double = -4
    @State private var strength: Strength = .medium

    @State private var duration: Double = 0
    @State private var busy: String?
    @State private var error: String?
    @State private var blendJob: RenderJob?
    @State private var player = Player()
    @State private var work = FileManager.default.temporaryDirectory
        .appendingPathComponent("LyricStudio-sound-\(UUID().uuidString)", isDirectory: true)

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add a sound").font(.title2.weight(.semibold))
            Text(take.deletingPathExtension().lastPathComponent).font(.callout).foregroundStyle(.secondary)

            Picker("Sound", selection: $kind) {
                ForEach(Kind.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .onChange(of: kind) { _, k in pitch = k.defaultPitch; length = k.defaultLength }
            Text(kind.help).font(.caption).foregroundStyle(.secondary)

            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(kind == .riser ? "Ends at" : "Starts at").frame(width: 80, alignment: .leading)
                        Slider(value: $at, in: 0...max(duration, 1))
                        Text(timeString(at)).monospacedDigit().frame(width: 60, alignment: .trailing)
                    }
                    HStack(spacing: 6) {
                        Spacer().frame(width: 80)
                        ForEach([-1.0, -0.1, 0.1, 1.0], id: \.self) { d in
                            Button(d > 0 ? "+\(fmt(d))s" : "\(fmt(d))s") { at = min(max(0, at + d), duration) }
                                .controlSize(.small)
                        }
                    }
                    knob(kind == .riser ? "Start tone" : "Pitch", $pitch, kind.pitchRange, unit: "Hz", digits: 0)
                    knob("Length", $length, kind.lengthRange, unit: "s", digits: 1)
                    if kind == .bassdrop { knob("Slide down", $drop, 0...24, unit: "semitones", digits: 0) }
                    knob("Punch", $punch, 0...1, unit: "", digits: 2)
                    if kind != .riser { knob("Grit", $drive, 0...1, unit: "", digits: 2) }
                    knob("Volume", $gain, -18...6, unit: "dB", digits: 1)
                }
                .padding(4)
            }

            HStack {
                Button { Task { await preview(soundOnly: true) } } label: { Label("Sound only", systemImage: "speaker.wave.2") }
                Button { Task { await preview(soundOnly: false) } } label: { Label("Preview in song", systemImage: "play.fill") }
                    .keyboardShortcut(.space, modifiers: [])
                if player.playing != nil { Button("Stop") { player.stop() } }
                Spacer()
                if let busy { ProgressView().controlSize(.small); Text(busy).font(.caption).foregroundStyle(.secondary) }
            }

            Divider()

            HStack {
                Text("AI blend").frame(width: 80, alignment: .leading)
                Picker("", selection: $strength) {
                    ForEach(Strength.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 260)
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
                Button("Save without AI") { Task { await saveLayered() } }
                    .disabled(busy != nil || blendJob?.isRunning == true)
                Button("Blend with AI (about 45 s)") { Task { await blend() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(busy != nil || blendJob?.isRunning == true)
            }
        }
        .padding(20)
        .frame(width: 620)
        .task {
            try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            duration = (try? AVAudioPlayer(contentsOf: take).duration) ?? 0
            at = min(duration / 3, max(0, duration - 8))
        }
        .onDisappear {
            player.stop()
            try? FileManager.default.removeItem(at: work)
        }
    }

    // MARK: Views

    private func knob(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, unit: String, digits: Int) -> some View {
        HStack {
            Text(title).frame(width: 80, alignment: .leading)
            Slider(value: value, in: range)
            Text(String(format: "%.\(digits)f", value.wrappedValue) + (unit.isEmpty ? "" : " \(unit)"))
                .monospacedDigit().frame(width: 100, alignment: .trailing).foregroundStyle(.secondary)
        }
    }

    private func timeString(_ s: Double) -> String { String(format: "%d:%04.1f", Int(s) / 60, s.truncatingRemainder(dividingBy: 60)) }
    private func fmt(_ d: Double) -> String { abs(d) < 1 ? String(format: "%.1f", d) : String(format: "%.0f", d) }

    // MARK: Engine calls

    private var soundURL: URL { work.appendingPathComponent("sound.wav") }
    private var layeredURL: URL { work.appendingPathComponent("layered.wav") }

    /// Runs a quick (no-model) engine command and returns its last JSON line.
    private func quick(_ args: [String]) async throws -> [String: Any] {
        try await withCheckedThrowingContinuation { cont in
            let p = Engine.process(args)
            let out = Pipe()
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            p.terminationHandler = { proc in
                let data = out.fileHandleForReading.readDataToEndOfFile()
                let last = data.split(separator: 0x0A).last.map { Data($0) } ?? Data()
                if proc.terminationStatus == 0, let obj = try? JSONSerialization.jsonObject(with: last) as? [String: Any] {
                    cont.resume(returning: obj)
                } else {
                    cont.resume(throwing: EngineError.failed("The sound tool failed (exit \(proc.terminationStatus))."))
                }
            }
            do { try p.run() } catch { cont.resume(throwing: error) }
        }
    }

    private func makeSound() async throws {
        var args = ["sound", "--kind", kind.rawValue, "--pitch", "\(pitch)", "--length", "\(length)",
                    "--punch", "\(punch)", "--drive", "\(drive)", "--out", soundURL.path]
        if kind == .bassdrop { args += ["--drop", "\(drop)"] }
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

    private var outName: String {
        let base = take.deletingPathExtension().lastPathComponent
        return "\(base) + \(kind.title.lowercased()) at \(timeString(at).replacingOccurrences(of: ":", with: "."))"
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
        var args = ["blend", layeredURL.path, "--start", "\(range.0)", "--end", "\(range.1)",
                    "--strength", strength.rawValue, "--describe", kind.describe, "--style", style,
                    "--name", outName + " (AI blend)", "--out", outFolder.path]
        if let plan = planURL { args += ["--plan", plan.path] }
        job.run(args: args) { j in
            if let f = j.finishedFile { onSaved(f); dismiss() }
        }
    }

    /// Renders save "<take>.plan.json" (tempo, key, caption); blends reuse it.
    private var planURL: URL? {
        var name = take.deletingPathExtension().lastPathComponent
        if let r = name.range(of: " + ") { name = String(name[..<r.lowerBound]) }  // a take made from a take
        let u = take.deletingLastPathComponent().appendingPathComponent(name + ".plan.json")
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }

    private func copyPlan(to name: String) {
        guard let p = planURL else { return }
        let dest = outFolder.appendingPathComponent(name + ".plan.json")
        try? FileManager.default.removeItem(at: dest)
        try? FileManager.default.copyItem(at: p, to: dest)
    }
}
