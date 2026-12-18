import Foundation
import Observation

/// Talks to `engine/engine.py` (see engine/README.md). Every model run happens in that
/// separate process, under its memory guard, so the app itself stays small.
enum Engine {
    static var folder: URL {
        if let p = UserDefaults.standard.string(forKey: "engineFolder") { return URL(fileURLWithPath: p) }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Documents/Projects/music/engine", isDirectory: true)
    }

    static var python: URL { folder.appendingPathComponent(".venv-llm/bin/python") }
    static var script: URL { folder.appendingPathComponent("engine.py") }

    static var isInstalled: Bool {
        FileManager.default.isExecutableFile(atPath: python.path) && FileManager.default.fileExists(atPath: script.path)
    }

    /// Runs a quick engine command (no big model) and returns its last JSON line.
    static func quick(_ args: [String]) async throws -> [String: Any] {
        try await withCheckedThrowingContinuation { cont in
            let p = process(args)
            let out = Pipe(), err = Pipe()
            p.standardOutput = out
            p.standardError = err
            let errTail = TailBuffer()
            err.fileHandleForReading.readabilityHandler = { h in errTail.feed(h.availableData) }
            p.terminationHandler = { proc in
                Engine.forget(proc)
                err.fileHandleForReading.readabilityHandler = nil
                errTail.feed(err.fileHandleForReading.readDataToEndOfFile())
                let data = out.fileHandleForReading.readDataToEndOfFile()
                let last = data.split(separator: 0x0A).last.map { Data($0) } ?? Data()
                let obj = try? JSONSerialization.jsonObject(with: last) as? [String: Any]
                if proc.terminationStatus == 0, let obj, obj["event"] as? String != "error" {
                    cont.resume(returning: obj)
                } else {
                    let msg = obj?["message"] as? String
                        ?? Engine.explainExit(status: proc.terminationStatus, signaled: proc.terminationReason == .uncaughtSignal,
                                              cancelled: false, output: errTail.lines).message
                    cont.resume(throwing: EngineError.failed(msg))
                }
            }
            do { try p.run(); Engine.remember(p) } catch { cont.resume(throwing: EngineError.failed(Engine.cantStart(error))) }
        }
    }

    /// Plain words for an engine process that ended without saying what went wrong.
    /// `output`: its last lines of stderr. kind: memory, missing, crash or cancelled.
    static func explainExit(status: Int32, signaled: Bool, cancelled: Bool, output: [String]) -> (message: String, kind: String) {
        if cancelled { return ("Cancelled.", "cancelled") }
        let text = output.joined(separator: "\n")
        if let m = text.range(of: #"No module named '([^']+)'"#, options: .regularExpression) {
            return ("Part of the engine isn't installed (\(text[m].split(separator: "'").dropFirst().first ?? "a Python module")). "
                    + "Run engine/setup.sh again.", "missing")
        }
        if status == 137 || text.contains("GUARD:") || (signaled && status == 9) {
            return ("It ran out of memory and was stopped, so the Mac doesn't freeze. Close other apps and try again, "
                    + "or try a Draft.", "memory")
        }
        if signaled {
            return ("The engine was stopped by macOS (signal \(status)) before it finished.", "crash")
        }
        let hint = output.last { !$0.hasPrefix(" ") && !$0.hasPrefix("Traceback") }.map { " Its last words: “\($0.prefix(160))”." } ?? ""
        return ("The engine stopped before it finished (code \(status)).\(hint)", "crash")
    }

    /// The engine's Python couldn't even start.
    static func cantStart(_ error: Error) -> String {
        isInstalled ? "Couldn't start the engine: \(error.localizedDescription)"
                    : "The music engine isn't set up at \(folder.path). Run engine/setup.sh, or pick its folder in Settings."
    }

