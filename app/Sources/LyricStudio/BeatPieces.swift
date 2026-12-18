import AVFoundation
import SwiftUI

// MARK: - Pure logic (tested in BeatUITests)

enum BeatLogic {
    /// "Auto", then the 24 keys written the way the .lyric file and the engine read them.
    static let notes = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
    static let keys: [String] = ["major", "minor"].flatMap { mode in notes.map { "\($0) \(mode)" } }

    /// Preset song lengths in seconds (0 = Auto).
    static let lengths: [Int] = [0, 90, 120, 150, 180, 210, 240]
    static let customLength = -1

    static let tempoRange = 50...200

    /// The tempo as stored: 0 (Auto) or 50...200. Tapping the stepper just under the
    /// range from Auto jumps to 50, and just under 50 from a tempo drops back to Auto.
    static func normalizedTempo(_ new: Int, from old: Int) -> Int {
        if new <= 0 { return 0 }
        if new < tempoRange.lowerBound { return old == 0 ? tempoRange.lowerBound : 0 }
        return min(new, tempoRange.upperBound)
    }

    static func lengthLabel(_ seconds: Int) -> String {
        seconds <= 0 ? "Auto" : clockString(Double(seconds))
    }

    /// 90 -> "1:30", 0 -> "Auto"; a value that is not a preset is "Custom".
    static func lengthSelection(_ seconds: Int) -> Int {
        lengths.contains(seconds) ? seconds : customLength
    }

    // Style chips

    static func styleParts(_ style: String) -> [String] {
        style.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    static func hasStyle(_ style: String, _ phrase: String) -> Bool {
        styleParts(style).contains { $0.caseInsensitiveCompare(phrase) == .orderedSame }
    }

    /// Adds the phrase (comma-joined, no duplicates), or removes it when it is already there.
    static func toggleStyle(_ style: String, _ phrase: String) -> String {
        var parts = styleParts(style)
        if let i = parts.firstIndex(where: { $0.caseInsensitiveCompare(phrase) == .orderedSame }) {
            parts.remove(at: i)
        } else {
            parts.append(phrase)
        }
        return parts.joined(separator: ", ")
    }

    static let chipGroups: [(title: String, items: [String])] = [
        ("Genre", ["trap", "drill", "pop punk", "rock", "hip hop", "R&B", "country", "EDM", "lo-fi"]),
        ("Mood", ["dark", "hype", "sad", "summer", "chill", "aggressive", "dreamy"]),
        ("Sound", ["808s", "distorted guitar", "acoustic", "piano", "synth", "live drums", "strings"]),
    ]

    // Takes

    enum TakeKind: String { case draft = "Draft", final = "Final", edited = "Edited", voice = "Voice" }

    /// Draft / Final / Edited / Voice, from the take's file name ("Final 2026-10-17 20.15.00 + ... (AI blend)").
    static func kind(of name: String) -> TakeKind {
        let rest = name.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        let first = rest.first.map(String.init) ?? ""
        guard first == "Draft" || first == "Final" else { return .edited }
        guard let plus = name.range(of: " + ") else { return first == "Draft" ? .draft : .final }
        let tail = String(name[plus.upperBound...])
        // blends and layer renders name what was added ("... at 1.16.0", "(AI blend)", "layers")
        let editWords = ["(AI blend)", " at ", "layers", "baked", "edit", "mix", "re-sung"]
        if editWords.contains(where: { tail.localizedCaseInsensitiveContains($0) }) { return .edited }
        return .voice
    }

    /// What follows the "Final 2026-10-17 20.15.00" stamp, e.g. "+ bass drop at 1.16.0 (AI blend)".
    static func nameSuffix(_ name: String) -> String? {
        guard let r = name.range(of: #"^(Draft|Final) \d{4}-\d{2}-\d{2} \d{2}\.\d{2}\.\d{2}"#, options: .regularExpression) else {
            return name.hasPrefix("Draft") || name.hasPrefix("Final") ? nil : name
        }
        let s = name[r.upperBound...].trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? nil : s
    }

    /// "Today, 1:41 PM", "Yesterday, 9:05 AM", "Oct 17, 8:15 PM", "Oct 17, 2025".
    static func friendlyDate(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let time = date.formatted(.dateTime.hour().minute())
        if calendar.isDate(date, inSameDayAs: now) { return "Today, \(time)" }
        if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: y) {
            return "Yesterday, \(time)"
        }
        if calendar.isDate(date, equalTo: now, toGranularity: .year) {
            return "\(date.formatted(.dateTime.month(.abbreviated).day())), \(time)"
        }
        return date.formatted(.dateTime.month(.abbreviated).day().year())
    }

