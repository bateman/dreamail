import Foundation
import GRDB

/// "Mail notifications" of one account (Settings ▸ Accounts), as Gmail's
/// Settings ▸ General ▸ Desktop notifications (DEC-122): all new mail in the
/// Inbox, only mail Gmail marks important, or none. Stored on the account
/// row (`Account.mailNotifications`), so it goes with the account. Applies
/// to new-mail notifications only: follow-up reminders, scheduled sends and
/// Chat (DEC-120) keep their own rules; unread counts and the Dock badge
/// never depend on it.
enum MailNotificationMode: String, CaseIterable, Identifiable {
    case all, important, off

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "All new mail"
        case .important: "Important mail only"
        case .off: "Off"
        }
    }

    /// The stored value; anything unknown (a newer build's value) is the
    /// default, so a notification is never lost to a value this build
    /// cannot read.
    init(stored: String) {
        self = MailNotificationMode(rawValue: stored) ?? .all
    }

    /// Whether a fresh Inbox thread with these Gmail label ids
    /// (space-separated) notifies. Important-only uses Gmail's own
    /// IMPORTANT label, as Gmail's "Important mail notifications on" does.
    func allows(labelIds: String) -> Bool {
        switch self {
        case .all: true
        case .important: labelIds.split(separator: " ").contains("IMPORTANT")
        case .off: false
        }
    }

    /// Every account whose mode is not the default, read from the database
    /// at the time of notifying, like `NotificationContent.detailAccounts`.
    /// A failed read gives no entry: every account notifies (the default).
    static func modes(_ db: Database) -> [String: MailNotificationMode] {
        let rows = (try? Row.fetchAll(db, sql: """
            SELECT id, mailNotifications FROM account WHERE mailNotifications != 'all'
            """)) ?? []
        var modes: [String: MailNotificationMode] = [:]
        for row in rows {
            let id: String = row["id"]
            modes[id] = MailNotificationMode(stored: row["mailNotifications"])
        }
        return modes
    }

    /// Stores an account's choice. "Off" also withdraws what Notification
    /// Center still holds for the account (`withdraw`), as turning sender
    /// and subject off does.
    static func set(_ db: Database, accountId: String, mode: MailNotificationMode,
                    withdraw: (String) -> Void) throws {
        try db.execute(sql: "UPDATE account SET mailNotifications = ? WHERE id = ?",
                       arguments: [mode.rawValue, accountId])
        if mode == .off { withdraw(accountId) }
    }
}

/// One new-mail notification handed to macOS, for the diagnostic line in
/// Settings ▸ Accounts. A time and an error code only.
struct MailNotificationPost: Equatable {
    var at: Date
    /// The system's error code when it refused the request; nil when taken.
    var errorCode: Int?

    /// "10:42", or "10:42, refused by macOS (code 1)"; before the first
    /// one of the session, "none since DreaMail started".
    static func summary(_ post: MailNotificationPost?, formatted: (Date) -> String) -> String {
        guard let post else { return "none since DreaMail started" }
        let time = formatted(post.at)
        guard let code = post.errorCode else { return time }
        return "\(time), refused by macOS (code \(code))"
    }
}
