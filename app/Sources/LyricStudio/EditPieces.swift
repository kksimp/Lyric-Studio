import SwiftUI

/// Pure layout logic for the Edit step: which lyric lines belong to which section, where the sung
/// position is, and the ruler's section bands. No views, so it is easy to test.
enum EditLayout {
    struct Line: Equatable, Identifiable {
        let id: Int            // index into the take's lyric lines (WordTiming.Word.line)
        let text: String
        let words: [Int]       // indices into WordTiming.words, in order
    }

    struct Group: Equatable, Identifiable {
        let id: Int
        let name: String?      // from a [Tag]; nil for lines before the first tag
        let label: String      // "Chorus 2" when the name repeats, else "Chorus"
        let lines: [Line]
    }

    struct Band: Equatable {
        let label: String
        let name: String
        let start: Double
        let end: Double
    }

    /// Lyric lines grouped under their `[Section]` tags. `wordLines[i]` is the line of word `i`.
    /// `fallbackLines` (the timing's own copy of the lines) fills in when the song's text is shorter.
    static func groups(lyrics: String, fallbackLines: [String], wordLines: [Int]) -> [Group] {
        var byLine: [Int: [Int]] = [:]
        for (i, l) in wordLines.enumerated() { byLine[l, default: []].append(i) }

        var raw: [(name: String?, lines: [String])] = []
        var started = false
        for row in lyrics.components(separatedBy: "\n") {
            let t = row.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { continue }
            if LyricFile.isTag(t) {
                raw.append((String(t.dropFirst().dropLast()), []))
                started = true
                continue
            }
            if !started { raw.append((nil, [])); started = true }
            raw[raw.count - 1].lines.append(t)
        }
        raw.removeAll { $0.lines.isEmpty }

        var total = 0
        for r in raw { total += r.lines.count }
        let needed = max(total, fallbackLines.count, (wordLines.max() ?? -1) + 1)
        if needed > total {      // the lyrics text is shorter than the take's lines: keep the rest at the end
            var extra: [String] = []
            for n in total..<needed { extra.append(n < fallbackLines.count ? fallbackLines[n] : "") }
            if raw.isEmpty { raw.append((nil, extra)) } else { raw[raw.count - 1].lines += extra }
        }

        var seen: [String: Int] = [:]
        var count: [String: Int] = [:]
        for r in raw { if let n = r.name { count[n, default: 0] += 1 } }
        var next = 0
        var out: [Group] = []
        for (gi, r) in raw.enumerated() {
            let lines = r.lines.map { text -> Line in
                defer { next += 1 }
                return Line(id: next, text: text, words: byLine[next] ?? [])
            }
            var label = r.name ?? ""
            if let n = r.name {
                seen[n, default: 0] += 1
                if count[n, default: 0] > 1 { label = "\(n) \(seen[n]!)" }
            }
            out.append(Group(id: gi, name: r.name, label: label, lines: lines))
        }
        return out
    }