    /// "92 BPM · F# minor" from a take's .plan.json.
    static func planSummary(_ data: Data) -> String? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var parts: [String] = []
        if let b = (o["bpm"] as? NSNumber)?.doubleValue, b > 0 { parts.append("\(Int(b.rounded())) BPM") }
        if let k = (o["keyscale"] as? String)?.trimmingCharacters(in: .whitespaces), !k.isEmpty { parts.append(k) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Reduce samples to `count` peaks scaled 0...1 (loudest = 1).
    static func normalized(_ raw: [Float]) -> [Float] {
        let m = raw.max() ?? 0
        guard m > 0 else { return raw.map { _ in 0 } }
        return raw.map { sqrt($0 / m) }
    }
}

extension RenderMode {
    /// "Quick listen · about 3 min · 2.6 GB"
    var cardLine: String { detail + (self == .draft ? " · 2.6 GB" : " · 4.6 GB") }
    var icon: String { self == .draft ? "hare.fill" : "tortoise.fill" }
}

// MARK: - Waveform cache

struct TakeMeta: Equatable {
    var peaks: [Float]
    var duration: Double
    var plan: String?
}

/// Reads takes one at a time off the main thread (an 8 GB Mac shouldn't decode several at once).
private actor TakeReader {
    func read(_ url: URL, buckets: Int) -> TakeMeta? {
        guard let f = try? AVAudioFile(forReading: url), f.length > 0 else { return nil }
        let total = f.length
        let rate = f.processingFormat.sampleRate
        var raw = [Float](repeating: 0, count: buckets)
        let chunk: AVAudioFrameCount = 32768
        guard let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: chunk) else { return nil }
        var pos: AVAudioFramePosition = 0
        while pos < total {
            do { try f.read(into: buf, frameCount: chunk) } catch { break }
            let n = Int(buf.frameLength)
            if n == 0 { break }
            if let ch = buf.floatChannelData {
                let channels = Int(buf.format.channelCount)
                for i in 0..<n {
                    var m: Float = 0
                    for c in 0..<channels { m = max(m, abs(ch[c][i])) }
                    let b = min(buckets - 1, Int((Int64(pos) + Int64(i)) * Int64(buckets) / Int64(total)))
                    if m > raw[b] { raw[b] = m }
                }
            }
            pos += AVAudioFramePosition(n)
        }
        let plan = try? Data(contentsOf: url.deletingPathExtension().appendingPathExtension("plan.json"))
        return TakeMeta(peaks: BeatLogic.normalized(raw), duration: Double(total) / rate, plan: plan.flatMap(BeatLogic.planSummary))
    }
}

/// Peaks, duration and plan summary per take, cached by file and modification time.
@MainActor @Observable
final class TakeMetaStore {
    static let shared = TakeMetaStore()
    struct Key: Hashable { let url: URL; let mtime: Date }
    private(set) var cache: [Key: TakeMeta] = [:]
    @ObservationIgnored private var inFlight: Set<Key> = []
    @ObservationIgnored private let reader = TakeReader()

