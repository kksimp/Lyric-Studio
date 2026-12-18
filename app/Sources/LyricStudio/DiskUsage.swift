import Foundation

/// One thing taking space on disk, for the "Disk and models" screen.
struct DiskItem: Identifiable, Equatable, Sendable {
    enum Group: Int, CaseIterable, Sendable {
        case models, songs, other
        var title: String {
            switch self {
            case .models: "AI models"
            case .songs: "Your songs' files"
            case .other: "Tools"
            }
        }
    }
    /// How the one-tap delete works; items without one are shown for their size only.
    enum Removal: Sendable {
        case delete   // gone for good (models can be downloaded again)
        case trash    // Move to Trash (your own files); the space frees when the Trash is emptied
    }

    var id: String { url.path }
    let group: Group
    let title: String
    let detail: String
    let url: URL
    let bytes: Int64
    let removal: Removal?
    /// What the confirmation says will happen.
    let consequence: String
}

enum DiskUsageError: LocalizedError {
    case outsideKnownFolders(String)
    var errorDescription: String? {
        switch self {
        case .outsideKnownFolders(let p): "Won't delete \(p): it's outside the folders Lyric Studio manages."
        }
    }
}

enum DiskUsage {
    /// Models the engine downloads (relative to the engine folder), what each is for, and what deleting it costs.
    static let engineModels: [(path: String, title: String, detail: String, consequence: String)] = [
        ("models/gguf/acestep-v15-sft-Q8_0.gguf", "Final song model (SFT)",
         "Makes Final songs and Best-quality bakes.",
         "Final songs and Best bakes stop working until it is downloaded again (engine/setup.sh does that)."),
        ("models/gguf/acestep-5Hz-lm-4B-Q6_K.gguf", "Final planner (4B)",
         "Plans the song before a Final render.",
         "Final songs stop working until it is downloaded again (engine/setup.sh does that)."),
        ("models/gguf/acestep-v15-turbo-Q8_0.gguf", "Draft song model (turbo)",
         "Makes Draft songs and Fast bakes.",
         "Drafts and Fast bakes stop working until it is downloaded again (engine/setup.sh does that)."),
        ("models/gguf/acestep-5Hz-lm-0.6B-Q8_0.gguf", "Draft planner (0.6B)",
         "Plans the song before a Draft render.",
         "Drafts stop working until it is downloaded again (engine/setup.sh does that)."),
        ("models/gguf/acestep-v15-base-Q8_0.gguf", "Single-instrument edit model (base)",
         "Only used to re-play one instrument, like a bass drop.",
         "Those instrument edits stop working until it is downloaded again (engine/setup.sh does that)."),
        ("models/gguf/Qwen3-Embedding-0.6B-Q8_0.gguf", "Style reader",
         "Turns your style text into something the song model understands. Every song needs it.",
         "No song can be made until it is downloaded again (engine/setup.sh does that)."),
        ("models/gguf/vae-BF16.gguf", "Sound decoder",
         "Turns the model's output into audio. Every song needs it.",
         "No song can be made until it is downloaded again (engine/setup.sh does that)."),
        ("models/llm/Qwen3.5-4B-MLX-4bit", "Lyric helper and chat (Qwen3.5 4B)",
         "Suggests sections, plans chat edits, helps with lyrics.",
         "Lyric suggestions and the chat bar stop working until it is downloaded again (engine/setup.sh does that)."),
        ("models/image/flux2-klein-4b-q4", "Album art model (FLUX.2 klein 4B)",
         "Makes cover art and TikTok backgrounds.",
         "Album art stops working until it is downloaded again (engine/setup.sh does that)."),
        ("seed-vc/checkpoints", "Voice copier models (Seed-VC)",
         "Sing a take in your own voice.",
         "They download again by themselves the next time you use the voice copier."),
    ]

    /// Python setups and builds; shown so you can see where the space goes, but not deletable here.
    static let engineTools: [(path: String, title: String, detail: String)] = [
        (".venv-llm", "Main Python setup", "Engine, lyric helper, vocal splitter, word finder."),
        (".venv-fa", "Word aligner Python setup", "Puts words on their syllables."),
        (".venv-img", "Album art Python setup", "Runs the album art model."),
        (".venv-vc", "Voice copier Python setup", "Runs Seed-VC."),
        ("acestep.cpp", "Song engine (acestep.cpp)", "The built music generator."),
        ("tools", "Image sharpener", "Real-ESRGAN, for 3000x3000 covers."),
    ]

