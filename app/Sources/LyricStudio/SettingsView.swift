import SwiftUI

struct SettingsView: View {
    @Environment(Library.self) private var library
    @AppStorage("engineFolder") private var engineFolder = Engine.folder.path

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

    private func pickFolder() -> URL? {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        return p.runModal() == .OK ? p.url : nil
    }
}
