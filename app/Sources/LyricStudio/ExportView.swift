import AppKit
import SwiftUI

/// Getting a take out of the app. The release folder comes first ("Artist - Title", you pick where);
/// then everything made here lands in it: the streaming-ready WAV for Spotify / Apple Music, the
/// Amuse files (master, instrumental, cover, lyrics, checklist), AI album art and TikTok hook videos.
/// Lyrics are never censored. All of it runs in `engine/release.py` and `tiktok.py`.
struct ExportView: View {
    let take: URL
    let song: Song
    let folder: URL          // the song's Renders folder (remembers this song's release info)
    @Environment(\.dismiss) private var dismiss

    // quick export
    @AppStorage("export.streaming") private var streaming = true
    @AppStorage("export.bits") private var bits = 16
    @AppStorage("export.mp3") private var mp3 = false
    @State private var version = "main"

    // release info (artist/writers are remembered for every song; the rest per song)
    @AppStorage("release.artist") private var artist = ""
    @AppStorage("release.writers") private var writers = ""
    @AppStorage("release.producer") private var producer = ""
    @AppStorage("release.genre") private var genre = "Hip-Hop/Rap"
    @State private var title = ""
    @State private var withInstrumental = true

    // art
    @State private var prompt = ""
    @State private var letter = true
    @State private var coverVersion = 0

    // tiktok
    @AppStorage("tiktok.count") private var hookCount = 3
    @State private var hookText = ""
    @State private var newBackground = false

    @State private var job: RenderJob?
    @State private var jobTitle = ""
    @State private var checks: [[String: Any]] = []
    @State private var outFolder: URL?
    @State private var note: String?
    /// Where this song's release lives; everything below is saved into it.
    @State private var release: URL?
    @State private var asked = false

