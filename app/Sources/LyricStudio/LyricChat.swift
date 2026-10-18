import SwiftUI

/// The chat under the lyrics: ask for edits ("make line 12 rhyme with 11", "3 options for the hook",
/// "add a pre-chorus") and get them as cards; "Use" puts one into the lyrics, nothing changes before.
struct LyricChatBar: View {
    @Bindable var song: Song

    struct Suggestion: Identifiable {
        let id = UUID()
        let kind: String          // replace_line, insert_after, delete_line, add_section
        let line: Int             // lyric line number (1-based; 0 = top)
        let original: String?     // the line's text when suggested (to find it again after other edits)
        let lines: [String]       // new text
        var title: String {
            switch kind {
            case "replace_line": return "Line \(line): “\(lines.first ?? "")”"
            case "insert_after": return line == 0 ? "Add at the top: \(lines.joined(separator: " / "))"
                : "After line \(line): \(lines.joined(separator: " / "))"
            case "delete_line": return "Delete line \(line)" + (original.map { ": “\($0)”" } ?? "")
            default: return "[\(lines.first ?? "")] before line \(line)"
            }
        }
    }

    @State private var chat = ChatModel()
    @State private var text = ""
    @State private var cards: [Suggestion] = []
    @State private var undoStack: [String] = []
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let last = chat.messages.last(where: { !$0.fromUser }) {
                Text(last.text).font(.callout).foregroundStyle(.secondary).lineLimit(3).textSelection(.enabled)
            }
            if !cards.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(cards) { c in
                            HStack(alignment: .firstTextBaseline) {
                                Text(c.title).font(.callout).lineLimit(3).textSelection(.enabled)
                                Spacer()
                                Button("Use") { use(c) }.controlSize(.small)
                            }
                            .padding(.horizontal, 8).padding(.vertical, 5)
                            .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                        }
                    }
                }
                .frame(maxHeight: 150)
                HStack {
                    if cards.count > 1 && !hasAlternatives {
                        Button("Use all") { let all = cards; all.forEach(use) }.controlSize(.small)
                    }
                    Button("Dismiss") { cards = [] }.controlSize(.small)
                    Spacer()
                }
            }
            HStack(spacing: 8) {
                Image(systemName: "sparkles").foregroundStyle(.secondary)
                TextField("Ask for edits… e.g. “make line 12 rhyme with 11” or “3 harder options for the hook”",
                          text: $text, axis: .vertical)
                    .textFieldStyle(.plain).lineLimit(1...3).focused($focused).onSubmit(send)
                if !undoStack.isEmpty {
                    Button { if let prev = undoStack.popLast() { song.file.lyrics = prev } } label: {
                        Image(systemName: "arrow.uturn.backward")
                    }
                    .buttonStyle(.borderless).help("Undo the last chat edit")
                }
                if chat.thinking {
                    ProgressView().controlSize(.small)
                    Text("Writing…").font(.caption).foregroundStyle(.secondary)
                } else {
                    Button(action: send) { Image(systemName: "arrow.up.circle.fill").font(.title2) }
                        .buttonStyle(.borderless).disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(10)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(focused ? Color.accentColor : Color.secondary.opacity(0.3)))
        }
    }

    /// Several options for the same line: pick one, "Use all" makes no sense.
    private var hasAlternatives: Bool {
        let lines = cards.filter { $0.kind == "replace_line" }.map(\.line)
        return Set(lines).count < lines.count
    }

    private func send() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !chat.thinking else { return }
        text = ""
        chat.messages.append(.init(fromUser: true, text: t))
        chat.thinking = true
        let ctx: [String: Any] = ["title": song.file.title, "style": song.file.style, "lyrics": song.file.lyrics]
        Task { @MainActor in
            defer { chat.thinking = false }
            do {
                let (reply, actions) = try await chat.ask(t, context: ctx, mode: "lyrics")
                let lyricLines = song.file.lyricLines
                cards = actions.compactMap { a in
                    guard let kind = a["type"] as? String else { return nil }
                    let line = (a["line"] as? Int) ?? (a["before_line"] as? Int) ?? 0
                    let orig = line >= 1 && line <= lyricLines.count ? lyricLines[line - 1] : nil
                    switch kind {
                    case "replace_line":
                        guard let s = a["text"] as? String, orig != nil else { return nil }
                        return Suggestion(kind: kind, line: line, original: orig, lines: [s])
                    case "insert_after":
                        let ls = (a["lines"] as? [String]) ?? [(a["text"] as? String) ?? ""].filter { !$0.isEmpty }
                        return ls.isEmpty ? nil : Suggestion(kind: kind, line: line, original: orig, lines: ls)
                    case "delete_line":
                        return orig == nil ? nil : Suggestion(kind: kind, line: line, original: orig, lines: [])
                    case "add_section":
                        guard let sec = a["section"] as? String else { return nil }
                        return Suggestion(kind: kind, line: line, original: orig, lines: [sec])
                    default: return nil
                    }
                }
                chat.messages.append(.init(fromUser: false, text: reply.isEmpty ? (cards.isEmpty ? "I'm not sure what to change." : "Here's what I'd do.") : reply))
            } catch EngineError.busy {
                chat.messages.append(.init(fromUser: false, text: "The AI is busy with another job; try again in a moment."))
            } catch {
                chat.messages.append(.init(fromUser: false, text: error.localizedDescription))
            }
        }
    }

    /// Put one suggestion into the lyrics. Lines are found by number, checked against the text they had
    /// when suggested (earlier edits may have moved them).
    private func use(_ c: Suggestion) {
        var rows = song.file.lyrics.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        func lyricRows() -> [Int] {
            rows.indices.filter { !rows[$0].trimmingCharacters(in: .whitespaces).isEmpty && !LyricFile.isTag(rows[$0]) }
        }
        var lr = lyricRows()
        func row(for n: Int, original: String?) -> Int? {
            if let o = original {
                if n >= 1, n <= lr.count, rows[lr[n - 1]] == o { return lr[n - 1] }
                if let k = lr.first(where: { rows[$0] == o }) { return k }
                return nil
            }
            return n >= 1 && n <= lr.count ? lr[n - 1] : nil
        }
        undoStack.append(song.file.lyrics)
        switch c.kind {
        case "replace_line":
            guard let r = row(for: c.line, original: c.original) else { undoStack.removeLast(); return }
            rows[r] = c.lines[0]
            // the other options for this line are now moot
            cards.removeAll { $0.kind == "replace_line" && $0.line == c.line }
        case "insert_after":
            let at = c.line == 0 ? 0 : (row(for: c.line, original: c.original).map { $0 + 1 } ?? rows.count)
            rows.insert(contentsOf: c.lines, at: at)
        case "delete_line":
            guard let r = row(for: c.line, original: c.original) else { undoStack.removeLast(); return }
            rows.remove(at: r)
        default:
            let at = row(for: c.line, original: c.original) ?? rows.count
            rows.insert("[\(c.lines[0])]", at: at)
        }
        cards.removeAll { $0.id == c.id }
        song.file.lyrics = rows.joined(separator: "\n")
        lr = lyricRows()
    }
}
