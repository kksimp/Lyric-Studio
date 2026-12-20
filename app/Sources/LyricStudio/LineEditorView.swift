import AppKit
import SwiftUI

/// The line-by-line Edit page: the song as a page of lyric lines, each with its tracks drawn
/// under it (Words, Melody, Drums; Bass, Music and Effects when a line is open), a panel on the
/// right for the selected word and the line's takes. Everything is wired to the same word edits,
/// layers, undo and mix as the timeline, so both views stay in step.
extension EditView {
    // MARK: State helpers

    /// What the listener hears now, for lighting words and the playhead.
    var lineClock: Double { player.heardTime }

    var showLines: Bool { editLayout != "timeline" }

    var lineRows: Set<LineRow> { LineRow.parse(lineRowsSetting) }

    /// The beat grid: from the take's tracks, else from the plan's tempo and the measured beat.
    var lineGrid: BeatGrid? {
        if let g = trackInfo?.grid { return g }
        guard let bpm = lineBPM, bpm > 0 else { return nil }
        let phase = gridPhase ?? barPhase ?? 0
        return BeatGrid(beat: 60 / bpm, beatPhase: phase, barPhase: barPhase ?? phase, beatsPerBar: 4)
    }

    var planKey: String? {
        guard let p = planURL, let d = try? Data(contentsOf: p),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        guard let k = o["key"] as? String, !k.isEmpty else { return nil }
        return k
    }