    private var ready: Bool { release != nil && job?.isRunning != true }
    private var out: URL { release ?? folder }
    private var cover: URL { out.appendingPathComponent("Cover.jpg") }
    private var plainCover: URL { out.appendingPathComponent("Cover (no text).jpg") }
    private var hasCover: Bool { release != nil && FileManager.default.fileExists(atPath: cover.path) }
    private var name: String { take.deletingPathExtension().lastPathComponent }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Export & release").font(.title2.weight(.semibold))
                Text(name).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding([.horizontal, .top], 20).padding(.bottom, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    folderSection
                    Divider()
                    quickExport
                    Divider()
                    releaseSection
                    Divider()
                    tiktokSection
                }
                .padding(20)
            }
            if let job {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(jobTitle).font(.subheadline.weight(.semibold))
                        Spacer()
                        if job.isRunning { Button("Cancel") { job.cancel() }.controlSize(.small) }
                        if let outFolder, !job.isRunning, job.error == nil {
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([outFolder]) }
                                .controlSize(.small)
                        }
                    }
                    if let e = job.error {
                        Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.red).font(.callout)
                    } else {
                        ProgressView(value: job.overall)
                        Text(job.message).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(12)
                .background(.quaternary.opacity(0.4))
            }
        }
        .frame(width: 640, height: 720)
        .onAppear {
            title = song.file.title
            loadMeta()
            // first time for this song: make the release folder before anything else
            if release == nil, !asked, !artist.isEmpty {
                asked = true
                DispatchQueue.main.async { chooseReleaseFolder() }
            }
        }
        .onDisappear { saveMeta() }
    }

    // MARK: - release folder (first)

    private var folderSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("1 · Release folder").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                GridRow { Text("Artist"); TextField("Artist name, exactly as on Spotify", text: $artist) }
                GridRow { Text("Title"); TextField("Song title", text: $title) }
            }
            if let release {
                HStack {
                    Image(systemName: "folder.fill").foregroundStyle(.secondary)
                    Text(release.path).font(.caption).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([release]) }.controlSize(.small)
                    Button("Change…") { chooseReleaseFolder() }.controlSize(.small)
                }
                Text("Everything below saves straight into this folder.").font(.caption).foregroundStyle(.secondary)
            } else {
                HStack {
                    Text("Make the folder first: the WAVs, album art and TikToks all go in it.")
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("Make release folder…") { chooseReleaseFolder() }
                        .buttonStyle(.borderedProminent)
                        .disabled(title.isEmpty)
                }
            }
        }
    }

    private static func safe(_ s: String) -> String {
        s.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-").trimmingCharacters(in: .whitespaces)
    }

    /// Ask where the release goes, make "Artist - Title" there, and move over anything made earlier.
    private func chooseReleaseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.prompt = "Make it here"
        p.message = "Where should the release folder for “\(title)” go?"
        let releases = folder.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Releases")
        try? FileManager.default.createDirectory(at: releases, withIntermediateDirectories: true)
        p.directoryURL = release?.deletingLastPathComponent() ?? releases
        guard p.runModal() == .OK, let parent = p.url else { return }
        let fm = FileManager.default
        let dest = parent.appendingPathComponent(Self.safe((artist.isEmpty ? "" : artist + " - ") + title), isDirectory: true)
        try? fm.createDirectory(at: dest, withIntermediateDirectories: true)
        // bring along what the old folder (or the song's renders folder) already has
        let old = release ?? folder
        if old != dest {
            for f in ["Cover.jpg", "Cover (no text).jpg", "TikTok", "Old covers"] {
                let src = old.appendingPathComponent(f)
                if fm.fileExists(atPath: src.path), !fm.fileExists(atPath: dest.appendingPathComponent(f).path) {
                    try? fm.moveItem(at: src, to: dest.appendingPathComponent(f))
                }
            }
        }
        release = dest
        saveMeta()
    }

    // MARK: - quick export

    private var quickExport: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("2 · Song file").font(.headline)
            HStack(alignment: .center) {
                Toggle(isOn: $streaming) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Ready for Spotify / Apple Music")
                        Text("44.1 kHz WAV, loudness −14 LUFS, true peak −1 dB: what the stores and Amuse want.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)
                Spacer()
                Button("Save to folder") { quick() }.buttonStyle(.borderedProminent).disabled(!ready)
            }
            HStack(spacing: 16) {
                Picker("Version", selection: $version) {
                    Text("Main").tag("main")
                    Text("Instrumental").tag("instrumental")
                }
                .fixedSize()
                .help("Instrumental: the beat without the vocal.")
                if streaming {
                    Picker("Quality", selection: $bits) {
                        Text("16-bit (standard)").tag(16)
                        Text("24-bit (Hi-Res)").tag(24)
                    }
                    .fixedSize()
                    .help("24-bit counts as Hi-Res: Amuse only delivers it on paid plans. 16-bit works everywhere.")
                    Toggle("MP3 for sharing", isOn: $mp3).fixedSize().help("320 kbps MP3 (not for stores)")
                }
                Spacer()
            }
        }
    }

    private func quick() {
        guard let release else { return }
        let ext = streaming ? (mp3 ? "mp3" : "wav") : take.pathExtension
        let suffix = version == "instrumental" ? " (Instrumental)" : ""
        let dest = release.appendingPathComponent(Self.safe(title.isEmpty ? name : title) + suffix + "." + ext)
        if !streaming && version == "main" {
            try? FileManager.default.removeItem(at: dest)
            do { try FileManager.default.copyItem(at: take, to: dest); jobTitle = "Saved \(dest.lastPathComponent)" }
            catch { note = error.localizedDescription }
            return
        }
        let args = ["release", "export", take.path, "--out", dest.path, "--bits", "\(bits)", "--version", version]
        run("Saving \(dest.lastPathComponent)", args, heavy: false, out: dest) { r in
            if let l = r["lufs"] as? Double, let tp = r["true_peak"] as? Double {
                jobTitle = String(format: "Saved \(dest.lastPathComponent): %.1f LUFS, true peak %.1f dB", l, tp)
            }
        }
    }

    // MARK: - release folder

    private var releaseSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("3 · Amuse files").font(.headline)
            Text("Everything Amuse asks for: the mastered WAV, cover art, lyrics, the credits to copy in, and a checklist.")
                .font(.caption).foregroundStyle(.secondary)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                GridRow { Text("Genre"); TextField("e.g. Hip-Hop/Rap", text: $genre) }
                GridRow {
                    Text("Songwriters")
                    TextField("Legal first and last names, comma-separated (required by Amuse)", text: $writers)
                }
                GridRow { Text("Producer"); TextField("Producer name (an alias is fine)", text: $producer) }
            }
            HStack(alignment: .top, spacing: 14) {
                coverPreview
                VStack(alignment: .leading, spacing: 6) {
                    Text("Album art").font(.subheadline.weight(.semibold))
                    TextField("What should the cover show?", text: $prompt, axis: .vertical)
                        .lineLimit(2...4)
                    Toggle("Write the artist and title on it (spelled exactly)", isOn: $letter)
                    HStack {
                        Button(hasCover ? "Make new album art" : "Make album art") { makeArt() }
                            .disabled(!ready || prompt.isEmpty)
                            .help("Painted on this Mac with FLUX.2 klein (free for commercial use), about 3 minutes, then sharpened to 3000×3000")
                        Button("Choose image…") { chooseCover() }.disabled(!ready)
                    }
                    Text("Covers can't show URLs, @handles, logos, dates or real people. Check it before you upload.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                Toggle("Instrumental", isOn: $withInstrumental)
                Picker("", selection: $bits) {
                    Text("16-bit").tag(16)
                    Text("24-bit Hi-Res").tag(24)
                }
                .fixedSize()
                Spacer()
                Button("Fill in the Amuse files") { makeRelease() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!ready || title.isEmpty)
            }
            if !checks.isEmpty { checklist }
        }
        .task { await loadPrompt() }
    }

    private var coverPreview: some View {
        Group {
            if hasCover, let img = NSImage(contentsOf: cover) {
                Image(nsImage: img).resizable().aspectRatio(1, contentMode: .fit)
                    .id(coverVersion)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 6).fill(.quaternary)
                    Image(systemName: "photo").font(.largeTitle).foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: 150, height: 150)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .onTapGesture { if hasCover { NSWorkspace.shared.open(cover) } }
    }

    private var checklist: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(checks.enumerated()), id: \.offset) { _, c in
                let ok = c["ok"] as? Bool ?? false
                let todo = c["todo"] as? Bool ?? false
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: !ok ? "xmark.circle.fill" : todo ? "circle" : "checkmark.circle.fill")
                        .foregroundStyle(!ok ? Color.red : todo ? Color.orange : Color.green)
                    Text((c["name"] as? String ?? "") + ": ").bold() + Text(c["detail"] as? String ?? "")
                }
                .font(.caption)
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 6))
    }

    private func loadPrompt() async {
        guard prompt.isEmpty else { return }
        if let r = try? await Engine.quick(["release", "prompt", song.url.path]), let p = r["prompt"] as? String {
            prompt = p
        }
    }

    private func makeArt() {
        saveMeta()
        guard release != nil else { return }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("LyricStudio-cover-\(UUID().uuidString).jpg")
        var args = ["release", "art", "--prompt", prompt, "--out", tmp.path]
        if letter { args += ["--letter", artist, title.isEmpty ? song.file.title : title] }
        run("Album art", args, heavy: true, out: cover) { r in
            let fm = FileManager.default
            // keep the last cover (Cover 1.jpg, Cover 2.jpg…) so a new one never loses a good one
            if fm.fileExists(atPath: cover.path) {
                let olds = out.appendingPathComponent("Old covers", isDirectory: true)
                try? fm.createDirectory(at: olds, withIntermediateDirectories: true)
                var k = 1
                while fm.fileExists(atPath: olds.appendingPathComponent("Cover \(k).jpg").path) { k += 1 }
                try? fm.moveItem(at: cover, to: olds.appendingPathComponent("Cover \(k).jpg"))
            }
            try? fm.removeItem(at: plainCover)
            try? fm.moveItem(at: tmp, to: cover)
            if let plain = r["plain"] as? String { try? fm.moveItem(at: URL(fileURLWithPath: plain), to: plainCover) }
            else { try? fm.copyItem(at: cover, to: plainCover) }
            coverVersion += 1
            jobTitle = "Album art ready (3000×3000, seed \(r["seed"] as? Int ?? 0))"
        }
    }

    private func chooseCover() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.jpeg, .png]
        guard release != nil, p.runModal() == .OK, let src = p.url else { return }
        let fm = FileManager.default
        try? fm.removeItem(at: cover)
        try? fm.removeItem(at: plainCover)
        try? fm.copyItem(at: src, to: cover)
        try? fm.copyItem(at: src, to: plainCover)
        coverVersion += 1
    }

    private func makeRelease() {
        guard let dest = release else { return }
        saveMeta()
        let meta: [String: Any] = [
            "title": title, "artist": artist, "genre": genre, "producer": producer, "performer": artist,
            "songwriters": writers.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) },
        ]
        let metaURL = FileManager.default.temporaryDirectory.appendingPathComponent("LyricStudio-meta-\(UUID().uuidString).json")
        try? JSONSerialization.data(withJSONObject: meta).write(to: metaURL)
        var args = ["release", "release", take.path, "--meta", metaURL.path, "--out-dir", dest.path,
                    "--bits", "\(bits)", "--lyric", song.url.path]
        if hasCover { args += ["--cover", cover.path] }
        if withInstrumental { args.append("--instrumental") }
        checks = []
        run("Amuse files", args, heavy: false, out: dest) { r in
            checks = r["checks"] as? [[String: Any]] ?? []
            let left = checks.filter { !($0["ok"] as? Bool ?? false) || ($0["todo"] as? Bool ?? false) }.count
            jobTitle = "Amuse files ready" + (left > 0 ? " · \(left) things to check before uploading" : "")
            try? FileManager.default.removeItem(at: metaURL)
        }
    }

    // MARK: - TikTok

    private var tiktokSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("4 · TikTok hooks").font(.headline)
            Text("The catchiest parts of the song (choruses first) as 9:16 videos: the lyrics light up word by word over the album art. Saved with ready-to-post captions.")
                .font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 16) {
                Stepper("\(hookCount) video\(hookCount == 1 ? "" : "s")", value: $hookCount, in: 1...6).fixedSize()
                Toggle("New AI background", isOn: $newBackground)
                    .help(hasCover ? "Paint a fresh vertical picture instead of using the album art (about 3 min)" : "No album art yet: a picture will be painted")
            }
            HStack {
                TextField("Hook text for the first 3 seconds (optional), e.g. “wait for the O”", text: $hookText)
                Button("Make TikToks") { makeTikToks() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!ready)
            }
        }
    }

    private func makeTikToks() {
        saveMeta()
        guard let release else { return }
        let dest = release.appendingPathComponent("TikTok", isDirectory: true)
        var args = ["tiktok", take.path, "--out-dir", dest.path, "--count", "\(hookCount)", "--lyric", song.url.path,
                    "--artist", artist, "--title", title]
        if !hookText.isEmpty { args += ["--hook-text", hookText] }
        let needsArt = newBackground || !hasCover
        if needsArt {
            if !prompt.isEmpty { args += ["--prompt", prompt] }
        } else {
            args += ["--bg", FileManager.default.fileExists(atPath: plainCover.path) ? plainCover.path : cover.path]
        }
        run("TikTok hooks", args, heavy: needsArt, out: dest) { r in
            let n = (r["videos"] as? [String])?.count ?? 0
            jobTitle = "\(n) TikTok video\(n == 1 ? "" : "s") ready"
        }
    }

    // MARK: - running and remembering

    private func run(_ label: String, _ args: [String], heavy: Bool, out: URL, done: @escaping ([String: Any]) -> Void) {
        let j = RenderJob(mode: .final)
        j.heavy = heavy
        jobTitle = label
        outFolder = out
        job = j
        j.run(args: args) { j in
            if j.error == nil { done(j.result) }
        }
    }

    private var metaURL: URL { folder.appendingPathComponent("Release info.json") }

    private func loadMeta() {
        guard let d = try? Data(contentsOf: metaURL),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
        if let t = o["title"] as? String, !t.isEmpty { title = t }
        if let p = o["prompt"] as? String { prompt = p }
        if let h = o["hook_text"] as? String { hookText = h }
        if let f = o["folder"] as? String, FileManager.default.fileExists(atPath: f) { release = URL(fileURLWithPath: f) }
    }

    private func saveMeta() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var o: [String: Any] = ["title": title, "prompt": prompt, "hook_text": hookText]
        if let release { o["folder"] = release.path }
        try? JSONSerialization.data(withJSONObject: o, options: .prettyPrinted).write(to: metaURL)
    }
}
