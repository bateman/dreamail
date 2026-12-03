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
