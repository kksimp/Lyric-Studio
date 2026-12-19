import AppKit
import Foundation

/// A named set of effects that can be dropped on any part of a song in one go ("Big hook",
/// "Spacey ad-lib"…). Built-ins plus your own, saved in ~/Music/Lyric Studio/FX Presets.json.
struct FXPreset: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    /// The effects with their settings; their times are replaced when the preset is applied.
    var layers: [VocalFXLayer]
    var builtIn = false

    /// This preset's effects placed on start...end (or on word spots).
    func apply(start: Double, end: Double, ranges: [[Double]]? = nil, target: String? = nil, bpm: Double) -> [VocalFXLayer] {
        layers.map { l in
            var x = l
            x.id = UUID()
            x.start = start
            x.end = end
            x.ranges = ranges
            x.target = target
            x.bpm = bpm
            x.enabled = true
            x.stemPath = nil
            return x
        }
    }

    static let builtIns: [FXPreset] = {
        func fx(_ k: VocalFXLayer.Kind, _ set: (inout VocalFXLayer) -> Void = { _ in }) -> VocalFXLayer {
            var l = VocalFXLayer(kind: k, start: 0, end: 1)
            set(&l)
            return l
        }
        return [
            FXPreset(name: "Hard auto-tune (T-Pain)", layers: [fx(.autotune) { $0.strength = 1 }], builtIn: true),
            FXPreset(name: "Natural pitch fix", layers: [fx(.autotune) { $0.strength = 0.4 }], builtIn: true),
            FXPreset(name: "Big hook", layers: [
                fx(.double) { $0.amount = -10 },
                fx(.reverb) { $0.size = 0.6; $0.amount = -14 },
                fx(.tone) { $0.treble = 2 },
            ], builtIn: true),
            FXPreset(name: "Spacey ad-lib", layers: [
                fx(.echo) { $0.note = "dotted-8th"; $0.wash = 0.7; $0.amount = -8 },
                fx(.pan) { $0.autoPan = true; $0.position = 0.8; $0.note = "half" },
            ], builtIn: true),
            FXPreset(name: "Phone call", layers: [fx(.radio), fx(.reverb) { $0.size = 0.2; $0.amount = -20 }], builtIn: true),
            FXPreset(name: "Stutter drop", layers: [fx(.stutter) { $0.note = "16th" }, fx(.beatMute) { $0.amount = -60 }],
                     builtIn: true),
            FXPreset(name: "Swell in", layers: [fx(.swell) { $0.size = 0.6; $0.amount = -6 }], builtIn: true),
            FXPreset(name: "Club pump", layers: [fx(.beatPump) { $0.amount = -8 }], builtIn: true),
            FXPreset(name: "Warm vocal", layers: [fx(.tone) { $0.bass = 3; $0.treble = -2 }], builtIn: true),
            FXPreset(name: "Bright vocal", layers: [fx(.tone) { $0.bass = -2; $0.treble = 4 }], builtIn: true),
        ]
    }()
}

enum PresetStore {
    static var url: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/Lyric Studio/FX Presets.json")
    }

    static func mine() -> [FXPreset] {
        guard let d = try? Data(contentsOf: url), let p = try? JSONDecoder().decode([FXPreset].self, from: d) else { return [] }
        return p
    }

    static var all: [FXPreset] { FXPreset.builtIns + mine() }

    static func save(_ p: FXPreset) {
        var p = p
        // a name that matches a built-in would be hidden behind it (find() prefers the built-in)
        if FXPreset.builtIns.contains(where: { $0.name.lowercased() == p.name.lowercased() }) { p.name += " (mine)" }
        keepCopyIfUnreadable()
        var list = mine().filter { $0.name.lowercased() != p.name.lowercased() }
        list.append(p)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(list) { try? d.write(to: url, options: .atomic) }
    }

    static func delete(_ p: FXPreset) {
        keepCopyIfUnreadable()
        let list = mine().filter { $0.id != p.id }
        if let d = try? JSONEncoder().encode(list) { try? d.write(to: url, options: .atomic) }
    }

    /// If the presets file exists but can't be read, set it aside before it is overwritten with a short list.
    private static func keepCopyIfUnreadable() {
        let fm = FileManager.default
        guard let d = try? Data(contentsOf: url), (try? JSONDecoder().decode([FXPreset].self, from: d)) == nil else { return }
        let bak = url.deletingLastPathComponent().appendingPathComponent("FX Presets (unreadable).json")
        try? fm.removeItem(at: bak)
        try? fm.copyItem(at: url, to: bak)
    }

    /// Best match for a name the chat (or you) typed: exact, then contains, then shared words.
    static func find(_ name: String) -> FXPreset? {
        let n = name.lowercased()
        let all = self.all
        if let p = all.first(where: { $0.name.lowercased() == n }) { return p }
        if let p = all.first(where: { $0.name.lowercased().contains(n) || n.contains($0.name.lowercased()) }) { return p }
        let words = Set(n.split { !$0.isLetter }.map(String.init).filter { $0.count > 2 })
        return all.max { a, b in
            Set(a.name.lowercased().split { !$0.isLetter }.map(String.init)).intersection(words).count <
                Set(b.name.lowercased().split { !$0.isLetter }.map(String.init)).intersection(words).count
        }.flatMap { p in
            Set(p.name.lowercased().split { !$0.isLetter }.map(String.init)).intersection(words).isEmpty ? nil : p
        }
    }

    /// Ask for a name (a small alert with a text field).
    @MainActor
    static func askName(_ suggestion: String) -> String? {
        let a = NSAlert()
        a.messageText = "Save as a preset"
        a.informativeText = "Name it, then use it on any part of any song (from the effect window or by asking in chat)."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = suggestion
        a.accessoryView = field
        a.window.initialFirstResponder = field
        a.addButton(withTitle: "Save")
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return nil }
        let name = field.stringValue.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }
}