    /// The last word that has started at or before `time` (words are in sung order) and its line.
    /// This is the one derived value the lyric sheet reacts to, so a tick only redraws two rows.
    static func position(at time: Double, starts: [Double], wordLines: [Int]) -> (word: Int, line: Int)? {
        guard !starts.isEmpty, starts.count == wordLines.count else { return nil }
        var lo = 0, hi = starts.count - 1, found: Int?
        while lo <= hi {
            let mid = (lo + hi) / 2
            if starts[mid] <= time { found = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        guard let i = found else { return nil }
        return (i, wordLines[i])
    }

    /// First and last time of a line from the word spans (nil if the line has no words).
    static func range(of line: Line, spans: [WordEdits.Span]) -> ClosedRange<Double>? {
        let s = line.words.filter { spans.indices.contains($0) }.map { spans[$0] }
        guard let a = s.map(\.start).min(), let b = s.map(\.end).max() else { return nil }
        return a...max(a, b)
    }

    /// Coloured bands on the ruler: one per section, from its first word to its last.
    static func bands(_ groups: [Group], spans: [WordEdits.Span]) -> [Band] {
        groups.compactMap { g in
            guard let name = g.name else { return nil }
            let rs = g.lines.compactMap { range(of: $0, spans: spans) }
            guard let a = rs.map(\.lowerBound).min(), let b = rs.map(\.upperBound).max() else { return nil }
            return Band(label: g.label, name: name, start: a, end: b)
        }
    }

    /// The word a click on a line should select: its first word that is shown, else its first.
    static func firstWord(of line: Line, shown: (Int) -> Bool) -> Int? {
        line.words.first(where: shown) ?? line.words.first
    }
}

// MARK: - Lyric sheet

/// How one word is drawn in the sheet, consistent with the timeline.
enum SheetWordKind: Equatable { case normal, adlib, extra, skipped }

struct SheetPiece: Equatable {
    let index: Int
    let text: String
    let kind: SheetWordKind
}

private struct SheetRow: View, Equatable {
    let line: EditLayout.Line
    let pieces: [SheetPiece]
    let start: Double?
    let color: Color
    let isCurrent: Bool
    /// Last word that has started (only for the current line).
    let reached: Int?
    /// The word being sung right now (only for the current line).
    let active: Int?
    /// The selected word (only for the line that holds it).
    let selected: Int?
    var onTap: () -> Void

    static func == (a: SheetRow, b: SheetRow) -> Bool {
        a.line == b.line && a.pieces == b.pieces && a.start == b.start && a.isCurrent == b.isCurrent
            && a.reached == b.reached && a.active == b.active && a.selected == b.selected
    }

    @State private var hover = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(start.map(clockString) ?? "–")
                .font(.caption.monospacedDigit()).foregroundStyle(isCurrent ? Theme.accent : .secondary)
                .frame(width: 34, alignment: .trailing)
            text.font(.body).lineSpacing(2).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 5).padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isCurrent ? Theme.accent.opacity(0.16) : (hover ? Color.primary.opacity(0.06) : .clear)))
        .overlay(alignment: .leading) {
            Capsule().fill(color.opacity(isCurrent ? 1 : 0.55)).frame(width: 3).padding(.vertical, 4)
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { if !line.words.isEmpty { onTap() } }
        .opacity(line.words.isEmpty ? 0.5 : 1)
        .help(line.words.isEmpty ? "No word in this line was found in the take" : "Jump here and select its first word")
    }

    private var text: Text {
        pieces.reduce(Text("")) { acc, p in
            let shown = p.kind == .extra ? "+" + p.text + " " : p.text + " "
            var t = Text(shown)
            if p.index == active { return acc + t.foregroundColor(Theme.accent).bold() }
            switch p.kind {
            case .skipped: t = t.strikethrough().foregroundColor(.secondary)
            case .extra: t = t.foregroundColor(.green)
            case .adlib: t = t.italic().foregroundColor(.primary)
            case .normal:
                if isCurrent, let reached { t = t.foregroundColor(p.index <= reached ? .primary : .secondary) }
                else { t = t.foregroundColor(.primary) }
            }
            if p.index == selected { t = t.underline(true, color: Theme.accent).bold() }
            return acc + t
        }
    }
}

/// Every lyric line of the take under its section, with the sung line lit and followed while playing.
struct LyricSheet: View, Equatable {
    let lyrics: String
    let timing: WordTiming
    let spans: [WordEdits.Span]
    let hasPlayer: Bool
    let position: (word: Int, line: Int)?
    let active: Int?
    let selected: Int?
    var onSelectLine: (Int) -> Void

    @State private var follow = true

    static func == (a: LyricSheet, b: LyricSheet) -> Bool {
        a.lyrics == b.lyrics && a.timing == b.timing && a.spans == b.spans && a.hasPlayer == b.hasPlayer
            && a.position?.word == b.position?.word && a.position?.line == b.position?.line
            && a.active == b.active && a.selected == b.selected
    }

