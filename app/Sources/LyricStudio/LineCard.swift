import AppKit
import SwiftUI

/// The rows a line card can show under its lyric text.
enum LineRow: String, CaseIterable, Identifiable {
    case words, melody, drums, bass, music, effects
    var id: String { rawValue }

    var title: String {
        switch self {
        case .words: return "Words"
        case .melody: return "Melody"
        case .drums: return "Drums"
        case .bass: return "Bass"
        case .music: return "Music"
        case .effects: return "Effects"
        }
    }

    var help: String {
        switch self {
        case .words: return "Each word as a block, as long as it is sung. Yellow = not sure about its timing."
        case .melody: return "How high or low each word is sung. Rapped words sit on the middle line."
        case .drums: return "Drum hits: kick (bottom), snare (middle), hi-hat (top)."
        case .bass: return "The bass notes, higher bars are higher notes."
        case .music: return "How loud the music (everything except vocal, drums and bass) is."
        case .effects: return "Effects and sounds you added on this line. Click one to tune it."
        }
    }

    var height: CGFloat {
        switch self {
        case .words: return 26
        case .melody: return 26
        case .drums: return 22
        case .bass: return 20
        case .music: return 28
        case .effects: return 22
        }
    }

    /// "words,melody,drums" <-> a set of rows (Words is always on).
    static func parse(_ text: String) -> Set<LineRow> {
        var out: Set<LineRow> = [.words]
        for part in text.split(separator: ",") {
            if let r = LineRow(rawValue: part.trimmingCharacters(in: .whitespaces)) { out.insert(r) }
        }
        return out
    }

    static func setting(_ rows: Set<LineRow>) -> String {
        allCases.filter { rows.contains($0) }.map(\.rawValue).joined(separator: ",")
    }
}

/// One word as a line card draws it.
struct LineWord: Equatable {
    let index: Int
    let text: String
    let start: Double
    let end: Double
    let confirmed: Bool
    let locked: Bool
    let changed: Bool
    let adlib: Bool
    let skipped: Bool
    let extra: Bool
    /// 0.1…0.9, how high it is sung (0.5 when spoken or unknown).
    let level: Double
    let hasNote: Bool
}

/// An effect or sound layer that falls inside a line card.
struct LineEffect: Equatable, Identifiable {
    enum Kind: Equatable { case vocal, song, sound }
    let id: String
    let layer: UUID
    let title: String
    let kind: Kind
    let x0: Double
    let x1: Double
    let enabled: Bool
}

/// Everything a line card shows (no playback state).
struct LineCardModel: Equatable, Identifiable {
    let id: Int                 // lyric line number (WordTiming.Word.line)
    let text: String
    let sectionName: String?
    let span: LineLayout.CardSpan
    /// First and last sung time of the line (for "Hear just this line").
    let lineStart: Double
    let lineEnd: Double
    let words: [LineWord]
    let grid: [LineLayout.GridLine]
    let hasMelody: Bool
    let hasTracks: Bool
    let dots: [LineLayout.Dot]
    let bass: [LineLayout.Bar]
    let music: [Double]
    let effects: [LineEffect]
    let takes: Int

    var hasWords: Bool { !words.isEmpty }
    func holds(_ word: Int?) -> Bool {
        guard let word else { return false }
        return words.contains { $0.index == word }
    }
}

/// A section heading on the line page and its cards.
struct LineSection: Equatable, Identifiable {
    let id: Int
    let name: String?
    let label: String
    let detail: String
    let cards: [LineCardModel]
}

/// What the line page can ask the Edit step to do.
struct LineActions {
    var openLine: (Int) -> Void
    var select: (Int) -> Void
    var move: (Int, Double) -> Void
    var stretch: (Int, Double) -> Void
    var singAgain: (Int) -> Void
    var takes: (Int) -> Void
    var addSound: (Int) -> Void
    var addEffect: (Int) -> Void
    var hear: (Int) -> Void
    var effect: (LineEffect) -> Void
}

