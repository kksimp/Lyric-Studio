import AVFoundation
import SwiftUI

/// Step 3: the word editor and the take's layers.
/// Every lyric word is a block on a timeline over the vocal waveform. Press play and the sung word
/// lights up; pause, drag a word's edge to stretch or shorten it. Word edits and added sounds are
/// switchable layers (like Photoshop): hear the mix in seconds, then save it as-is or bake it with
/// the AI into a new clean take.
struct EditView: View {
    @Environment(Library.self) private var library
    @Bindable var song: Song
    @Binding var take: URL?
    var onBack: () -> Void

    @State private var timing: WordTiming?
    @State private var edits: WordEdits?
    @State private var stack = LayerStack()
    @State private var selected: Int?
    @State private var pps: Double = 260          // pixels per second (words are tight to their syllables)
    @State private var peaks: [Float] = []         // vocal waveform, one value per 20 ms
    @State private var player = Player()
    @State private var job: RenderJob?
    @State private var busy: String?
    @State private var note: String?
    @State private var preview: (url: URL, start: Double)?
    @State private var strength: SoundEditorView.Strength = .light
    @State private var renders: [URL] = []
    @State private var editingLayer: SoundLayer?
    @State private var editingFX: VocalFXLayer?
    @State private var chat = ChatModel()
    @State private var gridPhase: Double?
    @State private var barPhase: Double?
    @State private var addingFX = false
    @State private var addingLayer = false
    @State private var loadedTake: URL?
    /// word index -> the word you dragged that moved it (each dragged word is its own layer)
    @State private var groupOf: [Int: Int] = [:]
    @State private var history: [LayerStack] = []
    @State private var future: [LayerStack] = []
    @State private var restoring = false
    @State private var lastChange = Date.distantPast
    @State private var userScrolling = false
    @State private var timelineDragging = false
    @State private var scrollPos = ScrollPosition(edge: .leading)
    @State private var viewWidth: Double = 0
    @State private var autoMixTask: Task<Void, Never>?

