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
        lyrics = Self.expandRepeats(body.joined(separator: "\n"))
    }

    // MARK: Repeat markers

    private static func rx(_ p: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: p, options: [.caseInsensitive])
    }
    private static let endBracket = rx(#"\s*[\[(]\s*[x×]\s*(\d+)\s*[\])]\s*$"#)
    private static let endBare = rx(#"\s[x×](\d+)\s*$"#)
    private static let alone = rx(#"^\s*[\[(]?\s*[x×]\s*(\d+)\s*[\])]?\s*$"#)
    private static let head = rx(#"^\s*\[([^\]]*?)\s*(?:[x×]\s*(\d+))?\s*\](?:\s*[\[(]?\s*[x×]\s*(\d+)\s*[\])]?)?\s*$"#)

    private static func match(_ r: NSRegularExpression, _ s: String) -> NSTextCheckingResult? {
        r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s))
    }
    private static func group(_ m: NSTextCheckingResult, _ i: Int, in s: String) -> String? {
        guard i < m.numberOfRanges, let r = Range(m.range(at: i), in: s) else { return nil }
        return String(s[r])
    }

    /// Writes out repeat markers (same rules as the engine's `lyric2req.expand_repeats`):
    ///   "Lets get drunk [x5]"   -> that line 5 times
    ///   "[Chorus x2]" header    -> the whole section twice (header repeated)
    ///   "[x2]" on its own line  -> the section (or block) above it twice
    /// `bare: false` leaves "line x2" (no brackets) alone, so typing "x2…" isn't expanded mid-word.
    static func expandRepeats(_ lyrics: String, bare: Bool = true) -> String {
        let lines = lyrics.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var out: [String] = []
        var secStart = 0
        var pending: (head: String, n: Int)?
        func blank(_ s: String) -> Bool { s.trimmingCharacters(in: .whitespaces).isEmpty }
        func closeSection() {
            guard let p = pending else { return }
            var trail = 0
            while out.count > secStart + 1, let l = out.last, blank(l) { out.removeLast(); trail += 1 }
            let body = Array(out[(secStart + 1)...])
            for _ in 1..<p.n { out.append(""); out.append(p.head); out += body }
            out += Array(repeating: "", count: trail)
            pending = nil
        }
        for ln in lines {
            if let m = match(head, ln), match(alone, ln) == nil,
               let name = group(m, 1, in: ln)?.trimmingCharacters(in: .whitespaces), !name.isEmpty {
                closeSection()
                let n = Int(group(m, 2, in: ln) ?? group(m, 3, in: ln) ?? "1") ?? 1
                secStart = out.count
                out.append("[\(name)]")
                if n > 1 { pending = ("[\(name)]", min(n, 8)) }
                continue
            }
            if let m = match(alone, ln), let n = Int(group(m, 1, in: ln) ?? "") {
                var block = Array(out[secStart...])
                if !(block.first?.hasPrefix("[") ?? false) {
                    var k = out.count
                    while k > secStart, !blank(out[k - 1]) { k -= 1 }
                    block = Array(out[k...])
                }
                while let l = block.last, blank(l) { block.removeLast() }
                if !block.isEmpty { for _ in 1..<max(2, min(n, 8)) { out.append(""); out += block } }
                continue
            }
            if blank(ln) { out.append(ln); continue }
            if let m = match(endBracket, ln) ?? (bare ? match(endBare, ln) : nil),
               let n = Int(group(m, 1, in: ln) ?? ""), let r = Range(m.range, in: ln) {
                let text = String(ln[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
                if !text.isEmpty { out += Array(repeating: text, count: max(1, min(n, 8))); continue }
            }
            out.append(ln)
        }
        closeSection()
        return out.joined(separator: "\n")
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

// MARK: - Pure helpers for the lyrics editor (stats, section map, syllables)

/// What the footer under the lyrics editor shows.
struct LyricStats: Equatable {
    var lines = 0
    var words = 0
    var sections = 0
    var seconds = 0

    /// "80 lines · 612 words · 7 sections · about 3:40"
    var summary: String {
        if lines == 0 { return "No lyrics yet" }
        var parts = ["\(lines) \(lines == 1 ? "line" : "lines")", "\(words) \(words == 1 ? "word" : "words")"]
        if sections > 0 { parts.append("\(sections) \(sections == 1 ? "section" : "sections")") }
        parts.append("about \(clockString(Double(seconds)))")
        return parts.joined(separator: " · ")
    }
}

extension LyricFile {
    /// The name inside a section tag line (`[Verse 1]` gives "Verse 1"), nil for any other line.
    static func tagName(_ line: String) -> String? {
        guard isTag(line) else { return nil }
        let t = line.trimmingCharacters(in: .whitespaces)
        return String(t.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
    }

    /// For every row of `lyrics` (split on newlines, blanks kept) the section it belongs to:
    /// the tag row itself and every row below it up to the next tag. nil before the first tag.
    static func sectionNames(forRows rows: [String]) -> [String?] {
        var current: String?
        return rows.map { row in
            if let n = tagName(row) { current = n }
            return current
        }
    }

    /// Words per second when singing: about 2.6 for rap, 1.8 for sung vocals.
    static func isRapStyle(_ style: String) -> Bool {
        let s = style.lowercased()
        return ["rap", "drill", "trap", "hip hop", "hip-hop", "hiphop", "grime", "boom bap"].contains { s.contains($0) }
    }

    /// The `#bpm:` header, when it is a real number (0 means "let the planner choose").
    var bpm: Double? {
        guard let v = otherHeaders.first(where: { $0.key == "bpm" })?.value, let d = Double(v), d > 0 else { return nil }
        return d
    }

    static func wordCount(_ line: String) -> Int {
        line.split(whereSeparator: { $0.isWhitespace }).filter { $0.contains(where: { $0.isLetter || $0.isNumber }) }.count
    }

    /// Rough length: words at 2.6 per second for rap or 1.8 for sung, nudged by the BPM
    /// (faster songs get through words faster, within 30 percent either way of a 90 BPM feel).
    static func estimatedSeconds(words: Int, bpm: Double?, rap: Bool) -> Int {
        guard words > 0 else { return 0 }
        var wps = rap ? 2.6 : 1.8
        if let bpm { wps *= min(max(bpm / 90, 0.7), 1.3) }
        return Int((Double(words) / wps).rounded())
    }

    var stats: LyricStats {
        let lyric = lyricLines
        let words = lyric.reduce(0) { $0 + Self.wordCount($1) }
        return LyricStats(lines: lyric.count, words: words, sections: sections.count,
                          seconds: Self.estimatedSeconds(words: words, bpm: bpm, rap: Self.isRapStyle(style)))
    }

    /// A simple syllable count: groups of vowels per word, a silent final "e" not counted.
    /// Good enough to see which lines run long; the engine's own count stays the one it sends.
    static func syllables(in line: String) -> Int {
        var total = 0
        let vowels = Set("aeiouyáàâäãéèêëíìîïóòôöõúùûüý")
        for raw in line.lowercased().split(whereSeparator: { !($0.isLetter || $0 == "'" || $0 == "’") }) {
            let w = raw.filter { $0 != "'" && $0 != "’" }
            guard !w.isEmpty else { continue }
            var groups = 0
            var prev = false
            for ch in w {
                let v = vowels.contains(ch)
                if v && !prev { groups += 1 }
                prev = v
            }
            if w.count > 2, w.hasSuffix("e"), !w.hasSuffix("le"), groups > 1,
               let before = w.dropLast().last, !vowels.contains(before) { groups -= 1 }
            if w.hasSuffix("es") || w.hasSuffix("ed"), w.count > 3, groups > 1,
               let c = w.dropLast(2).last, !"tdsxzc".contains(c), !vowels.contains(c) { groups -= 1 }
            total += max(groups, 1)
        }
        return total
    }
}