// MARK: - Card

/// One lyric line: its number and text, then the rows under it (Words, Melody, Drums; Bass,
/// Music and Effects too when the line is open). Time runs left to right across whole bars.
struct LineCard: View, Equatable {
    let model: LineCardModel
    let isOpen: Bool
    let rows: Set<LineRow>
    let selected: Int?
    let current: Int?
    /// 0…1 across the card while the playhead is inside it.
    let playhead: Double?
    let actions: LineActions

    static let labelWidth: CGFloat = 62
    static let rowSpacing: CGFloat = 6

    /// Closures are ignored: a card redraws only when what it shows changes.
    static func == (a: LineCard, b: LineCard) -> Bool {
        a.model == b.model && a.isOpen == b.isOpen && a.rows == b.rows && a.selected == b.selected
            && a.current == b.current && a.playhead == b.playhead
    }

    var color: Color { Theme.sectionColor(model.sectionName ?? "") }

    /// Rows to draw, in order. Track rows need the track data; Melody needs notes.
    var shownRows: [LineRow] {
        LineRow.allCases.filter { r in
            guard rows.contains(r) else { return false }
            switch r {
            case .words: return true
            case .melody: return model.hasMelody && model.hasWords
            case .drums, .bass, .music: return model.hasTracks
            case .effects: return isOpen || !model.effects.isEmpty
            }
        }
    }