    static func key(_ url: URL) -> Key {
        Key(url: url, mtime: (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
    }

    func meta(for url: URL) -> TakeMeta? { cache[Self.key(url)] }

    func load(_ url: URL) async {
        let key = Self.key(url)
        guard cache[key] == nil, !inFlight.contains(key) else { return }
        inFlight.insert(key)
        let m = await reader.read(url, buckets: 200)
        inFlight.remove(key)
        cache[key] = m ?? TakeMeta(peaks: [], duration: 0, plan: nil)
    }
}

// MARK: - Small views

/// Draws peaks as bars; `progress` (0...1) colors the played part.
struct WaveformView: View {
    let peaks: [Float]
    var progress: Double = 0
    var played: Color = Theme.accent
    var rest: Color = .secondary.opacity(0.45)

    var body: some View {
        Canvas { ctx, size in
            guard !peaks.isEmpty else {
                let y = size.height / 2
                var line = Path(); line.move(to: CGPoint(x: 0, y: y)); line.addLine(to: CGPoint(x: size.width, y: y))
                ctx.stroke(line, with: .color(rest), lineWidth: 1)
                return
            }
            let step = size.width / CGFloat(peaks.count)
            let barW = max(1, step * 0.7)
            for (i, p) in peaks.enumerated() {
                let h = max(1.5, CGFloat(p) * size.height)
                let x = CGFloat(i) * step
                let r = CGRect(x: x, y: (size.height - h) / 2, width: barW, height: h)
                let isPlayed = Double(i) / Double(peaks.count) < progress
                ctx.fill(Path(roundedRect: r, cornerRadius: barW / 2), with: .color(isPlayed ? played : rest))
            }
        }
        .accessibilityHidden(true)
    }
}

/// Wraps its children onto new lines, for the tap-to-add chips.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(proposal.width ?? 600, subviews).size
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let a = arrange(bounds.width, subviews)
        for (i, p) in a.points.enumerated() {
            subviews[i].place(at: CGPoint(x: bounds.minX + p.x, y: bounds.minY + p.y), proposal: .unspecified)
        }
    }
    private func arrange(_ width: CGFloat, _ subviews: Subviews) -> (points: [CGPoint], size: CGSize) {
        var pts: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, maxW: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > 0, x + sz.width > width { x = 0; y += rowH + spacing; rowH = 0 }
            pts.append(CGPoint(x: x, y: y))
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
            maxW = max(maxW, x - spacing)
        }
        return (pts, CGSize(width: maxW, height: y + rowH))
    }
}

struct StyleChip: View {
    let text: String
    let on: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: on ? "checkmark" : "plus").font(.system(size: 9, weight: .bold))
                Text(text)
            }
            .font(.caption)
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(on ? Theme.accent.opacity(0.22) : Color.primary.opacity(0.06), in: Capsule())
            .overlay(Capsule().strokeBorder(on ? Theme.accent.opacity(0.6) : Color.clear))
            .foregroundStyle(on ? Color.primary : Color.secondary)
        }
        .buttonStyle(.plain)
        .help(on ? "Tap to take “\(text)” out of the style" : "Tap to add “\(text)” to the style")
    }
}

// MARK: - Song settings

/// Tempo, key and length: saved in the song's .lyric headers. Auto lets the AI pick.
struct SongSettingsCard: View {
    @Bindable var song: Song
    @State private var customLength = false

