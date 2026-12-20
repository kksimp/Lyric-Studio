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
    @State private var noteFailed = false
    /// Where this song's release lives; everything below is saved into it.
    @State private var release: URL?
    @State private var asked = false

    private var ready: Bool { release != nil && job?.isRunning != true }
    private var out: URL { release ?? folder }
    private var cover: URL { out.appendingPathComponent("Cover.jpg") }
    private var plainCover: URL { out.appendingPathComponent("Cover (no text).jpg") }
    private var hasCover: Bool { release != nil && FileManager.default.fileExists(atPath: cover.path) }
    private var name: String { take.deletingPathExtension().lastPathComponent }
    private var cleanTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var notReadyHelp: String {
        release == nil ? "Make the release folder first (step 1)." : job?.isRunning == true ? "Wait for the current job to finish, or cancel it." : ""
    }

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
                    folderSection.frame(maxWidth: .infinity, alignment: .leading).card()
                    quickExport.frame(maxWidth: .infinity, alignment: .leading).card()
                    releaseSection.frame(maxWidth: .infinity, alignment: .leading).card()
                    tiktokSection.frame(maxWidth: .infinity, alignment: .leading).card()
                }
                .padding(20)
            }
            if let note, job?.isRunning != true {
                Label(note, systemImage: noteFailed ? "exclamationmark.triangle" : "checkmark.circle")
                    .foregroundStyle(noteFailed ? Color.red : Color.green).font(.callout)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(.quaternary.opacity(0.4))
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
        .tint(Theme.accent)
        .frame(width: 640, height: 720)
        .onAppear {
            title = song.file.title
            if bits != 16 && bits != 24 { bits = 16 }
            hookCount = min(max(hookCount, 1), 6)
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
            SectionTitle(title: "1 · Release folder")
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
                        .buttonStyle(.filled)
                        .disabled(cleanTitle.isEmpty)
                        .help(cleanTitle.isEmpty ? "Type a song title first." : "Pick where the “Artist - Title” folder should go")
                }
            }
        }
    }

    private static func safe(_ s: String) -> String { ExportNaming.safe(s) }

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
        let dest = parent.appendingPathComponent(Self.safe((artist.isEmpty ? "" : artist + " - ") + cleanTitle), isDirectory: true)
        do { try fm.createDirectory(at: dest, withIntermediateDirectories: true) }
        catch {
            show("Couldn't make the folder “\(dest.lastPathComponent)”: \(error.localizedDescription)", failed: true)
            return
        }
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
        show("Release folder ready: \(dest.lastPathComponent)", failed: false)
    }

    private func show(_ text: String, failed: Bool) {
        note = text
        noteFailed = failed
    }

    /// Ask before replacing a file that is already there.
    private func confirmReplace(_ url: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return true }
        let a = NSAlert()
        a.messageText = "Replace “\(url.lastPathComponent)”?"
        a.informativeText = "A file with this name is already in the release folder. The old one will be replaced."
        a.addButton(withTitle: "Replace")
        a.addButton(withTitle: "Cancel")
        return a.runModal() == .alertFirstButtonReturn
    }

    /// Move the current cover into "Old covers" so replacing it never loses a good one.
    private func archiveCover() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: cover.path) else { return }
        let olds = out.appendingPathComponent("Old covers", isDirectory: true)
        try? fm.createDirectory(at: olds, withIntermediateDirectories: true)
        var k = 1
        while fm.fileExists(atPath: olds.appendingPathComponent("Cover \(k).jpg").path) { k += 1 }
        try? fm.moveItem(at: cover, to: olds.appendingPathComponent("Cover \(k).jpg"))
    }

    // MARK: - quick export

    private var quickExport: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(title: "2 · Song file")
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
                Button("Save to folder") { quick() }.buttonStyle(.filled).disabled(!ready)
                    .help(ready ? "Save this take into the release folder" : notReadyHelp)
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
        let dest = release.appendingPathComponent(Self.safe(cleanTitle.isEmpty ? name : cleanTitle) + suffix + "." + ext)
        guard confirmReplace(dest) else { return }
        job = nil
        note = nil
        if !streaming && version == "main" {
            do {
                // copy next to it first so a failed copy never costs the old file
                let tmp = dest.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).tmp")
                try FileManager.default.copyItem(at: take, to: tmp)
                if FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.removeItem(at: dest) }
                try FileManager.default.moveItem(at: tmp, to: dest)
                outFolder = dest
                show("Saved \(dest.lastPathComponent)", failed: false)
            } catch { show("Couldn't save: \(error.localizedDescription)", failed: true) }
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
            SectionTitle(title: "3 · Amuse files")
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
                            .disabled(!ready || prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            .help(!ready ? notReadyHelp : "Painted on this Mac with FLUX.2 klein (free for commercial use), about 3 minutes, then sharpened to 3000×3000")
                        Button("Choose image…") { chooseCover() }.disabled(!ready)
                            .help(ready ? "Use a picture you already have (JPG or PNG). The old cover is kept in “Old covers”." : notReadyHelp)
                    }
                    Text("Covers can't show URLs, @handles, logos, dates or real people. Check it before you upload.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                Toggle("Instrumental", isOn: $withInstrumental)
                Picker("Quality", selection: $bits) {
                    Text("16-bit").tag(16)
                    Text("24-bit Hi-Res").tag(24)
                }
                .fixedSize()
                .help("24-bit counts as Hi-Res: Amuse only delivers it on paid plans. 16-bit works everywhere.")
                Spacer()
                Button("Fill in the Amuse files") { makeRelease() }
                    .buttonStyle(.filled)
                    .disabled(!ready || cleanTitle.isEmpty || artist.trimmingCharacters(in: .whitespaces).isEmpty)
                    .help(!ready ? notReadyHelp : (cleanTitle.isEmpty || artist.trimmingCharacters(in: .whitespaces).isEmpty) ? "Amuse needs an artist and a title (step 1)." : "Master the song and write the cover, lyrics, credits and checklist into the release folder")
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
        .help(hasCover ? "Click to open the cover full size" : "No album art yet")
        .accessibilityLabel(hasCover ? "Album art" : "No album art yet")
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
                    if !ok, let names = c["names"] as? [String], !names.isEmpty {
                        Button("That's not an artist") { allowNames(names) }
                            .controlSize(.mini)
                            .help("Stop flagging \(names.joined(separator: ", ")) (your own name, or an ordinary word), then check again")
                    }
                }
                .font(.caption)
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 6))
    }

    private func loadPrompt() async {
        guard prompt.isEmpty else { return }
        if let r = try? await Engine.quick(["release", "prompt", song.url.path]), let p = r["prompt"] as? String, prompt.isEmpty {
            prompt = p
        }
    }

    private func makeArt() {
        saveMeta()
        guard release != nil else { return }
        note = nil
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("LyricStudio-cover-\(UUID().uuidString).jpg")
        var args = ["release", "art", "--prompt", prompt, "--out", tmp.path]
        if letter { args += ["--letter", artist, cleanTitle.isEmpty ? song.file.title : cleanTitle] }
        run("Album art", args, heavy: true, out: cover) { r in
            let fm = FileManager.default
            // the engine said it was done but wrote nothing: leave the current cover alone
            guard fm.fileExists(atPath: tmp.path) else {
                job = nil
                show("The album art didn't come out. Your current cover is unchanged. Try again.", failed: true)
                return
            }
            // keep the last cover (Cover 1.jpg, Cover 2.jpg…) so a new one never loses a good one
            archiveCover()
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
        p.message = "Pick the cover picture (square, at least 3000×3000 for Amuse)."
        guard release != nil, p.runModal() == .OK, let src = p.url else { return }
        let fm = FileManager.default
        // Amuse wants a JPEG: a PNG is converted rather than just renamed
        let staged = out.appendingPathComponent(".cover-\(UUID().uuidString).jpg")
        do {
            if src.pathExtension.lowercased() == "png" {
                guard let img = NSImage(contentsOf: src), let tiff = img.tiffRepresentation,
                      let jpg = NSBitmapImageRep(data: tiff)?.representation(using: .jpeg, properties: [.compressionFactor: 0.95])
                else { throw CocoaError(.fileReadCorruptFile) }
                try jpg.write(to: staged)
            } else {
                try fm.copyItem(at: src, to: staged)
            }
        } catch {
            try? fm.removeItem(at: staged)
            show("Couldn't use that picture: \(error.localizedDescription)", failed: true)
            return
        }
        archiveCover()
        try? fm.removeItem(at: plainCover)
        do {
            try fm.copyItem(at: staged, to: plainCover)
            try fm.moveItem(at: staged, to: cover)
            show("Cover set from \(src.lastPathComponent)", failed: false)
        } catch {
            try? fm.removeItem(at: staged)
            show("Couldn't save the cover: \(error.localizedDescription)", failed: true)
        }
        coverVersion += 1
    }

    /// "That's not an artist": remember the names, then build the checklist again.
    private func allowNames(_ names: [String]) {
        Task { @MainActor in
            for n in names { _ = try? await Engine.quick(["safety", "allow", n]) }
            makeRelease()
        }
    }

    private func makeRelease() {
        guard let dest = release else { return }
        saveMeta()
        note = nil
        let meta: [String: Any] = [
            "title": cleanTitle, "artist": artist, "genre": genre, "producer": producer, "performer": artist,
            "songwriters": writers.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty },
            // checked for other artists' names (never sent anywhere)
            "style": song.file.renderStyle, "art_prompt": prompt,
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
            SectionTitle(title: "4 · TikTok hooks")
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
                    .buttonStyle(.filled)
                    .disabled(!ready)
                    .help(ready ? "Make the videos in the TikTok folder inside the release folder" : notReadyHelp)
            }
        }
    }

    private func makeTikToks() {
        saveMeta()
        guard let release else { return }
        let dest = release.appendingPathComponent("TikTok", isDirectory: true)
        var args = ["tiktok", take.path, "--out-dir", dest.path, "--count", "\(hookCount)", "--lyric", song.url.path,
                    "--artist", artist, "--title", cleanTitle]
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
        note = nil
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
        if let t = o["title"] as? String, !t.trimmingCharacters(in: .whitespaces).isEmpty { title = t }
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

/// File-name rules for the release folder and the files in it.
enum ExportNaming {
    /// A name that is safe as one path component: no "/" or ":", no line breaks, no leading dots
    /// (which would hide it in Finder), never empty.
    static func safe(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .components(separatedBy: .newlines).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        while t.hasPrefix(".") { t.removeFirst() }
        t = t.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? "Untitled" : t
    }
}
