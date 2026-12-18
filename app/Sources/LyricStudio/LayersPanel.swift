import SwiftUI

/// The take's layers: one per word you edited, plus one per sound, each with an eye toggle like
/// Photoshop.
struct LayersPanel: View {
    @Binding var stack: LayerStack
    let timing: WordTiming?
    /// Layers the chat added: marked ✨.
    var chatMade: Set<UUID> = []
    var onAdd: () -> Void
    var onEdit: (SoundLayer) -> Void
    var onToggleWord: (Int) -> Void
    var onToggleSound: (SoundLayer) -> Void
    var onAddFX: () -> Void
    var onEditFX: (VocalFXLayer) -> Void
    var onToggleFX: (VocalFXLayer) -> Void
    var onDeleteWord: (Int) -> Void
    var onSelectWord: (Int) -> Void

    private var isEmpty: Bool {
        stack.sounds.isEmpty && stack.vocalFX.isEmpty && stack.wordLayers.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionTitle(title: "Layers")
                if !isEmpty {
                    Badge(text: "\(stack.sounds.count + stack.vocalFX.count + stack.wordLayers.count)", color: .secondary)
                }
                Spacer()
                Menu {
                    Button("Sound (drum, pattern, effect)…") { onAdd() }
                    Button("Effect (reverb, echo, backup vocals, beat drop-out, tape stop, fades…)…") { onAddFX() }
                } label: { Label("Add", systemImage: "plus") }
                .menuStyle(.borderlessButton).fixedSize().controlSize(.small)
                .help("Add a sound or an effect as a new layer")
            }
            if isEmpty {
                emptyState
            } else {
                ScrollView {
                    VStack(spacing: 6) {
                        if !stack.wordLayers.isEmpty, let timing, !timing.words.isEmpty {
                            groupTitle("Word edits")
                            ForEach(stack.wordLayers.filter { $0.group < timing.words.count }, id: \.group) { layer in
                                let w = timing.words[min(layer.group, timing.words.count - 1)]
                                row(enabled: Binding(get: { layer.visible }, set: { _ in onToggleWord(layer.group) }),
                                    title: "“\(w.displayText)”  ·  L\(w.line + 1)",
                                    subtitle: describe(layer, timing),
                                    icon: "textformat", dot: Theme.accent,
                                    onTitle: { onSelectWord(layer.group) }, onEdit: nil,
                                    onDelete: { onDeleteWord(layer.group) })
                            }
                        }
                        if !stack.sounds.isEmpty { groupTitle("Sounds") }
                        ForEach($stack.sounds) { $l in
                            row(enabled: Binding(get: { l.enabled }, set: { v in l.enabled = v; onToggleSound(l) }),
                                title: (chatMade.contains(l.id) ? "✨ " : "") + l.title,
                                subtitle: "\(range(l)) · \(String(format: "%+.0f", l.gain)) dB",
                                icon: SoundEditorView.Kind.drums.contains(where: { $0.rawValue == l.kind }) ? "drum" : "speaker.wave.2",
                                dot: .purple,
                                onTitle: { onEdit(l) }, onEdit: { onEdit(l) },
                                onDelete: { stack.sounds.removeAll { $0.id == l.id } })
                        }
                        if !stack.vocalFX.isEmpty { groupTitle("Vocal effects") }
                        ForEach($stack.vocalFX) { $f in
                            row(enabled: Binding(get: { f.enabled }, set: { v in f.enabled = v; onToggleFX(f) }),
                                title: (chatMade.contains(f.id) ? "✨ " : "") + f.title,
                                subtitle: (f.target.map { "on \($0) (\(f.ranges?.count ?? 0)×)" } ?? "\(time(f.start))–\(time(f.end))")
                                    + " · \(String(format: "%.0f", f.amount)) dB",
                                icon: f.kind.isSong ? "dial.medium" : "music.mic", dot: .teal,
                                onTitle: { onEditFX(f) }, onEdit: { onEditFX(f) },
                                onDelete: { stack.vocalFX.removeAll { $0.id == f.id } })
                        }
                    }
                }
            }
            Text("Layers are rough and switchable: nothing is baked in until you press Save or Bake.")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .card()
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Spacer(minLength: 0)
            Image(systemName: "square.3.layers.3d").font(.system(size: 22, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 52, height: 52)
                .background(LinearGradient(colors: [Theme.accent, .pink.opacity(0.8)], startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            Text("Stretch a word, add a sound, or ask the chat").font(.callout).multilineTextAlignment(.center).foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func groupTitle(_ t: String) -> some View {
        Text(t).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
    }

    /// "0:12.0–0:14.5" for a sound layer.
    private func range(_ l: SoundLayer) -> String {
        let start = l.kind == "riser" ? max(0, l.at - l.length) : l.at
        let len = l.rhythm == "one" ? l.length : Double(l.bars * 4) * 60 / max(l.bpm, 1)
        return "\(time(start))–\(time(start + len))"
    }

    /// "0.25 s longer · moves 3 words"
    private func describe(_ layer: (group: Int, changes: [LayerStack.WordChange], visible: Bool), _ t: WordTiming) -> String {
        guard let main = layer.changes.first(where: { $0.i == layer.group }) ?? layer.changes.first else { return "" }
        guard t.words.indices.contains(main.i) else { return "changed" }
        let o = t.words[main.i]
        let d = (main.end - main.start) - (o.end - o.start)
        var parts: [String] = []
        if abs(d) >= 0.005 { parts.append(String(format: "%.2f s %@", abs(d), d > 0 ? "longer" : "shorter")) }
        if abs(main.start - o.start) >= 0.005 { parts.append(String(format: "starts %.2f s %@", abs(main.start - o.start), main.start < o.start ? "earlier" : "later")) }
        let pushed = layer.changes.count - 1
        if pushed > 0 { parts.append("moves \(pushed) word\(pushed == 1 ? "" : "s")") }
        return parts.isEmpty ? "changed" : parts.joined(separator: " · ")
    }

    private func row(enabled: Binding<Bool>, title: String, subtitle: String, icon: String, dot: Color,
                     onTitle: (() -> Void)?, onEdit: (() -> Void)?, onDelete: (() -> Void)?) -> some View {
        LayerCard(enabled: enabled, title: title, subtitle: subtitle, icon: icon, dot: dot,
                  onTitle: onTitle, onEdit: onEdit, onDelete: onDelete)
    }

    private func time(_ s: Double) -> String { String(format: "%d:%04.1f", Int(s) / 60, s.truncatingRemainder(dividingBy: 60)) }
}

/// One layer: coloured dot, kind icon, name and range, an eye toggle, and edit/delete on hover.
private struct LayerCard: View {
    @Binding var enabled: Bool
    let title: String
    let subtitle: String
    let icon: String
    let dot: Color
    var onTitle: (() -> Void)?
    var onEdit: (() -> Void)?
    var onDelete: (() -> Void)?

    @State private var hover = false

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(dot).frame(width: 8, height: 8).opacity(enabled ? 1 : 0.3)
            Image(systemName: icon).foregroundStyle(dot).frame(width: 16).opacity(enabled ? 1 : 0.4)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.callout.weight(.medium)).lineLimit(1)
                Text(subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
            }
            .opacity(enabled ? 1 : 0.45)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { onTitle?() }
            if hover {
                if let onEdit { Button(action: onEdit) { Image(systemName: "slider.horizontal.3") }.buttonStyle(.borderless).help("Tune this layer") }
                if let onDelete { Button(action: onDelete) { Image(systemName: "trash") }.buttonStyle(.borderless).help("Remove this layer (⌘Z brings it back)") }
            }
            Button { enabled.toggle() } label: {
                Image(systemName: enabled ? "eye" : "eye.slash").frame(width: 18)
            }
            .buttonStyle(.borderless).help(enabled ? "Hide this layer" : "Show this layer")
        }
        .padding(8)
        .background(Color.primary.opacity(hover ? 0.08 : 0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onHover { hover = $0 }
        .contextMenu {
            if let onEdit { Button("Tune…", action: onEdit) }
            Button(enabled ? "Hide" : "Show") { enabled.toggle() }
            if let onDelete { Button("Remove", role: .destructive, action: onDelete) }
        }
    }
}
