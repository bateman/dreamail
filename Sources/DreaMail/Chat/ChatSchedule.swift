import Foundation
import GRDB

// Schedule send (DEC-153). The Chat API has no scheduled send: the message
// waits on this Mac, in the encrypted database (in memory in the demo), and
// DreaMail posts it at its time, only while the app runs. Its `messageId`
// is fixed when it is scheduled and is also the `requestId`, so a retry or
// a post cut short by a quit never posts it twice. Rows cascade from their
// space (`googleChatSpace`): disconnect, account removal, the switch off,
// leaving the space, Google refusing the account and the lost-grant purge
// take them away. Files are refused: an uploaded reference is tied to the
// moment of the upload, and a file kept for later would be one more copy on
// disk. Nothing here is logged, indexed, or read by Ask AI or MCP.

struct ChatScheduledRecord: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable, Identifiable {
    static let databaseTableName = "googleChatScheduled"
    /// `client-…`: the message's id and request id at Google.
    var messageId: String
    var accountId: String
    var spaceName: String
    /// The text as typed, with "@Name" for each pick.
    var draft: String
    var picks: [ChatCompose.Pick]?
    /// `spaces/{space}/threads/{thread}`, after Reply in a named space.
    var threadName: String?
    var sendAt: Date
    /// Why it was not sent; nil while it waits.
    var failure: String?

    var id: String { messageId }
    /// `ChatSpaceItem.id`.
    var spaceId: String { accountId + "|" + spaceName }
}

enum ChatSchedule {
    /// A message later than this at its first chance (DreaMail was quit, the
    /// Mac asleep, no way to send) is not posted: it waits as "Not sent",
    /// for Send now, Edit or Cancel. A chat message hours late can mislead.
    static let grace: TimeInterval = 10 * 60
    /// The timer looks again at least this often (a sleep may stretch it).
    static let recheck: TimeInterval = 60
    static let missed = "Not sent at the scheduled time"
    static let failed = "Not sent"
    static let footnote = "Sends from this Mac; DreaMail must be open"

    enum Action: Equatable { case wait, send, miss }

    static func action(sendAt: Date, now: Date) -> Action {
        if sendAt > now { return .wait }
        return now.timeIntervalSince(sendAt) > grace ? .miss : .send
    }

    /// How long the timer sleeps: to the next waiting message, at most
    /// `recheck`; nil with none waiting.
    static func delay(_ rows: [ChatScheduledRecord], now: Date) -> TimeInterval? {
        guard let next = rows.filter({ $0.failure == nil }).map(\.sendAt).min() else { return nil }
        // One past due waits for a way to send: looked at every 15 s.
        return min(recheck, next > now ? max(1, next.timeIntervalSince(now)) : 15)
    }

    /// v96: the table.
    static func createTable(_ db: Database) throws {
        try db.create(table: ChatScheduledRecord.databaseTableName) { t in
            t.primaryKey("messageId", .text)
            t.column("accountId", .text).notNull()
            t.column("spaceName", .text).notNull()
            t.column("draft", .text).notNull()
            t.column("picks", .text)
            t.column("threadName", .text)
            t.column("sendAt", .datetime).notNull()
            t.column("failure", .text)
            t.foreignKey(["accountId", "spaceName"], references: ChatSpaceRecord.databaseTableName,
                         columns: ["accountId", "name"], onDelete: .cascade)
        }
        try db.create(index: "googleChatScheduled_space", on: ChatScheduledRecord.databaseTableName,
                      columns: ["accountId", "spaceName"])
    }
}

// MARK: - The panel's side

extension ChatShell {
    /// The conversation's scheduled messages, soonest first.
    func scheduled(in id: String) -> [ChatScheduledRecord] {
        scheduledMessages.filter { $0.spaceId == id && !scheduleSending.contains($0.messageId) }
    }

    /// The row whose text is back in the field for editing: paused.
    func isEditing(_ row: ChatScheduledRecord) -> Bool {
        scheduleEditing[row.spaceId] == row.messageId
    }