    var body: some View {
        let groups = EditLayout.groups(lyrics: lyrics, fallbackLines: timing.lines, wordLines: timing.words.map(\.line))
        let currentLine = hasPlayer ? position?.line : nil
        let selectedLine = selected.flatMap { timing.words.indices.contains($0) ? timing.words[$0].line : nil }
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionTitle(title: "Lyric sheet")
                Badge(text: "\(groups.reduce(0) { $0 + $1.lines.count }) lines", color: .secondary)
                Spacer()
                Toggle(isOn: $follow) { Label("Follow", systemImage: "scope") }
                    .toggleStyle(.button).controlSize(.small)
                    .help("Keep the line being sung in view")
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(groups) { g in
                            if g.name != nil { header(g) }
                            ForEach(g.lines) { l in
                                let color = Theme.sectionColor(g.name ?? "")
                                let mine = currentLine == l.id
                                SheetRow(line: l, pieces: pieces(l), start: EditLayout.range(of: l, spans: spans)?.lowerBound,
                                         color: g.name == nil ? .secondary : color, isCurrent: mine,
                                         reached: mine ? position?.word : nil, active: mine ? active : nil,
                                         selected: selectedLine == l.id ? selected : nil,
                                         onTap: { onSelectLine(l.id) })
                                    .equatable()
                                    .id(l.id)
                            }
                        }
                    }
                    .padding(.trailing, 6)
                }
                .onChange(of: currentLine) { _, l in
                    guard follow, let l else { return }
                    withAnimation(.easeOut(duration: 0.3)) { proxy.scrollTo(l, anchor: .center) }
                }
                .onChange(of: selectedLine) { _, l in
                    guard follow, !hasPlayer || currentLine == nil, let l else { return }
                    withAnimation(.easeOut(duration: 0.3)) { proxy.scrollTo(l, anchor: .center) }
                }
            }
        }
        .card()
    }

    private func header(_ g: EditLayout.Group) -> some View {
        let color = Theme.sectionColor(g.name ?? "")
        let r = g.lines.compactMap { EditLayout.range(of: $0, spans: spans) }
        return HStack(spacing: 8) {
            Text(g.label).font(.caption.weight(.bold)).foregroundStyle(color)
                .padding(.horizontal, 8).padding(.vertical, 2)
                .background(color.opacity(0.15), in: Capsule())
            if let a = r.map(\.lowerBound).min(), let b = r.map(\.upperBound).max() {
                Text("\(clockString(a)) – \(clockString(b))").font(.caption2.monospacedDigit()).foregroundStyle(.tertiary)
            }
            Rectangle().fill(color.opacity(0.25)).frame(height: 1)
        }
        .padding(.top, 8).padding(.bottom, 2)
    }

    private func pieces(_ l: EditLayout.Line) -> [SheetPiece] {
        l.words.compactMap { i in
            guard timing.words.indices.contains(i) else { return nil }
            let w = timing.words[i]
            if w.isSkipped && w.isShown { return SheetPiece(index: i, text: w.displayText, kind: .normal) }
            let kind: SheetWordKind = w.isSkipped ? .skipped : w.isExtra ? .extra : w.isAdlib ? .adlib : .normal
            return SheetPiece(index: i, text: w.isExtra ? w.displayText : (w.isSkipped ? w.word : w.displayText), kind: kind)
        }
    }
}

// MARK: - Transport

/// Back 10 s, play/pause, forward 10 s, the position and a scrubber.
struct EditTransport: View {
    let player: Player
    var onToggle: () -> Void

    var body: some View {
        @Bindable var player = player
        HStack(spacing: 10) {
            Button { player.skip(-10) } label: { Image(systemName: "gobackward.10").font(.title3) }
                .buttonStyle(.borderless).help("Back 10 seconds")
            Button(action: onToggle) {
                Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 28)).foregroundStyle(Theme.accent)
            }
            .buttonStyle(.borderless).help(player.isPlaying ? "Pause (Space)" : "Play (Space)")
            Button { player.skip(10) } label: { Image(systemName: "goforward.10").font(.title3) }
                .buttonStyle(.borderless).help("Forward 10 seconds")
            Text(clockString(player.currentTime)).monospacedDigit().font(.caption).frame(width: 36, alignment: .trailing)
            Slider(value: $player.currentTime, in: 0...max(player.duration, 0.1)) { editing in
                player.isScrubbing = editing
                if !editing { player.seek(to: player.currentTime) }
            }
            .tint(Theme.accent)
            .disabled(player.url == nil)
            Text(clockString(player.duration)).monospacedDigit().font(.caption).foregroundStyle(.secondary).frame(width: 36, alignment: .leading)
            Menu {
                ForEach(Player.speeds, id: \.self) { r in
                    Button { player.rate = r } label: {
                        if r == player.rate { Label(Self.speed(r), systemImage: "checkmark") } else { Text(Self.speed(r)) }
                    }
                }
            } label: {
                Text(Self.speed(player.rate)).monospacedDigit().font(.caption)
            }
            .menuStyle(.borderlessButton).fixedSize().help("Playback speed (pitch stays the same)")
        }
    }

    static func speed(_ r: Float) -> String { r == r.rounded() ? "\(Int(r))×" : String(format: "%g×", r) }
}
