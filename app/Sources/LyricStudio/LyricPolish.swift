import AppKit
import SwiftUI

/// One note from `engine.py polish`: a line that may not fit the flow or the rhyme of its section.
struct PolishNote: Decodable, Identifiable, Equatable {
    let line: Int
    let kind: String      // long, short, rhyme, fast
    let message: String
    let word: String?
    var id: String { "\(line)-\(kind)" }
}

private struct PolishReport: Decodable { let notes: [PolishNote] }

struct PolishOption: Decodable, Hashable {
    let text: String
    let syllables: Int
}

private struct FixReply: Decodable {
    let original: String
    let options: [PolishOption]
}

private struct RhymeReply: Decodable {
    let in_song: [String]
    let ideas: [String]
}

extension LyricFile {
    /// Replace lyric line `index` (into `lyricLines`) with `text`, only if it still reads `original`.
    @discardableResult
    mutating func replaceLyricLine(_ index: Int, original: String, with text: String) -> Bool {
        var lines = lyrics.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var k = -1
        guard let row = lines.firstIndex(where: { line in
            if line.trimmingCharacters(in: .whitespaces).isEmpty || Self.isTag(line) { return false }
            k += 1
            return k == index
        }), lines[row].trimmingCharacters(in: .whitespaces) == original.trimmingCharacters(in: .whitespaces) else { return false }
        lines[row] = text
        lyrics = lines.joined(separator: "\n")
        return true
    }
}

/// The lyric builder's "Flow & rhyme" side: instant notes on lines that may not fit the beat or
/// break the rhyme, and, only when you ask, the local AI's ideas. Nothing changes until you tap Use.
struct PolishPanel: View {
    @Bindable var song: Song

