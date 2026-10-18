import AVFoundation
import SwiftUI

/// Step 3: the word editor. Every lyric word is a block on a timeline over the vocal waveform.
/// Press play and the sung word lights up; pause, drag a word's edge to stretch or shorten it,
/// preview it instantly, then save it or let the AI re-blend that part.
struct EditView: View {
    @Environment(Library.self) private var library
    @Bindable var song: Song
    @Binding var take: URL?
    var onBack: () -> Void

    @State private var timing: WordTiming?
    @State private var edits: WordEdits?
    @State private var selected: Int?
    @State private var pps: Double = 260          // pixels per second (words are tight to their syllables)
    @State private var peaks: [Float] = []         // vocal waveform, one value per 20 ms
    @State private var player = Player()
    @State private var job: RenderJob?
    @State private var busy: String?
    @State private var note: String?
    @State private var preview: (url: URL, start: Double, end: Double)?
    @State private var strength: SoundEditorView.Strength = .light
    @State private var renders: [URL] = []

    private let peakStep = 0.02

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if let timing, let edits {
                KaraokeLine(timing: timing, spans: activeSpans, time: player.url == nil ? nil : player.currentTime,
                            current: currentWord, selected: selected)
                timeline(timing, edits)
                NowPlayingBar(player: player)
                actions(edits)
            } else {
                emptyState
            }
            Spacer(minLength: 0)
            HStack {
                Button(action: onBack) { Label("Back to beat", systemImage: "arrow.left") }
                Spacer()
                if let note { Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
            }
        }
        .padding(20)
        .onAppear { loadRenders(); loadTake() }
        .onChange(of: take) { _, _ in loadTake() }
        .onDisappear { player.stop() }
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
                Text("Make a take on the Beat step first, then come back to edit its words.")
                    .foregroundStyle(.secondary)
            } else if let job, job.isRunning {
                Text("Finding when each word is sung…").font(.headline)
                ProgressView(value: job.overall)
                Text(job.message).font(.caption).foregroundStyle(.secondary)
                Text("First time per take only: about a minute (splits the vocals, then listens for every word).")
                    .font(.caption).foregroundStyle(.tertiary)
            } else {
                Text("To edit words, I first need to find when each one is sung in this take.")
                if let e = job?.error { Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
                Button("Find the words (about 1 min)") { findWords() }
                    .buttonStyle(.borderedProminent)
                    .disabled(take == nil || song.file.lyricLines.isEmpty)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: Timeline

    /// Word times for what's playing: edited times while hearing the edit, original otherwise.
    private var activeSpans: [WordEdits.Span] {
        guard let edits else { return [] }
        return preview?.url == player.url && player.url != nil ? edits.spans : edits.original
    }

    private var currentWord: Int? {
        guard let timing, player.url != nil else { return nil }
        // while hearing an edited preview, times follow the edited spans
        if let edits, preview?.url == player.url {
            let t = player.currentTime
            return edits.spans.firstIndex { t >= $0.start && t < $0.end }
        }
        return timing.index(at: player.currentTime)
    }

    private func timeline(_ timing: WordTiming, _ edits: WordEdits) -> some View {
        let width = max(1, timing.duration * pps)
        return ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: true) {
                ZStack(alignment: .topLeading) {
                    // scroll anchors, one per second
                    HStack(spacing: 0) {
                        // ids are "t<second>" so they can't collide with word-block ids (0, 1, 2…)
                        ForEach(0..<Int(timing.duration.rounded(.up)), id: \.self) { s in
                            Color.clear.frame(width: pps, height: 1).id("t\(s)")
                        }
                    }
                    TimeRuler(duration: timing.duration, pps: pps).frame(width: width, height: 16)
                    Waveform(peaks: peaks, step: peakStep, pps: pps)
                        .frame(width: width, height: 70).offset(y: 40)
                    // line labels
                    ForEach(Array(lineStarts(timing, edits).enumerated()), id: \.offset) { _, item in
                        Text("L\(item.line + 1)").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                            .offset(x: item.x, y: 20)
                    }
                    // word blocks
                    ForEach(edits.spans.indices, id: \.self) { i in
                        WordBlock(word: timing.words[i].word,
                                  span: edits.spans[i],
                                  pps: pps,
                                  isCurrent: currentWord == i,
                                  isSelected: selected == i,
                                  isChanged: edits.spans[i] != edits.original[i],
                                  isGuess: !timing.words[i].matched,
                                  onTap: { select(i) },
                                  onResize: { edge, t in resize(i, edge: edge, to: t) })
                    }
                    // playhead
                    if player.url != nil {
                        Rectangle().fill(Color.accentColor).frame(width: 2, height: 150)
                            .offset(x: player.currentTime * pps, y: 16)
                            .allowsHitTesting(false)
                    }
                }
                .frame(width: width, height: 170, alignment: .topLeading)
                .contentShape(Rectangle())
                .onTapGesture(coordinateSpace: .local) { p in player.url == nil ? () : player.seek(to: p.x / pps) }
            }
            .frame(height: 185)
            .background(Color(nsColor: .textBackgroundColor).opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            // follow the playhead (playing or scrubbing), and start where the take is cued
            .onChange(of: Int(player.currentTime)) { _, s in
                withAnimation(.linear(duration: 0.3)) { proxy.scrollTo("t\(s)", anchor: .center) }
            }
            .onAppear { proxy.scrollTo("t\(Int(player.currentTime))", anchor: .center) }
            .onChange(of: selected) { _, i in
                if let i { withAnimation { proxy.scrollTo("t\(Int(edits.spans[i].start))", anchor: .center) } }
            }
        }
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

    // MARK: Actions

    private func actions(_ edits: WordEdits) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button { togglePlay() } label: {
                    Label(player.isPlaying ? "Pause" : "Play", systemImage: player.isPlaying ? "pause.fill" : "play.fill")
                }
                .keyboardShortcut(.space, modifiers: [])
                if let i = selected, let timing {
                    Text("“\(timing.words[i].word)”  \(fmt(edits.spans[i].start))–\(fmt(edits.spans[i].end))  (\(String(format: "%.2f", edits.spans[i].end - edits.spans[i].start)) s)")
                        .font(.callout.monospacedDigit())
                    Button("−") { nudgeEnd(i, -0.05) }.help("Shorter by 0.05 s")
                    Button("+") { nudgeEnd(i, 0.05) }.help("Longer by 0.05 s")
                } else {
                    Text("Click a word to select it. Drag its right edge to stretch or shorten it, the left edge to start it earlier.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if let busy { ProgressView().controlSize(.small); Text(busy).font(.caption).foregroundStyle(.secondary) }
            }
            HStack {
                Button("Undo all") { self.edits?.reset(); preview = nil }.disabled(!edits.hasChanges)
                Text(edits.hasChanges ? "\(edits.changedIndices.count) word\(edits.changedIndices.count == 1 ? "" : "s") changed" : "No changes yet")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Hear the edit") { Task { await makePreview(play: true) } }
                    .disabled(!edits.hasChanges || busy != nil)
                Button("Save without AI") { Task { await save(blend: false) } }
                    .disabled(!edits.hasChanges || busy != nil || job?.isRunning == true)
                Picker("", selection: $strength) {
                    ForEach(SoundEditorView.Strength.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden().frame(width: 100).help("How much the AI may reshape the music around the edit")
                Button("Reblend with AI") { Task { await save(blend: true) } }
                    .buttonStyle(.borderedProminent)
                    .disabled(!edits.hasChanges || busy != nil || job?.isRunning == true)
            }
            if let job, job.isRunning || job.error != nil, timing != nil {
                ProgressView(value: job.overall)
                Text(job.error ?? job.message).font(.caption).foregroundStyle(job.error == nil ? Color.secondary : Color.red)
            }
        }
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

    private func togglePlay() {
        if player.url == nil, let src = preview?.url ?? take { player.play(src, from: selected.map { max(0, (edits?.spans[$0].start ?? 0) - 0.5) } ?? 0); return }
        player.isPlaying ? player.pause() : player.resume()
    }

    private func resize(_ i: Int, edge: WordBlock.Edge, to t: Double) {
        guard var e = edits else { return }
        let ok = edge == .end ? e.setEnd(i, to: t) : e.setStart(i, to: t)
        if ok {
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
        guard let take, let t = WordTiming.load(for: take) else { timing = nil; edits = nil; return }
        timing = t
        edits = WordEdits(t)
        // load the take paused so the scrubber works right away (`-loadTakeAt` for testing)
        player.play(take, from: max(0, UserDefaults.standard.double(forKey: "loadTakeAt")))
        player.pause()
        let rate = Int((t.match_rate * 100).rounded())
        note = "\(t.words.count) words, \(rate)% heard clearly. Dimmed words are best guesses between their neighbours."
        loadPeaks(t)
    }

    private func findWords() {
        guard let take else { return }
        library.save(song)
        let j = RenderJob(mode: .draft)
        job = j
        j.run(args: ["words", take.path, "--lyrics", song.url.path, "--stems-dir", stemsDir.path,
                     "--out", WordTiming.url(for: take).path]) { _ in loadTake() }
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

    /// Runs `engine.py wordedit` and returns the edited take (kept in a temp folder).
    private func makePreview(play: Bool) async -> (url: URL, start: Double, end: Double)? {
        if let p = preview {
            if play { player.play(p.url, from: max(0, p.start - 1.5)) }
            return p
        }
        guard let take, let edits else { return nil }
        busy = "Stretching the vocal…"
        defer { busy = nil }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("LyricStudio-edit-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let editsFile = work.appendingPathComponent("edits.json")
        let out = work.appendingPathComponent("edited.wav")
        do {
            try edits.engineJSON.write(to: editsFile)
            let r = try await Engine.quick(["wordedit", WordTiming.url(for: take).path, "--edits", editsFile.path, "--out", out.path])
            let p = (url: out, start: r["start"] as? Double ?? 0, end: r["end"] as? Double ?? 0)
            preview = p
            if play { player.play(out, from: max(0, p.start - 1.5)) }
            return p
        } catch {
            note = error.localizedDescription
            return nil
        }
    }

    private func save(blend: Bool) async {
        guard let take, let p = await makePreview(play: false) else { return }
        let folder = library.rendersFolder(for: song)
        let base = take.deletingPathExtension().lastPathComponent
        let name = base + " + word edit" + (blend ? " (AI blend)" : "")
        let timingSrc = p.url.deletingPathExtension().appendingPathExtension("words.json")
        let planSrc = take.deletingPathExtension().appendingPathExtension("plan.json")
        func copy(_ a: URL, _ b: URL) { try? FileManager.default.removeItem(at: b); try? FileManager.default.copyItem(at: a, to: b) }

        if !blend {
            let dest = folder.appendingPathComponent(name + ".wav")
            copy(p.url, dest)
            copy(timingSrc, WordTiming.url(for: dest))
            if FileManager.default.fileExists(atPath: planSrc.path) { copy(planSrc, folder.appendingPathComponent(name + ".plan.json")) }
            note = "Saved “\(name)”."
            loadRenders()
            self.take = dest
            return
        }
        var args = ["blend", p.url.path, "--start", "\(p.start)", "--end", "\(p.end)", "--strength", strength.rawValue,
                    "--describe", "", "--style", song.file.style, "--name", name, "--out", folder.path]
        if FileManager.default.fileExists(atPath: planSrc.path) { args += ["--plan", planSrc.path] }
        let j = RenderJob(mode: .draft)
        job = j
        j.run(args: args) { j in
            guard let f = j.finishedFile else { return }
            let wav = f.deletingPathExtension().appendingPathExtension("wav")
            copy(timingSrc, WordTiming.url(for: wav))  // same words, same times
            note = "Saved “\(name)”."
            loadRenders()
            self.take = wav
        }
    }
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
        let idx = timing.words.indices.filter { timing.words[$0].line == line }
        let text = idx.reduce(Text("")) { acc, i in
            let w = Text(timing.words[i].word + " ")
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
    var onTap: () -> Void
    var onResize: (Edge, Double) -> Void

    @State private var dragBase: Double?

    var body: some View {
        let w = max(4, (span.end - span.start) * pps)
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 4)
                .fill(fill)
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 2))
            Text(word).font(.caption).lineLimit(1).padding(.horizontal, 4)
                .foregroundStyle(isGuess ? .secondary : .primary)
                .frame(width: w, alignment: .leading).clipped()
            if isSelected {
                handle(.start).frame(width: 7).frame(maxWidth: .infinity, alignment: .leading)
                handle(.end).frame(width: 7).frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .frame(width: w, height: 30)
        .offset(x: span.start * pps, y: 118)
        .onTapGesture(perform: onTap)
        .help("\(word): \(String(format: "%.2f", span.end - span.start)) s")
    }

    private var fill: Color {
        if isCurrent { return .yellow.opacity(0.75) }
        if isChanged { return .orange.opacity(0.55) }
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
