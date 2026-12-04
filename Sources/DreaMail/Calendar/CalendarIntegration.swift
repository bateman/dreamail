import Foundation
import GRDB
import Observation
import Security

/// One account's Calendar connection, as Settings and the invitation card
/// show it.
enum CalendarAccountStatus: Equatable, Sendable {
    /// The build has no Calendar integration: nothing is shown.
    case off
    case notConnected
    case connected(CalendarGrant)
    /// Connected once, but Google no longer accepts the grant (revoked or
    /// expired). Reconnecting keeps the chosen calendars.
    case needsConsent

    var isConnected: Bool { grant != nil }

    var grant: CalendarGrant? {
        if case .connected(let grant) = self { return grant }
        return nil
    }
}

/// What the invitation card knows about the user's Google Calendar for one
/// invitation. Kept in memory by the card; nothing of it is stored.
enum CalendarInviteCheck: Equatable, Sendable {
    case off
    case notConnected
    case needsConsent
    case checking
    case offline
    /// A Calendar error, as a message without any response body.
    case failed(String)
    case ready(CalendarInviteFindings)

    var findings: CalendarInviteFindings? {
        if case .ready(let findings) = self { return findings }
        return nil
    }

    /// What the card shows once the account's status changed under it: a
    /// disconnect or a refused grant drops findings it still holds.
    func current(_ status: CalendarAccountStatus) -> CalendarInviteCheck {
        guard case .ready = self else { return self }
        return status.isConnected ? self : Self.unusable(status)
    }

    /// The state for an account that cannot be checked.
    static func unusable(_ status: CalendarAccountStatus) -> CalendarInviteCheck {
        switch status {
        case .off: return .off
        case .notConnected, .connected: return .notConnected
        case .needsConsent: return .needsConsent
        }
    }
}

/// The answer to "am I free, and where is this event" for one invitation.
struct CalendarInviteFindings: Equatable, Sendable {
    /// Nil when the invitation has no usable time, no calendar is chosen,
    /// or it is too long to check (`availabilitySkipped`).
    var availability: CalendarAvailabilityResult?
    /// The invitation lasts longer than `CalendarIntegration.maxCheckedSpan`.
    var availabilitySkipped: Bool = false
    /// The invitation's event in the user's Google Calendar; nil when it is
    /// on none of the calendars looked at.
    var event: CalendarInviteEventRecord?
    var grant: CalendarGrant

    /// Where Accept / Decline / Maybe goes (`CalendarRSVPRoute`).
    func route(for facts: CalendarInviteFacts) -> CalendarRSVPRoute {
        CalendarRSVPRoute.route(for: facts, event: event, canWrite: grant.canWriteEvents)
    }

    /// "Add to Calendar" is offered only for an invitation whose organizer
    /// sent it: a forwarded or forged one must not create an event.
    func canAddToCalendar(_ facts: CalendarInviteFacts, organizerIsSender: Bool) -> Bool {
        organizerIsSender
            && CalendarInvitePlan.canAddToCalendar(facts, event: event, canWrite: grant.canWriteEvents)
    }

    /// After the e-mail reply, the invitation is also imported into the
    /// primary calendar with the answer, as Gmail does: only when the
    /// e-mail is the route (the event is not on the calendar), "Add to
    /// Calendar" would be offered, and the answer is one that adds it
    /// (`CalendarInvitePlan.importsWithAnswer`). The sender's DMARC result
    /// is not asked for, as in Gmail: a forwarded invitation often fails it
    /// (DEC-115). The import notifies nobody, so the e-mail stays the
    /// organizer's one notice.
    func importsAfterEmailReply(_ response: CalendarResponse, facts: CalendarInviteFacts,
                                organizerIsSender: Bool) -> Bool {
        route(for: facts) == .emailOnly
            && CalendarInvitePlan.importsWithAnswer(response)
            && canAddToCalendar(facts, organizerIsSender: organizerIsSender)
    }

    /// The answer the card shows when Google Calendar holds this very event
    /// and the card answers there (`route` is `.calendar`): Google's own,
    /// wherever it was given (the side panel, Google Calendar on the web),
    /// so the card and the panel agree (§13). Nil when not answered there
    /// yet, or when the e-mail is the route: the answer the card stored
    /// then stands.
    func calendarAnswer(for facts: CalendarInviteFacts) -> CalendarInvite.RSVP? {
        guard case .calendar = route(for: facts) else { return nil }
        switch event?.selfResponse {
        case "accepted"?: return .accepted
        case "declined"?: return .declined
        case "tentative"?: return .tentative
        default: return nil
        }
    }

