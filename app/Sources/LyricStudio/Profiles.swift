import AppKit
import SwiftUI

/// A named sound profile, like "Kaleb's rap mix": words that describe a sound, shared by any song that picks it.
/// Songs you own can be measured to suggest words; only the words are kept, never the song or its name.
struct SoundProfile: Codable, Identifiable, Equatable {
    var name: String
    var style: String = ""          // comma-separated words, added in front of the song's own style
    var avoid: String = ""          // words never sent, even if the song's style has them
    var bpm: Int? = nil             // older single "usual tempo" (kept for old files)
    var bpmLow: Int? = nil          // tempo range: songs with this profile and no fixed tempo pick one in it
    var bpmHigh: Int? = nil
    var keys: [String]? = nil       // keys typed by hand; nil = from the measured songs
    var notes: String = ""
    var measured: [Measured] = []   // what each analyzed song suggested (file name for your memory only)
    var effects: [String] = []      // effects you like (app names: echo, autotune, stutter…); chat uses them tastefully

    var id: String { name }

    init(name: String, style: String = "", avoid: String = "", bpm: Int? = nil, notes: String = "",
         measured: [Measured] = [], effects: [String] = [], bpmLow: Int? = nil, bpmHigh: Int? = nil) {
        self.name = name; self.style = style; self.avoid = avoid; self.bpm = bpm
        self.notes = notes; self.measured = measured; self.effects = effects
        self.bpmLow = bpmLow; self.bpmHigh = bpmHigh
    }

    /// The tempo range for songs: set by hand, else the middle half of the measured songs, else usual tempo ±8.
    var tempoRange: ClosedRange<Int>? {
        if let lo = bpmLow, let hi = bpmHigh, lo > 0, hi > 0 { return min(lo, hi)...max(lo, hi) }
        return Self.middleRange(measured.compactMap(\.bpm)) ?? bpm.map { max(50, $0 - 8)...min(200, $0 + 8) }
    }

    /// Keys a take can pick from: typed by hand, else keys heard in 2+ measured songs, topped up to 3 with
    /// other measured keys in the most common mode (minor or major).
    var keyChoices: [String] {
        if let keys, !keys.isEmpty { return keys }
        var count: [String: Int] = [:], order: [String] = []
        for k in measured.compactMap(\.key) where !k.isEmpty {
            if count[k] == nil { order.append(k) }
            count[k, default: 0] += 1
        }
        var out = order.filter { count[$0]! >= 2 }.sorted { count[$0]! > count[$1]! }
        let minor = order.filter { $0.hasSuffix("minor") }.count, major = order.count - minor
        let mode = minor >= major ? "minor" : "major"
        for k in order where out.count < 3 && k.hasSuffix(mode) && !out.contains(k) { out.append(k) }
        return out
    }

    /// 25th to 75th percentile, so one unusually fast or slow song doesn't stretch the range.
    static func middleRange(_ bpms: [Int]) -> ClosedRange<Int>? {
        let b = bpms.filter { $0 > 0 }.sorted()
        guard !b.isEmpty else { return nil }
        if b.count < 4 { return b.first!...b.last! }
        func at(_ q: Double) -> Int {
            let x = q * Double(b.count - 1), i = Int(x), f = x - Double(i)
            return i + 1 < b.count ? Int((Double(b[i]) * (1 - f) + Double(b[i + 1]) * f).rounded()) : b[i]
        }
        return at(0.25)...at(0.75)
    }

    // older profile files have no effects; missing keys get defaults
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        style = try c.decodeIfPresent(String.self, forKey: .style) ?? ""
        avoid = try c.decodeIfPresent(String.self, forKey: .avoid) ?? ""
        bpm = try c.decodeIfPresent(Int.self, forKey: .bpm)
        bpmLow = try c.decodeIfPresent(Int.self, forKey: .bpmLow)
        bpmHigh = try c.decodeIfPresent(Int.self, forKey: .bpmHigh)
        keys = try c.decodeIfPresent([String].self, forKey: .keys)
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        measured = try c.decodeIfPresent([Measured].self, forKey: .measured) ?? []
        effects = try c.decodeIfPresent([String].self, forKey: .effects) ?? []
    }

    struct Measured: Codable, Equatable, Identifiable {
        var file: String
        var words: [String]
        var bpm: Int?
        var key: String?
        var delivery: String?
        var effects: [String]? = nil
        var id: String { file }
    }

    static func words(_ s: String) -> [String] {
        s.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// Profile words first, then the song's own words; no repeats, nothing on the avoid list.
    static func merged(profile: SoundProfile?, song: String) -> String {
        guard let profile else { return song }
        let avoid = Set(words(profile.avoid).map { $0.lowercased() })
        var seen = Set<String>(), out: [String] = []
        for w in words(profile.style) + words(song) {
            let k = w.lowercased()
            if avoid.contains(k) || seen.contains(k) { continue }
            seen.insert(k); out.append(w)
        }
        return out.joined(separator: ", ")
    }
}