    private let peakStep = 0.02

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                header
                if let timing, let edits {
                    KaraokeLine(timing: timing, spans: activeSpans, time: player.url == nil ? nil : player.currentTime,
                                current: currentWord, selected: selected)
                    timeline(timing, edits)
                    NowPlayingBar(player: player)
                    wordControls(edits)
                } else {
                    emptyState
                    if player.url != nil { NowPlayingBar(player: player) }
                }
                mixControls
                Spacer(minLength: 0)
                ChatBar(chat: chat, send: sendChat)
                HStack {
                    Button(action: onBack) { Label("Back to beat", systemImage: "arrow.left") }
                    Spacer()
                    if let note { Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                }
            }
            LayersPanel(stack: $stack, timing: timing,
                        onAdd: { addingLayer = true },
                        onEdit: { editingLayer = $0 },
                        onToggleWord: { g in toggleWordLayer(g); autoMix(focus: edits?.spans[g].start) },
                        onToggleSound: { l in autoMix(focus: l.kind == "riser" ? max(0, l.at - l.length) : l.at) },
                        onAddFX: { addingFX = true },
                        onEditFX: { editingFX = $0 },
                        onToggleFX: { f in autoMix(focus: f.start) },
                        onDeleteWord: deleteWordLayer,
                        onSelectWord: { select($0) })
                .frame(width: 300)
        }
        .padding(20)
        .onAppear {
            loadRenders(); loadTake()
            if UserDefaults.standard.bool(forKey: "openFXEditor") { addingFX = true }  // testing
            if let m = UserDefaults.standard.string(forKey: "chatTest") {                 // testing
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { sendChat(m) }
            }
        }
        .onChange(of: take) { _, _ in loadTake() }
        .onChange(of: edits) { _, e in
            guard let e, loadedTake == take else { return }
            stack.words = e.layerChanges(groupOf: groupOf)
        }
        .onChange(of: stack) { old, st in
            guard let take, loadedTake == take else { return }
            st.save(for: take)
            preview = nil
            if !restoring {
                // changes within 0.7 s (one drag) become a single undo step
                if Date().timeIntervalSince(lastChange) > 0.7 { history.append(old); if history.count > 100 { history.removeFirst() } }
                lastChange = Date()
                future.removeAll()
            }
        }
        .onDisappear { player.stop() }
        .sheet(isPresented: $addingLayer) {
            if let take {
                SoundEditorView(take: take, outFolder: library.rendersFolder(for: song), style: song.file.style,
                                onSaved: { _ in }, layer: nil, onLayer: { stack.sounds.append($0) },
                                startAt: player.url != nil ? player.currentTime : nil)
            }
        }
        .sheet(isPresented: $addingFX) { fxEditor(nil) }
        .sheet(item: $editingFX) { fx in fxEditor(fx) }
        .sheet(item: $editingLayer) { layer in
            if let take {
                SoundEditorView(take: take, outFolder: library.rendersFolder(for: song), style: song.file.style,
                                onSaved: { _ in }, layer: layer, onLayer: { updated in
                                    if let i = stack.sounds.firstIndex(where: { $0.id == updated.id }) { stack.sounds[i] = updated }
                                })
            }
        }
    }

    // MARK: Header / empty

    private var header: some View {
        HStack {
            Text("Take").font(.headline)
            Picker("", selection: $take) {
                ForEach(renders, id: \.self) { Text($0.deletingPathExtension().lastPathComponent).tag(Optional($0)) }
            }
            .labelsHidden().frame(maxWidth: 520)
            Spacer()
            if timing != nil {
                Image(systemName: "minus.magnifyingglass").foregroundStyle(.secondary)
                Slider(value: $pps, in: 40...400).frame(width: 140)
                Image(systemName: "plus.magnifyingglass").foregroundStyle(.secondary)
            }
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 10) {
            if take == nil {
                Text("Make a take on the Beat step first, then come back to edit it.")
                    .foregroundStyle(.secondary)
            } else if let job, job.isRunning, job.mode == .draft, busy == "words" {
                Text("Finding when each word is sung…").font(.headline)
                ProgressView(value: job.overall)
                Text(job.message).font(.caption).foregroundStyle(.secondary)
                Text("First time per take only: about a minute (splits the vocals, then lines up every word).")
                    .font(.caption).foregroundStyle(.tertiary)
            } else {
                Text("To edit words, I first need to find when each one is sung in this take. (Sound layers work without it.)")
                if let e = job?.error, busy == nil { Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
                Button("Find the words (about 1 min)") { findWords() }
                    .buttonStyle(.borderedProminent)
                    .disabled(take == nil || song.file.lyricLines.isEmpty || job?.isRunning == true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: Timeline

    /// Word times for what's playing: edited times while hearing the mix with word edits on.
    private var activeSpans: [WordEdits.Span] {
        guard let edits else { return [] }
        return preview?.url == player.url && player.url != nil && stack.wordsEnabled ? edits.spans : edits.original
    }

    private var currentWord: Int? {
        guard timing != nil, player.url != nil else { return nil }
        let t = player.currentTime
        let spans = activeSpans
        var lo = 0, hi = spans.count - 1, found: Int?
        while lo <= hi {
            let mid = (lo + hi) / 2
            if spans[mid].start <= t { found = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        guard let i = found else { return nil }
        let next = i + 1 < spans.count ? spans[i + 1].start : .infinity
        return t < max(spans[i].end, min(next, spans[i].end + 0.25)) ? i : nil
    }

    private func timeline(_ timing: WordTiming, _ edits: WordEdits) -> some View {
        let width = max(1, timing.duration * pps)
        return ScrollView(.horizontal, showsIndicators: true) {
            ZStack(alignment: .topLeading) {
                TimeRuler(duration: timing.duration, pps: pps).frame(width: width, height: 16)
                // sound layers as tinted bands under the words
                ForEach(stack.sounds.filter(\.enabled)) { l in
                    let start = l.kind == "riser" ? max(0, l.at - l.length) : l.at
                    let len = l.rhythm == "one" ? l.length : Double(l.bars * 4) * 60 / max(l.bpm, 1)
                    RoundedRectangle(cornerRadius: 3).fill(Color.purple.opacity(0.35))
                        .frame(width: max(4, len * pps), height: 10)
                        .overlay(Text(l.title).font(.system(size: 8)).lineLimit(1).padding(.horizontal, 3), alignment: .leading)
                        .offset(x: start * pps, y: 152)
                        .onTapGesture { editingLayer = l }
                }
                ForEach(stack.vocalFX.filter(\.enabled)) { f in
                    ForEach(Array(f.spans.enumerated()), id: \.offset) { _, r in
                        RoundedRectangle(cornerRadius: 3).fill(Color.teal.opacity(0.35))
                            .frame(width: max(6, (r.upperBound - r.lowerBound) * pps), height: 10)
                            .overlay(Text(f.title).font(.system(size: 8)).lineLimit(1).padding(.horizontal, 3), alignment: .leading)
                            .offset(x: r.lowerBound * pps, y: 162)
                            .onTapGesture { editingFX = f }
                    }
                }
                Waveform(peaks: peaks, step: peakStep, pps: pps)
                    .frame(width: width, height: 70).offset(y: 40)
                // click or drag along the ruler/waveform to scrub (the view holds still under you)
                Color.clear.frame(width: width, height: 112).contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { g in
                            guard player.url != nil else { return }
                            timelineDragging = true
                            player.isScrubbing = true
                            player.currentTime = min(max(0, g.location.x / pps), player.duration)
                        }
                        .onEnded { g in
                            player.isScrubbing = false
                            player.seek(to: min(max(0, g.location.x / pps), player.duration))
                            timelineDragging = false
                        })
                ForEach(Array(lineStarts(timing, edits).enumerated()), id: \.offset) { _, item in
                    Text("L\(item.line + 1)").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                        .offset(x: item.x, y: 20)
                }
                ForEach(edits.spans.indices, id: \.self) { i in
                    WordBlock(word: timing.words[i].displayText,
                              span: edits.spans[i],
                              pps: pps,
                              isCurrent: currentWord == i,
                              isSelected: selected == i,
                              isChanged: edits.spans[i] != edits.original[i],
                              isGuess: !timing.words[i].matched,
                              isAdlib: timing.words[i].isAdlib,
                              isExtra: timing.words[i].isExtra,
                              isSkipped: !timing.words[i].isShown,
                              isHeardDifferent: timing.words[i].differs,
                              onTap: { select(i) },
                              onResize: { edge, t in resize(i, edge: edge, to: t) })
                }
                if player.url != nil {
                    Rectangle().fill(Color.accentColor).frame(width: 2, height: 150)
                        .offset(x: player.currentTime * pps, y: 16)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: width, height: 178, alignment: .topLeading)
        }
        .scrollPosition($scrollPos)
        .frame(height: 194)
        .background(Color(nsColor: .textBackgroundColor).opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        // Scrolling the timeline yourself moves the playhead to the middle of the view (and the
        // scrubber below follows); the app's own follow-the-playhead scrolling doesn't.
        .onScrollGeometryChange(for: CGRect.self) { g in CGRect(origin: g.contentOffset, size: g.containerSize) } action: { _, r in
            viewWidth = r.width
            guard userScrolling, player.url != nil else { return }
            player.isScrubbing = true
            player.currentTime = min(max(0, (r.minX + r.width / 2) / pps), player.duration)
        }
        .onScrollPhaseChange { _, phase in
            userScrolling = phase == .interacting || phase == .tracking || phase == .decelerating
            if phase == .idle && player.isScrubbing && !timelineDragging {
                player.isScrubbing = false
                player.seek(to: player.currentTime)
            }
        }
        // Glide with the playhead every frame (playing, or dragging the scrubber below) instead of
        // jumping a second at a time. Holds still while you drag on or scroll the timeline itself.
        .onChange(of: player.currentTime) { _, t in
            guard !userScrolling, !timelineDragging else { return }
            follow(t, width: width)
        }
        .onChange(of: pps) { _, _ in follow(player.currentTime, width: width) }
        .onAppear { follow(player.currentTime, width: width) }
        .onChange(of: selected) { _, i in
            if let i { withAnimation(.easeOut(duration: 0.25)) { follow(edits.spans[i].start, width: width) } }
        }
    }

    private func fxEditor(_ existing: VocalFXLayer?) -> some View {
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
                            "--style", song.file.style, "--out", out.path]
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

    // MARK: Chat

    private struct SectionInfo { let name: String; let occurrence: Int; let first: Int; let last: Int; let start: Double; let end: Double }

    /// Sections from the .lyric tags, with times from the word timing (lines are 1-based).
    private var sections: [SectionInfo] {
        guard timing != nil, edits != nil else { return [] }
        var runs: [(String, Int, Int)] = []
        var current: String?
        var idx = 0
        for raw in song.file.lyrics.components(separatedBy: "\n") {
            let t = raw.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { continue }
            if LyricFile.isTag(t) { current = String(t.dropFirst().dropLast()); continue }
            idx += 1
            if let c = current {
                if let last = runs.last, last.0 == c, last.2 == idx - 1 { runs[runs.count - 1].2 = idx } else { runs.append((c, idx, idx)) }
            }
        }
        var count: [String: Int] = [:]
        return runs.compactMap { name, a, b in
            guard let s = lineStart(a), let e = lineEnd(b) else { return nil }
            count[name, default: 0] += 1
            return SectionInfo(name: name, occurrence: count[name]!, first: a, last: b, start: s, end: e)
        }
    }

    private func wordIndices(line n: Int) -> [Int] {
        guard let timing else { return [] }
        return timing.words.indices.filter { timing.words[$0].line == n - 1 }
    }
    private func lineStart(_ n: Int) -> Double? { wordIndices(line: n).first.flatMap { edits?.spans[$0].start } }
    private func lineEnd(_ n: Int) -> Double? { wordIndices(line: n).last.flatMap { edits?.spans[$0].end } }

    private var layerNames: [(name: String, visible: Bool)] {
        stack.sounds.map { l in
            let tone = ["808", "kick", "bassdrop", "impact"].contains(l.kind) ? String(format: ", %.0f Hz", l.pitch) : ""
            return ("\(l.title.replacingOccurrences(of: " · ", with: " ")) at \(time(l.at))\(tone), \(String(format: "%+.0f", l.gain)) dB", l.enabled)
        }
            + stack.vocalFX.map { ("\($0.title)\($0.target.map { " on \($0)" } ?? "") at \(time($0.start))", $0.enabled) }
            + stack.wordLayers.map { w in (timing.map { t in "word edit “\(t.words[w.group].word)”" } ?? "word edit", w.visible) }
    }

    private func time(_ s: Double) -> String { String(format: "%d:%04.1f", Int(s) / 60, s.truncatingRemainder(dividingBy: 60)) }

    private func songContext() -> [String: Any] {
        let t = player.currentTime
        var ctx: [String: Any] = ["bpm": planBPM ?? 0, "duration": player.duration, "playhead": t,
                                  "presets": PresetStore.all.map(\.name)]
        if let timing {
            ctx["lines"] = timing.lines.indices.compactMap { n -> [String: Any]? in
                guard let s = lineStart(n + 1) else { return nil }
                return ["n": n + 1, "start": s, "text": timing.lines[n]]
            }
            if let i = edits?.spans.firstIndex(where: { $0.end >= t }) { ctx["playhead_line"] = timing.words[i].line + 1 }
        }
        ctx["sections"] = sections.map { ["name": $0.name, "occurrence": $0.occurrence, "first_line": $0.first,
                                          "last_line": $0.last, "start": $0.start, "end": $0.end] }
        ctx["layers"] = layerNames.map { ["name": $0.name, "visible": $0.visible] }
        if let take { ctx["take"] = take.deletingPathExtension().lastPathComponent }
        return ctx
    }

    private func sendChat(_ text: String) {
        chat.messages.append(.init(fromUser: true, text: text))
        chat.thinking = true
        chat.proposal = []
        Task { @MainActor in
            defer { chat.thinking = false }
            do {
                let (reply, actions) = try await chat.ask(text, context: songContext())
                var steps: [ChatModel.Step] = []
                var skipped: [String] = []
                for a in actions {
                    if let s = await resolveAsync(a) { steps.append(s) } else { skipped.append(whyNot(a)) }
                }
                var answer = reply.isEmpty ? (steps.isEmpty ? "I'm not sure what to change. Can you say it another way?" : "Here's the plan:") : reply
                if !skipped.isEmpty {
                    answer = steps.isEmpty ? skipped.joined(separator: " ") : answer + "\n" + skipped.joined(separator: " ")
                }
                chat.messages.append(.init(fromUser: false, text: answer))
                chat.proposal = steps
            } catch EngineError.busy {
                chat.messages.append(.init(fromUser: false, text: "I'm busy with a render or bake right now. Ask me again when it's done."))
            } catch {
                chat.messages.append(.init(fromUser: false, text: "Something went wrong: \(error.localizedDescription)"))
            }
        }
    }

    /// A plain explanation for an action that couldn't be turned into a step.
    private func whyNot(_ a: [String: Any]) -> String {
        let type = a["type"] as? String ?? ""
        if ["adjust_layer", "hide_layer", "show_layer", "remove_layer"].contains(type) {
            let name = a["layer"] as? String ?? "that"
            return "There's no “\(name)” layer on this take\(take.map { $0.lastPathComponent.contains(" + ") ? " (it's baked into the audio)" : "" } ?? ""), so I can't change it. I can add a new layer on top instead."
        }
        if type == "stretch_word" { return "I couldn't find that word to stretch." }
        if timing == nil { return "I need the words found first (press “Find the words”) to place that." }
        return "I couldn't place one step (\(type))."
    }

    /// resolve(), plus anything that needs a quick look at the audio first (matching a bass note).
    private func resolveAsync(_ a: [String: Any]) async -> ChatModel.Step? {
        guard a["type"] as? String == "add_sound", let m = a["match_bass_at"], let take else { return resolve(a) }
        let at = (m as? Bool) == true ? (whereTime(a["where"]) ?? rangeTimes(a["range"]).map { ($0.0, "") })?.0 : whereTime(m)?.0
        guard let at, let r = try? await Engine.quick(["bassnote", take.path, "--at", "\(at)"]),
              let hz = r["note_hz"] as? Double, let note = r["note"] as? String else { return resolve(a) }
        var b = a
        b["_pitch"] = hz
        b["_note"] = note
        return resolve(b)
    }

    private func norm(_ s: String) -> String {
        var t = s.lowercased().filter { $0.isLetter || $0.isNumber }
        if t.hasSuffix("s") && t.count > 3 { t.removeLast() }
        return t
    }

    private func section(_ name: String, _ occurrence: Int) -> SectionInfo? {
        let all = sections
        let exact = all.filter { norm($0.name) == norm(name) }
        if let s = exact.first(where: { $0.occurrence == occurrence }) ?? (occurrence <= exact.count && occurrence > 0 ? exact[occurrence - 1] : nil) {
            return s
        }
        let loose = all.filter { norm($0.name).hasPrefix(norm(name)) || norm(name).hasPrefix(norm($0.name)) }
        return occurrence > 0 && occurrence <= loose.count ? loose[occurrence - 1] : loose.first
    }

    /// A moment in the song from the AI's WHERE (plus a description for the step).
    private func whereTime(_ w: Any?) -> (Double, String)? {
        guard let w = w as? [String: Any] else { return (player.currentTime, "at the playhead (\(time(player.currentTime)))") }
        if w["here"] != nil { return (player.currentTime, "at the playhead (\(time(player.currentTime)))") }
        if let t = (w["time"] as? Double) ?? (w["time"] as? Int).map(Double.init) { return (t, "at \(time(t))") }
        if let n = w["line"] as? Int, let t = lineStart(n) { return (t, "at the start of L\(n) (\(time(t)))") }
        if let name = w["section"] as? String, let s = section(name, w["occurrence"] as? Int ?? 1) {
            return (s.start, "at the start of \(s.name) #\(s.occurrence) (\(time(s.start)))")
        }
        if let word = w["word"] as? String, let timing, let edits {
            let hits = timing.words.indices.filter { norm(timing.words[$0].word) == norm(word) && !timing.words[$0].isSkipped }
            let k = (w["occurrence"] as? Int ?? 1) - 1
            if k >= 0, k < hits.count { let t = edits.spans[hits[k]].start; return (t, "on “\(timing.words[hits[k]].word)” (\(time(t)))") }
        }
        return nil
    }

    /// RANGE {"word": "x", "occurrence": "all" | n}: the spots where that word is sung.
    private func wordSpots(_ r: Any?) -> (spots: [[Double]], label: String)? {
        guard let r = r as? [String: Any], let timing, let edits else { return nil }
        if let phrase = r["phrase"] as? String { return phraseSpots(phrase, word: r["word"] as? String, occurrence: r["occurrence"]) }
        guard let word = r["word"] as? String else { return nil }
        let hits = timing.words.indices.filter { norm(timing.words[$0].word) == norm(word) }
        guard !hits.isEmpty else { return nil }
        let pick: [Int]
        if let n = r["occurrence"] as? Int { pick = n >= 1 && n <= hits.count ? [hits[n - 1]] : [] } else { pick = hits }
        guard !pick.isEmpty else { return nil }
        let shown = timing.words[pick[0]].word.trimmingCharacters(in: .punctuationCharacters)
        return (pick.map { spot($0) },
                pick.count == 1 ? "“\(shown)” (\(time(edits.spans[pick[0]].start)))" : "every “\(shown)”")
    }

    /// [start, end, next word's start]: the engine follows a held word to its sung end but not past
    /// the next word.
    private func spot(_ i: Int) -> [Double] {
        guard let edits else { return [] }
        let next = i + 1 < edits.spans.count ? edits.spans[i + 1].start : (player.duration > 0 ? player.duration : edits.spans[i].end + 2)
        return [edits.spans[i].start, edits.spans[i].end, next]
    }

    /// RANGE {"phrase": "took her to the O", "word": "O"}: every time the phrase is sung, the spot of
    /// that word inside it (or the whole phrase when no word is given).
    private func phraseSpots(_ phrase: String, word: String?, occurrence: Any?) -> (spots: [[Double]], label: String)? {
        guard let timing, let edits else { return nil }
        let ph = phrase.split(whereSeparator: { $0 == " " }).map { norm(String($0)) }.filter { !$0.isEmpty }
        guard !ph.isEmpty else { return nil }
        let ws = timing.words.map { norm($0.word) }
        var starts: [Int] = []
        var i = 0
        while i + ph.count <= ws.count {
            if Array(ws[i..<i + ph.count]) == ph { starts.append(i); i += ph.count } else { i += 1 }
        }
        if let n = occurrence as? Int { starts = n >= 1 && n <= starts.count ? [starts[n - 1]] : [] }
        guard !starts.isEmpty else { return nil }
        let inner = word.map(norm)
        let k = inner.flatMap { w in ph.lastIndex(of: w) }       // e.g. "O" is the 5th word of the phrase
        let spots: [[Double]] = starts.map { st in
            if let k { return spot(st + k) }
            var r = spot(st + ph.count - 1)
            r[0] = edits.spans[st].start
            return r
        }
        let shownPhrase = "“\(phrase)”"
        let label = k != nil ? "“\(word!)” in \(shownPhrase)" : shownPhrase
        return (spots, starts.count == 1 ? "\(label) (\(time(spots[0][0])))" : "every \(label)")
    }

    /// A stretch of the song from the AI's RANGE.
    private func rangeTimes(_ r: Any?) -> (Double, Double, String)? {
        if let w = wordSpots(r), let a = w.spots.first?.first, let b = w.spots.last?.last { return (a, b, w.label) }
        let dur = player.duration > 0 ? player.duration : (timing?.duration ?? 0)
        guard let r = r as? [String: Any] else { return nil }
        if r["whole_song"] != nil { return (0, dur, "the whole song") }
        if let n = r["line"] as? Int, let a = lineStart(n), let b = lineEnd(n) { return (max(0, a - 0.15), min(dur, b + 0.15), "L\(n)") }
        if let ls = r["lines"] as? [Int], ls.count == 2, let a = lineStart(ls[0]), let b = lineEnd(ls[1]) {
            return (max(0, a - 0.15), min(dur, b + 0.15), "L\(ls[0])–L\(ls[1])")
        }
        if let name = r["section"] as? String, let s = section(name, r["occurrence"] as? Int ?? 1) {
            return (max(0, s.start - 0.15), min(dur, s.end + 0.15), "\(s.name) #\(s.occurrence)")
        }
        if let sec = (r["here_seconds"] as? Double) ?? (r["here_seconds"] as? Int).map(Double.init) {
            let a = player.currentTime
            return (a, min(dur, a + sec), "the next \(Int(sec)) s from the playhead")
        }
        if let t = r["time"] as? [Double], t.count == 2 { return (t[0], t[1], "\(time(t[0]))–\(time(t[1]))") }
        if let f = whereTime(r["from"] ?? ["here": true]), let to = r["to"], let e = whereTime(to), e.0 > f.0 {
            return (f.0, e.0, "\(time(f.0)) until \(e.1.replacingOccurrences(of: "at the start of ", with: ""))")
        }
        return nil
    }

    /// How many beats into the song's bar time `t` is (0 = downbeat), for locking patterns to it.
    private func phaseInBar(_ t: Double) -> Double? {
        guard let bpm = planBPM, bpm > 0, let bar = barPhase ?? gridPhase else { return nil }
        let beats = (t - bar) / (60 / bpm)
        return ((beats.truncatingRemainder(dividingBy: 4)) + 4).truncatingRemainder(dividingBy: 4).rounded()
    }

    enum Grid { case bar, beat, sixteenth }

    /// Beat-aware placement: nearest bar start, beat or 16th of the song's own grid.
    private func snap(_ t: Double, to grid: Grid) -> Double {
        guard let bpm = planBPM, bpm > 0 else { return t }
        let beat = 60 / bpm
        let (phase, step): (Double?, Double) = switch grid {
        case .bar: (barPhase ?? gridPhase, 4 * beat)
        case .beat: (gridPhase, beat)
        case .sixteenth: (gridPhase, beat / 4)
        }
        guard let phase else { return t }
        return max(0, phase + ((t - phase) / step).rounded() * step)
    }

    private enum LayerRef { case sound(UUID), fx(UUID), word(Int) }

    /// "1:16" or "76.4" mentioned in a layer name -> seconds.
    private func mentionedTime(_ name: String) -> Double? {
        if let m = name.range(of: #"(\d+):(\d{1,2}(?:\.\d+)?)"#, options: .regularExpression) {
            let parts = name[m].split(separator: ":")
            if parts.count == 2, let mi = Double(parts[0]), let se = Double(parts[1]) { return mi * 60 + se }
        }
        return nil
    }

    private func findLayer(_ name: String) -> LayerRef? {
        let q = norm(name.replacingOccurrences(of: #"\bat\s+\d+:\d+(\.\d+)?"#, with: "", options: .regularExpression))
        guard !q.isEmpty else { return nil }
        let matches = stack.sounds.filter { l in
            let names = [l.title, l.kind, SoundEditorView.Kind(rawValue: l.kind)?.title ?? ""].map(norm)
            return names.contains(where: { !$0.isEmpty && ($0.contains(q) || q.contains($0)) })
        }
        if let t = mentionedTime(name), let best = matches.min(by: { abs($0.at - t) < abs($1.at - t) }) { return .sound(best.id) }
        if let l = matches.last { return .sound(l.id) }
        for f in stack.vocalFX.reversed() where norm(f.title).contains(q) || q.contains(norm(f.title)) || q.contains(norm(f.kind.rawValue)) {
            return .fx(f.id)
        }
        if let timing {
            for w in stack.wordLayers where q.contains(norm(timing.words[w.group].word)) { return .word(w.group) }
        }
        return nil
    }

    /// Turn one AI action into a concrete step (nil if it can't be placed).
    private func resolve(_ a: [String: Any]) -> ChatModel.Step? {
        switch a["type"] as? String {
        case "add_sound":
            guard let raw = a["sound"] as? String, let kind = SoundEditorView.Kind(rawValue: raw == "808" ? "808" : raw) else { return nil }
            if let w = wordSpots(a["where"] ?? a["range"]), w.spots.count > 1 {   // e.g. a crash on every "shit"
                let gain = (a["volume_db"] as? Double) ?? (SoundEditorView.Kind.drums.contains(kind) ? -6 : -4)
                let layers = w.spots.map { sp -> SoundLayer in
                    let at = (a["free_timing"] as? Bool) == true ? sp[0] : snap(sp[0], to: .sixteenth)
                    return SoundLayer(kind: kind.rawValue, rhythm: "one", bars: 1, bpm: planBPM ?? 90, swing: 0, at: at,
                                      pitch: kind.defaultPitch, length: kind.defaultLength, drop: kind.defaultSlide, punch: 0.5,
                                      drive: kind.defaultDrive, gain: gain, describe: kind.describe)
                }
                return .init(text: "Add \(kind.title) on \(w.label) (\(layers.count)×)") {
                    stack.sounds += layers
                    autoMix(focus: layers.first?.at)
                }
            }
            let range = rangeTimes(a["range"])
            guard let (t, wdesc) = range.map({ ($0.0, "from \($0.2)") }) ?? whereTime(a["where"]) else { return nil }
            var pattern = a["pattern"] as? String ?? (range != nil ? "every-beat" : "one")
            if SoundEditorView.Rhythm(rawValue: pattern) == nil { pattern = "one" }
            let beat = 60 / (planBPM ?? 90)
            let free = (a["free_timing"] as? Bool) == true
            // beat-aware unless asked: patterns start on a bar, single hits on a beat (a riser ends on one)
            let at = free ? t : snap(t, to: .beat)
            var span: Double?
            var bars = a["bars"] as? Int ?? 4
            if let range, pattern != "one" {
                let end = free ? range.1 : snap(range.1, to: .beat)
                span = max(beat, end - at)
                bars = max(1, Int((span! / (4 * beat)).rounded(.up)))
            }
            let gain = (a["volume_db"] as? Double) ?? (a["volume_db"] as? Int).map(Double.init) ?? (SoundEditorView.Kind.drums.contains(kind) ? -6 : -4)
            var pitch = kind.defaultPitch
            var length = kind.defaultLength
            var noteText = ""
            if let hz = num(a["pitch_hz"]), hz > 0 {
                pitch = hz
                noteText = String(format: " at %.0f Hz", hz)
            } else if let hz = a["_pitch"] as? Double, [.eight08, .kick, .bassdrop].contains(kind) {
                pitch = hz
                noteText = " in \(a["_note"] as? String ?? "the same note") (matched to the bass at that spot)"
            }
            if kind == .eight08 && pattern == "half" { length = min(2 * beat * 0.95, 2.5) }   // let each boom ring
            if kind == .eight08 && pattern == "whole" { length = min(4 * beat * 0.95, 3.0) }
            var layer = SoundLayer(kind: kind.rawValue, rhythm: pattern, bars: bars, bpm: planBPM ?? 90, swing: 0, at: at,
                                   pitch: pitch, length: length, drop: kind == .eight08 ? 0.5 : kind.defaultSlide, punch: 0.5,
                                   drive: kind.defaultDrive, gain: gain,
                                   describe: pattern == "one" ? kind.describe : "\(kind.describe) playing \(pattern)")
            layer.span = span
            layer.phaseBeats = phaseInBar(at)
            if let f = (a["fade_out_seconds"] as? Double) ?? (a["fade_out_seconds"] as? Int).map(Double.init), f > 0 { layer.fadeOut = f }
            let rtitle = SoundEditorView.Rhythm(rawValue: pattern)?.title.lowercased() ?? pattern
            let what = pattern == "one" ? kind.title : (span != nil ? "\(kind.title) \(rtitle)" : "\(kind.title) \(rtitle) for \(bars) bars")
            let fade = layer.fadeOut.map { String(format: ", fading out over %.0f s", $0) } ?? ""
            return .init(text: "Add \(what)\(noteText) \(wdesc)\(fade)") { stack.sounds.append(layer); autoMix(focus: at) }
        case "add_vocal_effect", "add_song_effect":
            guard let e = a["effect"] as? String, let (s, t, rdesc) = rangeTimes(a["range"]) else { return nil }
            let map: [String: VocalFXLayer.Kind] = ["reverb": .reverb, "echo": .echo, "double": .double, "backup": .backup,
                                                     "ai_harmonies": .aiBackup, "harmonies": .aiBackup, "radio": .radio,
                                                     "vocal_gain": .vocalGain, "beat_dropout": .beatMute, "beat_mute": .beatMute,
                                                     "filter_build": .filterSweep, "filter_sweep": .filterSweep, "tape_stop": .tapeStop,
                                                     "fade_in": .fadeIn, "fade_out": .fadeOut,
                                                     "autotune": .autotune, "auto_tune": .autotune, "stutter": .stutter,
                                                     "swell": .swell, "reverse_reverb": .swell, "pan": .pan, "tone": .tone, "eq": .tone,
                                                     "beat_pump": .beatPump, "pump": .beatPump, "sidechain": .beatPump,
                                                     "volume": .volume, "song_volume": .volume]
            guard let kind = map[e] else { return nil }
            var fx = VocalFXLayer(kind: kind, start: s, end: t)
            if let w = wordSpots(a["range"]) {
                fx.ranges = w.spots
                fx.target = w.label
            }
            let times = fx.ranges.map { " (\($0.count)×)" } ?? ""
            let washed = fx.wash != nil ? " (washed: reverb on the repeats)" : ""
            fx.bpm = planBPM ?? 90
            if let v = (a["amount_db"] as? Double) ?? (a["amount_db"] as? Int).map(Double.init) { fx.amount = v }
            if let v = a["size"] as? Double { fx.size = min(1, max(0, v)) }
            if kind == .echo, let w = num(a["wash"]), w > 0 { fx.wash = min(1, w) }
            if kind == .echo, let ms = num(a["delay_ms"]), ms > 0 { fx.delayMs = min(1500, ms) }
            if kind == .echo, let n = a["note"] as? String, ["16th", "8th-triplet", "8th", "dotted-8th", "quarter"].contains(n) { fx.note = n }
            if kind == .vocalGain { fx.amount = num(a["gain_db"]) ?? num(a["amount_db"]) ?? 3 }
            if kind == .beatMute { fx.amount = num(a["depth_db"]) ?? -60 }
            if kind == .filterSweep {
                let down = (a["direction"] as? String) == "down"
                fx.fromHz = down ? 18000 : 300
                fx.toHz = down ? 300 : 18000
            }
            if let v = a["interval"] as? String, VocalFXLayer.intervals.contains(where: { $0.0 == v }) { fx.interval = v }
            switch kind {
            case .autotune:
                let style = (a["style"] as? String)?.lowercased() ?? ""
                fx.strength = num(a["strength"]).map { min(1, max(0, $0)) }
                    ?? (style.contains("hard") || style.contains("robot") || style.contains("t-pain") ? 1.0
                        : style.contains("soft") || style.contains("natural") ? 0.4 : 0.8)
            case .stutter:
                let n = (a["note"] as? String) ?? "16th"
                fx.note = ["32nd", "16th", "8th"].contains(n) ? n : "16th"
            case .swell:
                fx.size = num(a["size"]).map { min(1, max(0, $0)) } ?? 0.6
                fx.amount = num(a["amount_db"]) ?? -6
            case .pan:
                let side = (a["side"] as? String)?.lowercased()
                fx.position = num(a["position"]).map { min(1, max(-1, $0)) } ?? (side == "right" ? 0.7 : side == "center" ? 0 : -0.7)
                fx.autoPan = (a["auto"] as? Bool) ?? (side == "sweep" || side == "auto")
                if fx.autoPan == true { fx.note = (a["note"] as? String) == "quarter" ? "quarter" : "half" }
            case .tone:
                fx.bass = num(a["bass_db"]).map { min(12, max(-12, $0)) } ?? 0
                fx.treble = num(a["treble_db"]).map { min(12, max(-12, $0)) } ?? 0
            case .beatPump:
                fx.amount = num(a["depth_db"]).map { min(-2, max(-18, $0)) } ?? -8
            case .volume:
                fx.amount = num(a["gain_db"]) ?? num(a["amount_db"]) ?? 3
                fx.part = (a["part"] as? String) == "beat" ? "beat" : "all"
            default: break
            }
            if kind == .aiBackup {
                let mins = fx.ranges.map { max(1, Int((Double(Set($0.map { Int($0[0] / 8) }).count) * 1.2).rounded())) } ?? 1
                return .init(text: "Have the AI sing backing vocals on \(rdesc)\(times) (about \(mins) min)") { generateHarmonies(fx) }
            }
            return .init(text: "Add \(kind.title.lowercased())\(washed) on \(rdesc)\(times)") { stack.vocalFX.append(fx); autoMix(focus: s) }
        case "apply_preset":
            guard let name = a["preset"] as? String, let p = PresetStore.find(name),
                  let (s, t, rdesc) = rangeTimes(a["range"]) else { return nil }
            let w = wordSpots(a["range"])
            let layers = p.apply(start: s, end: t, ranges: w?.spots, target: w?.label, bpm: planBPM ?? 90)
            let times = w.map { " (\($0.spots.count)×)" } ?? ""
            return .init(text: "Use the “\(p.name)” preset on \(rdesc)\(times): \(layers.map { $0.title.lowercased() }.joined(separator: " + "))") {
                stack.vocalFX += layers
                autoMix(focus: s)
            }
        case "stretch_word":
            guard let word = a["word"] as? String, let timing, let edits else { return nil }
            let secs = (a["seconds"] as? Double) ?? (a["seconds"] as? Int).map(Double.init) ?? 0.2
            let line = a["line"] as? Int
            guard let i = timing.words.indices.first(where: { norm(timing.words[$0].word) == norm(word) && (line == nil || timing.words[$0].line == line! - 1) })
                    ?? timing.words.indices.first(where: { norm(timing.words[$0].word) == norm(word) }) else { return nil }
            let newEnd = edits.spans[i].end + secs
            return .init(text: "Make “\(timing.words[i].word)” (L\(timing.words[i].line + 1)) \(String(format: "%.2f", abs(secs))) s \(secs >= 0 ? "longer" : "shorter")") {
                resize(i, edge: .end, to: newEnd)
                autoMix(focus: edits.spans[i].start)
            }
        case "adjust_layer":
            guard let name = a["layer"] as? String, let ref = findLayer(name) else { return nil }
            let dv = num(a["volume_change_db"]) ?? 0
            let mv = num(a["move_seconds"]) ?? 0
            var parts: [String] = []
            if dv != 0 { parts.append(String(format: "%@ %.0f dB", dv > 0 ? "up" : "down", abs(dv))) }
            if mv != 0 { parts.append(String(format: "%.1f s %@", abs(mv), mv > 0 ? "later" : "earlier")) }
            switch ref {
            case .sound(let id):
                guard let l = stack.sounds.first(where: { $0.id == id }) else { return nil }
                let newPitch = pitch(for: l, a)
                if let p = newPitch { parts.append(String(format: "to %.0f Hz", p)) }
                return .init(text: "Change \(l.title) at \(time(l.at)): \(parts.joined(separator: ", "))") {
                    if let k = stack.sounds.firstIndex(where: { $0.id == id }) {
                        stack.sounds[k].gain = min(12, max(-30, stack.sounds[k].gain + dv))
                        stack.sounds[k].at = max(0, stack.sounds[k].at + mv)
                        if let p = newPitch { stack.sounds[k].pitch = p }
                        autoMix(focus: stack.sounds[k].at)
                    }
                }
            case .fx(let id):
                guard let f = stack.vocalFX.first(where: { $0.id == id }) else { return nil }
                // effect settings: echo timing / delay / wash / repeats, reverb size, a new level
                let note = (a["note"] as? String) ?? (a["echo_timing"] as? String)
                let validNote = note.flatMap { ["16th", "8th-triplet", "8th", "dotted-8th", "quarter"].contains($0) ? $0 : nil }
                let delay = num(a["delay_ms"]), wash = num(a["wash"]), reps = num(a["repeats"]) ?? num(a["feedback"])
                let size = num(a["size"]), level = num(a["amount_db"])
                if let validNote { parts.append("repeat every \(validNote.replacingOccurrences(of: "-", with: " "))") }
                if let delay { parts.append(String(format: "delay %.0f ms", delay)) }
                if let wash { parts.append(String(format: "wash %.0f%%", wash * 100)) }
                if let reps { parts.append(String(format: "repeats %.0f%%", reps * 100)) }
                if let size { parts.append(String(format: "room %.0f%%", size * 100)) }
                if let level { parts.append(String(format: "level %.0f dB", level)) }
                guard !parts.isEmpty else { return nil }
                return .init(text: "Change \(f.title)\(f.target.map { " on \($0)" } ?? ""): \(parts.joined(separator: ", "))") {
                    if let k = stack.vocalFX.firstIndex(where: { $0.id == id }) {
                        if let level { stack.vocalFX[k].amount = level } else if dv != 0 {
                            stack.vocalFX[k].amount = min(f.kind == .vocalGain ? 12 : 0, max(-60, stack.vocalFX[k].amount + dv))
                        }
                        if mv != 0 { stack.vocalFX[k].start += mv; stack.vocalFX[k].end += mv }
                        if let validNote { stack.vocalFX[k].note = validNote; stack.vocalFX[k].delayMs = nil }
                        if let delay { stack.vocalFX[k].delayMs = min(1500, max(20, delay)) }
                        if let wash { stack.vocalFX[k].wash = wash > 0.02 ? min(1, wash) : nil }
                        if let reps { stack.vocalFX[k].feedback = min(0.85, max(0.05, reps)) }
                        if let size { stack.vocalFX[k].size = min(1, max(0, size)) }
                        autoMix(focus: stack.vocalFX[k].start)
                    }
                }
            case .word: return nil
            }
        case "duplicate_layer":
            guard let name = a["layer"] as? String, case .sound(let id)? = findLayer(name),
                  let src = stack.sounds.first(where: { $0.id == id }) else { return nil }
            var copy = src
            copy.id = UUID()
            copy.enabled = true
            if let p = pitch(for: src, a) { copy.pitch = p }
            copy.gain = min(12, max(-30, src.gain + (num(a["volume_change_db"]) ?? 0)))
            copy.at = max(0, src.at + (num(a["move_seconds"]) ?? 0))
            var diff: [String] = []
            if copy.pitch != src.pitch { diff.append(String(format: "at %.0f Hz", copy.pitch)) }
            if copy.gain != src.gain { diff.append(String(format: "%+.0f dB", copy.gain - src.gain)) }
            if copy.at != src.at { diff.append("moved to \(time(copy.at))") }
            return .init(text: "Duplicate \(src.title) at \(time(src.at))\(diff.isEmpty ? "" : ", " + diff.joined(separator: ", "))") {
                stack.sounds.append(copy)
                autoMix(focus: copy.at)
            }
        case "hide_layer", "show_layer", "remove_layer":
            guard let name = a["layer"] as? String, let ref = findLayer(name), let type = a["type"] as? String else { return nil }
            let verb = type == "hide_layer" ? "Hide" : type == "show_layer" ? "Show" : "Remove"
            switch ref {
            case .sound(let id):
                guard let l = stack.sounds.first(where: { $0.id == id }) else { return nil }
                return .init(text: "\(verb) \(l.title)") {
                    if type == "remove_layer" { stack.sounds.removeAll { $0.id == id } }
                    else if let k = stack.sounds.firstIndex(where: { $0.id == id }) { stack.sounds[k].enabled = type == "show_layer" }
                    autoMix(focus: l.at)
                }
            case .fx(let id):
                guard let f = stack.vocalFX.first(where: { $0.id == id }) else { return nil }
                return .init(text: "\(verb) \(f.title) (\(time(f.start)))") {
                    if type == "remove_layer" { stack.vocalFX.removeAll { $0.id == id } }
                    else if let k = stack.vocalFX.firstIndex(where: { $0.id == id }) { stack.vocalFX[k].enabled = type == "show_layer" }
                    autoMix(focus: f.start)
                }
            case .word(let g):
                return .init(text: "\(verb) the word edit") {
                    if type == "remove_layer" { deleteWordLayer(g) }
                    else {
                        let visible = stack.words.contains { ($0.group ?? $0.i) == g }
                        if visible != (type == "show_layer") { toggleWordLayer(g) }
                    }
                    autoMix(focus: edits?.spans[g].start)
                }
            }
        case "hear_mix":
            return .init(text: "Play the mix") { Task { await hearMix() } }
        case "bake":
            let q = (a["quality"] as? String) == "fast" ? "fast" : "best"
            return .init(text: q == "best" ? "Bake it with the AI (best quality)" : "Bake it with the AI (fast)") {
                Task { await save(bake: true, quality: q) }
            }
        default:
            return nil
        }
    }

    private func num(_ v: Any?) -> Double? { (v as? Double) ?? (v as? Int).map(Double.init) }

    /// New tone for a layer from "pitch_hz" or "pitch_change_semitones" (nil = unchanged).
    private func pitch(for l: SoundLayer, _ a: [String: Any]) -> Double? {
        if let hz = num(a["pitch_hz"]), hz > 0 {
            let r = SoundEditorView.Kind(rawValue: l.kind)?.pitchRange ?? 20...20000
            return min(max(hz, min(r.lowerBound, 20)), r.upperBound)
        }
        if let st = num(a["pitch_change_semitones"]), st != 0 { return l.pitch * pow(2, st / 12) }
        return nil
    }

    /// Chat asked for AI harmonies: generate them, then add the layer and play it.
    private func generateHarmonies(_ fxIn: VocalFXLayer) {
        guard let take else { return }
        var fx = fxIn
        let out = take.deletingPathExtension().appendingPathExtension("harmony-\(fx.id.uuidString.prefix(8)).wav")
        let lyrics = FileManager.default.temporaryDirectory.appendingPathComponent("LyricStudio-harm-\(UUID().uuidString).txt")
        try? linesSung(fx.start, fx.end).write(to: lyrics, atomically: true, encoding: .utf8)
        var args = ["harmonize", take.path, "--start", "\(fx.start)", "--end", "\(fx.end)", "--lyrics", lyrics.path,
                    "--style", song.file.style, "--out", out.path]
        if let ranges = fx.ranges, let d = try? JSONSerialization.data(withJSONObject: ranges), let js = String(data: d, encoding: .utf8) {
            args += ["--words", js, "--timing", WordTiming.url(for: take).path]
        }
        if let plan = planURL { args += ["--plan", plan.path] }
        let j = RenderJob(mode: .final)
        job = j
        busy = "bake"   // shows the job's progress bar under the mix controls
        chat.messages.append(.init(fromUser: false, text: "Writing harmonies… I'll add them when they're ready."))
        j.run(args: args) { j in
            busy = nil
            guard j.error == nil else {
                chat.messages.append(.init(fromUser: false, text: "The harmonies failed: \(j.error ?? "")"))
                return
            }
            fx.stemPath = out.path
            fx.stemStart = fx.start
            fx.stemEnd = fx.end
            fx.stemRanges = fx.ranges
            guard self.take == take else {
                // you moved to another take while it ran: the harmonies belong to the one they were made for
                var other = LayerStack.load(for: take)
                other.vocalFX.append(fx)
                other.save(for: take)
                chat.messages.append(.init(fromUser: false, text: "Harmonies added to “\(take.deletingPathExtension().lastPathComponent)”."))
                return
            }
            stack.vocalFX.append(fx)
            chat.messages.append(.init(fromUser: false, text: "Harmonies added. Playing them now."))
            autoMix(focus: fx.start)
        }
    }

    /// The lyric lines sung between two times (for AI harmonies).
    private func linesSung(_ a: Double, _ b: Double) -> String {
        guard let timing, let edits else { return "" }
        var seen: [Int] = []
        for (i, w) in timing.words.enumerated() where edits.spans[i].end > a && edits.spans[i].start < b && !seen.contains(w.line) {
            seen.append(w.line)
        }
        return seen.map { timing.lines[$0] }.joined(separator: "\n")
    }

    /// Start/end of the lyric line sung around time `t` (or the next line in a pause).
    private func lineRange(at t: Double) -> ClosedRange<Double>? {
        guard let timing, let edits, !edits.spans.isEmpty else { return nil }
        let i = edits.spans.firstIndex { $0.end >= t } ?? edits.spans.count - 1
        let line = timing.words[i].line
        let idx = timing.words.indices.filter { timing.words[$0].line == line && !timing.words[$0].isSkipped }
        guard let a = idx.first, let b = idx.last else { return nil }
        return max(0, edits.spans[a].start - 0.15)...min(timing.duration, edits.spans[b].end + 0.15)
    }

    private var planBPM: Double? {
        guard let p = planURL, let d = try? Data(contentsOf: p),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        let bpm = (o["bpm"] as? Double) ?? (o["bpm"] as? Int).map(Double.init)
        return (bpm ?? 0) > 0 ? bpm : nil   // 0 = "planner chose": treat as unknown, never divide by it
    }

    /// Mix the take + visible layers + `fx` (replacing its old version), no AI.
    private func mixPreview(with fx: VocalFXLayer) async throws -> URL {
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

    /// Keep time `t` in the middle of the timeline view.
    private func follow(_ t: Double, width: Double) {
        let w = viewWidth > 0 ? viewWidth : 900
        let x = min(max(0, t * pps - w / 2), max(0, width - w))
        scrollPos.scrollTo(x: x)
    }

    private func lineStarts(_ t: WordTiming, _ e: WordEdits) -> [(line: Int, x: Double)] {
        var out: [(Int, Double)] = []
        var last = -1
        for (i, w) in t.words.enumerated() where w.line != last {
            out.append((w.line, e.spans[i].start * pps))
            last = w.line
        }
        return out
    }

    // MARK: Controls

    private func wordControls(_ edits: WordEdits) -> some View {
        HStack {
            // Space plays/pauses (the transport bar above has the visible button), arrows step words, ⌘B bakes
            EditShortcutKeys(togglePlay: togglePlay, stepWord: stepWord,
                             canBake: stack.hasActiveChanges && busy == nil && job?.isRunning != true) { q in
                Task { await save(bake: true, quality: q) }
            }
            if let i = selected, let timing {
                Text("“\(timing.words[i].displayText)”  \(fmt(edits.spans[i].start))–\(fmt(edits.spans[i].end))  (\(String(format: "%.2f", edits.spans[i].end - edits.spans[i].start)) s)")
                    .font(.callout.monospacedDigit())
                Button("−") { nudgeEnd(i, -0.05) }.help("Shorter by 0.05 s")
                Button("+") { nudgeEnd(i, 0.05) }.help("Longer by 0.05 s")
                if timing.words[i].differs { lyricPick(i, timing.words[i]) }
            } else {
                Text("Click a word to select it (or use ← →). Drag its right edge to stretch or shorten it, the left edge to start it earlier. Space plays, ⌘B bakes.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            differencesNav
        }
    }

    /// Per word: your lyric, or what the AI actually sang (a different word, a word it left out, or
    /// one it added). Saved with the take; the karaoke line, TikToks and exported lyrics follow it.
    private func lyricPick(_ i: Int, _ w: WordTiming.Word) -> some View {
        let mine = w.isExtra ? "(not in my lyrics)" : "“\(w.word)”"
        let sung = w.isSkipped ? "(not sung)" : "“\(w.isExtra ? w.word : (w.heard ?? w.word))”"
        return Picker("", selection: Binding(get: { w.usesSung }, set: { setUse(i, sung: $0) })) {
            Text("My lyric: \(mine)").tag(false)
            Text("What was sung: \(sung)").tag(true)
        }
        .pickerStyle(.segmented)
        .fixedSize()
        .help("Which version shows in the karaoke line, TikTok captions and the exported Lyrics.txt")
    }

    private func setUse(_ i: Int, sung: Bool) {
        guard var t = timing, let take, t.words.indices.contains(i) else { return }
        t.words[i].use = sung ? "sung" : "lyric"
        timing = t
        t.save(for: take)
    }

    /// Step through the spots where the AI sang something other than your lyrics.
    @ViewBuilder private var differencesNav: some View {
        if let timing {
            let diffs = timing.words.indices.filter { timing.words[$0].differs }
            if !diffs.isEmpty {
                HStack(spacing: 4) {
                    Button { jumpDiff(diffs, forward: false) } label: { Image(systemName: "chevron.left") }
                    Text("\(diffs.count) lyric change\(diffs.count == 1 ? "" : "s")").font(.caption).foregroundStyle(.secondary)
                    Button { jumpDiff(diffs, forward: true) } label: { Image(systemName: "chevron.right") }
                }
                .help("Where the AI sang something other than your lyrics: step through them and pick per word")
            }
        }
    }

    private func jumpDiff(_ diffs: [Int], forward: Bool) {
        guard let edits else { return }
        let t = selected.map { edits.spans[$0].start } ?? player.currentTime
        let target = forward ? diffs.first { edits.spans[$0].start > t + 0.01 } ?? diffs.first
                             : diffs.last { edits.spans[$0].start < t - 0.01 } ?? diffs.last
        guard let target else { return }
        selected = target
        player.seek(to: max(0, edits.spans[target].start - 0.5))
    }

    /// Relearn the words of a take: the parts the AI re-sang, the line at the playhead, or everything.
    /// Only the chosen stretch is re-timed, so edits elsewhere stay put.
    private var relearnMenu: some View {
        Menu {
            if let parts = timing?.resung, !parts.isEmpty {
                Section("Re-sung by the AI") {
                    ForEach(Array(parts.enumerated()), id: \.offset) { _, r in
                        if r.count >= 2 {
                            Button("\(time(r[0]))–\(time(r[1]))") { relearnWords(r[0], r[1]) }
                        }
                    }
                    if parts.count > 1 {
                        Button("All re-sung parts") {
                            relearnWords(parts.compactMap(\.first).min() ?? 0, parts.compactMap(\.last).max() ?? 0)
                        }
                    }
                }
            }
            if let r = lineRange(at: player.currentTime) {
                Button("The line at the playhead (\(time(r.lowerBound)))") { relearnWords(r.lowerBound - 0.3, r.upperBound + 0.3) }
            }
            Button("Around the playhead (±10 s)") {
                relearnWords(max(0, player.currentTime - 10), player.currentTime + 10)
            }
            Divider()
            Button("The whole song") { relearnWords(nil, nil) }
        } label: {
            Label("Relearn words", systemImage: (timing?.resung?.isEmpty == false) ? "text.badge.exclamationmark" : "text.word.spacing")
        }
        .fixedSize()
        .disabled(take == nil || busy != nil || job?.isRunning == true)
        .help((timing?.resung?.isEmpty == false)
              ? "Parts of this take were re-sung by the AI: relearn their words so effects and edits land right"
              : "Listen again and re-time the words (only the part you pick changes)")
    }

    private func relearnWords(_ a: Double?, _ b: Double?) {
        guard let take else { return }
        library.save(song)
        let j = RenderJob(mode: .draft)
        job = j
        busy = "words"
        var args = ["words", take.path, "--lyrics", song.url.path, "--stems-dir", stemsDir.path,
                    "--out", WordTiming.url(for: take).path]
        if let a, let b { args += ["--region", String(format: "%.2f", a), String(format: "%.2f", b)] }
        note = a == nil ? "Relearning every word (about a minute)…" : "Relearning the words from \(time(a!)) to \(time(b!))…"
        j.run(args: args) { j in
            busy = nil
            loadTake()
            if j.error == nil { note = a == nil ? "Words relearned." : "Words relearned from \(time(a!)) to \(time(b!)); the rest kept their timing." }
        }
    }

    private var mixControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button { undo() } label: { Image(systemName: "arrow.uturn.backward") }
                    .keyboardShortcut("z", modifiers: .command).disabled(history.isEmpty).help("Undo (⌘Z)")
                Button { redo() } label: { Image(systemName: "arrow.uturn.forward") }
                    .keyboardShortcut("z", modifiers: [.command, .shift]).disabled(future.isEmpty).help("Redo (⇧⌘Z)")
                Text(stack.hasActiveChanges ? "Mix: \(activeSummary)" : "No layers on yet. Stretch a word or add a sound.")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                if let busy, busy != "words" { ProgressView().controlSize(.small); Text(busy).font(.caption).foregroundStyle(.secondary) }
                relearnMenu
                Button("Hear mix") { Task { await hearMix() } }
                    .disabled(!stack.hasActiveChanges || busy != nil)
                    .help("The take with every visible layer, in a few seconds (no AI)")
                Button("Save without AI") { Task { await save(bake: false) } }
                    .disabled(!stack.hasActiveChanges || busy != nil || job?.isRunning == true)
                Picker("", selection: $strength) {
                    ForEach(SoundEditorView.Strength.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden().frame(width: 100).help("How much the AI may reshape the music around each change")
                Button("Bake: Fast") { Task { await save(bake: true, quality: "fast") } }
                    .disabled(!stack.hasActiveChanges || busy != nil || job?.isRunning == true)
                    .help("Blend every visible layer with the fast model (about 45 s per changed spot) · ⇧⌘B")
                Button("Bake: Best quality (SFT)") { Task { await save(bake: true, quality: "best") } }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!stack.hasActiveChanges || busy != nil || job?.isRunning == true)
                    .help("Blend with the Final-quality SFT model (about 55 s per changed spot) · ⌘B")
            }
            if let job, busy == "bake" || (job.error != nil && busy == nil && job.mode == .final) {
                ProgressView(value: job.overall)
                Text(job.error ?? job.message).font(.caption).foregroundStyle(job.error == nil ? Color.secondary : Color.red)
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 8))
    }

    /// Switch one word-edit layer off (its words go back to where they were sung) or on again.
    private func toggleWordLayer(_ group: Int) {
        guard var e = edits else { return }
        if let changes = Optional(stack.words.filter { ($0.group ?? $0.i) == group }), !changes.isEmpty {
            e.revert(changes.map(\.i))
            changes.forEach { groupOf[$0.i] = nil }
            edits = e                                   // syncs stack.words without these
            stack.hiddenWords += changes
        } else {
            let changes = stack.hiddenWords.filter { ($0.group ?? $0.i) == group }
            stack.hiddenWords.removeAll { ($0.group ?? $0.i) == group }
            changes.forEach { groupOf[$0.i] = group }
            e.apply(changes)
            edits = e
        }
    }

    private func deleteWordLayer(_ group: Int) {
        stack.hiddenWords.removeAll { ($0.group ?? $0.i) == group }
        guard var e = edits else { return }
        let changes = stack.words.filter { ($0.group ?? $0.i) == group }
        e.revert(changes.map(\.i))
        changes.forEach { groupOf[$0.i] = nil }
        edits = e
    }

    private func undo() {
        guard let prev = history.popLast() else { return }
        future.append(stack)
        restore(prev)
    }

    private func redo() {
        guard let next = future.popLast() else { return }
        history.append(stack)
        restore(next)
    }

    private func restore(_ st: LayerStack) {
        restoring = true
        stack = st
        if let timing {
            var e = WordEdits(timing)
            e.apply(st.words)
            edits = e
            groupOf = Dictionary(st.words.map { ($0.i, $0.group ?? $0.i) }, uniquingKeysWith: { a, _ in a })
        }
        lastChange = .distantPast
        DispatchQueue.main.async { restoring = false }
    }

    private var activeSummary: String {
        var parts: [String] = []
        if stack.wordsEnabled && !stack.words.isEmpty { parts.append("\(stack.words.count) word\(stack.words.count == 1 ? "" : "s") changed") }
        let n = stack.sounds.filter(\.enabled).count
        if n > 0 { parts.append("\(n) sound\(n == 1 ? "" : "s")") }
        let f = stack.vocalFX.filter(\.enabled).count
        if f > 0 { parts.append("\(f) vocal effect\(f == 1 ? "" : "s")") }
        return parts.joined(separator: " + ")
    }

    private func fmt(_ t: Double) -> String { String(format: "%d:%05.2f", Int(t) / 60, t.truncatingRemainder(dividingBy: 60)) }

    private func select(_ i: Int) {
        selected = i
        guard let edits else { return }
        let src = preview?.url ?? take
        if let src {
            if player.url != src { player.play(src, from: max(0, edits.spans[i].start - 0.3)); player.pause() }
            player.seek(to: max(0, edits.spans[i].start - 0.3))
        }
    }

    /// ← / →: select the previous / next word and move the playhead to it.
    private func stepWord(forward: Bool) {
        guard let edits,
              let i = WordStepper.neighbor(starts: edits.spans.map(\.start), selected: selected,
                                           playhead: player.currentTime, forward: forward) else { return }
        select(i)
    }

    private func togglePlay() {
        if player.url == nil, let src = preview?.url ?? take { player.play(src, from: selected.map { max(0, (edits?.spans[$0].start ?? 0) - 0.5) } ?? 0); return }
        player.isPlaying ? player.pause() : player.resume()
    }

    private func resize(_ i: Int, edge: WordBlock.Edge, to t: Double) {
        guard var e = edits else { return }
        let before = e.spans
        let ok = edge == .end ? e.setEnd(i, to: t) : e.setStart(i, to: t)
        if ok {
            for j in e.spans.indices where e.spans[j] != before[j] { groupOf[j] = i }
            groupOf[i] = i
            edits = e
            preview = nil
            selected = i
        } else {
            note = "There's no pause close enough after this word to make it that long."
        }
    }

    private func nudgeEnd(_ i: Int, _ d: Double) {
        guard let e = edits else { return }
        resize(i, edge: .end, to: e.spans[i].end + d)
    }

    // MARK: Engine

    private var stemsDir: URL {
        library.rendersFolder(for: song).appendingPathComponent(".stems", isDirectory: true)
    }

    private func loadRenders() {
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

    private func loadTake() {
        player.stop()
        preview = nil
        selected = nil
        loadedTake = nil
        chat.proposal = []   // a plan made for another take would point at the wrong words
        guard let take else { timing = nil; edits = nil; stack = LayerStack(); return }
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
            loadPeaks(t)
        } else {
            timing = nil
            edits = nil
            note = nil
        }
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

    private func findWords() {
        guard let take else { return }
        library.save(song)
        let j = RenderJob(mode: .draft)
        job = j
        busy = "words"
        j.run(args: ["words", take.path, "--lyrics", song.url.path, "--stems-dir", stemsDir.path,
                     "--out", WordTiming.url(for: take).path]) { _ in busy = nil; loadTake() }
    }

    private func loadPeaks(_ t: WordTiming) {
        let path = t.stems?["vocals"] ?? t.take
        let step = peakStep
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
            await MainActor.run { peaks = result }
        }
    }

    private var planURL: URL? {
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

    private func specFile() throws -> URL {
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
    private func autoMix(focus: Double?) {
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
                guard !Task.isCancelled else { return }
                let starts = (r["regions"] as? [[Double]])?.compactMap(\.first) ?? []
                preview = (url: out, start: starts.min() ?? 0)
                player.play(out, from: from)
            } catch {
                note = error.localizedDescription
            }
        }
    }

    /// `engine.py compose`: the take plus every visible layer, no AI (a few seconds).
    private func hearMix() async {
        if let p = preview { player.play(p.url, from: max(0, p.start - 1.5)); return }
        busy = "Mixing the layers…"
        defer { busy = nil }
        do {
            let spec = try specFile()
            let out = spec.deletingLastPathComponent().appendingPathComponent("mix.wav")
            let r = try await Engine.quick(["compose", spec.path, "--out", out.path])
            let starts = (r["regions"] as? [[Double]])?.compactMap(\.first) ?? []
            let p = (url: out, start: starts.min() ?? 0)
            preview = p
            player.play(out, from: max(0, p.start - 1.5))
        } catch {
            note = error.localizedDescription
        }
    }

    /// Timing for a take made from this one: same words, at the edited times if word edits are on.
    private func timingForNewTake(at url: URL, resung: [[Double]]? = nil) {
        guard var t = timing, let edits else { return }
        if let resung, !resung.isEmpty { t.resung = (t.resung ?? []) + resung }
        if stack.wordsEnabled {
            for i in t.words.indices { t.words[i].start = edits.spans[i].start; t.words[i].end = edits.spans[i].end }
        }
        t.take = url.path
        t.stems = nil  // the new take needs its own vocal split before it can be word-edited again
        if let d = try? JSONEncoder().encode(t) { try? d.write(to: WordTiming.url(for: url)) }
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

    private func save(bake: Bool, quality: String = "best") async {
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
                note = "Saved “\(name)”. The original take and its layers are untouched: pick it under Take to go back."
                loadRenders()
                self.take = dest
            } catch { note = error.localizedDescription }
            return
        }
        let j = RenderJob(mode: .final)
        job = j
        busy = "bake"
        j.run(args: ["bake", spec.path, "--strength", strength.rawValue, "--quality", quality, "--style", song.file.style,
                     "--name", name, "--out", folder.path]) { j in
            busy = nil
            guard let f = j.finishedFile else { return }
            let wav = f.deletingPathExtension().appendingPathExtension("wav")
            // the AI re-sang the blended spots: their words need relearning (offered in Edit mix)
            let regions = (j.result["regions"] as? [[Double]]) ?? []
            timingForNewTake(at: wav, resung: regions)
            note = "Baked “\(name)”. The original take and its layers are untouched: pick it under Take to go back."
            loadRenders()
            self.take = wav
        }
    }
}

/// The take's layers: one per word you edited, plus one per sound, each with an eye toggle like
/// Photoshop.
private struct LayersPanel: View {
    @Binding var stack: LayerStack
    let timing: WordTiming?
    var onAdd: () -> Void
    var onEdit: (SoundLayer) -> Void
    var onToggleWord: (Int) -> Void
    var onToggleSound: (SoundLayer) -> Void
    var onAddFX: () -> Void
    var onEditFX: (VocalFXLayer) -> Void
    var onToggleFX: (VocalFXLayer) -> Void
    var onDeleteWord: (Int) -> Void
    var onSelectWord: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Layers").font(.headline)
                Spacer()
                Menu {
                    Button("Sound (drum, pattern, effect)…") { onAdd() }
                    Button("Effect (reverb, echo, backup vocals, beat drop-out, tape stop, fades…)…") { onAddFX() }
                } label: { Label("Add", systemImage: "plus") }
                .menuStyle(.borderlessButton).fixedSize().controlSize(.small)
            }
            ScrollView {
                VStack(spacing: 6) {
                    ForEach($stack.sounds) { $l in
                        row(enabled: Binding(get: { l.enabled }, set: { v in l.enabled = v; onToggleSound(l) }), title: l.title, subtitle: "at \(time(l.at)) · \(String(format: "%+.0f", l.gain)) dB",
                            icon: SoundEditorView.Kind.drums.contains(where: { $0.rawValue == l.kind }) ? "drum" : "waveform",
                            onTitle: { onEdit(l) }, onEdit: { onEdit(l) },
                            onDelete: { stack.sounds.removeAll { $0.id == l.id } })
                    }
                    if !stack.vocalFX.isEmpty {
                        Text("Effects").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
                    }
                    ForEach($stack.vocalFX) { $f in
                        row(enabled: Binding(get: { f.enabled }, set: { v in f.enabled = v; onToggleFX(f) }),
                            title: f.title,
                            subtitle: (f.target.map { "on \($0) (\(f.ranges?.count ?? 0)×)" } ?? "\(time(f.start))–\(time(f.end))")
                                + " · \(String(format: "%.0f", f.amount)) dB",
                            icon: f.kind.isSong ? "dial.medium" : "music.mic", onTitle: { onEditFX(f) }, onEdit: { onEditFX(f) },
                            onDelete: { stack.vocalFX.removeAll { $0.id == f.id } })
                    }
                    if let timing {
                        let layers = stack.wordLayers
                        if !layers.isEmpty {
                            Text("Word edits").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
                        }
                        ForEach(layers, id: \.group) { layer in
                            let w = timing.words[min(layer.group, timing.words.count - 1)]
                            row(enabled: Binding(get: { layer.visible }, set: { _ in onToggleWord(layer.group) }),
                                title: "“\(w.word)”  ·  L\(w.line + 1)",
                                subtitle: describe(layer, timing),
                                icon: "textformat",
                                onTitle: { onSelectWord(layer.group) }, onEdit: nil,
                                onDelete: { onDeleteWord(layer.group) })
                        }
                        if layers.isEmpty {
                            Text("Drag a word's edge on the timeline: each word you change becomes its own layer here.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    } else if stack.sounds.isEmpty {
                        Text("Add a sound, or find the words to stretch them.").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Text("Layers are rough and switchable: nothing is baked in until you press Save or Bake.")
                .font(.caption2).foregroundStyle(.tertiary)
        }
        .padding(12)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
    }

    /// "0.25 s longer · moves 3 words"
    private func describe(_ layer: (group: Int, changes: [LayerStack.WordChange], visible: Bool), _ t: WordTiming) -> String {
        guard let main = layer.changes.first(where: { $0.i == layer.group }) ?? layer.changes.first else { return "" }
        let o = t.words[main.i]
        let d = (main.end - main.start) - (o.end - o.start)
        var parts: [String] = []
        if abs(d) >= 0.005 { parts.append(String(format: "%.2f s %@", abs(d), d > 0 ? "longer" : "shorter")) }
        if abs(main.start - o.start) >= 0.005 { parts.append(String(format: "starts %.2f s %@", abs(main.start - o.start), main.start < o.start ? "earlier" : "later")) }
        let pushed = layer.changes.count - 1
        if pushed > 0 { parts.append("moves \(pushed) word\(pushed == 1 ? "" : "s")") }
        return parts.isEmpty ? "changed" : parts.joined(separator: " · ")
    }

    private func row(enabled: Binding<Bool>, title: String, subtitle: String, icon: String,
                     onTitle: (() -> Void)?, onEdit: (() -> Void)?, onDelete: (() -> Void)?) -> some View {
        HStack(spacing: 8) {
            Button { enabled.wrappedValue.toggle() } label: {
                Image(systemName: enabled.wrappedValue ? "eye" : "eye.slash").frame(width: 18)
            }
            .buttonStyle(.borderless).help(enabled.wrappedValue ? "Hide this layer" : "Show this layer")
            Image(systemName: icon).foregroundStyle(.secondary).frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.callout).lineLimit(1)
                Text(subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
            }
            .opacity(enabled.wrappedValue ? 1 : 0.45)
            .contentShape(Rectangle())
            .onTapGesture { onTitle?() }
            Spacer()
            if let onEdit { Button(action: onEdit) { Image(systemName: "slider.horizontal.3") }.buttonStyle(.borderless).help("Tune") }
            if let onDelete { Button(action: onDelete) { Image(systemName: "trash") }.buttonStyle(.borderless).help("Remove") }
        }
        .padding(8)
        .background(.background.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
    }

    private func time(_ s: Double) -> String { String(format: "%d:%04.1f", Int(s) / 60, s.truncatingRemainder(dividingBy: 60)) }
}

// MARK: - Pieces

/// The current line, big, with the sung word lit up. In a pause it shows the *next* line with
/// three dots in front that fill up as the pause runs out (like Apple Music's lyrics).
struct KaraokeLine: View {
    let timing: WordTiming
    let spans: [WordEdits.Span]
    let time: Double?
    let current: Int?
    let selected: Int?

    /// Which line to show, and how far through the pause before it we are (nil = not in a pause).
    static func focus(spans: [WordEdits.Span], lines: [Int], time: Double?, current: Int?, selected: Int?) -> (line: Int, pause: Double?) {
        if let c = current { return (lines[c], nil) }
        if let t = time, !spans.isEmpty {
            let next = spans.firstIndex { $0.start > t } ?? (spans.count - 1)
            let prevEnd = next > 0 ? spans[next - 1].end : 0
            let gap = spans[next].start - prevEnd
            // a short gap between words of the same line is not a pause: keep showing that line
            if next > 0 && (lines[next] == lines[next - 1] || gap < 0.6) && t < spans[next].start {
                return (lines[next - 1], nil)
            }
            let p = gap > 0 ? min(1, max(0, (t - prevEnd) / gap)) : 1
            return (lines[next], t < spans[next].start ? p : nil)
        }
        if let s = selected { return (lines[s], nil) }
        return (lines.first ?? 0, nil)
    }

    var body: some View {
        let (line, pause) = Self.focus(spans: spans, lines: timing.words.map(\.line), time: time, current: current, selected: selected)
        let idx = timing.words.indices.filter { timing.words[$0].line == line && timing.words[$0].isShown }
        let text = idx.reduce(Text("")) { acc, i in
            let ad = timing.words[i].isAdlib
            let shown = timing.words[i].displayText
            let w = ad ? Text(shown + " ").italic() : Text(shown + " ")
            if i == current { return acc + w.foregroundColor(.accentColor).bold() }
            if i == selected && time == nil { return acc + w.underline() }
            let sung = current.map { i < $0 } ?? false
            return acc + w.foregroundColor(sung ? .primary : .secondary)
        }
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("L\(line + 1)").font(.caption.weight(.semibold)).foregroundStyle(.secondary).frame(width: 34, alignment: .leading)
            if let pause { PauseDots(progress: pause) }
            text.font(.title3).lineLimit(2)
            Spacer()
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
        .animation(.easeOut(duration: 0.15), value: line)
    }
}

/// ● ● ● that light up one by one as a pause runs out.
private struct PauseDots: View {
    let progress: Double
    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<3) { k in
                let lit = min(1, max(0, progress * 3 - Double(k)))
                Circle().fill(Color.accentColor.opacity(0.25 + 0.75 * lit))
                    .frame(width: 9, height: 9)
                    .scaleEffect(0.8 + 0.25 * lit)
            }
        }
        .animation(.linear(duration: 0.1), value: progress)
    }
}

struct WordBlock: View {
    enum Edge { case start, end }
    let word: String
    let span: WordEdits.Span
    let pps: Double
    let isCurrent: Bool
    let isSelected: Bool
    let isChanged: Bool
    let isGuess: Bool
    var isAdlib: Bool = false
    var isExtra: Bool = false
    var isSkipped: Bool = false
    var isHeardDifferent: Bool = false
    var onTap: () -> Void
    var onResize: (Edge, Double) -> Void

    @State private var dragBase: Double?

    var body: some View {
        let w = max(4, (span.end - span.start) * pps)
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 4)
                .fill(fill)
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 2))
                .overlay(alignment: .topTrailing) {   // a dot: the AI sang something else here
                    if isHeardDifferent && !isExtra && !isSkipped { Circle().fill(.orange).frame(width: 5, height: 5).padding(2) }
                }
            Text(isExtra ? "+" + word : word).font(.caption).lineLimit(1).padding(.horizontal, 4)
                .strikethrough(isSkipped)
                .foregroundStyle(isGuess || isSkipped ? .secondary : .primary)
                .frame(width: w, alignment: .leading).clipped()
            if isSelected {
                handle(.start).frame(width: 7).frame(maxWidth: .infinity, alignment: .leading)
                handle(.end).frame(width: 7).frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .frame(width: w, height: isAdlib ? 18 : 30)
        .offset(x: span.start * pps, y: isAdlib ? 100 : 118)   // ad-libs ride just above the main line
        .onTapGesture(perform: onTap)
        .opacity(isSkipped ? 0.45 : 1)
        .help(isSkipped ? "\(word): in your lyrics, but the AI didn't sing it"
              : isExtra ? "\(word): the AI sang this, it isn't in your lyrics"
              : "\(word): \(String(format: "%.2f", span.end - span.start)) s")
    }

    private var fill: Color {
        if isCurrent { return .yellow.opacity(0.75) }
        if isChanged { return .orange.opacity(0.55) }
        if isAdlib { return .purple.opacity(0.35) }
        if isExtra { return .green.opacity(0.35) }
        if isSkipped { return .red.opacity(0.15) }
        return isGuess ? Color.gray.opacity(0.25) : Color.accentColor.opacity(0.28)
    }

    private func handle(_ edge: Edge) -> some View {
        Rectangle().fill(Color.accentColor.opacity(0.9))
            .contentShape(Rectangle())
            .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
            .gesture(DragGesture(minimumDistance: 1)
                .onChanged { g in
                    let base = dragBase ?? (edge == .end ? span.end : span.start)
                    dragBase = base
                    onResize(edge, base + g.translation.width / pps)
                }
                .onEnded { _ in dragBase = nil })
    }
}

private struct Waveform: View {
    let peaks: [Float]
    let step: Double
    let pps: Double
    var body: some View {
        Canvas { ctx, size in
            guard !peaks.isEmpty else { return }
            let mid = size.height / 2
            var path = Path()
            let px = step * pps
            let stride = max(1, Int(1 / max(px, 0.0001)))   // at most ~1 bar per pixel
            var k = 0
            while k < peaks.count {
                let x = Double(k) * px
                let h = Double(peaks[k...min(peaks.count - 1, k + stride - 1)].max() ?? 0) * mid * 0.95
                path.addRect(CGRect(x: x, y: mid - h, width: max(1, px * Double(stride) - 0.5), height: max(1, 2 * h)))
                k += stride
            }
            ctx.fill(path, with: .color(.secondary.opacity(0.35)))
        }
    }
}

private struct TimeRuler: View {
    let duration: Double
    let pps: Double
    var body: some View {
        Canvas { ctx, size in
            let every: Double = pps > 200 ? 1 : (pps > 80 ? 5 : 10)
            var t = 0.0
            while t <= duration {
                let x = t * pps
                ctx.fill(Path(CGRect(x: x, y: 10, width: 1, height: 6)), with: .color(.secondary))
                ctx.draw(Text(String(format: "%d:%02d", Int(t) / 60, Int(t) % 60)).font(.caption2).foregroundColor(.secondary),
                         at: CGPoint(x: x + 2, y: 4), anchor: .leading)
                t += every
            }
        }
    }
}
