import SwiftUI

/// Step 1: paste lyrics. The AI suggests sections ("Make lines 4–11 the chorus?") and nothing
/// changes until you tap Accept.
struct LyricBuilderView: View {
    @Bindable var song: Song
    var onNext: () -> Void

    @State private var suggestions: [SectionSuggestion] = []
    @State private var source = ""
    @State private var aiThinking = false
    @State private var note: String?
    /// "[x2]" markers are written out as you type; Undo brings the marker back and stops that here.
    @State private var autoExpand = true
    @State private var beforeExpand: String?
    /// The lyrics from before the last Accept (and what Accept made), so Accept can be taken back.
    @State private var acceptUndo: (before: String, after: String)?
    @State private var suggestTask: Task<Void, Never>?
    @State private var lastSuggestedText = ""
    @State private var tab = Tab.sections

    enum Tab: String, CaseIterable { case sections = "Sections", flow = "Flow & rhyme" }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                SectionTitle(title: "Lyrics", subtitle: "Paste or type your lyrics. One line per line. Blank lines are fine.")
                LyricTextView(text: $song.file.lyrics)
                    .padding(4)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary))
                    .overlay(alignment: .topLeading) {
                        if song.file.lyrics.isEmpty {
                            Text("Paste lyrics here…").foregroundStyle(.tertiary).padding(.leading, 56).padding(.top, 12)
                                .allowsHitTesting(false)
                        }
                    }
                Text(song.file.stats.summary)
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
                    .help("The length is a rough guess from the word count\(song.file.bpm.map { " and \(Int($0)) BPM" } ?? "").")
                LyricChatBar(song: song)
            }
            .padding(20)

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                Picker("", selection: $tab) {
                    ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden()
                if tab == .flow {
                    PolishPanel(song: song)
                } else {
                    sectionsPanel
                }
                Divider()
                Button(action: onNext) {
                    Label("Next: make the beat", systemImage: "arrow.right")
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.large).buttonStyle(.filled)
                .disabled(song.file.lyricLines.isEmpty)
                .help(song.file.lyricLines.isEmpty ? "Add some lyrics first" : "Go to the beat step")
            }
            .padding(20)
            .frame(width: 320)
        }
        .onAppear { if !song.file.lyricLines.isEmpty { runSuggestions(force: false) } }
        .onChange(of: song.file.lyrics) { old, new in
            if let u = acceptUndo, u.after != new { acceptUndo = nil }   // edited since: nothing left to take back
            // "[x2]" / "(x3)" / "[Chorus x2]": written out right away, so you see exactly what gets sung
            let expanded = autoExpand ? LyricFile.expandRepeats(new, bare: new.count - old.count > 40) : new
            if expanded != new {
                beforeExpand = new
                song.file.lyrics = expanded
                note = "Wrote out the repeats so the AI sings them and the word finder expects them."
                return
            }
            // A paste (big jump in length) suggests right away; typing waits for a pause.
            let pasted = new.count - old.count > 40
            runSuggestions(force: false, delay: pasted ? 0.3 : 2.5)
        }
        .onDisappear { suggestTask?.cancel() }
    }

    /// The AI's section suggestions, tap to accept.
    @ViewBuilder private var sectionsPanel: some View {
        HStack {
            SectionTitle(title: "Suggestions")
            Spacer()
            if aiThinking {
                ProgressView().controlSize(.small)
                Text("AI is reading…").font(.caption).foregroundStyle(.secondary)
            } else {
                Button("Suggest again") { runSuggestions(force: true) }
                    .buttonStyle(.link).disabled(song.file.lyricLines.count < 4)
            }
        }
        if let note {
            HStack {
                Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let before = beforeExpand {
                    Button("Undo") {
                        autoExpand = false
                        song.file.lyrics = before
                        beforeExpand = nil
                        self.note = "Kept the marker as you typed it (the AI still repeats it when it sings)."
                    }
                    .controlSize(.small)
                } else if let u = acceptUndo, u.after == song.file.lyrics {
                    Button("Undo") {
                        song.file.lyrics = u.before
                        acceptUndo = nil
                        self.note = "Took that back."
                    }
                    .controlSize(.small)
                    .help("Put the lyrics back the way they were before you accepted")
                }
            }
        }
        ScrollView {
            LazyVStack(spacing: 8) {
                ForEach(Array(suggestions.enumerated()), id: \.element.id) { i, s in
                    SuggestionCard(s: s, isFirst: i == 0) { accept(s) } dismiss: { suggestions.removeAll { $0 == s } }
                }
                if suggestions.isEmpty && !aiThinking {
                    SuggestionsEmptyState(
                        text: song.file.lyricLines.count < 4
                            ? "Paste your lyrics and I'll suggest where the chorus and verses are."
                            : isFullyTagged ? "Every line already has a section." : "No suggestions right now.",
                        systemImage: song.file.lyricLines.count < 4 ? "text.append" : "checkmark.seal")
                }
            }
        }
        if suggestions.count > 1 {
            Button("Accept all \(suggestions.count)") { acceptAll() }
                .buttonStyle(.bordered).controlSize(.large)
                .frame(maxWidth: .infinity)
        }
    }

    private func acceptAll() {
        let before = song.file.lyrics
        let all = suggestions
        all.forEach { accept($0, remember: false) }
        if song.file.lyrics != before {
            acceptUndo = (before, song.file.lyrics)
            note = "Added \(all.count) section tags."
        }
    }

    private func accept(_ s: SectionSuggestion, remember: Bool = true) {
        let lines = song.file.lyricLines
        // Lines may have moved since the suggestion was made: only apply if it still matches.
        guard s.start < lines.count, lines[s.start] == s.first_line else {
            note = "Your lyrics changed since that suggestion, so I skipped it."
            suggestions.removeAll { $0 == s }
            return
        }
        let before = song.file.lyrics
        song.file.applySection(s.section, startingAt: s.start)
        suggestions.removeAll { $0 == s }
        lastSuggestedText = song.file.lyrics  // our own edit shouldn't trigger new suggestions
        if remember {
            acceptUndo = (before, song.file.lyrics)
            note = "Added [\(s.section)]."
        }
    }

    private func runSuggestions(force: Bool, delay: Double = 0) {
        let text = song.file.lyrics
        guard force || text != lastSuggestedText else { return }
        suggestTask?.cancel()
        guard song.file.lyricLines.count >= 4 else { suggestions = []; aiThinking = false; return }
        suggestTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            aiThinking = false   // an older, cancelled pass may have left this on
            lastSuggestedText = text
            note = nil
            // Instant pass first, then the AI pass refines it.
            if let fast = try? await Suggester.suggest(lyrics: text, fast: true), !Task.isCancelled {
                suggestions = filterAlreadyTagged(fast.items)
            }
            // The AI pass loads a ~3 GB model; skip it when the song is already fully tagged.
            guard force || !isFullyTagged else { return }
            aiThinking = true
            defer { if !Task.isCancelled { aiThinking = false } }
            do {
                let ai = try await Suggester.suggest(lyrics: text, fast: false)
                guard !Task.isCancelled, song.file.lyrics == text else { return }
                suggestions = filterAlreadyTagged(ai.items)
                source = ai.source
            } catch EngineError.busy {
                note = "The AI is waiting for a render to finish, so these come from the repeat finder."
            } catch {
                if !Task.isCancelled { note = "The AI couldn't run, so these come from the repeat finder only." }
            }
        }
    }

    /// Lyric-line index -> the tag directly above it, for lines that start a tagged section.
    private var tagsAbove: [Int: String] {
        var tagAbove: [Int: String] = [:]
        var idx = -1
        var pendingTag: String?
        for line in song.file.lyrics.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            if LyricFile.isTag(line) { pendingTag = String(line.trimmingCharacters(in: .whitespaces).dropFirst().dropLast()); continue }
            idx += 1
            if let t = pendingTag { tagAbove[idx] = t; pendingTag = nil }
        }
        return tagAbove
    }

    /// Sections the user already tagged are theirs: never suggest retagging a line that has a
    /// tag, or a span that runs across one.
    private func filterAlreadyTagged(_ items: [SectionSuggestion]) -> [SectionSuggestion] {
        let tagged = tagsAbove
        return items.filter { s in !(s.start...s.end).contains { tagged[$0] != nil } }
    }

    /// Fully tagged from the first line on: nothing left to suggest unless asked.
    private var isFullyTagged: Bool { tagsAbove[0] != nil }
}

