import AVFoundation
import SwiftUI

/// Loading takes and word timing, building the mix from the layers (no AI), and saving or baking
/// it into a new take.
extension EditView {
    func fxEditor(_ existing: VocalFXLayer?) -> some View {
        VocalFXEditorView(
            duration: player.duration > 0 ? player.duration : (timing?.duration ?? 180),
            bpm: planBPM ?? 90,
            lineRange: { t in lineRange(at: t) },
            preview: { fx in try await mixPreview(with: fx) },
            layer: existing,
            startAt: player.currentTime,
            harmonize: take == nil ? nil : { fx, out in
                let j = RenderJob(mode: .draft)
                let lyrics = FileManager.default.temporaryDirectory.appendingPathComponent("LyricStudio-harm-\(UUID().uuidString).txt")
                try? linesSung(fx.start, fx.end).write(to: lyrics, atomically: true, encoding: .utf8)
                var args = ["harmonize", take!.path, "--start", "\(fx.start)", "--end", "\(fx.end)", "--lyrics", lyrics.path,
                            "--style", song.file.renderStyle, "--out", out.path]
                if let ranges = fx.ranges, let d = try? JSONSerialization.data(withJSONObject: ranges), let js = String(data: d, encoding: .utf8) {
                    args += ["--words", js, "--timing", WordTiming.url(for: take!).path]
                }
                if let plan = planURL { args += ["--plan", plan.path] }
                j.run(args: args) { _ in }
                return j
            },
            stemURL: { id in
                take!.deletingPathExtension().appendingPathExtension("harmony-\(id.uuidString.prefix(8)).wav")
            },
            onDone: { fx in
                if let i = stack.vocalFX.firstIndex(where: { $0.id == fx.id }) { stack.vocalFX[i] = fx } else { stack.vocalFX.append(fx) }
                autoMix(focus: fx.start)
            },
            onPreset: { layers in
                stack.vocalFX += layers
                autoMix(focus: layers.first?.start ?? player.currentTime)
            })
    }

    var planBPM: Double? {
        guard let p = planURL, let d = try? Data(contentsOf: p),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        let bpm = (o["bpm"] as? Double) ?? (o["bpm"] as? Int).map(Double.init)
        return (bpm ?? 0) > 0 ? bpm : nil   // 0 = "planner chose": treat as unknown, never divide by it
    }