    var rowsHeight: CGFloat {
        let r = shownRows
        let total = r.reduce(CGFloat(0)) { $0 + $1.height }
        return total + Self.rowSpacing * CGFloat(max(0, r.count - 1))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if model.hasWords {
                GeometryReader { geo in
                    rowsStack(width: max(1, Double(geo.size.width - Self.labelWidth - 8)))
                }
                .frame(height: rowsHeight)
            } else {
                Text("No word of this line was found in the take.").font(.caption).foregroundStyle(.secondary)
            }
            if isOpen { buttons }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
            .fill(Color.primary.opacity(isOpen ? 0.06 : 0.035)))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
            .strokeBorder(isOpen ? color.opacity(0.8) : Color.primary.opacity(0.07), lineWidth: isOpen ? 1.5 : 1))
        .contentShape(Rectangle())
        .onTapGesture { actions.openLine(model.id) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Line \(model.id + 1): \(model.text)")
    }

    // MARK: Header and buttons

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("L\(model.id + 1)").font(.caption.weight(.semibold).monospacedDigit()).foregroundStyle(.secondary)
                .frame(width: 30, alignment: .leading)
            Text(model.text).font(.title3.weight(.semibold)).lineLimit(2)
            Spacer(minLength: 8)
            Text(model.span.label).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                .help("Where this line sits in the song")
            Button("Sing again") { actions.singAgain(model.id) }
                .help("Sing just this line again. Only the voice changes; the beat under it stays exactly as it is.")
                .disabled(!model.hasWords)
            Button("Takes: \(model.takes)") { actions.takes(model.id) }
                .help("The versions of this line. Pick which one plays.")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            Button { actions.addSound(model.id) } label: { Label("Sound", systemImage: "plus") }
                .help("Add a drum hit, a pattern or a sound effect on this line")
            Button { actions.addEffect(model.id) } label: { Label("Effect", systemImage: "plus") }
                .help("Add an effect (echo, reverb, beat drop-out…) on this line")
            Button { actions.hear(model.id) } label: { Label("Hear just this line", systemImage: "play.fill") }
                .help("Play this line and stop at its end")
                .disabled(!model.hasWords)
            Spacer(minLength: 0)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    // MARK: Rows

    private func rowsStack(width: Double) -> some View {
        VStack(alignment: .leading, spacing: Self.rowSpacing) {
            ForEach(shownRows) { r in
                HStack(spacing: 8) {
                    Text(r.title.uppercased())
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: Self.labelWidth, alignment: .leading)
                        .help(r.help)
                    rowContent(r, width: width)
                        .frame(width: CGFloat(width), height: r.height, alignment: .topLeading)
                }
            }
        }
        .overlay(alignment: .topLeading) { playheadLine(width: width) }
    }

    @ViewBuilder private func playheadLine(width: Double) -> some View {
        if let p = playhead {
            Rectangle().fill(Theme.accent).frame(width: 2, height: rowsHeight)
                .offset(x: Self.labelWidth + 8 + CGFloat(p * width) - 1)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder private func rowContent(_ r: LineRow, width: Double) -> some View {
        ZStack(alignment: .topLeading) {
            RowBackground(grid: model.grid)
            switch r {
            case .words: wordsRow(width: width)
            case .melody: MelodyRow(words: model.words, frames: frames(width: width), color: color)
            case .drums: DrumsRow(dots: model.dots)
            case .bass: BassRow(bars: model.bass)
            case .music: MusicRow(levels: model.music)
            case .effects: effectsRow(width: width)
            }
        }
    }

    /// Word blocks for the main words (ad-libs are drawn separately, smaller).
    private func mainWords() -> [LineWord] { model.words.filter { !$0.adlib } }

    private func frames(width: Double) -> [LineLayout.WordFrame] {
        let main = mainWords()
        let items: [(start: Double, end: Double)] = main.map { (start: $0.start, end: $0.end) }
        return LineLayout.wordFrames(items, span: model.span, width: width)
    }

    private func wordsRow(width: Double) -> some View {
        let main = mainWords()
        let fr = frames(width: width)
        let adlibs = model.words.filter(\.adlib)
        return ZStack(alignment: .topLeading) {
            ForEach(Array(main.enumerated()), id: \.element.index) { k, w in
                LineWordBlock(word: w, box: fr[k], height: LineRow.words.height, color: color,
                              isSelected: selected == w.index, isCurrent: current == w.index,
                              secondsPerPoint: model.span.length / width,
                              onTap: { actions.select(w.index) },
                              onMove: { t in actions.move(w.index, t) },
                              onStretch: { t in actions.stretch(w.index, t) })
            }
            ForEach(adlibs, id: \.index) { w in
                adlibMark(w, width: width)
            }
        }
    }

    private func adlibMark(_ w: LineWord, width: Double) -> some View {
        let x0 = model.span.fraction(w.start) * width
        let x1 = model.span.fraction(w.end) * width
        return Capsule()
            .fill(Color.purple.opacity(selected == w.index ? 0.95 : 0.6))
            .frame(width: CGFloat(max(8, x1 - x0)), height: 5)
            .offset(x: CGFloat(x0), y: LineRow.words.height - 5)
            .onTapGesture { actions.select(w.index) }
            .help("Ad-lib: “\(w.text)”")
            .accessibilityElement()
            .accessibilityLabel("Ad-lib \(w.text)")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { actions.select(w.index) }
    }

    private func effectsRow(width: Double) -> some View {
        ZStack(alignment: .topLeading) {
            if model.effects.isEmpty {
                Text("Nothing added here yet").font(.caption2).foregroundStyle(.tertiary)
                    .padding(.leading, 6).padding(.top, 4)
            }
            ForEach(model.effects) { e in
                effectChip(e, width: width)
            }
        }
    }

    private func effectChip(_ e: LineEffect, width: Double) -> some View {
        let x0 = e.x0 * width
        let w = max(34, (e.x1 - e.x0) * width)
        let x = min(x0, max(0, width - w))
        let tint: Color = e.kind == .sound ? .purple : (e.kind == .song ? .orange : .teal)
        return Button { actions.effect(e) } label: {
            Text(e.title).font(.system(size: 10, weight: .medium)).lineLimit(1)
                .frame(width: CGFloat(w), height: LineRow.effects.height - 2)
                .background(Capsule().fill(tint.opacity(e.enabled ? 0.35 : 0.12)))
                .overlay(Capsule().strokeBorder(tint.opacity(0.6), lineWidth: 0.5))
                .foregroundStyle(e.enabled ? Color.primary : Color.secondary)
        }
        .buttonStyle(.plain)
        .offset(x: CGFloat(x), y: 1)
        .help("\(e.title)\(e.enabled ? "" : " (switched off)"): click to tune it")
    }
}

// MARK: - Word block

/// A word on the Words row: click to select, drag the body to move it, drag the right edge to
/// stretch it. Moves snap to the beat unless you hold Option.
struct LineWordBlock: View {
    let word: LineWord
    let box: LineLayout.WordFrame
    let height: CGFloat
    let color: Color
    let isSelected: Bool
    let isCurrent: Bool
    /// Seconds per point across this card (to turn a drag into time).
    let secondsPerPoint: Double
    var onTap: () -> Void
    var onMove: (Double) -> Void
    var onStretch: (Double) -> Void

    @State private var moveBase: Double?
    @State private var stretchBase: Double?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        ZStack(alignment: .leading) {
            shape.fill(fill)
            shape.strokeBorder(border, lineWidth: isSelected || isCurrent ? 2 : (word.changed ? 1 : 0))
            Text(word.text)
                .font(.system(size: 11, weight: isCurrent ? .bold : .medium))
                .foregroundStyle(Color.black.opacity(word.skipped ? 0.45 : 0.82))
                .strikethrough(word.skipped)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, box.width < 30 ? 2 : 4)
                .frame(width: CGFloat(box.width), alignment: .leading)
                .clipped()
            if word.locked {
                Image(systemName: "lock.fill").font(.system(size: 7)).foregroundStyle(Color.black.opacity(0.5))
                    .frame(width: max(0, CGFloat(box.width) - 3), height: max(0, height - 3), alignment: .topTrailing)
            }
        }
        .frame(width: CGFloat(box.width), height: height)
        .shadow(color: isCurrent ? color.opacity(0.8) : .clear, radius: isCurrent ? 5 : 0)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .gesture(moveGesture)
        .overlay(alignment: .trailing) { stretchHandle }
        .offset(x: CGFloat(box.x))
        .help(tooltip)
        .accessibilityElement()
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onTap() }
    }

    private var fill: Color {
        if isSelected { return .white }
        if word.skipped { return color.opacity(0.25) }
        if !word.confirmed { return Color.yellow.opacity(isCurrent ? 1 : 0.8) }
        if word.extra { return Color.green.opacity(isCurrent ? 0.95 : 0.65) }
        return color.opacity(isCurrent ? 1 : 0.7)
    }

    private var border: Color {
        if isSelected { return Theme.accent }
        if isCurrent { return .white }
        return Theme.accent.opacity(0.9)
    }

    private var tooltip: String {
        var lines = ["“\(word.text)”  \(String(format: "%.2f", word.start))–\(String(format: "%.2f", word.end)) s"]
        if word.skipped { lines.append("In your lyrics, but the AI didn't sing it") }
        if word.extra { lines.append("The AI sang this; it isn't in your lyrics") }
        if !word.confirmed { lines.append("Not sure about the timing of this word") }
        if word.locked { lines.append("Timing confirmed and locked") }
        if word.changed { lines.append("You moved or stretched this word") }
        lines.append("Drag to move it (hold Option to place it freely), drag its right edge to stretch it")
        return lines.joined(separator: "\n")
    }

    private var accessibilityText: String {
        var t = "Word \(word.text)"
        if !word.confirmed { t += ", timing not sure" }
        if isSelected { t += ", selected" }
        return t
    }

    private var moveGesture: some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .onChanged { g in
                let base = moveBase ?? word.start
                moveBase = base
                onMove(base + Double(g.translation.width) * secondsPerPoint)
            }
            .onEnded { _ in moveBase = nil }
    }

    private var stretchHandle: some View {
        Rectangle()
            .fill(Color.primary.opacity(isSelected ? 0.35 : 0.001))
            .frame(width: 6, height: height)
            .contentShape(Rectangle())
            .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { g in
                    let base = stretchBase ?? word.end
                    stretchBase = base
                    onStretch(base + Double(g.translation.width) * secondsPerPoint)
                }
                .onEnded { _ in stretchBase = nil })
            .help("Drag to make “\(word.text)” longer or shorter")
            .accessibilityHidden(true)
    }
}