    /// After the e-mail reply, the user's copy of this event (imported, or
    /// their own) gets the new answer too, as Gmail keeps its copy in step,
    /// without notifying anybody (`CalendarClient.setOwnResponseQuietly`).
    func updatesCopyAfterEmailReply(_ facts: CalendarInviteFacts) -> Bool {
        guard let event, grant.canWriteEvents, route(for: facts) == .emailOnly,
              event.isImportedCopy, !event.organizerIsSelf, event.calendarId == "primary",
              !facts.isSingleOccurrence else { return false }
        return CalendarRSVPRoute.matches(facts, event)
    }
}

/// The text under the RSVP buttons: where the answer goes, from whom.
/// Pure, so each route's wording is tested. One channel answers
/// (`CalendarIntegration.answer`): Google Calendar when it holds this very
/// event, the e-mail otherwise.
enum CalendarAnswerNote {
    static func text(route: CalendarRSVPRoute, accountId: String, from: String,
                     organizer: String) -> String {
        if case .calendar = route {
            return "The answer is saved in Google Calendar (\(accountId)), which lets \(organizer) know"
        }
        return "Reply from \(from) goes to \(organizer)"
    }
}

/// What answering an invitation did (`CalendarIntegration.answer`). At
/// most one of `calendarWritten` and `emailSent` is true.
struct CalendarAnswerResult: Equatable, Sendable {
    var emailSent: Bool
    var calendarWritten: Bool
    /// The calendar was to be written but was not, so the e-mail was tried
    /// instead: why, without any response body. Nil when the calendar was
    /// written or was not to be written.
    var calendarFailure: String?
    /// Google no longer has the event: the card looks it up again.
    var eventGone: Bool
    /// After the e-mail reply the event was imported into the calendar
    /// (`CalendarInviteFindings.importsAfterEmailReply`).
    var calendarAdded = false
    /// The import after the e-mail reply failed: why, for a passing note.
    /// The answer itself went.
    var addFailure: String?
    /// The findings after the import (or after finding the event already
    /// there), for the card; nil when nothing was imported or looked up.
    var findings: CalendarInviteFindings?
    /// The user's copy in the calendar now has the new answer.
    var copyUpdated = false
    /// Updating the copy failed: why, for a passing note.
    var copyFailure: String?

    static let notSent = CalendarAnswerResult(emailSent: false, calendarWritten: false,
                                              calendarFailure: nil, eventGone: false)
}

/// What the app does once Calendar answered, or failed and the e-mail
/// answered instead (`MailStore.answerInvite`). Pure, for the tests. The
/// e-mail path (#51's `rsvpToInvite`) records and announces itself, so it
/// adds nothing here but the reason the calendar was not used.
struct CalendarAnswerFeedback: Equatable {
    var recordAnswer = false
    var notice: String?
    var error: String?

    init(recordAnswer: Bool = false, notice: String? = nil, error: String? = nil) {
        self.recordAnswer = recordAnswer
        self.notice = notice
        self.error = error
    }

    init(_ result: CalendarAnswerResult, status: CalendarInvite.RSVP, organizer: String) {
        if result.calendarWritten {
            self.init(recordAnswer: true,
                      notice: "\(status.subjectPrefix) — saved in Google Calendar, which lets \(organizer) know")
        } else if let failure = result.calendarFailure, result.emailSent {
            self.init(error: Self.calendarNotUpdatedMessage(failure))
        } else if result.emailSent, result.calendarAdded {
            self.init(notice: "\(status.subjectPrefix) — reply sent to \(organizer) and added to Google Calendar")
        } else if result.emailSent, let failure = result.addFailure {
            self.init(notice: "\(status.subjectPrefix) — reply sent to \(organizer). " + Self.notAddedMessage(failure))
        } else if result.emailSent, let failure = result.copyFailure {
            self.init(notice: "\(status.subjectPrefix) — reply sent to \(organizer). " + Self.copyNotUpdatedMessage(failure))
        } else {
            self.init()
        }
    }

    static func copyNotUpdatedMessage(_ failure: String) -> String {
        "The event in Google Calendar still shows the earlier answer: " + failure
    }

    static func notAddedMessage(_ failure: String) -> String {
        "The event was not added to Google Calendar: " + failure
    }

    static func calendarNotUpdatedMessage(_ failure: String) -> String {
        "Google Calendar was not updated, so the reply was e-mailed instead: " + failure
    }
}

