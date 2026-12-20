import AppKit
import Foundation
import Observation
import SwiftUI
import UserNotifications

/// Renders waiting their turn: queue Drafts and Finals of any songs, start now or at a time (say
/// 1 AM), and they run one after another while the Mac stays awake. A notification says when
/// they're all done. Saved in "<Lyric Studio>/Queue.json", so a queue survives quitting the app.
@Observable
final class RenderQueue {
    static let shared = RenderQueue()

    enum Status: String, Codable { case waiting, running, done, failed, cancelled }

    struct Item: Identifiable, Codable, Equatable {
        var id = UUID()
        var songPath: String
        var title: String
        var mode: String
        /// The style when it was queued (later edits to the style box don't change it).
        var style: String
        var status: Status = .waiting
        /// The error, or what was made lighter after a memory problem.
        var note: String?
        var output: String?
        var added = Date()
        var finished: Date?

        var renderMode: RenderMode { RenderMode(rawValue: mode) ?? .draft }
    }

    private struct Saved: Codable {
        var items: [Item]
        var startAt: Date?
    }

    private(set) var items: [Item] = []
    /// Working through the queue right now.
    private(set) var isRunning = false
    /// Waiting to start at this time.
    private(set) var startAt: Date?
    /// The render that's running (for its progress bar).
    private(set) var current: RenderJob?
    /// Goes up each time a queued render ends, so open screens can refresh their takes.
    private(set) var finishedCount = 0

    @ObservationIgnored private let file: URL?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var awake: NSObjectProtocol?
    @ObservationIgnored private var runStarted = Date()

    /// `file: nil` keeps the queue in memory only (tests).
    init(file: URL? = Library.shared.folder.deletingLastPathComponent().appendingPathComponent("Queue.json")) {
        self.file = file
        load()
    }

    var waiting: [Item] { items.filter { $0.status == .waiting } }

    // MARK: Adding and removing

    @MainActor
    func add(_ song: Song, mode: RenderMode, count: Int = 1) {
        song.file.syncProfileTempo()
        Library.shared.save(song)   // the engine reads the .lyric file from disk
        for _ in 0..<max(1, count) {
            items.append(Item(songPath: song.url.path, title: song.file.title, mode: mode.rawValue, style: song.file.renderStyle))
        }
        save()
        Notifier.askPermission()
    }

    func remove(_ id: UUID) {
        items.removeAll { $0.id == id && $0.status != .running }
        save()
        // Nothing left to start at the planned time: let the Mac sleep again.
        if startAt != nil, !isRunning, waiting.isEmpty { cancelStart() }
    }

    func clearFinished() {
        items.removeAll { $0.status != .waiting && $0.status != .running }
        save()
    }

    /// Put a failed or cancelled render back in line (optionally as a Draft).
    func again(_ id: UUID, as mode: RenderMode? = nil) {
        guard let i = items.firstIndex(where: { $0.id == id }), items[i].status != .running else { return }
        var item = items.remove(at: i)
        item.id = UUID()
        item.status = .waiting
        item.note = nil
        item.output = nil
        item.finished = nil
        if let mode { item.mode = mode.rawValue }
        items.append(item)
        save()
    }

    // MARK: Running

    /// Start now, or at `date` (the Mac is kept awake until then so it can start on time).
    @MainActor
    func start(at date: Date? = nil) {
        timer?.invalidate()
        timer = nil
        guard !waiting.isEmpty else {
            if startAt != nil { startAt = nil; if !isRunning { stayAwake(false) }; save() }
            return
        }
        if let date, date > Date() {
            startAt = date
            stayAwake(true)
            let t = Timer(fire: date, interval: 0, repeats: false) { [weak self] _ in
                Task { @MainActor in self?.start() }
            }
            RunLoop.main.add(t, forMode: .common)
            timer = t
            save()
            return
        }
        startAt = nil
        save()
        guard !isRunning else { return }
        isRunning = true
        runStarted = Date()
        stayAwake(true)
        runNext()
    }

    /// Don't start at the planned time after all.
    func cancelStart() {
        timer?.invalidate()
        timer = nil
        startAt = nil
        if !isRunning { stayAwake(false) }
        save()
    }

    /// Stop the render that's running and don't start any more (the rest stay queued).
    @MainActor
    func stop() {
        isRunning = false
        current?.cancel()
        if current == nil { finishAll(notify: false) }
    }

