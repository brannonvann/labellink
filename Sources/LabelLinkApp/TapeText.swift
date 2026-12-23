import AppKit
import SwiftUI

/// Text typed right on the tape. SwiftUI's own field wraps and shifts while its size changes, which here is every keystroke.
struct TapeText: NSViewRepresentable {
    @ObservedObject var doc: Document
    let key: String
    @Binding var text: String
    let ghost: String
    let font: NSFont
    let isUnderlined: Bool
    let alignment: NSTextAlignment

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: TapeText
        /// Each request for focus is followed once, so it's never taken from another field later.
        var handled: UUID?
        init(_ p: TapeText) { parent = p }
        func textDidChange(_ n: Notification) { if let v = n.object as? NSTextView { parent.text = v.string } }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> TapeTextView {
        let v = TapeTextView(frame: .zero)
        v.delegate = context.coordinator
        v.isRichText = false; v.importsGraphics = false; v.allowsUndo = false; v.drawsBackground = false
        v.isAutomaticQuoteSubstitutionEnabled = false; v.isAutomaticDashSubstitutionEnabled = false; v.isAutomaticTextReplacementEnabled = false
        v.isContinuousSpellCheckingEnabled = false
        v.textContainerInset = .zero
        v.textContainer?.lineFragmentPadding = 0
        v.textContainer?.widthTracksTextView = true
        v.insertionPointColor = .controlAccentColor
        return v
    }

    func updateNSView(_ v: TapeTextView, context: Context) {
        let c = context.coordinator
        c.parent = self
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = .byClipping
        style.minimumLineHeight = Self.lineHeight(font); style.maximumLineHeight = style.minimumLineHeight
        var a: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: style, .foregroundColor: NSColor.black]
        if isUnderlined { a[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        // While an accent or another script is being composed, the text is the keyboard's.
        if !v.hasMarkedText() {
            if v.string != text { v.string = text; v.setSelectedRange(NSRange(location: (text as NSString).length, length: 0)) }
            v.textStorage?.setAttributes(a, range: NSRange(location: 0, length: (v.string as NSString).length))
            v.defaultParagraphStyle = style
            v.typingAttributes = a
        }
        a[.foregroundColor] = NSColor.gray.withAlphaComponent(0.55)
        v.ghost = NSAttributedString(string: ghost, attributes: a)
        v.setAccessibilityLabel(String(key.split(separator: "/", maxSplits: 1).last ?? ""))
        v.onFocus = { [doc, key] in Task { @MainActor in doc.didFocus(key) } }
        v.onTab = { [doc] step in doc.step(step) }
        if let r = doc.focusRequest, r.key == key, r.id != c.handled {
            c.handled = r.id
            Task { @MainActor in
                guard let w = v.window else { return }
                w.makeFirstResponder(v)
                v.setSelectedRange(NSRange(location: (v.string as NSString).length, length: 0))
            }
        }
        v.needsDisplay = true
    }

    static func lineHeight(_ f: NSFont) -> Double { (f.ascender - f.descender).rounded(.up) }
}

final class TapeTextView: NSTextView {
    var ghost = NSAttributedString()
    var onFocus: () -> Void = {}
    var onTab: (Int) -> Void = { _ in }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onFocus() }
        return ok
    }
    override func insertTab(_ sender: Any?) { onTab(1) }
    override func insertBacktab(_ sender: Any?) { onTab(-1) }
    // Dropped files belong to the window, not the text.
    override func updateDragTypeRegistration() { unregisterDraggedTypes() }
    override func draw(_ r: NSRect) {
        super.draw(r)
        if string.isEmpty { ghost.draw(in: bounds) }
    }
}
