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

    /// Ask the local model (Qwen3.5 4B via `engine.py chat`). It only proposes; nothing changes
    /// until the steps are confirmed.
    @MainActor
    func ask(_ text: String, context: [String: Any]) async throws -> (reply: String, actions: [[String: Any]]) {
        guard HeavyJob.tryAcquire() else { throw EngineError.busy }
        defer { HeavyJob.release() }
        let payload: [String: Any] = ["message": text, "context": context, "history": history]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let out: Data = try await withCheckedThrowingContinuation { cont in
            let p = Engine.process(["chat"])
            let input = Pipe(), output = Pipe()
            p.standardInput = input
            p.standardOutput = output
            p.standardError = FileHandle.nullDevice
            p.terminationHandler = { proc in
                let d = output.fileHandleForReading.readDataToEndOfFile()
                if proc.terminationStatus == 0 { cont.resume(returning: d) }
                else { cont.resume(throwing: EngineError.failed("The chat model stopped (exit \(proc.terminationStatus)).")) }
            }
            do {
                try p.run()
                input.fileHandleForWriting.write(data)
                try? input.fileHandleForWriting.close()
            } catch { cont.resume(throwing: error) }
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

/// The chat bar at the bottom of Edit mix: talk, see the proposed steps, tap "Do it".
struct ChatBar: View {
    @Bindable var chat: ChatModel
    var send: (String) -> Void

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
                            steps.forEach { $0.apply() }
                        }
                        .buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: .command)
                    }
                }
                .padding(10)
                .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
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