// MARK: - Row drawings

/// The faint beat grid behind every row (bar lines stronger).
struct RowBackground: View {
    let grid: [LineLayout.GridLine]
    var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 4), with: .color(Color.primary.opacity(0.035)))
            for g in grid {
                let x = g.x * Double(size.width)
                let rect = CGRect(x: x, y: 0, width: g.strong ? 1 : 0.5, height: Double(size.height))
                ctx.fill(Path(rect), with: .color(Color.primary.opacity(g.strong ? 0.22 : 0.08)))
            }
        }
        .allowsHitTesting(false)
    }
}

/// A bar per word showing how high it is sung.
struct MelodyRow: View {
    let words: [LineWord]
    let frames: [LineLayout.WordFrame]
    let color: Color
    var body: some View {
        let main = words.filter { !$0.adlib }
        Canvas { ctx, size in
            let h = Double(size.height)
            for (k, w) in main.enumerated() where k < frames.count {
                let f = frames[k]
                let y = (1 - w.level) * (h - 4) + 2
                let rect = CGRect(x: f.x, y: y - 1.5, width: max(3, f.width), height: 3)
                let c = w.hasNote ? color : Color.secondary.opacity(0.6)
                ctx.fill(Path(roundedRect: rect, cornerRadius: 1.5), with: .color(c))
            }
        }
        .allowsHitTesting(false)
    }
}

