import Foundation

/// Pure layout for the line-by-line Edit page: where each lyric line's card starts and ends, how
/// time maps across a card, the beat grid lines, the word blocks, the melody heights and the
/// clipped drum / bass / level data. No views, so every rule here is unit-tested.
enum LineLayout {
    /// The stretch of song one line card shows (whole bars around the line when there is a tempo).
    struct CardSpan: Equatable {
        var start: Double
        var end: Double
        /// First and last bar shown (0-based, as in the grid), nil without a tempo.
        var firstBar: Int?
        var lastBar: Int?

        var length: Double { max(1e-6, end - start) }

        /// 0…1 across the card (clamped).
        func fraction(_ t: Double) -> Double { min(1, max(0, (t - start) / length)) }

        /// Time at a fraction across the card.
        func time(at fraction: Double) -> Double { start + fraction * length }

        func contains(_ t: Double) -> Bool { t >= start && t < end }

        /// "bars 9–10" (1-based, as a musician counts), or the seconds without a tempo.
        var label: String {
            if let a = firstBar, let b = lastBar {
                let first = max(1, a + 1), last = max(1, b + 1)
                return first == last ? "bar \(first)" : "bars \(first)–\(last)"
            }
            return "\(LineLayout.clock(start))–\(LineLayout.clock(end))"
        }
    }

    /// Padding around a line when there is no beat grid (seconds).
    static let looseLead = 0.35

    /// The card span for a line sung from `lineStart` to `lineEnd`: whole bars around it, from the
    /// bar the line starts in to the bar it ends in. Without a grid, the line padded a little.
    static func cardSpan(lineStart: Double, lineEnd: Double, grid: BeatGrid?, duration: Double? = nil) -> CardSpan {
        let a = min(lineStart, lineEnd), b = max(lineStart, lineEnd)
        guard let g = grid, g.beat > 0 else {
            let pad = max(looseLead, (b - a) * 0.06)
            var s = a - pad, e = b + pad
            s = max(0, s)
            if let duration, duration > 0 { e = min(max(e, s + 0.5), max(duration, s + 0.5)) }
            if e - s < 0.5 { e = s + 0.5 }
            return CardSpan(start: s, end: e, firstBar: nil, lastBar: nil)
        }
        let first = g.barIndex(at: a + 1e-6)
        // a line that ends exactly on a bar line does not take the next bar
        var last = g.barIndex(at: b - 1e-6)
        if last < first { last = first }
        return CardSpan(start: g.barStart(first), end: g.barStart(last + 1), firstBar: first, lastBar: last)
    }

    /// Bar and beat of a time, as shown in the panel: "bar 12 · 2.75" (both 1-based; the beat may be fractional).
    static func barBeat(_ t: Double, grid: BeatGrid) -> (bar: Int, beat: Double) {
        let b = grid.barIndex(at: t + 1e-9)
        let into = (t - grid.barStart(b)) / grid.beat
        return (b + 1, into + 1)
    }

    static func barBeatLabel(_ t: Double, grid: BeatGrid?) -> String {
        guard let grid else { return String(format: "%.2f s", t) }
        let p = barBeat(t, grid: grid)
        var beat = String(format: "%.2f", (p.beat * 100).rounded() / 100)
        while beat.hasSuffix("0") { beat.removeLast() }
        if beat.hasSuffix(".") { beat.removeLast() }
        return "bar \(p.bar) · \(beat)"
    }

    /// Snap a time onto the nearest 1/`division` of a beat (4 = sixteenth notes).
    static func snap(_ t: Double, grid: BeatGrid?, division: Int = 4) -> Double {
        guard let g = grid, g.beat > 0, division > 0 else { return t }
        let step = g.beat / Double(division)
        return g.beatPhase + ((t - g.beatPhase) / step).rounded() * step
    }

    /// The nudge step: one sixteenth note with a tempo, else 10 ms.
    static func nudgeStep(grid: BeatGrid?) -> Double {
        guard let g = grid, g.beat > 0 else { return 0.01 }
        return g.beat / 4
    }

    // MARK: Grid

    struct GridLine: Equatable {
        var x: Double        // 0…1 across the card
        var strong: Bool     // a bar line
    }

