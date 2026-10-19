import AppKit
import Foundation
import Observation

/// One song in the sidebar: a `.lyric` file plus its parsed contents.
@Observable
final class Song: Identifiable, Hashable {
    let id: URL
    var url: URL { id }
    var file: LyricFile
    /// Last text written to / read from disk, to skip no-op saves.
    private var savedText: String
    /// Set once the file is trashed/forgotten, so a pending debounced save can't bring it back.
    var removed = false

    init(url: URL, file: LyricFile) {
        self.id = url
        self.file = file
        self.savedText = file.text
    }

    static func == (a: Song, b: Song) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }

    var isDirty: Bool { file.text != savedText }

    /// Writes the song. With `backups`, the version being replaced is copied there first.
    func save(backups: SongBackups? = nil) throws {
        let text = file.text
        guard !removed, text != savedText else { return }
        if let backups, let old = try? String(contentsOf: url, encoding: .utf8) { backups.record(previousText: old) }
        try text.write(to: url, atomically: true, encoding: .utf8)
        savedText = text
    }
}

/// Cheap-to-read facts about a song's files, cached so lists don't hit the disk on every redraw.
struct SongInfo {
    var takes = 0
    var newestTake: URL?
    var modified: Date?
    var cover: NSImage?
}

/// The song library: every `.lyric` file in the library folder, plus files opened from Finder.
@Observable
final class Library {
    static let shared = Library()

    private(set) var songs: [Song] = []
    var selection: Song.ID? {
        didSet { defaults.set(selection?.path, forKey: "lastSong") }
    }
    var lastError: String?
    /// Bumped whenever cached file facts (takes, cover, saved time) are refreshed, so views redraw.
    private(set) var infoRevision = 0
    @ObservationIgnored private var infoCache: [URL: SongInfo] = [:]

    private let defaults = UserDefaults.standard

    var folder: URL {
        get {
            if let p = defaults.string(forKey: "libraryFolder") { return URL(fileURLWithPath: p) }
            return FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Music/Lyric Studio/Songs", isDirectory: true)
        }
        set { defaults.set(newValue.path, forKey: "libraryFolder"); reload() }
    }

    /// Where everything the app makes lives: the folder that holds Songs, Renders, Backups, Releases, Voices.
    var appDataFolder: URL { folder.deletingLastPathComponent() }

    /// Where a song's renders go: <library>/../Renders/<file name>/
    func rendersFolder(for song: Song) -> URL {
        appDataFolder
            .appendingPathComponent("Renders", isDirectory: true)
            .appendingPathComponent(song.url.deletingPathExtension().lastPathComponent, isDirectory: true)
    }

    /// The cover picture a render writes next to the takes.
    func coverURL(for song: Song) -> URL { rendersFolder(for: song).appendingPathComponent("Cover.jpg") }

