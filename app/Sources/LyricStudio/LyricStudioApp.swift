import AppKit
import SwiftUI
import UserNotifications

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
                .tint(Theme.accent)
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Song") { library.newSong() }.keyboardShortcut("n")
                Button("Open…") { openPanel() }.keyboardShortcut("o")
            }
            CommandMenu("Step") {
                Button("Lyrics") { Navigation.shared.go(0) }.keyboardShortcut("1")
                Button("Beat") { Navigation.shared.go(1) }.keyboardShortcut("2")
                Button("Edit") { Navigation.shared.go(2) }.keyboardShortcut("3")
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
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: NSApplication, open urls: [URL]) {
        urls.filter { $0.pathExtension == "lyric" }.forEach(Library.shared.open)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if Notifier.available { UNUserNotificationCenter.current().delegate = self }
        _ = RenderQueue.shared   // a queue planned for tonight picks up its start time
        // previews and mixes from earlier runs (~37 MB each) live in the temp folder: clear them
        let tmp = FileManager.default.temporaryDirectory
        let old = (try? FileManager.default.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil)) ?? []
        for u in old where u.lastPathComponent.hasPrefix("LyricStudio-") { try? FileManager.default.removeItem(at: u) }
    }

    /// Show "queue done" even while the app is in front.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    func applicationWillTerminate(_ notification: Notification) {
        Library.shared.saveAll()
        Engine.stopAll()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

import UniformTypeIdentifiers

extension UTType {
    /// Declared in Info.plist (UTExportedTypeDeclarations).
    static let lyric = UTType(exportedAs: "com.kksimp.lyricstudio.lyric", conformingTo: .plainText)
}
