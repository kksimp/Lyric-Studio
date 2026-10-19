import Foundation
import Observation
import SwiftUI

/// The chat bar's conversation and the AI's current proposal.
@Observable
final class ChatModel {
    struct Message: Identifiable, Equatable {
        let id = UUID()
        let fromUser: Bool
        let text: String
    }

    /// One concrete thing the AI wants to do, already resolved against the song.
    struct Step: Identifiable {
        let id = UUID()
        let text: String
        let apply: () -> Void
    }

    var messages: [Message] = []
    var thinking = false
    var proposal: [Step] = []
    /// For follow-ups ("make it louder"): previous requests and the AI's raw answers.
    var history: [[String: String]] = []

    /// One "Do it" from the chat: what was asked, the layers before and after, and in words what
    /// changed, so "what did you do?" can answer and "undo" can take exactly that back.
    struct Change: Identifiable {
        let id = UUID()
        let request: String
        let before: LayerStack
        let after: LayerStack
        let made: [String]
        var undone = false
    }
    var changes: [Change] = []
    /// The request the current proposal answers.
    var request = ""

    /// Layers the chat added (and that haven't been undone), to mark them in the Layers panel.
    var madeIDs: Set<UUID> {
        var ids = Set<UUID>()
        for c in changes where !c.undone {
            ids.formUnion(c.after.sounds.map(\.id).filter { id in !c.before.sounds.contains { $0.id == id } })
            ids.formUnion(c.after.vocalFX.map(\.id).filter { id in !c.before.vocalFX.contains { $0.id == id } })
        }
        return ids
    }

    /// Ask the local model (Qwen3.5 4B via `engine.py chat`). It only proposes; nothing changes
    /// until the steps are confirmed.
    @MainActor
    func ask(_ text: String, context: [String: Any], mode: String? = nil) async throws -> (reply: String, actions: [[String: Any]]) {
        guard HeavyJob.tryAcquire() else { throw EngineError.busy }
        defer { HeavyJob.release() }
        var payload: [String: Any] = ["message": text, "context": context, "history": history]
        if let mode { payload["mode"] = mode }
        let data = try JSONSerialization.data(withJSONObject: payload)
        let out: Data = try await withCheckedThrowingContinuation { (rawCont: CheckedContinuation<Data, Error>) in
            // resumed exactly once: a failed write and the exit handler can both fire
            let cont = OnceResume(rawCont)
            let outBox = OutputBox()
            let p = Engine.process(["chat"])
            let input = Pipe(), output = Pipe()
            p.standardInput = input
            p.standardOutput = output
            let errPipe = Pipe(), errTail = TailBuffer()
            p.standardError = errPipe
            errPipe.fileHandleForReading.readabilityHandler = { h in errTail.feed(h.availableData) }
            // drain stdout as it arrives: a full pipe would stall the model before it can exit
            output.fileHandleForReading.readabilityHandler = { h in outBox.append(h.availableData) }
            p.terminationHandler = { proc in
                errPipe.fileHandleForReading.readabilityHandler = nil
                errTail.feed(errPipe.fileHandleForReading.readDataToEndOfFile())
                output.fileHandleForReading.readabilityHandler = nil
                outBox.append(output.fileHandleForReading.readDataToEndOfFile())
                let d = outBox.data
                if proc.terminationStatus == 0 { cont.resume(returning: d) }
                else {
                    let why = Engine.explainExit(status: proc.terminationStatus, signaled: proc.terminationReason == .uncaughtSignal,
                                                 cancelled: false, output: errTail.lines)
                    cont.resume(throwing: EngineError.failed("The chat model stopped. " + why.message))
                }
            }
            do {
                try p.run()
                // `write(contentsOf:)` throws if the model already quit; the old `write(_:)` raised a crash
                try input.fileHandleForWriting.write(contentsOf: data)
                try? input.fileHandleForWriting.close()
            } catch {
                if p.isRunning { p.terminate() }
                cont.resume(throwing: error)
            }
        }
        let last = out.split(separator: 0x0A).last.map { Data($0) } ?? Data()
        guard let obj = try? JSONSerialization.jsonObject(with: last) as? [String: Any] else {
            throw EngineError.failed("The chat model didn't answer clearly.")
        }
        let reply = obj["reply"] as? String ?? ""
        let actions = obj["actions"] as? [[String: Any]] ?? []
        let raw = String(data: last, encoding: .utf8) ?? ""
        history.append(["user": text, "assistant": raw])
        if history.count > 6 { history.removeFirst() }
        return (reply, actions)
    }
}