    /// Mix the take + visible layers + `fx` (replacing its old version), no AI.
    func mixPreview(with fx: VocalFXLayer) async throws -> URL {
        guard let take else { throw EngineError.failed("No take selected.") }
        var st = stack
        st.vocalFX.removeAll { $0.id == fx.id }
        var on = fx
        on.enabled = true
        st.vocalFX.append(on)
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("LyricStudio-fx-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let spec = work.appendingPathComponent("spec.json")
        try st.engineSpec(take: take, timing: timing != nil ? WordTiming.url(for: take) : nil, plan: planURL).write(to: spec)
        let out = work.appendingPathComponent("mix.wav")
        _ = try await Engine.quick(["compose", spec.path, "--out", out.path])
        return out
    }

    // MARK: Engine

    var stemsDir: URL {
        library.rendersFolder(for: song).appendingPathComponent(".stems", isDirectory: true)
    }

    func loadRenders() {
        let dir = library.rendersFolder(for: song)
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.creationDateKey])) ?? []
        func made(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast }
        // edit the lossless wav when there is one
        let byName = Dictionary(grouping: files.filter { ["mp3", "wav"].contains($0.pathExtension) }) {
            $0.deletingPathExtension().lastPathComponent
        }
        renders = byName.values.compactMap { g in g.first { $0.pathExtension == "wav" } ?? g.first }.sorted { made($0) > made($1) }
        // `--args -editTake "<take name>"` opens that take (for testing).
        if take == nil, let name = UserDefaults.standard.string(forKey: "editTake") {
            take = renders.first { $0.deletingPathExtension().lastPathComponent == name }
        }
        if take == nil || !renders.contains(take!) {
            if let t = take, let wav = renders.first(where: { $0.deletingPathExtension() == t.deletingPathExtension() }) {
                take = wav
            } else {
                take = renders.first
            }
        }
    }

    func loadTake() {
        autoMixTask?.cancel()   // a mix being built for the old take must not start playing over this one
        player.stop()
        preview = nil
        selected = nil
        loadedTake = nil
        chat.proposal = []   // a plan made for another take would point at the wrong words
        chat.changes = []
        guard let take else { timing = nil; edits = nil; stack = LayerStack(); peaks = []; return }
        stack = LayerStack.load(for: take)
        history.removeAll()
        future.removeAll()
        if let t = WordTiming.load(for: take) {
            timing = t
            // word changes left from an older word list (re-run, replaced take) can't point past it
            stack.words.removeAll { $0.i >= t.words.count || ($0.group ?? 0) >= t.words.count }
            var e = WordEdits(t)
            e.apply(stack.words)
            edits = e
            groupOf = Dictionary(stack.words.map { ($0.i, $0.group ?? $0.i) }, uniquingKeysWith: { a, _ in a })
            let rate = Int((t.match_rate * 100).rounded())
            let added = t.words.filter(\.isExtra).count, left = t.words.filter(\.isSkipped).count
            var creative = ""
            if added > 0 || left > 0 {
                creative = " The AI changed your lyrics a little:" + (added > 0 ? " \(added) added (green, +)" : "")
                    + (added > 0 && left > 0 ? "," : "") + (left > 0 ? " \(left) left out (crossed out)" : "") + "."
            }
            note = "\(t.words.count) words, \(rate)% heard clearly. Dimmed words are best guesses between their neighbours.\(creative)"
            peaks = []
            loadPeaks(t)
        } else {
            timing = nil
            edits = nil
            peaks = []
            note = nil
        }
        if let p = pendingNote { note = p; pendingNote = nil }   // "Saved/Baked …" must survive the reload
        gridPhase = nil
        barPhase = nil
        if let bpm = planBPM {
            let path = take.path
            Task { @MainActor in
                if let r = try? await Engine.quick(["beatgrid", path, "--bpm", "\(bpm)"]), self.take?.path == path {
                    gridPhase = r["phase"] as? Double
                    barPhase = r["bar_phase"] as? Double
                }
            }
        }
        // load the take paused so the scrubber works right away (`-loadTakeAt` for testing)
        player.play(take, from: max(0, UserDefaults.standard.double(forKey: "loadTakeAt")))
        player.pause()
        DispatchQueue.main.async { loadedTake = take }
    }

    func findWords() {
        guard let take else { return }
        library.save(song)
        let j = RenderJob(mode: .draft)
        job = j
        busy = "words"
        j.run(args: ["words", take.path, "--lyrics", song.url.path, "--stems-dir", stemsDir.path,
                     "--out", WordTiming.url(for: take).path]) { _ in busy = nil; loadTake() }
    }

    func loadPeaks(_ t: WordTiming) {
        let path = t.stems?["vocals"] ?? t.take
        let step = peakStep
        let forTake = take
        Task.detached(priority: .userInitiated) {
            guard let f = try? AVAudioFile(forReading: URL(fileURLWithPath: path)),
                  let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)),
                  (try? f.read(into: buf)) != nil, let ch = buf.floatChannelData else { return }
            let n = Int(buf.frameLength), hop = max(1, Int(f.processingFormat.sampleRate * step))
            var out = [Float](repeating: 0, count: n / hop + 1)
            for k in 0..<out.count {
                var m: Float = 0
                let a = k * hop, b = min(n, a + hop)
                if a < b { for s in a..<b { m = max(m, abs(ch[0][s])) } }
                out[k] = m
            }
            let result = out
            await MainActor.run { if self.take == forTake { peaks = result } }   // a slow load for the previous take must not win
        }
    }

    var planURL: URL? {
        guard let take else { return nil }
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

    func specFile() throws -> URL {
        guard let take else { throw EngineError.failed("No take selected.") }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("LyricStudio-mix-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let spec = work.appendingPathComponent("spec.json")
        let timingURL = timing != nil ? WordTiming.url(for: take) : nil
        try stack.engineSpec(take: take, timing: timingURL, plan: planURL).write(to: spec)
        return spec
    }

    /// After a layer is shown or hidden: rebuild the mix and keep listening. If it was playing,
    /// carry on from the same moment in the new mix; otherwise play from just before the change.
    func autoMix(focus: Double?) {
        autoMixTask?.cancel()
        let wasPlaying = player.isPlaying
        let resumeAt = player.currentTime
        autoMixTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))  // several quick clicks = one rebuild
            guard !Task.isCancelled, let take else { return }
            let from = wasPlaying ? resumeAt : max(0, (focus ?? resumeAt) - 1.5)
            if !stack.hasActiveChanges {                    // everything hidden: just the take
                preview = nil
                player.play(take, from: from)
                return
            }
            busy = "Updating the mix…"
            defer { busy = nil }
            do {
                let spec = try specFile()
                let out = spec.deletingLastPathComponent().appendingPathComponent("mix.wav")
                let r = try await Engine.quick(["compose", spec.path, "--out", out.path])
                guard !Task.isCancelled, self.take == take else { return }
                let starts = (r["regions"] as? [[Double]])?.compactMap(\.first) ?? []
                preview = (url: out, start: starts.min() ?? 0)
                player.play(out, from: from)
            } catch {
                note = error.localizedDescription
            }
        }
    }

    /// `engine.py compose`: the take plus every visible layer, no AI (a few seconds).
    func hearMix() async {
        let mixFor = take
        if let p = preview { player.play(p.url, from: max(0, p.start - 1.5)); return }
        busy = "Mixing the layers…"
        defer { busy = nil }
        do {
            let spec = try specFile()
            let out = spec.deletingLastPathComponent().appendingPathComponent("mix.wav")
            let r = try await Engine.quick(["compose", spec.path, "--out", out.path])
            guard take == mixFor else { return }   // you switched takes while it mixed
            let starts = (r["regions"] as? [[Double]])?.compactMap(\.first) ?? []
            let p = (url: out, start: starts.min() ?? 0)
            preview = p
            player.play(out, from: max(0, p.start - 1.5))
        } catch {
            note = error.localizedDescription
        }
    }

    /// Timing for a take made from this one: same words, at the edited times if word edits are on.
    func timingForNewTake(at url: URL, resung: [[Double]]? = nil) {
        guard var t = timing, let edits else { return }
        if let resung, !resung.isEmpty { t.resung = (t.resung ?? []) + resung }
        if stack.wordsEnabled {
            for i in t.words.indices { t.words[i].start = edits.spans[i].start; t.words[i].end = edits.spans[i].end }
        }
        t.take = url.path
        t.stems = nil  // the new take needs its own vocal split before it can be word-edited again
        if let d = try? JSONEncoder().encode(t) { try? d.write(to: WordTiming.url(for: url), options: .atomic) }
    }

    /// `name`, or "name 2", "name 3"… so a new take never replaces an earlier one (or inherits its
    /// layers, word timing or vocal split).
    static func freeName(_ name: String, in folder: URL) -> String {
        let fm = FileManager.default
        let have = Set((try? fm.contentsOfDirectory(atPath: folder.path)) ?? [])
        let stems = Set((try? fm.contentsOfDirectory(atPath: folder.appendingPathComponent(".stems").path)) ?? [])
        func taken(_ n: String) -> Bool { stems.contains(n) || have.contains { $0.hasPrefix(n + ".") } }
        if !taken(name) { return name }
        var k = 2
        while taken("\(name) \(k)") { k += 1 }
        return "\(name) \(k)"
    }

    func save(bake: Bool, quality: String = "best") async {
        guard let take else { return }
        let folder = library.rendersFolder(for: song)
        let base = take.deletingPathExtension().lastPathComponent
        let name = Self.freeName(base + " + layers" + (bake ? (quality == "best" ? " (AI blend, best)" : " (AI blend)") : ""),
                                 in: folder)
        let spec: URL
        do { spec = try specFile() } catch { note = error.localizedDescription; return }

        if !bake {
            busy = "Saving…"
            defer { busy = nil }
            let dest = folder.appendingPathComponent(name + ".wav")
            do {
                _ = try await Engine.quick(["compose", spec.path, "--out", dest.path])
                if let plan = planURL { try? FileManager.default.copyItem(at: plan, to: folder.appendingPathComponent(name + ".plan.json")) }
                timingForNewTake(at: dest)
                pendingNote = "Saved “\(name)”. The original take and its layers are untouched: pick it under Take to go back."
                note = pendingNote
                loadRenders()
                self.take = dest
            } catch { note = error.localizedDescription }
            return
        }
        let j = RenderJob(mode: .final)
        job = j
        busy = "bake"
        j.run(args: ["bake", spec.path, "--strength", strength.rawValue, "--quality", quality, "--style", song.file.renderStyle,
                     "--name", name, "--out", folder.path]) { j in
            busy = nil
            guard let f = j.finishedFile else {
                if j.errorKind == "cancelled" { note = "Bake cancelled. Nothing was saved." }
                return
            }
            let wav = f.deletingPathExtension().appendingPathExtension("wav")
            // the AI re-sang the blended spots: their words need relearning (offered in Edit mix)
            let regions = (j.result["regions"] as? [[Double]]) ?? []
            timingForNewTake(at: wav, resung: regions)
            pendingNote = "Baked “\(name)”. The original take and its layers are untouched: pick it under Take to go back."
            note = pendingNote
            loadRenders()
            self.take = wav
        }
    }
}