/// The Calendar integration as the app's UI sees it: connect and disconnect
/// one account, choose its calendars, check an invitation, answer it, add it
/// to the calendar. The only door from outside the Calendar folder.
///
/// Stores nothing beyond `CalendarStore`'s rows (the grant and the chosen
/// calendars). Where each invitation's event is (or that it is on no
/// calendar) is kept in memory for `locateCacheLifetime`, by account and
/// iCalendar UID, so reopening a message does not ask every chosen calendar
/// again; account removal (`forget`) and disconnect clear it. A rate limit
/// pauses the account's Calendar requests for as long as Google asks. Logs
/// nothing. With the switch off every method refuses before any request,
/// Keychain read or browser.
@MainActor
@Observable
final class CalendarIntegration {
    static let shared = CalendarIntegration(dependencies: .live)

    struct Dependencies {
        var enabled: Bool
        var database: @MainActor () -> any DatabaseWriter
        var steps: CalendarAuthorization.Steps
        var transport: CalendarTransport
        var readRefreshToken: CalendarTokenSource.ReadRefreshToken
        var refresh: CalendarTokenSource.Refresh
        /// Deletes the account's Calendar refresh token; the Keychain status.
        var deleteRefreshToken: @Sendable (_ accountId: String) -> OSStatus

        static let live = Dependencies(
            enabled: CalendarFeatures.isEnabled,
            database: { AppDatabase.shared.dbPool },
            steps: .live,
            transport: .live,
            readRefreshToken: { Keychain.read($0) },
            refresh: { try await OAuthService.refreshAccessToken(refreshToken: $0) },
            deleteRefreshToken: {
                Keychain.deleteReportingStatus(CalendarAuthorization.keychainKey(accountId: $0))
            })
    }

    /// Granted scopes by account, read from the database.
    private(set) var grants: [String: CalendarGrant] = [:]
    /// The chosen calendars by account, read from the database.
    private(set) var chosen: [String: [CalendarSourceRecord]] = [:]
    /// Accounts whose grant Google refused since launch. In memory only.
    /// Set here and by the side panel's refresh (`CalendarPanelSync`).
    var needingConsent: Set<String> = []
    /// Accounts whose Calendar consent is open in the browser.
    private(set) var connecting: Set<String> = []
    @ObservationIgnored var loaded: Set<String> = []

    // The side panel (`CalendarPanelSync.swift`): bumped whenever its cache
    // or choice changed, so the panel reads it again.
    var panelRevision = 0
    /// colors.get by account: memory only, once per launch (§7.2).
    @ObservationIgnored var panelPalettes: [String: GColors] = [:]
    /// Rate limits in a row by account, for the backoff.
    @ObservationIgnored var panelRateLimits: [String: Int] = [:]
    /// Accounts whose panel refresh is under way: one at a time each.
    @ObservationIgnored var panelRefreshing: Set<String> = []
    /// Accounts asked to refresh while one ran (a calendar just ticked):
    /// read once more when it ends.
    /// The newest window and zone asked for, by account.
    @ObservationIgnored var panelRefreshAgain: [String: (window: DateInterval, zone: TimeZone)] = [:]
    /// The last refresh failure by account, as one sentence for the
    /// panel's tooltip; nil after a success.
    var panelFailures: [String: String] = [:]
    /// The panel's recent writes, which a refresh keeps over its read
    /// (`CalendarPanelStore.merged`). Memory only, bounded, short-lived.
    @ObservationIgnored var panelLocalWrites: [CalendarPanelLocalWrite.Key: CalendarPanelLocalWrite] = [:]
    /// Seconds before each re-read of a Google Meet link Google is still
    /// making (`followPendingMeet`): about half a minute in all, inside
    /// the local write's lifetime. Tests shorten it.
    @ObservationIgnored var meetFollowUpDelays: [TimeInterval] = [1, 2, 4, 8, 15]
    /// Deletes sent from the panel and not answered yet: hidden meanwhile,
    /// even if the panel was closed and opened again.
    var panelDeleting: [CalendarPanelPendingDelete] = []
    /// The delete waiting out "Event deleted · Undo": here, not in the
    /// panel's view, which a layout change rebuilds (Gmail keeps the notice
    /// across navigation).
    var panelUndo: CalendarPanelUndo?
    /// An event is selected in the panel and the last click was in it:
    /// Return and Space are the panel's (`CalendarPanelKeys`), not the
    /// mail list's.
    @ObservationIgnored var panelOwnsKeys = false
    /// A popover of the panel is up (an event's details, quick create):
    /// Escape closes it, never the mailbox's reading pane behind it.
    @ObservationIgnored var panelPopoverOpen = false
    /// The panel's frame while its event editor is open (DEC-129): Escape
    /// is the editor's only with the focus in it, else the mailbox's.
    @ObservationIgnored var panelEditorFrame: CGRect?
    /// Sends `panelUndo` when its notice ends, panel on screen or not.
    @ObservationIgnored var panelUndoTimer: Task<Void, Never>?
    /// `undoWindow`; shorter in the tests.
    @ObservationIgnored var panelUndoWindow: TimeInterval = CalendarIntegration.undoWindow
    /// A write's failure the panel has not shown yet (it was closed before
    /// the answer came): its banner at the next opening.
    var panelNotice: CalendarPanelNotice?
    /// Bumped by an RSVP in the panel: an invitation card on screen looks
    /// its event up again, so it shows the answer (§13).
    var panelAnswerRevision = 0
    /// Bumped when the invitation card wrote the calendar (an answer, a
    /// copy's answer, an import): the panel reads its accounts again.
    var cardAnswerRevision = 0
    /// "Create event" from a message (§11): the panel opens its full
    /// editor with this prefill, then clears it. Memory only.
    var panelCreateRequest: CalendarMessageEventRequest?