/// Resumes a continuation at most once (later calls are ignored).
private final class OnceResume: @unchecked Sendable {
    private let lock = NSLock()
    private var cont: CheckedContinuation<Data, Error>?
    init(_ c: CheckedContinuation<Data, Error>) { cont = c }
    private func take() -> CheckedContinuation<Data, Error>? {
        lock.lock(); defer { lock.unlock() }
        let c = cont; cont = nil; return c
    }
    func resume(returning d: Data) { take()?.resume(returning: d) }
    func resume(throwing e: Error) { take()?.resume(throwing: e) }
}

private final class OutputBox: @unchecked Sendable {
    private let lock = NSLock()
    private var buf = Data()
    func append(_ d: Data) { lock.lock(); buf.append(d); lock.unlock() }
    var data: Data { lock.lock(); defer { lock.unlock() }; return buf }
}

/// The chat bar at the bottom of Edit mix: talk, see the proposed steps, tap "Do it".
struct ChatBar: View {
    @Bindable var chat: ChatModel
    var send: (String) -> Void
    /// Carry out the confirmed steps (the edit view records them as one undoable chat change).
    var perform: ([ChatModel.Step]) -> Void = { $0.forEach { $0.apply() } }
    var undo: (() -> Void)?

    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !chat.messages.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(chat.messages) { m in
                                HStack {
                                    if m.fromUser { Spacer(minLength: 60) }
                                    Text(m.text)
                                        .font(.callout)
                                        .padding(.horizontal, 10).padding(.vertical, 6)
                                        .background(m.fromUser ? Color.accentColor.opacity(0.25) : Color.secondary.opacity(0.15),
                                                    in: RoundedRectangle(cornerRadius: 10))
                                        .textSelection(.enabled)
                                    if !m.fromUser { Spacer(minLength: 60) }
                                }
                                .id(m.id)
                            }
                        }
                    }
                    .frame(maxHeight: 130)
                    .onChange(of: chat.messages) { _, m in if let last = m.last { proxy.scrollTo(last.id, anchor: .bottom) } }
                }
            }
            if !chat.proposal.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(chat.proposal) { s in
                        Label(s.text, systemImage: "checkmark.circle").font(.callout)
                    }
                    HStack {
                        Spacer()
                        Button("Cancel") { chat.proposal = [] }
                        Button("Do it") {
                            let steps = chat.proposal
                            chat.proposal = []
                            perform(steps)
                        }
                        .buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: .command)
                    }
                }
                .padding(10)
                .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }
            if let undo, let last = chat.changes.last, !last.undone, chat.proposal.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles").foregroundStyle(.secondary).font(.caption)
                    Text("Last chat change: \(last.made.isEmpty ? "“\(last.request)”" : last.made.joined(separator: ", "))")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    Button("Undo it", action: undo).controlSize(.small)
                        .help("Take back just what the chat did (say “undo” works too)")
                }
            }
            HStack(spacing: 8) {
                Image(systemName: "sparkles").foregroundStyle(.secondary)
                TextField("Tell me what to change… e.g. “add a bass drop at the start of chorus 2 and reverb on the hook”",
                          text: $text, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...3)
                    .focused($focused)
                    .onSubmit(submit)
                if chat.thinking {
                    ProgressView().controlSize(.small)
                    Text("Thinking…").font(.caption).foregroundStyle(.secondary)
                } else {
                    Button(action: submit) { Image(systemName: "arrow.up.circle.fill").font(.title2) }
                        .buttonStyle(.borderless).disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(10)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(focused ? Color.accentColor : Color.secondary.opacity(0.3)))
        }
    }

    private func submit() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !chat.thinking else { return }
        text = ""
        send(t)
    }
}