/// Profiles live as one JSON file each in ~/Music/Lyric Studio/Profiles (next to Songs).
enum ProfileStore {
    static var folder: URL {
        let songs = UserDefaults.standard.string(forKey: "libraryFolder").map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/Lyric Studio/Songs", isDirectory: true)
        return songs.deletingLastPathComponent().appendingPathComponent("Profiles", isDirectory: true)
    }

    static func fileName(_ name: String) -> String {
        let bad = CharacterSet(charactersIn: "/:\\")
        return name.components(separatedBy: bad).joined(separator: "-") + ".json"
    }

    static func all() -> [SoundProfile] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        var out: [SoundProfile] = []
        for f in files where f.pathExtension == "json" {
            if let d = try? Data(contentsOf: f), let p = try? JSONDecoder().decode(SoundProfile.self, from: d) { out.append(p) }
        }
        return out.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func load(_ name: String?) -> SoundProfile? {
        guard let name, !name.isEmpty else { return nil }
        let f = folder.appendingPathComponent(fileName(name))
        guard let d = try? Data(contentsOf: f) else { return nil }
        return try? JSONDecoder().decode(SoundProfile.self, from: d)
    }

    static func save(_ p: SoundProfile) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try e.encode(p).write(to: folder.appendingPathComponent(fileName(p.name)), options: .atomic)
    }

    static func delete(_ name: String) {
        try? FileManager.default.trashItem(at: folder.appendingPathComponent(fileName(name)), resultingItemURL: nil)
    }
}

extension LyricFile {
    /// The song's picked profile name (`#profile:` line), if any.
    var profileName: String? { header("profile") }

    /// Copy the picked profile's tempo range into the song (`#bpm_range:`), so each take picks a tempo in it
    /// when the song's own tempo is Auto. Called when the profile is picked and before every render.
    mutating func syncProfileTempo() {
        let p = ProfileStore.load(profileName)
        let range = p?.tempoRange.map { "\($0.lowerBound)-\($0.upperBound)" }
        let keys = p.map { $0.keyChoices.joined(separator: "|") }.flatMap { $0.isEmpty ? nil : $0 }
        // only touch the file when something changed (no needless "edited" marks)
        if header("bpm_range") != range { setHeader("bpm_range", range) }
        if header("key_choices") != keys { setHeader("key_choices", keys) }
    }

    /// "A# minor, C minor or E minor" when the song follows its profile's keys.
    var keyChoicesLabel: String? {
        guard let v = header("key_choices") else { return nil }
        let k = v.split(separator: "|").map(String.init)
        return k.count < 2 ? k.first : k.dropLast().joined(separator: ", ") + " or " + k.last!
    }

    /// "107–125" when the song follows its profile's tempo range.
    var tempoRangeLabel: String? {
        guard let v = header("bpm_range") else { return nil }
        return v.replacingOccurrences(of: "-", with: "–")
    }

    /// What renders send as the style: the profile's words, then the song's.
    var renderStyle: String { SoundProfile.merged(profile: ProfileStore.load(profileName), song: style) }
}

/// The Beat step's "Sound profile" picker.
struct ProfilePicker: View {
    @Bindable var song: Song
    @State private var names: [String] = []

    var body: some View {
        HStack(spacing: 8) {
            Picker("Sound profile", selection: Binding(
                get: { song.file.profileName ?? "" },
                set: { v in
                    song.file.setHeader("profile", v.isEmpty ? nil : v)
                    song.file.syncProfileTempo()
                })) {
                Text("None").tag("")
                ForEach(names, id: \.self) { Text($0).tag($0) }
                if let n = song.file.profileName, !names.contains(n) { Text("\(n) (missing)").tag(n) }
            }
            .fixedSize()
            .help("A profile's words go in front of this song's style every time it renders. Make profiles in the Sound profiles tab.")
            if let p = ProfileStore.load(song.file.profileName), !p.style.isEmpty {
                Text(p.style).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
            }
        }
        .onAppear { names = ProfileStore.all().map(\.name) }
    }
}

