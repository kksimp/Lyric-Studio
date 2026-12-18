import SwiftUI

struct ContentView: View {
    @Environment(Library.self) private var library
    enum Area: String, CaseIterable { case songs = "Songs", voice = "My voice", profiles = "Sound profiles" }
    @State private var area: Area = .songs
    @State private var showQueue = false
    @State private var showDisk = false
    @State private var query = ""

    private func matches(_ song: Song) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces)
        if q.isEmpty { return true }
        return song.file.title.localizedCaseInsensitiveContains(q) || song.file.text.localizedCaseInsensitiveContains(q)
    }

    @ViewBuilder private func group(_ title: String, _ status: LyricFile.Status) -> some View {
        let all = library.songs(with: status).filter(matches)
        if !all.isEmpty || query.isEmpty {
            Section("\(title) · \(all.count)") {
                ForEach(all) { SongRow(song: $0) }
            }
        }
    }

    var body: some View {
        @Bindable var library = library
        NavigationSplitView {
            List(selection: $library.selection) {
                group("In progress", .inProgress)
                group("Released", .released)
            }
            .safeAreaInset(edge: .top) {
                Picker("", selection: $area) {
                    ForEach(Area.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, 10).padding(.top, 6)
                .help("Songs, your voice, and your sound: each works on its own")
            }
            .searchable(text: $query, placement: .sidebar, prompt: "Search titles and lyrics")
            .navigationSplitViewColumnWidth(min: 220, ideal: 260)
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
                    Button { area = .voice } label: { Label("My voice", systemImage: "waveform.badge.mic") }
                        .help("Voice copier: record yourself talking so takes can be sung in your voice")
                }
                ToolbarItem {
                    Button { showDisk = true } label: { Label("Disk and models", systemImage: "internaldrive") }
                        .help("See what's taking space: AI models, each song's files, tools")
                }
            }
            .overlay {
                if library.songs.isEmpty {
                    Text("No songs yet").font(.callout).foregroundStyle(.secondary)
                } else if !query.isEmpty && !library.songs.contains(where: matches) {
                    ContentUnavailableView.search(text: query)
                }
            }
        } detail: {
            switch area {
            case .voice:
                ScrollView {
                    VoiceView(song: library.selectedSong, embedded: true)
                        .frame(maxWidth: .infinity)
                }
            case .profiles:
                ProfilesView()
            case .songs:
                songDetail
            }
        }
        .onChange(of: library.selection) { _, s in if s != nil, area == .profiles { area = .songs } }
        .tint(Theme.accent)
        .alert("Something went wrong",
               isPresented: Binding(get: { library.lastError != nil }, set: { if !$0 { library.lastError = nil } })) {
            Button("OK") { library.lastError = nil }
        } message: {
            Text(library.lastError ?? "")
        }
    }

    @ViewBuilder private var songDetail: some View {
            if let song = library.selectedSong {
                SongView(song: song).id(song.id)
            } else if library.songs.isEmpty {
                EmptyHero(title: "Write your first song", hint: "Start with the words. Lyric Studio turns them into a beat, then lets you polish it.",
                          buttonTitle: "New Song") { library.newSong() }
            } else {
                EmptyHero(title: "Pick a song", hint: "Choose one from the list, or start a fresh one.",
                          buttonTitle: "New Song") { library.newSong() }
            }
    }
}

/// Your sound, outside any one song. Today: what the taste index has learned from your takes.
/// Named sound profiles (music-plan/05) come next.
struct ProfilesView: View {
    private let taste = TasteStore.shared

    var body: some View {
        let p = taste.profile
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Sound profiles").font(.title2.weight(.semibold))
                Text("Your sound, shared by every song. Named profiles (like “Kaleb's rap mix”) are next; for now this is what Lyric Studio has learned from your thumbs up and down, the takes you edit and release, and the ones you delete.")
                    .foregroundStyle(.secondary)
                GroupBox("What you keep going back to") {
                    words(p.liked, empty: "Nothing yet. Give takes a thumbs up on the Beat step.")
                }
                GroupBox("What you skip") {
                    words(p.disliked, empty: "Nothing yet.")
                }
                GroupBox("Tempo") {
                    Text(p.bpm.map { "You tend to keep songs around \($0) BPM." } ?? "Not enough takes yet.")
                        .frame(maxWidth: .infinity, alignment: .leading).padding(4)
                }
                Text("Learned from \(p.takes) take\(p.takes == 1 ? "" : "s").").font(.caption).foregroundStyle(.secondary)
            }
            .padding(24)
            .frame(maxWidth: 680, alignment: .leading)
        }
    }

    @ViewBuilder private func words(_ w: [String], empty: String) -> some View {
        if w.isEmpty {
            Text(empty).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(4)
        } else {
            FlowLayout(spacing: 6) {
                ForEach(w, id: \.self) { Text($0).padding(.horizontal, 8).padding(.vertical, 3).background(.quaternary, in: Capsule()) }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(4)
        }
    }
}

