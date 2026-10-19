import AppKit
import SwiftUI

/// The controls under the timeline: the selected word, lyric picks, relearning words, the mix
/// buttons, word-layer toggles and undo/redo.
extension EditView {
    // MARK: Controls

    func wordControls(_ edits: WordEdits) -> some View {
        HStack {
            // Space plays/pauses (the transport bar above has the visible button), arrows step words, ⌘B bakes
            // (not while you're typing in a text field: Space and the arrows belong to the field then)
            EditShortcutKeys(togglePlay: { if !Self.typingInTextField { togglePlay() } },
                             stepWord: { fwd in if !Self.typingInTextField { stepWord(forward: fwd) } },
                             canBake: stack.hasActiveChanges && busy == nil && job?.isRunning != true) { q in
                guard !Self.typingInTextField else { return }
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

    /// A text field (the chat bar, a BPM box...) is being edited: single-key shortcuts must leave it alone.
    static var typingInTextField: Bool { NSApp.keyWindow?.firstResponder is NSText }

    /// Per word: your lyric, or what the AI actually sang (a different word, a word it left out, or
    /// one it added). Saved with the take; the karaoke line, TikToks and exported lyrics follow it.
    func lyricPick(_ i: Int, _ w: WordTiming.Word) -> some View {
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

    func setUse(_ i: Int, sung: Bool) {
        guard var t = timing, let take, t.words.indices.contains(i) else { return }
        t.words[i].use = sung ? "sung" : "lyric"
        timing = t
        t.save(for: take)
    }

    /// Step through the spots where the AI sang something other than your lyrics.
    @ViewBuilder var differencesNav: some View {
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

    func jumpDiff(_ diffs: [Int], forward: Bool) {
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
    var relearnMenu: some View {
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
            Button("The whole song") {
                // this re-times every word and drops the per-word lyric picks, so check first when there is something to lose
                let picks = timing?.words.contains { $0.use != nil } == true
                if picks || !stack.words.isEmpty || !stack.hiddenWords.isEmpty,
                   !Self.confirm("Relearn every word?",
                                 "This re-times all the words in this take. Your word-timing edits and “my lyric / what was sung” picks may no longer line up.",
                                 button: "Relearn") { return }
                relearnWords(nil, nil)
            }
        } label: {
            Label("Relearn words", systemImage: (timing?.resung?.isEmpty == false) ? "text.badge.exclamationmark" : "text.word.spacing")
        }
        .fixedSize()
        .disabled(take == nil || busy != nil || job?.isRunning == true)
        .help((timing?.resung?.isEmpty == false)
              ? "Parts of this take were re-sung by the AI: relearn their words so effects and edits land right"
              : "Listen again and re-time the words (only the part you pick changes)")
    }

    func relearnWords(_ a: Double?, _ b: Double?) {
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
            if let e = j.error { note = "Couldn't relearn the words: \(e)" }
            else { note = a == nil ? "Words relearned." : "Words relearned from \(time(a!)) to \(time(b!)); the rest kept their timing." }
        }
    }

    var mixControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button { undo() } label: { Image(systemName: "arrow.uturn.backward") }
                    .keyboardShortcut("z", modifiers: .command).disabled(history.isEmpty).help("Undo (⌘Z)")
                Button { redo() } label: { Image(systemName: "arrow.uturn.forward") }
                    .keyboardShortcut("z", modifiers: [.command, .shift]).disabled(future.isEmpty).help("Redo (⇧⌘Z)")
                Text(stack.hasActiveChanges ? "Mix: \(activeSummary)" : "No layers on yet. Stretch a word or add a sound.")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                if let busy, busy != "words", busy != "bake" { ProgressView().controlSize(.small); Text(busy).font(.caption).foregroundStyle(.secondary) }
                if busy == "bake", let job, job.isRunning {
                    Button("Cancel bake") { job.cancel() }.help("Stop the AI blend (nothing is saved)")
                }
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
                    .disabled(!stack.hasActiveChanges || busy != nil || job?.isRunning == true)
                    .help("Blend with the Final-quality SFT model (about 55 s per changed spot) · ⌘B")
            }
            if let job, busy == "bake" || (busy == "words" && timing != nil) || (job.error != nil && busy == nil && job.mode == .final) {
                ProgressView(value: job.overall)
                Text(job.error ?? job.message).font(.caption).foregroundStyle(job.error == nil ? Color.secondary : Color.red)
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 8))
    }

    /// Ask before something that can't be taken back with ⌘Z.
    static func confirm(_ title: String, _ message: String, button: String) -> Bool {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = message
        a.addButton(withTitle: button)
        a.addButton(withTitle: "Cancel")
        return a.runModal() == .alertFirstButtonReturn
    }

    /// Switch one word-edit layer off (its words go back to where they were sung) or on again.
    func toggleWordLayer(_ group: Int) {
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

    func deleteWordLayer(_ group: Int) {
        stack.hiddenWords.removeAll { ($0.group ?? $0.i) == group }
        guard var e = edits else { return }
        let changes = stack.words.filter { ($0.group ?? $0.i) == group }
        e.revert(changes.map(\.i))
        changes.forEach { groupOf[$0.i] = nil }
        edits = e
    }

    func undo() {
        guard let prev = history.popLast() else { return }
        future.append(stack)
        restore(prev)
    }

    func redo() {
        guard let next = future.popLast() else { return }
        history.append(stack)
        restore(next)
    }

    func restore(_ st: LayerStack) {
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

    var activeSummary: String {
        var parts: [String] = []
        if stack.wordsEnabled && !stack.words.isEmpty { parts.append("\(stack.words.count) word\(stack.words.count == 1 ? "" : "s") changed") }
        let n = stack.sounds.filter(\.enabled).count
        if n > 0 { parts.append("\(n) sound\(n == 1 ? "" : "s")") }
        let f = stack.vocalFX.filter(\.enabled).count
        if f > 0 { parts.append("\(f) vocal effect\(f == 1 ? "" : "s")") }
        return parts.joined(separator: " + ")
    }

    func fmt(_ t: Double) -> String { String(format: "%d:%05.2f", Int(t) / 60, t.truncatingRemainder(dividingBy: 60)) }

    func select(_ i: Int) {
        selected = i
        guard let edits else { return }
        let src = preview?.url ?? take
        if let src {
            if player.url != src { player.play(src, from: max(0, edits.spans[i].start - 0.3)); player.pause() }
            player.seek(to: max(0, edits.spans[i].start - 0.3))
        }
    }

    /// ← / →: select the previous / next word and move the playhead to it.
    func stepWord(forward: Bool) {
        guard let edits,
              let i = WordStepper.neighbor(starts: edits.spans.map(\.start), selected: selected,
                                           playhead: player.currentTime, forward: forward) else { return }
        select(i)
    }

    func togglePlay() {
        if player.url == nil, let src = preview?.url ?? take { player.play(src, from: selected.map { max(0, (edits?.spans[$0].start ?? 0) - 0.5) } ?? 0); return }
        player.isPlaying ? player.pause() : player.resume()
    }

    func resize(_ i: Int, edge: WordBlock.Edge, to t: Double) {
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

    func nudgeEnd(_ i: Int, _ d: Double) {
        guard let e = edits else { return }
        resize(i, edge: .end, to: e.spans[i].end + d)
    }
}