    // Every engine process the app started, so quitting the app stops them (a model left running
    // would hold ~5 GB with nobody watching it).
    private static let liveLock = NSLock()
    nonisolated(unsafe) private static var live: [ObjectIdentifier: Process] = [:]
    static func remember(_ p: Process) { liveLock.lock(); live[ObjectIdentifier(p)] = p; liveLock.unlock() }
    static func forget(_ p: Process) { liveLock.lock(); live[ObjectIdentifier(p)] = nil; liveLock.unlock() }
    static func stopAll() {
        liveLock.lock(); let ps = Array(live.values); liveLock.unlock()
        for p in ps where p.isRunning { p.terminate() }
    }

    static func process(_ args: [String]) -> Process {
        let p = Process()
        p.executableURL = python
        p.arguments = [script.path] + args
        p.currentDirectoryURL = folder
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + (env["PATH"] ?? "")
        env["PYTHONUNBUFFERED"] = "1"
        // where Songs, Profiles and My Catalog live (the artist-name and "too close" checks read it)
        env["LYRIC_STUDIO_HOME"] = ProfileStore.folder.deletingLastPathComponent().path
        p.environment = env
        return p
    }
}

/// Only one model-running engine process at a time (8 GB Mac): the AI suggestions skip while
/// a render runs, and a render waits for an AI pass to finish.
@MainActor
enum HeavyJob {
    private(set) static var busy = false
    private static var waiters: [CheckedContinuation<Void, Never>] = []

    static func tryAcquire() -> Bool {
        if busy { return false }
        busy = true
        return true
    }

    static func acquire() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    static func release() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }
}

// MARK: - Section suggestions

struct SectionSuggestion: Identifiable, Decodable, Equatable {
    var id: String { "\(start)-\(end)-\(section)" }
    let start: Int
    let end: Int
    let section: String
    let reason: String
    let first_line: String
    let last_line: String

    /// "Make lines 4–11 the chorus?"
    var question: String {
        let lines = start == end ? "line \(start + 1)" : "lines \(start + 1)–\(end + 1)"
        return "Make \(lines) the \(section.lowercased())?"
    }
}

private struct SuggestReply: Decodable {
    let source: String
    let suggestions: [SectionSuggestion]
}

enum Suggester {
    /// `fast`: instant pattern detector only. Otherwise the local AI (Qwen3.5 4B) also reads
    /// the lyrics, which takes ~25 s, mostly loading the model.
    @MainActor
    static func suggest(lyrics: String, fast: Bool) async throws -> (source: String, items: [SectionSuggestion]) {
        if fast { return try await run(lyrics: lyrics, fast: true) }
        guard HeavyJob.tryAcquire() else { throw EngineError.busy }
        defer { HeavyJob.release() }
        return try await run(lyrics: lyrics, fast: false)
    }

    private static func run(lyrics: String, fast: Bool) async throws -> (source: String, items: [SectionSuggestion]) {
        try await withCheckedThrowingContinuation { cont in
            let p = Engine.process(["suggest", "-"] + (fast ? ["--fast"] : []))
            let input = Pipe(), output = Pipe()
            p.standardInput = input
            p.standardOutput = output
            p.standardError = FileHandle.nullDevice
            p.terminationHandler = { proc in
                let data = output.fileHandleForReading.readDataToEndOfFile()
                guard proc.terminationStatus == 0, let reply = try? JSONDecoder().decode(SuggestReply.self, from: data) else {
                    cont.resume(throwing: EngineError.failed("Suggestions failed (exit \(proc.terminationStatus))."))
                    return
                }
                cont.resume(returning: (reply.source, reply.suggestions))
            }
            do {
                try p.run()
                input.fileHandleForWriting.write(Data(lyrics.utf8))
                try? input.fileHandleForWriting.close()
            } catch {
                cont.resume(throwing: error)
            }
        }
    }
}

enum EngineError: LocalizedError {
    case failed(String)
    case busy
    var errorDescription: String? {
        switch self {
        case .failed(let m): return m
        case .busy: return "The engine is busy with a render."
        }
    }
}

// MARK: - Rendering

