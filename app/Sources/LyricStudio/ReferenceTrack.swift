import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// What `engine.py reference` heard in a song you like: tempo, key and feel as style words.
struct ReferenceInfo: Decodable, Equatable {
    let file: String
    let bpm: Int?
    let key: String?
    let key_confidence: Double?
    let words: [String]

    /// The words for the style box: the tempo goes in the song's BPM setting instead.
    var styleWords: [String] { words.filter { !$0.hasSuffix(" BPM") } }

    var summary: String {
        ([bpm.map { "\($0) BPM" }, key].compactMap { $0 } + styleWords.filter { $0 != "minor key" && $0 != "major key" })
            .joined(separator: " · ")
    }
}

extension LyricFile {
    /// A header value such as "bpm" or "key" (nil when unset or 0).
    func header(_ key: String) -> String? {
        otherHeaders.first { $0.key == key }.map { $0.value }.flatMap { $0.isEmpty || $0 == "0" ? nil : $0 }
    }

    /// Set (or with nil, remove) a header line, keeping its place in the file.
    mutating func setHeader(_ key: String, _ value: String?) {
        if let i = otherHeaders.firstIndex(where: { $0.key == key }) {
            if let value { otherHeaders[i].value = value } else { otherHeaders.remove(at: i) }
        } else if let value {
            otherHeaders.append((key: key, value: value))
        }
    }

    /// Add style words that aren't in the style yet, comma-separated.
    mutating func addStyle(_ words: [String]) {
        let have = Set(style.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() })
        let new = words.filter { !have.contains($0.lowercased()) }
        guard !new.isEmpty else { return }
        style = ([style.trimmingCharacters(in: .whitespaces)].filter { !$0.isEmpty } + new).joined(separator: ", ")
    }
}
