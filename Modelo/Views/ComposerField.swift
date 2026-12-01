import SwiftUI
import AppKit

/// Multiline chat composer backed by `NSTextView`, so we control the Return key the
/// way SwiftUI's `TextField` can't on macOS: **Enter submits, Shift+Enter inserts a
/// newline.** Grows with its content from one line up to `maxLines`, then scrolls.
struct ComposerField: NSViewRepresentable {
    @Binding var text: String
    @Binding var height: CGFloat
    @Binding var isFocused: Bool
    var placeholder: String = ""
    var fontSize: CGFloat = 15
    var maxLines: Int = 8
    var onSubmit: () -> Void
    /// Up/Down arrow hooks for an attached popup (e.g. the slash menu). Return true to
    /// consume the key (the cursor doesn't move); nil/false lets the text view handle it.
    var onMoveUp: (() -> Bool)? = nil
    var onMoveDown: (() -> Bool)? = nil
    /// Tab hook for the same popup: return true to consume it (e.g. accept a suggestion).
    var onTab: (() -> Bool)? = nil
    /// Esc hook for the same popup: return true to consume it (e.g. close the popup).
    var onCancel: (() -> Bool)? = nil
    /// Called when the user pastes (⌘V) an image (e.g. a screenshot). Return true to
    /// consume the paste so the image becomes a chat attachment instead of an inline
    /// text character; nil/false lets the text view paste normally.
    var onPasteImage: ((NSImage) -> Bool)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let tv = PlaceholderTextView()
        tv.delegate = context.coordinator
        tv.isRichText = false
        tv.allowsUndo = true
        tv.drawsBackground = false
        tv.textContainerInset = NSSize(width: 0, height: 0)
        tv.font = .systemFont(ofSize: fontSize)
        tv.textColor = NSColor(Theme.textHi)
        tv.string = text
        tv.placeholder = placeholder
        // The placeholder is drawn, not a real label, so VoiceOver needs a name.
        tv.setAccessibilityLabel("Message")
        tv.onFocusChange = { focused in
            DispatchQueue.main.async { if isFocused != focused { isFocused = focused } }
        }
        tv.onPasteImage = onPasteImage
        // Let the text view grow vertically inside the scroll view while its width
        // tracks the visible area (so lines wrap instead of scrolling horizontally).
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.textContainer?.lineFragmentPadding = 0
        tv.textContainer?.widthTracksTextView = true

        // Wrap in a scroll view so content past `maxLines` scrolls instead of clipping.
        let scroll = NSScrollView()
        scroll.documentView = tv
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.scrollerStyle = .overlay
        scroll.verticalScrollElasticity = .allowed
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = scroll.documentView as? PlaceholderTextView else { return }
        context.coordinator.parent = self
        tv.onPasteImage = onPasteImage
        if tv.string != text { tv.string = text }
        if tv.font?.pointSize != fontSize { tv.font = .systemFont(ofSize: fontSize) }
        tv.placeholder = placeholder
        // Apply external focus requests (e.g. "edit & resend" focuses the composer).
        if isFocused, tv.window?.firstResponder != tv {
            DispatchQueue.main.async { tv.window?.makeFirstResponder(tv) }
        }
        DispatchQueue.main.async { context.coordinator.recalcHeight(tv) }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerField
        init(_ parent: ComposerField) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            parent.text = tv.string
            recalcHeight(tv)
        }

        /// Intercept Return: Shift+Return falls through to the default (inserts a
        /// newline); plain Return submits and is consumed.
        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                let shift = NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false
                if shift { return false }
                parent.onSubmit()
                return true
            }
            // Let an attached popup (slash menu) claim Up/Down before the cursor moves.
            if commandSelector == #selector(NSResponder.moveUp(_:)), parent.onMoveUp?() == true {
                return true
            }
            if commandSelector == #selector(NSResponder.moveDown(_:)), parent.onMoveDown?() == true {
                return true
            }
            if commandSelector == #selector(NSResponder.insertTab(_:)), parent.onTab?() == true {
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)), parent.onCancel?() == true {
                return true
            }
            return false
        }

        /// Size the view to its content, clamped to 1…maxLines tall.
        func recalcHeight(_ tv: NSTextView) {
            guard let lm = tv.layoutManager, let tc = tv.textContainer else { return }
            lm.ensureLayout(for: tc)
            let line = ceil(tv.font?.boundingRectForFont.height ?? tv.font?.pointSize ?? 16)
            let used = lm.usedRect(for: tc).height
            let clamped = min(max(used, line), line * CGFloat(parent.maxLines))
            if abs(parent.height - clamped) > 0.5 {
                DispatchQueue.main.async { self.parent.height = clamped }
            }
        }
    }
}

/// NSTextView that draws a placeholder when empty and reports focus changes.
final class PlaceholderTextView: NSTextView {
    var placeholder: String = ""
    var onFocusChange: ((Bool) -> Void)?
    /// Called when the user pastes (⌘V) an image. Returning true consumes the paste
    /// (the image becomes a chat attachment); false/nil falls back to text paste.
    var onPasteImage: ((NSImage) -> Bool)? = nil

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onFocusChange?(true) }
        return ok
    }
    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { onFocusChange?(false) }
        return ok
    }

    /// Keep the Paste command (and ⌘V) enabled when the clipboard holds only an image
    /// (e.g. a screenshot). The plain-text text view disables Paste by default when
    /// no text is present, which would stop `paste(_:)` from ever firing on the vision
    /// path. `canReadObject` is a non-consuming check, safe to call on menu validation.
    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(paste(_:)),
           NSPasteboard.general.canReadObject(forClasses: [NSImage.self], options: [:]) {
            return true
        }
        return super.validateMenuItem(menuItem)
    }

    /// Intercept ⌘V: if an image (e.g. a screenshot) is on the clipboard, hand it to
    /// `onPasteImage` so it lands as a chat attachment instead of inline text. Text
    /// pastes fall through to the default NSTextView behavior unchanged.
    override func paste(_ sender: Any?) {
        // Rich copies (web image + caption, Numbers cells) put both flavors on the
        // pasteboard; only treat it as an image paste when there's no text, so the
        // user's text still pastes. Screenshots are image-only, so they still attach.
        let pb = NSPasteboard.general
        let hasText = pb.canReadObject(forClasses: [NSString.self], options: [:])
        let images = pb.readObjects(forClasses: [NSImage.self], options: [:]) as? [NSImage]
        if !hasText, let image = images?.first, onPasteImage?(image) == true { return }
        super.paste(sender)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !placeholder.isEmpty else { return }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font ?? .systemFont(ofSize: 15),
            .foregroundColor: NSColor(Theme.textDim)
        ]
        placeholder.draw(at: NSPoint(x: textContainerInset.width,
                                     y: textContainerInset.height), withAttributes: attrs)
    }
}
