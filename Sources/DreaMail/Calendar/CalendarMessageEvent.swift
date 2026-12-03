import Foundation

// "Create event" from a message (PR 6 of
// `docs/calendar-side-panel-analysis.md`, §11), behind `DREAMAIL_CALENDAR`:
// the message's "More" menu opens the panel's full editor, prefilled as
// Gmail's (title from the subject, description from the text, guests from
// the recipients). Nothing reaches Google before the user saves; the save is
// the panel's own create, with its guest prompt (`sendUpdates`).
//
// - Guests: From, To and Cc, never Bcc (owner's answer 7, §20), without
//   the user's own addresses.
// - Description: the stored text of the message, cleaned as an
//   invitation's (`CalendarInvite.textSafe`: control, bidi and invisible
//   characters removed, length capped); the create escapes it for HTML
//   (`CalendarEventBody.description`), as `CalendarInvitePlan.importBody`.
// - An encrypted (OpenPGP) message gives no description: decrypted text
//   never leaves the Mac (DEC-101's spirit), and the stored text of such a
//   message is armor or nothing.
// - Nothing logs (DEC-113).

/// What "Create event" hands the panel: the prefill, made from the message
/// when the item is chosen. Memory only.
struct CalendarMessageEventRequest: Equatable, Sendable {
    let id = UUID()
    /// The message's account: the event goes to its primary calendar.
    var accountId: String
    var title: String
    var details: String
    var guests: [String]
    /// The message is encrypted: the description is empty, and the editor
    /// says why (`CalendarMessageEvent.encryptedNote`).
    var encrypted: Bool
    /// When it was made: a request the panel did not take soon (it could
    /// not open) is dropped, never shown later by surprise.
    var at: Date
}

enum CalendarMessageEvent {
    static let encryptedNote = "The message is encrypted: its text is not copied to Google Calendar."

    /// A request older than this is not taken (`CalendarMessageEventRequest.at`).
    static let lifetime: TimeInterval = 30

    /// The prefill for `message`. `ownAddresses` are the user's (accounts
    /// and send-as aliases, any case); `readingEncrypted` is the OpenPGP
    /// check's verdict when the message was checked, or the MIME structure
    /// recorded at sync (`Message.isEncrypted`).
    static func request(subject: String, bodyText: String, from: String, to: String, cc: String,
                        accountId: String, ownAddresses: Set<String>, pgpMIME: Bool,
                        readingEncrypted: Bool, now: Date) -> CalendarMessageEventRequest {
        let encrypted = isEncrypted(bodyText: bodyText, pgpMIME: pgpMIME, readingEncrypted: readingEncrypted)
        return CalendarMessageEventRequest(
            accountId: accountId,
            title: title(subject),
            details: encrypted ? "" : details(bodyText),
            guests: guests(from: from, to: to, cc: cc, own: ownAddresses.union([accountId])),
            encrypted: encrypted,
            at: now)
    }

    /// The subject without Gmail's reply and forward prefixes ("Re:",
    /// "Fwd:", "Fw:", repeated, any case), on one line, without invisible
    /// characters (as the description, `textSafe`), within the title's
    /// bound (`CalendarEventBody.maxTitle`, the "…" included).
    static func title(_ subject: String) -> String {
        // `textSafe` drops the invisible characters `displaySafe` keeps;
        // `displaySafe` then puts it on one line.
        var s = CalendarInvite.displaySafe(CalendarInvite.textSafe(subject, limit: subject.unicodeScalars.count),
                                           limit: subject.unicodeScalars.count)
        while let colon = s.firstIndex(of: ":"),
              ["re", "fwd", "fw"].contains(s[..<colon].trimmingCharacters(in: .whitespaces).lowercased()) {
            s = s[s.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return CalendarInvite.displaySafe(s, limit: CalendarEventBody.maxTitle - 1)
    }

    /// The message's text as a description: line breaks kept; control,
    /// bidi and invisible characters dropped; within the description's
    /// bound (`CalendarEventBody.maxDescription`, the "…" included).
    static func details(_ bodyText: String) -> String {
        CalendarInvite.textSafe(bodyText, limit: CalendarEventBody.maxDescription - 1)
    }

    /// From, To and Cc as guests: addresses only, lower-cased, each once,
    /// in that order; the user's own left out. Bcc is never read.
    static func guests(from: String, to: String, cc: String, own: Set<String>) -> [String] {
        let mine = Set(own.map { $0.lowercased() })
        var seen = Set<String>()
        var out: [String] = []
        for header in [from, to, cc] {
            for part in MessageParser.splitAddresses(header) {
                let address = MessageParser.emailAddress(part).lowercased()
                guard CalendarEventBody.isAddress(address), !mine.contains(address),
                      seen.insert(address).inserted else { continue }
                out.append(address)
            }
        }
        return out
    }

    /// Encrypted, for this rule: an armored OpenPGP message in the stored
    /// text (inline, whole or in part), a PGP/MIME message whose stored
    /// text is empty (its encrypted entity is not text), or
    /// `readingEncrypted` (the OpenPGP check's verdict, or the structure
    /// recorded at sync). A signed message is not encrypted: its text goes.
    static func isEncrypted(bodyText: String, pgpMIME: Bool, readingEncrypted: Bool) -> Bool {
        readingEncrypted
            || bodyText.contains("-----BEGIN PGP MESSAGE-----")
            || pgpMIME && bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The OpenPGP check found encryption (decrypted or not).
    static func isEncryption(_ reason: PGPIndicator.Reason) -> Bool {
        switch reason {
        case .encrypted, .encryptedAndSigned, .partlyEncrypted, .decryptionUnavailable,
             .passphraseRequired, .decryptionFailed, .notIntegrityProtected:
            return true
        case .none, .signed, .partlySigned, .signerIsNotSender, .unknownKey, .badSignature,
             .keyNotValid, .unsupported, .notChecked:
            return false
        }
    }

    /// The default start, here and for the panel's "+" button
    /// (`createFromButton`): the next full hour from `now` (Gmail's own
    /// default is not documented [A]).
    static func start(now: Date, calendar: Calendar) -> Date {
        calendar.dateInterval(of: .hour, for: now)?.end ?? now
    }
}

extension CalendarIntegration {
    /// "Create event" is offered: Calendar connected for the account, with
    /// a grant that writes events. Read from memory (`loadIfNeeded`).
    func canCreateEvent(accountId: String) -> Bool {
        deps.enabled && status(for: accountId).grant?.canWriteEvents == true
    }

    /// The account's grant from the database, once: the menu needs it
    /// before the panel was ever opened. A local read; no request.
    func loadIfNeeded(accountId: String) async {
        guard deps.enabled, !loaded.contains(accountId) else { return }
        await load(accountId: accountId)
    }
}
