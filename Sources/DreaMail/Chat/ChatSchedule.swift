import Foundation
import GRDB

// Schedule send (DEC-153). The Chat API has no scheduled send: the message
// waits on this Mac, in the encrypted database (in memory in the demo), and
// DreaMail posts it at its time, only while the app runs. Its `messageId`
// is fixed when it is scheduled and is also the `requestId`, so a retry or
// a post cut short by a quit never posts it twice. Rows cascade from
// `googleChatAccount`: disconnect, account removal and the switch off take
// them away. Files are refused: an uploaded reference is tied to the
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
                .references(ChatAccountRecord.databaseTableName, onDelete: .cascade)
            t.column("spaceName", .text).notNull()
            t.column("draft", .text).notNull()
            t.column("picks", .text)
            t.column("threadName", .text)
            t.column("sendAt", .datetime).notNull()
            t.column("failure", .text)
        }
    }
}

// MARK: - The panel's side

extension ChatShell {
    /// The conversation's scheduled messages, soonest first.
    func scheduled(in id: String) -> [ChatScheduledRecord] {
        scheduledMessages.filter { $0.spaceId == id && !scheduleSending.contains($0.messageId) }
    }

    /// Why Schedule send is off, or nil when it is on.
    func scheduleOffReason(_ id: String) -> String? {
        if !canSend(id) { return sendOffReason(id) }
        if !(uploads[id] ?? []).isEmpty { return "Files can't be scheduled. Send them now." }
        return nil
    }

    /// The draft goes to `date` instead of now; the field clears. False
    /// (the draft stays) when it cannot be kept.
    @discardableResult
    func schedule(_ id: String, at date: Date) -> Bool {
        let draft = (drafts[id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard scheduleOffReason(id) == nil, let space = space(id), !draft.isEmpty,
              wireText(id).utf8.count <= Self.maxBytes, date > scheduleClock() else { return false }
        let picks = mentionPicks[id] ?? []
        let row = ChatScheduledRecord(
            messageId: "client-" + UUID().uuidString.lowercased(), accountId: space.accountId,
            spaceName: space.name, draft: draft, picks: picks.isEmpty ? nil : picks,
            threadName: replyThread[id], sendAt: date, failure: nil)
        do {
            try scheduleDatabase?().write { try row.insert($0) }
        } catch {
            showNotice("Couldn't schedule the message", in: id)
            return false
        }
        drafts[id] = nil
        mentionPicks[id] = nil
        replyThread[id] = nil
        if mention?.spaceId == id { mention = nil }
        scheduledMessages.append(row)
        scheduledMessages.sort { $0.sendAt < $1.sendAt }
        armSchedule()
        return true
    }

    /// Send now, and Retry on one not sent.
    func sendScheduledNow(_ row: ChatScheduledRecord) async {
        await post(row)
    }

    func cancelScheduled(_ row: ChatScheduledRecord) {
        guard !scheduleSending.contains(row.messageId) else { return }
        drop(row)
    }

    /// Back into the field, as typed, to change and send or schedule again.
    /// Only into an empty field: the text there is never lost.
    func editScheduled(_ row: ChatScheduledRecord) {
        let id = row.spaceId
        guard !scheduleSending.contains(row.messageId) else { return }
        guard (drafts[id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            showNotice("Send or clear the message you're writing first", in: id)
            return
        }
        drop(row)
        drafts[id] = row.draft
        mentionPicks[id] = row.picks
        replyThread[id] = row.threadName
        composeFocusRequest += 1
    }

    /// At launch: the stored messages, and the timer.
    func loadScheduled() {
        scheduledMessages = (try? scheduleDatabase?().read {
            try ChatScheduledRecord.order(Column("sendAt")).fetchAll($0)
        }) ?? scheduledMessages
        armSchedule()
    }

    /// Posts what is due, marks what is too late; then sleeps to the next.
    func fireDue() async {
        let now = scheduleClock()
        for row in scheduledMessages {
            // Read again: cancelled, edited or sent while an earlier one posted.
            guard scheduledMessages.contains(where: { $0.messageId == row.messageId && $0.failure == nil }),
                  !scheduleSending.contains(row.messageId) else { continue }
            switch ChatSchedule.action(sendAt: row.sendAt, now: now) {
            case .wait: continue
            case .miss: mark(row, failure: ChatSchedule.missed)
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
            await self?.fireDue()
        }
    }

    /// Through the outbox, as Send: the same request id each time.
    private func post(_ row: ChatScheduledRecord) async {
        let id = row.spaceId
        guard !scheduleSending.contains(row.messageId), canSend(id), space(id) != nil else {
            if space(id) == nil { mark(row, failure: ChatSchedule.failed) }
            return
        }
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
            mark(row, failure: ChatSchedule.failed)
        } else {
            drop(row)
        }
    }

    private func mark(_ row: ChatScheduledRecord, failure: String) {
        try? scheduleDatabase?().write { db in
            try db.execute(sql: "UPDATE googleChatScheduled SET failure = ? WHERE messageId = ?",
                           arguments: [failure, row.messageId])
        }
        if let index = scheduledMessages.firstIndex(where: { $0.messageId == row.messageId }) {
            scheduledMessages[index].failure = failure
        }
    }

    private func drop(_ row: ChatScheduledRecord) {
        _ = try? scheduleDatabase?().write { try ChatScheduledRecord.deleteOne($0, key: row.messageId) }
        scheduledMessages.removeAll { $0.messageId == row.messageId }
        armSchedule()
    }
}
