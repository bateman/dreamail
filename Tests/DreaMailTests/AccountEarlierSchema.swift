import GRDB

extension Account {
    /// Inserts the row into a database migrated only up to an earlier
    /// version, naming just the columns every such version has. A record
    /// `insert` names every current column, and a column added by a later
    /// migration (v83 `mailNotifications`) is not there yet.
    func insertIntoEarlierSchema(_ db: Database) throws {
        try db.execute(sql: """
            INSERT INTO account (id, displayName, historyId, lastSyncAt, senderName)
            VALUES (?, ?, ?, ?, ?)
            """, arguments: [id, displayName, historyId, lastSyncAt, senderName])
    }
}

extension ScheduledSend {
    /// As `Account.insertIntoEarlierSchema`: the columns of v74 to v100
    /// (v101 added `plainText` and `labelIds`).
    func insertIntoEarlierSchema(_ db: Database) throws {
        try db.execute(sql: """
            INSERT INTO scheduledSend (accountId, fromEmail, toHeader, ccHeader, bccHeader, subject,
                body, sendAt, replyToMessageId, forward, replacingDraftId, attachmentsJSON,
                createdAt, messageId, signatureStyle, rawMessage)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, arguments: [accountId, fromEmail, toHeader, ccHeader, bccHeader, subject,
                             body, sendAt, replyToMessageId, forward, replacingDraftId, attachmentsJSON,
                             createdAt, messageId, signatureStyle, rawMessage])
    }
}
