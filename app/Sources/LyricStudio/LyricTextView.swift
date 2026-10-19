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
        tv.font = Self.bodyFont
        tv.textColor = .textColor
        tv.backgroundColor = .textBackgroundColor
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.textContainerInset = NSSize(width: 4, height: 8)
        tv.string = text
        Self.restyle(tv)
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        let ruler = LineNumberRuler(textView: tv)
        scroll.verticalRulerView = ruler
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true
        context.coordinator.ruler = ruler
        // A fresh song: start typing or pasting right away.
        if text.isEmpty {
            DispatchQueue.main.async { [weak tv] in if let tv { tv.window?.makeFirstResponder(tv) } }
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = scroll.documentView as? NSTextView else { return }
        context.coordinator.parent = self
        if tv.string != text {
            // The text changed from outside (an applied edit, a restore): replace only the part that
            // differs, as a normal edit. The caret and scroll position stay put and Cmd-Z works.
            let old = tv.string as NSString
            let edit = Self.minimalEdit(from: old as String, to: text)
            let coord = context.coordinator
            coord.applyingExternal = true
            defer { coord.applyingExternal = false }
            if tv.shouldChangeText(in: edit.range, replacementString: edit.replacement) {
                tv.textStorage?.replaceCharacters(in: edit.range, with: edit.replacement)
                tv.didChangeText()   // restyles through textDidChange
            } else {
                tv.string = text
                Self.restyle(tv)
            }
        }
        context.coordinator.ruler?.needsDisplay = true
    }

    // MARK: Styling (attributes only: the string is never touched)

    static let bodyFont = NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)
    static let tagFont = NSFont.monospacedSystemFont(ofSize: 14, weight: .bold)
    static let lineSpacing: CGFloat = 3

    private static var paragraph: NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = lineSpacing
        return p
    }

    /// Plain body text everywhere, bold section color on `[Verse 1]`-style lines. Cheap: one pass over
    /// the lines. Skipped while an input method is composing.
    static func restyle(_ tv: NSTextView) {
        guard let storage = tv.textStorage, !tv.hasMarkedText() else { return }
        let s = storage.string as NSString
        let para = paragraph
        let base: [NSAttributedString.Key: Any] = [.font: bodyFont, .foregroundColor: NSColor.textColor, .paragraphStyle: para]
        storage.beginEditing()
        if s.length > 0 {
            storage.setAttributes(base, range: NSRange(location: 0, length: s.length))
            s.enumerateSubstrings(in: NSRange(location: 0, length: s.length), options: [.byLines, .substringNotRequired]) { _, r, _, _ in
                let line = s.substring(with: r)
                guard let name = LyricFile.tagName(line) else { return }
                storage.addAttributes([.font: tagFont, .foregroundColor: NSColor(Theme.sectionColor(name))], range: r)
            }
        }
        storage.endEditing()
        tv.typingAttributes = base
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: LyricTextView
        weak var ruler: LineNumberRuler?
        /// True while updateNSView applies a change that came from the model (don't write it back).
        var applyingExternal = false
        init(_ p: LyricTextView) { parent = p }

        func textDidChange(_ n: Notification) {
            if let tv = n.object as? NSTextView { LyricTextView.restyle(tv) }
            ruler?.needsDisplay = true
            guard !applyingExternal, let tv = n.object as? NSTextView else { return }
            parent.text = tv.string
        }
    }

    /// The smallest single replacement that turns `old` into `new` (common prefix and suffix kept).
    static func minimalEdit(from old: String, to new: String) -> (range: NSRange, replacement: String) {
        let a = old as NSString, b = new as NSString
        let maxCommon = min(a.length, b.length)
        var prefix = 0
        while prefix < maxCommon, a.character(at: prefix) == b.character(at: prefix) { prefix += 1 }
        var suffix = 0
        while suffix < maxCommon - prefix, a.character(at: a.length - 1 - suffix) == b.character(at: b.length - 1 - suffix) { suffix += 1 }
        // never split a surrogate pair (emoji) between kept and replaced text
        func isLow(_ c: unichar) -> Bool { c >= 0xDC00 && c <= 0xDFFF }
        if prefix > 0, prefix < a.length, isLow(a.character(at: prefix)) { prefix -= 1 }
        if suffix > 0, a.length - suffix > 0, isLow(a.character(at: a.length - suffix)) { suffix -= 1 }
        let range = NSRange(location: prefix, length: a.length - prefix - suffix)
        return (range, b.substring(with: NSRange(location: prefix, length: b.length - prefix - suffix)))
    }
}

/// Draws lyric-line numbers next to each line of the text view.
final class LineNumberRuler: NSRulerView {
    private weak var textView: NSTextView?

    init(textView: NSTextView) {
        self.textView = textView
        super.init(scrollView: textView.enclosingScrollView, orientation: .verticalRuler)
        ruleThickness = 42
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
        // (start from the beginning of the line that the first visible text belongs to, so a wrapped
        // line scrolled half out of view is neither counted twice nor drawn off its first row)
        var number = 0
        var section: String?
        let firstLineStart = s.lineRange(for: NSRange(location: min(chars.location, s.length), length: 0)).location
        s.enumerateSubstrings(in: NSRange(location: 0, length: firstLineStart), options: [.byLines, .substringNotRequired]) { _, r, _, _ in
            let l = s.substring(with: r)
            if Self.isLyric(l) { number += 1 }
            if let n = LyricFile.tagName(l) { section = n }
        }
        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.secondaryLabelColor]
        let inset = tv.textContainerOrigin.y
        var pos = firstLineStart
        while pos <= NSMaxRange(chars) && pos <= s.length {
            let lineRange = s.lineRange(for: NSRange(location: pos, length: 0))
            let line = s.substring(with: lineRange).trimmingCharacters(in: .newlines)
            guard lm.numberOfGlyphs > 0 else { break }
            let g = lm.glyphRange(forCharacterRange: NSRange(location: lineRange.location, length: 0), actualCharacterRange: nil)
            var frag = lm.lineFragmentRect(forGlyphAt: min(g.location, lm.numberOfGlyphs - 1), effectiveRange: nil)
            if lineRange.location >= s.length && s.length > 0 { frag = lm.extraLineFragmentRect }
            if let n = LyricFile.tagName(line) { section = n }
            if let sec = section, !line.trimmingCharacters(in: .whitespaces).isEmpty, lineRange.location < s.length {
                // a 3 px bar in the section's color beside every line of the section (wrapped rows too)
                let gr = lm.glyphRange(forCharacterRange: lineRange, actualCharacterRange: nil)
                let box = lm.boundingRect(forGlyphRange: gr, in: tc)
                let y = box.minY + inset - visible.minY
                NSColor(Theme.sectionColor(sec)).setFill()
                NSRect(x: 3, y: y, width: 3, height: box.height).fill()
            }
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