    /// The word being sung at the line clock (same rule as the timeline's `currentWord`).
    var lineCurrentWord: Int? {
        guard timing != nil, player.url != nil else { return nil }
        let t = lineClock
        let spans = activeSpans
        var lo = 0, hi = spans.count - 1
        var found: Int?
        while lo <= hi {
            let mid = (lo + hi) / 2
            if spans[mid].start <= t { found = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        guard let i = found else { return nil }
        let next = i + 1 < spans.count ? spans[i + 1].start : .infinity
        return t < max(spans[i].end, min(next, spans[i].end + 0.25)) ? i : nil
    }

    // MARK: Page

    func linesPage(_ timing: WordTiming, _ edits: WordEdits) -> some View {
        let sections = lineSections(timing, edits)
        let time: Double? = player.url == nil ? nil : lineClock
        return LinePageView(sections: sections, openID: openLine, rows: lineRows, selected: selected,
                            current: lineCurrentWord, time: time, playing: player.isPlaying,
                            actions: lineActions(sections))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Title, transport, the timing badge and the Tracks menu.
    func linesTopBar(_ timing: WordTiming) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(song.file.title).font(.headline).lineLimit(1)
                Text(lineFacts).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if let tracksNote {
                if tracksJob?.isRunning == true { ProgressView().controlSize(.small) }
                Text(tracksNote).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    .frame(maxWidth: 260, alignment: .trailing)
            }
            Button { player.skip(-10) } label: { Image(systemName: "gobackward.10") }
                .help("Back 10 seconds").accessibilityLabel("Back 10 seconds")
            Button { togglePlay() } label: {
                Label(player.isPlaying ? "Pause" : "Play", systemImage: player.isPlaying ? "pause.fill" : "play.fill")
            }
            .help(player.isPlaying ? "Pause (Space)" : "Play (Space)")
            Button { player.skip(10) } label: { Image(systemName: "goforward.10") }
                .help("Forward 10 seconds").accessibilityLabel("Forward 10 seconds")
            Text("\(clockString(lineClock)) / \(clockString(player.duration))")
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            timingBadge(timing)
            tracksMenu
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .overlay(alignment: .topLeading) {   // Space, ← →, ⌘B as on the timeline (no layout space)
            EditShortcutKeys(togglePlay: { if !Self.typingInTextField { togglePlay() } },
                             stepWord: { fwd in if !Self.typingInTextField { stepWord(forward: fwd) } },
                             canBake: stack.hasActiveChanges && busy == nil && job?.isRunning != true) { q in
                guard !Self.typingInTextField else { return }
                Task { await save(bake: true, quality: q) }
            }
            .frame(width: 0, height: 0).clipped()
        }
    }

    /// Under the top bar: "my lyric / what was sung" for the selected word, and the lyric-change stepper.
    func linesPickRow(_ timing: WordTiming) -> some View {
        HStack(spacing: 8) {
            if let i = selected, timing.words.indices.contains(i), timing.words[i].differs {
                lyricPick(i, timing.words[i])
            }
            Spacer(minLength: 0)
            differencesNav
        }
        .controlSize(.small)
    }

    var lineFacts: String {
        var parts: [String] = []
        if let take { parts.append(take.deletingPathExtension().lastPathComponent) }
        if let bpm = trackInfo?.bpm ?? lineBPM, bpm > 0 { parts.append("\(Int(bpm.rounded())) BPM") }
        if let lineKey { parts.append(lineKey) }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder func timingBadge(_ timing: WordTiming) -> some View {
        let c = timing.confirmedCount
        if timing.hasConfidence {
            Button { jumpToUnsure() } label: {
                Badge(text: "Word timing: \(c.confirmed) of \(c.total) confirmed",
                      color: c.confirmed == c.total ? .green : .yellow,
                      systemImage: c.confirmed == c.total ? "checkmark.seal" : "questionmark.circle")
            }
            .buttonStyle(.plain)
            .help(c.confirmed == c.total ? "Every word's timing is confirmed."
                  : "Yellow words are ones the app isn't sure about. Click to jump to the next one.")
        } else {
            Badge(text: "Word timing: not checked yet", color: .secondary)
                .help("This take's words were found before the app could tell sure words from unsure ones. Relearn the words to check them.")
        }
    }

    var tracksMenu: some View {
        let rows = lineRows
        let label = rows.count == LineRow.allCases.count ? "all"
            : LineRow.allCases.filter { rows.contains($0) }.map(\.title).joined(separator: ", ")
        return Menu {
            ForEach(LineRow.allCases) { r in
                Toggle(r.title, isOn: Binding(get: { lineRows.contains(r) }, set: { on in setLineRow(r, on) }))
                    .disabled(r == .words)
            }
        } label: {
            Text("Tracks: \(label)")
        }
        .fixedSize()
        .help("Which rows show under every line. An opened line always shows them all.")
    }

    func setLineRow(_ r: LineRow, _ on: Bool) {
        var rows = lineRows
        if on { rows.insert(r) } else { rows.remove(r) }
        rows.insert(.words)
        lineRowsSetting = LineRow.setting(rows)
    }

    // MARK: Models

    func lineSections(_ timing: WordTiming, _ edits: WordEdits) -> [LineSection] {
        let groups = EditLayout.groups(lyrics: song.file.lyrics, fallbackLines: timing.lines,
                                       wordLines: timing.words.map(\.line))
        let grid = lineGrid
        let melody: [TrackRows.Note] = trackRows?.melody ?? []
        let anyNote = timing.words.contains { $0.note != nil } || !melody.isEmpty
        var out: [LineSection] = []
        for g in groups {
            var cards: [LineCardModel] = []
            for l in g.lines {
                cards.append(lineCardModel(l, section: g.name, timing: timing, edits: edits, grid: grid, anyNote: anyNote))
            }
            out.append(LineSection(id: g.id, name: g.name, label: g.label,
                                   detail: sectionDetail(cards, anyNote: anyNote), cards: cards))
        }
        return out
    }

    func sectionDetail(_ cards: [LineCardModel], anyNote: Bool) -> String {
        let sung = cards.filter(\.hasWords)
        var parts: [String] = []
        if anyNote {
            var notes: [Double?] = []
            for c in sung {
                for w in c.words where !w.adlib && !w.skipped { notes.append(w.hasNote ? 1.0 : nil) }
            }
            if let d = LineLayout.delivery(notes) { parts.append(d) }
        }
        if let a = sung.first?.span, let b = sung.last?.span {
            if let f = a.firstBar, let l = b.lastBar {
                parts.append("bars \(max(1, f + 1)) to \(max(1, l + 1))")
            } else {
                parts.append("\(clockString(a.start)) to \(clockString(b.end))")
            }
        }
        return parts.joined(separator: " · ")
    }

    func lineCardModel(_ l: EditLayout.Line, section: String?, timing: WordTiming, edits: WordEdits,
                       grid: BeatGrid?, anyNote: Bool) -> LineCardModel {
        let idx = l.words.filter { edits.spans.indices.contains($0) && timing.words.indices.contains($0) }
        let sung = idx.filter { !timing.words[$0].isSkipped }
        // The card's stretch of time comes from the line's own words. Backup words and words the
        // AI added can sit far from the line (a repeat elsewhere) and must not stretch its card.
        let own = sung.filter { !timing.words[$0].isAdlib && !timing.words[$0].isExtra }
        let rangeIdx = !own.isEmpty ? own : (sung.isEmpty ? idx : sung)
        var a = Double.infinity
        var b = -Double.infinity
        for i in rangeIdx {
            a = min(a, edits.spans[i].start, edits.original[i].start)
            b = max(b, edits.spans[i].end, edits.original[i].end)
        }
        let has = !idx.isEmpty && a.isFinite && b.isFinite
        let span = has ? LineLayout.cardSpan(lineStart: a, lineEnd: b, grid: grid, duration: timing.duration)
            : LineLayout.CardSpan(start: 0, end: 1, firstBar: nil, lastBar: nil)
        let words = lineWords(idx, timing: timing, edits: edits)
        var dots: [LineLayout.Dot] = []
        var bass: [LineLayout.Bar] = []
        var music: [Double] = []
        if has, let rows = trackRows {
            dots = LineLayout.drumDots(rows.drums, span: span)
            bass = LineLayout.bassBars(rows.bass, span: span)
            if let env = rows.env["music"] { music = LineLayout.envelope(env, hop: rows.hop, span: span, count: 160) }
        }
        return LineCardModel(id: l.id, text: l.text, sectionName: section, span: span,
                             lineStart: has ? a : 0, lineEnd: has ? b : 0, words: words,
                             grid: has ? LineLayout.gridLines(span, grid: grid) : [],
                             hasMelody: anyNote, hasTracks: trackRows != nil,
                             dots: dots, bass: bass, music: music,
                             effects: has ? lineEffects(span) : [],
                             takes: lineTakes?.count(for: l.id) ?? 1)
    }

    func lineWords(_ idx: [Int], timing: WordTiming, edits: WordEdits) -> [LineWord] {
        let melody: [TrackRows.Note] = trackRows?.melody ?? []
        let notes: [Double?] = idx.map { i in
            timing.words[i].note ?? LineLayout.note(start: edits.original[i].start, end: edits.original[i].end, melody: melody)
        }
        let levels = LineLayout.melodyLevels(notes)
        var out: [LineWord] = []
        for (k, i) in idx.enumerated() {
            let w = timing.words[i]
            let s = edits.spans[i]
            out.append(LineWord(index: i, text: w.displayText, start: s.start, end: s.end,
                                confirmed: w.isConfirmed, locked: w.isLocked, changed: s != edits.original[i],
                                adlib: w.isAdlib, skipped: w.isSkipped && !w.isShown, extra: w.isExtra,
                                level: levels[k], hasNote: notes[k] != nil))
        }
        return out
    }

    /// Effects and sounds that fall inside a card.
    func lineEffects(_ span: LineLayout.CardSpan) -> [LineEffect] {
        var out: [LineEffect] = []
        for f in stack.vocalFX {
            for (k, r) in f.spans.enumerated() {
                guard let c = LineLayout.clip(r.lowerBound, r.upperBound, span: span) else { continue }
                out.append(LineEffect(id: "\(f.id.uuidString)-\(k)", layer: f.id, title: f.title,
                                      kind: f.kind.isSong ? .song : .vocal, x0: c.x0, x1: c.x1, enabled: f.enabled))
            }
        }
        for l in stack.sounds {
            let start = l.kind == "riser" ? max(0, l.at - l.length) : l.at
            let len = l.rhythm == "one" ? l.length : Double(l.bars * 4) * 60 / max(l.bpm, 1)
            guard let c = LineLayout.clip(start, start + max(len, 0.05), span: span) else { continue }
            out.append(LineEffect(id: l.id.uuidString, layer: l.id, title: l.title, kind: .sound,
                                  x0: c.x0, x1: c.x1, enabled: l.enabled))
        }
        return out
    }

    func lineActions(_ sections: [LineSection]) -> LineActions {
        let cards: [LineCardModel] = sections.flatMap(\.cards)
        func findCard(_ id: Int) -> LineCardModel? { cards.first { $0.id == id } }
        return LineActions(
            openLine: { id in openLine = id; inspectedLine = id },
            select: { i in lineSelect(i) },
            move: { i, t in moveWord(i, to: lineSnap(t)) },
            stretch: { i, t in resize(i, edge: .end, to: lineSnap(t)) },
            singAgain: { id in resingLine(id) },
            takes: { id in openLine = id; inspectedLine = id },
            addSound: { id in
                if let c = findCard(id) { seekForLine(c) }
                addingLayer = true
            },
            addEffect: { id in
                if let c = findCard(id) { seekForLine(c) }
                addingFX = true
            },
            hear: { id in if let c = findCard(id) { hearLine(c) } },
            effect: { e in openEffect(e) })
    }

    // MARK: Inspector

    func lineInspector(_ timing: WordTiming, _ edits: WordEdits) -> some View {
        let info = inspectorWord(timing, edits)
        let line: Int? = inspectedLine ?? info?.line
        let entry: LineTakes.Entry? = line.flatMap { lineTakes?.lines[$0] }
        return LineInspector(
            word: info, line: line, entry: entry, grid: lineGrid,
            busy: lockBusy || lineJob?.isRunning == true,
            nudgeStart: { d in if let i = selected { nudgeWordStart(i, d) } },
            nudgeLength: { d in if let i = selected { nudgeEnd(i, d) } },
            confirm: {
                guard let i = selected, edits.original.indices.contains(i) else { return }
                lockTiming(i, start: edits.original[i].start, end: edits.original[i].end,
                           done: "Timing of “\(timing.words[i].displayText)” confirmed and locked.")
            },
            shiftTiming: { d in
                guard let i = selected, edits.original.indices.contains(i) else { return }
                lockTiming(i, start: max(0, edits.original[i].start + d), end: edits.original[i].end + d,
                           done: "“\(timing.words[i].displayText)” now lights up \(d < 0 ? "earlier" : "later"), locked.")
            },
            singWord: { if let i = selected { resingWord(i) } },
            addEffect: {
                if let i = selected, edits.spans.indices.contains(i) { seekForTime(edits.spans[i].start) }
                addingFX = true
            },
            pickTake: { id in if let line { pickLineTake(line, id) } })
    }

    func inspectorWord(_ timing: WordTiming, _ edits: WordEdits) -> LineInspector.WordInfo? {
        guard let i = selected, timing.words.indices.contains(i), edits.spans.indices.contains(i) else { return nil }
        let w = timing.words[i]
        let s = edits.spans[i]
        let note = w.note ?? LineLayout.note(start: edits.original[i].start, end: edits.original[i].end,
                                             melody: trackRows?.melody ?? [])
        return LineInspector.WordInfo(index: i, text: w.displayText, line: w.line, start: s.start, end: s.end,
                                      note: note, confirmed: w.isConfirmed, locked: w.isLocked,
                                      changed: s != edits.original[i])
    }

    // MARK: Actions

    /// Click a word: select it, open its line, and move the playhead there when not playing.
    func lineSelect(_ i: Int) {
        guard let timing, timing.words.indices.contains(i) else { return }
        openLine = timing.words[i].line
        inspectedLine = timing.words[i].line
        if player.isPlaying { selected = i } else { select(i) }
    }

    /// Moves snap to a sixteenth note when there is a tempo, unless Option is held.
    func lineSnap(_ t: Double) -> Double {
        if NSEvent.modifierFlags.contains(.option) { return t }
        return LineLayout.snap(t, grid: lineGrid)
    }

    /// Move word `i` so it starts at `newStart`, keeping its length (the same ripple rules as
    /// stretching: later words make room until a pause takes it up).
    func moveWord(_ i: Int, to newStart: Double) {
        guard var e = edits, e.spans.indices.contains(i) else { return }
        let before = e.spans
        let s = e.spans[i]
        let d = newStart - s.start
        guard abs(d) > 1e-4 else { return }
        var ok: Bool
        if d > 0 {
            ok = e.setEnd(i, to: s.end + d)
            if ok { ok = e.setStart(i, to: s.start + d) }
        } else {
            ok = e.setStart(i, to: s.start + d)
            let moved = e.spans[i].start - s.start   // the word before may stop it early
            if ok { ok = e.setEnd(i, to: s.end + moved) }
        }
        guard ok else {
            note = "There's no pause close enough to move this word that far."
            return
        }
        for j in e.spans.indices where e.spans[j] != before[j] { groupOf[j] = i }
        groupOf[i] = i
        edits = e
        preview = nil
        selected = i
    }

    func nudgeWordStart(_ i: Int, _ d: Double) {
        guard let e = edits, e.spans.indices.contains(i) else { return }
        moveWord(i, to: e.spans[i].start + d)
    }

    /// Put the playhead at a time without starting playback (loads the take if needed).
    func seekForTime(_ t: Double) {
        let at = max(0, t)
        if player.url == nil, let src = preview?.url ?? take {
            player.play(src, from: at)
            player.pause()
        }
        player.seek(to: at)
    }

    /// Before adding a sound or effect on a line: the playhead goes to the selected word in it,
    /// else to the line's first word, so the editor opens on this line.
    func seekForLine(_ c: LineCardModel) {
        if let i = selected, c.holds(i), let e = edits, e.spans.indices.contains(i) {
            seekForTime(e.spans[i].start)
        } else {
            seekForTime(c.lineStart)
        }
    }

    /// "Hear just this line": play from just before the line and stop just after it.
    func hearLine(_ c: LineCardModel) {
        guard c.hasWords, let src = preview?.url ?? take else { return }
        let a = max(0, c.lineStart - 0.25)
        if player.url != src {
            player.play(src, from: a)
        } else {
            player.seek(to: a)
            if !player.isPlaying { player.resume() }
        }
        lineStopAt = c.lineEnd + 0.35
    }

    func stopLineIfDone(_ t: Double) {
        guard let stop = lineStopAt else { return }
        if !player.isPlaying { lineStopAt = nil; return }
        if t >= stop {
            player.pause()
            lineStopAt = nil
        }
    }

    func openEffect(_ e: LineEffect) {
        switch e.kind {
        case .sound: editingLayer = stack.sounds.first { $0.id == e.layer }
        case .vocal, .song: editingFX = stack.vocalFX.first { $0.id == e.layer }
        }
    }

    /// Select the next word whose timing the app isn't sure about.
    func jumpToUnsure() {
        guard let timing, let edits else { return }
        let unsure = timing.sungIndices.filter { !timing.words[$0].isConfirmed && edits.spans.indices.contains($0) }
        guard let first = unsure.first else { return }
        let t = selected.map { edits.spans[$0].start } ?? lineClock
        let next = unsure.first { edits.spans[$0].start > t + 0.01 } ?? first
        lineSelect(next)
    }

    /// One word can't be sung again on its own yet, so this sings its whole line again
    /// (`resingLine` in EditView+Controls.swift: voice only, the beat stays).
    func resingWord(_ i: Int) {
        guard let timing, timing.words.indices.contains(i) else { return }
        resingLine(timing.words[i].line)
    }

    /// `engine.py words-lock`: set a word's time by hand and lock it, then reload the timing.
    func lockTiming(_ i: Int, start: Double, end: Double, done: String) {
        guard let take, let timing, timing.words.indices.contains(i) else { return }
        let path = WordTiming.url(for: take).path
        let forTake = take
        lockBusy = true
        Task { @MainActor in
            do {
                _ = try await Engine.quick(["words-lock", path, "--word", "\(i)",
                                            "--start", String(format: "%.3f", start), "--end", String(format: "%.3f", max(end, start + 0.02))])
                if self.take == forTake {
                    reloadTiming(forTake)
                    note = done
                }
            } catch {
                note = "Couldn't save the timing: \(error.localizedDescription)"
            }
            lockBusy = false
        }
    }

    /// Read the take's word timing again (after a lock) and keep the word edits on top of it.
    func reloadTiming(_ forTake: URL) {
        guard let fresh = WordTiming.load(for: forTake) else { return }
        timing = fresh
        var e = WordEdits(fresh)
        e.apply(stack.words.filter { $0.i < fresh.words.count })
        edits = e
    }

    /// `engine.py resing-pick`: switch a line to another of its takes, then reload the take.
    func pickLineTake(_ line: Int, _ id: String) {
        guard let take else { return }
        library.save(song)
        let j = RenderJob(mode: .draft)
        lineJob = j
        note = "Switching line \(line + 1) to another take…"
        let args = ["resing-pick", take.path, "--line", "\(line)", "--take-id", id,
                    "--timing", WordTiming.url(for: take).path, "--lyrics", song.url.path, "--stems-dir", stemsDir.path]
        let path = take.path
        j.run(args: args) { j in
            guard self.take?.path == path else { return }
            if let e = j.error {
                note = "Couldn't switch the take of line \(line + 1): \(e)"
            } else {
                pendingNote = "Line \(line + 1) now uses \(id == "original" ? "the original" : "another take"). Only its vocal changed."
                loadTake()
            }
        }
    }

    // MARK: Track data

    /// Read tracks.json, rows.json and lines.json for the loaded take; split the take into its
    /// tracks in the background when they are missing (the page works with words only meanwhile).
    func loadTracks() {
        guard let take, loadedTake == take else {
            trackInfo = nil
            trackRows = nil
            lineTakes = nil
            tracksNote = nil
            return
        }
        if tracksJob?.isRunning != true { tracksNote = nil }
        trackInfo = TrackFiles.loadInfo(for: take, timing: timing)
        trackRows = TrackFiles.loadRows(for: take, timing: timing)
        lineTakes = TrackFiles.loadLines(for: take, timing: timing)
        lineBPM = planBPM
        lineKey = planKey
        lineStopAt = nil
        if openLine != nil, let t = timing, !t.words.contains(where: { $0.line == openLine }) { openLine = nil }
        if showLines && (trackInfo == nil || trackRows == nil) { splitTracks(take) }
    }

    /// `engine.py tracks split`, once per take per session.
    func splitTracks(_ forTake: URL) {
        guard Engine.isInstalled, !tracksTried.contains(forTake.path) else { return }
        tracksTried.insert(forTake.path)
        let j = RenderJob(mode: .draft)
        tracksJob = j
        tracksNote = "Reading the tracks… about a minute, once per take"
        var args = ["tracks", "split", forTake.path, "--stems-dir", stemsDir.path]
        if let plan = planURL { args += ["--plan", plan.path] }
        let path = forTake.path
        j.run(args: args) { j in
            guard self.take?.path == path else { return }
            if let e = j.error {
                tracksNote = "Couldn't read the tracks, so only the words show for now. (\(e))"
            } else {
                tracksNote = nil
                loadTracks()
            }
        }
    }
}

// MARK: - The page

/// Section headers and line cards, top to bottom. Follows the playing line unless you scrolled
/// in the last few seconds.
struct LinePageView: View {
    let sections: [LineSection]
    let openID: Int?
    let rows: Set<LineRow>
    let selected: Int?
    let current: Int?
    let time: Double?
    let playing: Bool
    let actions: LineActions

    @State private var lastUserScroll = Date.distantPast

    private var cards: [LineCardModel] { sections.flatMap(\.cards) }

    private var playingLine: Int? {
        guard let time else { return nil }
        // One line at a time, by the clock alone: the line that started last. (Going by the lit
        // word made the page jump, because a backup word can belong to a far-away line.)
        var best: (id: Int, start: Double)?
        for c in cards where c.hasWords && c.lineStart <= time + 0.05 {
            if best == nil || c.lineStart >= best!.start { best = (c.id, c.lineStart) }
        }
        return best?.id ?? cards.first(where: \.hasWords)?.id
    }

    private var selectedLine: Int? {
        guard let selected else { return nil }
        return cards.first { $0.holds(selected) }?.id
    }

    var body: some View {
        let playLine = playingLine
        let selLine = selectedLine
        return ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(sections) { s in
                        sectionBlock(s, playLine: playLine)
                    }
                }
                .padding(.trailing, 6)
                .padding(.bottom, 8)
            }
            .onScrollPhaseChange { _, phase in
                if phase == .interacting || phase == .tracking || phase == .decelerating { lastUserScroll = Date() }
            }
            .onChange(of: playLine) { _, l in
                guard playing, let l, Date().timeIntervalSince(lastUserScroll) > 3 else { return }
                withAnimation(.easeOut(duration: 0.35)) { proxy.scrollTo(l, anchor: UnitPoint(x: 0.5, y: 0.35)) }
            }
            .onChange(of: selLine) { _, l in
                guard !playing, let l else { return }
                withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(l) }
            }
        }
    }

    @ViewBuilder private func sectionBlock(_ s: LineSection, playLine: Int?) -> some View {
        if s.name != nil || !s.detail.isEmpty {
            LineSectionHeader(section: s)
        }
        ForEach(s.cards) { c in
            card(c, playLine: playLine).id(c.id)
        }
    }

    private func card(_ c: LineCardModel, playLine: Int?) -> some View {
        let isOpen = openID == c.id
        var head: Double?
        // the playhead shows on the playing line only, never on two cards at once
        if let t = time, c.hasWords, c.id == playLine, c.span.contains(t) { head = c.span.fraction(t) }
        return LineCard(model: c, isOpen: isOpen, rows: isOpen ? Set(LineRow.allCases) : rows,
                        selected: c.holds(selected) ? selected : nil,
                        current: c.holds(current) ? current : nil,
                        playhead: head, actions: actions)
            .equatable()
    }
}

/// "VERSE 1  rapped · bars 9 to 12 ───────"
struct LineSectionHeader: View {
    let section: LineSection
    var body: some View {
        let color = Theme.sectionColor(section.name ?? "")
        HStack(spacing: 8) {
            if section.name != nil {
                Text(section.label.uppercased()).font(.caption.weight(.bold)).foregroundStyle(color)
            }
            if !section.detail.isEmpty {
                Text(section.detail).font(.caption).foregroundStyle(.secondary)
            }
            Rectangle().fill(color.opacity(0.25)).frame(height: 1)
        }
        .padding(.top, 6)
    }
}
