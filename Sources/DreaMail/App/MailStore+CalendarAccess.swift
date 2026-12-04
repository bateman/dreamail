import AppKit

/// The Google Calendar actions the UI triggers (step 4A, behind
/// `CalendarFeatures`). Each one goes through `CalendarIntegration`, the
/// Calendar folder's only door; here they get the app's notices and errors.
/// Nothing is logged: calendar names, times and addresses stay on screen.
extension MailStore {
    /// Whether any Calendar UI is shown: the build switch on, and a real
    /// account (the demo inbox has no Google account behind it).
    var calendarUIEnabled: Bool {
        CalendarFeatures.isEnabled && !demoMode
    }

    /// The side panel's integration. The demo's calendars come from its
    /// own, over a fake transport and an in-memory database: never the
    /// network. The panel itself is reached only behind the build switch
    /// (ContentView's column).
    var calendarPanelIntegration: CalendarIntegration {
        demoMode ? CalendarPanelDemo.integration : .shared
    }

    /// The mailbox's key monitor lets through Escape while a popover of the
    /// panel is up, or the focus is in the panel's event editor (it closes the popover; the mailbox's Escape ladder would
    /// hide the reading pane behind it and rebuild the panel), and Return
    /// and Space while an event is selected (`CalendarPanelKeys`), outside
    /// text.
    func calendarPanelOwnsKey(_ event: NSEvent) -> Bool {
        guard CalendarFeatures.isEnabled else { return false }
        let calendar = calendarPanelIntegration
        if event.keyCode == 53 {
            let window = event.window.map { String(describing: type(of: $0)) } ?? "nil"
            CalendarEscTrace.log("mailbox monitor: popoverOpen \(calendar.panelPopoverOpen) "
                + "editorFrame \(String(describing: calendar.panelEditorFrame)) window \(window)")
        }
        if event.keyCode == 53, calendar.panelPopoverOpen { return true }
        // Esc in a popover's own window (the editor's "?" among them) is
        // the popover's, whatever the flag says.
        if event.keyCode == 53, calendar.panelEditorFrame != nil, let window = event.window,
           String(describing: type(of: window)).contains("Popover") { return true }
        if event.keyCode == 53, let frame = calendar.panelEditorFrame,
           let view = event.window?.firstResponder as? NSView, let content = event.window?.contentView {
            let focus = view.convert(view.bounds, to: nil)
            if CalendarPanelKeys.isInside(CGPoint(x: focus.midX, y: focus.midY),
                                          contentHeight: content.bounds.height, panel: frame) { return true }
        }
        return calendar.panelOwnsKeys
            && CalendarPanelKeys.opens(keyCode: event.keyCode, modifiers: event.modifierFlags)
            && !TextFocus.isEditing(event.window?.firstResponder)
    }

    /// "Create event" in a message's More menu (§11): the prefill goes to
    /// the panel, which opens (if closed) on its full editor. Nothing is
    /// sent to Google before the user saves there.
    func createCalendarEvent(from message: Message, readingEncrypted: Bool) {
        guard CalendarFeatures.isEnabled else { return }
        let integration = calendarPanelIntegration
        guard integration.canCreateEvent(accountId: message.accountId) else { return }
        integration.panelCreateRequest = CalendarMessageEvent.request(
            subject: message.subject, bodyText: message.bodyText, from: message.fromHeader,
            to: message.toHeader, cc: message.ccHeader, accountId: message.accountId,
            ownAddresses: ownEmailAddresses, pgpMIME: message.isPGPMIME == true,
            readingEncrypted: readingEncrypted || message.isEncrypted == true, now: Date())
        UserDefaults.standard.set(true, forKey: CalendarPanelLayout.shownKey)
    }

    /// The panel closed, or the app quits: a delete waiting out its
    /// "Event deleted · Undo" notice goes now, as Gmail's.
    @discardableResult
    func sendCalendarUndo() -> Task<CalendarPanelWriteResult, Never>? {
        guard CalendarFeatures.isEnabled else { return nil }
        return calendarPanelIntegration.panelSendUndo(
            offline: isOffline, window: CalendarPanelStore.window(around: Date(), calendar: .current),
            zone: .current)
    }

    /// The separate Calendar consent for one account (Settings → Accounts,
    /// or the invitation card's Connect / Reconnect).
    func connectCalendar(accountId: String) async {
        guard calendarUIEnabled else { return }
        do {
            if try await CalendarIntegration.shared.connect(accountId: accountId) {
                showNotice("Google Calendar connected for \(accountId)")
            }
        } catch {
            lastError = Self.calendarErrorMessage(error)
        }
    }

