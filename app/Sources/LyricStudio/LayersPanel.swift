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

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Layers").font(.headline)
                Spacer()
                Menu {
                    Button("Sound (drum, pattern, effect)…") { onAdd() }
                    Button("Effect (reverb, echo, backup vocals, beat drop-out, tape stop, fades…)…") { onAddFX() }
                } label: { Label("Add", systemImage: "plus") }
                .menuStyle(.borderlessButton).fixedSize().controlSize(.small)
                .help("Add a sound or an effect as a new layer")
            }
            ScrollView {
                VStack(spacing: 6) {
                    ForEach($stack.sounds) { $l in
                        row(enabled: Binding(get: { l.enabled }, set: { v in l.enabled = v; onToggleSound(l) }), title: (chatMade.contains(l.id) ? "✨ " : "") + l.title, subtitle: "at \(time(l.at)) · \(String(format: "%+.0f", l.gain)) dB",
                            icon: SoundEditorView.Kind.drums.contains(where: { $0.rawValue == l.kind }) ? "drum" : "waveform",
                            onTitle: { onEdit(l) }, onEdit: { onEdit(l) },
                            onDelete: { stack.sounds.removeAll { $0.id == l.id } })
                    }
                    if !stack.vocalFX.isEmpty {
                        Text("Effects").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
                    }
                    ForEach($stack.vocalFX) { $f in
                        row(enabled: Binding(get: { f.enabled }, set: { v in f.enabled = v; onToggleFX(f) }),
                            title: (chatMade.contains(f.id) ? "✨ " : "") + f.title,
                            subtitle: (f.target.map { "on \($0) (\(f.ranges?.count ?? 0)×)" } ?? "\(time(f.start))–\(time(f.end))")
                                + " · \(String(format: "%.0f", f.amount)) dB",
                            icon: f.kind.isSong ? "dial.medium" : "music.mic", onTitle: { onEditFX(f) }, onEdit: { onEditFX(f) },
                            onDelete: { stack.vocalFX.removeAll { $0.id == f.id } })
                    }
                    if let timing, !timing.words.isEmpty {
                        let layers = stack.wordLayers.filter { $0.group < timing.words.count }
                        if !layers.isEmpty {
                            Text("Word edits").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
                        }
                        ForEach(layers, id: \.group) { layer in
                            let w = timing.words[min(layer.group, timing.words.count - 1)]
                            row(enabled: Binding(get: { layer.visible }, set: { _ in onToggleWord(layer.group) }),
                                title: "“\(w.word)”  ·  L\(w.line + 1)",
                                subtitle: describe(layer, timing),
                                icon: "textformat",
                                onTitle: { onSelectWord(layer.group) }, onEdit: nil,
                                onDelete: { onDeleteWord(layer.group) })
                        }
                        if layers.isEmpty {
                            Text("Drag a word's edge on the timeline: each word you change becomes its own layer here.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    } else if stack.sounds.isEmpty && stack.vocalFX.isEmpty {
                        Text("Add a sound, or find the words to stretch them.").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Text("Layers are rough and switchable: nothing is baked in until you press Save or Bake.")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(12)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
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

    private func row(enabled: Binding<Bool>, title: String, subtitle: String, icon: String,
                     onTitle: (() -> Void)?, onEdit: (() -> Void)?, onDelete: (() -> Void)?) -> some View {
        HStack(spacing: 8) {
            Button { enabled.wrappedValue.toggle() } label: {
                Image(systemName: enabled.wrappedValue ? "eye" : "eye.slash").frame(width: 18)
            }
            .buttonStyle(.borderless).help(enabled.wrappedValue ? "Hide this layer" : "Show this layer")
            Image(systemName: icon).foregroundStyle(.secondary).frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.callout).lineLimit(1)
                Text(subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
            }
            .opacity(enabled.wrappedValue ? 1 : 0.45)
            .contentShape(Rectangle())
            .onTapGesture { onTitle?() }
            Spacer()
            if let onEdit { Button(action: onEdit) { Image(systemName: "slider.horizontal.3") }.buttonStyle(.borderless).help("Tune this layer") }
            if let onDelete { Button(action: onDelete) { Image(systemName: "trash") }.buttonStyle(.borderless).help("Remove this layer (⌘Z brings it back)") }
        }
        .padding(8)
        .background(.background.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
    }

    private func time(_ s: Double) -> String { String(format: "%d:%04.1f", Int(s) / 60, s.truncatingRemainder(dividingBy: 60)) }
}
