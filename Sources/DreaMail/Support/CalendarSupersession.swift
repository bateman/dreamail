import Foundation
import Observation

/// Which invitations of a conversation a later message replaced (DEC-156):
/// an old card no longer offers Accept / Decline / Maybe once the organizer
/// moved or cancelled the event in a newer message. Idea from Postie
/// (`Calendar/CalendarConversationModel.swift`, commit bb09ec2).
enum CalendarSupersession {
    enum Reason: Equatable, Sendable {
        case updated, cancelled

        /// The card's notice. Assumed wording: Gmail web's is not verified (C-232).
        var notice: String {
            switch self {
            case .updated: return "This invitation has been updated"
            case .cancelled: return "This event has been cancelled"
            }
        }
    }

    /// One invitation (one VEVENT) of one message.
    struct Key: Hashable, Sendable {
        let messageId: String
        let uid: String
        let recurrenceId: String

        init(messageId: String, invite: CalendarInvite) {
            self.messageId = messageId
            uid = invite.uid
            recurrenceId = invite.recurrenceIdLine ?? ""
        }
    }

    /// The invitations read from one message. A calendar part that could
    /// not be read adds none, so it supersedes nothing.
    struct Entry: Sendable {
        let messageId: String
        let date: Date
        /// The bare From address: only the organizer's own messages count.
        let sender: String
        let invites: [CalendarInvite]
    }

    /// The superseded REQUEST invitations of `entries` (in thread order),
    /// with the reason of the newest message that replaced each one.
    ///
    /// Only METHOD:REQUEST and METHOD:CANCEL count, sent by their ORGANIZER
    /// (From is the ORGANIZER), from the same ORGANIZER with the same UID
    /// and RECURRENCE-ID; a later CANCEL of the whole series also covers
    /// its occurrences. REPLY, COUNTER and PUBLISH never count: the user's
    /// own answer must not disable the card. The later message wins with a
    /// higher SEQUENCE, or an equal one and a later place (internalDate,
    /// then position in the thread).
    static func superseded(_ entries: [Entry]) -> [Key: Reason] {
        let ordered = entries.enumerated()
            .sorted { ($0.element.date, $0.offset) < ($1.element.date, $1.offset) }
            .map(\.element)
        var out: [Key: Reason] = [:]
        for (i, entry) in ordered.enumerated() {
            for old in entry.invites where old.method == .request {
                var newest: (sequence: Int, place: Int, reason: Reason)?
                for (j, other) in ordered.enumerated() where j != i {
                    for new in other.invites
                    where replaces(new, sender: other.sender, at: j, old, at: i) {
                        if newest.map({ (new.sequence, j) > ($0.sequence, $0.place) }) ?? true {
                            newest = (new.sequence, j, new.isCancelled ? .cancelled : .updated)
                        }
                    }
                }
                if let newest { out[Key(messageId: entry.messageId, invite: old)] = newest.reason }
            }
        }
        return out
    }

    private static func replaces(_ new: CalendarInvite, sender: String, at newPlace: Int,
                                 _ old: CalendarInvite, at oldPlace: Int) -> Bool {
        // An ambiguous VEVENT (two UIDs...) says nothing sure about any
        // event; a message whose From is not the ORGANIZER could be anyone's.
        guard new.method == .request || new.method == .cancel, new.replyIsSafe,
              new.organizerIsSender(senderEmail: sender),
              new.uid == old.uid,
              !old.organizerEmail.isEmpty,
              new.organizerEmail.lowercased() == old.organizerEmail.lowercased()
        else { return false }
        // A later CANCEL of the whole series ends every occurrence, whatever
        // SEQUENCE the occurrence carries of its own.
        if new.isCancelled, new.recurrenceIdLine == nil, old.recurrenceIdLine != nil {
            return newPlace > oldPlace
        }
        // shortcut: RECURRENCE-ID compared as the rebuilt line's text, so the
        // same instant written in another zone form does not match; compare
        // resolved instants if real invites turn up that way.
        guard new.recurrenceIdLine == old.recurrenceIdLine else { return false }
        return new.sequence > old.sequence
            || (new.sequence == old.sequence && newPlace > oldPlace)
    }
}

/// Parsed calendar parts, by account, Gmail message and attachment: a
/// conversation opened again does not download them again. In memory only
/// and bounded; an account's entries go with it.
@MainActor
final class CalendarInviteCache {
    typealias Download = (AttachmentRow, Message) async throws -> Data
    static let capacity = 200

