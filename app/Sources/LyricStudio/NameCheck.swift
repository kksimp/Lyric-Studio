import SwiftUI

/// "No artist names" on the Beat step: the style (and the sound profile's words) are checked as you
/// type. A name is never sent to the AI anyway (the engine strips it); this shows what will be left
/// out and lets you remove it or say "that's not an artist".
struct ArtistNameWarning: View {
    @Bindable var song: Song
    @State private var inStyle: [String] = []
    @State private var inProfile: [String] = []
    @State private var cleaned: String?

    var body: some View {
        Group {
            if !inStyle.isEmpty || !inProfile.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "person.crop.circle.badge.xmark").foregroundStyle(.orange)
                    Text(message).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if !inStyle.isEmpty, let cleaned {
                        Button("Remove") { song.file.style = cleaned }
                            .help("Take the name out of the style box")
                    }
                    Button("That's not an artist") { allow() }
                        .help("Stop flagging this (your own name, or an ordinary word)")
                }
                .controlSize(.small)
                .padding(8)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .task(id: song.file.style + "|" + (song.file.profileName ?? "")) { await check(wait: true) }
    }

    private var message: String {
        let names = (inStyle + inProfile.filter { !inStyle.contains($0) }).joined(separator: ", ")
        var s = "Artist names aren't used: \(names) will be left out when the song is made. Describe the sound in words instead."
        if inStyle.isEmpty { s += " It's in this song's sound profile: edit the profile's words to remove it." }
        return s
    }

    private func check(wait: Bool) async {
        if wait { try? await Task.sleep(for: .milliseconds(700)) }   // let typing settle
        guard !Task.isCancelled else { return }
        let style = song.file.style, full = song.file.renderStyle
        guard let r = try? await Engine.quick(["safety", "names", "--text", style, "--text", full]), !Task.isCancelled else { return }
        let found = r["found"] as? [[String: Any]] ?? []
        func names(_ field: Int) -> [String] {
            var out: [String] = []
            for f in found where f["field"] as? Int == field {
                if let n = f["name"] as? String, !out.contains(n) { out.append(n) }
            }
            return out
        }
        inStyle = names(0)
        inProfile = names(1).filter { !inStyle.contains($0) }
        cleaned = (r["clean"] as? [String])?.first
    }

    private func allow() {
        let names = inStyle + inProfile
        Task { @MainActor in
            for n in names { _ = try? await Engine.quick(["safety", "allow", n]) }
            await check(wait: false)
        }
    }
}
