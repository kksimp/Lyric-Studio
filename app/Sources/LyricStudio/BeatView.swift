import AVFoundation
import SwiftUI

/// Step 2: describe the sound, then render a Draft (turbo + 0.6B planner) or a Final
/// (SFT + 4B planner). Shows progress, plays results, exports them.
struct BeatView: View {
    @Environment(Library.self) private var library
    @Bindable var song: Song
    var onBack: () -> Void
    var onEdit: (URL?) -> Void

    @State private var job: RenderJob?
    @State private var renders: [URL] = []
    @State private var player = Player()
    @State private var soundTake: URL?
    @State private var exportTake: URL?
    @State private var voiceTake: URL?
    @State private var showQueue = false
    @State private var takeToTrash: URL?
    private let taste = TasteStore.shared
    private let queue = RenderQueue.shared

    static let defaultStyle = "bass-heavy rock pop rap blend, punchy 808s, distorted guitar, energetic"

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    styleCard
                    SongSettingsCard(song: song)
                    renderSection
                    takesSection
                }
                .padding(20)
            }
            if player.url != nil { NowPlayingBar(player: player).padding(.horizontal, 20).padding(.top, 8) }
            footer.padding(.horizontal, 20).padding(.vertical, 12)
        }
        .onAppear {
            if song.file.style.isEmpty { song.file.style = Self.defaultStyle }
            loadRenders()
            // `--args -openSoundEditor YES` opens the editor on the newest take (for testing).
            if UserDefaults.standard.bool(forKey: "openSoundEditor") { soundTake = renders.first }
            // `--args -openExport YES` opens Export & release on the newest take (for testing).
            if UserDefaults.standard.bool(forKey: "openExport") { exportTake = renders.first }
            // `--args -loadTakeAt 76` loads the newest take paused at 1:16 (for testing; silent).
            let t = UserDefaults.standard.double(forKey: "loadTakeAt")
            if t > 0, let first = renders.first { player.play(first, from: t); player.pause() }
        }
        .onDisappear { player.stop() }
        .onChange(of: queue.finishedCount) { _, _ in loadRenders() }
        .sheet(isPresented: $showQueue) { QueueView() }
        .confirmationDialog("Move this take to the Trash?", isPresented: Binding(get: { takeToTrash != nil }, set: { if !$0 { takeToTrash = nil } }),
                            titleVisibility: .visible, presenting: takeToTrash) { url in
            Button("Move to Trash", role: .destructive) { trash(url) }
            Button("Cancel", role: .cancel) {}
        } message: { url in
            Text("“\(url.deletingPathExtension().lastPathComponent)” and its plan, words and layers go to the Trash. You can put them back from there.")
        }
        .sheet(item: $voiceTake) { url in
            VoiceView(take: url, song: song, rendersFolder: library.rendersFolder(for: song), onNewTake: { _ in loadRenders() })
        }
        .sheet(item: $exportTake) { url in
            ExportView(take: url, song: song, folder: library.rendersFolder(for: song))
        }
        .sheet(item: $soundTake) { url in
            SoundEditorView(take: url, outFolder: library.rendersFolder(for: song), style: song.file.renderStyle,
                            onSaved: { _ in loadRenders() },
                            startAt: player.url == url ? player.currentTime : nil)
        }
    }

    private var styleCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(title: "Style", subtitle: "Describe the sound in your own words: genre, instruments, mood, tempo.")
            TextEditor(text: $song.file.style)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(8)
                .frame(height: 70)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary))
            ArtistNameWarning(song: song)
            StyleChipsRow(song: song)
            ProfilePicker(song: song)
            tasteRow
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private var renderSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionTitle(title: "Make a beat")
                Spacer()
                Menu {
                    Button("Queue a Final") { queue.add(song, mode: .final) }
                    Button("Queue 3 Finals (pick the best)") { queue.add(song, mode: .final, count: 3) }
                    Button("Queue a Draft") { queue.add(song, mode: .draft) }
                    Divider()
                    Button("Open the queue…") { showQueue = true }
                } label: {
                    Label(queue.waiting.isEmpty ? "Queue" : "Queue (\(queue.waiting.count) waiting)", systemImage: "list.bullet.rectangle")
                }
                .menuStyle(.borderlessButton).fixedSize()
                .disabled(!Engine.isInstalled)
                .help("Line up renders to run one after another (overnight is fine); you get a notification when they're done")
            }
            HStack(alignment: .top, spacing: 12) {
                ForEach(RenderMode.allCases) { mode in
                    ModeCard(mode: mode, job: job?.mode == mode ? job : nil, busy: job?.isRunning == true,
                             enabled: Engine.isInstalled,
                             render: { start(mode) }, queue: { queue.add(song, mode: mode) },
                             tryDraft: { start(.draft) })
                }
            }
            if !Engine.isInstalled {
                Label("The music engine isn't set up at \(Engine.folder.path). See engine/README.md, or change the folder in Settings.",
                      systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange)
            }
        }
    }

    private var takesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionTitle(title: "Takes")
                if !renders.isEmpty { Badge(text: "\(renders.count)") }
            }
            if renders.isEmpty {
                Text("Nothing yet. Start with a Draft to hear how it's shaping up.")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).card()
            } else {
                LazyVStack(spacing: 8) {
                    ForEach(renders, id: \.self) { url in
                        TakeRowView(url: url, player: player, addSound: { soundTake = url },
                                    editWords: { player.stop(); taste.record(.edited, take: url, song: song); onEdit(url) },
                                    exportTake: { taste.record(.released, take: url, song: song); exportTake = url },
                                    voiceTake: { player.stop(); voiceTake = url },
                                    trash: { takeToTrash = url },
                                    rating: taste.rating(of: url),
                                    rate: { r in taste.record(taste.rating(of: url) == r ? .cleared : r, take: url, song: song) })
                            .contextMenu {
                                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                                Divider()
                                Button("Move Take to Trash…", role: .destructive) { takeToTrash = url }
                            }
                    }
                }
            }
        }
    }

    private var footer: some View {
        HStack {
            Button(action: onBack) { Label("Back to lyrics", systemImage: "arrow.left") }
            Spacer()
            if !song.file.sections.isEmpty {
                Text(song.file.sections.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Button {
                let target = player.url ?? renders.first   // read before stop() clears it
                player.stop()
                onEdit(target)
            } label: {
                Label("Next: edit mix", systemImage: "arrow.right")
            }
            .disabled(renders.isEmpty)
            .help("Open the take that's loaded in the player, or the newest one")
        }
    }

    /// Style phrases you liked before that aren't in the style box yet: tap one to add it.
    @ViewBuilder private var tasteRow: some View {
        let profile = taste.profile
        let ideas = TasteStore.suggestions(profile, for: song.file.style)
        if !ideas.isEmpty || profile.bpm != nil {
            FlowLayout(spacing: 6) {
                Text("Your taste:").font(.caption).foregroundStyle(.secondary)
                ForEach(ideas, id: \.self) { p in
                    Button("+ \(p)") { song.file.addStyle([p]) }.buttonStyle(.bordered).controlSize(.small)
                }
                if let bpm = profile.bpm {
                    Text("you tend to keep songs around \(bpm) BPM").font(.caption).foregroundStyle(.tertiary)
                }
            }
            .help("Learned from your thumbs up and down, the takes you edit and release, and the ones you delete")
        }
    }

    private func start(_ mode: RenderMode) {
        song.file.syncProfileTempo()
        library.save(song)  // the engine reads the .lyric file from disk
        let j = RenderJob(mode: mode)
        job = j
        j.start(song: song.url, style: song.file.renderStyle, out: library.rendersFolder(for: song)) { _ in
            loadRenders()
        }
    }

    /// A take is several files (audio, plan, words, layers, log); trash them together.
    private func trash(_ url: URL) {
        if player.url == url { player.stop() }
        let base = url.deletingPathExtension().lastPathComponent
        let dir = url.deletingLastPathComponent()
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        taste.record(.trashed, take: url, song: song)
        for f in files where f.lastPathComponent.hasPrefix(base + ".") {
            try? FileManager.default.trashItem(at: f, resultingItemURL: nil)
        }
        loadRenders()
    }

    private func loadRenders() {
        let dir = library.rendersFolder(for: song)
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.creationDateKey])) ?? []
        // Prefer the mp3 of each take; fall back to the wav.
        let audio = files.filter { ["mp3", "wav"].contains($0.pathExtension) }
        let byName = Dictionary(grouping: audio) { $0.deletingPathExtension().lastPathComponent }
        // Newest take first.
        func made(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast }
        renders = byName.values.compactMap { group in group.first { $0.pathExtension == "mp3" } ?? group.first }
            .sorted { made($0) > made($1) }
        library.refreshInfo(for: song)   // sidebar and header take counts follow right away
    }
}