    private var results: [String: Result<[CalendarInvite], CalendarInviteReadError>] = [:]
    private var order: [String] = []

    /// The invitations of one calendar part. A part too large is refused
    /// before the download; it and a message without its own inline invite
    /// are remembered as such. Other failures (network) are not kept, so the
    /// next look tries again. Runs in the caller's task: cancelled with it.
    // shortcut: no sharing of a read in flight, so the card and the
    // conversation can download one part twice on its first open; share
    // tasks if that shows up in the network log.
    func invites(_ attachment: AttachmentRow, message: Message,
                 download: Download) async throws -> [CalendarInvite] {
        let key = "\(message.accountId)|\(message.gmailId)|\(attachment.gmailAttachmentId)"
        if let hit = results[key] { return try hit.get() }
        let result: Result<[CalendarInvite], CalendarInviteReadError>
        if attachment.size > CalendarInvite.Limits.maxBytes {
            result = .failure(.tooLarge)
        } else {
            do {
                result = .success(CalendarInvite.parseAll(try await download(attachment, message)))
            } catch let known as CalendarInviteReadError {
                result = .failure(known)
            }
        }
        if results.updateValue(result, forKey: key) == nil { order.append(key) }
        if order.count > Self.capacity { results[order.removeFirst()] = nil }
        return try result.get()
    }

    func forget(accountId: String) {
        order.removeAll { key in
            guard key.hasPrefix("\(accountId)|") else { return false }
            results[key] = nil
            return true
        }
    }
}

enum CalendarInviteReadError: LocalizedError, Equatable {
    case tooLarge
    /// The message's inline invite is not its own (it was inside an
    /// attached message, DEC-156): no card.
    case noInlineInvite

    var errorDescription: String? {
        switch self {
        case .tooLarge: return "This calendar invite is too large to read."
        case .noInlineInvite: return "This message has no calendar invite of its own."
        }
    }
}

/// Which invitations of one open conversation a later message replaced,
/// handed to its cards.
@MainActor @Observable
final class ThreadCalendarInvites {
    struct Source {
        let message: Message
        let attachments: [AttachmentRow]
    }

    /// Messages with a calendar part read per conversation, the newest.
    static let maxMessages = 20

    private(set) var superseded: [CalendarSupersession.Key: CalendarSupersession.Reason] = [:]

    func reason(messageId: String, invite: CalendarInvite) -> CalendarSupersession.Reason? {
        superseded[CalendarSupersession.Key(messageId: messageId, invite: invite)]
    }

    /// The messages whose invitations count: not drafts, not in the Trash,
    /// and not sent by the user (forwarding an invitation must not disable
    /// the original), with their calendar parts.
    nonisolated static func sources(_ messages: [Message], attachments: [String: [AttachmentRow]],
                        isLiveDraft: (String) -> Bool) -> [Source] {
        messages.compactMap { message in
            guard !isLiveDraft(message.id), !TrashedMessages.isTrashed(message),
                  !SyncEngine.labelIdsContain(message.labelIds, "SENT") else { return nil }
            let atts = CalendarInvite.uniqueCalendarAttachments(attachments[message.id] ?? [])
            return atts.isEmpty ? nil : .init(message: message, attachments: atts)
        }
    }

    /// Reads the calendar parts of the newest `maxMessages` messages that
    /// have one, newest first, and works out which invitations are
    /// superseded. A part that cannot be read supersedes nothing: the older
    /// card stays answerable. Stops when the calling task is cancelled.
    func refresh(_ sources: [Source], cache: CalendarInviteCache,
                 download: CalendarInviteCache.Download) async {
        let newestFirst = sources.enumerated()
            .sorted { ($0.element.message.date, $0.offset) > ($1.element.message.date, $1.offset) }
            .map(\.element)
            .prefix(Self.maxMessages)
        var entries: [CalendarSupersession.Entry] = []
        for source in newestFirst {
            var found: [CalendarInvite] = []
            for attachment in source.attachments {
                if Task.isCancelled { return }
                if let parsed = try? await cache.invites(attachment, message: source.message,
                                                         download: download) {
                    found += parsed
                }
            }
            entries.insert(.init(messageId: source.message.id, date: source.message.date,
                                 sender: MessageParser.emailAddress(source.message.fromHeader),
                                 invites: found), at: 0)
        }
        if Task.isCancelled { return }
        let result = CalendarSupersession.superseded(entries)
        if result != superseded { superseded = result }
    }
}