    /// Beat lines inside the card (bar lines strong). None without a tempo.
    static func gridLines(_ span: CardSpan, grid: BeatGrid?) -> [GridLine] {
        guard let g = grid, g.beat > 0 else { return [] }
        let k0 = Int(((span.start - g.beatPhase) / g.beat - 1e-6).rounded(.up))
        var out: [GridLine] = []
        var k = k0
        while out.count < 400 {
            let t = g.beatPhase + Double(k) * g.beat
            if t > span.end + 1e-6 { break }
            if t >= span.start - 1e-6 {
                let intoBar = (t - g.barPhase) / g.bar
                let strong = abs(intoBar - intoBar.rounded()) < 1e-3
                out.append(GridLine(x: span.fraction(t), strong: strong))
            }
            k += 1
        }
        return out
    }

    // MARK: Words

    struct WordFrame: Equatable {
        var x: Double        // points from the card's left edge
        var width: Double
        var maxX: Double { x + width }
    }

    /// Word blocks across a card `width` points wide: each starts where it is sung and is as long
    /// as it is sung, but at least `minWidth` so short words stay readable. Blocks never overlap:
    /// a block that would run into the next one nudges it along (and everything is pulled back in
    /// from the right edge). If the words can't all fit at `minWidth`, they share the width.
    /// Returns one frame per item, in the order given.
    static func wordFrames(_ items: [(start: Double, end: Double)], span: CardSpan, width: Double,
                           minWidth: Double = 28, gap: Double = 2) -> [WordFrame] {
        let n = items.count
        guard n > 0, width > 0 else { return Array(repeating: WordFrame(x: 0, width: 0), count: n) }
        let order = items.indices.sorted { (items[$0].start, $0) < (items[$1].start, $1) }
        var x: [Double] = order.map { span.fraction(items[$0].start) * width }
        var w: [Double] = order.map { i in
            let natural = (span.fraction(items[i].end) - span.fraction(items[i].start)) * width
            return max(minWidth, natural)
        }
        let gaps = gap * Double(n - 1)
        let total = w.reduce(0, +) + gaps
        if total > width {
            let room = max(0, width - gaps)
            let sum = w.reduce(0, +)
            let f = sum > 0 ? room / sum : 0
            w = w.map { $0 * f }
        }
        // push right so nothing overlaps…
        if n > 1 {
            for k in 1..<n { x[k] = max(x[k], x[k - 1] + w[k - 1] + gap) }
        }
        // …then pull back in from the right edge
        if x[n - 1] + w[n - 1] > width { x[n - 1] = width - w[n - 1] }
        if n > 1 {
            for k in stride(from: n - 2, through: 0, by: -1) {
                x[k] = min(x[k], x[k + 1] - gap - w[k])
            }
        }
        for k in 0..<n { x[k] = max(0, x[k]) }
        var out = Array(repeating: WordFrame(x: 0, width: 0), count: n)
        for (k, i) in order.enumerated() { out[i] = WordFrame(x: x[k], width: w[k]) }
        return out
    }

    // MARK: Melody

    /// The note under a word from the sung melody pieces (weighted by how long each overlaps it),
    /// for files whose words don't carry their own note yet.
    static func note(start: Double, end: Double, melody: [TrackRows.Note]) -> Double? {
        var sum = 0.0, weight = 0.0
        for m in melody where m.end > start && m.start < end {
            let o = min(m.end, end) - max(m.start, start)
            if o > 0 { sum += m.midi * o; weight += o }
        }
        return weight > 0 ? sum / weight : nil
    }

    /// Smallest note range a line is drawn over (semitones), so a tiny wiggle doesn't look like a leap.
    static let minNoteRange = 5.0

    /// Bar heights 0.1…0.9 for notes, relative to this line's own lowest and highest note.
    /// A word with no note (rapped or unclear) sits on the middle line (0.5).
    static func melodyLevels(_ notes: [Double?]) -> [Double] {
        let have = notes.compactMap { $0 }
        guard let lo = have.min(), let hi = have.max() else { return notes.map { _ in 0.5 } }
        let range = max(hi - lo, minNoteRange)
        let mid = (hi + lo) / 2
        return notes.map { n in
            guard let n else { return 0.5 }
            return min(0.9, max(0.1, 0.5 + (n - mid) / range * 0.8))
        }
    }