    /// When the song file was last written to disk.
    func modificationDate(for song: Song) -> Date? {
        (try? song.url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    /// How many takes (mp3 or wav, one per name) the song has rendered.
    func takeCount(for song: Song) -> Int { scanTakes(for: song).count }

    /// Cached takes, newest take, saved time and cover. Filled on first ask; `refreshInfo` re-reads it.
    func info(for song: Song) -> SongInfo {
        if let c = infoCache[song.id] { return c }
        let i = loadInfo(for: song)
        infoCache[song.id] = i
        return i
    }

    func refreshInfo(for song: Song) {
        infoCache[song.id] = loadInfo(for: song)
        infoRevision += 1
    }

    /// One URL per take name (mp3 preferred), newest first.
    private func scanTakes(for song: Song) -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: rendersFolder(for: song), includingPropertiesForKeys: [.creationDateKey])) ?? []
        let audio = files.filter { ["mp3", "wav"].contains($0.pathExtension) }
        let byName = Dictionary(grouping: audio) { $0.deletingPathExtension().lastPathComponent }
        func made(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast }
        return byName.values.compactMap { g in g.first { $0.pathExtension == "mp3" } ?? g.first }
            .sorted { made($0) > made($1) }
    }

    private func loadInfo(for song: Song) -> SongInfo {
        let takes = scanTakes(for: song)
        var cover: NSImage?
        if let full = NSImage(contentsOf: coverURL(for: song)) {
            // keep only a small copy in memory: rows show it at 36 pt
            let side: CGFloat = 96
            let small = NSImage(size: NSSize(width: side, height: side))
            small.lockFocus()
            let r = min(full.size.width, full.size.height)
            let from = NSRect(x: (full.size.width - r) / 2, y: (full.size.height - r) / 2, width: r, height: r)
            full.draw(in: NSRect(x: 0, y: 0, width: side, height: side), from: from, operation: .copy, fraction: 1)
            small.unlockFocus()
            cover = small
        }
        return SongInfo(takes: takes.count, newestTake: takes.first, modified: modificationDate(for: song), cover: cover)
    }

    /// Where earlier versions of a song are kept: <library>/../Backups/<file name>/
    func backups(for song: Song) -> SongBackups {
        SongBackups(folder: appDataFolder
            .appendingPathComponent("Backups", isDirectory: true)
            .appendingPathComponent(song.url.deletingPathExtension().lastPathComponent, isDirectory: true))
    }

    /// `.lyric` files opened from elsewhere (Finder, double-click), remembered across launches.
    private var externalPaths: [String] {
        get { defaults.stringArray(forKey: "externalSongs") ?? [] }
        set { defaults.set(newValue, forKey: "externalSongs") }
    }

    init() {
        reload()
        if let last = defaults.string(forKey: "lastSong") {  // reopen where you left off
            selection = songs.first { $0.url.path == last }?.id
        }
    }

    func reload() {
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var urls = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]))?
            .filter { $0.pathExtension == "lyric" } ?? []
        urls += externalPaths.map { URL(fileURLWithPath: $0) }.filter { fm.fileExists(atPath: $0.path) }
        // The same file can show up twice (a "opened from elsewhere" file inside a newly chosen library
        // folder): list it once, or the song list gets duplicate ids.
        var seen = Set<URL>()
        urls = urls.filter { seen.insert($0.standardizedFileURL).inserted }
        let existing = Dictionary(songs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        songs = urls.compactMap { url in
            if let s = existing[url] { return s }
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            return Song(url: url, file: Self.parse(text, url: url))
        }
        sortSongs()
    }

    private func sortSongs() {
        songs.sort { $0.file.title.localizedStandardCompare($1.file.title) == .orderedAscending }
    }

    func songs(with status: LyricFile.Status) -> [Song] { songs.filter { $0.file.status == status } }

    /// Opened from somewhere other than the library folder.
    func isExternal(_ song: Song) -> Bool { externalPaths.contains(song.url.path) }

    var selectedSong: Song? { songs.first { $0.id == selection } }

    @discardableResult
    func newSong() -> Song {
        var file = LyricFile()
        file.title = "New Song"
        let url = uniqueURL(for: file.title)
        let song = Song(url: url, file: file)
        do { try file.text.write(to: url, atomically: true, encoding: .utf8) } catch { lastError = error.localizedDescription }
        songs.append(song)
        sortSongs()
        selection = song.id
        return song
    }

    /// Open a `.lyric` file from anywhere. Files outside the library stay where they are.
    func open(_ url: URL) {
        let url = url.standardizedFileURL
        if let s = songs.first(where: { $0.url == url }) { selection = s.id; return }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            lastError = "Couldn't open \(url.lastPathComponent)."
            return
        }
        if url.deletingLastPathComponent().standardizedFileURL != folder.standardizedFileURL {
            externalPaths = Array(Set(externalPaths + [url.path]))
        }
        let song = Song(url: url, file: Self.parse(text, url: url))
        songs.append(song)
        sortSongs()
        selection = song.id
    }

    func setStatus(_ status: LyricFile.Status, for song: Song) {
        song.file.status = status
        save(song)
    }

    func save(_ song: Song) {
        let before = song.file.title
        let wasDirty = song.isDirty
        defer { if wasDirty && !song.isDirty { refreshInfo(for: song) } }
        do { try song.save(backups: backups(for: song)) } catch { lastError = "Couldn't save \(song.file.title): \(error.localizedDescription)" }
        // a renamed song moves to its place in the alphabetical list
        if song.file.title != before || !isSorted { sortSongs() }
    }

    private var isSorted: Bool {
        zip(songs, songs.dropFirst()).allSatisfy { $0.file.title.localizedStandardCompare($1.file.title) != .orderedDescending }
    }

    func saveAll() { songs.forEach(save) }

    /// Go back to an earlier version. The version being replaced is copied into the history first,
    /// so a restore can always be undone by restoring that copy.
    func restore(_ backup: SongBackup, for song: Song) {
        guard let text = try? String(contentsOf: backup.url, encoding: .utf8) else {
            lastError = "Couldn't read that earlier version."
            return
        }
        backups(for: song).record(previousText: song.file.text, force: true)
        song.file = Self.parse(text, url: song.url)
        save(song)
    }

    func moveToTrash(_ song: Song) {
        do {
            if externalPaths.contains(song.url.path) {
                externalPaths.removeAll { $0 == song.url.path }  // only forget it; it isn't ours
            } else {
                try FileManager.default.trashItem(at: song.url, resultingItemURL: nil)
            }
            song.removed = true
            songs.removeAll { $0.id == song.id }
            if selection == song.id { selection = nil }
        } catch { lastError = error.localizedDescription }
    }

    /// Plain lyric files have no `#title:`; use the file name.
    private static func parse(_ text: String, url: URL) -> LyricFile {
        var f = LyricFile(text: text)
        if !text.lowercased().contains("#title:") { f.title = url.deletingPathExtension().lastPathComponent }
        return f
    }

    private func uniqueURL(for title: String) -> URL {
        let base = title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        var url = folder.appendingPathComponent(base).appendingPathExtension("lyric")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(base) \(n)").appendingPathExtension("lyric")
            n += 1
        }
        return url
    }
}