/// Plays one take at a time, at 0.25x to 2x speed (pitch kept). Pausing keeps the position;
/// `seek` scrubs. Built on AVAudioEngine because AVAudioPlayer only goes down to 0.5x.
@Observable
final class Player {
    static let speeds: [Float] = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 1.75, 2]

    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private let node = AVAudioPlayerNode()
    @ObservationIgnored private let stretch = AVAudioUnitTimePitch()
    @ObservationIgnored private var file: AVAudioFile?
    @ObservationIgnored private var startFrame: AVAudioFramePosition = 0
    @ObservationIgnored private var sampleRate: Double = 48000
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var routeObserver: NSObjectProtocol?
    /// Where playback last started (song seconds): the highlight never goes back before it.
    @ObservationIgnored private var heardFloor: Double = 0

    /// The loaded take (stays set while paused).
    private(set) var url: URL?
    private(set) var isPlaying = false
    private(set) var duration: Double = 0
    var currentTime: Double = 0
    /// While dragging the scrubber, the timer leaves currentTime alone.
    var isScrubbing = false
    var rate: Float = 1 { didSet { stretch.rate = rate } }
    /// How late the sound reaches the listener (real seconds), re-measured on play and when the
    /// sound output changes (for example plugging in or connecting Bluetooth headphones).
    private(set) var outputDelay: Double = 0
    private(set) var outputIsBluetooth = false

    /// The song time the listener hears right now. Use it for anything that lights up or moves in
    /// step with the sound (karaoke words, playheads, follow-scrolling). While paused or scrubbing it
    /// equals `currentTime`. Seeking, resuming and placing edits keep using `currentTime`.
    var heardTime: Double {
        guard isPlaying, !isScrubbing else { return currentTime }
        return OutputDelay.heardTime(current: currentTime, delay: outputDelay, manualOffset: OutputDelay.manualOffset,
                                     rate: Double(rate), floor: heardFloor)
    }

    /// The take that is audibly playing right now (nil when paused or stopped).
    var playing: URL? { isPlaying ? url : nil }

    init() {
        engine.attach(node)
        engine.attach(stretch)
        routeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            self?.outputChanged()
        }
    }

    deinit {
        if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
    }

    func toggle(_ url: URL) {
        if self.url == url { isPlaying ? pause() : resume() } else { play(url) }
    }

    func play(_ url: URL, from time: Double = 0) {
        stop()
        guard let f = try? AVAudioFile(forReading: url) else { return }
        file = f
        self.url = url
        sampleRate = f.processingFormat.sampleRate
        duration = Double(f.length) / sampleRate
        engine.disconnectNodeOutput(node)
        engine.disconnectNodeOutput(stretch)
        engine.connect(node, to: stretch, format: f.processingFormat)
        engine.connect(stretch, to: engine.mainMixerNode, format: f.processingFormat)
        stretch.rate = rate
        schedule(from: time)
        resume()
    }

    func resume() {
        guard file != nil else { return }
        if currentTime >= duration - 0.05 { schedule(from: 0) }
        if !engine.isRunning { try? engine.start() }
        node.play()
        isPlaying = true
        heardFloor = currentTime
        measureOutputDelay()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.tick() }
    }

    func pause() {
        currentTime = position
        node.pause()
        isPlaying = false
        timer?.invalidate()
    }

    func seek(to time: Double) {
        guard file != nil else { return }
        let wasPlaying = isPlaying
        schedule(from: time)
        if wasPlaying { node.play() }
    }

    func skip(_ seconds: Double) { seek(to: currentTime + seconds) }

    func stop() {
        generation += 1
        timer?.invalidate()
        node.stop()
        file = nil
        url = nil
        isPlaying = false
        currentTime = 0
        duration = 0
    }

    private var position: Double {
        if let nt = node.lastRenderTime, let pt = node.playerTime(forNodeTime: nt), isPlaying {
            return min(duration, Double(startFrame + pt.sampleTime) / sampleRate)
        }
        return currentTime
    }

    private func schedule(from time: Double) {
        guard let f = file else { return }
        generation += 1
        let gen = generation
        node.stop()
        let t = min(max(0, time), duration)
        startFrame = AVAudioFramePosition(t * sampleRate)
        currentTime = t
        heardFloor = t
        let frames = f.length - startFrame
        guard frames > 0 else { return }
        node.scheduleSegment(f, startingFrame: startFrame, frameCount: AVAudioFrameCount(frames), at: nil,
                             completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.generation == gen else { return }  // stale (seek/stop)
                self.isPlaying = false
                self.timer?.invalidate()
                self.currentTime = self.duration
            }
        }
    }

    private func tick() {
        if !isScrubbing { currentTime = position }
    }

    private func measureOutputDelay() {
        let reading = OutputDelay.measure(engine: engine, player: node, pipeline: stretch)
        if reading.seconds != outputDelay { outputDelay = reading.seconds }
        if reading.isBluetooth != outputIsBluetooth { outputIsBluetooth = reading.isBluetooth }
    }

    /// The sound output changed (headphones in or out, Bluetooth connected, sample rate changed).
    /// The engine stops itself and drops what was scheduled, so pick up from the same spot and
    /// re-measure the delay for the new output.
    private func outputChanged() {
        guard file != nil else { measureOutputDelay(); return }
        let wasPlaying = isPlaying
        let at = currentTime
        schedule(from: at)
        if wasPlaying {
            if !engine.isRunning { try? engine.start() }
            if engine.isRunning {
                node.play()
            } else {  // no usable output right now: show it as paused at the same spot
                isPlaying = false
                timer?.invalidate()
            }
        }
        measureOutputDelay()
    }
}