    /// "C#3" for a MIDI note number (60 = C4, middle C).
    static func noteName(_ midi: Double) -> String {
        let names = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
        let n = Int(midi.rounded())
        let pc = ((n % 12) + 12) % 12
        let octave = Int((Double(n) / 12).rounded(.down)) - 1
        return "\(names[pc])\(octave)"
    }

    /// "rapped" or "sung" for a group of words, when the file says which words have a note at all.
    static func delivery(_ notes: [Double?]) -> String? {
        guard !notes.isEmpty else { return nil }
        let pitched = notes.filter { $0 != nil }.count
        return Double(pitched) >= Double(notes.count) * 0.5 ? "sung" : "rapped"
    }

    // MARK: Rows

    struct Dot: Equatable {
        var x: Double        // 0…1
        var kind: String     // kick, snare, hat
        var level: Double
    }

    /// Drum hits inside the card, at most `maxDots` (the loudest hit of each kind wins a crowded spot).
    static func drumDots(_ hits: [TrackRows.Hit], span: CardSpan, maxDots: Int = 120) -> [Dot] {
        let inside = hits.filter { span.contains($0.t) }
        guard !inside.isEmpty else { return [] }
        let kinds = Set(inside.map(\.kind)).count
        let buckets = max(1, maxDots / max(1, kinds))
        if inside.count <= maxDots {
            return inside.map { Dot(x: span.fraction($0.t), kind: $0.kind, level: $0.level) }
        }
        var best: [String: TrackRows.Hit] = [:]
        for h in inside {
            let b = min(buckets - 1, Int(span.fraction(h.t) * Double(buckets)))
            let key = "\(h.kind)#\(b)"
            if let old = best[key], old.level >= h.level { continue }
            best[key] = h
        }
        return best.values.sorted { $0.t < $1.t }.map { Dot(x: span.fraction($0.t), kind: $0.kind, level: $0.level) }
    }

    struct Bar: Equatable {
        var x0: Double       // 0…1
        var x1: Double
        var level: Double    // 0.1…0.9 (height)
    }

    /// Bass notes inside the card, clipped to its edges, heights relative to the notes shown.
    static func bassBars(_ notes: [TrackRows.Note], span: CardSpan) -> [Bar] {
        let inside = notes.filter { $0.end > span.start && $0.start < span.end }
        let levels = melodyLevels(inside.map { Optional($0.midi) })
        var out: [Bar] = []
        for (k, n) in inside.enumerated() {
            out.append(Bar(x0: span.fraction(n.start), x1: span.fraction(n.end), level: levels[k]))
        }
        return out
    }

    /// A track's level across the card in `count` columns (each the loudest sample it covers).
    static func envelope(_ samples: [Double], hop: Double, span: CardSpan, count: Int) -> [Double] {
        guard count > 0, hop > 0, !samples.isEmpty else { return [] }
        var out = [Double](repeating: 0, count: count)
        let per = span.length / Double(count)
        for c in 0..<count {
            let t0 = span.start + Double(c) * per
            let t1 = t0 + per
            let a = max(0, Int((t0 / hop).rounded(.down)))
            let b = min(samples.count - 1, max(a, Int((t1 / hop).rounded(.up)) - 1))
            guard a < samples.count else { break }
            var m = 0.0
            for k in a...b { m = max(m, samples[k]) }
            out[c] = min(1, max(0, m))
        }
        return out
    }

    /// A time range clipped to the card, as 0…1 fractions (nil when it is outside the card).
    static func clip(_ a: Double, _ b: Double, span: CardSpan) -> (x0: Double, x1: Double)? {
        guard b > span.start, a < span.end else { return nil }
        return (span.fraction(a), span.fraction(b))
    }

    // MARK: Helpers

    static func clock(_ t: Double) -> String {
        let s = max(0, t)
        return String(format: "%d:%04.1f", Int(s) / 60, s.truncatingRemainder(dividingBy: 60))
    }

    /// Which line is playing: the line of the last word that has started, while inside its card.
    static func playingLine(at t: Double, lines: [(id: Int, span: CardSpan)]) -> Int? {
        var found: Int?
        for l in lines where l.span.start <= t {
            if t < l.span.end { found = l.id }
        }
        return found
    }
}
