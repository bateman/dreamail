import AppKit
import SwiftUI

/// Takes one emoji from the macOS emoji picker (Character Viewer) with no
/// text field, for the "+" of the reaction picker (DEC-133), as Gmail's "+"
/// opens its full emoji picker.
///
/// The system picker types into the key window's first responder. This
/// invisible view becomes it only while armed: one emoji is handed to
/// `onEmoji`; any other key disarms it and goes on up the responder chain,
/// so the app's shortcuts still work once the picker is closed.
final class EmojiInputView: NSView, NSTextInputClient {
    var onEmoji: ((String) -> Void)?
    private var armed = false

    override var acceptsFirstResponder: Bool { armed }

    /// Becomes the first responder and opens the system's emoji picker.
    /// `opensPalette` is false under UI tests: the picker is a system
    /// window that outlives the app, and the test types the emoji instead.
    func arm(opensPalette: Bool) {
        guard let window else { return }
        armed = true
        guard window.makeFirstResponder(self) else {
            armed = false
            return
        }
        if opensPalette { NSApp.orderFrontCharacterPalette(self) }
    }

    private func disarm() {
        armed = false
        if window?.firstResponder === self { window?.makeFirstResponder(nil) }
    }

    override func resignFirstResponder() -> Bool {
        armed = false
        return true
    }

    /// Whether a key event is the emoji this view waits for. The app's key
    /// monitor asks first (it would swallow the key otherwise); any other
    /// key disarms the view, so a later emoji is never taken by mistake.
    func takes(_ event: NSEvent) -> Bool {
        if armed, let text = event.characters, EmailReaction.isSingleEmoji(text) { return true }
        disarm()
        return false
    }

    override func keyDown(with event: NSEvent) {
        if takes(event) {
            interpretKeyEvents([event])
            return
        }
        nextResponder?.keyDown(with: event)
    }

    // MARK: NSTextInputClient

    func insertText(_ string: Any, replacementRange: NSRange) {
        let text = ((string as? NSAttributedString)?.string ?? string as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard armed else { return }
        disarm()
        if EmailReaction.isSingleEmoji(text) { onEmoji?(text) }
    }

    override func doCommand(by selector: Selector) {}
    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {}
    func unmarkText() {}
    func selectedRange() -> NSRange { NSRange(location: 0, length: 0) }
    func markedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }
    func hasMarkedText() -> Bool { false }
    func attributedSubstring(forProposedRange range: NSRange,
                             actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func characterIndex(for point: NSPoint) -> Int { 0 }

    /// Where the system picker anchors: this view, on screen.
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let window else { return .zero }
        return window.convertToScreen(convert(bounds, to: nil))
    }
}

/// An `EmojiInputView` in SwiftUI: each new `request` arms it.
struct EmojiPaletteReceiver: NSViewRepresentable {
    let request: Int
    let onEmoji: (String) -> Void

    final class Coordinator {
        var request: Int
        init(request: Int) { self.request = request }
    }

    func makeCoordinator() -> Coordinator { Coordinator(request: request) }

    func makeNSView(context: Context) -> EmojiInputView {
        let view = EmojiInputView()
        view.setAccessibilityElement(false)
        return view
    }

    func updateNSView(_ view: EmojiInputView, context: Context) {
        view.onEmoji = onEmoji
        guard context.coordinator.request != request else { return }
        context.coordinator.request = request
        let opensPalette = ProcessInfo.processInfo.environment["DREAMAIL_UI_TEST"] != "1"
        // After the reaction popover has closed and given the key back to
        // the window.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            view.arm(opensPalette: opensPalette)
        }
    }
}