/// The Sound profiles tab: make, edit and measure named profiles, plus what the taste index learned.
struct ProfilesView: View {
    private let taste = TasteStore.shared
    @State private var profiles: [SoundProfile] = []
    @State private var selected: String?
    @State private var draft = SoundProfile(name: "")
    @State private var busy = false
    @State private var status: String?
    @State private var newName = ""
    @State private var saved = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Sound profiles").font(.title2.weight(.semibold))
                Text("A profile is your sound in words, like “Kaleb's rap mix”. Pick one on any song's Beat step and its words go in front of that song's style. Measure songs you own to get word ideas: only the words are kept, never the song, and no artist names are ever used.")
                    .foregroundStyle(.secondary)
                listBox
                if selected != nil { editor }
                learned
            }
            .padding(24)
            .frame(maxWidth: 720, alignment: .leading)
        }
        .onAppear(perform: reload)
    }

    private var listBox: some View {
        GroupBox("Your profiles") {
            VStack(alignment: .leading, spacing: 8) {
                if profiles.isEmpty {
                    Text("None yet. Name one below to start.").foregroundStyle(.secondary)
                }
                FlowLayout(spacing: 6) {
                    ForEach(profiles) { p in
                        Button(p.name) { open(p) }
                            .buttonStyle(.bordered)
                            .tint(selected == p.name ? Theme.accent : .gray)
                    }
                }
                HStack {
                    TextField("New profile name, e.g. Kaleb's rap mix", text: $newName)
                        .textFieldStyle(.roundedBorder).frame(maxWidth: 320)
                        .onSubmit(create)
                    Button("Make it", action: create)
                        .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(4)
        }
    }

    private var editor: some View {
        GroupBox(draft.name) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Sound words (comma-separated)").font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $draft.style)
                    .frame(height: 64).scrollContentBackground(.hidden).padding(6)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                Text("Never use these words").font(.caption).foregroundStyle(.secondary)
                TextField("e.g. acoustic guitar, female vocals", text: $draft.avoid).textFieldStyle(.roundedBorder)
                HStack {
                    Text("Tempo range").font(.caption).foregroundStyle(.secondary)
                    TextField(draft.tempoRange.map { "\($0.lowerBound)" } ?? "low", value: $draft.bpmLow, format: .number)
                        .frame(width: 60).textFieldStyle(.roundedBorder)
                    Text("to")
                    TextField(draft.tempoRange.map { "\($0.upperBound)" } ?? "high", value: $draft.bpmHigh, format: .number)
                        .frame(width: 60).textFieldStyle(.roundedBorder)
                    Text("BPM").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                }
                HStack {
                    Text("Keys").font(.caption).foregroundStyle(.secondary)
                    TextField(draft.keyChoices.joined(separator: ", ").isEmpty ? "e.g. A# minor, C minor" : draft.keyChoices.joined(separator: ", "),
                              text: Binding(get: { (draft.keys ?? []).joined(separator: ", ") },
                                            set: { v in let k = SoundProfile.words(v); draft.keys = k.isEmpty ? nil : k }))
                        .textFieldStyle(.roundedBorder)
                }
                Text(draft.tempoRange.map { r in
                    "Songs on Auto tempo pick a tempo between \(r.lowerBound) and \(r.upperBound) each take, and on Auto key one of these keys"
                        + (draft.bpmLow == nil ? " (from the songs you measured; type to change)." : ".")
                } ?? "Measure songs or type a range; songs on Auto then pick a tempo and key from here each take.")
                    .font(.caption).foregroundStyle(.secondary)
                TextField("Notes for yourself", text: $draft.notes).textFieldStyle(.roundedBorder)
                Text("Effects I like (the chat uses these tastefully: hooks, transitions, standout words; never everything at once)")
                    .font(.caption).foregroundStyle(.secondary)
                FlowLayout(spacing: 6) {
                    ForEach(Self.allEffects, id: \.self) { e in
                        let on = draft.effects.contains(e)
                        Button(e) { if on { draft.effects.removeAll { $0 == e } } else { draft.effects.append(e) } }
                            .buttonStyle(.bordered).controlSize(.small)
                            .tint(on ? Theme.accent : .gray)
                    }
                }

                HStack {
                    Button { analyze() } label: { Label("Measure a song I own…", systemImage: "waveform.badge.magnifyingglass") }
                        .disabled(busy)
                        .help("Pick an MP3 or WAV. I measure tempo, key, brightness, bass, rapped vs sung, and the instruments and feel (a 780 MB listening model downloads the first time). Takes a few minutes.")
                    if busy { ProgressView().controlSize(.small); Text("Listening… a few minutes").font(.caption).foregroundStyle(.secondary) }
                    Spacer()
                }
                if let status { Text(status).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }

                ForEach(draft.measured) { m in measuredRow(m) }

                HStack {
                    Button("Save") { save() }.keyboardShortcut("s").disabled(saved)
                    if saved { Text("Saved").font(.caption).foregroundStyle(.secondary) }
                    Spacer()
                    Button("Delete profile", role: .destructive) {
                        ProfileStore.delete(draft.name); selected = nil; reload()
                    }
                }
            }
            .padding(4)
            .onChange(of: draft) { _, _ in saved = false }
        }
    }

    private func measuredRow(_ m: SoundProfile.Measured) -> some View {
        let have = Set(SoundProfile.words(draft.style).map { $0.lowercased() })
        let fresh = m.words.filter { !have.contains($0.lowercased()) && !$0.hasSuffix(" BPM") }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("From “\(m.file)”").font(.callout.weight(.medium))
                Text([m.bpm.map { "\($0) BPM" }, m.key, m.delivery].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button { draft.measured.removeAll { $0.file == m.file } } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless).help("Forget this measurement")
            }
            FlowLayout(spacing: 6) {
                ForEach(fresh, id: \.self) { w in
                    Button("+ \(w)") { add([w]) }.buttonStyle(.bordered).controlSize(.small)
                }
            }
            HStack {
                if !fresh.isEmpty { Button("Add all") { add(fresh) }.controlSize(.small) }
                let fx = (m.effects ?? []).filter { Self.allEffects.contains($0) && !draft.effects.contains($0) }
                if !fx.isEmpty {
                    Button("Like its effects: \(fx.joined(separator: ", "))") { draft.effects += fx }.controlSize(.small)
                }
            }
        }
        .padding(8)
        .background(Theme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    static let allEffects = ["reverb", "echo", "autotune", "double", "ai_harmonies", "stutter", "swell", "radio",
                             "pan", "beat_pump", "beat_dropout", "filter_build", "tape_stop", "riser"]

    private var learned: some View {
        let p = taste.profile
        return GroupBox("What Lyric Studio learned from your takes") {
            VStack(alignment: .leading, spacing: 8) {
                Text("You keep going back to").font(.caption).foregroundStyle(.secondary)
                chips(p.liked, empty: "Nothing yet. Give takes a thumbs up on the Beat step.")
                Text("You skip").font(.caption).foregroundStyle(.secondary)
                chips(p.disliked, empty: "Nothing yet.")
                Text(p.bpm.map { "You tend to keep songs around \($0) BPM." } ?? "Not enough takes yet for a tempo.")
                if selected != nil, !p.liked.isEmpty {
                    Button("Add what I keep going back to") { add(p.liked) }.controlSize(.small)
                }
                Text("Learned from \(p.takes) take\(p.takes == 1 ? "" : "s").").font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(4)
        }
    }

    @ViewBuilder private func chips(_ w: [String], empty: String) -> some View {
        if w.isEmpty {
            Text(empty).foregroundStyle(.secondary)
        } else {
            FlowLayout(spacing: 6) {
                ForEach(w, id: \.self) { Text($0).padding(.horizontal, 8).padding(.vertical, 3).background(.quaternary, in: Capsule()) }
            }
        }
    }

    // MARK: actions

    private func reload() {
        profiles = ProfileStore.all()
        if selected == nil, let first = profiles.first { open(first) }
    }

    private func open(_ p: SoundProfile) {
        selected = p.name; draft = p; status = nil
        DispatchQueue.main.async { saved = true }
    }

    private func add(_ words: [String]) {
        let have = Set(SoundProfile.words(draft.style).map { $0.lowercased() })
        let new = words.filter { !have.contains($0.lowercased()) }
        if new.isEmpty { return }
        draft.style = (SoundProfile.words(draft.style) + new).joined(separator: ", ")
    }

    private func create() {
        let n = newName.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        if let p = profiles.first(where: { $0.name.lowercased() == n.lowercased() }) { open(p); newName = ""; return }
        let p = SoundProfile(name: n)
        do { try ProfileStore.save(p) } catch { status = "Couldn't save: \(error.localizedDescription)" }
        newName = ""
        profiles = ProfileStore.all()
        open(p)
    }

    private func save() {
        do { try ProfileStore.save(draft); saved = true; profiles = ProfileStore.all() }
        catch { status = "Couldn't save: \(error.localizedDescription)" }
    }

    private func analyze() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = false
        panel.message = "Pick a song you own. Only words about its sound are kept."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        busy = true
        status = nil
        Task { @MainActor in
            defer { busy = false }
            do {
                let r = try await Engine.quick(["reference", url.path, "--deep"])
                let m = SoundProfile.Measured(file: url.deletingPathExtension().lastPathComponent,
                                              words: (r["words"] as? [String]) ?? [],
                                              bpm: r["bpm"] as? Int, key: r["key"] as? String,
                                              delivery: r["delivery"] as? String,
                                              effects: r["effects"] as? [String])
                draft.measured.removeAll { $0.file == m.file }
                draft.measured.insert(m, at: 0)
                var notes: [String] = []
                if let e = r["delivery_error"] as? String { notes.append("Couldn't judge rapped vs sung: \(e)") }
                if let e = r["tags_error"] as? String { notes.append("Couldn't name the instruments: \(e)") }
                status = notes.isEmpty ? "Tap words to add them, then Save." : notes.joined(separator: "\n")
            } catch {
                status = "Couldn't listen to “\(url.lastPathComponent)”: \(error.localizedDescription)"
            }
        }
    }
}