enum RenderMode: String, CaseIterable, Identifiable {
    case draft, final
    var id: String { rawValue }
    var title: String { self == .draft ? "Draft" : "Final" }
    var detail: String {
        self == .draft ? "Quick listen · about 3 min" : "Best quality · about 10 min"
    }
}

/// Splits the engine's stdout into JSON lines. readabilityHandler calls are serial per handle,
/// so the lock is only for safety.
final class LineSplitter: @unchecked Sendable {
    private var buffer = Data()
    private let lock = NSLock()
    private let onObject: ([String: Any]) -> Void

    init(onObject: @escaping ([String: Any]) -> Void) { self.onObject = onObject }

    func feed(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        buffer.append(chunk)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<nl]
            buffer.removeSubrange(buffer.startIndex...nl)
            if let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] { onObject(obj) }
        }
    }
}

/// Keeps the last lines of a process's stderr, to explain a crash in plain words.
final class TailBuffer: @unchecked Sendable {
    private var buffer = Data()
    private var kept: [String] = []
    private let lock = NSLock()
    private let limit: Int

    init(limit: Int = 30) { self.limit = limit }

    func feed(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        buffer.append(chunk)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = String(decoding: buffer[buffer.startIndex..<nl], as: UTF8.self)
            buffer.removeSubrange(buffer.startIndex...nl)
            if !line.trimmingCharacters(in: .whitespaces).isEmpty { kept.append(line) }
            if kept.count > limit { kept.removeFirst(kept.count - limit) }
        }
    }

    var lines: [String] {
        lock.lock(); defer { lock.unlock() }
        let rest = String(decoding: buffer, as: UTF8.self)
        return rest.trimmingCharacters(in: .whitespaces).isEmpty ? kept : kept + [rest]
    }
}

/// One render job's live state. The engine streams JSON lines; see engine.py.
@Observable
final class RenderJob {
    let mode: RenderMode
    var overall: Double = 0
    var message = "Starting…"
    var planSummary: String?
    var finishedFile: URL?
    var error: String?
    /// memory, missing, crash, input or cancelled (nil while all is well).
    var errorKind: String?
    /// The engine's last log lines when it failed, and where its whole log is.
    var errorDetail: [String] = []
    var logPath: String?
    /// What was made lighter after the memory guard stopped a step ("smaller audio-decode pieces…").
    var retryNotes: [String] = []
    var isRunning = true
    let started = Date()
    /// When the engine last said anything: a long silence shows as "no progress for N min".
    var lastActivity = Date()
    /// The engine's whole "done" line (checklists, video lists…).
    @ObservationIgnored var result: [String: Any] = [:]
    /// false: no big model (ffmpeg work), so it doesn't wait for or block the AI.
    var heavy = true

    private var process: Process?
    /// Called once when the job ends (in addition to the run/start completion).
    var onFinish: ((RenderJob) -> Void)?

    init(mode: RenderMode) { self.mode = mode }

    @MainActor
    func start(song: URL, style: String, out: URL, onDone: @escaping @MainActor (RenderJob) -> Void) {
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        run(args: ["render", song.path, "--mode", mode.rawValue, "--out", out.path, "--style", style], onDone: onDone)
    }

    /// Run any streaming engine command (render, blend). Waits its turn: one model job at a time.
    /// The job keeps itself alive until its process ends (views that started it may go away), and
    /// the gate is always released, even if nobody is watching any more.
    @MainActor
    func run(args: [String], onDone: @escaping @MainActor (RenderJob) -> Void) {
        message = heavy && HeavyJob.busy ? "Waiting for the AI to finish…" : "Starting…"
        guard heavy else {
            launch(args: args, onDone: onDone)
            return
        }
        Task { @MainActor in
            await HeavyJob.acquire()
            if cancelled {   // cancelled while waiting its turn: never start
                HeavyJob.release()
                isRunning = false
                error = "Cancelled."
                errorKind = "cancelled"
                onDone(self)
                onFinish?(self)
                return
            }
            launch(args: args) { job in
                HeavyJob.release()
                onDone(job)
            }
        }
    }