    func disconnectCalendar(accountId: String) async {
        guard calendarUIEnabled else { return }
        do {
            try await CalendarIntegration.shared.disconnect(accountId: accountId)
            showNotice("Google Calendar disconnected for \(accountId)")
        } catch {
            lastError = Self.calendarErrorMessage(error)
        }
    }

    /// Account removal: the integration's memory of the account goes with
    /// it (DEC-019). The rows and the Keychain token go with the purge.
    func forgetCalendar(accountId: String) {
        guard CalendarFeatures.isEnabled else { return }
        Task { await CalendarIntegration.shared.forget(accountId: accountId) }
    }

    /// Accept / Decline / Maybe on an invitation card, through one channel
    /// only (`CalendarRSVPRoute`), as Gmail on the web: on the Google
    /// calendar that holds this very event, where Google notifies the
    /// organizer, or else by the e-mail reply (#51's path). A failed
    /// calendar write falls back to the e-mail and is reported. An
    /// invitation not on the calendar is then imported there with the
    /// answer, as Gmail does on Yes and Maybe. Returns
    /// what happened, nil when Calendar took no part.
    @discardableResult
    /// `onReplied` runs once the e-mail reply went, before any import.
    func answerInvite(_ invite: CalendarInvite, status: CalendarInvite.RSVP,
                      message: Message, check: CalendarInviteCheck?,
                      onReplied: () -> Void = {}) async -> CalendarAnswerResult? {
        guard calendarUIEnabled, invite.isActionable,
              let response = CalendarResponse(rawValue: status.rawValue.lowercased()) else {
            await rsvpToInvite(invite, status: status, message: message)
            return nil
        }
        let sender = MessageParser.emailAddress(message.fromHeader)
        let result = await CalendarIntegration.shared.answer(
            response, facts: CalendarInviteFacts(invite), occurrence: invite.recurrenceIdLine,
            findings: check?.findings, accountId: message.accountId,
            organizerIsSender: invite.organizerIsSender(senderEmail: sender),
            messageId: message.id) {
                let sent = await rsvpToInvite(invite, status: status, message: message)
                if sent { onReplied() }
                return sent
            }
        let feedback = CalendarAnswerFeedback(result, status: status, organizer: invite.organizerEmail)
        if feedback.recordAnswer { await recordRSVP(status, invite: invite, message: message) }
        if let notice = feedback.notice { showNotice(notice) }
        if let error = feedback.error { lastError = error }
        return result
    }

    /// "Add to calendar" on the invitation card. Returns the new findings,
    /// or nil when it failed (the error is shown).
    func addInviteToCalendar(_ invite: CalendarInvite, message: Message,
                             findings: CalendarInviteFindings) async -> CalendarInviteFindings? {
        guard calendarUIEnabled else { return nil }
        let sender = MessageParser.emailAddress(message.fromHeader)
        // An answer already given goes on the event, not "no answer yet".
        let key = CalendarInvite.rsvpDefaultsKey(accountId: message.accountId, uid: invite.uid,
                                                 recurrenceIdLine: invite.recurrenceIdLine)
        let given = await storedRSVPs(for: [invite], accountId: message.accountId)[key]
        do {
            // The guest is the account's Google address, whatever address
            // received the invitation (`CalendarInvitePlan.importBody`).
            let updated = try await CalendarIntegration.shared.addToCalendar(
                CalendarInviteFacts(invite), occurrence: invite.recurrenceIdLine,
                findings: findings, organizerIsSender: invite.organizerIsSender(senderEmail: sender),
                response: given.flatMap { CalendarResponse(rawValue: $0.rawValue.lowercased()) },
                messageId: message.id, accountId: message.accountId)
            // Added, or found already there by the fresh lookup.
            showNotice("The event is in Google Calendar")
            return updated
        } catch {
            lastError = Self.calendarErrorMessage(error)
            return nil
        }
    }

    /// An error as the banner shows it: never a server body.
    static func calendarErrorMessage(_ error: Error) -> String {
        if let oauth = error as? OAuthError {
            switch oauth {
            case .tokenExchangeFailed, .authorizationDenied:
                return "Google did not complete the Calendar sign-in. Try again."
            default:
                return oauth.localizedDescription
            }
        }
        return CalendarIntegration.message(for: error)
    }
}