    /// Why Schedule send is off, or nil when it is on.
    func scheduleOffReason(_ id: String) -> String? {
        if !canSend(id) { return sendOffReason(id) }
        if !(uploads[id] ?? []).isEmpty { return "Files can't be scheduled. Send them now." }
        return nil
    }

    /// The draft goes to `date` instead of now; the field clears. The row
    /// being edited from this field is replaced. False (the text back in an
    /// empty field) when it cannot be kept.
    @discardableResult
    func schedule(_ id: String, at date: Date) async -> Bool {
        let draft = (drafts[id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard scheduleOffReason(id) == nil, let space = space(id), !draft.isEmpty,
              wireText(id).utf8.count <= Self.maxBytes, date > scheduleClock() else { return false }
        let picks = mentionPicks[id] ?? []
        let thread = replyThread[id]
        let row = ChatScheduledRecord(
            messageId: "client-" + UUID().uuidString.lowercased(), accountId: space.accountId,
            spaceName: space.name, draft: draft, picks: picks.isEmpty ? nil : picks,
            threadName: thread, sendAt: date, failure: nil)
        let replaced = scheduleEditing.removeValue(forKey: id)
        drafts[id] = nil
        mentionPicks[id] = nil
        replyThread[id] = nil
        if mention?.spaceId == id { mention = nil }
        do {
            try await scheduleDatabase?().write { db in
                try row.insert(db)
                if let replaced { _ = try ChatScheduledRecord.deleteOne(db, key: replaced) }
            }
        } catch {
            // Nothing written: the edited row stays, the text goes back.
            if let replaced, scheduledMessages.contains(where: { $0.messageId == replaced }) {
                scheduleEditing[id] = replaced
            }
            if (drafts[id] ?? "").isEmpty {
                drafts[id] = draft
                mentionPicks[id] = picks.isEmpty ? nil : picks
                replyThread[id] = thread
            }
            showNotice("Couldn't schedule the message", in: id)
            return false
        }
        // Memory after the database, as each change here: a reload in
        // between never loses it.
        scheduledMessages.removeAll { $0.messageId == replaced }
        scheduledMessages.append(row)
        scheduledMessages.sort { $0.sendAt < $1.sendAt }
        scheduleRevision += 1
        armSchedule()
        return true
    }

    func cancelScheduled(_ row: ChatScheduledRecord) async {
        guard !scheduleSending.contains(row.messageId) else { return }
        await drop(row.messageId)
    }

    /// Back into the field, as typed, to change. The row stays, paused,
    /// until the field is sent or scheduled (which replaces it), or the row
    /// is sent or cancelled: an abandoned edit never loses it, and a launch
    /// schedules it again.
    func editScheduled(_ row: ChatScheduledRecord) {
        let id = row.spaceId
        guard !scheduleSending.contains(row.messageId) else { return }
        guard (drafts[id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            showNotice("Send or clear the message you're writing first", in: id)
            return
        }
        scheduleEditing[id] = row.messageId
        drafts[id] = row.draft
        mentionPicks[id] = row.picks
        replyThread[id] = row.threadName
        composeFocusRequest += 1
    }

    /// The field being edited was sent now: the row it came from goes.
    func sentEditedField(_ id: String) {
        guard let old = scheduleEditing.removeValue(forKey: id) else { return }
        Task { await drop(old) }
    }

    /// At launch: the stored messages, and the timer.
    func loadScheduled() {
        Task { await reloadScheduled() }
    }

    /// The stored rows, one by one: a row that cannot be read is deleted and
    /// never hides the others. Rows gone with their space leave memory too.
    func reloadScheduled() async {
        guard let database = scheduleDatabase?() else { return armSchedule() }
        let revision = scheduleRevision
        let read = try? await database.read { db -> ([ChatScheduledRecord], [String]) in
            var rows: [ChatScheduledRecord] = [], bad: [String] = []
            for row in try Row.fetchAll(db, sql: "SELECT * FROM googleChatScheduled ORDER BY sendAt") {
                if let record = try? ChatScheduledRecord(row: row) {
                    rows.append(record)
                } else if let id: String = row["messageId"] {
                    bad.append(id)
                }
            }
            return (rows, bad)
        }
        if let (rows, bad) = read, revision == scheduleRevision {
            scheduledMessages = rows
            scheduleEditing = scheduleEditing.filter { entry in rows.contains { $0.messageId == entry.value } }
            if !bad.isEmpty {
                _ = try? await database.write { try ChatScheduledRecord.deleteAll($0, keys: bad) }
            }
        }
        armSchedule()
    }

    /// Posts what is due, marks what is too late; then sleeps to the next.
    func fireDue() async {
        // The database may have dropped rows with their space.
        if scheduleDatabase != nil { await reloadScheduled() }
        let now = scheduleClock()
        for row in scheduledMessages {
            // Read again: cancelled, edited or sent while an earlier one posted.
            guard scheduledMessages.contains(where: { $0.messageId == row.messageId && $0.failure == nil }),
                  !scheduleSending.contains(row.messageId), !isEditing(row) else { continue }
            switch ChatSchedule.action(sendAt: row.sendAt, now: now) {
            case .wait: continue
            case .miss: await mark(row.messageId, failure: ChatSchedule.missed)
            case .send:
                // Not yet able to send (grant not read yet, reconnect
                // needed): it waits, up to `grace`.
                if canSend(row.spaceId) { await post(row) }
            }
        }
        armSchedule()
    }

    func armSchedule() {
        scheduleTimer?.cancel()
        guard let delay = ChatSchedule.delay(scheduledMessages, now: scheduleClock()) else { return }
        scheduleTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            // Its own task: re-arming cancels the sleep, never a post.
            Task { await self?.fireDue() }
        }
    }

    /// Send now, Retry and the timer: through the outbox, as Send, under
    /// the same request id each time.
    func post(_ row: ChatScheduledRecord) async {
        let id = row.spaceId
        guard !scheduleSending.contains(row.messageId), canSend(id) else { return }
        guard space(id) != nil else { return await mark(row.messageId, failure: ChatSchedule.failed) }
        if isEditing(row) { scheduleEditing[id] = nil }
        scheduleSending.insert(row.messageId)
        defer { scheduleSending.remove(row.messageId) }
        let item = ChatMessageItem(id: row.messageId, senderName: "You", isOwn: true, created: scheduleClock(),
                                   text: ChatCompose.wire(row.draft, picks: row.picks ?? []),
                                   threadName: row.threadName, state: .sending)
        outbox[id, default: []].removeAll { $0.id == row.messageId }
        outbox[id, default: []].append(item)
        await deliver(id, messageId: row.messageId)
        if outbox[id]?.contains(where: { $0.id == row.messageId && $0.state == .failed }) == true {
            // Shown once, as the scheduled row's "Not sent".
            outbox[id]?.removeAll { $0.id == row.messageId }
            await mark(row.messageId, failure: ChatSchedule.failed)
        } else {
            await drop(row.messageId)
        }
    }

    /// Google refused the account (its spaces, and these rows with them,
    /// left the database), or the account went.
    func forgetScheduled(accountId: String) {
        scheduleRevision += 1
        scheduledMessages.removeAll { $0.accountId == accountId }
        scheduleEditing = scheduleEditing.filter { !$0.key.hasPrefix(accountId + "|") }
        armSchedule()
    }

    // The database first, then memory: a reload in between never brings
    // back the old state.
    private func mark(_ messageId: String, failure: String) async {
        _ = try? await scheduleDatabase?().write { db in
            try db.execute(sql: "UPDATE googleChatScheduled SET failure = ? WHERE messageId = ?",
                           arguments: [failure, messageId])
        }
        scheduleRevision += 1
        if let index = scheduledMessages.firstIndex(where: { $0.messageId == messageId }) {
            scheduledMessages[index].failure = failure
        }
    }

    private func drop(_ messageId: String) async {
        _ = try? await scheduleDatabase?().write { try ChatScheduledRecord.deleteOne($0, key: messageId) }
        scheduleRevision += 1
        scheduledMessages.removeAll { $0.messageId == messageId }
        scheduleEditing = scheduleEditing.filter { $0.value != messageId }
        armSchedule()
    }
}
