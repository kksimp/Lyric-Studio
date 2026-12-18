import AVFoundation
import SwiftUI

/// Step 3: the word editor and the take's layers.
/// Every lyric word is a block on a timeline over the vocal waveform. Press play and the sung word
/// lights up; pause, drag a word's edge to stretch or shorten it. Word edits and added sounds are
/// switchable layers (like Photoshop): hear the mix in seconds, then save it as-is or bake it with
/// the AI into a new clean take.
struct EditView: View {
    @Environment(Library.self) var library
    @Bindable var song: Song
    @Binding var take: URL?
    var onBack: () -> Void

    @State var timing: WordTiming?
    @State var edits: WordEdits?
    @State var stack = LayerStack()
    @State var selected: Int?
    @State var pps: Double = 260          // pixels per second (words are tight to their syllables)
    @State var peaks: [Float] = []         // vocal waveform, one value per 20 ms
    @State var player = Player()
    @State var job: RenderJob?
    @State var busy: String?
    @State var note: String?
    @State var preview: (url: URL, start: Double)?
    @State var strength: SoundEditorView.Strength = .light
    @State var renders: [URL] = []
    @State var editingLayer: SoundLayer?
    @State var editingFX: VocalFXLayer?
    @State var chat = ChatModel()
    @State var gridPhase: Double?
    @State var barPhase: Double?
    @State var addingFX = false
    @State var addingLayer = false
    @State var loadedTake: URL?
    /// word index -> the word you dragged that moved it (each dragged word is its own layer)
    @State var groupOf: [Int: Int] = [:]
    @State var history: [LayerStack] = []
    @State var future: [LayerStack] = []
    @State var restoring = false
    @State var lastChange = Date.distantPast
    @State var userScrolling = false
    @State var timelineDragging = false
    @State var scrollPos = ScrollPosition(edge: .leading)
    @State var viewWidth: Double = 0
    @State var autoMixTask: Task<Void, Never>?
    /// Feedback to show once the take that was just saved/baked has finished loading (loading a take resets `note`).
    @State var pendingNote: String?

    // The line-by-line page (LineEditorView.swift)
    /// "lines" (the page of lyric lines, default) or "timeline" (the old horizontal strip).
    @AppStorage("edit.layout") var editLayout = "lines"
    /// Rows shown under closed lines, e.g. "words,melody,drums".
    @AppStorage("edit.lineRows") var lineRowsSetting = "words,melody,drums"
    @State var trackInfo: TrackInfo?
    @State var trackRows: TrackRows?
    @State var lineTakes: LineTakes?
    @State var openLine: Int?
    /// The line whose takes the right-hand panel shows.
    @State var inspectedLine: Int?
    @State var tracksJob: RenderJob?
    @State var tracksNote: String?
    /// Takes whose track split was already tried this session (never retried in a loop).
    @State var tracksTried: Set<String> = []
    /// "Hear just this line": pause here.
    @State var lineStopAt: Double?
    @State var lineJob: RenderJob?
    @State var lockBusy = false
    @State var lineBPM: Double?
    @State var lineKey: String?

