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
        let invites: [CalendarInvite]
    }

    /// The superseded REQUEST invitations of `entries` (in thread order),
    /// with the reason of the newest message that replaced each one.
    ///
    /// Only METHOD:REQUEST and METHOD:CANCEL count, from the same ORGANIZER
    /// with the same UID and RECURRENCE-ID; a CANCEL of the whole series
    /// also covers its occurrences. REPLY, COUNTER and PUBLISH never count:
    /// the user's own answer must not disable the card. The later message
    /// wins with a higher SEQUENCE, or an equal one and a later place
    /// (internalDate, then position in the thread).
    static func superseded(_ entries: [Entry]) -> [Key: Reason] {
        let ordered = entries.enumerated()
            .sorted { ($0.element.date, $0.offset) < ($1.element.date, $1.offset) }
            .map(\.element)
        var out: [Key: Reason] = [:]
        for (i, entry) in ordered.enumerated() {
            for old in entry.invites where old.method == .request {
                var newest: (sequence: Int, place: Int, reason: Reason)?
                for (j, other) in ordered.enumerated() where j != i {
                    for new in other.invites where replaces(new, at: j, old, at: i) {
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

    private static func replaces(_ new: CalendarInvite, at newPlace: Int,
                                 _ old: CalendarInvite, at oldPlace: Int) -> Bool {
        // An ambiguous VEVENT (two UIDs...) says nothing sure about any event.
        guard new.method == .request || new.method == .cancel, new.replyIsSafe,
              new.uid == old.uid,
              !old.organizerEmail.isEmpty,
              new.organizerEmail.lowercased() == old.organizerEmail.lowercased()
        else { return false }
        let sameEvent = new.recurrenceIdLine == old.recurrenceIdLine
            || (new.isCancelled && new.recurrenceIdLine == nil)
        guard sameEvent else { return false }
        return new.sequence > old.sequence
            || (new.sequence == old.sequence && newPlace > oldPlace)
    }
}

/// The calendar invitations of one open conversation: each calendar part
/// is read once (the card and the supersession check share it), and the
/// superseded set is handed to the cards. In memory only, for the life of
/// the conversation's view.
@MainActor @Observable
final class ThreadCalendarInvites {
    typealias Download = (AttachmentRow, Message) async throws -> Data
    struct Source {
        let message: Message
        let attachments: [AttachmentRow]
    }

    /// Messages with a calendar part read per conversation, the newest.
    static let maxMessages = 20

    private(set) var superseded: [CalendarSupersession.Key: CalendarSupersession.Reason] = [:]
    @ObservationIgnored private var reads: [String: Task<[CalendarInvite], Error>] = [:]

    func reason(messageId: String, invite: CalendarInvite) -> CalendarSupersession.Reason? {
        superseded[CalendarSupersession.Key(messageId: messageId, invite: invite)]
    }

    /// The invitations of one calendar part, read once. A part too large
    /// is refused before the download; a failed read is tried again next time.
    func invites(_ attachment: AttachmentRow, message: Message,
                 download: @escaping Download) async throws -> [CalendarInvite] {
        let key = "\(message.id)|\(attachment.displayIdentity)"
        if let read = reads[key] { return try await read.value }
        let read = Task<[CalendarInvite], Error> {
            guard attachment.size <= CalendarInvite.Limits.maxBytes else {
                throw ThreadCalendarInvitesError.tooLarge
            }
            return CalendarInvite.parseAll(try await download(attachment, message))
        }
        reads[key] = read
        do {
            return try await read.value
        } catch {
            reads[key] = nil
            throw error
        }
    }

    /// Reads the calendar parts of the newest `maxMessages` messages that
    /// have one and works out which invitations are superseded. A part that
    /// cannot be read supersedes nothing: the older card stays answerable.
    func refresh(_ sources: [Source], download: @escaping Download) async {
        let newest = sources.enumerated()
            .sorted { ($0.element.message.date, $0.offset) < ($1.element.message.date, $1.offset) }
            .map(\.element)
            .suffix(Self.maxMessages)
        var entries: [CalendarSupersession.Entry] = []
        for source in newest {
            var found: [CalendarInvite] = []
            for attachment in source.attachments {
                if let parsed = try? await invites(attachment, message: source.message,
                                                   download: download) {
                    found += parsed
                }
                if Task.isCancelled { return }
            }
            entries.append(.init(messageId: source.message.id, date: source.message.date,
                                 invites: found))
        }
        let result = CalendarSupersession.superseded(entries)
        if result != superseded { superseded = result }
    }
}

enum ThreadCalendarInvitesError: LocalizedError {
    case tooLarge
    var errorDescription: String? { "This calendar invite is too large to read." }
}
