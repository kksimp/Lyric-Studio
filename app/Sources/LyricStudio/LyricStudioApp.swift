import AppKit
import SwiftUI

@main
struct LyricStudioApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @State private var library = Library.shared

    var body: some Scene {
        // One window: Finder "open" events go to the AppDelegate instead of spawning windows.
        Window("Lyric Studio", id: "main") {
            ContentView()
                .environment(library)
                .frame(minWidth: 900, minHeight: 600)
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Song") { library.newSong() }.keyboardShortcut("n")
                Button("Open…") { openPanel() }.keyboardShortcut("o")
            }
            CommandGroup(after: .saveItem) {
                Button("Save") { library.saveAll() }.keyboardShortcut("s")
            }
        }
        Settings {
            SettingsView().environment(library)
        }
    }

    private func openPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.lyric]
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { panel.urls.forEach(library.open) }
    }
}

/// Receives `.lyric` files double-clicked in Finder or dropped on the Dock icon.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func application(_ application: NSApplication, open urls: [URL]) {
        urls.filter { $0.pathExtension == "lyric" }.forEach(Library.shared.open)
    }

    func applicationWillTerminate(_ notification: Notification) {
        Library.shared.saveAll()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

import UniformTypeIdentifiers

extension UTType {
    /// Declared in Info.plist (UTExportedTypeDeclarations).
    static let lyric = UTType(exportedAs: "com.kksimp.lyricstudio.lyric", conformingTo: .plainText)
}
