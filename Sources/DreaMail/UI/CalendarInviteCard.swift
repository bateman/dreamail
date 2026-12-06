import SwiftUI

/// Gmail-style calendar invite card: title, when, where, and
/// Accept / Decline / Maybe. Loads the `.ics` attachment, parses it, and
/// posts an iTIP METHOD:REPLY via `MailStore.rsvpToInvite` unless the
/// answer goes on Google Calendar instead (`MailStore.answerInvite`).
///
/// RSVP does not write to any local calendar — use **Open in Calendar** (or
/// Save / Quick Look) to hand the original `.ics` to Calendar.app.
///
/// With the Google Calendar build switch on (`MailStore.calendarUIEnabled`)
/// the card also says whether the user is free, offers "Add to Calendar"
/// and answers on the Google calendar that holds the event, through
/// `MailStore.answerInvite`. With it off the card is exactly as before.
struct CalendarInviteCard: View {
    @Environment(\.mailAccent) private var accent
    @Environment(MailStore.self) private var store
    /// The open conversation's invitations: reads shared with the
    /// supersession check, and which ones a later message replaced.
    @Environment(ThreadCalendarInvites.self) private var threadInvites: ThreadCalendarInvites?
    let message: Message
    let attachment: AttachmentRow
    var fontScale: Double = 1.0

    /// All VEVENTs from the ICS (multi-slot / series+exception files).
    private enum InviteLoad { case loading, loaded([CalendarInvite]), failed(String), hidden }
    @State private var load: InviteLoad = .loading
    private struct PendingResponse {
        let key: String
        let status: CalendarInvite.RSVP
    }
    @State private var sending: PendingResponse?
    @State private var localRSVPByKey: [String: CalendarInvite.RSVP] = [:]
    /// Google Calendar's view of each invite, by `rsvpKey` (step 4A, only
    /// with `MailStore.calendarUIEnabled`). In memory: nothing is stored.
    @State private var calendarChecks: [String: CalendarInviteCheck] = [:]
    @State private var addingToCalendar: String?
    /// The panel's answer count last seen (`panelAnswerRevision`).
    @State private var seenPanelAnswer: Int?

