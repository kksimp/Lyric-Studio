import SwiftUI
import Observation

/// The app's shared look: one card style, one section title, one badge, one accent.
/// Every screen uses these so the app reads as one piece.
enum Theme {
    /// Lyric Studio's accent: a warm amber that reads well on light and dark.
    static let accent = Color(red: 0.98, green: 0.62, blue: 0.22)
    static let cardRadius: CGFloat = 12
    static let cardPadding: CGFloat = 14

    /// Section colors for [Verse], [Chorus] and friends, stable per section name.
    static func sectionColor(_ name: String) -> Color {
        let n = name.lowercased()
        if n.contains("chorus") || n.contains("hook") { return .orange }
        if n.contains("verse") { return .blue }
        if n.contains("bridge") { return .purple }
        if n.contains("intro") { return .teal }
        if n.contains("outro") { return .gray }
        if n.contains("pre") { return .pink }
        return .mint
    }

    /// A deterministic gradient for a song with no cover yet (seeded by its title).
    static func placeholderGradient(for title: String) -> LinearGradient {
        var h: UInt64 = 1469598103934665603
        for b in title.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        let hue = Double(h % 360) / 360
        let a = Color(hue: hue, saturation: 0.55, brightness: 0.85)
        let b = Color(hue: (hue + 0.12).truncatingRemainder(dividingBy: 1), saturation: 0.65, brightness: 0.55)
        return LinearGradient(colors: [a, b], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

/// A rounded, softly filled panel. `.card()` on any view.
struct CardModifier: ViewModifier {
    var padding: CGFloat = Theme.cardPadding
    var emphasized = false
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(emphasized ? AnyShapeStyle(Theme.accent.opacity(0.12)) : AnyShapeStyle(.quaternary.opacity(0.35)),
                        in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                .strokeBorder(emphasized ? Theme.accent.opacity(0.35) : Color.primary.opacity(0.06)))
    }
}

extension View {
    func card(padding: CGFloat = Theme.cardPadding, emphasized: Bool = false) -> some View {
        modifier(CardModifier(padding: padding, emphasized: emphasized))
    }
}

/// "Style", "Takes", ... with an optional one-line explanation under it.
struct SectionTitle: View {
    let title: String
    var subtitle: String? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.headline)
            if let subtitle { Text(subtitle).font(.callout).foregroundStyle(.secondary) }
        }
    }
}

/// A small capsule label: "Final", "Draft", "Edited", "3 takes".
struct Badge: View {
    let text: String
    var color: Color = .secondary
    var systemImage: String? = nil
    var body: some View {
        HStack(spacing: 3) {
            if let systemImage { Image(systemName: systemImage) }
            Text(text)
        }
        .font(.caption2.weight(.semibold))
        .padding(.horizontal, 7).padding(.vertical, 3)
        .background(color.opacity(0.15), in: Capsule())
        .foregroundStyle(color)
    }
}

/// A cover thumbnail, or a gradient with a music note when the song has no art yet.
struct CoverThumb: View {
    let title: String
    var image: NSImage?
    var size: CGFloat = 36
    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                ZStack {
                    Theme.placeholderGradient(for: title)
                    Image(systemName: "music.note").font(.system(size: size * 0.42, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.9))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
    }
}

/// m:ss for a duration.
func clockString(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "0:00" }
    let s = Int(seconds.rounded())
    return String(format: "%d:%02d", s / 60, s % 60)
}

/// Which step of the open song to show. ⌘1 / ⌘2 / ⌘3 set `request`; the song view picks it up.
@Observable
final class Navigation {
    static let shared = Navigation()
    /// Changes on every request, so asking for the same step twice still fires.
    private(set) var nonce = 0
    private(set) var requested: Int = 0
    func go(_ stepIndex: Int) { requested = stepIndex; nonce += 1 }
}

/// A warm empty state: gradient tile, a headline, one line of hint and an optional button.
struct EmptyHero: View {
    let title: String
    let hint: String
    var buttonTitle: String? = nil
    var action: (() -> Void)? = nil
    var body: some View {
        VStack(spacing: 14) {
            CoverThumb(title: title, size: 88)
                .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
            Text(title).font(.title2.weight(.semibold))
            Text(hint).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if let buttonTitle, let action {
                Button(buttonTitle, action: action).buttonStyle(.filled).controlSize(.large)
            }
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A filled button in the app's accent (or any colour). The system's prominent style follows the
/// Mac's accent setting, which is grey on a Graphite Mac, so the main actions use this instead.
struct FilledButtonStyle: ButtonStyle {
    var color: Color = Theme.accent
    @Environment(\.isEnabled) private var enabled
    @Environment(\.controlSize) private var size

    func makeBody(configuration: Configuration) -> some View {
        let pad: (h: CGFloat, v: CGFloat) = switch size {
        case .mini, .small: (8, 3)
        case .large, .extraLarge: (16, 8)
        default: (12, 5)
        }
        configuration.label
            .font(size == .small || size == .mini ? .callout : .body.weight(.medium))
            .foregroundStyle(.white)
            .padding(.horizontal, pad.h).padding(.vertical, pad.v)
            .background(color.opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.35),
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

extension ButtonStyle where Self == FilledButtonStyle {
    static var filled: FilledButtonStyle { FilledButtonStyle() }
    static func filled(_ color: Color) -> FilledButtonStyle { FilledButtonStyle(color: color) }
}