    /// Skip the render that's running; the queue carries on with the next.
    func skipCurrent() { current?.cancel() }

    @MainActor
    private func runNext() {
        guard isRunning, current == nil else { return }
        guard let i = items.firstIndex(where: { $0.status == .waiting }) else { finishAll(notify: true); return }
        items[i].status = .running
        let item = items[i]
        save()
        guard let song = Library.shared.songs.first(where: { $0.url.path == item.songPath }) else {
            end(item.id, .failed, note: "This song isn't in the library any more.", output: nil)
            finishedCount += 1
            runNext()
            return
        }
        Library.shared.save(song)
        let job = RenderJob(mode: item.renderMode)
        current = job
        job.start(song: song.url, style: item.style, out: Library.shared.rendersFolder(for: song)) { [weak self] j in
            guard let self else { return }
            self.current = nil
            if let f = j.finishedFile {
                let note = j.retryNotes.isEmpty ? nil : "Ran out of memory once, so it used " + j.retryNotes.joined(separator: " and ") + "."
                self.end(item.id, .done, note: note, output: f.path)
            } else {
                self.end(item.id, j.errorKind == "cancelled" ? .cancelled : .failed, note: j.error, output: nil)
            }
            self.finishedCount += 1
            if self.isRunning { self.runNext() } else { self.finishAll(notify: false) }
        }
    }

    private func end(_ id: UUID, _ status: Status, note: String?, output: String?) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].status = status
        items[i].note = note
        items[i].output = output
        items[i].finished = Date()
        save()
    }

    @MainActor
    private func finishAll(notify: Bool) {
        isRunning = false
        stayAwake(false)
        guard notify else { return }
        let batch = items.filter { ($0.finished ?? .distantPast) >= runStarted }
        guard !batch.isEmpty else { return }
        Notifier.post(title: "Render queue done", body: Self.summary(batch))
    }

    /// "3 takes ready: Rising, Von (Final). 1 didn't finish: Late Night."
    static func summary(_ batch: [Item]) -> String {
        func names(_ list: [Item]) -> String {
            var seen: [String] = []
            for i in list where !seen.contains(i.title) { seen.append(i.title) }
            return seen.joined(separator: ", ")
        }
        let done = batch.filter { $0.status == .done }
        let bad = batch.filter { $0.status == .failed }
        var parts: [String] = []
        if !done.isEmpty { parts.append("\(done.count) take\(done.count == 1 ? "" : "s") ready: \(names(done)).") }
        if !bad.isEmpty { parts.append("\(bad.count) didn't finish: \(names(bad)).") }
        return parts.isEmpty ? "Nothing was rendered." : parts.joined(separator: " ")
    }

    /// The next 1:00 AM: a sensible default for an overnight start.
    static func tonight(now: Date = Date(), hour: Int = 1) -> Date {
        let cal = Calendar.current
        var next = cal.nextDate(after: now, matching: DateComponents(hour: hour, minute: 0), matchingPolicy: .nextTime) ?? now
        if next.timeIntervalSince(now) < 60 { next = now.addingTimeInterval(60) }
        return next
    }

    private func stayAwake(_ on: Bool) {
        if on, awake == nil {
            awake = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled, .userInitiated],
                                                          reason: "Rendering the Lyric Studio queue")
        } else if !on, let a = awake {
            ProcessInfo.processInfo.endActivity(a)
            awake = nil
        }
    }

    // MARK: Saving

    private func load() {
        guard let file, let d = try? Data(contentsOf: file), let s = try? JSONDecoder().decode(Saved.self, from: d) else { return }
        items = s.items.map { i in
            var i = i
            if i.status == .running {   // the app quit mid-render
                i.status = .failed
                i.note = "Lyric Studio was closed while this was rendering."
            }
            return i
        }
        if let at = s.startAt, at > Date() {
            Task { @MainActor in self.start(at: at) }
        }
    }

    private func save() {
        guard let file else { return }
        if let d = try? JSONEncoder().encode(Saved(items: items, startAt: startAt)) { try? d.write(to: file, options: .atomic) }
    }
}