    var body: some View {
        Group {
            switch load {
            case .loading:
                loadingRow
            case .loaded(let invites):
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(invites.enumerated()), id: \.offset) { _, invite in
                        inviteBody(invite)
                    }
                }
            case .hidden:
                EmptyView()
            case .failed(let loadError):
                Text(loadError)
                    .font(PMFont.caption(fontScale))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.secondary.opacity(0.08),
                                in: RoundedRectangle(cornerRadius: PMRadius.md))
            }
        }
        .task(id: "\(message.id)|\(attachment.id ?? 0)") {
            await loadInvite()
        }
        // An answer given in the side panel: look the event up again, so
        // the card shows it (§13). The findings held stay meanwhile, so the
        // buttons keep their route (DEC-100) while it looks.
        .task(id: CalendarIntegration.shared.panelAnswerRevision) {
            let revision = CalendarIntegration.shared.panelAnswerRevision
            defer { seenPanelAnswer = revision }
            guard let seen = seenPanelAnswer, seen != revision, store.calendarUIEnabled,
                  case .loaded(let invites) = load else { return }
            for invite in checkable(invites) {
                guard !Task.isCancelled else { return }
                await checkCalendar(invite, keepingFindings: true)
            }
        }
    }

    private var loadingRow: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("Loading calendar invite…")
                .font(PMFont.caption(fontScale))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.08),
                    in: RoundedRectangle(cornerRadius: PMRadius.md))
    }

    @ViewBuilder
    private func inviteBody(_ invite: CalendarInvite) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: invite.isCancelled
                      ? "calendar.badge.minus" : "calendar")
                    .font(.system(size: 18 * fontScale, weight: .semibold))
                    .foregroundStyle(invite.isCancelled ? Color.secondary : accent.foreground)
                    .frame(width: 28, height: 28)
                    .background(
                        (invite.isCancelled ? Color.secondary : accent.fill)
                            .opacity(0.12),
                        in: RoundedRectangle(cornerRadius: PMRadius.sm)
                    )

                VStack(alignment: .leading, spacing: 3) {
                    Text(invite.summary)
                        .font(.system(size: 13.5 * fontScale, weight: .semibold))
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                    Text(invite.whenDescription())
                        .font(PMFont.secondary(fontScale))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    if let repeats = invite.repeatDescription {
                        Label(repeats, systemImage: "repeat")
                            .font(PMFont.caption(fontScale))
                            .foregroundStyle(.secondary)
                            .labelStyle(.titleAndIcon)
                    }
                    if !invite.location.isEmpty {
                        Label(invite.location, systemImage: "mappin.and.ellipse")
                            .font(PMFont.caption(fontScale))
                            .foregroundStyle(.secondary)
                            .labelStyle(.titleAndIcon)
                            .textSelection(.enabled)
                    }
                    if !invite.organizerEmail.isEmpty {
                        let email = CalendarInvite.displaySafe(
                            invite.organizerEmail, limit: 254)
                        let who = invite.organizerName.isEmpty
                            ? email
                            : "\(invite.organizerName) <\(email)>"
                        Text("Organizer · \(who)")
                            .font(PMFont.caption(fontScale))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                    }
                }
                Spacer(minLength: 0)
            }

            if invite.isCancelled {
                HStack(spacing: 8) {
                    statusPill("Cancelled", color: .secondary)
                    Spacer(minLength: 0)
                    fileActions
                }
            } else if invite.isActionable, let reason = supersededReason(invite) {
                // A later message moved or cancelled the event: answering
                // this copy would send its old SEQUENCE (DEC-156).
                rsvpRow(for: invite, superseded: true)
                Label(reason.notice, systemImage: "info.circle")
                    .font(PMFont.caption(fontScale))
                    .foregroundStyle(.secondary)
                    .labelStyle(.titleAndIcon)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(reason.notice)
                    .accessibilityIdentifier("calendarInviteSuperseded")
            } else if invite.isActionable {
                if store.calendarUIEnabled {
                    calendarRow(invite)
                }
                rsvpRow(for: invite)
                replyRecipientNote(invite)
            } else {
                // PUBLISH / REPLY / unknown METHOD: show the event but don't
                // offer Accept (would email an untrusted ORGANIZER). Still
                // let the user open the .ics in Calendar.app.
                HStack(spacing: 8) {
                    statusPill(statusLabel(invite), color: .secondary)
                    Spacer(minLength: 0)
                    fileActions
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.08),
                    in: RoundedRectangle(cornerRadius: PMRadius.md))
        .overlay {
            RoundedRectangle(cornerRadius: PMRadius.md)
                .strokeBorder(
                    invite.isActionable && supersededReason(invite) == nil
                        ? accent.fill.opacity(0.22)
                        : Color.primary.opacity(0.08),
                    lineWidth: 1)
        }
        .contextMenu {
            Button("Open in Calendar") {
                store.openAttachment(attachment, message: message)
            }
            Button("Quick Look") {
                store.quickLookAttachment(attachment, message: message)
            }
            Button("Save As…") {
                store.saveAttachment(attachment, message: message)
            }
        }
    }

    @ViewBuilder
    private func rsvpRow(for invite: CalendarInvite, superseded: Bool = false) -> some View {
        let key = rsvpKey(invite)
        HStack(spacing: 8) {
            ForEach(CalendarInvite.RSVP.allCases, id: \.rawValue) { status in
                rsvpButton(status, invite: invite, superseded: superseded)
            }
            Spacer(minLength: 0)
            if let shown = shownAnswer(invite, key: key) {
                statusPill(shown.subjectPrefix, color: tint(for: shown))
            }
            fileActions
        }
    }

    /// Where Accept / Decline / Maybe sends the reply, and from which
    /// address: the ICS's ORGANIZER, which its author chose. Always shown;
    /// flagged when it is not the address the message came from (a forged
    /// invite would otherwise make the user answer a third party unseen).
    ///
    /// With Google Calendar connected, the line follows the route the
    /// buttons take (`CalendarRSVPRoute`): the calendar when it holds this
    /// very event, the e-mail otherwise, never both. Until the calendar is
    /// checked the answer goes by e-mail only, and the line says so.
    @ViewBuilder
    private func replyRecipientNote(_ invite: CalendarInvite) -> some View {
        let sender = MessageParser.emailAddress(message.fromHeader)
        let from = store.rsvpIdentity(for: message, invite: invite).email
        let route = answerRoute(invite)
        if route != .emailOnly {
            let note = CalendarAnswerNote.text(route: route, accountId: message.accountId,
                                               from: from, organizer: invite.organizerEmail)
            if invite.organizerIsSender(senderEmail: sender) {
                Text(note)
                    .font(PMFont.caption(fontScale))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .textSelection(.enabled)
            } else {
                let warning = "\(note). The organizer \(invite.organizerEmail) is not the sender \(CalendarInvite.displaySafe(sender, limit: 254))."
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(PMFont.caption(fontScale))
                    .foregroundStyle(.orange)
                    .labelStyle(.titleAndIcon)
                    .textSelection(.enabled)
            }
        } else if invite.organizerIsSender(senderEmail: sender) {
            Text("Reply from \(from) goes to \(invite.organizerEmail)")
                .font(PMFont.caption(fontScale))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        } else {
            Label("Reply from \(from) goes to \(invite.organizerEmail), not to the sender \(CalendarInvite.displaySafe(sender, limit: 254))",
                  systemImage: "exclamationmark.triangle")
                .font(PMFont.caption(fontScale))
                .foregroundStyle(.orange)
                .labelStyle(.titleAndIcon)
                .textSelection(.enabled)
        }
    }

    /// Google Calendar's own answer when the card answers there (given in
    /// the side panel or on the web too), else the one this card sent.
    private func shownAnswer(_ invite: CalendarInvite, key: String) -> CalendarInvite.RSVP? {
        currentCheck(invite)?.findings?.calendarAnswer(for: CalendarInviteFacts(invite))
            ?? localRSVPByKey[key]
    }

    private func rsvpKey(_ invite: CalendarInvite) -> String {
        CalendarInvite.rsvpDefaultsKey(
            accountId: message.accountId, uid: invite.uid,
            recurrenceIdLine: invite.recurrenceIdLine)
    }

    /// Hand the original .ics to Calendar.app / Quick Look / Save — RSVP
    /// alone never writes a local event.
    private var fileActions: some View {
        HStack(spacing: 4) {
            Button {
                store.openAttachment(attachment, message: message)
            } label: {
                Image(systemName: "calendar.badge.plus")
                    .font(.system(size: 13 * fontScale))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Open in Calendar")

            Button {
                store.quickLookAttachment(attachment, message: message)
            } label: {
                Image(systemName: "eye")
                    .font(.system(size: 13 * fontScale))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Quick Look")

            Button {
                store.saveAttachment(attachment, message: message)
            } label: {
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 13 * fontScale))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Save As…")
        }
    }

    private func rsvpButton(_ status: CalendarInvite.RSVP,
                            invite: CalendarInvite, superseded: Bool) -> some View {
        let key = rsvpKey(invite)
        let selected = shownAnswer(invite, key: key) == status
        // An answer and "Add to Calendar" wait for each other.
        let busy = sending != nil || addingToCalendar != nil || superseded
        let thisSending = sending?.key == key && sending?.status == status
        return Button {
            guard sending == nil, addingToCalendar == nil else { return }
            sending = PendingResponse(key: key, status: status)
            Task { await respond(status, invite: invite) }
        } label: {
            HStack(spacing: 5) {
                if thisSending {
                    ProgressView().controlSize(.mini)
                }
                Text(status.buttonTitle)
                    .font(.system(size: 12.5 * fontScale, weight: .medium))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(
                selected
                    ? tint(for: status).opacity(0.18)
                    : Color.secondary.opacity(0.12),
                in: Capsule()
            )
            .foregroundStyle(selected ? tint(for: status) : Color.primary)
            .overlay {
                Capsule()
                    .strokeBorder(
                        selected ? tint(for: status).opacity(0.45) : Color.clear,
                        lineWidth: 1)
            }
        }
        .buttonStyle(PressScaleButtonStyle(enabled: !busy))
        .disabled(busy)
        // Replaced by a later message: visibly off, not just busy.
        .opacity(superseded ? 0.45 : 1)
        .help(helpText(for: status, invite: invite))
        .accessibilityIdentifier("calendarRSVP.\(status.rawValue)")
    }

    private func statusPill(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 11 * fontScale, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.12), in: Capsule())
    }

    private func tint(for status: CalendarInvite.RSVP) -> Color {
        switch status {
        case .accepted: return .green
        case .declined: return .red
        case .tentative: return .orange
        }
    }

    /// The invitations whose Google Calendar is looked up: answerable and
    /// not replaced by a later message.
    private func checkable(_ invites: [CalendarInvite]) -> ArraySlice<CalendarInvite> {
        invites.filter { $0.isActionable && supersededReason($0) == nil }
            .prefix(Self.maxCheckedInvites)
    }

    private func supersededReason(_ invite: CalendarInvite) -> CalendarSupersession.Reason? {
        threadInvites?.reason(messageId: message.id, invite: invite)
    }

    /// Pill for an invite without buttons.
    private func statusLabel(_ invite: CalendarInvite) -> String {
        if invite.method == .request {
            return "Can't reply to this invite"
        }
        if let summary = invite.replySummary(
            senderEmail: MessageParser.emailAddress(message.fromHeader)) {
            return summary
        }
        return methodLabel(invite.method)
    }

    private func methodLabel(_ method: CalendarInvite.Method) -> String {
        switch method {
        case .publish: return "Published event"
        case .reply: return "RSVP reply"
        case .cancel: return "Cancelled"
        case .counter: return "Counter proposal"
        case .refresh: return "Refresh request"
        case .add: return "Added event"
        case .declineCounter: return "Counter proposal declined"
        case .unknown: return "Calendar event"
        case .request: return "Invitation"
        }
    }

    private func helpText(for status: CalendarInvite.RSVP,
                          invite: CalendarInvite) -> String {
        let org = invite.organizerEmail.isEmpty ? "the organizer" : invite.organizerEmail
        switch answerRoute(invite) {
        case .calendar: return "\(status.buttonTitle) in Google Calendar, which lets \(org) know"
        case .emailOnly, .notAnswerable: return "\(status.buttonTitle) and email \(org)"
        }
    }

    /// Where the buttons send the answer: the e-mail reply unless Google
    /// Calendar was checked and holds the event.
    private func answerRoute(_ invite: CalendarInvite) -> CalendarRSVPRoute {
        guard store.calendarUIEnabled,
              let findings = currentCheck(invite)?.findings else { return .emailOnly }
        return findings.route(for: CalendarInviteFacts(invite))
    }

    /// The invite's check as it stands now: findings held from before a
    /// disconnect, a removal or a refused grant are dropped.
    private func currentCheck(_ invite: CalendarInvite) -> CalendarInviteCheck? {
        calendarChecks[rsvpKey(invite)]?
            .current(CalendarIntegration.shared.status(for: message.accountId))
    }

    /// At most this many invitations of one message are checked when it
    /// opens: a message with dozens must not send dozens of requests.
    private static let maxCheckedInvites = 3

    // MARK: - Load / respond

    private func loadInvite() async {
        load = .loading
        do {
            // Shared with the conversation's supersession check, read once.
            let parsed = try await store.calendarInviteCache.invites(attachment, message: message) {
                try await store.downloadAttachment($0, message: $1)
            }
            guard !Task.isCancelled else { return }
            guard !parsed.isEmpty else {
                load = .failed("Couldn't read this calendar invite.")
                return
            }
            load = .loaded(parsed)
            let map = await store.storedRSVPs(for: parsed, accountId: message.accountId)
            guard !Task.isCancelled else { return }
            localRSVPByKey = map
            // After the card is on screen: the calendar line fills in on
            // its own, nothing waits for it.
            if store.calendarUIEnabled {
                for invite in checkable(parsed) {
                    guard !Task.isCancelled else { return }
                    await checkCalendar(invite)
                }
            }
        } catch CalendarInviteReadError.noInlineInvite {
            // The invite belonged to an attached message: no card at all.
            load = .hidden
        } catch {
            guard !Task.isCancelled else { return }
            load = .failed(error.localizedDescription)
        }
    }

    private func respond(_ status: CalendarInvite.RSVP,
                         invite: CalendarInvite) async {
        let key = rsvpKey(invite)
        defer { sending = nil }
        defer { if addingToCalendar == key { addingToCalendar = nil } }
        // Once the e-mail went the answer is done; a following import shows
        // as "adding to the calendar", not as a stuck answer.
        let outcome = await store.answerInvite(invite, status: status, message: message,
                                               check: calendarChecks[key]) {
            sending = nil
            addingToCalendar = key
        }
        // Google no longer has the event: look again, so the line and the
        // next answer follow what is really there.
        if outcome?.eventGone == true { await checkCalendar(invite) }
        // Imported after the e-mail reply: the card shows it is on the
        // calendar, and "Add to Calendar" goes.
        if let updated = outcome?.findings { calendarChecks[key] = .ready(updated) }
        // Re-read stored state — only updates on success.
        if let stored = await store.storedRSVPs(
            for: [invite], accountId: message.accountId)[key] {
            withAnimation(PMMotion.feedback) { localRSVPByKey[key] = stored }
        }
    }

    // MARK: - Google Calendar (step 4A)

    /// `keepingFindings`: findings already held stay on screen (and route
    /// the buttons) until the new ones come.
    private func checkCalendar(_ invite: CalendarInvite, keepingFindings: Bool = false) async {
        let key = rsvpKey(invite)
        if !(keepingFindings && calendarChecks[key]?.findings != nil) { calendarChecks[key] = .checking }
        let check = await CalendarIntegration.shared.check(
            CalendarInviteFacts(invite), occurrence: invite.recurrenceIdLine,
            messageId: message.id, accountId: message.accountId)
        guard !Task.isCancelled else { return }
        calendarChecks[key] = check
    }

    private func addToCalendar(_ invite: CalendarInvite, findings: CalendarInviteFindings) async {
        let key = rsvpKey(invite)
        guard addingToCalendar == nil, sending == nil else { return }
        addingToCalendar = key
        defer { addingToCalendar = nil }
        if let updated = await store.addInviteToCalendar(invite, message: message, findings: findings) {
            calendarChecks[key] = .ready(updated)
        }
    }

    private func connectCalendar(_ invite: CalendarInvite) async {
        await store.connectCalendar(accountId: message.accountId)
        if case .connected = CalendarIntegration.shared.status(for: message.accountId) {
            await checkCalendar(invite)
        }
    }

    /// Availability and where the event is, under the invite's details.
    /// Never blocks the card: a small inline state while checking.
    @ViewBuilder
    private func calendarRow(_ invite: CalendarInvite) -> some View {
        let key = rsvpKey(invite)
        let connecting = CalendarIntegration.shared.connecting.contains(message.accountId)
        // Not checked (beyond the first invitations of the message): nothing.
        switch currentCheck(invite) ?? .off {
        case .off:
            EmptyView()
        case .checking:
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                calendarCaption("Checking your Google Calendar…")
            }
        case .notConnected:
            HStack(spacing: 6) {
                // A Google invitation answered by e-mail can reach the
                // organizer twice (Google's own notice too): connecting
                // Calendar answers it there, once.
                calendarCaption(invite.isFromGoogleCalendar
                    ? (store.accounts.count > 1
                        ? "Connect Google Calendar for \(message.accountId) to answer there, so the organizer gets a single notice."
                        : "Connect Google Calendar to answer there, so the organizer gets a single notice.")
                    : "Google Calendar isn't connected for \(message.accountId).")
                calendarLinkButton(connecting ? "Connecting…" : "Connect…") {
                    await connectCalendar(invite)
                }
                .disabled(connecting)
            }
        case .needsConsent:
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(PMFont.caption(fontScale))
                    .foregroundStyle(.orange)
                calendarCaption("Google Calendar needs your permission again.")
                calendarLinkButton(connecting ? "Connecting…" : "Reconnect…") {
                    await connectCalendar(invite)
                }
                .disabled(connecting)
            }
        case .offline:
            HStack(spacing: 6) {
                calendarCaption("Offline — your calendar can't be checked. Answers go by e-mail.")
                calendarLinkButton("Retry") { await checkCalendar(invite) }
            }
        case .failed(let text):
            HStack(spacing: 6) {
                calendarCaption("\(text) — answers go by e-mail.")
                calendarLinkButton("Retry") { await checkCalendar(invite) }
            }
        case .ready(let findings):
            VStack(alignment: .leading, spacing: 3) {
                if findings.availabilitySkipped {
                    calendarCaption("Availability not checked: the invitation lasts more than 31 days.")
                } else {
                    availabilityLine(findings.availability)
                }
                if findings.event == nil {
                    HStack(spacing: 6) {
                        calendarCaption("Not in your Google Calendar.")
                        if findings.canAddToCalendar(
                            CalendarInviteFacts(invite),
                            organizerIsSender: invite.organizerIsSender(
                                senderEmail: MessageParser.emailAddress(message.fromHeader))) {
                            if addingToCalendar == key {
                                ProgressView().controlSize(.mini)
                            } else {
                                calendarLinkButton("Add to Calendar") {
                                    await addToCalendar(invite, findings: findings)
                                }
                                .disabled(addingToCalendar != nil || sending != nil)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func availabilityLine(_ result: CalendarAvailabilityResult?) -> some View {
        if let result {
            if result.isFree && result.isIncomplete {
                // Possibly none could be read: say so rather than "free".
                Label("No conflicts found, but some calendars couldn't be checked",
                      systemImage: "questionmark.circle")
                    .font(PMFont.caption(fontScale))
                    .foregroundStyle(.secondary)
                    .labelStyle(.titleAndIcon)
            } else if result.isFree {
                Label("You're free", systemImage: "checkmark.circle")
                    .font(PMFont.caption(fontScale))
                    .foregroundStyle(.green)
                    .labelStyle(.titleAndIcon)
            } else {
                Label(conflictText(result), systemImage: "exclamationmark.circle")
                    .font(PMFont.caption(fontScale))
                    .foregroundStyle(.orange)
                    .labelStyle(.titleAndIcon)
                    .lineLimit(2)
                    .textSelection(.enabled)
            }
        }
    }

    /// "Conflicts with Standup (10:00–10:30)"; all-day events are named
    /// softly. Titles come from the user's calendars (any visible one,
    /// DEC-048), are made display-safe and stay on screen, never in a log.
    private func conflictText(_ result: CalendarAvailabilityResult) -> String {
        func name(_ busy: CalendarBusy) -> String {
            switch busy.source {
            case .event(_, _, let summary):
                let safe = CalendarInvite.displaySafe(summary ?? "", limit: 80)
                return safe.isEmpty ? "Busy" : safe
            case .freeBusy:
                return "Busy"
            }
        }
        func time(_ busy: CalendarBusy) -> String {
            let start = busy.span.start.formatted(date: .omitted, time: .shortened)
            let end = busy.span.end.formatted(date: .omitted, time: .shortened)
            return "\(start)–\(end)"
        }
        var parts: [String] = []
        let timed = result.conflicts.prefix(3).map { "\(name($0)) (\(time($0)))" }
        if !timed.isEmpty {
            var text = "Conflicts with " + timed.joined(separator: ", ")
            if result.conflicts.count > 3 { text += " and \(result.conflicts.count - 3) more" }
            parts.append(text)
        }
        if let allDay = result.allDayConflicts.first {
            parts.append("Same day as \(name(allDay)) (all day)")
        }
        return parts.joined(separator: " · ")
    }

    private func calendarCaption(_ text: String) -> some View {
        Text(text)
            .font(PMFont.caption(fontScale))
            .foregroundStyle(.secondary)
            .lineLimit(2)
    }

    private func calendarLinkButton(_ title: String,
                                    action: @escaping () async -> Void) -> some View {
        Button(title) { Task { await action() } }
            .buttonStyle(.link)
            .font(PMFont.caption(fontScale))
    }
}
