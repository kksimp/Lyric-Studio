import AVFoundation
import SwiftUI

/// Step 2: describe the sound, then render a Draft (turbo + 0.6B planner) or a Final
/// (SFT + 4B planner). Shows progress, plays results, exports them.
struct BeatView: View {
    @Environment(Library.self) private var library
    @Bindable var song: Song
    var onBack: () -> Void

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
                    RenderRow(url: url, player: player) { soundTake = url }
                }
                .listStyle(.inset)
            }
            Spacer(minLength: 0)
            HStack {
                Button(action: onBack) { Label("Back to lyrics", systemImage: "arrow.left") }
                Spacer()
                if !song.file.sections.isEmpty {
                    Text(song.file.sections.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .padding(20)
        .onAppear {
            if song.file.style.isEmpty { song.file.style = Self.defaultStyle }
            loadRenders()
            // `--args -openSoundEditor YES` opens the editor on the newest take (for testing).
            if UserDefaults.standard.bool(forKey: "openSoundEditor") { soundTake = renders.first }
        }
        .onDisappear { player.stop() }
        .sheet(item: $soundTake) { url in
            SoundEditorView(take: url, outFolder: library.rendersFolder(for: song), style: song.file.style) { _ in
                loadRenders()
            }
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

    private func loadRenders() {
        let dir = library.rendersFolder(for: song)
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.creationDateKey])) ?? []
        // Prefer the mp3 of each take; fall back to the wav.
        let audio = files.filter { ["mp3", "wav"].contains($0.pathExtension) }
        let byName = Dictionary(grouping: audio) { $0.deletingPathExtension().lastPathComponent }
        renders = byName.values.compactMap { group in group.first { $0.pathExtension == "mp3" } ?? group.first }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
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

    var body: some View {
        HStack {
            Button { player.toggle(url) } label: {
                Image(systemName: player.playing == url ? "pause.circle.fill" : "play.circle.fill").font(.title2)
            }
            .buttonStyle(.borderless)
            Text(url.deletingPathExtension().lastPathComponent)
            Spacer()
            Button("Add sound…", action: addSound).controlSize(.small)
                .help("Drop in a bass drop, impact or riser, tune it, then let the AI blend it")
            Button("Export…") { export() }.controlSize(.small)
            Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: { Image(systemName: "folder") }
                .buttonStyle(.borderless).help("Show in Finder")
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

@Observable
final class Player {
    private var audio: AVAudioPlayer?
    var playing: URL?

    func toggle(_ url: URL) {
        if playing == url { stop(); return }
        play(url)
    }

    func play(_ url: URL) {
        stop()
        audio = try? AVAudioPlayer(contentsOf: url)
        audio?.play()
        playing = audio == nil ? nil : url
    }

    func stop() {
        audio?.stop()
        audio = nil
        playing = nil
    }
}

extension URL: @retroactive Identifiable {
    public var id: String { absoluteString }
}
