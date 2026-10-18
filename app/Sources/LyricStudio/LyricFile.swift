import Foundation

/// A song as stored on disk: a `.lyric` file.
///
/// Format (plain UTF-8 text, also readable by `engine/lyric2req.py`):
///
///     #title: Took Her to the O
///     #status: in-progress            (or: released)
///     #style: chicago drill, dark piano, sliding 808s
///     #bpm: 0                         (0 = let the planner choose)
///
///     [Chorus]
///     first lyric line
///     ...
///
/// Header lines (`#key: value`) come first; everything after is the lyrics, where a line
/// like `[Verse 1]` starts a section. Unknown header keys are kept as-is.
struct LyricFile: Equatable {
    enum Status: String, CaseIterable {
        case inProgress = "in-progress"
        case released = "released"
    }

    var title: String = "Untitled Song"
    var status: Status = .inProgress
    var style: String = ""
    /// Header keys this app doesn't edit (bpm, duration, key, ...), in file order.
    var otherHeaders: [(key: String, value: String)] = []
    var lyrics: String = ""

    static func == (a: LyricFile, b: LyricFile) -> Bool {
        a.title == b.title && a.status == b.status && a.style == b.style && a.lyrics == b.lyrics
            && a.otherHeaders.map { "\($0.key)=\($0.value)" } == b.otherHeaders.map { "\($0.key)=\($0.value)" }
    }

    init() {}

    init(text: String) {
        var body: [Substring] = []
        var inHeader = true
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if inHeader, let (k, v) = Self.header(line) {
                switch k {
                case "title": title = v
                case "status": status = Status(rawValue: v) ?? .inProgress
                case "style": style = v
                default: otherHeaders.append((k, v))
                }
                continue
            }
            if inHeader && line.trimmingCharacters(in: .whitespaces).isEmpty && body.isEmpty { continue }
            inHeader = false
            body.append(line)
        }
        while let last = body.last, last.trimmingCharacters(in: .whitespaces).isEmpty { body.removeLast() }
        lyrics = body.joined(separator: "\n")
    }

    private static func header(_ line: Substring) -> (String, String)? {
        guard line.hasPrefix("#"), let colon = line.firstIndex(of: ":") else { return nil }
        let key = line[line.index(after: line.startIndex)..<colon].trimmingCharacters(in: .whitespaces).lowercased()
        guard !key.isEmpty, key.allSatisfy({ $0.isLetter || $0 == "_" }) else { return nil }
        return (key, line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
    }

    var text: String {
        var out = ["#title: \(oneLine(title))", "#status: \(status.rawValue)"]
        if !style.isEmpty { out.append("#style: \(oneLine(style))") }
        out += otherHeaders.map { "#\($0.key): \($0.value)" }
        out.append("")
        out.append(lyrics)
        return out.joined(separator: "\n") + "\n"
    }

    private func oneLine(_ s: String) -> String {
        s.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
    }

    // MARK: Sections

    /// Lyric lines only (no blank lines, no `[Section]` tags), the numbering the engine's
    /// suggestions use.
    var lyricLines: [String] {
        lyrics.split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty && !Self.isTag($0) }
    }

    static func isTag(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        return t.hasPrefix("[") && t.hasSuffix("]") && t.count > 2
    }

    /// Put a `[section]` tag above lyric line `start` (an index into `lyricLines`).
    /// Replaces a tag that is already directly above that line.
    mutating func applySection(_ section: String, startingAt start: Int) {
        var lines = lyrics.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var lyricIndex = -1
        guard let row = lines.firstIndex(where: { line in
            if line.trimmingCharacters(in: .whitespaces).isEmpty || Self.isTag(line) { return false }
            lyricIndex += 1
            return lyricIndex == start
        }) else { return }
        let tag = "[\(section)]"
        var above = row - 1
        while above >= 0 && lines[above].trimmingCharacters(in: .whitespaces).isEmpty { above -= 1 }
        if above >= 0 && Self.isTag(lines[above]) {
            lines[above] = tag
        } else {
            lines.insert(tag, at: row)
            if row > 0 && !lines[row - 1].trimmingCharacters(in: .whitespaces).isEmpty {
                lines.insert("", at: row)
            }
        }
        lyrics = lines.joined(separator: "\n")
    }

    /// Section names already tagged, in order (for the sidebar subtitle / beat step summary).
    var sections: [String] {
        lyrics.split(separator: "\n").map(String.init).filter(Self.isTag).map {
            String($0.trimmingCharacters(in: .whitespaces).dropFirst().dropLast())
        }
    }
}