    private var tempo: Int { Int(song.file.header("bpm") ?? "") ?? 0 }
    private var length: Int { Int(song.file.header("duration") ?? "") ?? 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title: "Song settings")
                // keep the profile's tempo range and keys in the song, also for songs that picked it before
                .onAppear { song.file.syncProfileTempo() }
                .onChange(of: song.file.profileName) { _, _ in song.file.syncProfileTempo() }
            HStack(alignment: .top, spacing: 24) {
                field("Tempo") {
                    HStack(spacing: 6) {
                        Text(tempo != 0 ? "\(tempo) BPM" : song.file.tempoRangeLabel.map { "\($0) BPM" } ?? "Auto")
                            .monospacedDigit().frame(minWidth: 62, alignment: .leading)
                            .help(tempo == 0 && song.file.tempoRangeLabel != nil
                                  ? "From the song's sound profile: each take picks a tempo in this range. Use the arrows to fix one tempo."
                                  : "Auto lets the AI pick")
                        Stepper("Tempo", value: Binding(get: { tempo }, set: { v in
                            let n = BeatLogic.normalizedTempo(v, from: tempo)
                            song.file.setHeader("bpm", n == 0 ? nil : "\(n)")
                        }), in: 0...BeatLogic.tempoRange.upperBound).labelsHidden()
                        if tempo != 0 {
                            // a fixed tempo wins over the profile's range: one click back to Auto (the arrows
                            // would take dozens of clicks to get under 50)
                            Button(song.file.tempoRangeLabel.map { "Use \($0)" } ?? "Auto") { song.file.setHeader("bpm", nil) }
                                .controlSize(.small)
                                .help(song.file.tempoRangeLabel != nil
                                      ? "Go back to the sound profile's range: each take picks a tempo in it"
                                      : "Let the AI pick the tempo")
                        }
                    }
                }
                field("Key") {
                    Picker("Key", selection: Binding(get: { song.file.header("key") ?? "" },
                                                     set: { song.file.setHeader("key", $0.isEmpty ? nil : $0) })) {
                        Text(song.file.keyChoicesLabel.map { "Auto: \($0)" } ?? "Auto").tag("")
                        Divider()
                        if let k = song.file.header("key"), !BeatLogic.keys.contains(k) { Text(k).tag(k) }
                        ForEach(BeatLogic.keys, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                }
                field("Length") {
                    HStack(spacing: 6) {
                        Picker("Length", selection: Binding(
                            get: { customLength ? BeatLogic.customLength : BeatLogic.lengthSelection(length) },
                            set: { v in
                                if v == BeatLogic.customLength { customLength = true; return }
                                customLength = false
                                song.file.setHeader("duration", v == 0 ? nil : "\(v)")
                            })) {
                            ForEach(BeatLogic.lengths, id: \.self) { Text(BeatLogic.lengthLabel($0)).tag($0) }
                            Text("Custom").tag(BeatLogic.customLength)
                        }
                        .labelsHidden().fixedSize()
                        if customLength || BeatLogic.lengthSelection(length) == BeatLogic.customLength {
                            TextField("seconds", text: Binding(
                                get: { length == 0 ? "" : "\(length)" },
                                set: { s in
                                    let digits = s.filter(\.isNumber)
                                    let n = Int(digits) ?? 0
                                    song.file.setHeader("duration", n > 0 ? "\(min(n, 600))" : nil)
                                }))
                                .frame(width: 64).textFieldStyle(.roundedBorder)
                            Text("seconds").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            Text("Leave on Auto and the AI picks what fits the lyrics.").font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
        .onAppear { customLength = BeatLogic.lengthSelection(length) == BeatLogic.customLength }
        .onChange(of: song.url) { _, _ in customLength = BeatLogic.lengthSelection(length) == BeatLogic.customLength }
    }

    private func field<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            content()
        }
    }
}

// MARK: - Style

struct StyleChipsRow: View {
    @Bindable var song: Song
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(BeatLogic.chipGroups, id: \.title) { group in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(group.title).font(.caption).foregroundStyle(.tertiary).frame(width: 44, alignment: .leading)
                    FlowLayout(spacing: 5) {
                        ForEach(group.items, id: \.self) { item in
                            StyleChip(text: item, on: BeatLogic.hasStyle(song.file.style, item)) {
                                song.file.style = BeatLogic.toggleStyle(song.file.style, item)
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Draft / Final cards

struct ModeCard: View {
    let mode: RenderMode
    let job: RenderJob?
    let busy: Bool
    let enabled: Bool
    var queuedWaiting = 0
    var render: () -> Void
    var queue: () -> Void
    var tryDraft: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: mode.icon).font(.title2)
                    .foregroundStyle(mode == .final ? Theme.accent : Color.secondary)
                    .frame(width: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(mode.title).font(.headline)
                    Text(mode.cardLine).font(.caption).foregroundStyle(.secondary)
                }
            }
            if let job {
                BeatJobView(job: job, tryDraft: tryDraft)
            }
            Button(action: render) {
                Label("Render \(mode.title)", systemImage: "play.fill").font(.headline)
                    .frame(maxWidth: .infinity).padding(.vertical, 5)
            }
            .buttonStyle(.filled(mode == .final ? Theme.accent : Color.gray))
            .controlSize(.large)
            .disabled(busy || !enabled)
            HStack {
                Button("Queue instead", action: queue)
                    .buttonStyle(.link).font(.caption).disabled(!enabled)
                    .help("Add a \(mode.title) to the render queue instead of running it now")
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(emphasized: mode == .final)
    }
}

// MARK: - Take row

struct TakeRowView: View {
    let url: URL
    let player: Player
    var addSound: () -> Void
    var editWords: () -> Void
    var exportTake: () -> Void
    var voiceTake: () -> Void
    var trash: () -> Void
    var rating: TasteEvent.Signal?
    var rate: (TasteEvent.Signal) -> Void
    private let store = TakeMetaStore.shared

    private var name: String { url.deletingPathExtension().lastPathComponent }
    private var isCurrent: Bool { player.url == url }
    private var created: Date {
        (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
    }

    var body: some View {
        let meta = store.meta(for: url)
        let kind = BeatLogic.kind(of: name)
        HStack(spacing: 12) {
            Button { player.toggle(url) } label: {
                Image(systemName: player.playing == url ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 30))
                    .foregroundStyle(isCurrent ? Theme.accent : Color.primary)
            }
            .buttonStyle(.borderless).help(player.playing == url ? "Pause" : "Play this take")

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Badge(text: kind.rawValue, color: color(kind))
                    Text(BeatLogic.friendlyDate(created)).font(.callout.weight(.medium))
                    if let d = meta?.duration, d > 0 {
                        Text(clockString(d)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 6) {
                    if let plan = meta?.plan { Text(plan).font(.caption).foregroundStyle(.secondary) }
                    if let s = BeatLogic.nameSuffix(name) {
                        Text(s).font(.caption).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                    }
                }
            }
            .help(name)

            Spacer(minLength: 8)

            WaveformView(peaks: meta?.peaks ?? [], progress: isCurrent && player.duration > 0 ? player.currentTime / player.duration : 0)
                .frame(width: 130, height: 28)

            Button { rate(.liked) } label: { Image(systemName: rating == .liked ? "hand.thumbsup.fill" : "hand.thumbsup") }
                .buttonStyle(.borderless).help("I like this one (teaches your taste)")
            Button { rate(.disliked) } label: { Image(systemName: rating == .disliked ? "hand.thumbsdown.fill" : "hand.thumbsdown") }
                .buttonStyle(.borderless).help("Not for me (teaches your taste)")

            Button("Edit mix", action: editWords)
                .buttonStyle(.filled).controlSize(.small)
                .help("Word timeline and layers: stretch words, add and switch sounds, bake")
            Menu {
                Button("Edit mix…", action: editWords)
                Button("Add sound…", action: addSound)
                Button("My voice…", action: voiceTake)
                Button("Export & release…", action: exportTake)
                Divider()
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                Divider()
                Button("Move Take to Trash…", role: .destructive, action: trash)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton).fixedSize().help("More: add a sound, sing it in your voice, export, show in Finder")
        }
        .card(padding: 10, emphasized: isCurrent)
        .task(id: url) { await store.load(url) }
    }

    private func color(_ k: BeatLogic.TakeKind) -> Color {
        switch k {
        case .final: Theme.accent
        case .draft: .gray
        case .edited: .blue
        case .voice: .purple
        }
    }
}

// MARK: - Job progress (inside the running card)

struct BeatJobView: View {
    let job: RenderJob
    var tryDraft: (() -> Void)?
    @State private var showDetail = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if let p = job.planSummary { Text(p).font(.caption).foregroundStyle(.secondary) }
                Spacer()
                if job.isRunning {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        Text(elapsed).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Button("Cancel") { job.cancel() }.controlSize(.small)
                        .help("Stop this render. Nothing is kept from it.")
                }
            }
            if let error = job.error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red).font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                if job.errorKind != "cancelled" {
                    HStack {
                        if job.canTryDraft, let tryDraft {
                            Button("Try a Draft instead", action: tryDraft).buttonStyle(.filled)
                        }
                        if !job.errorDetail.isEmpty {
                            Button(showDetail ? "Hide details" : "What happened?") { showDetail.toggle() }.buttonStyle(.link)
                        }
                        if let log = job.logPath {
                            Button("Show the log") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: log)]) }
                                .buttonStyle(.link)
                        }
                    }
                    .controlSize(.small)
                    if showDetail {
                        Text(job.errorDetail.joined(separator: "\n"))
                            .font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(6).background(.background.opacity(0.6), in: RoundedRectangle(cornerRadius: 4))
                    }
                }
            } else {
                ProgressView(value: job.overall).tint(Theme.accent)
                Text(job.message).font(.caption).foregroundStyle(.secondary)
                if job.isRunning {
                    TimelineView(.periodic(from: .now, by: 30)) { ctx in
                        let quiet = Int(ctx.date.timeIntervalSince(job.lastActivity) / 60)
                        if quiet >= 5 {
                            Text("No word from the engine for \(quiet) min. It may still be working (the audio step is quiet); Cancel if it seems stuck.")
                                .font(.caption).foregroundStyle(.orange)
                        }
                    }
                }
            }
            if !job.retryNotes.isEmpty && job.error == nil {
                Label(job.isRunning ? job.retryNotes.last! : "Ran out of memory once, so it used " + job.retryNotes.joined(separator: " and ") + ".",
                      systemImage: "memorychip").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .background(.background.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }

    private var elapsed: String { clockString(Date().timeIntervalSince(job.started)) }
}
