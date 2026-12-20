import SwiftUI

struct SettingsView: View {
    @Environment(Library.self) private var library
    @AppStorage("engineFolder") private var engineFolder = Engine.folder.path
    @AppStorage(OutputDelay.manualOffsetKey) private var soundDelayOffsetMs: Double = 0
    @State private var outputReading: OutputDelay.Reading?

    var body: some View {
        Form {
            Section("Library folder") {
                LabeledContent("Songs") {
                    Text(library.folder.path).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
                HStack {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([library.folder]) }
                    Button("Choose…") { if let url = pickFolder() { library.folder = url } }
                }
                Text("Your songs live here as plain .lyric files. Renders, backups and releases are kept next to this folder.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Engine folder") {
                LabeledContent("Music engine") {
                    Text(engineFolder).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
                HStack {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: engineFolder)]) }
                    Button("Choose…") { if let url = pickFolder() { engineFolder = url.path } }
                }
                Label(Engine.isInstalled ? "Engine found." : "Engine not found in that folder (needs engine.py and .venv-llm).",
                      systemImage: Engine.isInstalled ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(Engine.isInstalled ? Color.secondary : Color.orange)
            }
            Section("Sound delay") {
                LabeledContent("Measured delay") {
                    HStack(spacing: 8) {
                        Text(measuredText).monospacedDigit()
                        Button("Check again") { outputReading = OutputDelay.measure() }
                    }
                }
                LabeledContent("Fine-tune") {
                    HStack(spacing: 8) {
                        Slider(value: $soundDelayOffsetMs, in: OutputDelay.manualRangeMs, step: 5)
                            .frame(width: 220)
                        Text("\(Int(soundDelayOffsetMs.rounded())) ms").monospacedDigit()
                            .frame(width: 56, alignment: .trailing)
                        Button("Reset") { soundDelayOffsetMs = 0 }
                            .disabled(soundDelayOffsetMs == 0)
                    }
                }
                Text("If words light up before you hear them, move this right.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .onAppear { outputReading = OutputDelay.measure() }
            Section("Notifications") {
                HStack {
                    Button("Allow Notifications") { Notifier.askPermission() }
                        .disabled(!Notifier.available)
                    Button("Open System Settings") {
                        if let u = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") { NSWorkspace.shared.open(u) }
                    }
                }
                Text("Lyric Studio tells you when a render queue finishes, even if you have switched to another app.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// "180 ms (Bluetooth)" for the sound output in use right now.
    private var measuredText: String {
        guard let r = outputReading else { return "…" }
        let ms = Int((r.seconds * 1000).rounded())
        return r.isBluetooth ? "\(ms) ms (Bluetooth)" : "\(ms) ms"
    }

    private func pickFolder() -> URL? {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        return p.runModal() == .OK ? p.url : nil
    }
}
