import SwiftUI

struct ContentView: View {
    @Environment(Library.self) private var library
    @State private var showVoice = false
    @State private var showQueue = false
    @State private var showDisk = false

    var body: some View {
        @Bindable var library = library
        NavigationSplitView {
            List(selection: $library.selection) {
                Section("In progress") {
                    ForEach(library.songs(with: .inProgress)) { SongRow(song: $0) }
                }
                Section("Released") {
                    ForEach(library.songs(with: .released)) { SongRow(song: $0) }
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 240)
            .sheet(isPresented: $showVoice) { VoiceView(song: library.selectedSong) }
            .sheet(isPresented: $showQueue) { QueueView() }
            .sheet(isPresented: $showDisk) { DiskView() }
            .toolbar {
                ToolbarItem {
                    Button { library.newSong() } label: { Label("New Song", systemImage: "plus") }
                        .help("New song (⌘N)")
                }
                ToolbarItem {
                    Button { showQueue = true } label: {
                        Label(RenderQueue.shared.isRunning ? "Queue (rendering)" : "Queue",
                              systemImage: RenderQueue.shared.isRunning ? "list.bullet.rectangle.fill" : "list.bullet.rectangle")
                    }
                    .help("Render queue: renders lined up to run one after another (overnight is fine)")
                }
                ToolbarItem {
                    Button { showVoice = true } label: { Label("My voice", systemImage: "waveform.badge.mic") }
                        .help("Voice copier: record yourself talking so takes can be sung in your voice")
                }
                ToolbarItem {
                    Button { showDisk = true } label: { Label("Disk and models", systemImage: "internaldrive") }
                        .help("See what's taking space: AI models, each song's files, tools")
                }
            }
            .overlay {
                if library.songs.isEmpty {
                    ContentUnavailableView {
                        Label("No songs yet", systemImage: "music.note.list")
                    } actions: {
                        Button("New Song") { library.newSong() }
                    }
                }
            }
        } detail: {
            if let song = library.selectedSong {
                SongView(song: song).id(song.id)
            } else {
                ContentUnavailableView("Pick a song", systemImage: "music.mic",
                                       description: Text("Or make a new one with the + button."))
            }
        }
        .alert("Something went wrong",
               isPresented: Binding(get: { library.lastError != nil }, set: { if !$0 { library.lastError = nil } })) {
            Button("OK") { library.lastError = nil }
        } message: {
            Text(library.lastError ?? "")
        }
    }
}

private struct SongRow: View {
    @Environment(Library.self) private var library
    let song: Song

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(song.file.title.trimmingCharacters(in: .whitespaces).isEmpty ? "Untitled" : song.file.title).lineLimit(1)
            let lines = song.file.lyricLines.count
            Text((lines == 0 ? "No lyrics yet" : "\(lines) lines" + (song.file.sections.isEmpty ? "" : " · \(song.file.sections.count) sections"))
                 + (library.isExternal(song) ? " · outside library" : ""))
                .font(.caption).foregroundStyle(.secondary)
                .help(song.url.path)
        }
        .tag(song.id)
        .contextMenu {
            if song.file.status == .inProgress {
                Button("Mark as Released") { library.setStatus(.released, for: song) }
            } else {
                Button("Move Back to In Progress") { library.setStatus(.inProgress, for: song) }
            }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([song.url]) }
            Divider()
            if library.isExternal(song) {
                Button("Remove from List", role: .destructive) { library.moveToTrash(song) }
            } else {
                Button("Move to Trash", role: .destructive) { library.moveToTrash(song) }
            }
        }
    }
}

/// A song opens on the lyric builder; Next moves to the beat step.
struct SongView: View {
    enum Step: Int { case lyrics, beat, edit }

    @Environment(Library.self) private var library
    @Bindable var song: Song
    // `open -a "Lyric Studio" --args -startStep beat` opens songs on the beat step (for testing).
    @State private var step: Step = ["beat": .beat, "edit": .edit][UserDefaults.standard.string(forKey: "startStep") ?? ""] ?? .lyrics
    @State private var editTake: URL?
    @State private var showHistory = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                TextField("Song title", text: $song.file.title)
                    .textFieldStyle(.plain)
                    .font(.title2.weight(.semibold))
                    .help("Rename the song (the file keeps its name)")
                Spacer()
                Button { showHistory = true } label: { Label("History", systemImage: "clock.arrow.circlepath") }
                    .buttonStyle(.borderless)
                    .help("Earlier versions of this song, with Restore")
                StepIndicator(step: step, canSkip: !song.file.lyricLines.isEmpty) { step = $0 }
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
            Divider()
            switch step {
            case .lyrics:
                LyricBuilderView(song: song) { step = .beat }
            case .beat:
                BeatView(song: song, onBack: { step = .lyrics }, onEdit: { url in editTake = url; step = .edit })
            case .edit:
                EditView(song: song, take: $editTake) { step = .beat }
            }
        }
        .sheet(isPresented: $showHistory) { HistoryView(song: song) }
        .onChange(of: song.file) { _, _ in scheduleSave() }
        .onDisappear { saveTask?.cancel(); library.save(song) }
    }

    @State private var saveTask: Task<Void, Never>?
    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(800))
            if !Task.isCancelled { library.save(song) }
        }
    }
}

private struct StepIndicator: View {
    let step: SongView.Step
    /// Beat is reachable once there are lyrics. Edit needs a take, so it is reached from the beat step.
    let canSkip: Bool
    var go: (SongView.Step) -> Void
    var body: some View {
        HStack(spacing: 6) {
            Button { go(.lyrics) } label: { label("1  Lyrics", active: step == .lyrics) }
                .buttonStyle(.plain).help("Back to the lyrics")
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            Button { go(.beat) } label: { label("2  Beat", active: step == .beat) }
                .buttonStyle(.plain).disabled(!canSkip && step == .lyrics)
                .help(canSkip || step != .lyrics ? "Go to the beat step" : "Add some lyrics first")
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            label("3  Edit", active: step == .edit)
        }
    }
    private func label(_ s: String, active: Bool) -> some View {
        Text(s).font(.callout.weight(active ? .semibold : .regular))
            .foregroundStyle(active ? Color.primary : Color.secondary)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(active ? Color.accentColor.opacity(0.15) : .clear, in: Capsule())
    }
}