private func plural(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }

/// "80 lines · 7 sections · 2 takes"
private func summary(_ song: Song, takes: Int) -> String {
    let lines = song.file.lyricLines.count
    if lines == 0 && takes == 0 { return "No lyrics yet" }
    var parts = [lines == 0 ? "No lyrics yet" : plural(lines, "line")]
    if !song.file.sections.isEmpty { parts.append(plural(song.file.sections.count, "section")) }
    if takes > 0 { parts.append(plural(takes, "take")) }
    return parts.joined(separator: " · ")
}

private struct SongRow: View {
    @Environment(Library.self) private var library
    let song: Song

    var body: some View {
        let _ = library.infoRevision   // redraw when takes / cover are refreshed
        let info = library.info(for: song)
        HStack(spacing: 10) {
            CoverThumb(title: song.file.title, image: info.cover, size: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(song.file.title.trimmingCharacters(in: .whitespaces).isEmpty ? "Untitled" : song.file.title).lineLimit(1)
                Text(summary(song, takes: info.takes) + (library.isExternal(song) ? " · outside library" : ""))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .help(song.url.path)
            }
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
    // `--args -startStep edit -editTake /path/take.mp3` opens that take on the Edit step (for testing).
    @State private var editTake: URL? = UserDefaults.standard.string(forKey: "editTake").map { URL(fileURLWithPath: $0) }
    @State private var showHistory = false

    var body: some View {
        let _ = library.infoRevision
        let info = library.info(for: song)
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    TextField("Song title", text: $song.file.title)
                        .textFieldStyle(.plain)
                        .font(.title.weight(.semibold))
                        .help("Rename the song (the file keeps its name)")
                    TimelineView(.everyMinute) { _ in
                        Text(subtitle(info)).font(.callout).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button { showHistory = true } label: { Label("History", systemImage: "clock.arrow.circlepath") }
                    .buttonStyle(.borderless)
                    .help("Earlier versions of this song, with Restore")
                StepIndicator(step: step, lyricsDone: hasLyrics, beatDone: info.takes > 0,
                              canBeat: hasLyrics || step != .lyrics, canEdit: info.newestTake != nil || step == .edit) { go($0) }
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
        .onChange(of: step) { _, _ in library.refreshInfo(for: song) }
        .onChange(of: Navigation.shared.nonce) { _, _ in
            if let s = Step(rawValue: Navigation.shared.requested) { go(s) }
        }
        .onAppear { library.refreshInfo(for: song) }
        .onDisappear { saveTask?.cancel(); library.save(song) }
    }

    private var hasLyrics: Bool { !song.file.lyricLines.isEmpty }

    private func subtitle(_ info: SongInfo) -> String {
        let lines = song.file.lyricLines.count
        var parts = [plural(song.file.sections.count, "section"), plural(lines, "line"), plural(info.takes, "take")]
        if let d = info.modified {
            let f = RelativeDateTimeFormatter()
            f.unitsStyle = .full
            parts.append("last saved " + f.localizedString(for: d, relativeTo: Date()))
        }
        return parts.joined(separator: " · ")
    }

    /// Move to a step if it makes sense right now (beat needs lyrics, edit needs a take).
    private func go(_ target: Step) {
        switch target {
        case .lyrics: step = .lyrics
        case .beat: if hasLyrics { step = .beat }
        case .edit:
            if step == .edit { return }
            let newest = library.info(for: song).newestTake
            if let newest { editTake = newest; step = .edit }
        }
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
    let lyricsDone: Bool
    let beatDone: Bool
    let canBeat: Bool
    let canEdit: Bool
    var go: (SongView.Step) -> Void

    var body: some View {
        HStack(spacing: 2) {
            segment(.lyrics, "Lyrics", 1, done: lyricsDone, enabled: true, help: "Back to the lyrics (⌘1)")
            segment(.beat, "Beat", 2, done: beatDone, enabled: canBeat,
                    help: canBeat ? "Go to the beat step (⌘2)" : "Add some lyrics first")
            segment(.edit, "Edit", 3, done: false, enabled: canEdit,
                    help: canEdit ? "Edit the newest take (⌘3)" : "Make a take on the beat step first")
        }
        .padding(3)
        .background(.quaternary.opacity(0.5), in: Capsule())
    }

    private func segment(_ s: SongView.Step, _ name: String, _ n: Int, done: Bool, enabled: Bool, help: String) -> some View {
        let active = step == s
        return Button { go(s) } label: {
            HStack(spacing: 5) {
                if done && !active { Image(systemName: "checkmark").font(.caption.weight(.bold)) }
                else { Text("\(n)").font(.caption.weight(.bold)) }
                Text(name)
            }
            .font(.callout.weight(active ? .semibold : .regular))
            .foregroundStyle(active ? Color.black.opacity(0.85) : (done ? Color.primary : Color.secondary))
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background(active ? Theme.accent : .clear, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled || active ? 1 : 0.45)
        .help(help)
    }
}
