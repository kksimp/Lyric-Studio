import SwiftUI

/// The right-hand panel of the line page: the selected word (where it starts, how long, its note,
/// whether its timing is sure) and the takes of its line.
struct LineInspector: View {
    struct WordInfo: Equatable {
        let index: Int
        let text: String
        let line: Int
        let start: Double
        let end: Double
        let note: Double?
        let confirmed: Bool
        let locked: Bool
        let changed: Bool
    }

    let word: WordInfo?
    /// The line whose takes are shown (the selected word's line, or a line you picked).
    let line: Int?
    let entry: LineTakes.Entry?
    let grid: BeatGrid?
    /// A timing save or a take switch is running.
    let busy: Bool
    var nudgeStart: (Double) -> Void
    var nudgeLength: (Double) -> Void
    var confirm: () -> Void
    var shiftTiming: (Double) -> Void
    var singWord: () -> Void
    var addEffect: () -> Void
    var pickTake: (String) -> Void

    var step: Double { LineLayout.nudgeStep(grid: grid) }
    var stepName: String { grid == nil ? "10 ms" : "a sixteenth note" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let word {
                    wordSection(word)
                } else {
                    Text("Click a word to see and change it here. Click a line to open it.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if let line {
                    Divider()
                    takesSection(line)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).fill(Color.primary.opacity(0.035)))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(Color.primary.opacity(0.06)))
    }

    // MARK: Word

    private func wordSection(_ w: WordInfo) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("SELECTED WORD · L\(w.line + 1)").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            Text(w.text).font(.title.weight(.bold)).lineLimit(2)
            stepRow("Starts", LineLayout.barBeatLabel(w.start, grid: grid),
                    minus: { nudgeStart(-step) }, plus: { nudgeStart(step) },
                    help: "Move the word earlier or later by \(stepName). The words after it make room.")
            stepRow("Length", String(format: "%.2f s", w.end - w.start),
                    minus: { nudgeLength(-step) }, plus: { nudgeLength(step) },
                    help: "Make the word shorter or longer by \(stepName).")
            HStack {
                Text("Note").foregroundStyle(.secondary)
                Spacer()
                Text(w.note.map { LineLayout.noteName($0) } ?? "Spoken")
                    .font(.callout.weight(.semibold).monospacedDigit())
                    .help(w.note == nil ? "No clear note: this word is rapped or spoken." : "The note this word is sung on.")
            }
            .font(.callout)
            if w.changed {
                Text("You moved or stretched this word. Hear the mix to listen to it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            timingStatus(w)
            Button { singWord() } label: { Text("Sing this word again").frame(maxWidth: .infinity) }
                .help("Sing just this word again (only the voice changes)")
            Button { addEffect() } label: { Text("Add an effect to this word").frame(maxWidth: .infinity) }
                .help("Echo, reverb, stutter and more, on this word")
        }
        .controlSize(.regular)
    }

    private func stepRow(_ title: String, _ value: String, minus: @escaping () -> Void, plus: @escaping () -> Void,
                         help: String) -> some View {
        HStack(spacing: 8) {
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Button(action: minus) { Image(systemName: "minus").frame(width: 14) }
                .accessibilityLabel("\(title): less")
            Text(value).font(.callout.weight(.semibold).monospacedDigit()).frame(minWidth: 78)
            Button(action: plus) { Image(systemName: "plus").frame(width: 14) }
                .accessibilityLabel("\(title): more")
        }
        .font(.callout)
        .buttonStyle(.bordered)
        .controlSize(.small)
        .help(help)
    }

    @ViewBuilder private func timingStatus(_ w: WordInfo) -> some View {
        if w.locked {
            Label("Timing confirmed and locked", systemImage: "lock.fill").font(.callout).foregroundStyle(.green)
        } else if w.confirmed {
            Label("Timing looks right", systemImage: "checkmark.circle").font(.callout).foregroundStyle(.green)
        } else {
            Label("Not sure about this word", systemImage: "questionmark.circle").font(.callout).foregroundStyle(.yellow)
        }
        if !w.locked {
            Button { confirm() } label: { Text("Confirm timing").frame(maxWidth: .infinity) }
                .disabled(busy)
                .help("The word lights up at the right moment: lock its timing so nothing moves it later")
        }
        HStack(spacing: 6) {
            Text("Lights up").font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Button { shiftTiming(-0.01) } label: { Text("Earlier") }
                .help("The word lights up too late: move its highlight 10 ms earlier (the sound stays). Saves and locks it.")
            Button { shiftTiming(0.01) } label: { Text("Later") }
                .help("The word lights up too early: move its highlight 10 ms later (the sound stays). Saves and locks it.")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(busy)
    }

    // MARK: Takes

    private func takesSection(_ line: Int) -> some View {
        let takes = entry?.listed ?? [LineTakes.Take(id: "original")]
        let active = entry?.active ?? "original"
        return VStack(alignment: .leading, spacing: 8) {
            Text("TAKES OF LINE \(line + 1)").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(Array(takes.enumerated()), id: \.element.id) { k, t in
                takeRow(t, number: k + 1, inUse: t.id == active)
            }
            Text("Only the vocal on this line changes. The beat under it is never touched.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func takeRow(_ t: LineTakes.Take, number: Int, inUse: Bool) -> some View {
        Button { if !inUse { pickTake(t.id) } } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(Self.title(t, number: number, inUse: inUse)).font(.callout.weight(.semibold))
                if let d = Self.detail(t) {
                    Text(d).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05)))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(inUse ? Theme.accent : Color.primary.opacity(0.08), lineWidth: inUse ? 1.5 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(busy || inUse)
        .help(inUse ? "This take plays now" : "Use this take for the line")
    }

    static func title(_ t: LineTakes.Take, number: Int, inUse: Bool) -> String {
        var s = "Take \(number)"
        if t.isOriginal { s += " (original)" }
        if inUse { s += " · in use" }
        return s
    }

    static func detail(_ t: LineTakes.Take) -> String? {
        var parts: [String] = []
        if let r = t.wordsRight, let n = t.words { parts.append("\(r) of \(n) words right") }
        if let s = t.score { parts.append("score \(Int((s * 100).rounded()))%") }
        return parts.isEmpty ? (t.isOriginal ? "As first sung" : nil) : parts.joined(separator: " · ")
    }
}
