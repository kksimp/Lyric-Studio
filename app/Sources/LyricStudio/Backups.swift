import Foundation

/// One earlier version of a song, as shown in the History list.
struct SongBackup: Identifiable, Equatable {
    var id: URL { url }
    let url: URL
    let date: Date
    let title: String
    let lineCount: Int
    let firstLine: String
}

/// Older copies of one `.lyric` file, kept in a folder of their own
/// (`<library>/../Backups/<song file name>/<date>.lyric`).
///
/// A copy of what was on disk is taken just before a save overwrites it, at most once a minute
/// (saves happen after every pause in typing), and the newest `keep` copies are kept.
struct SongBackups {
    let folder: URL
    /// Fewest seconds between two automatic copies.
    var minGap: TimeInterval = 60
    var keep = 100

    private static func formatter() -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return f
    }

    /// Copy `previousText` into the folder. Returns whether a copy was made.
    /// Skipped when it is identical to the newest copy, or (unless `force`) the newest is under `minGap` old.
    @discardableResult
    func record(previousText: String, now: Date = Date(), force: Bool = false) -> Bool {
        let fm = FileManager.default
        guard !previousText.isEmpty else { return false }
        if let newest = files().first {
            if (try? String(contentsOf: newest.url, encoding: .utf8)) == previousText { return false }
            if !force && now.timeIntervalSince(newest.date) < minGap { return false }
        }
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let base = Self.formatter().string(from: now)
            var url = folder.appendingPathComponent(base).appendingPathExtension("lyric")
            var n = 2
            while fm.fileExists(atPath: url.path) {  // two copies in the same second
                url = folder.appendingPathComponent("\(base) \(n)").appendingPathExtension("lyric")
                n += 1
            }
            try previousText.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            return false  // a failed backup must never stop the save itself
        }
        prune()
        return true
    }

    /// Every copy, newest first.
    func list() -> [SongBackup] {
        files().map { entry in
            let text = (try? String(contentsOf: entry.url, encoding: .utf8)) ?? ""
            let file = LyricFile(text: text)
            let lines = file.lyricLines
            return SongBackup(url: entry.url, date: entry.date, title: file.title, lineCount: lines.count,
                              firstLine: lines.first?.trimmingCharacters(in: .whitespaces) ?? "")
        }
    }

    private func files() -> [(url: URL, date: Date)] {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let formatter = Self.formatter()
        return urls.filter { $0.pathExtension == "lyric" }
            .map { url -> (url: URL, date: Date) in
                // "2026-10-18 21.04.30" or "2026-10-18 21.04.30 2": the first 19 characters are the date
                let name = url.deletingPathExtension().lastPathComponent
                if let d = formatter.date(from: String(name.prefix(19))) { return (url, d) }
                let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                return (url, modified ?? .distantPast)
            }
            .sorted { a, b in
                a.date != b.date ? a.date > b.date : Self.sequence(a.url) > Self.sequence(b.url)
            }
    }

    /// The "2", "3"… on copies made in the same second (none = 1), so "… 10" sorts after "… 9".
    static func sequence(_ url: URL) -> Int {
        let name = url.deletingPathExtension().lastPathComponent
        guard name.count > 19, let n = Int(name.dropFirst(19).trimmingCharacters(in: .whitespaces)) else { return 1 }
        return n
    }

    private func prune() {
        for old in files().dropFirst(keep) { try? FileManager.default.removeItem(at: old.url) }
    }
}