/// Transport for the loaded take: play/pause, ±10 s, a scrubbable waveform and the speed.
/// Space plays or pauses unless a text field is being edited.
struct NowPlayingBar: View {
    let player: Player
    private let store = TakeMetaStore.shared

    /// A text field is being edited: Space belongs to it.
    static var typingInTextField: Bool { NSApp.keyWindow?.firstResponder is NSText }

    var body: some View {
        let peaks = player.url.flatMap { store.meta(for: $0)?.peaks } ?? []
        VStack(alignment: .leading, spacing: 4) {
            if let url = player.url {
                Text(url.deletingPathExtension().lastPathComponent)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            HStack(spacing: 10) {
                Button { player.skip(-10) } label: { Image(systemName: "gobackward.10") }
                    .buttonStyle(.borderless).help("Back 10 seconds")
                Button { toggle() } label: {
                    Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 30))
                        .foregroundStyle(Theme.accent)
                }
                .buttonStyle(.borderless).help(player.isPlaying ? "Pause (Space)" : "Play (Space)")
                Button { player.skip(10) } label: { Image(systemName: "goforward.10") }
                    .buttonStyle(.borderless).help("Forward 10 seconds")
                Text(clockString(player.currentTime)).monospacedDigit().font(.caption).frame(width: 40, alignment: .trailing)
                GeometryReader { geo in
                    WaveformView(peaks: peaks, progress: player.duration > 0 ? player.heardTime / player.duration : 0)
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0)
                            .onChanged { g in
                                player.isScrubbing = true
                                player.currentTime = fraction(g.location.x, geo.size.width) * player.duration
                            }
                            .onEnded { g in
                                player.currentTime = fraction(g.location.x, geo.size.width) * player.duration
                                player.isScrubbing = false
                                player.seek(to: player.currentTime)
                            })
                }
                .frame(height: 36)
                .help("Click or drag to jump to a spot")
                Text(clockString(player.duration)).monospacedDigit().font(.caption).foregroundStyle(.secondary).frame(width: 40, alignment: .leading)
                Menu {
                    ForEach(Player.speeds, id: \.self) { r in
                        Button { player.rate = r } label: {
                            if r == player.rate { Label(Self.speed(r), systemImage: "checkmark") } else { Text(Self.speed(r)) }
                        }
                    }
                } label: {
                    Text(Self.speed(player.rate)).monospacedDigit().font(.caption)
                }
                .menuStyle(.borderlessButton).fixedSize().help("Playback speed (pitch stays the same)")
                Button("") { if !Self.typingInTextField { toggle() } }
                    .keyboardShortcut(.space, modifiers: []).frame(width: 0).opacity(0).accessibilityHidden(true)
            }
        }
        .card(padding: 10)
        .task(id: player.url) { if let u = player.url { await store.load(u) } }
    }

    private func toggle() { player.isPlaying ? player.pause() : player.resume() }

    private func fraction(_ x: CGFloat, _ width: CGFloat) -> Double {
        guard width > 0 else { return 0 }
        return Double(min(max(0, x / width), 1))
    }

    static func speed(_ r: Float) -> String {
        r == r.rounded() ? "\(Int(r))×" : String(format: "%g×", r)
    }

    static func time(_ s: Double) -> String {
        let t = Int(max(0, s).rounded(.down))
        return String(format: "%d:%02d", t / 60, t % 60)
    }
}

extension URL: @retroactive Identifiable {
    public var id: String { absoluteString }
}
