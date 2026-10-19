import AppKit
import SwiftUI

/// The current line, big, with the sung word lit up. In a pause it shows the *next* line with
/// three dots in front that fill up as the pause runs out (like Apple Music's lyrics).
struct KaraokeLine: View {
    let timing: WordTiming
    let spans: [WordEdits.Span]
    let time: Double?
    let current: Int?
    let selected: Int?

    /// Which line to show, and how far through the pause before it we are (nil = not in a pause).
    static func focus(spans: [WordEdits.Span], lines: [Int], time: Double?, current: Int?, selected: Int?) -> (line: Int, pause: Double?) {
        if let c = current { return (lines[c], nil) }
        if let t = time, !spans.isEmpty {
            let next = spans.firstIndex { $0.start > t } ?? (spans.count - 1)
            let prevEnd = next > 0 ? spans[next - 1].end : 0
            let gap = spans[next].start - prevEnd
            // a short gap between words of the same line is not a pause: keep showing that line
            if next > 0 && (lines[next] == lines[next - 1] || gap < 0.6) && t < spans[next].start {
                return (lines[next - 1], nil)
            }
            let p = gap > 0 ? min(1, max(0, (t - prevEnd) / gap)) : 1
            return (lines[next], t < spans[next].start ? p : nil)
        }
        if let s = selected { return (lines[s], nil) }
        return (lines.first ?? 0, nil)
    }

    var body: some View {
        let (line, pause) = Self.focus(spans: spans, lines: timing.words.map(\.line), time: time, current: current, selected: selected)
        let idx = timing.words.indices.filter { timing.words[$0].line == line && timing.words[$0].isShown }
        let text = idx.reduce(Text("")) { acc, i in
            let ad = timing.words[i].isAdlib
            let shown = timing.words[i].displayText
            let w = ad ? Text(shown + " ").italic() : Text(shown + " ")
            if i == current { return acc + w.foregroundColor(Theme.accent).bold() }
            if i == selected && time == nil { return acc + w.underline() }
            let sung = current.map { i < $0 } ?? false
            return acc + w.foregroundColor(sung ? .primary : .secondary)
        }
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("L\(line + 1)").font(.caption.weight(.semibold)).foregroundStyle(.secondary).frame(width: 34, alignment: .leading)
            if let pause { PauseDots(progress: pause) }
            text.font(.title3).lineLimit(2)
            Spacer()
        }
        .card(padding: 12)
        .animation(.easeOut(duration: 0.15), value: line)
    }
}

/// ● ● ● that light up one by one as a pause runs out.
private struct PauseDots: View {
    let progress: Double
    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<3) { k in
                let lit = min(1, max(0, progress * 3 - Double(k)))
                Circle().fill(Theme.accent.opacity(0.25 + 0.75 * lit))
                    .frame(width: 9, height: 9)
                    .scaleEffect(0.8 + 0.25 * lit)
            }
        }
        .animation(.linear(duration: 0.1), value: progress)
    }
}

struct WordBlock: View, Equatable {
    enum Edge { case start, end }
    let word: String
    let span: WordEdits.Span
    let pps: Double
    let isCurrent: Bool
    let isSelected: Bool
    let isChanged: Bool
    let isGuess: Bool
    var isAdlib: Bool = false
    var isExtra: Bool = false
    var isSkipped: Bool = false
    var isHeardDifferent: Bool = false
    var heard: String? = nil
    var onTap: () -> Void
    var onResize: (Edge, Double) -> Void

    @State private var dragBase: Double?

    /// Closures are ignored: a block redraws only when what it shows changes (one tick touches two blocks).
    static func == (a: WordBlock, b: WordBlock) -> Bool {
        a.word == b.word && a.span == b.span && a.pps == b.pps && a.isCurrent == b.isCurrent
            && a.isSelected == b.isSelected && a.isChanged == b.isChanged && a.isGuess == b.isGuess
            && a.isAdlib == b.isAdlib && a.isExtra == b.isExtra && a.isSkipped == b.isSkipped
            && a.isHeardDifferent == b.isHeardDifferent && a.heard == b.heard
    }

