import SwiftUI

/// Which word the arrow keys move to in the Edit step.
enum WordStepper {
    /// The word after (or before) `selected`, in the order the words are sung. With nothing selected it is
    /// the first word after (or last word before) the playhead. `nil` at either end of the song.
    static func neighbor(starts: [Double], selected: Int?, playhead: Double, forward: Bool) -> Int? {
        let order = starts.indices.sorted { (starts[$0], $0) < (starts[$1], $1) }
        if let selected, let pos = order.firstIndex(of: selected) {
            let next = forward ? pos + 1 : pos - 1
            return order.indices.contains(next) ? order[next] : nil
        }
        return forward ? order.first { starts[$0] > playhead + 0.01 } : order.last { starts[$0] < playhead - 0.01 }
    }
}

/// Invisible buttons that give the Edit step its keyboard shortcuts:
/// Space plays or pauses, ← and → step between words, ⌘B bakes (Best quality), ⇧⌘B bakes (Fast).
struct EditShortcutKeys: View {
    let togglePlay: () -> Void
    let stepWord: (_ forward: Bool) -> Void
    let canBake: Bool
    /// "best" or "fast"
    let bake: (_ quality: String) -> Void

    var body: some View {
        Group {
            Button("") { togglePlay() }.keyboardShortcut(.space, modifiers: [])
            Button("") { stepWord(false) }.keyboardShortcut(.leftArrow, modifiers: [])
            Button("") { stepWord(true) }.keyboardShortcut(.rightArrow, modifiers: [])
            Button("") { bake("best") }.keyboardShortcut("b", modifiers: .command).disabled(!canBake)
            Button("") { bake("fast") }.keyboardShortcut("b", modifiers: [.command, .shift]).disabled(!canBake)
        }
        .frame(width: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }
}
