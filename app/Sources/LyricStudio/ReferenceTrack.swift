import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// What `engine.py reference` heard in a song you like: tempo, key and feel as style words.
struct ReferenceInfo: Decodable, Equatable {
    let file: String
    let bpm: Int?
    let key: String?
    let key_confidence: Double?
    let words: [String]

    /// The words for the style box: the tempo goes in the song's BPM setting instead.
    var styleWords: [String] { words.filter { !$0.hasSuffix(" BPM") } }

    var summary: String {
        ([bpm.map { "\($0) BPM" }, key].compactMap { $0 } + styleWords.filter { $0 != "minor key" && $0 != "major key" })
            .joined(separator: " · ")
    }
}

extension LyricFile {
    /// A header value such as "bpm" or "key" (nil when unset or 0).
    func header(_ key: String) -> String? {
        otherHeaders.first { $0.key == key }.map { $0.value }.flatMap { $0.isEmpty || $0 == "0" ? nil : $0 }
    }

    /// Set (or with nil, remove) a header line, keeping its place in the file.
    mutating func setHeader(_ key: String, _ value: String?) {
        if let i = otherHeaders.firstIndex(where: { $0.key == key }) {
            if let value { otherHeaders[i].value = value } else { otherHeaders.remove(at: i) }
        } else if let value {
            otherHeaders.append((key: key, value: value))
        }
    }

    /// Add style words that aren't in the style yet, comma-separated.
    mutating func addStyle(_ words: [String]) {
        let have = Set(style.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() })
        let new = words.filter { !have.contains($0.lowercased()) }
        guard !new.isEmpty else { return }
        style = ([style.trimmingCharacters(in: .whitespaces)].filter { !$0.isEmpty } + new).joined(separator: ", ")
    }
}

/// The Beat step's "Match a song I like" row: pick an audio file, see what was heard, tap to use it.
/// Only tempo, key and feel words are taken; nothing of the song itself is used or kept.
struct ReferenceRow: View {
    @Bindable var song: Song
    @State private var info: ReferenceInfo?
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button { pick() } label: { Label("Match a song I like…", systemImage: "waveform.badge.magnifyingglass") }
                    .disabled(busy)
                    .help("Pick an MP3 or WAV: I'll measure its tempo, key and feel and offer them as style words")
                if busy { ProgressView().controlSize(.small); Text("Listening…").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                settings
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled) }
            if let info {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .top) {
                        Text("From “\(info.file)”: \(info.summary)").font(.callout)
                        Spacer()
                        Button { self.info = nil } label: { Image(systemName: "xmark") }.buttonStyle(.borderless).help("Not now").accessibilityLabel("Dismiss")
                    }
                    HStack {
                        if !info.styleWords.isEmpty {
                            Button("Add the feel to my style") { song.file.addStyle(info.styleWords) }
                            .help("Adds these words to the song's style box")
                        }
                        if let bpm = info.bpm, song.file.header("bpm") != "\(bpm)" {
                            Button("Use \(bpm) BPM") { song.file.setHeader("bpm", "\(bpm)") }
                        }
                        if let key = info.key, (info.key_confidence ?? 0) >= 0.1, song.file.header("key") != key {
                            Button("Use \(key)") { song.file.setHeader("key", key) }
                        }
                    }
                    .controlSize(.small)
                    if info.bpm == nil && info.key == nil && info.styleWords.isEmpty {
                        Text("I couldn't hear a clear tempo or key in that file. Try a longer or cleaner clip.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(10)
                .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        // a result for one song must not be offered on another
        .onChange(of: song.url) { _, _ in info = nil; error = nil }
    }

    /// The tempo and key the planner is told to use (set from a reference, or by hand in the file).
    @ViewBuilder private var settings: some View {
        let bpm = song.file.header("bpm")
        let key = song.file.header("key")
        if bpm != nil || key != nil {
            HStack(spacing: 4) {
                Text([bpm.map { "\($0) BPM" }, key].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
                Button { song.file.setHeader("bpm", nil); song.file.setHeader("key", nil) } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless).foregroundStyle(.secondary).help("Let the AI choose the tempo and key again")
            }
        }
    }

    private func pick() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "Pick a song you like. Only its tempo, key and feel are measured."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        busy = true
        error = nil
        Task { @MainActor in
            defer { busy = false }
            do {
                let r = try await Engine.quick(["reference", url.path])
                let d = try JSONSerialization.data(withJSONObject: r)
                info = try JSONDecoder().decode(ReferenceInfo.self, from: d)
            } catch {
                info = nil
                self.error = "Couldn't listen to “\(url.lastPathComponent)”: \(error.localizedDescription)"
            }
        }
    }
}