    /// Everything Lyric Studio keeps on disk that exists right now, biggest groups first.
    /// - Parameters:
    ///   - engine: the engine folder (`models/`, `.venv-*`, ...)
    ///   - appData: the folder holding Songs, Renders, Backups, Releases and Voices
    ///   - home: the user's home folder (for the shared Hugging Face download cache)
    static func scan(engine: URL, appData: URL, home: URL) -> [DiskItem] {
        let fm = FileManager.default
        var items: [DiskItem] = []

        func add(_ group: DiskItem.Group, _ title: String, _ detail: String, _ url: URL,
                 _ removal: DiskItem.Removal?, _ consequence: String = "") {
            guard fm.fileExists(atPath: url.path) else { return }
            items.append(DiskItem(group: group, title: title, detail: detail, url: url, bytes: size(of: url),
                                  removal: removal, consequence: consequence))
        }

        for m in engineModels {
            add(.models, m.title, m.detail, engine.appendingPathComponent(m.path), .delete, m.consequence)
        }
        add(.models, "Shared download cache (Whisper, vocal splitter)",
            "Hugging Face's cache on this Mac. Other apps may keep models here too.",
            home.appendingPathComponent(".cache/huggingface/hub"), .delete,
            "Whisper and the vocal splitter download again the next time you find words. Other apps that use this cache would re-download theirs too.")

        let renders = appData.appendingPathComponent("Renders", isDirectory: true)
        let songFolders = (try? fm.contentsOfDirectory(at: renders, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        for dir in songFolders.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending })
        where (try? dir.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
            add(.songs, "Takes of “\(dir.lastPathComponent)”",
                "Every take, layer file and TikTok clip made for this song.", dir, .trash,
                "All takes and clips of this song go to the Trash. The .lyric file itself is not touched.")
        }
        add(.songs, "Version history", "Earlier copies of your lyric files.",
            appData.appendingPathComponent("Backups", isDirectory: true), .trash,
            "Every earlier copy of every song goes to the Trash, so Restore will have nothing to go back to.")
        add(.songs, "Releases", "Finished release folders (mastered WAV, cover, clips).",
            appData.appendingPathComponent("Releases", isDirectory: true), nil)
        add(.songs, "Your voice recordings", "Clips for the voice copier.",
            appData.appendingPathComponent("Voices", isDirectory: true), nil)

        for t in engineTools { add(.other, t.title, t.detail, engine.appendingPathComponent(t.path), nil) }
        return items
    }

    /// Size on disk of a file or a whole folder, in bytes.
    static func size(of url: URL) -> Int64 {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileSizeKey, .isRegularFileKey]
        func bytes(_ u: URL) -> Int64 {
            guard let v = try? u.resourceValues(forKeys: keys) else { return 0 }
            return Int64(v.totalFileAllocatedSize ?? v.fileSize ?? 0)
        }
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue { return bytes(url) }
        guard let walker = fm.enumerator(at: url, includingPropertiesForKeys: Array(keys)) else { return 0 }
        var total: Int64 = 0
        for case let u as URL in walker where (try? u.resourceValues(forKeys: keys))?.isRegularFile == true {
            total += bytes(u)
        }
        return total
    }

    /// Free space on the volume holding `url`, if it can be read.
    static func freeSpace(at url: URL) -> Int64? {
        let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return v?.volumeAvailableCapacityForImportantUsage
    }

    static func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// True when `url` is strictly inside `root` (not `root` itself), following symlinks.
    static func isInside(_ url: URL, root: URL) -> Bool {
        let u = url.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let r = root.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        return u.count > r.count && Array(u.prefix(r.count)) == r
    }

    /// Delete an item, but only if it sits inside one of `allowedRoots`.
    static func remove(_ item: DiskItem, allowedRoots: [URL]) throws {
        guard let how = item.removal else { return }
        guard allowedRoots.contains(where: { isInside(item.url, root: $0) }) else {
            throw DiskUsageError.outsideKnownFolders(item.url.path)
        }
        switch how {
        case .delete: try FileManager.default.removeItem(at: item.url)
        case .trash: try FileManager.default.trashItem(at: item.url, resultingItemURL: nil)
        }
    }
}