private struct SuggestionCard: View {
    let s: SectionSuggestion
    var isFirst = false
    var accept: () -> Void
    var dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 6) {
                Text(s.question).font(.callout.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Badge(text: s.section, color: Theme.sectionColor(s.section))
                Button(action: dismiss) { Image(systemName: "xmark") }
                    .buttonStyle(.borderless).foregroundStyle(.secondary).help("Not now")
            }
            Text("“\(s.first_line)”").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            if s.end > s.start {
                Text("…").font(.caption).foregroundStyle(.tertiary)
                Text("“\(s.last_line)”").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            if !s.reason.isEmpty { Text(s.reason).font(.caption).foregroundStyle(.tertiary).lineLimit(2) }
            acceptButton
        }
        .card(padding: 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var acceptButton: some View {
        let b = Button(action: accept) { Text("Accept").frame(minWidth: 56) }
            .buttonStyle(.filled).controlSize(.small)
        if isFirst {
            // Return accepts the top card (a text editor that has focus keeps its own Return)
            b.keyboardShortcut(.defaultAction).help("Add this section tag (Return)")
        } else {
            b.help("Add this section tag")
        }
    }
}

/// Shown when there is nothing to suggest: a soft gradient tile and one plain sentence.
private struct SuggestionsEmptyState: View {
    let text: String
    let systemImage: String
    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                LinearGradient(colors: [Theme.accent.opacity(0.85), .pink.opacity(0.7), .purple.opacity(0.7)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: systemImage).font(.system(size: 26, weight: .semibold)).foregroundStyle(.white.opacity(0.95))
            }
            .frame(width: 64, height: 64)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            Text(text).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 18).padding(.horizontal, 10)
    }
}