    @MainActor
    private func launch(args: [String], onDone: @escaping @MainActor (RenderJob) -> Void) {
        message = "Starting…"
        let p = Engine.process(args)
        let pipe = Pipe(), errPipe = Pipe()
        p.standardOutput = pipe
        p.standardError = errPipe
        let errTail = TailBuffer()
        errPipe.fileHandleForReading.readabilityHandler = { h in errTail.feed(h.availableData) }
        let lines = LineSplitter { obj in DispatchQueue.main.async { self.handle(obj) } }
        pipe.fileHandleForReading.readabilityHandler = { h in lines.feed(h.availableData) }
        p.terminationHandler = { proc in
            pipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            // the last lines ("done") may still be in the pipe when the process ends
            lines.feed(pipe.fileHandleForReading.readDataToEndOfFile())
            errTail.feed(errPipe.fileHandleForReading.readDataToEndOfFile())
            Engine.forget(proc)
            let status = proc.terminationStatus, signaled = proc.terminationReason == .uncaughtSignal
            DispatchQueue.main.async {
                self.isRunning = false
                if self.cancelled && self.finishedFile == nil {
                    // You pressed Cancel: say so, whatever the stopped engine printed on its way out.
                    self.error = "Cancelled."
                    self.errorKind = "cancelled"
                    self.errorDetail = []
                } else if self.finishedFile == nil && self.error == nil {
                    let why = Engine.explainExit(status: status, signaled: signaled, cancelled: self.cancelled || status == 130,
                                                 output: errTail.lines)
                    self.error = why.message
                    self.errorKind = why.kind
                    if self.errorDetail.isEmpty { self.errorDetail = Array(errTail.lines.suffix(8)) }
                }
                onDone(self)
                self.onFinish?(self)
                self.process = nil
            }
        }
        do {
            try p.run()
            process = p
            Engine.remember(p)
            if cancelled { p.terminate() }
        } catch {
            self.error = Engine.cantStart(error)
            errorKind = "missing"
            isRunning = false
            onDone(self)
            onFinish?(self)
        }
    }

    private var cancelled = false

    func cancel() {
        guard isRunning else { return }
        cancelled = true
        message = "Cancelling…"
        process?.terminate()
    }

    /// A Final render that failed for a reason a lighter Draft might get past.
    var canTryDraft: Bool { mode == .final && error != nil && errorKind != "cancelled" && errorKind != "missing" }

    func handle(_ obj: [String: Any]) {
        lastActivity = Date()
        switch obj["event"] as? String {
        case "progress":
            // Never move the bar backwards (a lighter retry restarts its steps), and keep it in 0...1.
            if let o = obj["overall"] as? Double { overall = min(1, max(overall, o)) }
            message = obj["message"] as? String ?? message
        case "plan":
            var parts: [String] = []
            if let bpm = obj["bpm"] as? Int { parts.append("\(bpm) BPM") }
            if let key = obj["key"] as? String, !key.isEmpty { parts.append(key) }
            planSummary = parts.joined(separator: " · ")
        case "done":
            overall = 1
            message = "Done"
            let path = (obj["mp3"] as? String) ?? (obj["wav"] as? String) ?? (obj["timing"] as? String)
                ?? (obj["folder"] as? String) ?? (obj["file"] as? String)
                ?? (obj["rows_json"] as? String) ?? (obj["tracks_json"] as? String) ?? (obj["tracks"] as? String)
            finishedFile = path.map { URL(fileURLWithPath: $0) }
            result = obj
            if let notes = obj["retried"] as? [String] { retryNotes = notes }
        case "retry":
            if let m = obj["message"] as? String { message = m; retryNotes.append(m) }
        case "error":
            error = obj["message"] as? String ?? "Something went wrong."
            errorKind = obj["kind"] as? String ?? "crash"
            errorDetail = obj["detail"] as? [String] ?? []
            logPath = obj["log"] as? String
        default: break
        }
    }
}
