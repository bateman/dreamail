import Foundation

/// Gmail's reading-pane "Mark a conversation as read" choice (Settings →
/// Appearance). Gmail web offers immediately, after 1 second, after 3
/// seconds (its default) and never.
enum MarkReadDelay: String, CaseIterable {
    case immediately
    case oneSecond
    case threeSeconds
    case never

    static let storageKey = "markReadDelay"
    /// Gmail's default.
    static let defaultDelay: MarkReadDelay = .threeSeconds

    /// Nil or unrecognized (a value from another build) falls back to the default.
    static func resolved(storedRaw: String?) -> MarkReadDelay {
        storedRaw.flatMap(MarkReadDelay.init(rawValue:)) ?? defaultDelay
    }

    var title: String {
        switch self {
        case .immediately: return "Immediately"
        case .oneSecond: return "After 1 second"
        case .threeSeconds: return "After 3 seconds"
        case .never: return "Never"
        }
    }

    /// Nil: never marked read by being shown.
    var nanoseconds: UInt64? {
        switch self {
        case .immediately: return 0
        case .oneSecond: return 1_000_000_000
        case .threeSeconds: return 3_000_000_000
        case .never: return nil
        }
    }
}

/// Policy for auto mark-as-read of the conversation on screen, both when it
/// is opened and when new mail arrives in it while it stays open.
///
/// In the reading pane the delay is the user's `MarkReadDelay`: j/k or
/// click-scroll through the inbox must not clear every unread badge, so
/// leaving the thread before the delay aborts. Outside the reading pane
/// (full window, centered card, a narrow window) the conversation was
/// opened, not previewed: Gmail's full view marks it read at once,
/// whatever the reading-pane setting. Explicit actions like archive (`e`)
/// mark read immediately on the store path instead.
enum MarkReadOnOpen {
    /// How long the conversation must stay on screen before it is marked
    /// read; nil means it is not marked read by being shown.
    static func delay(setting: MarkReadDelay, inReadingPane: Bool) -> UInt64? {
        inReadingPane ? setting.nanoseconds : 0
    }

    /// After the delay, decide whether to call `setRead`.
    ///
    /// - Parameters:
    ///   - selectedId: current `selectedThreadId` (must still be this thread)
    ///   - threadId: the thread the task was started for
    ///   - liveIsUnread: unread flag from the **live** store list row. `nil`
    ///     means the row is gone (archived, filtered out, etc.) — never fall
    ///     back to the pre-open snapshot, which can resurrect `inInbox` via
    ///     a stale whole-model `setRead`.
    ///   - userMarkedUnread: the user marked the conversation (or messages
    ///     in it) unread since it was opened: nothing undoes that until it is
    ///     opened again.
    ///   - appActive: the app is active and the window shows the
    ///     conversation. Mail that arrives while the user is elsewhere stays
    ///     unread until they come back to it.
    static func shouldMarkRead(selectedId: String?, threadId: String,
                               liveIsUnread: Bool?, userMarkedUnread: Bool = false,
                               appActive: Bool = true) -> Bool {
        guard let liveIsUnread, !userMarkedUnread, appActive else { return false }
        return selectedId == threadId && liveIsUnread
    }

    /// Whether the conversation's unread state is one this open should
    /// clear: the open itself (nothing settled yet), or new mail since the
    /// conversation was last read here: its date moved on (a reply, or a
    /// reaction, which is not counted as a message, DEC-165). A conversation
    /// turned unread on another device (or by a filter) without new mail is
    /// left alone.
    static func isNewUnread(lastDate: Date, settledDate: Date?) -> Bool {
        settledDate.map { lastDate > $0 } ?? true
    }

    /// What re-arms the timer: another conversation, new mail in the open
    /// one, the window coming back to the front, or a new setting. Not the
    /// unread flag alone: that also flips when another device marks the
    /// conversation unread.
    struct Arm: Equatable {
        let threadId: String
        let lastDate: Date
        let active: Bool
        let delay: UInt64?
    }
}