/// macOS notifications (only inside the real app bundle: `swift test` has none).
enum Notifier {
    static var available: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    static func askPermission() {
        guard available else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func post(title: String, body: String) {
        guard available else { NSSound.beep(); return }
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
        NSApp.requestUserAttention(.informationalRequest)
    }
}

/// The queue: what's waiting, what's running (with progress), what's done; start now or later.
struct QueueView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var when = RenderQueue.tonight()
    private let queue = RenderQueue.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "list.bullet.rectangle").font(.title2).foregroundStyle(Theme.accent)
                Text("Render queue").font(.title2.weight(.semibold))
                if !queue.waiting.isEmpty { Badge(text: "\(queue.waiting.count) waiting", color: Theme.accent) }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("Queued renders run one after another, so you can line up Finals and sleep. The Mac stays awake "
                 + "while the queue runs (keep it plugged in with the lid open), and you get a notification when it's done.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .card()
            if queue.items.isEmpty {
                ContentUnavailableView("Nothing queued", systemImage: "list.bullet.rectangle",
                                       description: Text("On the Beat step, use Queue to line up Draft or Final renders."))
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(queue.items) { item in
                            QueueRow(item: item, job: item.status == .running ? queue.current : nil)
                                .card(padding: 10, emphasized: item.status == .running)
                        }
                    }
                }
            }
            Divider()
            controls
        }
        .padding(20)
        .frame(width: 600, height: 540)
    }

    @ViewBuilder private var controls: some View {
        HStack {
            if queue.isRunning {
                ProgressView().controlSize(.small)
                Text("Rendering… \(queue.waiting.count) more waiting").font(.callout)
                Spacer()
                Button("Skip this one") { queue.skipCurrent() }
                Button("Stop the queue", role: .destructive) { queue.stop() }
            } else if let at = queue.startAt {
                Image(systemName: "moon.zzz").foregroundStyle(.secondary)
                Text("Starts at \(at.formatted(date: .omitted, time: .shortened))").font(.callout)
                Spacer()
                Button("Don't start") { queue.cancelStart() }
                Button("Start now") { queue.start() }.buttonStyle(.filled)
            } else {
                Button("Clear finished") { queue.clearFinished() }
                    .disabled(!queue.items.contains { $0.status != .waiting && $0.status != .running })
                Spacer()
                DatePicker("", selection: $when, displayedComponents: .hourAndMinute).labelsHidden().fixedSize()
                Button("Start at this time") { queue.start(at: nextOccurrence(of: when)) }
                    .disabled(queue.waiting.isEmpty)
                Button("Start now") { queue.start() }
                    .buttonStyle(.filled).disabled(queue.waiting.isEmpty)
            }
        }
    }

    /// The picker only sets a clock time: use the next time the clock shows it.
    private func nextOccurrence(of t: Date) -> Date {
        let c = Calendar.current.dateComponents([.hour, .minute], from: t)
        return Calendar.current.nextDate(after: Date(), matching: c, matchingPolicy: .nextTime) ?? t
    }
}

private struct QueueRow: View {
    let item: RenderQueue.Item
    let job: RenderJob?

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            icon.frame(width: 18).padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.title).font(.callout.weight(.medium))
                    Badge(text: item.renderMode.title, color: item.renderMode == .final ? Theme.accent : .gray)
                    if item.status == .running { Badge(text: "Rendering", color: Theme.accent) }
                }
                if let job, item.status == .running {
                    ProgressView(value: job.overall).tint(Theme.accent)
                    Text(job.message).font(.caption).foregroundStyle(.secondary)
                } else if let note = item.note {
                    Text(note).font(.caption).foregroundStyle(item.status == .failed ? Color.red : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if item.status == .waiting {
                    Text("Style: \(item.style.isEmpty ? "the song's default" : item.style)")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            actions
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder private var icon: some View {
        switch item.status {
        case .waiting: Image(systemName: "clock").foregroundStyle(.secondary)
        case .running: Image(systemName: "waveform").foregroundStyle(Theme.accent)
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        case .cancelled: Image(systemName: "xmark.circle").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var actions: some View {
        let queue = RenderQueue.shared
        switch item.status {
        case .waiting:
            Button { queue.remove(item.id) } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless).help("Take it out of the queue")
        case .done:
            if let out = item.output {
                Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: out)]) } label: { Image(systemName: "folder") }
                    .buttonStyle(.borderless).help("Show in Finder")
            }
        case .failed, .cancelled:
            if item.renderMode == .final {
                Button("Try as Draft") { queue.again(item.id, as: .draft) }.controlSize(.small)
            }
            Button("Again") { queue.again(item.id) }.controlSize(.small)
        case .running:
            EmptyView()
        }
    }
}