    let peakStep = 0.02

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                header
                if let timing, let edits {
                    if showLines {
                        linesTopBar(timing)
                        linesPickRow(timing)
                        linesPage(timing, edits)
                        mixControls.card()
                    } else {
                        KaraokeLine(timing: timing, spans: activeSpans, time: player.url == nil ? nil : player.heardTime,
                                    current: currentWord, selected: selected)
                        timeline(timing, edits)
                        controlsCard(edits)
                        lyricSheet(timing, edits)
                    }
                } else {
                    emptyState
                    if player.url != nil { NowPlayingBar(player: player) }
                    mixControls.card()
                    Spacer(minLength: 0)
                }
                ChatBar(chat: chat, send: sendChat, perform: applyChat, undo: undoChat)
                HStack {
                    Button(action: onBack) { Label("Back to beat", systemImage: "arrow.left") }
                    Spacer()
                    if let note { Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                }
            }
            rightColumn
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
        .onChange(of: loadedTake) { _, _ in loadTracks() }
        .onChange(of: editLayout) { _, _ in loadTracks() }
        .onChange(of: player.currentTime) { _, t in stopLineIfDone(t) }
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
        .onDisappear { autoMixTask?.cancel(); player.stop() }
        .sheet(isPresented: $addingLayer) {
            if let take {
                SoundEditorView(take: take, outFolder: library.rendersFolder(for: song), style: song.file.renderStyle,
                                onSaved: { _ in }, layer: nil, onLayer: { stack.sounds.append($0) },
                                startAt: player.url != nil ? player.currentTime : nil)
            }
        }
        .sheet(isPresented: $addingFX) { fxEditor(nil) }
        .sheet(item: $editingFX) { fx in fxEditor(fx) }
        .sheet(item: $editingLayer) { layer in
            if let take {
                SoundEditorView(take: take, outFolder: library.rendersFolder(for: song), style: song.file.renderStyle,
                                onSaved: { _ in }, layer: layer, onLayer: { updated in
                                    if let i = stack.sounds.firstIndex(where: { $0.id == updated.id }) { stack.sounds[i] = updated }
                                })
            }
        }
    }

    // MARK: Right column

    /// The layers; on the line page also the panel for the selected word and its line's takes.
    @ViewBuilder var rightColumn: some View {
        if showLines, let timing, let edits {
            VStack(spacing: 12) {
                lineInspector(timing, edits)
                    .frame(maxHeight: .infinity)
                layersPanel
                    .frame(maxHeight: 300)
            }
            .frame(width: 300)
        } else {
            layersPanel
                .frame(width: 300)
        }
    }

    var layersPanel: some View {
        LayersPanel(stack: $stack, timing: timing, chatMade: chat.madeIDs,
                    onAdd: { addingLayer = true },
                    onEdit: { editingLayer = $0 },
                    onToggleWord: { g in toggleWordLayer(g); autoMix(focus: edits?.spans[g].start) },
                    onToggleSound: { l in autoMix(focus: l.kind == "riser" ? max(0, l.at - l.length) : l.at) },
                    onAddFX: { addingFX = true },
                    onEditFX: { editingFX = $0 },
                    onToggleFX: { f in autoMix(focus: f.start) },
                    onDeleteWord: deleteWordLayer,
                    onSelectWord: { select($0) })
    }

    // MARK: Header / empty

    /// Every lyric line under its section; the sung line is lit and followed. Click a line to jump to it.
    func lyricSheet(_ timing: WordTiming, _ edits: WordEdits) -> some View {
        let spans = activeSpans
        let wordLines = timing.words.map(\.line)
        let pos = player.url == nil ? nil : EditLayout.position(at: player.heardTime, starts: spans.map(\.start), wordLines: wordLines)
        return LyricSheet(lyrics: song.file.lyrics, timing: timing, spans: spans, hasPlayer: player.url != nil,
                          position: pos, active: currentWord, selected: selected,
                          onSelectLine: { line in
                              let l = EditLayout.Line(id: line, text: "", words: timing.words.indices.filter { timing.words[$0].line == line })
                              if let w = EditLayout.firstWord(of: l, shown: { timing.words[$0].isShown }) { select(w) }
                          })
            .equatable()
            .frame(minHeight: 140, maxHeight: .infinity)
    }

    var header: some View {
        HStack {
            Label("Take", systemImage: "waveform").font(.headline)
            Picker("", selection: $take) {
                ForEach(renders, id: \.self) { Text($0.deletingPathExtension().lastPathComponent).tag(Optional($0)) }
            }
            .labelsHidden().frame(maxWidth: 520)
            .help("Which take you're editing. Saving or baking makes a new take; the original stays.")
            .disabled(busy != nil || job?.isRunning == true)
            Picker("", selection: $editLayout) {
                Text("Lines").tag("lines")
                Text("Timeline").tag("timeline")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .help("Lines: every lyric line with its tracks under it. Timeline: the whole song as one strip.")
            Spacer()
            if timing != nil && !showLines {
                Image(systemName: "minus.magnifyingglass").foregroundStyle(.secondary)
                Slider(value: $pps, in: 40...400).frame(width: 140).help("Zoom the word timeline")
                Image(systemName: "plus.magnifyingglass").foregroundStyle(.secondary)
            }
        }
    }

    var emptyState: some View {
        VStack(spacing: 10) {
            if take == nil {
                emptyTile("music.note.list", "Make a take on the Beat step first, then come back to edit it.")
            } else if song.file.lyricLines.isEmpty {
                emptyTile("text.alignleft", "This song has no lyrics yet. Add some on the Lyrics step so I can line the words up.")
            } else if let job, job.isRunning, job.mode == .draft, busy == "words" {
                VStack(alignment: .leading, spacing: 8) {
                    SectionTitle(title: "Finding when each word is sung…")
                    ProgressView(value: job.overall).tint(Theme.accent)
                    Text(job.message).font(.caption).foregroundStyle(.secondary)
                    Text("First time per take only: about a minute (splits the vocals, then lines up every word).")
                        .font(.caption).foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                emptyTile("waveform.and.magnifyingglass",
                          "To edit words, I first need to find when each one is sung in this take. (Sound layers work without it.)") {
                    if let e = job?.error, busy == nil { Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.red).font(.callout) }
                    Button("Find the words (about 1 min)") { findWords() }
                        .buttonStyle(.filled)
                        .disabled(take == nil || song.file.lyricLines.isEmpty || job?.isRunning == true)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .card(padding: 20)
    }

    private func emptyTile<Extra: View>(_ icon: String, _ text: String, @ViewBuilder extra: () -> Extra = { EmptyView() }) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 22, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 52, height: 52)
                .background(Theme.placeholderGradient(for: song.file.title), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            Text(text).multilineTextAlignment(.center).foregroundStyle(.secondary)
            extra()
        }
        .frame(maxWidth: .infinity)
    }
}
