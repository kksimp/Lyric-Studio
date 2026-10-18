import AppKit
import SwiftUI

/// The lyrics editor: a plain-text editor with line numbers in a gutter on the left. Only lyric
/// lines are numbered (not `[Section]` tags or blank lines), the same numbering the section
/// suggestions and the chat use ("line 12").
struct LyricTextView: NSViewRepresentable {
    @Binding var text: String
    var placeholder = "Paste lyrics here…"

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let tv = scroll.documentView as? NSTextView else { return scroll }
        tv.delegate = context.coordinator
        tv.isRichText = false
        tv.allowsUndo = true
        tv.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize + 1, weight: .regular)
        tv.textColor = .textColor
        tv.backgroundColor = .textBackgroundColor
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.textContainerInset = NSSize(width: 4, height: 8)
        tv.string = text
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        let ruler = LineNumberRuler(textView: tv)
        scroll.verticalRulerView = ruler
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true
        context.coordinator.ruler = ruler
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = scroll.documentView as? NSTextView else { return }
        context.coordinator.parent = self
        if tv.string != text {
            // keep the caret where it was when the text changes from outside (an applied edit)
            let sel = tv.selectedRanges
            tv.string = text
            let len = (text as NSString).length
            tv.selectedRanges = sel.map { r in
                let v = r.rangeValue
                return NSValue(range: NSRange(location: min(v.location, len), length: 0))
            }
        }
        context.coordinator.ruler?.needsDisplay = true
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: LyricTextView
        weak var ruler: LineNumberRuler?
        init(_ p: LyricTextView) { parent = p }

        func textDidChange(_ n: Notification) {
            guard let tv = n.object as? NSTextView else { return }
            parent.text = tv.string
            ruler?.needsDisplay = true
        }
    }
}

/// Draws lyric-line numbers next to each line of the text view.
final class LineNumberRuler: NSRulerView {
    private weak var textView: NSTextView?

    init(textView: NSTextView) {
        self.textView = textView
        super.init(scrollView: textView.enclosingScrollView, orientation: .verticalRuler)
        ruleThickness = 36
        clientView = textView
        NotificationCenter.default.addObserver(self, selector: #selector(redraw),
                                               name: NSView.boundsDidChangeNotification,
                                               object: textView.enclosingScrollView?.contentView)
        textView.enclosingScrollView?.contentView.postsBoundsChangedNotifications = true
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func redraw() { needsDisplay = true }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let tv = textView, let lm = tv.layoutManager, let tc = tv.textContainer else { return }
        NSColor.textBackgroundColor.setFill()
        bounds.fill()
        let s = tv.string as NSString
        let visible = tv.visibleRect
        let glyphs = lm.glyphRange(forBoundingRect: visible, in: tc)
        let chars = lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        // lyric-line number of the first visible line: count lyric lines before it
        var number = 0
        s.enumerateSubstrings(in: NSRange(location: 0, length: chars.location), options: [.byLines, .substringNotRequired]) { _, r, _, _ in
            if Self.isLyric(s.substring(with: r)) { number += 1 }
        }
        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.secondaryLabelColor]
        let inset = tv.textContainerInset.height
        var pos = chars.location
        while pos <= NSMaxRange(chars) && pos <= s.length {
            let lineRange = s.lineRange(for: NSRange(location: pos, length: 0))
            let line = s.substring(with: lineRange).trimmingCharacters(in: .newlines)
            let g = lm.glyphRange(forCharacterRange: NSRange(location: lineRange.location, length: 0), actualCharacterRange: nil)
            var frag = lm.lineFragmentRect(forGlyphAt: min(g.location, max(0, lm.numberOfGlyphs - 1)), effectiveRange: nil)
            if lineRange.location >= s.length && s.length > 0 { frag = lm.extraLineFragmentRect }
            if Self.isLyric(line) {
                number += 1
                let label = "\(number)" as NSString
                let size = label.size(withAttributes: attrs)
                let y = frag.minY + inset - visible.minY + (frag.height - size.height) / 2
                label.draw(at: NSPoint(x: ruleThickness - size.width - 6, y: y), withAttributes: attrs)
            }
            if NSMaxRange(lineRange) <= pos { break }
            pos = NSMaxRange(lineRange)
            if pos >= s.length { break }
        }
        NSColor.separatorColor.setFill()
        NSRect(x: ruleThickness - 1, y: rect.minY, width: 1, height: rect.height).fill()
    }

    static func isLyric(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        return !t.isEmpty && !LyricFile.isTag(t)
    }
}
