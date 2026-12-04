import Foundation

/// The Outbox flush (drafts saved offline → Gmail Drafts) as a pure loop,
/// and what it tells the user. `MailStore.flushLocalDrafts` supplies the
/// upload; the rules are unit-tested here.
///
/// The rule (DEC-130): a draft Gmail refuses never blocks the others and
/// never leaves the Outbox on its own. Only a lost connection or an account
/// that must sign in again stops the run, since every later upload would
/// fail the same way.
enum OutboxUpload {
    enum Stop: Equatable {
        case offline
        case reauthorization
    }

    struct Report<Row> {
        var uploaded: [Row] = []
        /// Drafts Gmail refused, with the error; they stay in the Outbox.
        var rejected: [(row: Row, error: Error)] = []
        var stoppedBy: Stop?
    }

    /// Uploads `rows` in order. `upload` returns false for a row it skipped
    /// without trying (it stays queued, nothing to report). Main actor: the
    /// upload reads and writes the store.
    @MainActor
    static func run<Row>(_ rows: [Row],
                         isCancelled: () -> Bool = { false },
                         needsReauthorization: (Error) -> Bool,
                         upload: (Row) async throws -> Bool) async -> Report<Row> {
        var report = Report<Row>()
        for row in rows {
            guard !isCancelled() else { break }
            do {
                if try await upload(row) { report.uploaded.append(row) }
            } catch {
                if OfflinePolicy.shouldDefer(error) {
                    report.stoppedBy = .offline
                    break
                }
                if needsReauthorization(error) {
                    report.stoppedBy = .reauthorization
                    break
                }
                report.rejected.append((row, error))
            }
        }
        return report
    }

    // MARK: - Messages

    /// How a draft is named in a message: its subject, quoted and clipped,
    /// or "(no subject)" as Gmail's Drafts list shows it.
    static func draftName(subject: String) -> String {
        let flat = subject.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        guard !flat.isEmpty else { return "(no subject)" }
        let limit = 40
        return "“" + (flat.count > limit ? String(flat.prefix(limit - 1)) + "…" : flat) + "”"
    }

    /// The addresses as a message lists them: “a”, “b” and 2 more.
    static func addressList(_ addresses: [String]) -> String {
        let shown = addresses.prefix(2).map { "“\(clip($0))”" }
        let more = addresses.count - shown.count
        switch (shown.count, more) {
        case (1, _): return shown[0]
        case (_, 0): return shown.joined(separator: " and ")
        default: return shown.joined(separator: ", ") + " and \(more) more"
        }
    }

    private static func clip(_ text: String) -> String {
        let flat = text.split(whereSeparator: { $0.isNewline || $0.isWhitespace }).joined(separator: " ")
        return flat.count > 80 ? String(flat.prefix(79)) + "…" : flat
    }

    /// Banner for a draft Gmail refused, once per draft per launch. Names
    /// the draft and what to do first; Gmail's reason, clipped, comes last
    /// for whoever needs it.
    static func rejectionMessage(subject: String, reason: String? = nil) -> String {
        let text = "Couldn't upload the offline draft \(draftName(subject: subject)) to Gmail. "
            + "It's still in the Outbox: open it, check it, and close it to save it again, or discard it."
        guard let reason = reason.map(clip), !reason.isEmpty else { return text }
        return text + " (\(reason))"
    }

    /// Banner when several drafts were refused in one run.
    static func rejectionMessage(count: Int) -> String {
        "Couldn't upload \(count) offline drafts to Gmail. "
            + "They're still in the Outbox: open each one, check it, and close it to save it again, or discard it."
    }

    /// Notice for a draft saved to Gmail without the entries that are not
    /// email addresses (Gmail would refuse the whole draft for them).
    /// `subject` nil: the draft open in compose, or `several` drafts.
    static func savedWithoutMessage(dropped: [String], subject: String?,
                                    several: Bool = false) -> String {
        let what = several ? "Offline drafts"
            : subject.map { "Draft \(draftName(subject: $0))" } ?? "Draft"
        let noun = dropped.count == 1 ? "it isn't a valid email address"
                                      : "they aren't valid email addresses"
        return "\(what) saved to Drafts without \(addressList(dropped)): \(noun)."
    }
}

/// Recipients checked before a send leaves the Mac, as Gmail does: a
/// message with an entry that is not an email address is not sent.
enum RecipientCheck {
    struct Invalid: LocalizedError, Equatable {
        var field: String
        var text: String

        /// Gmail's wording.
        var errorDescription: String? {
            "The address “\(text)” in the “\(field)” field was not recognized. "
                + "Please make sure that all addresses are properly formed."
        }
    }

    /// The first entry of To, Cc, then Bcc that is not a mailbox.
    static func firstInvalid(to: String, cc: String, bcc: String) -> Invalid? {
        for (field, list) in [("To", to), ("Cc", cc), ("Bcc", bcc)] {
            if let bad = AddressHeader.invalid(list).first { return Invalid(field: field, text: bad) }
        }
        return nil
    }
}
