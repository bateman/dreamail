import Foundation
import GRDB

/// UI tests only: new mail arriving in a demo conversation while it is open.
///
/// `DREAMAIL_DEMO_ARRIVAL=<thread>` (with `DREAMAIL_UI_TEST=1` and the demo
/// inbox, e.g. `t3`): a few seconds after that conversation is first opened,
/// one new unread message from the same sender joins it, written through the
/// same upsert and thread derivation as a sync. Fictional content only.
enum DemoArrival {
    /// Seconds between the open and the arrival: past the open's own
    /// mark-read delay, so the conversation is read when the mail lands.
    static let delayAfterOpen: UInt64 = 5_000_000_000

    /// The snippet the arriving message carries; the UI test looks for it.
    static let snippet = "A follow-up run finished: all checks passed again."

    /// The demo thread id to deliver into, or nil when the hook is off.
    static func threadId(environment: [String: String]) -> String? {
        guard environment["DREAMAIL_UI_TEST"] == "1",
              UITestIdentity.isUITestBundle(Bundle.main.bundleIdentifier),
              let suffix = environment["DREAMAIL_DEMO_ARRIVAL"], !suffix.isEmpty
        else { return nil }
        return "\(DemoSeed.account):\(suffix)"
    }

    /// Inserts the message and re-derives its thread. Returns false when the
    /// conversation has no message to follow up on.
    static func deliver(_ db: DatabasePool, threadId: String) throws -> Bool {
        try db.write { database in
            guard let last = try Message
                .filter(Column("threadId") == threadId)
                .order(Column("date").desc)
                .fetchOne(database) else { return false }
            var message = last
            message.id = "\(last.id)-arrival"
            message.gmailId = "\(last.gmailId)-arrival"
            message.date = AppClock.now
            message.snippet = snippet
            message.bodyText = snippet
            message.bodyHTML = nil
            message.messageIdHeader = "<arrival-\(last.gmailId)@example.com>"
            message.labelIds = "INBOX UNREAD"
            message.isUnread = true
            message.hasAttachment = false
            let keys = try SyncEngine.upsertPending(
                database, items: [.init(message: message, attachments: [])])
            try SyncEngine.deriveThreads(database, for: keys, accountId: DemoSeed.account)
            return true
        }
    }
}
