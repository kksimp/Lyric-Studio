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

    static let defaultStyle = "bass-heavy rock pop rap blend, punchy 808s, distorted guitar, energetic"

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Style").font(.headline)
                Text("Describe the sound in your own words: genre, instruments, mood, tempo.")
                    .font(.callout).foregroundStyle(.secondary)
                TextEditor(text: $song.file.style)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .frame(height: 70)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary))
            }

            HStack(spacing: 12) {
                ForEach(RenderMode.allCases) { mode in
                    Button { start(mode) } label: {
                        VStack(spacing: 2) {
                            Text(mode.title).font(.headline)
                            Text(mode.detail).font(.caption)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(mode == .final ? .accentColor : .gray)
                    .disabled(job?.isRunning == true || !Engine.isInstalled)
                }
            }
            if !Engine.isInstalled {
                Label("The music engine isn't set up at \(Engine.folder.path). See engine/README.md, or change the folder in Settings.",
                      systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange)
            }

            if let job { JobView(job: job) }

            Divider()
            Text("Takes").font(.headline)
            if renders.isEmpty {
                Text("Nothing yet. Start with a Draft to hear how it's shaping up.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                List(renders, id: \.self) { url in
                    RenderRow(url: url, player: player, addSound: { soundTake = url }, editWords: { player.stop(); onEdit(url) })
                        .contextMenu {
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                            Divider()
                            Button("Move Take to Trash", role: .destructive) { trash(url) }
                        }
                }
                .listStyle(.inset)
                if player.url != nil {
                    NowPlayingBar(player: player).padding(.top, 14)
                }
            }
            Spacer(minLength: 0)
            HStack {
                Button(action: onBack) { Label("Back to lyrics", systemImage: "arrow.left") }
                Spacer()
                if !song.file.sections.isEmpty {
                    Text(song.file.sections.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Button { player.stop(); onEdit(player.url ?? renders.first) } label: {
                    Label("Next: edit mix", systemImage: "arrow.right")
                }
                .disabled(renders.isEmpty)
            }
        }
        .padding(20)
        .onAppear {
            if song.file.style.isEmpty { song.file.style = Self.defaultStyle }
            loadRenders()
            // `--args -openSoundEditor YES` opens the editor on the newest take (for testing).
            if UserDefaults.standard.bool(forKey: "openSoundEditor") { soundTake = renders.first }
            // `--args -loadTakeAt 76` loads the newest take paused at 1:16 (for testing; silent).
            let t = UserDefaults.standard.double(forKey: "loadTakeAt")
            if t > 0, let first = renders.first { player.play(first, from: t); player.pause() }
        }
        .onDisappear { player.stop() }
        .sheet(item: $soundTake) { url in
            SoundEditorView(take: url, outFolder: library.rendersFolder(for: song), style: song.file.style,
                            onSaved: { _ in loadRenders() },
                            startAt: player.url == url ? player.currentTime : nil)
        }
    }

    private func start(_ mode: RenderMode) {
        library.save(song)  // the engine reads the .lyric file from disk
        let j = RenderJob(mode: mode)
        job = j
        j.start(song: song.url, style: song.file.style, out: library.rendersFolder(for: song)) { _ in
            loadRenders()
        }
    }

    /// A take is several files (audio, plan, words, layers, log); trash them together.
    private func trash(_ url: URL) {
        if player.url == url { player.stop() }
        let base = url.deletingPathExtension().lastPathComponent
        let dir = url.deletingLastPathComponent()
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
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
    }
}

private struct JobView: View {
    let job: RenderJob
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("\(job.mode.title) render").font(.subheadline.weight(.semibold))
                if let p = job.planSummary { Text(p).font(.caption).foregroundStyle(.secondary) }
                Spacer()
                if job.isRunning {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        Text(elapsed).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Button("Cancel") { job.cancel() }.controlSize(.small)
                }
            }
            if let error = job.error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red).font(.callout)
            } else {
                ProgressView(value: job.overall)
                Text(job.message).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
    }

    private var elapsed: String {
        let s = Int(Date().timeIntervalSince(job.started))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

private struct RenderRow: View {
    let url: URL
    let player: Player
    var addSound: () -> Void
    var editWords: () -> Void

    var body: some View {
        HStack {
            Button { player.toggle(url) } label: {
                Image(systemName: player.playing == url ? "pause.circle.fill" : "play.circle.fill").font(.title2)
                    .foregroundStyle(player.url == url ? Color.accentColor : Color.primary)
            }
            .buttonStyle(.borderless)
            Text(url.deletingPathExtension().lastPathComponent)
            Spacer()
            Button("Edit mix…", action: editWords).controlSize(.small)
                .help("Word timeline and layers: stretch words, add and switch sounds, bake")
            Button("Add sound…", action: addSound).controlSize(.small)
                .help("Drop in a bass drop, impact or riser, tune it, then let the AI blend it")
            Menu("Export") {
                Button("As is…") { export() }
                Button("For streaming (−14 LUFS, MP3 320)…") { exportForStreaming() }
            }
            .controlSize(.small).fixedSize()
            Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: { Image(systemName: "folder") }
                .buttonStyle(.borderless).help("Show in Finder")
        }
    }

    /// Loudness-matched for Spotify / Apple Music / YouTube (-14 LUFS, true peak -1 dB).
    private func exportForStreaming() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = url.deletingPathExtension().lastPathComponent + " (streaming).mp3"
        panel.allowedContentTypes = [.mp3]
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        Task { @MainActor in
            do {
                let r = try await Engine.quick(["master", url.path, "--out", dest.path])
                if let after = r["lufs_after"] as? Double {
                    let a = NSAlert()
                    a.messageText = "Exported for streaming"
                    a.informativeText = String(format: "Loudness %.1f LUFS (target −14). Saved to %@.", after, dest.lastPathComponent)
                    a.runModal()
                }
            } catch {
                let a = NSAlert(); a.messageText = "Export failed"; a.informativeText = error.localizedDescription; a.runModal()
            }
        }
    }

    private func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = url.lastPathComponent
        panel.allowedContentTypes = [url.pathExtension == "mp3" ? .mp3 : .wav]
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        try? FileManager.default.removeItem(at: dest)
        try? FileManager.default.copyItem(at: url, to: dest)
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

    /// The loaded take (stays set while paused).
    private(set) var url: URL?
    private(set) var isPlaying = false
    private(set) var duration: Double = 0
    var currentTime: Double = 0
    /// While dragging the scrubber, the timer leaves currentTime alone.
    var isScrubbing = false
    var rate: Float = 1 { didSet { stretch.rate = rate } }

    /// The take that is audibly playing right now (nil when paused or stopped).
    var playing: URL? { isPlaying ? url : nil }

    init() {
        engine.attach(node)
        engine.attach(stretch)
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
}

/// Transport for the loaded take: play/pause, ±10 s, and a scrubber you can drag.
struct NowPlayingBar: View {
    let player: Player

    var body: some View {
        @Bindable var player = player
        HStack(spacing: 10) {
            Button { player.skip(-10) } label: { Image(systemName: "gobackward.10") }
                .buttonStyle(.borderless).help("Back 10 seconds")
            Button { player.isPlaying ? player.pause() : player.resume() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").frame(width: 18)
            }
            .buttonStyle(.borderless).help(player.isPlaying ? "Pause" : "Play")
            Button { player.skip(10) } label: { Image(systemName: "goforward.10") }
                .buttonStyle(.borderless).help("Forward 10 seconds")
            Text(Self.time(player.currentTime)).monospacedDigit().font(.caption).frame(width: 42, alignment: .trailing)
            Slider(value: $player.currentTime, in: 0...max(player.duration, 0.1)) { editing in
                player.isScrubbing = editing
                if !editing { player.seek(to: player.currentTime) }
            }
            Text(Self.time(player.duration)).monospacedDigit().font(.caption).foregroundStyle(.secondary).frame(width: 42, alignment: .leading)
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
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        .overlay(alignment: .topLeading) {
            if let url = player.url {
                Text(url.deletingPathExtension().lastPathComponent)
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    .padding(.horizontal, 12).offset(y: -14)
            }
        }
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