    let deps: Dependencies
    @ObservationIgnored private var tokenSources: [String: CalendarTokenSource] = [:]
    /// Where an invitation's event is, nil for "on no calendar". Memory
    /// only, bounded, short-lived.
    @ObservationIgnored private var located: [LocateKey: (event: CalendarInviteEventRecord?, at: Date)] = [:]
    /// No Calendar request for the account before this time (rate limit).
    @ObservationIgnored var pausedUntil: [String: Date] = [:]
    /// Bumped by disconnect and removal: work started before must not write
    /// its results back.
    @ObservationIgnored var generation: [String: Int] = [:]
    let now: @MainActor () -> Date

    /// One event: a UID, and the occurrence (`RECURRENCE-ID`) when the
    /// invitation is for one. Not the message: one message can carry several
    /// invitations, and several messages one event.
    struct LocateKey: Hashable {
        var accountId: String
        var uid: String
        var occurrence: String?
    }

    static let locateCacheLifetime: TimeInterval = 10 * 60
    static let locateCacheLimit = 200
    /// When Google says to slow down without saying for how long.
    static let defaultPause: TimeInterval = 60
    /// Longer invitations are not checked for conflicts: the window would
    /// read weeks of events.
    static let maxCheckedSpan: TimeInterval = 31 * 24 * 3600
    /// What the invitation sends to `events.import`, cut short: it is
    /// written by the sender.
    static let importTextLimit = 200

    init(dependencies: Dependencies, now: @escaping @MainActor () -> Date = { Date() }) {
        deps = dependencies
        self.now = now
    }

    // MARK: Account

    func status(for accountId: String) -> CalendarAccountStatus {
        guard deps.enabled else { return .off }
        guard let grant = grants[accountId], !grant.isEmpty else { return .notConnected }
        return needingConsent.contains(accountId) ? .needsConsent : .connected(grant)
    }

    /// Reads the account's grant and chosen calendars. Nothing with the
    /// switch off.
    func load(accountId: String) async {
        guard deps.enabled else { return }
        let started = generation[accountId, default: 0]
        let db = deps.database()
        let row = try? await db.read { db in
            (try CalendarStore.grant(db, accountId: accountId),
             try CalendarStore.chosenCalendars(db, accountId: accountId))
        }
        guard generation[accountId, default: 0] == started else { return }
        grants[accountId] = row?.0
        chosen[accountId] = row?.1 ?? []
        loaded.insert(accountId)
    }

    /// The separate Calendar consent in the browser, on an explicit user
    /// action. The first grant chooses the primary calendar; a reconnect
    /// keeps the user's choice. False when a consent for the account is
    /// already open (nothing was done). Throws `isAPINotEnabled` after
    /// saving the grant when the app's project has the Calendar API off.
    @discardableResult
    func connect(accountId: String) async throws -> Bool {
        guard deps.enabled else { throw CalendarError.switchedOff }
        guard !connecting.contains(accountId) else { return false }
        connecting.insert(accountId)
        defer { connecting.remove(accountId) }
        let grant = try await CalendarAuthorization.request(
            accountId: accountId, enabled: deps.enabled, steps: deps.steps)
        let tokens = tokenSource(accountId)
        await tokens.invalidate()
        // The calendar list names the primary calendar; without it (scope
        // unticked, offline) "primary" stands for it.
        var listed: [GCalendarListEntry] = []
        var apiNotEnabled: CalendarError?
        if grant.canListCalendars {
            do {
                listed = try await client(accountId, grant).calendars()
            } catch let error as CalendarError where error.isAPINotEnabled {
                // The grant is kept, but nothing will work: said once
                // connected, not later as "not in your calendar".
                apiNotEnabled = error
            } catch {}
        }
        let calendars = listed
        let scopes = grant.scopes.sorted().joined(separator: " ")
        try await deps.database().write { db in
            try CalendarStore.saveGrant(db, accountId: accountId, scopes: scopes, at: Date(),
                                        calendars: calendars)
            if !calendars.isEmpty {
                try CalendarStore.reconcileChosenCalendars(db, accountId: accountId, with: calendars)
            }
        }
        needingConsent.remove(accountId)
        pausedUntil[accountId] = nil
        panelRateLimits[accountId] = nil
        panelFailures[accountId] = nil
        forgetLocated(accountId)
        await load(accountId: accountId)
        if let apiNotEnabled { throw apiNotEnabled }
        return true
    }

