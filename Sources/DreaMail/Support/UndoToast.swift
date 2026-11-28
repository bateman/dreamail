import Foundation

/// Timing and presentation rules for the bottom undo capsule (archive, trash,
/// spam, snooze, …). Undo-send uses `MailStore.undoSendWindow` instead — that
/// duration is the actual send delay, not just UI chrome.
enum UndoToast {
    /// How long the toast stays on screen after archive/trash/etc., VoiceOver
    /// included. Assumed to match Gmail web (not verified).
    static let seconds: TimeInterval = 10

    static var displayDuration: TimeInterval {
        // UI tests only: XCUITest takes seconds between a click and the next
        // key, so a test of the undo itself sets a longer toast.
        let env = ProcessInfo.processInfo.environment
        if env["DREAMAIL_UI_TEST"] == "1",
           let override = env["DREAMAIL_UNDO_TOAST_SECONDS"].flatMap(TimeInterval.init), override > 0 {
            return override
        }
        return seconds
    }

    /// Animate enter/exit on presence only. Driving animation off
    /// `UndoAction.id` re-slides the capsule on every replacement, which
    /// makes rapid keyboard archive/trash feel stuck on the toast.
    static func isPresented(_ action: Any?) -> Bool {
        action != nil
    }

    /// A newer mailbox action temporarily takes precedence over undo-send.
    static func visible<Action>(mailbox: Action?, send: Action?) -> Action? {
        mailbox ?? send
    }
}