/// Kick (bottom, amber), snare (middle, pink) and hi-hat (top, grey ticks).
struct DrumsRow: View {
    let dots: [LineLayout.Dot]
    var body: some View {
        Canvas { ctx, size in
            let w = Double(size.width), h = Double(size.height)
            for d in dots {
                let x = d.x * w
                let r = 1.5 + 2 * min(1, max(0, d.level))
                switch d.kind {
                case "kick":
                    ctx.fill(Path(ellipseIn: CGRect(x: x - r, y: h - 4 - r, width: 2 * r, height: 2 * r)), with: .color(Theme.accent))
                case "snare":
                    ctx.fill(Path(ellipseIn: CGRect(x: x - r, y: h / 2 - r, width: 2 * r, height: 2 * r)), with: .color(Color.pink))
                default:
                    ctx.fill(Path(CGRect(x: x - 0.5, y: 2, width: 1, height: 3 + 2 * d.level)), with: .color(Color.secondary))
                }
            }
        }
        .allowsHitTesting(false)
    }
}

/// Bass notes as purple bars, higher = a higher note.
struct BassRow: View {
    let bars: [LineLayout.Bar]
    var body: some View {
        Canvas { ctx, size in
            let w = Double(size.width), h = Double(size.height)
            for b in bars {
                let y = (1 - b.level) * (h - 4) + 2
                let rect = CGRect(x: b.x0 * w, y: y - 2, width: max(3, (b.x1 - b.x0) * w), height: 4)
                ctx.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(Color.purple.opacity(0.85)))
            }
        }
        .allowsHitTesting(false)
    }
}

/// The music's level as a mirrored waveform.
struct MusicRow: View {
    let levels: [Double]
    var body: some View {
        Canvas { ctx, size in
            guard !levels.isEmpty else { return }
            let w = Double(size.width), h = Double(size.height)
            let col = w / Double(levels.count)
            var path = Path()
            for (k, v) in levels.enumerated() {
                let bar = max(1, v * (h - 2))
                path.addRect(CGRect(x: Double(k) * col, y: (h - bar) / 2, width: max(1, col - 1), height: bar))
            }
            ctx.fill(path, with: .color(Color.teal.opacity(0.8)))
        }
        .allowsHitTesting(false)
    }
}
