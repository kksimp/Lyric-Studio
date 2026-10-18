import SwiftUI

struct SettingsView: View {
    @Environment(Library.self) private var library
    @AppStorage("engineFolder") private var engineFolder = Engine.folder.path

    var body: some View {
        Form {
            LabeledContent("Songs folder") {
                HStack {
                    Text(library.folder.path).lineLimit(1).truncationMode(.middle)
                    Button("Change…") {
                        if let url = pickFolder() { library.folder = url }
                    }
                }
            }
            LabeledContent("Music engine") {
                HStack {
                    Text(engineFolder).lineLimit(1).truncationMode(.middle)
                    Button("Change…") {
                        if let url = pickFolder() { engineFolder = url.path }
                    }
                }
            }
            Text(Engine.isInstalled ? "Engine found." : "Engine not found in that folder (needs engine.py and .venv-llm).")
                .font(.caption).foregroundStyle(Engine.isInstalled ? Color.secondary : Color.orange)
        }
        .padding(20)
        .frame(width: 560)
    }

    private func pickFolder() -> URL? {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        return p.runModal() == .OK ? p.url : nil
    }
}