    @State private var notes: [PolishNote] = []
    @State private var checked: String?
    @State private var checking = false
    @State private var thinking: String?        // note id the AI is working on
    @State private var fixes: [Int: [PolishOption]] = [:]
    @State private var rhymes: [Int: RhymeReplyView.Model] = [:]
    @State private var message: String?
    @State private var checkTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Checks how each line fits the flow and rhyme of its section.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if checking { ProgressView().controlSize(.small) }
            }
            if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
            ScrollView {
                LazyVStack(spacing: 8) {
                    syllableCounts
                    ForEach(notes) { n in card(n) }
                    if notes.isEmpty && !checking && checked != nil {
                        Label("Every line sits well with its neighbours.", systemImage: "checkmark.circle")
                            .font(.callout).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
                    }
                }
            }
        }
        .onAppear { check(after: 0) }
        .onChange(of: song.file.lyrics) { _, _ in check(after: 1.5) }
        .onDisappear { checkTask?.cancel() }
    }

    /// Every lyric line with its syllable count and section color, so uneven lines stand out.
    @ViewBuilder private var syllableCounts: some View {
        let rows = song.file.lyrics.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let sections = LyricFile.sectionNames(forRows: rows)
        let items: [(text: String, section: String?)] = rows.indices
            .filter { LineNumberRuler.isLyric(rows[$0]) }
            .map { (rows[$0], sections[$0]) }
        if !items.isEmpty {
            DisclosureGroup {
                VStack(spacing: 3) {
                    ForEach(Array(items.enumerated()), id: \.offset) { i, item in
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 1.5)
                                .fill(item.section.map { Theme.sectionColor($0) } ?? Color.secondary.opacity(0.3))
                                .frame(width: 3, height: 14)
                            Text("\(i + 1)").font(.caption2.monospacedDigit()).foregroundStyle(.tertiary)
                                .frame(width: 24, alignment: .trailing)
                            Text(item.text).font(.caption).lineLimit(1).truncationMode(.tail)
                            Spacer(minLength: 4)
                            Text("\(LyricFile.syllables(in: item.text))").font(.caption.monospacedDigit().weight(.semibold))
                        }
                    }
                }
                .padding(.top, 6)
            } label: {
                SectionTitle(title: "Syllables per line", subtitle: "A rough count, to spot lines that run long or short.")
            }
            .card()
        }
    }

    private func line(_ n: Int) -> String? {
        let lines = song.file.lyricLines
        return n < lines.count ? lines[n] : nil
    }

    private func card(_ n: PolishNote) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Badge(text: "L\(n.line + 1)", color: Theme.accent)
                Text("“\(line(n.line) ?? "")”").font(.callout.weight(.semibold)).lineLimit(2)
            }
            Text(n.message).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Button(n.kind == "rhyme" ? "Suggest a rhyming line" : "Suggest a better fit") {
                    suggestFix(n)
                }
                if let w = n.word ?? lastWord(n.line) {
                    Button("Rhymes for “\(w)”") { findRhymes(n, word: w) }
                }
                if thinking == n.id {
                    ProgressView().controlSize(.small)
                    Text("Thinking (about 25 s)…").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .controlSize(.small)
            .disabled(thinking != nil)
            if let opts = fixes[n.line] {
                if opts.isEmpty {
                    Text("No ideas this time. Try again, or keep yours.").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(opts, id: \.self) { o in
                    HStack(alignment: .top) {
                        Button("Use") { use(o, for: n) }.controlSize(.small)
                        Text(o.text).font(.callout).textSelection(.enabled)
                        Spacer()
                        Text("\(o.syllables) syl.").font(.caption2).foregroundStyle(.tertiary)
                    }
                }
                Button("Keep mine") { fixes[n.line] = nil }.buttonStyle(.link).font(.caption)
            }
            if let r = rhymes[n.line] { RhymeReplyView(model: r) }
        }
        .card(padding: 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func lastWord(_ n: Int) -> String? {
        guard let l = line(n) else { return nil }
        let sung = l.replacingOccurrences(of: #"\(.*?\)"#, with: " ", options: .regularExpression)
        return sung.split(separator: " ").last.map { $0.trimmingCharacters(in: .punctuationCharacters) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// The song as the engine reads it, in a temp file (unsaved edits included).
    private func songFile() throws -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("LyricStudio-polish-\(UUID().uuidString).lyric")
        try song.file.text.write(to: u, atomically: true, encoding: .utf8)
        return u
    }

    private func decode<T: Decodable>(_ obj: [String: Any]) throws -> T {
        try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: obj))
    }

    private func check(after delay: Double) {
        checkTask?.cancel()
        guard song.file.lyricLines.count >= 3 else { notes = []; checked = nil; checking = false; return }
        checkTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            let text = song.file.lyrics
            checking = true
            defer { checking = false }
            do {
                let f = try songFile()
                defer { try? FileManager.default.removeItem(at: f) }
                let r: PolishReport = try decode(try await Engine.quick(["polish", f.path]))
                guard !Task.isCancelled, song.file.lyrics == text else { return }
                if checked != text { fixes = [:]; rhymes = [:] }   // ideas were for the old lines
                notes = r.notes
                checked = text
                message = nil
            } catch {
                if !Task.isCancelled { message = error.localizedDescription }
            }
        }
    }

    private func suggestFix(_ n: PolishNote) {
        runAI(n) {
            let f = try songFile()
            defer { try? FileManager.default.removeItem(at: f) }
            let r: FixReply = try decode(try await Engine.quick(["polish", f.path, "--fix", "\(n.line)",
                                                                "--goal", n.kind == "rhyme" ? "rhyme" : "fit"]))
            fixes[n.line] = r.options
        }
    }

    private func findRhymes(_ n: PolishNote, word: String) {
        runAI(n) {
            let f = try songFile()
            defer { try? FileManager.default.removeItem(at: f) }
            let r: RhymeReply = try decode(try await Engine.quick(["polish", f.path, "--rhymes", word, "--line", "\(n.line)"]))
            rhymes[n.line] = .init(word: word, inSong: r.in_song, ideas: r.ideas)
        }
    }

    /// The local AI loads a ~3 GB model: one at a time, and never during a render.
    private func runAI(_ n: PolishNote, _ work: @escaping @MainActor () async throws -> Void) {
        Task { @MainActor in
            guard HeavyJob.tryAcquire() else { message = "The AI is busy with a render. Try again when it's done."; return }
            defer { HeavyJob.release() }
            thinking = n.id
            defer { thinking = nil }
            do { try await work() } catch { message = error.localizedDescription }
        }
    }

    private func use(_ o: PolishOption, for n: PolishNote) {
        guard let original = line(n.line), song.file.replaceLyricLine(n.line, original: original, with: o.text) else {
            message = "That line changed since, so I left it alone."
            return
        }
        fixes[n.line] = nil
        message = "Changed L\(n.line + 1). Your old line was: “\(original)”"
    }
}

/// Rhymes for a word: the song's own words first, then the AI's ideas. Tap one to copy it.
struct RhymeReplyView: View {
    struct Model: Equatable {
        let word: String
        let inSong: [String]
        let ideas: [String]
    }
    let model: Model

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !model.inSong.isEmpty { chips("Already in your song", model.inSong) }
            if !model.ideas.isEmpty { chips("Ideas", model.ideas) }
            if model.inSong.isEmpty && model.ideas.isEmpty {
                Text("No rhymes found for “\(model.word)”.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func chips(_ title: String, _ words: [String]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            Text(words.joined(separator: " · ")).font(.callout).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