    /// Forgets the token first (so nothing can use it once the rows are
    /// gone), then the grant and the chosen calendars, then the memory.
    func disconnect(accountId: String) async throws {
        guard deps.enabled else { throw CalendarError.switchedOff }
        let status = deps.deleteRefreshToken(accountId)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw CalendarError.keychainUnavailable(status)
        }
        try await deps.database().write { db in
            try CalendarStore.forget(db, accountId: accountId)
        }
        await forget(accountId: accountId)
    }

    /// The account is gone (removed) or disconnected: everything the
    /// integration holds for it in memory goes, the cached access token
    /// included. The database rows and the Keychain token are the account
    /// removal's (`AccountLifecycle`, `removeOutsideDatabase`).
    func forget(accountId: String) async {
        generation[accountId, default: 0] += 1
        await tokenSources[accountId]?.invalidate()
        tokenSources[accountId] = nil
        grants[accountId] = nil
        chosen[accountId] = nil
        loaded.remove(accountId)
        needingConsent.remove(accountId)
        pausedUntil[accountId] = nil
        forgetLocated(accountId)
        panelPalettes[accountId] = nil
        panelRateLimits[accountId] = nil
        panelFailures[accountId] = nil
        panelLocalWrites = panelLocalWrites.filter { $0.key.accountId != accountId }
        if panelNotice?.accountId == accountId { panelNotice = nil }
        if panelUndo?.delete.record.accountId == accountId { panelUndo = nil }
        panelRevision += 1
    }

    // MARK: Chosen calendars

    /// Every calendar the account can see, for the choice in Settings.
    func calendarList(accountId: String) async throws -> [GCalendarListEntry] {
        let grant = try usableGrant(accountId)
        guard grant.canListCalendars else { throw CalendarError.notGranted(.calendarList) }
        try checkNotPaused(accountId)
        do {
            return try await client(accountId, grant).calendars()
        } catch {
            noteFailure(error, accountId: accountId)
            throw error
        }
    }

    func choose(_ entries: [GCalendarListEntry], accountId: String) async throws {
        guard deps.enabled else { throw CalendarError.switchedOff }
        try await deps.database().write { db in
            try CalendarStore.setChosenCalendars(db, accountId: accountId, entries)
        }
        forgetLocated(accountId)
        await load(accountId: accountId)
    }

    // MARK: Invitation

    /// Where the invitation's event is and whether the user is free, from
    /// the chosen calendars. Never throws: every failure is a state the card
    /// shows. `occurrence` is the invitation's `RECURRENCE-ID`, if any.
    func check(_ facts: CalendarInviteFacts, occurrence: String? = nil, messageId: String,
               accountId: String) async -> CalendarInviteCheck {
        guard deps.enabled else { return .off }
        if !loaded.contains(accountId) { await load(accountId: accountId) }
        guard case .connected(let grant) = status(for: accountId) else {
            return .unusable(status(for: accountId))
        }
        if isPaused(accountId) { return .failed(Self.pausedMessage) }
        let started = generation[accountId, default: 0]
        let service = CalendarInviteService(client: client(accountId, grant), grant: grant)
        let calendars = chosen[accountId] ?? []
        let key = LocateKey(accountId: accountId, uid: facts.uid, occurrence: occurrence)
        do {
            let event: CalendarInviteEventRecord?
            if let cached = cachedLocation(key) {
                event = cached.event
            } else if grant.canReadEvents {
                event = try await service.locate(facts, chosen: calendars, messageId: messageId,
                                                 accountId: accountId)
                guard generation[accountId, default: 0] == started else {
                    return .unusable(status(for: accountId))
                }
                remember(event, for: key)
            } else {
                event = nil
            }
            var findings = CalendarInviteFindings(event: event, grant: grant)
            if let span = facts.span, span.end.timeIntervalSince(span.start) > Self.maxCheckedSpan {
                findings.availabilitySkipped = true
            } else {
                findings.availability = try await service.availability(for: facts, chosen: calendars)
            }
            guard generation[accountId, default: 0] == started else {
                return .unusable(status(for: accountId))
            }
            return .ready(findings)
        } catch {
            guard generation[accountId, default: 0] == started else {
                return .unusable(status(for: accountId))
            }
            return noteFailure(error, accountId: accountId)
        }
    }

    /// Accept / Decline / Maybe, through exactly one channel
    /// (`CalendarRSVPRoute`): on the calendar that holds this very event,
    /// where Google notifies the organizer, or else by the e-mail reply
    /// (`sendEmail`, #51's path). A calendar write that fails, or an account
    /// paused by a rate limit, falls back to the e-mail, so the organizer
    /// always gets one answer and never two.
    ///
    /// Once the e-mail went, an invitation that is not on the calendar is
    /// imported there with the answer, as Gmail does
    /// (`CalendarInviteFindings.importsAfterEmailReply`), and the user's
    /// copy already there gets the new answer
    /// (`CalendarInviteFindings.updatesCopyAfterEmailReply`). Neither
    /// notifies anybody, and neither failing undoes the answer. Without
    /// findings (the card's check not done) the import still looks first.
    func answer(_ response: CalendarResponse, facts: CalendarInviteFacts,
                occurrence: String? = nil, findings: CalendarInviteFindings?,
                accountId: String, organizerIsSender: Bool, messageId: String,
                sendEmail: () async -> Bool) async -> CalendarAnswerResult {
        guard facts.isAnswerable else { return .notSent }
        var result = CalendarAnswerResult.notSent
        if deps.enabled, let findings, case .connected(let grant) = status(for: accountId),
           case .calendar = findings.route(for: facts) {
            if isPaused(accountId) {
                result.calendarFailure = Self.slowDownMessage
            } else {
                let started = generation[accountId, default: 0]
                let service = CalendarInviteService(client: client(accountId, grant), grant: grant)
                let outcome = await service.respond(response, facts: facts, event: findings.event)
                if !outcome.needsEmail {
                    result.calendarWritten = true
                    // The card shows Google's answer (`calendarAnswer`):
                    // now this one, also at its next look.
                    var updated = findings
                    updated.event?.selfResponse = response.rawValue
                    result.findings = updated
                    // Not for an account disconnected or removed meanwhile.
                    guard generation[accountId, default: 0] == started else { return result }
                    if let event = updated.event {
                        remember(event, for: LocateKey(accountId: accountId, uid: facts.uid, occurrence: occurrence))
                    }
                    cardAnswerRevision += 1
                    return result
                }
                result.eventGone = outcome.eventGone
                if outcome.eventGone {
                    located[LocateKey(accountId: accountId, uid: facts.uid, occurrence: occurrence)] = nil
                } else if outcome.offline {
                    result.calendarFailure = Self.offlineMessage
                } else if let error = outcome.calendarError {
                    noteFailure(error, accountId: accountId)
                    result.calendarFailure = Self.answerFailureMessage(for: error)
                }
            }
        }
        result.emailSent = await sendEmail()
        // The calendar did not take the answer and the e-mail sent it: the
        // card must not keep showing Google's earlier answer over it.
        if result.emailSent, result.calendarFailure != nil, var stale = findings {
            stale.event?.selfResponse = nil
            result.findings = stale
            located[LocateKey(accountId: accountId, uid: facts.uid, occurrence: occurrence)] = nil
        }
        guard result.emailSent, deps.enabled,
              case .connected(let grant) = status(for: accountId) else { return result }
        var base = findings ?? CalendarInviteFindings(grant: grant)
        base.grant = grant
        if base.importsAfterEmailReply(response, facts: facts, organizerIsSender: organizerIsSender) {
            await importAfterEmailReply(response, facts: facts, occurrence: occurrence,
                                        findings: base, messageId: messageId,
                                        accountId: accountId, into: &result)
        } else if base.updatesCopyAfterEmailReply(facts), let event = base.event {
            if isPaused(accountId) {
                result.copyFailure = Self.slowDownMessage
                return result
            }
            let service = CalendarInviteService(client: client(accountId, grant), grant: grant)
            do {
                try await service.updateCopy(event, response: response)
                result.copyUpdated = true
                cardAnswerRevision += 1
            } catch {
                noteFailure(error, accountId: accountId)
                result.copyFailure = Self.message(for: error)
            }
        }
        return result
    }

    /// The import after the e-mail reply. Looks the UID up again first, as
    /// "Add to Calendar" does; an event already there is not imported again
    /// (nor written: the e-mail answered). Then asks the primary calendar
    /// for the UID with deleted events included: any match, or any failure
    /// of that lookup, means no import, so a deleted event is never brought
    /// back.
    private func importAfterEmailReply(_ response: CalendarResponse, facts: CalendarInviteFacts,
                                       occurrence: String?, findings: CalendarInviteFindings,
                                       messageId: String, accountId: String,
                                       into result: inout CalendarAnswerResult) async {
        guard case .connected(let grant) = status(for: accountId), grant.canWriteEvents else { return }
        guard !isPaused(accountId) else {
            result.addFailure = Self.slowDownMessage
            return
        }
        let started = generation[accountId, default: 0]
        let key = LocateKey(accountId: accountId, uid: facts.uid, occurrence: occurrence)
        let service = CalendarInviteService(client: client(accountId, grant), grant: grant)
        do {
            var updated = findings
            var imported = false
            if let existing = try await service.locate(facts, chosen: chosen[accountId] ?? [],
                                                       messageId: messageId, accountId: accountId) {
                updated.event = existing
            } else if try await service.primaryHasEvent(facts) {
                return
            } else {
                updated.event = try await service.addToCalendar(
                    Self.importable(facts), response: response, messageId: messageId,
                    accountId: accountId)
                imported = true
            }
            guard generation[accountId, default: 0] == started else { return }
            remember(updated.event, for: key)
            result.findings = updated
            result.calendarAdded = imported
            if imported { cardAnswerRevision += 1 }
        } catch {
            noteFailure(error, accountId: accountId)
            result.addFailure = Self.message(for: error)
        }
    }

    /// "Add to calendar" on the primary calendar, with the account's Google
    /// address as the guest (`CalendarInvitePlan.importBody`), answering
    /// `response` (the answer already given, if any). Looks the UID up again
    /// first, without the cache: an event already on a calendar is not
    /// imported twice, and one deleted from the primary calendar is not
    /// brought back (`CalendarError.alreadyOnCalendar`); a failed lookup
    /// imports nothing. The sender's title and place are cut short. Returns
    /// the findings with the event, so the card's route follows it.
    func addToCalendar(_ facts: CalendarInviteFacts, occurrence: String? = nil,
                       findings: CalendarInviteFindings, organizerIsSender: Bool,
                       response: CalendarResponse?, messageId: String,
                       accountId: String) async throws -> CalendarInviteFindings {
        guard deps.enabled else { throw CalendarError.switchedOff }
        let grant = try usableGrant(accountId)
        guard findings.canAddToCalendar(facts, organizerIsSender: organizerIsSender) else {
            throw CalendarError.notGranted(.writeEvents)
        }
        try checkNotPaused(accountId)
        let started = generation[accountId, default: 0]
        let key = LocateKey(accountId: accountId, uid: facts.uid, occurrence: occurrence)
        let service = CalendarInviteService(client: client(accountId, grant), grant: grant)
        do {
            var updated = findings
            if let existing = try await service.locate(facts, chosen: chosen[accountId] ?? [],
                                                       messageId: messageId, accountId: accountId) {
                updated.event = existing
            } else if try await service.primaryHasEvent(facts) {
                // Deleted, or not readable as the invitation's: never
                // imported over (it could come back with the sender's text).
                throw CalendarError.alreadyOnCalendar
            } else {
                updated.event = try await service.addToCalendar(
                    Self.importable(facts), response: response, messageId: messageId,
                    accountId: accountId)
            }
            if generation[accountId, default: 0] == started {
                remember(updated.event, for: key)
                cardAnswerRevision += 1
            }
            return updated
        } catch {
            noteFailure(error, accountId: accountId)
            throw error
        }
    }

    /// The invitation as it may be imported: the sender's title and place,
    /// display-safe and short. A place holding the meeting link is not cut
    /// short, or the cut link would be lost (and added again after it).
    static func importable(_ facts: CalendarInviteFacts) -> CalendarInviteFacts {
        var safe = facts
        safe.summary = CalendarInvite.displaySafe(facts.summary, limit: importTextLimit)
        let holdsLink = facts.meetingLink.map { facts.location.contains($0) } ?? false
        safe.location = CalendarInvite.displaySafe(
            facts.location, limit: holdsLink ? CalendarInvite.Limits.maxDisplayLength : importTextLimit)
        return safe
    }

    // MARK: Plumbing

    private func usableGrant(_ accountId: String) throws -> CalendarGrant {
        switch status(for: accountId) {
        case .off: throw CalendarError.switchedOff
        case .connected(let grant): return grant
        case .notConnected, .needsConsent: throw CalendarError.notGranted(nil)
        }
    }

    func isPaused(_ accountId: String) -> Bool {
        guard let until = pausedUntil[accountId] else { return false }
        return until > now()
    }

    private func checkNotPaused(_ accountId: String) throws {
        if isPaused(accountId) { throw CalendarError.rateLimited(retryAfter: nil) }
    }

    /// Why the calendar did not take the answer, once the e-mail answers
    /// instead: never "try again", which would invite a second answer.
    static func answerFailureMessage(for error: CalendarError) -> String {
        if case .rateLimited = error { return slowDownMessage }
        return message(for: error)
    }

    static let slowDownMessage = "Google Calendar asked DreaMail to slow down."
    static let offlineMessage = "You're offline — Google Calendar can't be reached."

    static var pausedMessage: String {
        CalendarError.rateLimited(retryAfter: nil).errorDescription ?? "Google Calendar is busy."
    }

    private func tokenSource(_ accountId: String) -> CalendarTokenSource {
        if let source = tokenSources[accountId] { return source }
        let source = CalendarTokenSource(accountId: accountId, enabled: deps.enabled,
                                         readRefreshToken: deps.readRefreshToken,
                                         refresh: deps.refresh)
        tokenSources[accountId] = source
        return source
    }

    func client(_ accountId: String, _ grant: CalendarGrant) -> CalendarClient {
        CalendarClient(grant: grant, tokens: tokenSource(accountId),
                       transport: .gated(enabled: deps.enabled, deps.transport))
    }

    private func cachedLocation(_ key: LocateKey) -> (event: CalendarInviteEventRecord?, at: Date)? {
        guard let cached = located[key],
              now().timeIntervalSince(cached.at) < Self.locateCacheLifetime else { return nil }
        return cached
    }

    private func remember(_ event: CalendarInviteEventRecord?, for key: LocateKey) {
        let time = now()
        located = located.filter { time.timeIntervalSince($0.value.at) < Self.locateCacheLifetime }
        while located.count >= Self.locateCacheLimit,
              let oldest = located.min(by: { $0.value.at < $1.value.at })?.key {
            located[oldest] = nil
        }
        located[key] = (event, time)
    }

    /// Also after an RSVP in the side panel: the card's next check reads
    /// Google's answer, not the one held from before.
    func forgetLocated(_ accountId: String) {
        located = located.filter { $0.key.accountId != accountId }
    }

    /// For tests: how many invitation locations are held in memory.
    var locatedCount: Int { located.count }

    /// The card state for a failure. Only Google refusing the grant marks
    /// the account as needing consent; a scope the user did not grant is
    /// an error of that call. A rate limit pauses the account's requests.
    @discardableResult
    private func noteFailure(_ error: Error, accountId: String) -> CalendarInviteCheck {
        if case .rateLimited(let retryAfter)? = error as? CalendarError {
            pausedUntil[accountId] = now().addingTimeInterval(retryAfter ?? Self.defaultPause)
        }
        return Self.check(for: error, onRefusedGrant: { needingConsent.insert(accountId) })
    }

    /// Pure mapping from an error to what the card shows.
    static func check(for error: Error, onRefusedGrant: () -> Void = {}) -> CalendarInviteCheck {
        switch error as? CalendarError {
        case .switchedOff?:
            return .off
        case .notGranted(.none)?:
            onRefusedGrant()
            return .needsConsent
        case .notGranted(.some(_))?:
            return .failed(missingScopeMessage)
        case let calendarError?:
            return .failed(message(for: calendarError))
        case nil:
            return TransientNetworkError.isTransient(error)
                ? .offline : .failed("Google Calendar could not be checked.")
        }
    }

    static let missingScopeMessage =
        "This needs a Google Calendar permission that was not granted. Reconnect to grant it."

    /// A Calendar error as one sentence without any response body.
    static func message(for error: Error) -> String {
        if TransientNetworkError.isTransient(error) { return offlineMessage }
        switch error as? CalendarError {
        case .notGranted(.some(_))?: return missingScopeMessage
        case let calendarError?: return calendarError.errorDescription ?? "Google Calendar failed."
        case nil: return "Google Calendar failed."
        }
    }
}
