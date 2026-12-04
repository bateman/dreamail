import Foundation
import Observation

/// The Calendar panel's editor holds changes (DEC-129): whatever would close
/// the panel with it (the panel's button, ⌥⌘K, Ask AI opening, ⌘W or the
/// window's close button) asks Gmail's "Discard unsaved changes?" first,
/// as Cancel, Esc and the editor's x do. The panel shows the question
/// while `pending` is set and answers with `discard()` or `keep()`.
@MainActor
@Observable
final class CalendarPanelCloseGuard {
    static let shared = CalendarPanelCloseGuard()

    /// Set by the panel while its editor's draft differs from how it opened.
    @ObservationIgnored var editorHasChanges = false
    /// The close waiting for an answer; non-nil while the question is up.
    private(set) var pending: (() -> Void)?
    @ObservationIgnored private var onKeep: (() -> Void)?

    /// Close now when nothing would be lost, else ask first. `onKeep`
    /// undoes what started the close (Ask AI opening) when the user keeps
    /// editing.
    func close(_ action: @escaping () -> Void, onKeep: (() -> Void)? = nil) {
        guard editorHasChanges else { action(); return }
        pending = action
        self.onKeep = onKeep
    }

    /// "Discard": the changes go, the close goes on.
    func discard() {
        let action = pending
        pending = nil
        onKeep = nil
        editorHasChanges = false
        action?()
    }

    /// "Cancel": back to the editor, nothing closed.
    func keep() {
        guard pending != nil else { return }
        let undo = onKeep
        pending = nil
        onKeep = nil
        undo?()
    }
}