    var body: some View {
        let w = max(4, (span.end - span.start) * pps)
        let shape = RoundedRectangle(cornerRadius: min(6, w / 2), style: .continuous)
        ZStack(alignment: .leading) {
            shape.fill(fill)
                .overlay(outline(shape))
                .overlay(alignment: .topTrailing) {   // a dot: the AI sang something else here
                    if isHeardDifferent && !isExtra && !isSkipped { Circle().fill(.orange).frame(width: 5, height: 5).padding(2) }
                }
            Text(isExtra ? "+" + word : word).font(.caption).lineLimit(1).padding(.horizontal, 4)
                .strikethrough(isSkipped)
                .foregroundStyle(isCurrent ? AnyShapeStyle(Color.black.opacity(0.85))
                                 : (isGuess || isSkipped ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary)))
                .frame(width: w, alignment: .leading).clipped()
            if isSelected {
                handle(.start).frame(width: 7).frame(maxWidth: .infinity, alignment: .leading)
                handle(.end).frame(width: 7).frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .frame(width: w, height: isAdlib ? 18 : 30)
        .offset(x: span.start * pps, y: isAdlib ? 100 : 118)   // ad-libs ride just above the main line
        .onTapGesture(perform: onTap)
        .opacity(isSkipped ? 0.6 : 1)
        .help(tooltip)
    }

    private var tooltip: String {
        let len = String(format: "%.2f", span.end - span.start)
        let times = "\(Self.stamp(span.start)) – \(Self.stamp(span.end))  (\(len) s)"
        var lines = ["“\(word)”  \(times)"]
        if isSkipped { lines.append("In your lyrics, but the AI didn't sing it") }
        else if isExtra { lines.append("The AI sang this; it isn't in your lyrics") }
        else if let heard, !heard.isEmpty { lines.append("Heard: “\(heard)”") }
        if isChanged { lines.append("You moved or stretched this word") }
        return lines.joined(separator: "\n")
    }

    static func stamp(_ t: Double) -> String { String(format: "%d:%05.2f", Int(t) / 60, t.truncatingRemainder(dividingBy: 60)) }

    private var fill: Color {
        if isCurrent { return Theme.accent.opacity(0.9) }
        if isChanged { return Theme.accent.opacity(0.5) }
        if isAdlib { return .purple.opacity(0.32) }
        if isExtra { return .green.opacity(0.3) }
        if isSkipped { return .red.opacity(0.1) }
        return isGuess ? Color.gray.opacity(0.22) : Theme.accent.opacity(0.26)
    }

    @ViewBuilder private func outline(_ shape: RoundedRectangle) -> some View {
        if isSelected { shape.strokeBorder(Color.primary, lineWidth: 2) }
        else if isSkipped { shape.strokeBorder(Color.red.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [3, 2])) }
        else if isExtra { shape.strokeBorder(Color.green.opacity(0.7), lineWidth: 1) }
        else if isChanged { shape.strokeBorder(Theme.accent, lineWidth: 1.5) }
    }

    private func handle(_ edge: Edge) -> some View {
        Capsule().fill(Color.primary.opacity(0.85))
            .padding(.vertical, 5)
            .contentShape(Rectangle())
            .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
            .gesture(DragGesture(minimumDistance: 1)
                .onChanged { g in
                    let base = dragBase ?? (edge == .end ? span.end : span.start)
                    dragBase = base
                    onResize(edge, base + g.translation.width / pps)
                }
                .onEnded { _ in dragBase = nil })
    }
}

/// The playhead's little triangle (pointing down onto the line).
struct PlayheadCap: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.midX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}

struct Waveform: View {
    let peaks: [Float]
    let step: Double
    let pps: Double
    var body: some View {
        Canvas { ctx, size in
            guard !peaks.isEmpty else { return }
            let mid = size.height / 2
            var path = Path()
            let px = step * pps
            let stride = max(1, Int(1 / max(px, 0.0001)))   // at most ~1 bar per pixel
            var k = 0
            while k < peaks.count {
                let x = Double(k) * px
                let h = Double(peaks[k...min(peaks.count - 1, k + stride - 1)].max() ?? 0) * mid * 0.95
                path.addRect(CGRect(x: x, y: mid - h, width: max(1, px * Double(stride) - 0.5), height: max(1, 2 * h)))
                k += stride
            }
            ctx.fill(path, with: .color(Theme.accent.opacity(0.7)))
        }
    }
}

struct TimeRuler: View {
    let duration: Double
    let pps: Double
    var body: some View {
        Canvas { ctx, size in
            let every: Double = pps > 200 ? 1 : (pps > 80 ? 5 : 10)
            var t = 0.0
            while t <= duration {
                let x = t * pps
                ctx.fill(Path(CGRect(x: x, y: 10, width: 1, height: 6)), with: .color(.secondary))
                ctx.draw(Text(String(format: "%d:%02d", Int(t) / 60, Int(t) % 60)).font(.caption2).foregroundColor(.secondary),
                         at: CGPoint(x: x + 2, y: 4), anchor: .leading)
                t += every
            }
        }
    }
}
