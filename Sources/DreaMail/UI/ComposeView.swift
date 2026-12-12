import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Gmail-style compose: a docked card with recipient chips,
/// borderless fields, minimal footer.
struct ComposeView: View {
    @Environment(MailStore.self) var store
    @Environment(\.openSettings) private var openSettings

    let request: MailStore.ComposeRequest

    /// The message being replied to (nil for new mail and forwards' threading).
    private var replyTo: Message? { request.forward ? nil : request.replyTo }
    /// The original message, whatever the mode.
    private var original: Message? { request.replyTo }
    /// The Gmail draft being edited, if any.
    private var editingDraft: Message? { request.editDraft }

    /// Selected From identity email (primary or send-as). The API mailbox is
    /// derived from this identity — never switch GmailClient independently.
    @State private var fromEmail: String = ""
    /// OAuth mailbox that owns `fromEmail` (and any reply threadId).
    @State private var fromAccountId: String = ""
    /// True once the user picks From in the menu. A late send-as load may
    /// then not move a reply to the alias the message reached.
    @State private var fromPickedByUser = false
    @State private var toTokens: [String] = []
    @State private var toDraft = ""
    @State private var ccTokens: [String] = []
    @State private var ccDraft = ""
    @State private var showCc = false
    @State private var bccTokens: [String] = []
    @State private var bccDraft = ""
    @State private var showBcc = false
    /// Gmail ⌘⇧C / ⌘⇧B / ⌘⇧F: bumped to move focus into Cc, Bcc or From.
    @State private var ccFocusRequest = 0
    @State private var bccFocusRequest = 0
    @State private var fromOpenRequest = 0
    @State private var subject: String = ""
    @State private var body_: String = ""
    /// The quoted original (reply quote or forward block), kept out of the
    /// editor behind a Gmail-style "…" button so the cursor starts at the top
    /// and the quote can't be edited by accident. Emptied on expand.
    @State private var quotedTail: String = ""
    /// The signature block DreaMail put in the body (`ComposeSignatureState`).
    @State private var signatureState = ComposeSignatureState()
    /// From moved to another account over a signature DreaMail cannot swap.
    @State private var signatureConflict: SignatureConflict?
    /// Where the signature menu pops up.
    @State private var signatureMenuAnchor = SignatureMenuAnchor()
    @State private var scheduleMenuAnchor = SignatureMenuAnchor()
    /// Compose "⋮" options (Gmail's): kept for the next messages.
    @AppStorage(MailStore.composePlainTextKey) private var plainTextMode = false
    @AppStorage(MailStore.composeDefaultFullScreenKey) private var defaultFullScreen = false
    @AppStorage(MailStore.sendAndArchiveKey) private var showSendAndArchive = false
    /// Plain text mode asked while the body has formatting: Gmail's warning.
    @State private var confirmPlainText = false
    /// "⋮" → Label: Gmail label ids put on the message once sent.
    @State private var sendLabelIds: [String] = []
    /// "⋮" → Help me schedule (DEC-188): the card in the body, kept out
    /// of the editor's text and added to what is saved and sent.
    @State private var meeting: MeetingProposal?
    /// The proposal the "Meeting with …" window opens on.
    @State private var meetingWindowProposal: MeetingProposal?
    /// The card was clicked: its toolbar is up.
    @State private var meetingToolbar = false
    /// While the card is selected (its toolbar up), Delete removes it, as
    /// Gmail's block; the editor gives up the focus so the key reaches it.
    @State private var meetingKeyMonitor: Any?
    @Environment(\.undoManager) private var undoManager
    /// Send + archive was clicked: the conversation is archived once queued.
    @State private var archivesOnSend = false
    @State private var attachmentURLs: [URL] = []
    /// Attachments carried back from an undone send, or pulled off the
    /// original message on a forward (data already loaded).
    @State private var restoredAttachments: [MIMEBuilder.Attachment] = []
    /// Filenames prefilled by a forward — not user-authored content.
    @State private var prefilledAttachmentNames: [String] = []
    /// Original attachments still downloading (forwards) — send waits.
    @State private var loadingAttachments = false
    /// Slash trigger: highlighted row in the `/` picker (by stable list id),
    /// and whether the user Esc-dismissed the current token (cleared when the
    /// token goes away).
    @State private var slashSelectionId: String?
    @State private var slashDismissed = false
    /// UTF-16 caret in the body editor — drives caret-aware `/` detection.
    @State private var bodyCaretUTF16 = 0
    /// UTF-16 body selection, mirrored from the live NSTextView so inline AI
    /// edits can be enabled only when there is text to replace.
    @State private var bodySelection = NSRange(location: 0, length: 0)
    /// Laid-out body text height from the editor; nil until first layout.
    @State private var bodyTextHeight: CGFloat?
    /// Local keyDown monitor that steals ↑/↓/Return/Tab/Esc while the `/`
    /// picker is up — the NSTextView behind TextEditor consumes those keys
    /// before SwiftUI's onKeyPress ever sees them.
    @State private var slashKeyMonitor: Any?
    /// Insert files using Drive (DEC-210): the picker, an action waiting
    /// for the Drive permission, the share dialog at Send and the send it
    /// holds back.
    @State private var drivePicker = false
    @State private var drivePending: ComposeDriveAction?
    @State private var driveShare: DriveSharePrompt?
    @State private var driveHeldFinish: ComposeSignedFinish?
    @State private var driveChecked = false
    @State private var driveChecking = false
    /// "Share & send" or "Send" was chosen: the send goes once the dialog is gone.
    @State private var driveShareApproved = false
    /// The body and recipients the check ran on: changed since, it runs again.
    @State private var driveSnapshot = ""
    /// Drive uploads and downloads under way: Send waits for them.
    @State private var driveBusy = 0
    private enum Accessory { case files, snippets, link, schedule, meeting }
    @State private var accessory: Accessory?

    private func presenting(_ item: Accessory) -> Binding<Bool> {
        Binding(get: { accessory == item }, set: { visible in
            if visible { accessory = item }
            else if accessory == item { accessory = nil }
        })
    }

    @State private var showingDiscardConfirmation = false
    /// ⌘K link sheet — UTF-16 offsets into `body_` captured when the sheet opens.
    @State private var linkSelLocation = 0
    @State private var linkSelLength = 0
    @State private var linkInitialText = ""
    @State private var linkInitialURL = ""
    @State private var linkIsEditing = false
    /// Help me write (A2): the request in flight, the prompt bar and the
    /// versions its Undo and Redo step through.
    @State private var aiProposal: ComposeAIProposal?
    private var drafting: Bool { aiProposal != nil }
    @State private var helpMeWriteShown = false
    @State private var helpMeWritePrompt = ""
    @FocusState private var helpMeWriteFocused: Bool
    @State private var helpMeWriteHistory = HelpMeWrite.History()
    /// The stop notice (length cut, refusal) of the request in flight.
    @State private var aiStopNotice: String?
    /// The account's earlier messages to the chips, keyed by From and chips.
    @State private var pastMessagesCache: (key: String, texts: [String])?
    @State private var aiTask: Task<Void, Never>?
    @State private var aiGeneration = 0
    @State private var error: String?
    /// OpenPGP "Sign" (DEC-097, behind `DREAMAIL_PGP`): off until the user
    /// turns it on, on again for a signed message brought back by undo.
    @State private var signOn = false
    /// The key the From address signs with; nil when it has none.
    @State private var signKey: PGPKeyReference?
    /// The send or schedule waiting for the signing passphrase.
    @State private var signPrompt: ComposeSignedFinish?
    /// A signed schedule whose passphrase sheet opens once the date sheet
    /// has gone.
    @State private var pendingSignPrompt: ComposeSignedFinish?
    /// The send or schedule waiting for Google's permission to send OpenPGP
    /// mail over SMTP for this account (DEC-104); the pending one opens once
    /// the date sheet has gone.
    @State private var sendPermissionPrompt: ComposeSignedFinish?
    @State private var pendingSendPermissionPrompt: ComposeSignedFinish?
    @State private var signPassphrase = ""
    @State private var signPassphraseWrong = false
    /// Signing or encrypting in flight: the card is locked and nothing is
    /// queued yet. Not a finish: autosave keeps the draft, so a failed
    /// signing loses nothing (`beginFinish` comes only after the signature).
    @State private var isSigning = false
    /// OpenPGP "Encrypt" (DEC-097, behind `DREAMAIL_PGP`): off until the
    /// user turns it on; on again for an encrypted message brought back.
    /// While on, the message goes out encrypted or not at all.
    @State private var encryptOn = false
    /// Who can read the message if encrypted now, with the check it was
    /// worked out for (`encryptionCheckID` at that time).
    @State private var encryptReadiness: (checkID: String, readiness: PGPEncryptionReadiness)?
    @State private var showingEncryptionPopover = false
    /// A reply to or forward of an OpenPGP-encrypted message (DEC-097,
    /// analysis 5.1): it starts with Encrypt on, its quote and forwarded
    /// files are the decrypted ones, and Encrypt goes off only once the
    /// user confirms, which removes them first.
    @State private var encryptedOriginal = false
    /// The quote decrypted from such a message, exactly as put in, until
    /// turning Encrypt off removes it; kept with an encrypted draft (v76)
    /// and an undone send, so it is known again when they come back.
    @State private var decryptedQuote: String?
    @State private var confirmingEncryptOff = false
    /// "Turn off encryption" in the padlock popover: asked once it closes.
    @State private var encryptOffAfterPopover = false
    /// Sign follows the Encrypt a reply inherited, once the key is known.
    @State private var signFollowsInheritedEncrypt = false
    /// The user turned Sign or Encrypt on or off in this window: the From
    /// account's default no longer applies, From change included (DEC-106).
    @State private var pgpToggledByHand = false
    /// The latest key lookup for the From address has ended and the
    /// default was applied (or did not apply). False from open and again
    /// at every From change until the lookup ends: meanwhile suggested
    /// replies wait, and an account set to Sign and encrypt lets nothing
    /// leave the Mac (`holdsPlaintextForPGPDefault`).
    @State private var pgpLookupSettled = false
    /// The decrypted quote is still being worked out: Send waits.
    @State private var decryptingQuote = false
    /// Suggested replies for an empty reply body (chips above the quote pill).
    private enum ReplySuggestions: Equatable {
        case idle, loading([String]), ready([String]), failed(String), dismissed

        var replies: [String] {
            switch self {
            case .loading(let replies), .ready(let replies): return replies
            default: return []
            }
        }
        var loading: Bool { if case .loading = self { return true }; return false }
        var error: String? { if case .failed(let error) = self { return error }; return nil }
    }
    @State private var suggestions: ReplySuggestions = .idle
    @State private var suggestionsTask: Task<Void, Never>?
    @State private var suggestionsGeneration = 0
    /// Captured when a generation starts — resolving per render would re-read
    /// and re-decode the provider list from UserDefaults on every keystroke.
    @State private var suggestionsModelName: String?
    @AppStorage(MailStore.suggestRepliesKey) private var suggestRepliesEnabled = true
    @AppStorage(InlineSuggestions.settingKey) private var writingSuggestions = false
    @State private var inlineRepliedCache: Message?
    /// Body focus is a plain Bool (not FocusState) because the body is an
    /// AppKit NSTextView — FocusState doesn't attach to NSViewRepresentable.
    @State private var bodyFocused = false
    /// Bridge so the format toolbar mutates the live text view + selection.
    @State private var formatTarget = ComposeBodyFormatTarget()
    /// Comma-separated raw values of footer / format buttons the user hid
    /// (Settings → Appearance → Compose toolbar). Empty = show all.
    @AppStorage(ComposeToolbarVisibility.storageKey) private var composeToolbarHidden = ""
    @AppStorage(ComposeToolbarVisibility.orderKey) private var composeToolbarOrder = ""
    @AppStorage("fontScale") private var fontScale = 1.0

    @State private var initialBody = ""
    @State private var initialSubject = ""
    @State private var initialRecipients: [String] = []
    private var isMinimized: Bool { store.composeMinimized }
    /// Claimed synchronously before an exit can suspend. Nil while editing.
    @State private var finish: ComposeFinish?
    private var didFinish: Bool { finish != nil }
    /// Live draft Gmail message to replace on the next save (starts as
    /// `editDraft` / undo restore, then tracks each successful autosave).
    /// Thread this into Send, Discard, and replace — never only into autosave.
    @State private var replacingDraft: Message?
    /// Draft-save status in the footer after typing.
    @State private var draftStatus: DraftSaveStatus = .idle
    /// Outbox row this compose owns (saved while offline). Autosave updates
    /// it in place; the first save that reaches Gmail deletes it.
    @State private var localDraft: LocalDraft?
    /// Encrypted draft this compose owns, on this Mac only (DEC-097).
    /// Autosave updates it in place while Encrypt is on; a send, schedule
    /// or discard deletes it, and so does a save to Gmail once Encrypt is
    /// turned off.
    @State private var encryptedDraft: EncryptedDraft?
    /// The Gmail draft this compose started from was deleted when the
    /// message was saved on this Mac (Encrypt on): nothing refers to it.
    @State private var serverDraftGone = false
    /// Cached warmness of the reply target (Hey vs Hi vs Hello). Computed once
    /// in `prefill` — not on every body keystroke (stripping HTML is not free).
    @State private var greetingTone: GreetingAutocomplete.Tone = .neutral
    @State private var greetingLanguage: GreetingAutocomplete.Language = .english
    @AppStorage(GreetingAutocomplete.settingKey) private var greetingSuggestions = true
    /// Debounced "save soon" timer (typing).
    @State private var autosaveTask: Task<Void, Never>?
    /// Serialized persist chain (latest-wins after in-flight completes).
    @State private var persistTask: Task<Void, Never>?
    /// Snapshot of fields last successfully saved — skip no-op autosaves.
    @State private var lastSavedFingerprint = ""
    /// True after a silent autosave succeeded this session (close should sync).
    @State private var didSilentSave = false

    private enum DraftSaveStatus: Equatable {
        case idle
        case saving
        case saved
        case failed
        /// Kept locally (no network); uploads when back online.
        case savedOffline
        /// Encrypt on: saved on this Mac only, never to Gmail.
        case savedOnThisMac
    }

    private var isInline: Bool { request.presentation == .inline }
    private var isSplit: Bool { request.presentation == .split }

    /// Draft id chain for replace / send / discard (autosave may have moved it).
    private var liveDraft: Message? { replacingDraft ?? (serverDraftGone ? nil : editingDraft) }

    /// The last save is where this content belongs now: on this Mac only
    /// with Encrypt on, with Sign as it is now and no Gmail draft or Outbox
    /// copy left to retire; on Gmail or in the Outbox with it off.
    private var lastSaveMatchesEncryption: Bool {
        encryptsOutgoing
            ? (encryptedDraft?.signed == signsOutgoing && liveDraft == nil && localDraft == nil)
            : encryptedDraft == nil
    }

    /// The status for content that is already saved where it belongs.
    private var savedStatus: DraftSaveStatus {
        encryptsOutgoing ? .savedOnThisMac : (localDraft != nil ? .savedOffline : .saved)
    }

    /// Claim the finish path immediately (before any await) so Send / Esc /
    /// Discard / Schedule can't re-enter and double-queue. Returns false if
    /// another finish is already in flight.
    ///
    /// Also yields the keyboard: resign text focus and mark
    /// `store.composeFinishing` so mailbox keys (`e`, `g i`, …) work while a
    /// discard/save path still awaits persist — Send itself unmounts without
    /// that wait.
    @discardableResult
    private func beginFinish(_ kind: ComposeFinish) -> Bool {
        guard !didFinish, store.composeRequest?.id == request.id else { return false }
        finish = kind
        stopAIProposal()
        autosaveTask?.cancel()
        autosaveTask = nil
        bodyFocused = false
        accessory = nil
        store.composeMode = .finishing
        store.slashPickerVisible = false
        NSApp.keyWindow?.makeFirstResponder(nil)
        return true
    }

    /// Undo `beginFinish` when the action can't complete (e.g. empty To:).
    private func abortFinish() {
        finish = nil
        // Only clear the flag if this card is still the mounted request —
        // a newer compose opened during finish already reset it.
        guard store.composeRequest?.id == request.id else { return }
        store.composeMode = .expanded
        // Send cancels autosave before packaging; re-arm so unsaved content
        // still lands in Drafts if the user keeps editing after abort.
        if hasContent { scheduleAutosave() }
        // beginFinish resigned focus so mailbox keys would work; put the
        // caret back so the re-enabled card is usable without a click.
        focusBody()
    }

    /// Dismiss this card only if it is still the store's active request.
    /// Finish tasks await persist and can outlive a user who opened a new
    /// compose via `g i` + reply (or `c`) during the finish window — a bare
    /// clear would yank the new card mid-typing.
    private func close() {
        autosaveTask?.cancel()
        autosaveTask = nil
        // Saved, sent, scheduled or discarded: the recovery copy is done.
        store.deleteDraftRecoveryCopy(request.id)
        guard store.composeRequest?.id == request.id else { return }
        // clearComposeRequest (not a bare nil) flushes a queued mailto: from
        // an external link that waited on this expanded draft; also clears
        // composeFinishing.
        store.clearComposeRequest()
    }

    /// Title shown in the header and minimized strip.
    private var headerTitle: String {
        if liveDraft != nil || encryptedDraft != nil {
            return "Draft: \(subject.isEmpty ? "(no subject)" : subject)"
        }
        return subject.isEmpty ? "New Message" : subject
    }

    /// Collapse or restore the compose card. Resigns text focus when
    /// minimizing so mailbox shortcuts (j/k, archive, …) work again.
    private func setMinimized(_ value: Bool) {
        guard !didFinish, store.composeRequest?.id == request.id, isMinimized != value else { return }
        store.composeMode = value ? .minimized : .expanded
    }

    /// The complete message body: what's in the editor plus the collapsed
    /// quote, joined exactly the way the old inline prefill did ("\n\n" +
    /// quote) so the send path still recognizes an untouched forward block.
    private var fullBody: String {
        quotedTail.isEmpty ? body_ : body_ + "\n\n" + quotedTail
    }

    /// What is saved and sent: `fullBody`, plus the text of a rendered
    /// signature at the end of the authored head (text/plain carries it;
    /// the HTML part swaps it for the signature's HTML by `outgoingSignatureStyle`).
    private var outgoingBody: String {
        let body = shownRichSignature.map { ComposeSignature.assembled(body: fullBody, signature: $0) } ?? fullBody
        return MeetingProposal.inserting(meeting, into: body)
    }

    /// The compose signature state as the send path takes it. A rendered
    /// signature deleted meanwhile in Settings goes out as nothing.
    private var outgoingSignatureStyle: ComposeSignatureStyle {
        if signatureState.richSignatureId != nil, shownRichSignature == nil { return .plain }
        return signatureState.style
    }

    /// While the quote is collapsed, size the body editor to the authored
    /// text so a normal reply (greeting + a few lines + sign-off) fits
    /// without internal scroll — the "…" pill stays just under the text
    /// instead of floating in empty chrome. Math lives in
    /// `ComposeBodyLayout` (unit-tested): modest empty floor, content+slack
    /// when typing, slash band for the `/` picker.
    private var bodyEditorMaxHeight: CGFloat {
        ComposeBodyLayout.editorHeights(
            body: body_,
            hasCollapsedQuote: !quotedTail.isEmpty,
            slashActive: slashActive,
            // Compact cards cap long replies so their footer stays visible.
            // Split compose already fills the window: use that available
            // height before introducing an internal editor scrollbar.
            collapsedQuoteCap: isSplit ? .infinity
                                       : ComposeBodyLayout.collapsedCap,
            measuredTextHeight: bodyTextHeight).max
    }

    /// Body editor minimum — mirrors `bodyEditorMaxHeight` so short replies
    /// hug content (no 180pt void under two lines) while empty replies keep
    /// a usable writing surface.
    private var bodyEditorMinHeight: CGFloat {
        ComposeBodyLayout.editorHeights(
            body: body_,
            hasCollapsedQuote: !quotedTail.isEmpty,
            slashActive: slashActive,
            collapsedQuoteCap: isSplit ? .infinity
                                       : ComposeBodyLayout.collapsedCap,
            measuredTextHeight: bodyTextHeight).min
    }

    /// Focuses the body editor. Setting the FocusState synchronously in
    /// onAppear fires before the TextEditor is ready and gets dropped —
    /// same trick as AddressField's autoFocus, delayed a beat.
    ///
    /// Never re-arm focus after `beginFinish` — a delayed re-steal on an
    /// still-editable body would make `TextFocus.isEditing` swallow mailbox
    /// keys (post-Send archive) until the card unmounts.
    private func focusBody() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            guard !didFinish, store.composeRequest?.id == request.id, !isMinimized else { return }
            bodyFocused = true
        }
    }

    /// Inlines the collapsed quote into the editor, making it editable.
    private func expandQuote() {
        guard !quotedTail.isEmpty else { return }
        // An untouched head (empty, or just the automatic signature) stays
        // untouched once the quote is inline.
        let expanded = fullBody
        // The quote is still prefill, not authored content.
        let baseline = ComposePrefillBaseline.afterExpand(
            head: body_, initial: initialBody, quotedTail: quotedTail, expanded: expanded)
        // Caret stays where it was in the head (still a valid offset).
        setBody(expanded, caretUTF16: bodyCaretUTF16)
        initialBody = baseline
        quotedTail = ""
    }

    /// Where an inlined quoted original starts in the editor, if any.
    private var quoteStartInBody: String.Index? {
        ComposeQuote.quoteStart(in: body_)
    }

    /// Splits the quoted original back out of the editor, re-collapsing it
    /// behind the "…" pill. Inverse of expandQuote; edits the user made to
    /// the quote while it was expanded travel with it.
    private func collapseQuote() {
        guard quotedTail.isEmpty, let (head, tail) = ComposeQuote.collapsed(body_) else { return }
        let bodyBefore = body_
        let initialBefore = initialBody
        quotedTail = tail
        // If the caret was inside the quote, park it at end of authored head.
        let headLen = (head as NSString).length
        setBody(head, caretUTF16: min(bodyCaretUTF16, headLen))
        // A never-edited body collapses back to pure prefill (the head:
        // empty, or the automatic signature).
        initialBody = ComposePrefillBaseline.afterCollapse(
            body: bodyBefore, initial: initialBefore, head: body_)
    }

    /// Rewrite the body and park the caret. Every programmatic `body_` write
    /// goes through here so ComposeBodyEditor's rewrite path never teleports
    /// the caret to a stale `caretUTF16` left over from a prior edit.
    private func setBody(_ newBody: String, caretUTF16: Int) {
        let maxLen = (newBody as NSString).length
        let caret = max(0, min(caretUTF16, maxLen))
        body_ = newBody
        bodyCaretUTF16 = caret
        let nextSelection = NSRange(location: caret, length: 0)
        if bodySelection != nextSelection {
            bodySelection = nextSelection
        }
    }

    /// Content the user actually authored (quoted/reply prefill doesn't count).
    private var hasContent: Bool {
        editingDraft != nil
            || toTokens + ccTokens + bccTokens != initialRecipients
            || !toDraft.trimmingCharacters(in: .whitespaces).isEmpty
            || !ccDraft.trimmingCharacters(in: .whitespaces).isEmpty
            || !bccDraft.trimmingCharacters(in: .whitespaces).isEmpty
            || subject != initialSubject
            || body_.trimmingCharacters(in: .whitespacesAndNewlines)
                != initialBody.trimmingCharacters(in: .whitespacesAndNewlines)
            || !attachmentURLs.isEmpty
            || restoredAttachments.map(\.filename) != prefilledAttachmentNames
            || meeting != nil
    }

    /// Fingerprint of fields that participate in draft persistence.
    /// Includes the API mailbox: two identities can share an email
    /// (`ron@x.com` as primary vs send-as via Gmail) and a From change
    /// must still dirty the draft.
    private var contentFingerprint: String {
        [fromAccountId, fromEmail, toTokens.joined(separator: ","), ccTokens.joined(separator: ","),
         bccTokens.joined(separator: ","), subject, outgoingBody,
         outgoingSignatureStyle.storageValue ?? "",
         attachmentURLs.map(\.lastPathComponent).joined(separator: "|"),
         restoredAttachments.map(\.filename).joined(separator: "|")]
            .joined(separator: "\u{1e}")
    }

    private var aiRecipients: [String] {
        toTokens + ccTokens + [toDraft, ccDraft].filter { $0.contains("@") }
    }

    /// Schedule a debounced silent autosave after the user types.
    private func scheduleAutosave() {
        // Always cancel a pending debounce first — even when content reverts to
        // the last-saved fingerprint, so a stale timer can't flip status later.
        autosaveTask?.cancel()
        autosaveTask = nil
        guard !didFinish, !isSigning else { return }
        // Held until the OpenPGP default is known (DEC-106); the lookup's
        // end asks again.
        guard !holdsPlaintextForPGPDefault else { return }
        // Demo has nowhere to persist; don't claim "Draft saved".
        guard !store.demoMode else {
            draftStatus = .idle
            return
        }
        guard hasContent else {
            draftStatus = .idle
            return
        }
        // Already saved this exact content, where it belongs.
        if contentFingerprint == lastSavedFingerprint && lastSaveMatchesEncryption {
            draftStatus = savedStatus
            return
        }
        draftStatus = ([.saved, .savedOffline, .savedOnThisMac] as [DraftSaveStatus]).contains(draftStatus)
            ? .idle : draftStatus
        autosaveTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            await enqueuePersist(silent: true, syncAfter: false)
        }
    }

    /// Serialize persists so concurrent autosave + close/send never both
    /// createDraft against the same `replacingDraft` (duplicate Gmail drafts).
    @MainActor
    private func enqueuePersist(silent: Bool, syncAfter: Bool) async {
        let previous = persistTask
        let task = Task { @MainActor in
            await previous?.value
            guard !Task.isCancelled else { return }
            await performPersist(silent: silent, syncAfter: syncAfter)
        }
        persistTask = task
        await task.value
        if persistTask == task { persistTask = nil }
    }

    /// Wait for any in-flight persist (e.g. before Send packages `liveDraft`).
    @MainActor
    private func awaitPersistIdle() async {
        autosaveTask?.cancel()
        autosaveTask = nil
        if let persistTask { await persistTask.value }
    }

    /// One save attempt against current fields. Call only via `enqueuePersist`
    /// so overlapping runs stay serial.
    @MainActor
    private func performPersist(silent: Bool, syncAfter: Bool) async {
        // Typed-but-uncommitted addresses count too — on the close path only.
        // A silent autosave fires while the user may still be typing one, so
        // it leaves the address fields alone and saves the chips as they are.
        for (draft, tokens) in [($toDraft, $toTokens), ($ccDraft, $ccTokens), ($bccDraft, $bccTokens)] {
            let next = TokenAddressEditing.persistSnapshot(
                tokens: tokens.wrappedValue, draft: draft.wrappedValue, committing: !silent)
            if next.tokens != tokens.wrappedValue { tokens.wrappedValue = next.tokens }
            if next.draft != draft.wrappedValue { draft.wrappedValue = next.draft }
        }
        guard hasContent else {
            // Erased text must not come back from the recovery copy.
            store.deleteDraftRecoveryCopy(request.id)
            draftStatus = .idle
            return
        }
        // The OpenPGP default may still turn Encrypt on (DEC-106): an
        // autosave waits for it (the lookup's end asks again); a close or
        // unmount, which can't wait, keeps the text on this Mac as the
        // default asks, encrypted and signed.
        if holdsPlaintextForPGPDefault {
            guard !silent else {
                // No cleartext copy while the default may turn Encrypt on.
                store.deleteDraftRecoveryCopy(request.id)
                draftStatus = .idle
                return
            }
            encryptOn = true
            signOn = true
        }
        // Encrypt on: saved on this Mac only, never to Gmail or the Outbox,
        // whatever asked for the save (autosave, close, unmount, a chained
        // re-save).
        if encryptsOutgoing { return await performEncryptedPersist(silent: silent) }
        let fingerprint = contentFingerprint
        if fingerprint == lastSavedFingerprint && lastSaveMatchesEncryption {
            draftStatus = localDraft != nil ? .savedOffline : .saved
            // Already on the server — still sync on dismiss so Drafts/thread UI
            // pick up a silent autosave that never called sync().
            if syncAfter, didSilentSave || liveDraft != nil {
                await store.syncDraftMailbox(fromAccountId)
            }
            return
        }
        // Show Saving… for both autosave and dismiss-path saves so offline
        // ✕/Esc doesn't look hung while URLSession waits (N2).
        draftStatus = .saving
        // Best effort on the files: an unreadable pick shouldn't lose the text.
        let attachments = (try? collectAttachments()) ?? restoredAttachments
        let pendingSources = attachmentSourcesStillLoading
        let (apiAccount, identity, to, cc, bcc, subj, body, old) =
            (fromAccountId, fromEmail,
             toTokens.joined(separator: ", "), ccTokens.joined(separator: ", "),
             bccTokens.joined(separator: ", "), subject, outgoingBody,
             liveDraft)
        let signatureStyle = outgoingSignatureStyle
        // Like the send path, a forward's original rides along so the
        // draft keeps its HTML formatting (it won't thread the draft).
        let (reply, isForward) = (request.replyTo, request.forward)
        let atts = await withLoadedAttachments(attachments, loading: pendingSources)
        // Send, schedule, or discard can claim this draft while attachments load.
        if ComposeFinish.dropsLateDraftSave(finish) { return }
        // Encrypt turned on while the attachments loaded, or a From change
        // to an account set to Sign and encrypt is waiting for its key:
        // nothing goes to Gmail or the Outbox (the save that follows
        // writes it on this Mac).
        guard !encryptsOutgoing && !holdsPlaintextForPGPDefault else {
            draftStatus = .idle
            return
        }
        // Demo: never claim "Draft saved" — close uses non-silent for the notice.
        if store.demoMode {
            if !silent {
                _ = try? await store.saveDraft(from: apiAccount, fromEmail: identity,
                                          to: to, cc: cc, bcc: bcc, subject: subj,
                                          body: body, replyTo: reply, forward: isForward,
                                          attachments: atts, replacing: old,
                                          silent: false, signatureStyle: signatureStyle)
            }
            draftStatus = .idle
            return
        }
        let outcome = await store.persistDraft(from: apiAccount, fromEmail: identity,
                                               to: to, cc: cc, bcc: bcc, subject: subj,
                                               body: body, replyTo: reply, forward: isForward,
                                               forwardAll: request.forwardAll,
                                               attachments: atts, replacing: old,
                                               local: localDraft,
                                               silent: silent,
                                               syncAfter: syncAfter,
                                               composingRequestId: request.id,
                                               signatureStyle: signatureStyle)
        switch outcome {
        case .keptLocally(let row):
            if ComposeFinish.dropsLateDraftSave(finish) {
                store.deleteLocalDraft(row, silent: true)
                return
            }
            // On a plane: the text is safe in the Outbox. Keep the editor
            // bound to that row so further typing updates it instead of
            // stacking copies; the reconnect flush uploads it after close.
            localDraft = row
            if store.composeRequest?.id == request.id {
                store.composingLocalDraftId = row.id
            }
            // Encrypt was turned off: the copy on this Mac is superseded.
            if !encryptsOutgoing { retireEncryptedDraft() }
            lastSavedFingerprint = fingerprint
            if silent { didSilentSave = true }
            draftStatus = .savedOffline
            if silent, !didFinish, hasContent,
               contentFingerprint != lastSavedFingerprint {
                await performPersist(silent: true, syncAfter: false)
            }
        case .failed:
            // Sent, scheduled or discarded while this save was in flight: its
            // copy may have landed after `close()` deleted it (DEC-157).
            if ComposeFinish.dropsLateDraftSave(finish) {
                store.deleteDraftRecoveryCopy(request.id)
                return
            }
            draftStatus = .failed
        case .uploaded(let saved):
            // A save that reached Gmail retires the Outbox copy.
            if localDraft != nil {
                localDraft = nil
                if store.composeRequest?.id == request.id { store.composingLocalDraftId = nil }
            }
            // createDraft was already on the wire when Send cancelled the task:
            // delete the just-created draft so Gmail Drafts doesn't keep sent
            // content (PendingSend.replacingDraft is the older completed id).
            // Not on save-and-close: there this draft is the user's work, and
            // `saveDraft` already deleted the one it replaced.
            if ComposeFinish.dropsLateDraftSave(finish) {
                await store.deleteUnderlyingDraft(saved, silent: true)
                return
            }
            replacingDraft = saved
            // Encrypt was turned off: the copy on this Mac is superseded.
            if !encryptsOutgoing { retireEncryptedDraft() }
            // Autosave moved the draft to a new id — keep the card hidden.
            // Only claim while *this* request is still the open compose; a
            // fire-and-forget save after onDisappear must not resurrect a
            // dead requestId (Fable M1).
            if store.composeRequest?.id == request.id {
                store.noteComposingDraft(saved.id, requestId: request.id)
            }
            lastSavedFingerprint = fingerprint
            if silent { didSilentSave = true }
            draftStatus = .saved
            // Content may have changed during the network round-trip — chain
            // one more silent save so we don't leave an older body as "the"
            // draft. Only after success (failed saves must not recurse).
            if silent, !didFinish, hasContent,
               contentFingerprint != lastSavedFingerprint {
                await performPersist(silent: true, syncAfter: false)
            }
        }
    }

    /// Closed while the prefilled files were still downloading: their
    /// chips aren't in yet, so they are fetched again before saving —
    /// otherwise the re-saved draft would silently drop them.
    private var attachmentSourcesStillLoading: [Message] {
        guard loadingAttachments else { return [] }
        if let draft = liveDraft { return [draft] }
        // The decrypted files of an encrypted original go only into a save
        // on this Mac (Encrypt on), never into one to Gmail.
        if request.forward, original != nil {
            return quoteSources.filter { encryptsOutgoing || !store.openPGP.isEncryptedOriginal($0) }
        }
        return []
    }

    /// `attachments` with the files of `sources` fetched again in front.
    private func withLoadedAttachments(_ attachments: [MIMEBuilder.Attachment],
                                       loading sources: [Message]) async -> [MIMEBuilder.Attachment] {
        var atts = attachments
        for source in sources {
            atts = ((try? await store.loadAttachments(for: source)) ?? []) + atts
        }
        return atts
    }

    /// One save with Encrypt on: on this Mac only, in the encrypted
    /// database (DEC-097, analysis 6.5), never to Gmail or the Outbox. Once
    /// it is saved, the Gmail draft and the Outbox copy the message had are
    /// retired (`MailStore.persistEncryptedDraft`). Call only through
    /// `performPersist`.
    @MainActor
    private func performEncryptedPersist(silent: Bool) async {
        // No cleartext copy outlives Encrypt (DEC-157), whatever follows:
        // a Gmail save in flight when it went on may have written one.
        store.deleteDraftRecoveryCopy(request.id)
        // Demo: nowhere to save, and nothing claims it is saved.
        guard !store.demoMode else {
            draftStatus = .idle
            return
        }
        let fingerprint = contentFingerprint
        if fingerprint == lastSavedFingerprint && lastSaveMatchesEncryption {
            draftStatus = .savedOnThisMac
            return
        }
        draftStatus = .saving
        let attachments = (try? collectAttachments()) ?? restoredAttachments
        let pendingSources = attachmentSourcesStillLoading
        let now = Date()
        var row = encryptedDraft ?? EncryptedDraft(
            id: nil, accountId: fromAccountId, fromEmail: fromEmail,
            toHeader: "", ccHeader: "", bccHeader: "", subject: "", body: "",
            replyToMessageId: nil, forward: false, forwardAll: false,
            attachmentsJSON: ScheduledSend.encodeAttachments([]), signatureStyle: nil, signed: true,
            createdAt: now, updatedAt: now)
        row.accountId = fromAccountId
        row.fromEmail = fromEmail
        row.toHeader = toTokens.joined(separator: ", ")
        row.ccHeader = ccTokens.joined(separator: ", ")
        row.bccHeader = bccTokens.joined(separator: ", ")
        row.subject = subject
        row.body = outgoingBody
        row.replyToMessageId = request.replyTo?.id
        row.forward = request.forward
        row.forwardAll = request.forwardAll
        row.signatureStyle = outgoingSignatureStyle.storageValue
        row.signed = signsOutgoing
        row.decryptedQuote = decryptedQuote
        row.updatedAt = now
        let (server, outbox) = (liveDraft, localDraft)
        row.attachmentsJSON = ScheduledSend.encodeAttachments(
            await withLoadedAttachments(attachments, loading: pendingSources))
        // Send, schedule, or discard can claim this draft while attachments load.
        if ComposeFinish.dropsLateDraftSave(finish) { return }
        // Encrypt turned off while the attachments loaded: the save that
        // turning it off asked for writes it to Gmail.
        guard encryptsOutgoing else {
            draftStatus = .idle
            return
        }
        guard let saved = await store.persistEncryptedDraft(row, server: server, outboxCopy: outbox,
                                                            silent: silent) else {
            draftStatus = .failed
            return
        }
        if ComposeFinish.dropsLateDraftSave(finish) {
            store.deleteEncryptedDraft(saved, silent: true)
            return
        }
        encryptedDraft = saved
        if store.composeRequest?.id == request.id { store.composingEncryptedDraftId = saved.id }
        // The Outbox copy is gone (it would have uploaded the text to Gmail).
        if let outbox, localDraft?.id == outbox.id {
            localDraft = nil
            if store.composingLocalDraftId == outbox.id { store.composingLocalDraftId = nil }
        }
        // The Gmail draft is recorded for deletion with the save: from now
        // on that record, not this card, deletes it (now, or once the
        // network is back).
        if let server, liveDraft?.id == server.id {
            replacingDraft = nil
            serverDraftGone = true
        }
        lastSavedFingerprint = fingerprint
        if silent { didSilentSave = true }
        draftStatus = .savedOnThisMac
        // Content may have changed meanwhile: one more silent save.
        if silent, !didFinish, hasContent,
           contentFingerprint != lastSavedFingerprint {
            await performPersist(silent: true, syncAfter: false)
        }
    }

    /// The copy on this Mac is superseded: the message was sent or
    /// scheduled, or saved to Gmail with Encrypt off.
    private func retireEncryptedDraft() {
        guard let encryptedDraft else { return }
        store.deleteEncryptedDraft(encryptedDraft, silent: true)
        self.encryptedDraft = nil
    }

    /// Fire-and-forget save for unmount when another compose replaced us.
    private func saveDraftIfNeeded() {
        autosaveTask?.cancel()
        Task { @MainActor in
            await enqueuePersist(silent: false, syncAfter: true)
        }
    }

    /// Close and keep the work: unsent content becomes a real Gmail draft.
    /// Awaits the save so offline failure still surfaces via lastError, and
    /// always syncs after a silent autosave so the Drafts list is fresh.
    /// With Encrypt on the draft is kept on this Mac only.
    private func saveAndClose() {
        guard beginFinish(.saveAndClose) else { return }
        Task { @MainActor in
            await enqueuePersist(silent: false, syncAfter: true)
            if draftStatus == .failed, store.composeRequest?.id == request.id {
                abortFinish()
                return
            }
            close()
        }
    }

    /// Esc from ContentView while this card is expanded: dismiss compose
    /// sheets first, then the same path as the header ✕ / `.cancelAction`.
    private func handleComposeEsc() {
        if accessory != nil { accessory = nil; return }
        if isMinimized { return }
        saveAndClose()
    }

    /// Discard without keeping a Gmail draft — deletes the live autosave chain.
    private func discardAndClose() {
        guard hasContent else {
            discardAndCloseImmediately()
            return
        }
        showingDiscardConfirmation = true
    }

    private func discardAndCloseImmediately() {
        guard beginFinish(.discard) else { return }
        Task { @MainActor in
            // Finish any in-flight createDraft so we delete the real server draft.
            await awaitPersistIdle()
            if let localDraft {
                store.deleteLocalDraft(localDraft, silent: true)
            }
            if let encryptedDraft {
                store.deleteEncryptedDraft(encryptedDraft, silent: liveDraft != nil)
            }
            if let draft = liveDraft {
                await store.deleteUnderlyingDraft(draft)
            }
            close()
        }
    }

    /// Everything attached right now, data loaded: chips carried in from a
    /// forward/undo/draft plus files picked in this session.
    private func collectAttachments() throws -> [MIMEBuilder.Attachment] {
        var attachments = restoredAttachments
        for url in attachmentURLs {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType
                ?? "application/octet-stream"
            attachments.append(.init(filename: url.lastPathComponent, mimeType: mime, data: data))
        }
        return attachments
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if isMinimized {
                minimizedBar
            } else {
                expandedHeader
                expandedBody
            }
        }
        .padding(isMinimized ? EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 8)
                             : EdgeInsets(top: 16, leading: 18, bottom: 16, trailing: 18))
        // A container element: without it the identifier below would also
        // replace those of the SwiftUI controls inside (compose.signature).
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(isSplit ? "composeSplit"
                                 : isInline ? "composeInline" : "composeCard")
        .confirmationDialog(
            "Discard this draft?",
            isPresented: $showingDiscardConfirmation
        ) {
            Button("Discard Draft", role: .destructive) {
                discardAndCloseImmediately()
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text(liveDraft == nil && encryptedDraft != nil
                 ? "This deletes the draft saved on this Mac and closes compose."
                 : "This deletes the saved draft from Gmail and closes compose.")
        }
        .onAppear {
            // Seed the replace chain before prefill so undo-send restores any
            // draft that Send was about to delete.
            replacingDraft = editingDraft ?? request.restore?.replacingDraft
            localDraft = request.localDraft
            store.composingLocalDraftId = request.localDraft?.id
            encryptedDraft = request.encryptedDraft
            store.composingEncryptedDraftId = request.encryptedDraft?.id
            // Hide this draft's in-thread card while its editor is open.
            store.noteComposingDraft(editingDraft?.id, requestId: request.id)
            store.noteComposingDraft(replacingDraft?.id, requestId: request.id)
            encryptedOriginal = quoteSources.contains { store.openPGP.isEncryptedOriginal($0) }
            decryptedQuote = request.encryptedDraft?.decryptedQuote ?? request.restore?.decryptedQuote
            prefill()
            startSignature()
            // A draft or undone send opens with its quote behind "…", as in
            // Gmail: the rendered signature, drawn under the editor, then
            // sits above the quote instead of under it. Replies and forwards
            // only: new mail that merely reads like a quote stays as typed.
            if request.restore != nil || editingDraft != nil, signatureUse == .reply { collapseQuote() }
            // Prefill mutates fields — re-baseline carefully.
            // restore MUST win over editDraft: cancelPendingSend often sets
            // both (editDraft = the autosaved chain). The server draft only
            // has the last-autosaved body; anything typed in the ≤1.5s before
            // Send lives only in restore.body. Treating that as clean loses
            // the tail on Esc (H4 residual).
            if request.encryptedDraft != nil {
                // Reopened from Drafts (on this Mac): what's on screen is
                // what's saved.
                lastSavedFingerprint = contentFingerprint
                draftStatus = lastSaveMatchesEncryption ? .savedOnThisMac : .idle
            } else if request.localDraft != nil {
                // Reopened from the Outbox: what's on screen is what's saved.
                lastSavedFingerprint = contentFingerprint
                draftStatus = .savedOffline
            } else if request.restore != nil {
                lastSavedFingerprint = ""
                draftStatus = .idle
            } else if editingDraft != nil {
                // Reopened draft is already on the server.
                lastSavedFingerprint = contentFingerprint
                draftStatus = .saved
            } else {
                // New/reply prefill — baseline so pure quote isn't autosaved.
                lastSavedFingerprint = contentFingerprint
                draftStatus = .idle
            }
            installSlashKeyMonitor()
            store.slashPickerVisible = slashActive
            suggestRepliesIfEligible()
        }
        .onDisappear {
            stopAIProposal()
            // Unmounted without an explicit exit: a new compose/reply request
            // replaced this card (single-key shortcuts allow that while
            // minimized). Keep the work as a draft instead of dropping it.
            if !didFinish { saveDraftIfNeeded() }
            // Release the draft-card hide keyed to *this* request only; a newer
            // card that already appeared keeps its own claim.
            store.endComposingDrafts(requestId: request.id)
            if let id = localDraft?.id, store.composingLocalDraftId == id {
                store.composingLocalDraftId = nil
            }
            if let id = encryptedDraft?.id, store.composingEncryptedDraftId == id {
                store.composingEncryptedDraftId = nil
            }
            if store.composeUnsavedEncryptedRequestId == request.id {
                store.composeUnsavedEncryptedRequestId = nil
            }
            if store.composeRequest?.id == request.id { store.slashPickerVisible = false }
            autosaveTask?.cancel()
            suggestionsTask?.cancel()
            if let monitor = slashKeyMonitor {
                NSEvent.removeMonitor(monitor)
                slashKeyMonitor = nil
            }
        }
        // Publish `/` picker visibility for ContentView's Esc ladder (explicit
        // gate — local monitors fire FIFO and must not rely on order).
        .onChange(of: slashActive) {
            if store.composeRequest?.id == request.id { store.slashPickerVisible = slashActive }
        }
        // Minimize keeps the card mounted (no onDisappear) — stop a live
        // suggestion stream instead of paying for chips nobody can see.
        .onChange(of: isMinimized) { _, minimized in
            // However it was minimized (its own button, the Chat bar), the
            // card gives the focus back so mailbox keys work again.
            if minimized {
                bodyFocused = false
                accessory = nil
                NSApp.keyWindow?.makeFirstResponder(nil)
            }
            if minimized, drafting { stopAIProposal() }
            guard minimized, suggestions.loading else { return }
            dismissSuggestions()
        }
        .onChange(of: store.slashPickerDismissToken) {
            slashDismissed = true
            store.slashPickerVisible = false
        }
        // ContentView Esc while expanded compose has NSText focus (close button
        // `.cancelAction` does not fire then). Sheets first, then save & close.
        .onChange(of: store.composeEscToken) { handleComposeEsc() }
        .onChange(of: body_) {
            // ⌘Z after choosing a rendered signature brings its text back:
            // it is text again, so it is shown and sent once.
            if signatureState.richSignatureId != nil {
                var state = signatureState
                if state.textReturned(in: signatureHead, signature: shownRichSignature) {
                    signatureState = state
                }
            }
            scheduleAutosave()
        }
        .task(id: "\(signingAccountId)|\(signingAddress)") {
            guard PGPFeatures.isEnabled && !signingAccountId.isEmpty else { return }
            pgpLookupSettled = false
            var key = await store.openPGP.signingKey(accountId: signingAccountId, address: signingAddress)
            // A secret key imported before imports bound it to its address.
            let from = PGPIdentityTable.normalized(signingAddress)
            if key == nil,
               PGPIdentityTable.sendingAddresses(store.sendIdentities, accountId: signingAccountId).contains(from) {
                await store.openPGP.bindImportedKeys(accountId: signingAccountId, sendingAddresses: [from],
                                                     oncePerRevision: true)
                key = await store.openPGP.signingKey(accountId: signingAccountId, address: signingAddress)
            }
            // A From change meanwhile: the old address's key is not shown.
            guard !Task.isCancelled else { return }
            signKey = key
            // A reply that started encrypted is signed too, as turning
            // Encrypt on does, once the key is known (analysis 5.1).
            if signFollowsInheritedEncrypt {
                signFollowsInheritedEncrypt = false
                if signKey != nil && encryptOn { signOn = true }
            }
            applyPGPComposeDefault()
        }
        .task(id: encryptionCheckID) {
            // Debounced: recipients change at every chip (analysis 5.2).
            guard encryptsOutgoing, !signingAccountId.isEmpty else { return }
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            let checkID = encryptionCheckID
            if let readiness = await store.openPGP.encryptionReadiness(
                accountId: signingAccountId, address: signingAddress, recipients: encryptionRecipients),
               !Task.isCancelled {
                encryptReadiness = (checkID, readiness)
            }
        }
        // While its text is saved nowhere (Encrypt on), nothing may
        // replace this card (`MailStore.composeMayBeReplaced`).
        .onChange(of: holdsUnsavedEncryptedText, initial: true) { _, holds in
            if holds {
                store.composeUnsavedEncryptedRequestId = request.id
            } else if store.composeUnsavedEncryptedRequestId == request.id {
                store.composeUnsavedEncryptedRequestId = nil
            }
        }
        .sheet(item: $signPrompt) { kind in
            signPassphraseSheet(kind)
                // However the sheet goes, the typed text goes with it.
                .onDisappear { signPassphrase = "" }
        }
        // Its own view, so this chain stays within the type checker's limit.
        .background(sendPermissionAlertAnchor)
        .background(plainTextAlertAnchor)
        .background(driveAnchors)
        .background(meetingAnchor)
        .onChange(of: subject) { scheduleAutosave() }
        .onChange(of: toTokens) { scheduleAutosave() }
        .onChange(of: ccTokens) { scheduleAutosave() }
        .onChange(of: bccTokens) { scheduleAutosave() }
        .onChange(of: attachmentURLs) { scheduleAutosave() }
        // Dropped files land in restoredAttachments; chip removal must also
        // dirty the draft so a discarded drop doesn't reappear after restart.
        .onChange(of: restoredAttachments.map(\.filename).joined(separator: "|")) {
            scheduleAutosave()
        }
        .onChange(of: store.accounts) {
            // Accounts can finish loading after the card appears — backfill From.
            if fromEmail.isEmpty { ensureFromSelection() }
        }
        .onChange(of: store.sendIdentities) {
            // Send-as aliases arrive after first sync — re-scope the menu.
            // Prefer current selection, then a sticky draft/restore From, then
            // the mailbox default (never silently replace a draft's send-as
            // with the primary just because identities loaded late).
            ensureFromSelection(preferCurrent: true)
        }
        .sheet(isPresented: presenting(.schedule), onDismiss: scheduleSheetDismissed) {
            // Gmail's "Pick date & time" (the menu beside Send opens it).
            ScheduleSendPicker(schedule: { date in
                // While the sheet is up: a signed schedule asks its
                // passphrase once it is gone (`scheduleSheetDismissed`).
                scheduleSend(at: date)
                accessory = nil
            }, cancel: { accessory = nil })
        }
        .sheet(isPresented: presenting(.link)) {
            ComposeLinkSheet(
                initialText: linkInitialText,
                initialURL: linkInitialURL,
                isEditing: linkIsEditing,
                onApply: { text, url in applyLink(text: text, url: url) },
                onRemove: { removeLinkAtSelection() }
            )
        }
        .fileImporter(isPresented: presenting(.files),
                      allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { appendAttachmentURLs(urls) }
        }
        // Card chrome (header/footer/padding) also accepts file drops — body
        // NSTextView handles its own via ComposeBodyTextView so paths never
        // land as typed text.
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            ComposeAttachmentDrop.fileURLs(from: providers) { urls in
                ingestDroppedFiles(urls)
            }
            // Claim the drop if any provider looks like a file; load is async.
            return providers.contains {
                $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
            }
        }
    }

    /// Merge picked files into the chip list (path-deduped). Open-panel
    /// URLs keep their powerbox grant for later `collectAttachments`.
    private func appendAttachmentURLs(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        // Over Gmail's 25 MB: a Drive link instead, as Gmail does.
        let large = urls.filter {
            ((try? $0.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) > DriveClient.attachmentLimit
        }
        if !large.isEmpty {
            store.showNotice("Files over 25 MB are added as Google Drive links")
            loadThenUpload(large)
        }
        attachmentURLs = ComposeAttachmentDrop.dedupeAppend(existing: attachmentURLs,
                                                            incoming: urls.filter { !large.contains($0) })
    }

    /// Finder / inter-app drops: sandbox grants are transient, so load bytes
    /// now into `restoredAttachments` (same chip path as forward/undo) rather
    /// than holding bare URLs that may fail at send/autosave. Reads off the
    /// main actor so a large video drop doesn't stall the UI.
    private func ingestDroppedFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let attempted = urls.count
        // Detached: ComposeView is MainActor; don't inherit it for the reads.
        Task.detached { [urls] in
            var loaded: [MIMEBuilder.Attachment] = []
            var failed = 0
            for url in urls {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                guard let data = try? Data(contentsOf: url) else {
                    failed += 1
                    continue
                }
                let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType
                    ?? "application/octet-stream"
                loaded.append(.init(filename: url.lastPathComponent, mimeType: mime, data: data))
            }
            // Over Gmail's 25 MB: a Drive link instead, as Gmail does.
            let large = loaded.filter { $0.data.count > DriveClient.attachmentLimit }
            let loadedSnapshot = loaded.filter { $0.data.count <= DriveClient.attachmentLimit }
            let failedSnapshot = failed
            await MainActor.run {
                if !large.isEmpty {
                    store.showNotice("Files over 25 MB are added as Google Drive links")
                    runDrive(.upload(large))
                }
                let existingNames = Set(restoredAttachments.map(\.filename)
                    + attachmentURLs.map(\.lastPathComponent))
                let merge = ComposeAttachmentDrop.mergeNewFilenames(
                    existing: existingNames,
                    incoming: loadedSnapshot.map(\.filename),
                    failedReads: failedSnapshot)
                // First occurrence of each new name wins (loaded order preserved).
                var pending = Set(merge.added)
                for att in loadedSnapshot where pending.contains(att.filename) {
                    restoredAttachments.append(att)
                    pending.remove(att.filename)
                }
                // dropStatusMessage is nil only for a fully clean add.
                if let msg = ComposeAttachmentDrop.dropStatusMessage(merge: merge,
                                                                     attempted: attempted) {
                    error = msg
                }
                if !merge.added.isEmpty {
                    scheduleAutosave()
                }
            }
        }
    }

    // MARK: - Header / minimize chrome

    /// Collapsed strip: click anywhere (except ×) to restore the full card.
    private var minimizedBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "square.and.pencil")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(headerTitle)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer(minLength: 4)
            Button {
                setMinimized(false)
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .pmHitTarget()
            .help("Expand compose")
            .accessibilityLabel("Expand compose")
            closeButton
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { setMinimized(false) }
    }

    /// Expanded title bar: click chrome (title / empty space) to minimize.
    /// Inline replies skip minimize (Pop out instead) so the
    /// reading pane stays usable. Buttons still own their own hits.
    private var expandedHeader: some View {
        HStack(spacing: 6) {
            Text(headerTitle)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            draftStatusLabel
                .layoutPriority(1)
            Spacer(minLength: 8)
            // Side by side: the source conversation fills the left half while
            // the draft takes the right (⇧⌘↩). Needs a reply/forward parent.
            if original != nil {
                Button {
                    store.toggleSplitCompose()
                } label: {
                    Image(systemName: isSplit
                          ? "arrow.down.right.and.arrow.up.left"
                          : "rectangle.split.2x1")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pmHitTarget()
                // Esc ladder lives in ContentView via ComposeEsc (works while
                // NSText has focus). Shortcut is a backup when focus is elsewhere.
                .keyboardShortcut(isSplit ? .cancelAction : nil)
                .help(isSplit ? "Exit side by side (esc or \(AppShortcut.sideBySide.glyphs))"
                              : "View side by side with the conversation (\(AppShortcut.sideBySide.glyphs))")
                .accessibilityLabel(isSplit ? "Exit side by side" : "View side by side")
            }
            if isInline {
                Button {
                    store.popOutCompose()
                } label: {
                    Image(systemName: "arrow.up.forward.and.arrow.down.backward")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Pop out to floating compose")
                .pmHitTarget()
                .accessibilityLabel("Pop out to floating compose")
            } else {
                Button {
                    setMinimized(true)
                } label: {
                    Image(systemName: "minus")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Minimize")
                .pmHitTarget()
                .accessibilityLabel("Minimize")
                // Gmail's Full screen, between Minimize and Close.
                if !isSplit {
                    Button {
                        store.composeFullScreen.toggle()
                    } label: {
                        Image(systemName: store.composeFullScreen
                              ? "arrow.down.right.and.arrow.up.left"
                              : "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 18, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(store.composeFullScreen ? "Exit full screen" : "Full screen")
                    .pmHitTarget()
                    .accessibilityLabel(store.composeFullScreen ? "Exit full screen" : "Full screen")
                    .accessibilityIdentifier("compose.fullScreen")
                }
            }
            closeButton
        }
        .padding(.bottom, 6)
        .contentShape(Rectangle())
        .onTapGesture {
            if !isInline && !isSplit { setMinimized(true) }
        }
    }

    private var closeButton: some View {
        // Split uses Esc to exit side by side. Minimized compose yields Esc to the mailbox.
        Button { saveAndClose() } label: { closeGlyph }
            .buttonStyle(.plain)
            .keyboardShortcut(isMinimized || isSplit ? nil : .cancelAction)
            .help(hasContent ? "Save draft & close" : "Close")
            .pmHitTarget()
            .accessibilityLabel(hasContent ? "Save draft and close" : "Close")
    }

    @ViewBuilder
    private var draftStatusLabel: some View {
        // Lives in the header after the title, where it frees the footer's
        // width for the tools. Always reserves the longest status width so
        // idle → "Draft saved" never moves the title or the buttons; the
        // title truncates first (the label has the layout priority).
        ZStack(alignment: .leading) {
            Text(ComposeDraftStatusLayout.widthSizerLabel)
                .font(.system(size: ComposeDraftStatusLayout.fontSize))
                .lineLimit(1)
                .hidden()
                .accessibilityHidden(true)

            switch draftStatus {
            case .idle:
                EmptyView()
            case .saving:
                Text(ComposeDraftStatusLayout.savingLabel)
                    .font(.system(size: ComposeDraftStatusLayout.fontSize))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .accessibilityIdentifier("draftStatusSaving")
            case .saved:
                Text(ComposeDraftStatusLayout.savedLabel)
                    .font(.system(size: ComposeDraftStatusLayout.fontSize))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .accessibilityIdentifier("draftStatusSaved")
            case .failed:
                Text(ComposeDraftStatusLayout.failedLabel)
                    .font(.system(size: ComposeDraftStatusLayout.fontSize))
                    .foregroundStyle(.red.opacity(0.85))
                    .lineLimit(1)
                    .accessibilityIdentifier("draftStatusFailed")
            case .savedOffline:
                Text(ComposeDraftStatusLayout.savedOfflineLabel)
                    .font(.system(size: ComposeDraftStatusLayout.fontSize))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help("No network — this draft is in the Outbox and uploads to Gmail Drafts when you're back online.")
                    .accessibilityIdentifier("draftStatusSavedOffline")
            case .savedOnThisMac:
                Text(EncryptedDraft.savedLabel)
                    .font(.system(size: ComposeDraftStatusLayout.fontSize))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help(EncryptedDraft.savedExplanation)
                    .accessibilityIdentifier("draftStatusSavedOnThisMac")
            }
        }
        .frame(height: ComposeDraftStatusLayout.rowHeight)
        .fixedSize(horizontal: true, vertical: false)
    }

    private var closeGlyph: some View {
        Image(systemName: "xmark")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: 18, height: 18)
            .contentShape(Rectangle())
    }

    private var expandedBody: some View {
        VStack(alignment: .leading, spacing: 0) {
          // Everything between the header and the footer: when it does not
          // fit, it is cut here, never the footer (Send).
          VStack(alignment: .leading, spacing: 0) {
            // Reply/forward context. Forwards always start a new Gmail
            // conversation (as on gmail.com); say so so users don't
            // expect the Kearney-style source thread to absorb the send.
            if let original {
                HStack(spacing: 5) {
                    Image(systemName: request.forward ? "arrowshape.turn.up.right" : "arrowshape.turn.up.left")
                        .font(.system(size: 10))
                    Text(forwardContextLabel(from: original))
                        .font(.system(size: 11))
                        .lineLimit(2)
                }
                .foregroundStyle(.secondary)
                .padding(.bottom, 6)
            }

            // From row — laid out like the address rows (30pt label gutter)
            // so the identity text lines up with the To/Cc/Bcc fields. The
            // control's own 7pt inset is pulled back so its text aligns too.
            // Reply/forward/draft: only identities for the message's mailbox
            // (primary + Gmail send-as). Never other OAuth accounts — their
            // threadIds are not valid on this mailbox.
            HStack(alignment: .center, spacing: -1) {
                Text("From")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(width: 30, alignment: .leading)
                // Focusable, keyboard-first control: ⇧Tab from To lands here;
                // ↑↓ change the sender, Space/↩ open the list, Esc closes it.
                FromIdentityPicker(requestID: request.id, identities: availableFromIdentities,
                                   selectedId: fromIdentityBinding,
                                   closedLabel: fromClosedLabel,
                                   rowTitle: { menuTitle($0) },
                                   openRequest: fromOpenRequest)
                Spacer()
            }
            .padding(.vertical, 4)
            .zIndex(4)
            Divider()

            TokenAddressField(label: "To", tokens: $toTokens, draft: $toDraft,
                              unreadable: unreadableRecipients,
                              invalid: Self.invalidChips(toTokens),
                              accountId: fromAccountId.isEmpty ? nil : fromAccountId,
                              // New mail and forwards start with no recipients,
                              // so typing lands in To. A restored (undone) send
                              // has recipients — the body keeps focus there.
                              autoFocus: request.restore == nil
                                  && (request.forward
                                      || (original == nil && editingDraft == nil)))
                .overlay(alignment: .trailing) {
                    // Cc/Bcc live on the To row, Gmail-style.
                    HStack(spacing: 8) {
                        if showsEncryptionPadlock { encryptionPadlock }
                        // Either button reveals both fields — Ron expects
                        // Cc/Bcc to open together.
                        if !showCc {
                            Button("Cc") { showCc = true; showBcc = true }
                                .buttonStyle(.plain)
                                .font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                        if !showBcc {
                            Button("Bcc") { showCc = true; showBcc = true }
                                .buttonStyle(.plain)
                                .font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.leading, 8)
                    .background(Color(nsColor: .windowBackgroundColor))
                }
                .zIndex(3)
            if showCc || !ccTokens.isEmpty {
                TokenAddressField(label: "Cc", tokens: $ccTokens, draft: $ccDraft,
                                  unreadable: unreadableRecipients,
                                  invalid: Self.invalidChips(ccTokens),
                              accountId: fromAccountId.isEmpty ? nil : fromAccountId,
                                  focusRequest: ccFocusRequest)
                    .zIndex(2)
            }
            if showBcc || !bccTokens.isEmpty {
                TokenAddressField(label: "Bcc", tokens: $bccTokens, draft: $bccDraft,
                                  invalid: Self.invalidChips(bccTokens),
                              accountId: fromAccountId.isEmpty ? nil : fromAccountId,
                                  focusRequest: bccFocusRequest)
                    .zIndex(1)
            }

            // AppKit field so we can set baseWritingDirection (SwiftUI
            // TextField only gets alignment, which still shreds mixed subjects).
            ComposeSubjectField(text: $subject)
                .frame(height: 22)
                .padding(.vertical, 8)
            if encryptsOutgoing {
                // No protected headers in the library (analysis 5.4).
                Text(PGPComposeEncryption.subjectWarning)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 4)
                    .accessibilityIdentifier("compose.subjectNotEncrypted")
            }
            Divider()

            // Markdown source editor: live highlight + ⌘B/⌘I/… shortcuts.
            // ghostText: Gmail-style "Hi {name}," grey suffix at the start of
            // a thread; Tab (via slashKeyMonitor) commits it into the body.
            ComposeBodyEditor(text: $body_, isFocused: $bodyFocused,
                              caretUTF16: $bodyCaretUTF16,
                              selection: $bodySelection,
                              ghostText: greetingGhostText,
                              inlineSuggestions: inlineSuggestionSource,
                              formatTarget: formatTarget, fontSize: 14 * fontScale,
                              onFilesDropped: { ingestDroppedFiles($0) },
                              onTextHeightChange: { bodyTextHeight = $0 })
                .accessibilityIdentifier("compose.body")
                .padding(.top, 10)
                .padding(.bottom, 6)
                // Grow with authored content while the quote is collapsed so
                // short replies don't scroll under the "…" pill; see
                // bodyEditorMaxHeight / bodyEditorMinHeight.
                .frame(minHeight: bodyEditorMinHeight, maxHeight: bodyEditorMaxHeight)
                .onChange(of: body_) {
                    syncSlashSelection()
                    if slashToken == nil { slashDismissed = false }
                    // Typing makes the suggestions stale — stop paying for
                    // them, and drop any half-streamed chips so deleting back
                    // to empty never presents a truncated set as finished.
                    if suggestions.loading, !authoredHeadIsEmpty {
                        dismissSuggestions()
                    }
                }
                .onChange(of: bodyCaretUTF16) {
                    syncSlashSelection()
                    if slashToken == nil { slashDismissed = false }
                }
                .onChange(of: fromAccountId) {
                    syncSlashSelection()
                    applyDefaultSignature()
                    scheduleAutosave()
                }
                .onChange(of: fromEmail) {
                    applyDefaultSignature()
                    // The card's links name the sender.
                    if var proposal = meeting {
                        (proposal.organizerName, proposal.organizerEmail) = meetingOrganizer
                        meeting = proposal
                    }
                    scheduleAutosave()
                }
                // A rendered signature swapped or removed leaves the text
                // alone: the draft still changed.
                .onChange(of: signatureState.richSignatureId) {
                    scheduleAutosave()
                }
                .onChange(of: store.allSnippets) {
                    // Delete/edit in Settings while the picker is open.
                    syncSlashSelection()
                }

            // The `/` picker renders directly under the editor, where the
            // cursor is, so it reads as results for what you're typing.
            // layoutPriority keeps it above the quote-area Spacer when the
            // fixed-height inline reply card is short.
            if slashActive {
                SlashSnippetPicker(snippets: slashMatches,
                                   query: slashToken?.query ?? "",
                                   selectionId: slashSelectionId,
                                   choose: { insertSlashSnippet($0) })
                    .padding(.top, 4)
                    .layoutPriority(1)
                    .transition(.opacity)
            }

            // Suggested replies live here — in the compose card, right under
            // where the reply is written — so the chips clearly target this
            // draft. Hidden the moment the user types (they'd be stale).
            if suggestionsStripVisible {
                SuggestedRepliesStrip(
                    suggestions: suggestions.replies,
                    loading: suggestions.loading,
                    modelName: suggestionsModelName,
                    error: suggestions.error,
                    pick: { insertSuggestedReply($0) },
                    regenerate: { suggestReplies() },
                    dismiss: {
                        withAnimation(.spring(duration: 0.25, bounce: 0)) {
                            dismissSuggestions()
                        }
                    })
                .padding(.bottom, 8)
                .transition(.opacity)
            }

            // Help me schedule's card, where it goes in the message: after
            // the text, before the signature.
            if let meeting { meetingCard(meeting).layoutPriority(1) }

            // A Gmail signature, once, as it is sent: under the text the user
            // writes and above the quote, where it goes in the message.
            richSignatureBlock

            // The quoted original stays collapsed behind this pill (Gmail's
            // "…"). Clicking inlines it into the editor for viewing/editing.
            // Polish shares the pill's row (more room for the text); alone when there is no pill.
            if quotePillShown || polishChipShown {
                HStack(spacing: 8) {
                    if !quotedTail.isEmpty {
                        Button {
                            expandQuote()
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 6)
                                .background(Color.secondary.opacity(0.15), in: Capsule())
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .help(request.forward ? "Show forwarded message" : "Show quoted text")
                        .accessibilityLabel(request.forward ? "Show forwarded message" : "Show quoted text")
                    } else if quoteStartInBody != nil {
                        // The quote has been inlined; let the user tuck it back
                        // behind the "…" pill (Gmail's collapse control).
                        Button {
                            collapseQuote()
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 6)
                                .background(Color.secondary.opacity(0.15), in: Capsule())
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .help(request.forward ? "Hide forwarded message" : "Hide quoted text")
                        .accessibilityLabel(request.forward ? "Hide forwarded message" : "Hide quoted text")
                    }
                    if polishChipShown {
                        PolishChip { helpMeWrite(.polish) }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.bottom, 8)
            }

            // Leftover card space goes below the pill (or the editor when
            // there is no quote) so the pill hugs the last text line and
            // the footer stays pinned at the bottom — including plain new
            // mail with a short body. Expanding Spacer would eat the
            // picker's list height inside a fixed card; only fill when `/`
            // is idle.
            if !slashActive {
                // Last to get room: the editor and the signature share it first.
                Spacer(minLength: 0)
                    .layoutPriority(-1)
            }

            if !attachmentURLs.isEmpty || !restoredAttachments.isEmpty || loadingAttachments {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        if loadingAttachments {
                            HStack(spacing: 4) {
                                ProgressView().controlSize(.mini)
                                Text("Loading attachments…").font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 8).padding(.vertical, 4)
                        }
                        ForEach(Array(restoredAttachments.enumerated()), id: \.offset) { idx, att in
                            HStack(spacing: 4) {
                                Image(systemName: "paperclip").font(.caption)
                                Text(att.filename).font(.caption)
                                Button {
                                    restoredAttachments.remove(at: idx)
                                } label: { Image(systemName: "xmark.circle.fill").font(.caption2) }
                                    .buttonStyle(.plain)
                                    .pmHitTarget()
                                    .help("Remove attachment")
                                    .accessibilityLabel("Remove \(att.filename)")
                            }
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(Color.secondary.opacity(0.12), in: Capsule())
                        }
                        ForEach(attachmentURLs, id: \.self) { url in
                            HStack(spacing: 4) {
                                Image(systemName: "paperclip").font(.caption)
                                Text(url.lastPathComponent).font(.caption)
                                Button {
                                    attachmentURLs.removeAll { $0 == url }
                                } label: { Image(systemName: "xmark.circle.fill").font(.caption2) }
                                    .buttonStyle(.plain)
                                    .pmHitTarget()
                                    .help("Remove attachment")
                                    .accessibilityLabel("Remove \(url.lastPathComponent)")
                            }
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(Color.secondary.opacity(0.12), in: Capsule())
                        }
                    }
                }
                .padding(.bottom, 6)
            }

            if let error {
                Text(error).font(.caption).foregroundStyle(.red).lineLimit(3)
                    .padding(.bottom, 4)
                    .accessibilityIdentifier("composeError")
            }

            // Help me write (A2), off with Encrypt on and while the OpenPGP
            // default may still turn it on: the text would go to the
            // provider in cleartext (analysis 6.6).
            if composeToolVisible(.ai) && !encryptsOutgoing && !holdsPlaintextForPGPDefault {
                if helpMeWriteShown {
                    HelpMeWriteBar(
                        prompt: $helpMeWritePrompt, focused: $helpMeWriteFocused,
                        hasVersion: helpMeWriteHistory.hasVersion,
                        canRefine: helpMeWriteHistory.hasVersion && !authoredHeadIsEmpty,
                        canUndo: helpMeWriteHistory.canUndo,
                        canRedo: helpMeWriteHistory.canRedo,
                        working: drafting,
                        create: { helpMeWrite(nil) },
                        refine: { helpMeWrite($0) },
                        undo: { stepHelpMeWriteVersion(back: true) },
                        redo: { stepHelpMeWriteVersion(back: false) },
                        stop: {
                            stopAIProposal()
                            error = "Stopped. Your text is unchanged."
                        },
                        close: {
                            stopAIProposal()
                            helpMeWriteShown = false
                            focusBody()
                        })
                    .padding(.bottom, 6)
                }
            }

            // Snippets live in an inline panel, not a popover — always
            // visible where you write, reliable inside the docked card.
            if accessory == .snippets {
                SnippetsPanel(insert: { snippet in
                    insertSnippet(snippet)
                    withAnimation(.easeOut(duration: 0.12)) { accessory = nil }
                }, saveDraftAsSnippet: {
                    saveCurrentAsSnippet()
                }, close: {
                    withAnimation(.easeOut(duration: 0.12)) { accessory = nil }
                }, accountId: fromAccountId)
                .environment(store)
                .padding(.bottom, 8)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            signatureConflictNotice

            if encryptsOutgoing {
                // Red once something is known to be wrong; grey while the
                // keys are still being checked (Send waits either way).
                let problem = encryptionBlocksSend
                    && (hasBccRecipients || signKey == nil || currentEncryptReadiness != nil)
                Label(encryptStatusText,
                      systemImage: problem ? "exclamationmark.triangle" : "lock.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(problem ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    .padding(.bottom, 4)
                    .accessibilityIdentifier("compose.encryptStatus")
            } else if signsOutgoing {
                Label(signStatusText,
                      systemImage: signKey == nil ? "exclamationmark.triangle" : "checkmark.seal")
                    .font(.system(size: 11))
                    .foregroundStyle(signKey == nil ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    .padding(.bottom, 4)
                    .accessibilityIdentifier("compose.signStatus")
            }
          }
          .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
          .clipped()

            // Gmail's footer: Send (and Send + archive) at the far left, the
            // tools and "⋮" in the middle, Discard at the far right. The two
            // ends are fixedSize so they never clip; the tools take the rest
            // and overflow into "⋮" in order (`toolbarCluster`).
            HStack(spacing: 10) {
                sendCluster
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(1)

                // The tools in the user's order (Settings → Compose toolbar).
                // ViewThatFits measures each candidate and keeps the first
                // that fits: the last tools move into "⋮", Gmail's "More
                // options", instead of being cut at the card's edge.
                ViewThatFits(in: .horizontal) {
                    ForEach(Array(stride(from: toolbarItems.count, through: 0, by: -1)), id: \.self) { shown in
                        toolbarCluster(shown: shown)
                    }
                }
                .background {
                    if !composeToolVisible(.snippets) {
                        // Keep ⌘/ even when the button is hidden (Settings only
                        // hides chrome; slash insert and the panel still work).
                        Button {
                            withAnimation(.easeOut(duration: 0.12)) { accessory = accessory == .snippets ? nil : .snippets }
                        } label: { EmptyView() }
                        .frame(width: 0, height: 0)
                        .accessibilityHidden(true)
                        .appShortcut(.snippets) // hidden: no tooltip
                    }
                }
                // minWidth 0 lets the tools shrink below their ideal so both
                // ends stay whole; the clip hides what is left over.
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                // Visual clip only (SwiftUI .clipped does not block hit tests).
                // The right cluster is drawn later so it wins overlapping hits.
                .clipped()
                .layoutPriority(0)

                HStack(spacing: 10) {
                    // OpenPGP "Sign", beside Discard as Gmail's S/MIME controls
                    // (analysis 6.1). Shown while on even without a key, so a
                    // From change never turns it off unseen.
                    if PGPFeatures.isEnabled && (signKey != nil || signOn) {
                        Button {
                            pgpToggledByHand = true
                            signOn.toggle()
                            // An encrypted draft keeps Sign as it is
                            // (`lastSaveMatchesEncryption`).
                            scheduleAutosave()
                        } label: {
                            Image(systemName: signOn ? "checkmark.seal.fill" : "checkmark.seal")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(signOn ? AnyShapeStyle(.accentForeground) : AnyShapeStyle(.secondary))
                                .frame(width: 24, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .appShortcut(.signOpenPGP)
                        .help(signOn ? "Sign with OpenPGP: on" : "Sign with OpenPGP: off", shortcut: .signOpenPGP)
                        .accessibilityLabel(signOn ? "Sign: on" : "Sign: off")
                        .accessibilityIdentifier("compose.sign")
                    }

                    // OpenPGP "Encrypt", next to Sign; shown while on even
                    // without a key, as Sign is.
                    if PGPFeatures.isEnabled && (signKey != nil || encryptOn) {
                        encryptButton
                    }

                    Button {
                        // Discard: delete the live autosave chain (not only editDraft).
                        discardAndClose()
                    } label: {
                        Image(systemName: "trash").foregroundStyle(Color.primary.opacity(0.7))
                            .frame(width: 24, height: 22).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .hoverCircle(diameter: 26).pmPointingHandCursor()
                    .help(liveDraft != nil || encryptedDraft != nil ? "Discard (deletes this draft)" : "Discard without saving")
                    .accessibilityLabel(liveDraft != nil || encryptedDraft != nil ? "Discard draft" : "Discard without saving")
                    .accessibilityIdentifier("compose.discard")
                }
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)
            }
            .padding(.top, 8)
        }
        // Lock the whole form while Send/discard awaits persist so keys aren't
        // typed into a finishing draft (and so the card reads as non-interactive).
        // Also while signing: what is signed is what the card shows.
        .disabled(didFinish || isSigning)
    }

    private var cannotSend: Bool {
        fromEmail.isEmpty || fromAccountId.isEmpty
            // Sign on without a key: the status line is red (analysis 6.3).
            || (signsOutgoing && signKey == nil)
            // Encrypt on and someone can't read it, or Bcc: never sent
            // unencrypted instead (DEC-097).
            || encryptionBlocksSend
            || loadingAttachments   // forwarded files still downloading
            || driveBusy > 0 || driveChecking   // Drive files or the access check (DEC-210)
            || decryptingQuote      // the decrypted quote isn't in yet
            || holdsPlaintextForPGPDefault   // Encrypt may still come on
            || (toTokens.isEmpty && !toDraft.contains("@")
                && bccTokens.isEmpty && !bccDraft.contains("@"))
    }

    /// Mailbox that owns this compose session. Non-nil locks From to that
    /// mailbox's primary + send-as only (reply / forward / draft edit).
    /// Undo-restore of a brand-new message does *not* lock — the user had
    /// full From choice before Send, and undo must not shrink it.
    private var fixedMailboxAccountId: String? {
        let restore = request.restore
        let threaded = restore.map {
            $0.replyTo != nil || $0.replacingDraft != nil || $0.forward
        } ?? false
        return SendIdentityResolver.fixedMailboxAccountId(
            restoreAccountId: restore?.accountId,
            restoreIsThreaded: threaded,
            draftAccountId: editingDraft?.accountId,
            originalAccountId: original?.accountId)
    }

    /// From address we must re-apply when send-as identities load late
    /// (draft header or restored pending send). Empty when none.
    private var stickyFromEmail: String {
        if let r = request.restore { return r.effectiveFromEmail }
        if let draft = editingDraft {
            return MessageParser.emailAddress(draft.fromHeader)
        }
        return ""
    }

    private var availableFromIdentities: [SendIdentity] {
        SendIdentityResolver.sortedForMenu(
            store.fromIdentities(forMailbox: fixedMailboxAccountId))
    }

    private var fromTitleIdentities: [SendIdentity] {
        store.sendIdentities.isEmpty ? availableFromIdentities : store.sendIdentities
    }

    private var fromClosedLabel: String {
        if fromEmail.isEmpty { return "Select account" }
        if let identity = availableFromIdentities.first(where: matchesCurrentFrom) {
            return menuTitle(identity)
        }
        return fromEmail
    }

    private var fromIdentityBinding: Binding<String> {
        Binding(
            get: {
                availableFromIdentities.first(where: matchesCurrentFrom)?.id ?? ""
            },
            set: { newId in
                if let identity = availableFromIdentities.first(where: { $0.id == newId }) {
                    fromPickedByUser = true
                    selectFrom(identity)
                }
            }
        )
    }

    private func matchesCurrentFrom(_ identity: SendIdentity) -> Bool {
        identity.email.caseInsensitiveCompare(fromEmail) == .orderedSame
            && (fromAccountId.isEmpty
                || identity.accountId.caseInsensitiveCompare(fromAccountId) == .orderedSame)
    }

    private func menuTitle(_ identity: SendIdentity) -> String {
        SendIdentityResolver.menuTitle(identity, all: fromTitleIdentities)
    }

    private func selectFrom(_ identity: SendIdentity) {
        fromEmail = identity.email
        fromAccountId = identity.accountId
    }

    /// Pick a valid From identity for the current mode. When
    /// `preferCurrent` is true, keep the selection if it still appears in
    /// the available list (send-as refresh shouldn't clobber a user pick).
    /// Sticky draft/restore From wins over the mailbox primary so a late
    /// identity load doesn't rewrite a send-as draft to the primary.
    private func ensureFromSelection(preferCurrent: Bool = false) {
        let options = availableFromIdentities
        // Reply / forward: send from the own address the original reached
        // (To, Cc, or the Delivered-To chain for Bcc / list mail), as Gmail
        // does. Drafts and undo-restores keep their own From (sticky below).
        if stickyFromEmail.isEmpty, !fromPickedByUser,
           let replyIdentity = replyFromIdentity(in: options) {
            selectFrom(replyIdentity)
            return
        }
        if preferCurrent,
           let keep = options.first(where: {
               $0.email.caseInsensitiveCompare(fromEmail) == .orderedSame
                   && (fromAccountId.isEmpty
                       || $0.accountId.caseInsensitiveCompare(fromAccountId) == .orderedSame)
           }) {
            selectFrom(keep)
            return
        }
        // Draft / restore From may have been set optimistically before send-as
        // aliases were known — match it now that the list is complete.
        let sticky = stickyFromEmail
        if !sticky.isEmpty,
           let match = options.first(where: {
               $0.email.caseInsensitiveCompare(sticky) == .orderedSame
           }) {
            selectFrom(match)
            return
        }
        if let mailbox = fixedMailboxAccountId,
           let preferred = SendIdentityResolver.preferred(
            store.sendIdentities.isEmpty ? options : store.sendIdentities,
            in: mailbox) {
            selectFrom(preferred)
            return
        }
        // New compose from a `mailto:`: the mailbox that corresponds with
        // these recipients, when the store found one.
        if let preferred = request.preferredAccountId,
           let identity = SendIdentityResolver.preferred(
            store.sendIdentities.isEmpty ? options : store.sendIdentities,
            in: preferred) {
            selectFrom(identity)
            return
        }
        // New compose: active account's preferred identity, else first option.
        if let active = store.activeAccountId,
           let preferred = SendIdentityResolver.preferred(
            store.sendIdentities.isEmpty ? options : store.sendIdentities,
            in: active) {
            selectFrom(preferred)
            return
        }
        if let first = options.first {
            selectFrom(first)
        } else if let account = store.accounts.first {
            fromEmail = account.id
            fromAccountId = account.id
        }
    }

    /// Identity in `options` matching the address the original reached, in
    /// the original's own mailbox. Nil for a new compose.
    private func replyFromIdentity(in options: [SendIdentity]) -> SendIdentity? {
        guard let original, editingDraft == nil, request.restore == nil else { return nil }
        guard let email = DeliveredAddress.replyFromEmail(
            for: original, ownEmails: store.ownEmailAddresses) else { return nil }
        return options.first {
            $0.email.caseInsensitiveCompare(email) == .orderedSame
                && $0.accountId.caseInsensitiveCompare(original.accountId) == .orderedSame
        }
    }

    /// `.ai` also gates suggested replies and Help me write.
    private func composeToolVisible(_ item: ComposeToolbarItem) -> Bool {
        ComposeToolbarVisibility.isOffered(item, aiFeatures: AIFeatures.isEnabled)
            && ComposeToolbarVisibility.isVisible(item, hiddenRaw: composeToolbarHidden)
    }

    /// Visible tools in the stored order.
    private var toolbarItems: [ComposeToolbarItem] {
        ComposeToolbarVisibility.ordered(from: composeToolbarOrder).filter {
            composeToolVisible($0)
                // AI off with Encrypt on: the text would go to the provider in
                // cleartext (analysis 6.6).
                && ($0 != .ai || (!encryptsOutgoing && !holdsPlaintextForPGPDefault))
                // Plain text mode has no formatting, as Gmail hides "Aa".
                // shortcut: ⌘B and typed Markdown still mark the text; the
                // send strips them (`Markdown.sentPlainText`).
                && !(plainTextMode && $0.isFormat)
        }
    }

    /// The first `shown` tools, then "⋮" with the rest and Gmail's options.
    private func toolbarCluster(shown: Int) -> some View {
        let items = toolbarItems
        return HStack(spacing: 2) {
            ForEach(Array(items.prefix(shown).enumerated()), id: \.element) { index, item in
                // A hairline where character styles meet block markers.
                if index > 0, item.isFormat, items[index - 1].isFormat,
                   item.isStructure != items[index - 1].isStructure {
                    Divider().frame(height: 12)
                }
                toolButton(item)
            }
            Menu {
                ForEach(items.suffix(from: shown)) { item in
                    Button { runTool(item) } label: { Label(item.title, systemImage: item.systemImage) }
                }
                if shown < items.count { Divider() }
                moreOptionsItems
            } label: {
                Image(systemName: "ellipsis")
                    .rotationEffect(.degrees(90))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.primary.opacity(0.7))
                    .frame(width: 24, height: 22)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden)
            .tint(Color.primary.opacity(0.7))
            .fixedSize()
            .hoverCircle(diameter: 26).pmPointingHandCursor()
            .help("More options")
            .accessibilityLabel("More options")
            .accessibilityIdentifier("compose.moreTools")
        }
        .fixedSize()
    }

    /// Gmail's "More options", below the tools that did not fit.
    @ViewBuilder
    private var moreOptionsItems: some View {
        Toggle(isOn: Binding(get: { defaultFullScreen }, set: { on in
            defaultFullScreen = on
            // Gmail switches the open message too.
            store.composeFullScreen = on
        })) {
            Label("Default to full screen", systemImage: "arrow.up.left.and.arrow.down.right")
        }
        Toggle(isOn: Binding(get: { plainTextMode }, set: setPlainTextMode)) {
            Label("Plain text mode", systemImage: "textformat")
        }
        Divider()
        Button(action: printDraft) { Label("Print", systemImage: "printer") }
        Button { formatTarget.checkSpelling?() } label: {
            Label("Spell check", systemImage: "textformat.abc.dottedunderline")
        }
        Divider()
        Menu {
            let labels = store.userLabels(forAccount: fromAccountId)
            if labels.isEmpty { Text("No labels") }
            ForEach(labels) { label in
                Toggle(label.name, isOn: Binding(
                    get: { sendLabelIds.contains(label.gmailLabelId) },
                    set: { on in
                        sendLabelIds.removeAll { $0 == label.gmailLabelId }
                        if on { sendLabelIds.append(label.gmailLabelId) }
                    }))
            }
        } label: { Label("Label", systemImage: "tag") }
        // DreaMail's templates are its snippets.
        Menu {
            let snippets = store.allSnippets.filter { $0.isAvailable(for: fromAccountId) }
            if snippets.isEmpty { Text("No snippets yet") }
            ForEach(snippets) { snippet in
                Button(snippet.name) { insertSnippet(snippet) }
            }
            Divider()
            Button("Save draft as snippet", action: saveCurrentAsSnippet)
        } label: { Label("Templates", systemImage: "doc.text") }
        // Calendar alone, not Gemini as in Gmail (DEC-188).
        if offersHelpMeSchedule {
            Divider()
            Button(action: openHelpMeSchedule) {
                Label("Help me schedule", systemImage: "calendar.badge.clock")
            }
        }
    }

    /// Gmail's "Send + archive" button, in a reply only, when Settings →
    /// General → "Send and Archive" shows it (off, as Gmail's default).
    private var offersSendAndArchive: Bool {
        showSendAndArchive && request.replyTo != nil && !request.forward
    }

    /// Send + archive (filled) then the Send split button, outlined next to
    /// it as Gmail draws them; Send alone is filled.
    private var sendCluster: some View {
        let outlined = offersSendAndArchive
        let fill = AnyShapeStyle(outlined ? AnyShapeStyle(Color.clear) : AnyShapeStyle(.accentFill))
        let ink = outlined ? AnyShapeStyle(.accentForeground) : AnyShapeStyle(.onAccentFill)
        func half(leading: Bool) -> UnevenRoundedRectangle {
            UnevenRoundedRectangle(topLeadingRadius: leading ? 6 : 0, bottomLeadingRadius: leading ? 6 : 0,
                                   bottomTrailingRadius: leading ? 0 : 6, topTrailingRadius: leading ? 0 : 6)
        }
        return HStack(spacing: 8) {
            if outlined {
                Button {
                    archivesOnSend = true
                    send()
                } label: {
                    HStack(spacing: 4) {
                        Text("Send +")
                        Image(systemName: "archivebox")
                    }
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.onAccentFill)
                    .padding(.horizontal, 12)
                    .frame(height: ComposeDraftStatusLayout.rowHeight)
                    .background(RoundedRectangle(cornerRadius: 6).fill(.accentFill))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .appShortcut(.sendAndArchive)
                .help("Send and archive", shortcut: .sendAndArchive)
                .accessibilityLabel("Send and archive")
                .accessibilityIdentifier("compose.sendAndArchive")
            }
            // Split send button: Send now | Schedule send menu.
            HStack(spacing: 1) {
                Button {
                    archivesOnSend = false
                    send()
                } label: {
                    Text("Send")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(ink)
                        .padding(.horizontal, 12)
                        .frame(height: ComposeDraftStatusLayout.rowHeight)
                        .background(half(leading: true).fill(fill))
                        .overlay { if outlined { half(leading: true).stroke(.accentFill) } }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                // Never compress to "Se…" when the footer gets crowded.
                .fixedSize()
                .appShortcut(.commandReturn)
                .help("Send", shortcut: .commandReturn)
                .accessibilityIdentifier("compose.send")

                // A native menu, as Gmail's (the owner asked for a menu): a
                // popover can fail to present from the docked card's edge.
                Button {
                    showScheduleMenu()
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(ink)
                        .padding(.horizontal, 7)
                        .frame(height: ComposeDraftStatusLayout.rowHeight)
                        .background(half(leading: false).fill(fill))
                        .overlay { if outlined { half(leading: false).stroke(.accentFill) } }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .fixedSize()
                .background(SignatureMenuAnchorView(anchor: scheduleMenuAnchor))
                .help("Schedule send")
                .accessibilityLabel("Schedule send")
                .accessibilityIdentifier("compose.scheduleSend")
            }
        }
        .disabled(didFinish)
        .opacity(cannotSend ? 0.5 : 1)
        .disabled(cannotSend)
    }

    /// Gmail's Schedule send menu: the zone, the presets with their date on
    /// the right, then "Pick date & time".
    private func showScheduleMenu() {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(.sectionHeader(title: "Schedule send"))
        let zone = NSMenuItem(title: SendSchedule.timeZoneName(), action: nil, keyEquivalent: "")
        zone.isEnabled = false
        menu.addItem(zone)
        menu.addItem(.separator())
        let tab = NSMutableParagraphStyle()
        tab.tabStops = [NSTextTab(textAlignment: .right, location: 280)]
        for row in SendSchedule.presets() {
            let item = ClosureMenuItem(title: row.preset.title, checked: false) {
                scheduleSend(at: row.date)
            }
            let title = NSMutableAttributedString(string: row.preset.title + "\t",
                                                  attributes: [.paragraphStyle: tab])
            title.append(NSAttributedString(string: SendSchedule.menuDate(row.date), attributes: [
                .paragraphStyle: tab, .foregroundColor: NSColor.secondaryLabelColor]))
            item.attributedTitle = title
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let pick = ClosureMenuItem(title: "Pick date & time", checked: false) { accessory = .schedule }
        pick.image = NSImage(systemSymbolName: "calendar", accessibilityDescription: nil)
        menu.addItem(pick)
        popUp(menu, from: scheduleMenuAnchor)
    }

    /// Opens `menu` under its button, or at the pointer when the button is gone.
    private func popUp(_ menu: NSMenu, from anchor: SignatureMenuAnchor) {
        if let view = anchor.view, view.window != nil {
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -2), in: view)
        } else {
            menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        }
    }

    /// Plain text mode on strips the formatting, after Gmail's warning when
    /// some would be lost; off only turns the tools back on.
    private func setPlainTextMode(_ on: Bool) {
        guard on else { plainTextMode = false; return }
        // A card has formatting: Gmail's warning first (`convertToPlainText`).
        if meeting == nil, Markdown.sentPlainText(body_, emphasis: "") == body_ {
            plainTextMode = true
        } else {
            confirmPlainText = true
        }
    }

    private func convertToPlainText() {
        // Plain text has no card: its text form, as Gmail's "T".
        meetingToText()
        let stripped = Markdown.sentPlainText(body_, emphasis: "")
        if formatTarget.replaceText?(stripped, 0) != true { setBody(stripped, caretUTF16: 0) }
        plainTextMode = true
    }

    /// "⋮" → Print: the message as it stands, through the reading pane's printer.
    private func printDraft() {
        let header = MessagePrint.headerHTML(
            subject: subject, from: fromEmail, to: toTokens.joined(separator: ", "),
            cc: ccTokens.joined(separator: ", "), date: Date())
        let content: MessagePrint.Body = plainTextMode
            ? .text(Markdown.sentPlainText(body_, emphasis: ""))
            : .html(Markdown.toHTML(MeetingProposal.inserting(meeting, into: body_)))
        MessagePrinter.print(
            document: MessagePrint.document(header: header, body: content, allowRemoteImages: false),
            allowRemoteImages: false, jobTitle: subject.isEmpty ? "New Message" : subject,
            window: NSApp.keyWindow)
    }

    private func runTool(_ item: ComposeToolbarItem) {
        switch item {
        case .attach: accessory = .files
        case .link: openLinkSheet()
        case .drive: runDrive(.picker)
        case .signature: showSignatureMenu()
        case .snippets: withAnimation(.easeOut(duration: 0.12)) { accessory = accessory == .snippets ? nil : .snippets }
        case .ai: toggleHelpMeWrite()
        default: if let action = item.formatAction { formatTarget.run(action) }
        }
    }

    private func toggleHelpMeWrite() {
        helpMeWriteShown.toggle()
        helpMeWriteFocused = helpMeWriteShown
        if !helpMeWriteShown { stopAIProposal() }
    }

    @ViewBuilder
    private func toolButton(_ item: ComposeToolbarItem) -> some View {
        switch item {
        case .attach, .link:
            // Roomier cell than the format strip so the chain glyph isn't
            // clipped on its left bearing.
            footerButton(item) { runTool(item) }
        case .drive:
            footerButton(item) { runTool(item) }
                .accessibilityIdentifier("compose.drive")
        case .signature:
            signatureMenu
        case .snippets:
            snippetsButton
        case .ai:
            footerButton(drafting ? "hourglass" : item.systemImage, help: item.help, label: item.title) {
                runTool(item)
            }
            .accessibilityIdentifier("compose.ai")
        default:
            footerButton(item) { runTool(item) }
                .accessibilityIdentifier("composeFormat.\(item.rawValue)")
        }
    }

    private var snippetsButton: some View {
        Button { runTool(.snippets) } label: {
            HStack(spacing: 4) {
                Image(systemName: ComposeToolbarItem.snippets.systemImage)
                Text("Snippets")
                    .font(.system(size: 12))
                    .lineLimit(1)
            }
            .foregroundStyle(accessory == .snippets ? AnyShapeStyle(.accentForeground) : AnyShapeStyle(Color.primary.opacity(0.7)))
            .padding(.horizontal, 6).frame(height: 22)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Same as Send: never wrap/compress when "Draft saved" appears.
        .fixedSize()
        .hoverCircle(diameter: 22, fitsContent: true).pmPointingHandCursor()
        .appShortcut(.snippets)
        .help(ComposeToolbarItem.snippets.help)
        .accessibilityLabel(ComposeToolbarItem.snippets.title)
    }

    private func footerButton(_ item: ComposeToolbarItem,
                              action: @escaping () -> Void) -> some View {
        footerButton(item.systemImage, help: item.help, label: item.title, action: action)
    }

    private func footerButton(_ icon: String, help: String, label: String? = nil,
                              action: @escaping () -> Void) -> some View {
        // VoiceOver label is the bare action name; hover tooltip keeps the shortcut.
        let a11y = label ?? (help.split(separator: " (").first.map(String.init) ?? help)
        return Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.primary.opacity(0.7))
                // Fixed cell so the chain/paperclip glyphs aren't clipped on the
                // left bearing (the original "link button is cut off" report).
                .frame(width: 24, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverCircle(diameter: 26).pmPointingHandCursor()
        .help(help)
        .accessibilityLabel(a11y)
    }

    private func prefill() {
        // Undone send: restore exactly what was about to go out.
        if let r = request.restore {
            fromAccountId = r.accountId
            fromEmail = r.effectiveFromEmail
            toTokens = MessageParser.splitAddresses(r.to).filter { $0.contains("@") }
            ccTokens = MessageParser.splitAddresses(r.cc).filter { $0.contains("@") }
            if !ccTokens.isEmpty { showCc = true }
            bccTokens = MessageParser.splitAddresses(r.bcc).filter { $0.contains("@") }
            if !bccTokens.isEmpty { showBcc = true }
            subject = r.subject
            let restored = MeetingProposal.extract(from: r.body)
            setBody(restored.body, caretUTF16: 0)
            meeting = restored.proposal
            restoredAttachments = r.attachments
            sendLabelIds = r.labelIds
            // As it was sent or scheduled (the mode is kept for the next ones too).
            plainTextMode = r.plainText
            // A signed or encrypted message brought back is protected the
            // same way again when resent: Sign as it was on undo, on for a
            // scheduled encrypted row (Encrypt turns Sign on).
            signOn = PGPFeatures.isEnabled && r.rawMessage != nil && (r.rawMessageSigned ?? true)
            encryptOn = PGPFeatures.isEnabled
                && r.rawMessage.map(PGPComposeEncryption.isEncrypted(raw:)) == true
            // An encrypted draft reopens with Encrypt on, and Sign as it was.
            if PGPFeatures.isEnabled, let local = request.encryptedDraft {
                encryptOn = true
                signOn = local.signed
            }
            initialBody = ""   // an undone send always counts as content
            focusBody()
            return
        }

        // Editing an existing Gmail draft: load its fields verbatim.
        if let draft = editingDraft {
            fromAccountId = draft.accountId
            // Stick the draft's From immediately (even if send-as isn't loaded
            // yet). When identities arrive, ensureFromSelection re-matches via
            // stickyFromEmail instead of silently swapping to the primary.
            let draftFrom = MessageParser.emailAddress(draft.fromHeader)
            if !draftFrom.isEmpty {
                fromEmail = draftFrom
                if let match = store.fromIdentities(forMailbox: draft.accountId)
                    .first(where: { $0.email.caseInsensitiveCompare(draftFrom) == .orderedSame }) {
                    selectFrom(match)
                }
            } else {
                ensureFromSelection()
            }
            toTokens = DraftRecipients.chips(draft.toHeader)
            ccTokens = DraftRecipients.chips(draft.ccHeader)
            if !ccTokens.isEmpty { showCc = true }
            bccTokens = DraftRecipients.chips(draft.bccHeader)
            if !bccTokens.isEmpty { showBcc = true }
            subject = draft.subject
            let saved = MeetingProposal.extract(from: draft.bodyText)
            setBody(saved.body, caretUTF16: 0)
            meeting = saved.proposal
            initialBody = ""   // a draft always counts as content
            // The draft's files come back as chips — re-saving keeps them.
            prefillAttachments(of: draft)
            focusBody()
            return
        }

        // Reply/forward: only identities for the mailbox that holds the
        // message. New mail: active account (or first) preferred identity.
        ensureFromSelection()
        defer {
            // Prefill (reply recipients, "Re:" subject, quote) isn't authored content.
            initialSubject = subject
            initialRecipients = toTokens + ccTokens + bccTokens
        }
        // Forward as attachment: new mail, To empty (focus stays on To).
        if original == nil, !request.attachedMessages.isEmpty {
            subject = ForwardAsAttachment.subject(for: request.attachedMessages)
            prefillAttachedMessages(request.attachedMessages)
            return
        }
        // New mail prefill: header click ("email to X") or system `mailto:`.
        if original == nil,
           request.prefillTo != nil
            || request.prefillCc != nil
            || request.prefillBcc != nil
            || request.prefillSubject != nil
            || request.prefillBody != nil {
            if let to = request.prefillTo {
                toTokens = MessageParser.splitAddresses(to)
                    .map { MessageParser.emailAddress($0) }
                    .filter { $0.contains("@") }
            }
            if let cc = request.prefillCc {
                ccTokens = MessageParser.splitAddresses(cc)
                    .map { MessageParser.emailAddress($0) }
                    .filter { $0.contains("@") }
                if !ccTokens.isEmpty { showCc = true }
            }
            if let bcc = request.prefillBcc {
                bccTokens = MessageParser.splitAddresses(bcc)
                    .map { MessageParser.emailAddress($0) }
                    .filter { $0.contains("@") }
                if !bccTokens.isEmpty { showBcc = true }
            }
            if let s = request.prefillSubject { subject = s }
            if let b = request.prefillBody {
                setBody(b, caretUTF16: 0)
                // Prefill is not author-typed dirty content for discard prompts.
                initialBody = b
            }
            focusBody()
            return
        }
        guard let original else { return }
        let ownAddresses = store.ownEmailAddresses
        // Replying to or forwarding an encrypted message: encrypted too,
        // and Sign as turning Encrypt on sets it (analysis 5.1).
        if encryptedOriginal {
            encryptOn = true
            signFollowsInheritedEncrypt = true
        }

        if request.forward {
            let subj = original.subject
            subject = subj.lowercased().hasPrefix("fwd:") ? subj : "Fwd: \(subj)"
            // Gmail-style forwarded block(s) instead of "> " quoting. Kept
            // verbatim and collapsed behind the "…" button: the send path
            // recomputes this package, and an untouched one lets the send
            // carry original HTML alongside the plain text. Editor starts
            // empty (cursor at top); focus stays on To. Still a *new*
            // conversation — no threadId / In-Reply-To on send.
            // Forwards carry the source attachment(s) (Gmail does the same).
            // They arrive async; Send holds until they're in. Encrypted
            // messages among them give their decrypted text and files
            // (`prefillForward`).
            prefillForward(from: quoteSources)
            return
        } else {
            // Reply-To, own-message, and Reply All rules: ReplyRecipients.
            let recipients = ReplyRecipients.compute(
                for: original, ownAddresses: ownAddresses, replyAll: request.replyAll)
            toTokens = recipients.to
            if request.replyAll {
                ccTokens = recipients.cc
                if !ccTokens.isEmpty { showCc = true }
            }
            let subj = original.subject
            subject = subj.lowercased().hasPrefix("re:") ? subj : "Re: \(subj)"
        }

        // Quote the previous message so the context travels with the draft —
        // collapsed behind the "…" button so the editor starts empty and the
        // cursor lands at the top. Shape must match ReplyComposer.plainQuote
        // exactly so send can upgrade to Gmail-style HTML when untouched.
        prefillQuote(from: [original])
        if let b = request.prefillBody {
            setBody(b, caretUTF16: (b as NSString).length)
            initialBody = b
        }
        // Tone once per compose — greeting ghost re-reads this on each keystroke.
        let body = MessageParser.replyQuotableText(
            text: original.bodyText, html: original.bodyHTML)
        greetingTone = GreetingAutocomplete.tone(ofPreviousBody: body)
        greetingLanguage = GreetingAutocomplete.language(ofPreviousBody: body)
        focusBody()
    }

    /// The message(s) a reply or forward quotes: the original, or for
    /// Forward all the conversation's messages, oldest first, without
    /// DRAFT-labeled rows so unsent text never leaves the box.
    private var quoteSources: [Message] {
        guard let original else { return [] }
        guard request.forward && request.forwardAll else { return [original] }
        let thread = ForwardComposer.forwardableMessages(store.messages(inThread: original.threadId))
        // Fall back to the single message if nothing else is left.
        return thread.isEmpty ? [original] : thread
    }

    /// The quote of a reply. An encrypted original is quoted from its
    /// decrypted text (analysis 6.6), never from Gmail's copy, which holds
    /// the ciphertext: the text the reading pane shows, or decrypted now
    /// while Send waits. One that doesn't decrypt is left out, said so.
    private func prefillQuote(from sources: [Message]) {
        var texts: [String: String] = [:]
        var missing: [Message] = []
        for message in sources where store.openPGP.isEncryptedOriginal(message) {
            if let text = store.openPGP.cachedQuoteText(for: message) {
                texts[message.id] = text
            } else {
                missing.append(message)
            }
        }
        guard !missing.isEmpty else {
            setPrefilledQuote(from: sources, texts: texts)
            return
        }
        decryptingQuote = true
        let center = store.openPGP
        let (known, undecrypted) = (texts, missing)
        Task { @MainActor in
            var found = known
            for message in undecrypted {
                let client = store.client(for: message.accountId)
                if let decrypted = await center.decryptedOriginal(
                    message, withAttachments: false, fetchRaw: { try await client.getRawMessage(id: $0) }) {
                    found[message.id] = decrypted.text ?? ""
                }
            }
            decryptingQuote = false
            // Encrypt turned off meanwhile, or the card finished: nothing
            // decrypted goes in.
            guard encryptsOutgoing, !didFinish else { return }
            if found.count < known.count + undecrypted.count { error = PGPReplyQuote.quoteLeftOut }
            guard quotedTail.isEmpty, quoteStartInBody == nil else { return }
            setPrefilledQuote(from: sources, texts: found)
        }
    }

    /// A forward's quote and files, with one decryption per encrypted
    /// message among `sources`: its decrypted text and the files inside it
    /// (marked `fromEncryptedOriginal`), never Gmail's encrypted parts.
    /// The quote waits for the decryption only when the reading pane had
    /// no text for it.
    private func prefillForward(from sources: [Message]) {
        let center = store.openPGP
        var texts: [String: String] = [:]
        for message in sources where center.isEncryptedOriginal(message) {
            if let text = center.cachedQuoteText(for: message) { texts[message.id] = text }
        }
        let quoteKnown = sources.allSatisfy { !center.isEncryptedOriginal($0) || texts[$0.id] != nil }
        if quoteKnown { setPrefilledQuote(from: sources, texts: texts) }
        let loading = sources.filter { !store.attachments(for: $0.id).isEmpty || center.isEncryptedOriginal($0) }
        guard !loading.isEmpty else { return }
        loadingAttachments = true
        decryptingQuote = !quoteKnown
        let known = texts
        Task { @MainActor in
            var found = known
            var collected: [MIMEBuilder.Attachment] = []
            var lastError: String?
            var (undecrypted, omitted) = (0, 0)
            for message in loading {
                guard center.isEncryptedOriginal(message) else {
                    do {
                        collected.append(contentsOf: try await store.loadAttachments(for: message))
                    } catch {
                        lastError = error.localizedDescription
                    }
                    continue
                }
                let client = store.client(for: message.accountId)
                guard let decrypted = await center.decryptedOriginal(
                    message, withAttachments: true, fetchRaw: { try await client.getRawMessage(id: $0) }) else {
                    undecrypted += 1
                    continue
                }
                if found[message.id] == nil { found[message.id] = decrypted.text ?? "" }
                collected.append(contentsOf: decrypted.attachments)
                omitted += decrypted.omittedAttachments
            }
            // Encrypt turned off meanwhile, or the card finished: nothing
            // decrypted comes in.
            let keepsDecrypted = encryptsOutgoing && !didFinish
            let kept = keepsDecrypted ? collected : collected.filter { $0.fromEncryptedOriginal != true }
            restoredAttachments.append(contentsOf: kept)
            prefilledAttachmentNames = restoredAttachments.map(\.filename)
            loadingAttachments = false
            decryptingQuote = false
            if undecrypted > 0 {
                error = PGPReplyQuote.forwardLeftOut
            } else if omitted > 0 {
                error = PGPReplyQuote.attachmentsOmitted(omitted)
            } else if let lastError {
                error = collected.isEmpty
                    ? "Couldn't load the attachments: \(lastError)"
                    : "Some attachments couldn't be loaded: \(lastError)"
            }
            guard keepsDecrypted, !quoteKnown, quotedTail.isEmpty, quoteStartInBody == nil else { return }
            setPrefilledQuote(from: sources, texts: found)
        }
    }

    /// Puts the quote of `sources` in, and remembers it as decrypted when
    /// an encrypted message is among them.
    private func setPrefilledQuote(from sources: [Message], texts: [String: String]) {
        let center = store.openPGP
        let quote = PGPReplyQuote.quote(of: sources, texts: texts, forward: request.forward,
                                        isEncrypted: { center.isEncryptedOriginal($0) })
        quotedTail = quote
        if sources.contains(where: { center.isEncryptedOriginal($0) }) { decryptedQuote = quote }
    }

    // MARK: - Signature

    /// Replies and forwards use the reply default, new mail the other. A
    /// reopened draft counts as a reply or forward when it is threaded or
    /// carries a forwarded block.
    private var signatureUse: SignatureUse {
        if let r = request.restore {
            return r.replyTo != nil || r.forward ? .reply : .newMessage
        }
        if let draft = editingDraft {
            return .forDraft(referencesHeader: draft.referencesHeader, body: draft.bodyText)
        }
        return original != nil ? .reply : .newMessage
    }

    /// A draft or undone send keeps the signature it has until the user
    /// picks another sender; new mail, replies and forwards follow From.
    private var signatureFollowsSender: Bool {
        (request.restore == nil && editingDraft == nil) || fromPickedByUser
    }

    private var senderSignatures: [SignatureRecord] {
        store.signatureBook.signatures(for: fromAccountId)
    }

    /// The text above any quote, where the signature sits.
    private var signatureHead: String {
        String(body_[..<(quoteStartInBody ?? body_.endIndex)])
    }

    /// After prefill: the sender's default for a new message, reply or
    /// forward; for a body opened again, recognise the signature it ends with.
    private func startSignature() {
        // Signatures changed in Gmail arrive for the next window (throttled).
        if !fromAccountId.isEmpty { store.refreshGmailSignaturesIfDue(accountId: fromAccountId) }
        if signatureFollowsSender {
            signatureState.accountId = fromAccountId.isEmpty ? nil : fromAccountId
            applyDefaultSignature()
        } else {
            // The style it was saved with: kept beside an undone, scheduled or
            // Outbox body, recorded in a Gmail draft's HTML; none for a draft
            // from an earlier build or Gmail web.
            let style = request.restore?.signatureStyle
                ?? ComposeSignature.markedStyle(in: editingDraft?.bodyHTML) ?? .legacy
            // Every account's signatures: a draft moved to another sender
            // keeps a signature DreaMail can still swap (one signature).
            let restored = ComposeSignatureState.restored(
                head: signatureHead, among: store.signatureBook.signatures,
                accountId: fromAccountId.isEmpty ? nil : fromAccountId, style: style,
                draftHTML: request.restore == nil ? editingDraft?.bodyHTML : nil)
            signatureState = restored.state
            writeSignatureHead(restored.head, state: restored.state)
        }
    }

    /// The sender's default replaces the inserted signature. A signature the
    /// user edited stays: silently for another address of the same account,
    /// with a question when the sender is another account.
    private func applyDefaultSignature() {
        guard signatureFollowsSender, !didFinish, !fromAccountId.isEmpty, !fromEmail.isEmpty
        else { return }
        let signature = store.defaultSignature(use: signatureUse, accountId: fromAccountId,
                                               email: fromEmail)
        var state = signatureState
        let outcome = state.senderChanged(to: signature, accountId: fromAccountId,
                                          head: signatureHead)
        signatureState = state
        switch outcome {
        case .replaced(let head):
            signatureConflict = nil
            writeSignatureHead(head, state: state)
        case .unchanged:
            signatureConflict = nil
        case .needsDecision:
            signatureConflict = SignatureConflict(accountId: fromAccountId, signature: signature)
        }
    }

    /// The compose signature menu: another signature, or none. Only text
    /// DreaMail inserted, or a stored signature word for word, is replaced.
    private func chooseSignature(_ signature: SignatureRecord?) {
        var state = signatureState
        var known = store.signatureBook.signatures(for: fromAccountId).map(\.body)
        if let owner = state.accountId,
           owner.caseInsensitiveCompare(fromAccountId) != .orderedSame {
            known += store.signatureBook.signatures(for: owner).map(\.body)
        }
        let head = state.choose(signature, in: signatureHead, known: known)
        signatureState = state
        signatureConflict = nil
        writeSignatureHead(head, state: state)
    }

    /// "Edit signature as text": the rendered signature becomes its text in
    /// the editor, sent as typed from then on.
    private func editSignatureAsText() {
        var state = signatureState
        guard let head = state.editAsText(shownRichSignature, in: signatureHead) else { return }
        signatureState = state
        signatureConflict = nil
        writeSignatureHead(head, state: state)
    }

    /// The answer to the notice about another account's signature.
    private func resolveSignatureConflict(replace: Bool) {
        guard let conflict = signatureConflict else { return }
        signatureConflict = nil
        var state = signatureState
        if replace {
            let head = state.resolveReplacing(with: conflict.signature,
                                              accountId: conflict.accountId, head: signatureHead)
            signatureState = state
            writeSignatureHead(head, state: state)
        } else {
            state.resolveKeeping(accountId: conflict.accountId)
            signatureState = state
        }
    }

    /// Writes a new head back above the quote as one undoable edit in the
    /// editor (⌘Z restores the text), keeping the caret above the
    /// signature. A body still equal to its prefill stays "untouched" for
    /// the discard and autosave rules.
    private func writeSignatureHead(_ next: String, state: ComposeSignatureState) {
        let end = quoteStartInBody ?? body_.endIndex
        guard next != String(body_[..<end]) else { return }
        let untouched = ComposePrefillBaseline.isUntouched(body: body_, initial: initialBody)
        let body = next + String(body_[end...])
        var caretLimit = (next as NSString).length
        if let block = state.block, let range = ComposeSignature.intactRange(of: block, in: next) {
            caretLimit = NSRange(range, in: next).location
        }
        let caret = min(bodyCaretUTF16, caretLimit)
        // Before the editor exists (prefill), a plain write is enough.
        _ = formatTarget.replaceText?(body, caret)
        setBody(body, caretUTF16: caret)
        if untouched { initialBody = body }
    }

    /// What the menu marks as chosen, read from the body as it is now.
    private var signatureSelection: ComposeSignatureState.Selection {
        signatureState.selection(in: signatureHead)
    }

    /// Gmail's signature menu (`ComposeSignatureMenu`): a checked row is the
    /// signature in the body now; choosing one swaps it in at once (⌘Z
    /// undoes), "No signature" takes it out. Text the user typed stays.
    /// A pen button that pops up a native menu: a SwiftUI `Menu` gives no
    /// event when it opens and does not carry its accessibility identifier.
    /// Opening it also refreshes the account's signatures from Gmail
    /// (throttled; the result shows the next time).
    private var signatureMenu: some View {
        Button {
            showSignatureMenu()
        } label: {
            Image(systemName: ComposeToolbarItem.signature.systemImage)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.primary.opacity(0.7))
                .frame(width: 24, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverCircle(diameter: 26).pmPointingHandCursor()
        .background(SignatureMenuAnchorView(anchor: signatureMenuAnchor))
        .fixedSize()
        .help(ComposeToolbarItem.signature.help)
        .accessibilityLabel(ComposeToolbarItem.signature.help)
        .accessibilityIdentifier("compose.signature")
    }

    private func showSignatureMenu() {
        if !fromAccountId.isEmpty { store.refreshGmailSignaturesIfDue(accountId: fromAccountId) }
        let menu = NSMenu()
        menu.autoenablesItems = false
        for row in ComposeSignatureMenu.rows(signatures: senderSignatures,
                                             selection: signatureSelection,
                                             richShown: shownRichSignature != nil) {
            switch row {
            case .manage:
                menu.addItem(ClosureMenuItem(title: "Manage signatures", checked: false) {
                    SignatureSettings.open(accountId: fromAccountId)
                    openSettings()
                })
            case .divider:
                menu.addItem(.separator())
            case .none(let checked):
                menu.addItem(ClosureMenuItem(title: "No signature", checked: checked) {
                    chooseSignature(nil)
                })
            case .signature(let id, let name, let checked):
                let signatures = senderSignatures
                menu.addItem(ClosureMenuItem(title: name, checked: checked) {
                    chooseSignature(signatures.first { $0.id == id })
                })
            case .editAsText:
                menu.addItem(ClosureMenuItem(title: "Edit signature as text", checked: false) {
                    editSignatureAsText()
                })
            }
        }
        popUp(menu, from: signatureMenuAnchor)
    }

    /// The Gmail signature compose shows rendered, while it exists and keeps
    /// its look (deleted or edited in Settings meanwhile: none).
    private var shownRichSignature: SignatureRecord? {
        guard let id = signatureState.richSignatureId else { return nil }
        let owner = signatureState.accountId ?? fromAccountId
        let signature = store.signatureBook.signatures(for: owner).first { $0.id == id }
        return ComposeSignature.richHTML(of: signature) == nil ? nil : signature
    }

    /// A Gmail signature, shown once and as it is sent: read-only, in the
    /// sandboxed view of `SignaturePreview` (no script, nothing remote, links
    /// do nothing). "Edit signature as text" in the pen menu turns it into
    /// text in the editor.
    @ViewBuilder
    private var richSignatureBlock: some View {
        if let html = ComposeSignature.richHTML(of: shownRichSignature) {
            let block = ComposeSignature.htmlBlock(innerHTML: html)
            ComposeSignatureBlock(html: block,
                                  text: ComposeSignature.normalizedBody(shownRichSignature?.body ?? ""))
                // A new signature measures afresh.
                .id(block)
                .padding(.bottom, 8)
        }
    }

    /// Shown when From moved to another account and the body still ends
    /// with a signature DreaMail cannot swap (edited, or not a stored one).
    @ViewBuilder
    private var signatureConflictNotice: some View {
        if let conflict = signatureConflict {
            HStack(spacing: 8) {
                Image(systemName: "signature").foregroundStyle(.secondary)
                Text("This message ends with a signature written for another account.")
                    .font(.system(size: 12))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if let signature = conflict.signature {
                    Button("Replace with “\(signature.name)”") { resolveSignatureConflict(replace: true) }
                } else {
                    Button("Remove") { resolveSignatureConflict(replace: true) }
                }
                Button("Keep") { resolveSignatureConflict(replace: false) }
            }
            .controlSize(.small)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.5)))
            .padding(.bottom, 6)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("compose.signatureConflict")
        }
    }

    private func forwardContextLabel(from original: Message) -> String {
        if request.forward {
            let who = MessageParser.displayName(fromHeader: original.fromHeader)
            let head = request.forwardAll
                ? "Forwarding conversation"
                : "Forwarding message from \(who)"
            return "\(head) · Starts a new conversation"
        }
        return "Replying to \(MessageParser.displayName(fromHeader: original.fromHeader))"
    }

    /// Pulls attachments from one or more messages (forwarded original(s),
    /// or a draft being reopened) into the card as removable chips. They
    /// arrive async; Send holds until the download finishes, and they don't
    /// count as authored content for the save-on-close heuristic.
    private func prefillAttachments(of messages: [Message]) {
        let sources = messages.filter { !store.attachments(for: $0.id).isEmpty }
        guard !sources.isEmpty else { return }
        loadingAttachments = true
        Task {
            var collected: [MIMEBuilder.Attachment] = []
            var lastError: String?
            for message in sources {
                do {
                    collected.append(contentsOf: try await store.loadAttachments(for: message))
                } catch {
                    lastError = error.localizedDescription
                }
            }
            await MainActor.run {
                // A Gmail draft encrypted by another client is decrypted by
                // `MailStore.loadAttachments`: its files come in only while
                // Encrypt is on, never into a save to Gmail.
                let kept = encryptsOutgoing ? collected : collected.filter { $0.fromEncryptedOriginal != true }
                restoredAttachments.append(contentsOf: kept)
                prefilledAttachmentNames = restoredAttachments.map(\.filename)
                // Surface partial failures too — a 5-message Forward all with
                // one bad attachment should not look like a clean success.
                if let lastError {
                    self.error = collected.isEmpty
                        ? "Couldn't load the attachments: \(lastError)"
                        : "Some attachments couldn't be loaded: \(lastError)"
                }
                loadingAttachments = false
            }
        }
    }

    private func prefillAttachments(of message: Message) {
        prefillAttachments(of: [message])
    }

    /// Forward as attachment: each message's raw original (`format=raw`),
    /// as received (an encrypted one stays ciphertext), as an .eml chip.
    /// Fetched async like a forward's files; Send holds until they are in.
    private func prefillAttachedMessages(_ messages: [Message]) {
        loadingAttachments = true
        Task { @MainActor in
            var collected: [MIMEBuilder.Attachment] = []
            var lastError: String?
            for message in messages {
                do {
                    let raw = try await store.originalMessage(message)
                    collected.append(ForwardAsAttachment.attachment(raw: raw, subject: message.subject))
                } catch {
                    lastError = error.localizedDescription
                }
            }
            restoredAttachments.append(contentsOf: collected)
            prefilledAttachmentNames = restoredAttachments.map(\.filename)
            loadingAttachments = false
            if let lastError {
                self.error = collected.isEmpty
                    ? "Couldn't attach the messages: \(lastError)"
                    : "Some messages couldn't be attached: \(lastError)"
            } else if let notice = ForwardAsAttachment.sizeNotice(collected) {
                self.error = notice
            }
        }
    }

    // MARK: - Suggested replies

    /// Replies only (no forwards, reopened drafts, or undo-send restores),
    /// gated on the same Settings visibility as the other AI compose tools.
    private var suggestionsEligible: Bool {
        replyTo != nil && !request.forward && editingDraft == nil
            && request.restore == nil
            && suggestRepliesEnabled
            && composeToolVisible(.ai)
            && !encryptsOutgoing
    }

    private var authoredHeadIsEmpty: Bool {
        String(body_[..<authoredHeadEnd])
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var suggestionsStripVisible: Bool {
        suggestionsEligible && !slashActive
            && authoredHeadIsEmpty
            && (suggestions.loading || !suggestions.replies.isEmpty
                || suggestions.error != nil)
    }

    /// Auto-start on open for a fresh reply — the chips appear where the reply
    /// is written, so there's no separate button to find (or wait on).
    private func suggestRepliesIfEligible() {
        guard suggestionsEligible, suggestions == .idle,
              request.prefillBody == nil, authoredHeadIsEmpty else { return }
        // Wait for From and its key lookup (DEC-106): the OpenPGP default
        // may turn Encrypt on. The lookup's end asks again.
        guard !PGPFeatures.isEnabled || (pgpLookupSettled && !fromEmail.isEmpty) else { return }
        suggestReplies()
    }

    /// The message the chips answer: the newest inbound in the thread. Reply
    /// parents on the newest message, which can be the user's own outbound —
    /// suggesting answers to your own email is the old flow's invariant
    /// (latestInboundMessage) and it must hold here too.
    private var suggestionSourceMessage: Message? {
        guard let original else { return nil }
        let thread = store.messages(inThread: original.threadId)
        return thread.last(where: {
            !SyncEngine.isOwnOutbound($0, accountEmail: fromAccountId)
        }) ?? original
    }

    private func dismissSuggestions() {
        suggestionsGeneration &+= 1
        suggestionsTask?.cancel()
        suggestions = .dismissed
    }

    private func suggestReplies() {
        guard suggestionsEligible, let source = suggestionSourceMessage
        else { return }
        suggestionsGeneration &+= 1
        let generation = suggestionsGeneration
        suggestionsTask?.cancel()
        suggestions = .loading([])
        suggestionsModelName = LLMTaskRunner.resolve(.triage)?.model

        // Thread payloads load headers + snippets only; hydrate the body the
        // way the old flow did or the prompt can be an empty context.
        let hydrated = store.messagesWithBodies(ids: [source.id]).first ?? source
        let conversation = ThreadSummaryPolicy.sentMessages(
            store.messages(inThread: source.threadId))
        let budget = LLMTaskRunner.resolve(.triage)?.config.kind == .ollama ? 6_000 : 12_000
        let prompt = LLMPrompts.quickReplies(
            subject: subject,
            latestFrom: source.fromHeader,
            latestBody: String(MessageParser.replyQuotableText(
                text: hydrated.bodyText, html: hydrated.bodyHTML).prefix(2_000)),
            userEmail: fromEmail,
            threadContext: LLMPrompts.threadContext(
                subject: subject, messages: conversation, characterBudget: budget),
            writingInstructions: AIWritingPreferences.instructions())

        suggestionsTask = Task {
            var raw = ""
            var shown = 0
            do {
                // Triage's default Ollama cap (32 tokens, sized for one-word
                // sorting) truncates suggestions mid-sentence — lift it to a
                // bound that fits three full reply lines.
                for try await piece in LLMTaskRunner.stream(task: .triage,
                                                            prompt: prompt,
                                                            maxOutputTokens: 256) {
                    guard !Task.isCancelled else { return }
                    raw += piece
                    // Stream chips in per completed line — the strip fills as
                    // the model writes instead of blocking on the full answer.
                    // Only a newline can complete a line; skip the parse of
                    // the whole accumulated text on every other token.
                    guard piece.contains(where: \.isNewline) else { continue }
                    let partial = LLMPrompts.parseStreamingQuickReplies(raw)
                    if partial.count > shown {
                        shown = partial.count
                        let snapshot = partial
                        await MainActor.run {
                            guard suggestionsGeneration == generation else { return }
                            suggestions = .loading(snapshot)
                        }
                    }
                }
                let parsed = LLMPrompts.parseQuickReplies(raw)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard suggestionsGeneration == generation else { return }
                    suggestions = parsed.isEmpty ? .failed("No replies were suggested.") : .ready(parsed)
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard suggestionsGeneration == generation else { return }
                    suggestions = .failed(LLMTaskRunner.errorMessage(error, task: .triage))
                }
            }
        }
    }

    /// The strip only shows over an empty authored head, so inserting replaces
    /// that head (any whitespace) and keeps the quote/tail untouched.
    private func insertSuggestedReply(_ text: String) {
        let tail = String(body_[authoredHeadEnd...])
        setBody(text + tail, caretUTF16: (text as NSString).length)
        withAnimation(.spring(duration: 0.25, bounce: 0)) {
            dismissSuggestions()
        }
        focusBody()
    }

    /// The authored head: what Help me write reads and replaces. The quote
    /// and DreaMail's signature below it stay as they are.
    private var authoredHead: String { String(body_[..<authoredHeadEnd]) }

    private var quotePillShown: Bool { !quotedTail.isEmpty || quoteStartInBody != nil }

    /// The Polish chip: Help me write is on and the draft has text to polish.
    private var polishChipShown: Bool {
        composeToolVisible(.ai) && !encryptsOutgoing && !holdsPlaintextForPGPDefault && offersPolish
    }

    private var offersPolish: Bool {
        !drafting && !didFinish && HelpMeWrite.offersPolish(authoredHead)
    }

    /// Create (`edit` nil, no version yet), a Refine preset or Polish
    /// (`edit`), or the user's own Refine instruction (`edit` nil after a
    /// version). The result replaces the authored head; the text before it
    /// stays one Undo away.
    private func helpMeWrite(_ edit: LLMPrompts.InlineEdit?) {
        guard !drafting, !didFinish, !encryptsOutgoing, !holdsPlaintextForPGPDefault else { return }
        let head = authoredHead
        let headIsEmpty = head.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let instruction = helpMeWritePrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let refining = HelpMeWrite.refines(preset: edit != nil, hasVersion: helpMeWriteHistory.hasVersion,
                                           headIsEmpty: headIsEmpty)
        if refining {
            guard edit != nil || !instruction.isEmpty else { return }
        } else if edit != nil {
            return
        } else if original == nil && instruction.isEmpty && headIsEmpty {
            error = "Say what to write, or write some notes first."
            helpMeWriteFocused = true
            return
        }
        let resolved = LLMTaskRunner.resolve(.drafts)
        var conversation: [Message] = []
        if let original {
            conversation = ThreadSummaryPolicy.sentMessages(store.messages(inThread: original.threadId))
            // A just-opened/unsynced source can precede its thread cache.
            if conversation.isEmpty {
                conversation = [store.messagesWithBodies(ids: [original.id]).first ?? original]
            }
        }
        let conversationText = conversation.map(LLMPrompts.authoredText).joined(separator: "\n")
        let threadContext = original.map { original in
            LLMPrompts.threadContext(
                subject: original.subject, messages: conversation,
                characterBudget: resolved?.config.kind == .ollama
                    ? LLMPrompts.localThreadContextBudget : LLMPrompts.hostedThreadContextBudget)
        }
        let recipients = aiRecipients
        let (forwarding, from, subjectLine) = (request.forward, fromEmail, subject)
        let makePrompt: @MainActor @Sendable ([String]) -> String = { past in
            let hint = HelpMeWrite.styleHint(conversation: conversationText,
                                             pastMessages: past.joined(separator: "\n"),
                                             notes: instruction + "\n" + head)
            let style = LLMPrompts.styleContext(hint: hint, pastMessages: past)
            if refining {
                return LLMPrompts.refine(edit, instruction: instruction, text: head, style: style)
            }
            let intent = instruction.isEmpty ? head
                : headIsEmpty ? instruction : "\(instruction)\n\nExisting draft / notes:\n\(head)"
            if let threadContext {
                return LLMPrompts.draftThread(context: threadContext, intent: intent, userEmail: from,
                                              recipients: recipients, forwarding: forwarding, style: style)
            }
            return LLMPrompts.draftNew(intent: intent, userEmail: from, subject: subjectLine,
                                       recipients: recipients, style: style)
        }
        startAIProposal(range: NSRange(location: 0, length: (head as NSString).length),
                        resolved: resolved, excluding: Set(conversation.map(\.id)),
                        prompt: makePrompt)
    }

    /// The account's earlier messages to the recipient chips, for the style
    /// context: read off the main thread, once per compose while the From
    /// account and the chips stay the same.
    private func helpMeWritePastMessages(excluding ids: Set<String>) async -> [String] {
        let recipients = toTokens + ccTokens
        let key = ([fromAccountId] + HelpMeWrite.addresses(recipients).sorted()).joined(separator: "\u{1e}")
        if let cached = pastMessagesCache, cached.key == key { return cached.texts }
        let texts = await store.sentMessages(accountId: fromAccountId, to: recipients)
            .filter { !ids.contains($0.id) }
            .map(LLMPrompts.authoredText)
        pastMessagesCache = (key, texts)
        return texts
    }

    private func startAIProposal(range: NSRange, resolved: LLMTaskRunner.Resolved?,
                                 excluding ids: Set<String>,
                                 prompt makePrompt: @escaping @MainActor @Sendable ([String]) -> String) {
        // Every AI request on the body starts here: none with Encrypt on.
        guard !encryptsOutgoing, !holdsPlaintextForPGPDefault else { return }
        guard let proposal = ComposeAIProposal(body: body_, range: range) else { return }
        stopAIProposal()
        dismissSuggestions()
        let generation = aiGeneration
        helpMeWriteShown = true
        helpMeWriteFocused = false
        aiProposal = proposal
        aiStopNotice = nil
        error = nil
        aiTask = Task { @MainActor in
            let past = await helpMeWritePastMessages(excluding: ids)
            guard !Task.isCancelled, aiGeneration == generation, !didFinish,
                  !encryptsOutgoing, !holdsPlaintextForPGPDefault else { return }
            let prompt = makePrompt(past)
            var result = proposal
            do {
                for try await piece in LLMTaskRunner.stream(
                    task: .drafts, prompt: prompt, using: resolved,
                    onNotice: { notice in
                        guard aiGeneration == generation else { return }
                        aiStopNotice = notice
                        error = notice
                    }) {
                    guard !Task.isCancelled, aiGeneration == generation, !didFinish else { return }
                    result.text += piece
                }
                guard !Task.isCancelled, aiGeneration == generation, !didFinish else { return }
                aiProposal = nil
                aiTask = nil
                applyAIVersion(result, stopNotice: aiStopNotice)
            } catch {
                guard !Task.isCancelled, aiGeneration == generation, !didFinish else { return }
                aiProposal = nil
                aiTask = nil
                self.error = LLMTaskRunner.withFullStop(
                    LLMTaskRunner.errorMessage(error, task: .drafts)) + " Your text is unchanged."
            }
        }
    }

    /// Puts a finished version in place of the authored head and adds it
    /// to the versions. A stop notice (length cut, refusal) or a body edited
    /// meanwhile leaves the text as it is.
    private func applyAIVersion(_ result: ComposeAIProposal, stopNotice: String?) {
        if let stopNotice {
            error = LLMTaskRunner.withFullStop(stopNotice) + " Your text is unchanged."
            return
        }
        var version = result
        let generated = version.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !generated.isEmpty else {
            error = "The model returned no text. Your text is unchanged."
            return
        }
        let replaced = version.selectedText
        // The blank lines before the quote or the signature stay.
        let trailing = String(replaced.reversed().prefix(while: \.isWhitespace).reversed())
        version.text = generated + trailing
        guard let updated = version.applying(to: body_) else {
            error = "Your text changed while AI was writing, so nothing was replaced."
            return
        }
        helpMeWriteHistory.add(version.text, replacing: replaced)
        helpMeWritePrompt = ""
        setBody(updated, caretUTF16: version.caretUTF16)
        focusBody()
    }

    /// Undo / Redo of the prompt bar: the previous or next version in place
    /// of the authored head.
    private func stepHelpMeWriteVersion(back: Bool) {
        guard !drafting else { return }
        let head = authoredHead
        guard let text = back ? helpMeWriteHistory.undo(current: head)
                              : helpMeWriteHistory.redo(current: head) else { return }
        let length = (head as NSString).length
        setBody((body_ as NSString).replacingCharacters(in: NSRange(location: 0, length: length), with: text),
                caretUTF16: (text as NSString).length)
        error = nil
    }

    private func stopAIProposal() {
        aiGeneration &+= 1
        aiTask?.cancel()
        aiTask = nil
        aiProposal = nil
    }

    /// Where the quoted original starts (reply/forward), or the end of the
    /// body. Slash triggers only count in the part the user writes in.
    /// The signature DreaMail inserted, while intact, is not part of it:
    /// AI drafting, suggested replies and snippets write above it.
    private var authoredHeadEnd: String.Index {
        let quote = quoteStartInBody ?? body_.endIndex
        let head = String(body_[..<quote])
        if let block = signatureState.block,
           let range = ComposeSignature.intactRange(of: block, in: head) {
            return body_.index(body_.startIndex,
                               offsetBy: head.distance(from: head.startIndex, to: range.lowerBound))
        }
        return quote
    }

    /// The active `/query` ending at the caret inside the authored head.
    /// Caret-based so a second `/` mid-message (or after a prior insert) works
    /// and so inserting never swallows text that sits after the caret.
    /// Returns nil when the caret sits past the head (e.g. inside an expanded
    /// quote) — clamping would falsely keep a head token live.
    private var slashToken: SnippetInsertion.SlashToken? {
        let head = String(body_[..<authoredHeadEnd])
        let headUTF16 = (head as NSString).length
        guard bodyCaretUTF16 >= 0, bodyCaretUTF16 <= headUTF16 else { return nil }
        return SnippetInsertion.slashToken(in: head, caretUTF16: bodyCaretUTF16)
    }

    /// First To recipient's first name for greeting autocomplete.
    ///
    /// On reply, prefers the From display name of the message being replied to
    /// (the last sender) when To matches that address — so we greet "John" even
    /// when contacts only know the bare email. Role mailboxes (Backoffice,
    /// Support, noreply) yield no suggestion rather than "Hi Backoffice,".
    private var greetingRecipientFirstName: String {
        GreetingAutocomplete.firstName(of: greetingRecipientFullName)
    }

    private var greetingRecipientFullName: String {
        let token = toTokens.first
            ?? (toDraft.contains("@")
                ? toDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                : nil)
        guard let token, !token.isEmpty else { return "" }
        let (_, email) = GreetingAutocomplete.person(from: token)
        let emailKey = email.lowercased()
        let contactName = store.contacts.first(where: {
            $0.email.caseInsensitiveCompare(emailKey) == .orderedSame
        })?.name
        // Last sender's From display — only when it is this To recipient.
        var headerName: String?
        if let original {
            let fromEmail = MessageParser.emailAddress(original.fromHeader).lowercased()
            if fromEmail == emailKey {
                headerName = MessageParser.displayName(fromHeader: original.fromHeader)
            }
        }
        return GreetingAutocomplete.recipientFullName(
            token: token, contactName: contactName, headerName: headerName)
    }

    /// Live Hi/Hey/Hello ghost at the start of a thread. Hidden while the
    /// `/` picker owns the body or the body isn't focused.
    private var greetingSuggestion: GreetingAutocomplete.Suggestion? {
        guard greetingSuggestions, bodyFocused, !slashActive else { return nil }
        let head = String(body_[..<authoredHeadEnd])
        let headUTF16 = (head as NSString).length
        // Same trap as slashToken: bodyCaretUTF16 is full-body. A caret inside
        // an expanded quote is > headUTF16 — never clamp it back to the head
        // or ghost/Tab fire mid-quote.
        guard bodyCaretUTF16 >= 0, bodyCaretUTF16 <= headUTF16 else { return nil }
        return GreetingAutocomplete.suggestion(
            authoredBody: head,
            caretUTF16: bodyCaretUTF16,
            firstName: greetingRecipientFirstName,
            fullName: greetingRecipientFullName,
            tone: greetingTone,
            language: greetingLanguage)
    }

    /// Grey suffix passed into the body editor (empty when no suggestion).
    private var greetingGhostText: String {
        greetingSuggestion?.ghost ?? ""
    }

    /// Writing suggestions (Settings → AI). Never with Encrypt on, while the
    /// account's Sign-and-encrypt default is still pending, or with decrypted
    /// mail in the draft. Both closures are read when used (each edit, and
    /// again after the pause), never from an earlier snapshot.
    private var inlineSuggestionSource: InlineSuggestionSource {
        InlineSuggestionSource(
            isAvailable: {
                InlineSuggestions.available(
                    settingOn: writingSuggestions,
                    encrypting: encryptsOutgoing || holdsPlaintextForPGPDefault
                        || encryptedOriginal || holdsDecryptedContent)
                    && !slashActive && !didFinish
            },
            context: {
                // Help me write's per-compose cache (From + recipient chips),
                // read off the main thread; the replied message is quoted.
                let past = await helpMeWritePastMessages(excluding: Set(original.map { [$0.id] } ?? []))
                return InlineSuggestions.context(
                    subject: subject, recipients: aiRecipients, original: inlineRepliedMessage(),
                    ownerSamples: past)
            })
    }

    /// The message replied to, with its body: read once per compose.
    private func inlineRepliedMessage() -> Message? {
        guard let original else { return nil }
        if let cached = inlineRepliedCache, cached.id == original.id { return cached }
        let replied = store.messagesWithBodies(ids: [original.id]).first ?? original
        inlineRepliedCache = replied
        return replied
    }

    /// Tab accept for the greeting ghost. Returns true when it handled Tab.
    @discardableResult
    private func acceptGreetingSuggestion() -> Bool {
        guard let suggestion = greetingSuggestion else { return false }
        let head = String(body_[..<authoredHeadEnd])
        let headUTF16 = (head as NSString).length
        let result = GreetingAutocomplete.applying(
            suggestion, toBody: body_, authoredHeadEndUTF16: headUTF16)
        setBody(result.body, caretUTF16: result.caretUTF16)
        bodyFocused = true
        return true
    }

    /// Whether the `/` picker should be showing: body focused, a live slash
    /// token, and not Esc-dismissed. Independent of whether anything matches,
    /// so the picker can show its empty/no-match state (confirming the trigger
    /// fired) rather than silently showing nothing.
    private var slashActive: Bool {
        bodyFocused && !slashDismissed && slashToken != nil
    }

    /// Snippets matching the active slash query for the current From account
    /// (all available ones on an empty query — type `/` to browse).
    private var slashMatches: [Snippet] {
        guard let token = slashToken else { return [] }
        // Query never contains whitespace (slashToken ends on any whitespace).
        return SnippetMatch.ranked(store.allSnippets,
                                   query: token.query,
                                   accountId: fromAccountId)
    }

    /// Keep the highlight on the snippet the user already pointed at when it
    /// still ranks in the current matches; otherwise fall back to the top
    /// ranked hit (exact/prefix first via `SnippetMatch.ranked`).
    private func syncSlashSelection() {
        let matches = slashMatches
        if matches.isEmpty {
            slashSelectionId = nil
            return
        }
        if let id = slashSelectionId, matches.contains(where: { $0.listId == id }) {
            return
        }
        slashSelectionId = matches.first?.listId
    }

    /// Routes compose-body chords the NSTextView would otherwise swallow:
    /// ⌘K → link sheet; ↑/↓/Return/Tab/Esc → `/` picker while it's showing;
    /// Tab → greeting ghost accept when a Hi/Hey suggestion is live.
    /// Unmodified keys only for the picker — ⌘-Return (send) and friends pass.
    private func installSlashKeyMonitor() {
        guard slashKeyMonitor == nil else { return }
        slashKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let mods = event.modifierFlags.intersection([.command, .option, .control])
            // Gmail-style link insert. ContentView already stands down on
            // ⌘K while compose text has focus; we own it here. Require pure
            // ⌘ (no ⇧/⌥/⌃) so ⌘⇧K doesn't open the sheet.
            if mods == .command,
               !event.modifierFlags.contains(.shift),
               event.charactersIgnoringModifiers?.lowercased() == "k",
               bodyFocused {
                openLinkSheet()
                return nil
            }
            // Gmail's ⌘⇧C / ⌘⇧B: add Cc / Bcc recipients — reveal the fields
            // (like the Cc and Bcc buttons, either one shows both) and put
            // the caret in the one asked for. ⌘⇧F: open the From picker.
            // Only for this expanded compose, in the main window (Settings
            // keeps its keys).
            if mods == .command,
               event.modifierFlags.contains(.shift),
               !isMinimized,
               store.composeRequest?.id == request.id,
               event.window == NSApp.mainWindow,
               let key = event.charactersIgnoringModifiers?.lowercased(),
               key == "c" || key == "b" || key == "f" {
                if key == "f" {
                    fromOpenRequest &+= 1
                    return nil
                }
                let mounted = showCc && showBcc
                showCc = true
                showBcc = true
                // A field that is only now being shown must be mounted
                // before its focus request can be observed.
                DispatchQueue.main.asyncAfter(deadline: .now() + (mounted ? 0 : 0.05)) {
                    if key == "c" { ccFocusRequest &+= 1 } else { bccFocusRequest &+= 1 }
                }
                return nil
            }
            guard mods.isEmpty else { return event }
            // Greeting Tab must run before the slash-picker gate: when the
            // picker is up it owns Tab, but otherwise Tab accepts "Hi Name,".
            if !slashActive, event.keyCode == 48, acceptGreetingSuggestion() {
                return nil
            }
            guard slashActive else { return event }
            // Esc: ContentView owns dismiss via slashPickerVisible (installs
            // first, FIFO). This branch is a backup if that gate is stale.
            if event.keyCode == 53 {  // Esc — keep the typed text
                slashDismissed = true
                return nil
            }
            let matches = slashMatches
            guard !matches.isEmpty else { return event }
            let idx = matches.firstIndex(where: { $0.listId == slashSelectionId }) ?? 0
            switch event.keyCode {
            case 125:  // ↓
                slashSelectionId = matches[min(idx + 1, matches.count - 1)].listId
                return nil
            case 126:  // ↑
                slashSelectionId = matches[max(idx - 1, 0)].listId
                return nil
            case 36, 76, 48:  // Return, keypad Enter, Tab
                insertSlashSnippet(matches[idx])
                return nil
            default:
                return event
            }
        }
    }

    /// Captures the body selection (or caret) and opens the link sheet.
    /// If the caret sits inside an existing `[text](url)`, edit that span.
    private func openLinkSheet() {
        // Prefer the live field editor so we get the real selection; fall
        // back to end-of-body when focus hasn't landed yet.
        let nsBody = body_ as NSString
        var location = nsBody.length
        var length = 0
        if let tv = NSApp.keyWindow?.firstResponder as? NSTextView,
           tv.string == body_ {
            location = tv.selectedRange().location
            length = tv.selectedRange().length
            // Clamp in case the binding and view briefly diverge.
            if location > nsBody.length { location = nsBody.length; length = 0 }
            if location + length > nsBody.length { length = nsBody.length - location }
        }
        let sel = NSRange(location: location, length: length)
        guard let range = ComposeLinks.stringRange(nsRange: sel, in: body_) else { return }

        if length == 0, let existing = ComposeLinks.link(at: range.lowerBound, in: body_) {
            let full = ComposeLinks.nsRange(of: existing.range, in: body_)
            linkSelLocation = full.location
            linkSelLength = full.length
            linkInitialText = existing.text
            linkInitialURL = existing.url
            linkIsEditing = true
            accessory = .link
            return
        }

        // ⌘K on a bare URL/email: never open the sheet. If it already
        // auto-links (and paints blue), leave the body alone — no [url](url)
        // doubling. Otherwise wrap as markdown so it becomes a real link.
        // Skip when the selection partially overlaps an existing markdown
        // link (fall back to the sheet rather than guess intent).
        if length > 0, !overlapsLinkWithoutExactCover(range) {
            switch ComposeLinks.bareURLCmdK(in: body_, selection: range) {
            case .alreadyLinked:
                bodyFocused = true
                return
            case .wrap(let next):
                let delta = (next as NSString).length - nsBody.length
                setBody(next, caretUTF16: location + length + delta)
                bodyFocused = true
                return
            case .none:
                break
            }
        }

        linkSelLocation = location
        linkSelLength = length
        linkInitialText = length > 0 ? nsBody.substring(with: sel) : ""
        linkInitialURL = ""
        linkIsEditing = false
        accessory = .link
    }

    /// True when `range` overlaps an existing markdown link's span but
    /// isn't exactly that span — the "partial overlap" case where we
    /// deliberately fall back to the sheet instead of guessing intent.
    private func overlapsLinkWithoutExactCover(_ range: Range<String.Index>) -> Bool {
        ComposeLinks.markdownLinks(in: body_).contains { link in
            link.range.overlaps(range) && link.range != range
        }
    }

    private func applyLink(text: String, url: String) {
        let sel = NSRange(location: linkSelLocation, length: linkSelLength)
        guard let range = ComposeLinks.stringRange(nsRange: sel, in: body_) else { return }
        // Bare-URL selection: empty/same-as-URL label only no-ops when the
        // entered href matches the selection. A changed URL replaces as bare
        // text (auto-links on send). Distinct display text wraps as markdown.
        let selected = String(body_[range])
        if let existingHref = ComposeLinks.selfLink(forSelection: selected) {
            switch ComposeLinks.bareURLApply(label: text, href: url,
                                             existingHref: existingHref) {
            case .noOp:
                bodyFocused = true
                return
            case .replaceBare(let bare):
                var next = body_
                next.replaceSubrange(range, with: bare)
                let oldLen = (body_ as NSString).length
                let delta = (next as NSString).length - oldLen
                setBody(next, caretUTF16: linkSelLocation + linkSelLength + delta)
                bodyFocused = true
                return
            case .wrap:
                break
            }
        }
        guard let next = ComposeLinks.applyLink(in: body_, selection: range,
                                                text: text.isEmpty ? nil : text,
                                                url: url) else { return }
        let oldLen = (body_ as NSString).length
        let delta = (next as NSString).length - oldLen
        setBody(next, caretUTF16: linkSelLocation + linkSelLength + delta)
        bodyFocused = true
    }

    private func removeLinkAtSelection() {
        let sel = NSRange(location: linkSelLocation, length: linkSelLength)
        guard let range = ComposeLinks.stringRange(nsRange: sel, in: body_),
              let existing = ComposeLinks.link(at: range.lowerBound, in: body_) else { return }
        let next = ComposeLinks.removeLink(existing, in: body_)
        // Park at the start of where the link was.
        setBody(next, caretUTF16: NSRange(existing.range, in: body_).location)
        bodyFocused = true
    }

    /// Replaces the typed `/query` with the chosen snippet, expanded.
    private func insertSlashSnippet(_ snippet: Snippet) {
        let head = String(body_[..<authoredHeadEnd])
        let headUTF16 = (head as NSString).length
        // Same rule as slashToken: caret past the head → no insert.
        guard bodyCaretUTF16 >= 0, bodyCaretUTF16 <= headUTF16 else { return }
        guard let token = SnippetInsertion.slashToken(in: head, caretUTF16: bodyCaretUTF16) else { return }
        let expanded = expandSnippet(snippet)
        // Token range is inside `head`; map to UTF-16 offsets in the full body
        // (authored head is always a prefix, so offsets match).
        let nsRange = NSRange(token.range, in: head)
        let nsBody = body_ as NSString
        let before = nsBody.substring(to: nsRange.location)
        let after = nsBody.substring(from: nsRange.location + nsRange.length)
        let next = before + expanded + after
        // Park the caret just after the inserted text so a second `/` can
        // fire immediately without the picker latching onto mid-snippet text.
        setBody(next, caretUTF16: (before as NSString).length + (expanded as NSString).length)
        slashSelectionId = nil
        slashDismissed = false
    }

    /// Inserts a snippet where the user writes: above the quoted original on
    /// a reply/forward, appended (with clean spacing) otherwise. `{{variables}}`
    /// (first_name, name, email, date…) are filled from the first recipient.
    private func insertSnippet(_ snippet: Snippet) {
        let text = expandSnippet(snippet)
        let end = authoredHeadEnd
        if end != body_.endIndex {
            var head = String(body_[..<end])
            while head.hasSuffix("\n") { head.removeLast() }
            let written = head.isEmpty ? text : head + "\n" + text
            let next = written + "\n" + String(body_[end...])
            setBody(next, caretUTF16: (written as NSString).length)
        } else if body_.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            setBody(text, caretUTF16: (text as NSString).length)
        } else {
            let sep = body_.hasSuffix("\n") ? "" : "\n"
            let next = body_ + sep + text
            setBody(next, caretUTF16: (next as NSString).length)
        }
    }

    /// Expands a snippet's variables — and, for move-to-bcc snippets, first
    /// performs the intro shuffle (To → Bcc, Cc → To) so `{bcc_*}` names the
    /// introducer and `{first_name}` names the person now in To.
    private func expandSnippet(_ snippet: Snippet) -> String {
        var ctx = SnippetExpander.Context()
        ctx.date = SnippetExpander.today(Date())
        ctx.myName = store.sendIdentities.first {
            $0.email.caseInsensitiveCompare(fromEmail) == .orderedSame
                && $0.accountId.caseInsensitiveCompare(fromAccountId) == .orderedSame
        }?.displayName
            ?? store.accounts.first { $0.id == fromAccountId }?.senderName
            ?? ""
        // Reply tokens are often bare addresses (display names stripped when
        // building To/Cc). Recover names from the original headers + contacts
        // so `{bcc_first_name}` / `{first_name}` don't invent "Jrsykes".
        let names = snippetNameByEmail()
        if snippet.movesToBcc {
            if let intro = toTokens.first {
                (ctx.bccName, ctx.bccEmail) = person(from: intro, nameByEmail: names)
            }
            let moved = SnippetInsertion.moveToBcc(to: toTokens, cc: ccTokens, bcc: bccTokens)
            toTokens = moved.to
            ccTokens = moved.cc
            bccTokens = moved.bcc
            if !bccTokens.isEmpty { showCc = true; showBcc = true }
        } else if let firstBcc = bccTokens.first {
            (ctx.bccName, ctx.bccEmail) = person(from: firstBcc, nameByEmail: names)
        }
        if let first = toTokens.first ?? (toDraft.contains("@") ? toDraft : nil) {
            (ctx.recipientName, ctx.recipientEmail) = person(from: first, nameByEmail: names)
        }
        return SnippetExpander.expand(snippet.body, ctx)
    }

    /// email → display name for snippet variables. Original-message headers
    /// win over mined contacts (header names are fresher on the reply target).
    private func snippetNameByEmail() -> [String: String] {
        var contactMap: [String: String] = [:]
        for c in store.contacts where !c.name.isEmpty {
            contactMap[c.email.lowercased()] = c.name
        }
        var headerTokens: [String] = []
        if let original {
            for header in [original.fromHeader, original.toHeader, original.ccHeader] {
                headerTokens.append(contentsOf: MessageParser.splitAddresses(header))
            }
        }
        return GreetingAutocomplete.nameByEmail(
            headerTokens: headerTokens, contactEmailToName: contactMap)
    }

    /// Name + email from a recipient token ("Alice <a@x.com>" or bare address),
    /// with optional email→name recovery when reply setup stripped display names.
    private func person(from token: String,
                        nameByEmail: [String: String] = [:]) -> (name: String, email: String) {
        GreetingAutocomplete.person(from: token, nameByEmail: nameByEmail)
    }

    private func saveCurrentAsSnippet() {
        let alert = NSAlert()
        alert.messageText = "Snippet name"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn, !field.stringValue.isEmpty {
            // The authored text only: no quote, no signature.
            store.saveSnippet(name: field.stringValue,
                              body: ComposeSignature.authoredText(ofHead: String(body_[..<authoredHeadEnd])))
        }
    }

    /// Commits typed-but-uncommitted recipients and packages the message
    /// (attachment data loaded now — the card closes before the send).
    /// Returns nil (with `error` set where relevant) when not sendable.
    private func buildPendingSend() -> MailStore.PendingSend? {
        // Typed-but-uncommitted addresses count as recipients.
        for (draft, tokens) in [(toDraft, $toTokens), (ccDraft, $ccTokens), (bccDraft, $bccTokens)] {
            let cleaned = draft.trimmingCharacters(in: CharacterSet(charactersIn: " ,"))
            if cleaned.contains("@"), !tokens.wrappedValue.contains(cleaned) {
                tokens.wrappedValue.append(cleaned)
            }
        }
        toDraft = ""; ccDraft = ""; bccDraft = ""
        guard !toTokens.isEmpty || !bccTokens.isEmpty else { return nil }
        // As Gmail: an entry that is not an address keeps the message here,
        // its chip red, with Gmail's message (DEC-130).
        if let invalid = RecipientCheck.firstInvalid(
            to: toTokens.joined(separator: ", "), cc: ccTokens.joined(separator: ", "),
            bcc: bccTokens.joined(separator: ", ")) {
            error = invalid.errorDescription
            return nil
        }

        error = nil
        do {
            let attachments = try collectAttachments()
            var pending = MailStore.PendingSend(
                accountId: fromAccountId,
                fromEmail: fromEmail,
                to: toTokens.joined(separator: ", "),
                cc: ccTokens.joined(separator: ", "),
                bcc: bccTokens.joined(separator: ", "),
                subject: subject, body: outgoingBody,
                // For forwards this is the forwarded original (supplies the
                // HTML body at send time); the send path knows not to thread it.
                replyTo: request.replyTo, forward: request.forward,
                forwardAll: request.forwardAll,
                attachments: attachments,
                // Live autosave chain — not the original editDraft only (B1).
                replacingDraft: liveDraft,
                signatureStyle: outgoingSignatureStyle,
                decryptedQuote: decryptedQuote)
            pending.plainText = plainTextMode
            // Labels of the From account only (From may have changed).
            pending.labelIds = sendLabelIds.filter { id in
                store.userLabels(forAccount: fromAccountId).contains { $0.gmailLabelId == id }
            }
            return pending
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }

    /// The chips drawn as errors: not an email address (Gmail's red chip).
    /// The draft is saved without them; Send refuses them.
    static func invalidChips(_ tokens: [String]) -> Set<String> {
        Set(tokens.filter { !AddressHeader.isValidMailbox($0) })
    }

    /// Typed-but-uncommitted text that Send would turn into a recipient
    /// (`buildPendingSend`).
    static func typedRecipient(_ draft: String) -> [String] {
        let cleaned = draft.trimmingCharacters(in: CharacterSet(charactersIn: " ,"))
        return cleaned.contains("@") ? [cleaned] : []
    }

    private func send() {
        // Claim finish before any work so a second click / ⌘↩ can't double-queue.
        // Unmount immediately: do not wait on an in-flight createDraft round-trip
        // (that made post-Send `e` archive feel stuck behind Gmail). Body comes
        // from the editor; liveDraft is the last *completed* autosave id.
        // Nothing goes while the OpenPGP default may still turn Encrypt on
        // (DEC-106); ⌘↩ reaches here past the disabled button.
        guard !holdsPlaintextForPGPDefault else { return }
        if waitsForDriveAccess(.send) { return }
        if protectsOutgoing { return requestProtection(.send) }
        guard beginFinish(.send) else { return }
        guard let pending = buildPendingSend() else {
            // Not sendable (empty To:) — re-enable the card.
            abortFinish()
            return
        }
        retireLocalDraft()
        retireEncryptedDraft()
        store.queueSend(pending)
        archiveIfAsked(pending)
        close()
    }

    /// Send + archive: once the reply is queued its conversation is
    /// archived, as `e` would.
    private func archiveIfAsked(_ pending: MailStore.PendingSend) {
        guard archivesOnSend, let threadId = request.replyTo?.threadId else { return }
        store.archiveAfterSend(threadId: threadId, messageId: pending.messageId)
    }

    // MARK: OpenPGP signing and encryption (DEC-097)

    /// Sign is on: every send and schedule is signed first, or not sent.
    private var signsOutgoing: Bool { PGPFeatures.isEnabled && signOn }

    /// Encrypt is on: every send and schedule is encrypted first, or not
    /// sent; never sent unencrypted instead.
    private var encryptsOutgoing: Bool { PGPFeatures.isEnabled && encryptOn }

    /// Encrypt is on and the card holds text that could not be saved on
    /// this Mac (the save failed, or the demo, which saves nothing). Any
    /// other card is saved as it goes, and on unmount, like a Gmail draft.
    private var holdsUnsavedEncryptedText: Bool {
        encryptsOutgoing && hasContent && !didFinish && (store.demoMode || draftStatus == .failed)
    }

    /// Sign or Encrypt is on: the message is protected before it is queued.
    private var protectsOutgoing: Bool { signsOutgoing || encryptsOutgoing }

    /// The line above the footer while Sign is on (analysis 6.3).
    private var signStatusText: String {
        guard let fingerprint = signKey?.fingerprint else {
            return "Can’t sign: no OpenPGP key for this address"
        }
        let head = fingerprint.prefix(8)
        return "Signed with your key \(head.prefix(4)) \(head.dropFirst(4))…"
    }

    /// The mailbox and address signing uses: the same resolution as the
    /// send (`SendIdentityResolver`), so the key shown is the key used.
    private var signingAccountId: String {
        SendIdentityResolver.apiAccountId(
            requested: fromAccountId,
            replyAccountId: request.forward ? nil : request.replyTo?.accountId,
            draftAccountId: liveDraft?.accountId)
    }

    private var signingAddress: String { fromEmail.isEmpty ? signingAccountId : fromEmail }

    /// The To and Cc addresses the message would be encrypted to now,
    /// typed-but-uncommitted ones included (they become recipients at send).
    private var encryptionRecipients: [String] {
        let typed = { (draft: String) -> [String] in
            let cleaned = draft.trimmingCharacters(in: CharacterSet(charactersIn: " ,"))
            return cleaned.contains("@") ? [cleaned] : []
        }
        return PGPComposeEncryption.recipientAddresses(
            to: (toTokens + typed(toDraft)).joined(separator: ", "),
            cc: (ccTokens + typed(ccDraft)).joined(separator: ", "))
    }

    private var hasBccRecipients: Bool {
        !bccTokens.isEmpty || bccDraft.contains("@")
    }

    /// Restarts the readiness check: Encrypt, the sending key, recipients.
    private var encryptionCheckID: String {
        "\(encryptOn)|\(signingAccountId)|\(signingAddress)|\(signKey?.fingerprint ?? "")|"
            + encryptionRecipients.joined(separator: ",") + "|\(store.openPGP.keysRevision)"
    }

    /// The readiness for the recipients as they are now; nil while it is
    /// being worked out.
    private var currentEncryptReadiness: PGPEncryptionReadiness? {
        guard let known = encryptReadiness, known.checkID == encryptionCheckID else { return nil }
        return known.readiness
    }

    /// Encrypt is on and the message can't go: a recipient (or the sender)
    /// can't read it, it is not worked out yet, or there is a Bcc.
    private var encryptionBlocksSend: Bool {
        guard encryptsOutgoing else { return false }
        return hasBccRecipients || signKey == nil || !(currentEncryptReadiness?.isReady ?? false)
    }

    private var encryptStatusText: String {
        guard signKey != nil else { return "Can’t encrypt: no OpenPGP key for this address" }
        let line = PGPComposeEncryption.statusLine(currentEncryptReadiness, hasBcc: hasBccRecipients)
        return encryptionBlocksSend || !signsOutgoing ? line : line + ", signed"
    }

    /// The To and Cc chips to mark: Encrypt is on and they can't read the
    /// message.
    private var unreadableRecipients: Set<String> {
        guard encryptsOutgoing, let readiness = currentEncryptReadiness else { return [] }
        let missing = Set(readiness.notReady)
        return Set((toTokens + ccTokens).filter {
            missing.contains(PGPIdentityTable.normalized(MessageParser.emailAddress($0)))
        })
    }

    /// Turning Encrypt on turns Sign on too, when there is a key (the
    /// library's default, analysis 5.1); Sign can then be turned off by hand.
    private func toggleEncrypt() {
        encryptOn.toggle()
        if encryptOn {
            // The cleartext recovery copy goes now, not with the next save
            // (DEC-157).
            store.deleteDraftRecoveryCopy(request.id)
            // A save waiting on its debounce does not go out now, and
            // an AI request in flight stops (analysis 6.6).
            autosaveTask?.cancel()
            autosaveTask = nil
            draftStatus = .idle
            stopAIProposal()
            dismissSuggestions()
            helpMeWriteShown = false
            if signKey != nil { signOn = true }
            error = nil
            // Saved on this Mac now; then the Gmail draft and the Outbox
            // copy it had are deleted (DEC-097). A save already on its way
            // to Gmail finishes first, and is retired the same way.
            if hasContent {
                Task { @MainActor in await enqueuePersist(silent: true, syncAfter: false) }
            }
        } else if hasContent {
            // Drafts are saved to Gmail again as usual.
            scheduleAutosave()
        }
    }

    /// Encrypt's button and shortcut (⌥⌘E). Off for a reply to or forward
    /// of an encrypted message is asked first (analysis 5.1).
    private var encryptButton: some View {
        Button {
            requestEncryptToggle()
        } label: {
            Image(systemName: encryptOn ? "lock.fill" : "lock")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(encryptOn ? AnyShapeStyle(.accentForeground) : AnyShapeStyle(.secondary))
                .frame(width: 24, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Literal on purpose: PGPReplyForwardTests pins this line. AppShortcutTooltipTests
        // checks it still equals AppShortcut.encryptOpenPGP, which the tooltip shows.
        .keyboardShortcut("e", modifiers: [.command, .option]) // pinned by PGPReplyForwardTests
        .help(encryptOn ? "Encrypt with OpenPGP: on" : "Encrypt with OpenPGP: off", shortcut: .encryptOpenPGP)
        .accessibilityLabel(encryptOn ? "Encrypt: on" : "Encrypt: off")
        .accessibilityIdentifier("compose.encrypt")
        .confirmationDialog(PGPReplyQuote.encryptOffTitle(forward: request.forward),
                            isPresented: $confirmingEncryptOff) {
            Button(holdsDecryptedContent ? PGPReplyQuote.encryptOffConfirm : PGPReplyQuote.encryptOffPlainConfirm,
                   role: .destructive) { turnOffEncryptionConfirmed() }
            Button("Cancel", role: .cancel) { }
        } message: {
            // A removal is promised only when there is something to remove.
            Text(holdsDecryptedContent ? PGPReplyQuote.encryptOffMessage : PGPReplyQuote.encryptOffNothingToRemove)
        }
    }

    /// The message holds content decrypted from an encrypted original: its
    /// quote, or files taken from inside it.
    private var holdsDecryptedContent: Bool {
        decryptedQuote != nil || restoredAttachments.contains { $0.fromEncryptedOriginal == true }
    }

    /// What turning Encrypt off would leave of the text now.
    private var decryptedQuoteRemoval: PGPReplyQuote.Removal {
        PGPReplyQuote.removing(decryptedQuote, body: body_, quotedTail: quotedTail)
    }

    /// A new message, reply or forward takes its From account's default
    /// for Sign and Encrypt (DEC-106), once the From address's key is known
    /// (it runs at the end of the key lookup, which restarts at every From
    /// change). A reopened draft or undone send, a reply to encrypted mail,
    /// a manual toggle and a From address without a key keep it out, and
    /// it never turns Encrypt off (`PGPComposeStart`).
    private func applyPGPComposeDefault() {
        let held = holdsPlaintextForPGPDefault
        defer {
            pgpLookupSettled = true
            // What waited for the lookup: suggested replies, and a save the
            // gate held (also when the default ended with Encrypt off).
            suggestRepliesIfEligible()
            if held && hasContent { scheduleAutosave() }
        }
        guard PGPFeatures.isEnabled, !didFinish, !isSigning,
              let start = PGPComposeStart.state(
                reopened: opensSavedMessage,
                inheritsEncryption: encryptedOriginal || holdsDecryptedContent,
                toggledByHand: pgpToggledByHand,
                default: PGPComposeDefault.stored(accountId: signingAccountId),
                hasSigningKey: signKey != nil,
                current: .init(sign: signOn, encrypt: encryptOn))
        else { return }
        // Through the same path as the button: a draft already saved to
        // Gmail moves to this Mac, and AI help stops. Never off here.
        if start.encrypt && !encryptOn { toggleEncrypt() }
        if start.sign != signOn {
            signOn = start.sign
            scheduleAutosave()
        }
    }

    /// A reopened Gmail draft, draft on this Mac or Outbox draft, undone
    /// send or scheduled row: it keeps the state it was saved with.
    private var opensSavedMessage: Bool {
        request.restore != nil || editingDraft != nil
            || request.encryptedDraft != nil || request.localDraft != nil
    }

    /// The From account is set to Sign and encrypt and its key lookup has
    /// not ended: nothing is saved to Gmail or the Outbox, and nothing is
    /// sent or scheduled, until it does (DEC-106).
    private var holdsPlaintextForPGPDefault: Bool {
        PGPComposeStart.holdsPlaintext(
            pgpEnabled: PGPFeatures.isEnabled, lookupSettled: pgpLookupSettled,
            reopened: opensSavedMessage,
            inheritsEncryption: encryptedOriginal || holdsDecryptedContent,
            toggledByHand: pgpToggledByHand, encryptOn: encryptOn,
            default: PGPComposeDefault.stored(accountId: signingAccountId))
    }

    /// Every way to turn Encrypt on or off. For a reply to or forward of an
    /// encrypted message, or one holding decrypted content however it came
    /// back (a draft, an undone send), off is a separate, confirmed step:
    /// never a silent downgrade. When the decrypted quote was changed it
    /// can't be removed safely: Encrypt stays on and the window says why.
    /// Cancel leaves everything as it was, Encrypt on.
    private func requestEncryptToggle() {
        guard encryptOn && (encryptedOriginal || holdsDecryptedContent) else {
            pgpToggledByHand = true
            return toggleEncrypt()
        }
        if decryptedQuoteRemoval == .refused {
            error = PGPReplyQuote.cannotRemove
        } else {
            confirmingEncryptOff = true
        }
    }

    /// Confirmed: the decrypted quote and files go first, before any save
    /// to Gmail can start, then Encrypt goes off as usual (which saves to
    /// Gmail again). The card is locked while signing, so this can't run
    /// then; nor once it finished.
    private func turnOffEncryptionConfirmed() {
        guard encryptOn, !didFinish, !isSigning else { return }
        guard case .kept(let text, let tail) = decryptedQuoteRemoval else {
            error = PGPReplyQuote.cannotRemove
            return
        }
        pgpToggledByHand = true
        autosaveTask?.cancel()
        autosaveTask = nil
        removeDecryptedContent(body: text, quotedTail: tail)
        toggleEncrypt()
    }

    /// The decrypted content leaves the message: the text becomes `body`
    /// and `quotedTail` (`PGPReplyQuote.removing`), the files taken from
    /// inside the encrypted message go, and so does the editor's undo
    /// history, which could bring the removed text back.
    private func removeDecryptedContent(body: String, quotedTail tail: String) {
        quotedTail = tail
        decryptedQuote = nil
        if body != body_ {
            setBody(body, caretUTF16: min(bodyCaretUTF16, (body as NSString).length))
        }
        formatTarget.forgetUndo?()
        let untouched = restoredAttachments.map(\.filename) == prefilledAttachmentNames
        restoredAttachments.removeAll { $0.fromEncryptedOriginal == true }
        if untouched { prefilledAttachmentNames = restoredAttachments.map(\.filename) }
    }

    /// The padlock on the recipients row: grey with Encrypt off, green when
    /// everyone can read it, red otherwise (analysis 6.1).
    private var showsEncryptionPadlock: Bool {
        PGPFeatures.isEnabled && (signKey != nil || encryptOn)
    }

    private var encryptionPadlock: some View {
        let tint: Color = !encryptsOutgoing ? .secondary : (encryptionBlocksSend ? .red : .green)
        return Button {
            showingEncryptionPopover.toggle()
        } label: {
            Image(systemName: encryptsOutgoing ? "lock.fill" : "lock.open")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(tint)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Who can read this message if it’s encrypted")
        .accessibilityLabel(encryptsOutgoing
                            ? (encryptionBlocksSend ? "Encryption: not every recipient has a key"
                                                    : "Encryption: every recipient has a key")
                            : "Encryption: off")
        .accessibilityIdentifier("compose.encryptionPadlock")
        .popover(isPresented: $showingEncryptionPopover, arrowEdge: .bottom) {
            encryptionPopover
                .onDisappear {
                    guard encryptOffAfterPopover else { return }
                    encryptOffAfterPopover = false
                    requestEncryptToggle()
                }
        }
    }

    private var encryptionPopover: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(encryptsOutgoing ? "Encrypted with OpenPGP" : "Not encrypted")
                .font(.headline)
            if hasBccRecipients {
                Text(PGPComposeEncryption.bccRefused)
                    .font(.system(size: 11)).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            let recipients = encryptionRecipients
            if recipients.isEmpty {
                Text("Add a To or Cc recipient.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            ForEach(recipients, id: \.self) { address in
                let state = currentEncryptReadiness?.recipients.first { $0.address == address }?.state
                HStack(spacing: 6) {
                    Image(systemName: state?.isReady == true ? "lock.fill"
                          : (state == nil ? "ellipsis" : "lock.slash"))
                        .foregroundStyle(state?.isReady == true ? Color.green
                                         : (state == nil ? Color.secondary : Color.red))
                        .frame(width: 14)
                    Text(address).font(.system(size: 12))
                    Spacer(minLength: 12)
                    Text(state.map(recipientStateText) ?? "Checking…")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            if currentEncryptReadiness?.sender.isReady == false || signKey == nil {
                Text("Your own key can’t take an encrypted copy, so nothing can be encrypted.")
                    .font(.system(size: 11)).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("You always get an encrypted copy too. The subject is not encrypted.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                // The import screen shows the key before anything is
                // stored; this only takes the user there.
                Button("Import key…") {
                    showingEncryptionPopover = false
                    PGPKeySettings.open(accountId: signingAccountId)
                    openSettings()
                }
                .accessibilityIdentifier("compose.encryptionImportKey")
                Spacer()
                Button(encryptOn ? "Turn off encryption" : "Encrypt") {
                    // Asked once the popover has gone (`requestEncryptToggle`).
                    if encryptOn && (encryptedOriginal || holdsDecryptedContent) {
                        encryptOffAfterPopover = true
                        showingEncryptionPopover = false
                    } else {
                        pgpToggledByHand = true
                        toggleEncrypt()
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 340)
    }

    /// The popover's state text; a ready key with its short fingerprint.
    private func recipientStateText(_ state: PGPRecipientState) -> String {
        guard let fingerprint = state.key?.fingerprint else { return state.label }
        return "\(state.label) · \(fingerprint.prefix(4)) \(fingerprint.dropFirst(4).prefix(4))…"
    }

    /// Protects now with a passphrase typed less than five minutes ago, or
    /// asks for it first; encrypting without signing needs none. No key,
    /// a recipient who can't read it, a Bcc, or nobody to send to: says so,
    /// asks nothing, sends nothing.
    private func requestProtection(_ kind: ComposeSignedFinish) {
        guard !didFinish, !isSigning, signPrompt == nil, pendingSignPrompt == nil,
              sendPermissionPrompt == nil, pendingSendPermissionPrompt == nil else { return }
        guard let signKey else {
            error = encryptsOutgoing
                ? PGPComposeEncryption.message(for: PGPComposeEncryptionError.senderNotReady(.noKey),
                                               signing: signsOutgoing)
                : PGPComposeSigning.message(for: PGPOutboundError.noSecretKey)
            return
        }
        // Sent over SMTP as it is, the Bcc header would reach everyone.
        if hasBccRecipients {
            error = encryptsOutgoing ? PGPComposeEncryption.bccRefused : PGPComposeSigning.bccRefused
            return
        }
        // Before Google's permission and the passphrase, as a plain send
        // would refuse it (DEC-130).
        if let invalid = RecipientCheck.firstInvalid(
            to: (toTokens + Self.typedRecipient(toDraft)).joined(separator: ", "),
            cc: (ccTokens + Self.typedRecipient(ccDraft)).joined(separator: ", "),
            bcc: bccTokens.joined(separator: ", ")) {
            error = invalid.errorDescription
            return
        }
        if encryptsOutgoing {
            if let readiness = currentEncryptReadiness, !readiness.notReady.isEmpty {
                error = PGPComposeEncryption.message(
                    for: PGPComposeEncryptionError.recipientsNotReady(readiness.notReady),
                    signing: signsOutgoing)
                return
            }
        }
        guard !cannotSend else { return }
        // Sent over Gmail's SMTP server (DEC-104): Google's permission first,
        // asked for this account only, before anything is signed.
        // `signingAccountId` is the mailbox SMTP authenticates as: the same
        // `SendIdentityResolver` call `MailStore.send` makes, with the same
        // From account, reply, forward and draft (`buildPendingSend`).
        guard store.hasOpenPGPSendPermission(accountId: signingAccountId) else {
            // From the date sheet, the alert waits until the sheet is gone.
            if case .schedule = kind, accessory == .schedule {
                pendingSendPermissionPrompt = kind
            } else {
                sendPermissionPrompt = kind
            }
            return
        }
        error = nil
        signPassphraseWrong = false
        if !signsOutgoing || store.openPGP.hasSigningPassphrase(accountId: signingAccountId, key: signKey) {
            finishProtected(kind, passphrase: nil)
        } else if case .schedule = kind, accessory == .schedule {
            // The date sheet is closing; its onDismiss opens this one. (Not
            // after the OpenPGP permission alert: the sheet is gone then.)
            pendingSignPrompt = kind
        } else {
            signPrompt = kind
        }
    }

    /// A signed schedule asks its passphrase, or the OpenPGP sending
    /// permission, once the date sheet is gone.
    private func scheduleSheetDismissed() {
        if let next = pendingSignPrompt {
            pendingSignPrompt = nil
            signPrompt = next
        }
        if let next = pendingSendPermissionPrompt {
            pendingSendPermissionPrompt = nil
            sendPermissionPrompt = next
        }
    }

    // MARK: Help me schedule (DEC-188)

    /// Calendar on in this build and connected for the From account.
    private var offersHelpMeSchedule: Bool {
        CalendarFeatures.isEnabled && store.calendarPanelIntegration.offersMeetingTimes(accountId: fromAccountId)
    }

    /// The window, on the card's times (none: it suggests them).
    /// The From identity's name and address.
    private var meetingOrganizer: (String, String) {
        let name = store.sendIdentities.first {
            $0.email.caseInsensitiveCompare(fromEmail) == .orderedSame
        }?.displayName ?? ""
        return (name.trimmingCharacters(in: .whitespaces), fromEmail.isEmpty ? fromAccountId : fromEmail)
    }

    private func openHelpMeSchedule() {
        let (name, email) = meetingOrganizer
        meetingWindowProposal = meeting ?? MeetingProposal(
            zone: .current, starts: [], organizerName: name, organizerEmail: email)
        meetingToolbar = false
        accessory = .meeting
    }

    /// "Propose N times": the card, or its text form in Plain text mode.
    private func propose(_ proposal: MeetingProposal) {
        accessory = nil
        if plainTextMode {
            meeting = nil
            insertMeetingText(proposal)
        } else {
            meeting = proposal
        }
    }

    /// × "Remove", or Delete on the selected card: one ⌘Z brings it back.
    private func removeMeeting() {
        guard let removed = meeting else { return }
        meeting = nil
        meetingToolbar = false
        let card = $meeting
        undoManager?.registerUndo(withTarget: formatTarget) { _ in card.wrappedValue = removed }
        undoManager?.setActionName("Remove")
    }

    /// Delete or Forward Delete, outside text, removes the selected card.
    private func selectMeeting(_ selected: Bool) {
        if let monitor = meetingKeyMonitor { NSEvent.removeMonitor(monitor) }
        meetingKeyMonitor = nil
        guard selected else { return }
        if let window = NSApp.keyWindow, window.firstResponder is NSText { window.makeFirstResponder(nil) }
        meetingKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard [51, 117].contains(event.keyCode), meeting != nil,
                  event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
                  !(event.window?.firstResponder is NSText) else { return event }
            removeMeeting()
            return nil
        }
    }

    /// Gmail's "T", "Change to text format".
    private func meetingToText() {
        guard let meeting else { return }
        self.meeting = nil
        meetingToolbar = false
        insertMeetingText(meeting)
    }

    /// Where the card sits: after the text, before the signature and quote.
    private func insertMeetingText(_ proposal: MeetingProposal) {
        let next = MeetingProposal.inserting(block: proposal.textForm(), into: body_)
        // shortcut: no ⌘Z step (undoing the text could not bring the card back).
        setBody(next, caretUTF16: (next as NSString).length)
    }

    /// The card's duration: suggested times are suggested again, picked
    /// ones keep their starts.
    private func setMeetingMinutes(_ minutes: Int) {
        guard var proposal = meeting else { return }
        proposal.minutes = minutes
        meeting = proposal
        guard !proposal.custom else { return }
        suggestMeetingTimes()
    }

    /// "Custom dates ▾" → Suggested times: Gmail's choice again.
    private func suggestMeetingTimes() {
        guard let proposal = meeting else { return }
        let integration = store.calendarPanelIntegration
        var calendar = Calendar.current
        calendar.timeZone = proposal.zone
        Task {
            let starts = await integration.meetingSuggestions(accountId: fromAccountId, minutes: proposal.minutes,
                                                              calendar: calendar)
            // The user changed the times or the length meanwhile: theirs stay.
            guard var current = meeting, !starts.isEmpty, current.minutes == proposal.minutes,
                  current.starts == proposal.starts else { return }
            current.starts = starts
            current.custom = false
            meeting = current
        }
    }

    /// The card as Gmail draws it in compose; a click shows its toolbar.
    private func meetingCard(_ proposal: MeetingProposal) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(proposal.zoneLine())
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            ForEach(proposal.days(), id: \.heading) { day in
                Text(day.heading).font(.system(size: 12, weight: .semibold))
                ChipFlow(spacing: 6) {
                    ForEach(day.slots, id: \.start) { slot in
                        Text(slot.label)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 4)
                            .overlay(Capsule().stroke(Color.secondary.opacity(0.4)))
                    }
                }
            }
            Label("View in Calendar", systemImage: "calendar")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.accentColor)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color.accentColor.opacity(0.07), in: RoundedRectangle(cornerRadius: 14))
        .opacity(meetingToolbar ? 0.55 : 1)
        .contentShape(RoundedRectangle(cornerRadius: 14))
        .onTapGesture { meetingToolbar.toggle() }
        .overlay(alignment: .topTrailing) {
            if meetingToolbar {
                meetingToolbarView(proposal).padding(8)
            } else {
                Button { meetingToolbar = true } label: { Label("Edit", systemImage: "pencil") }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .padding(8)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
                    .padding(8)
                    .accessibilityIdentifier("compose.meeting.edit")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("compose.meetingCard")
        .padding(.bottom, 8)
        // Typing again puts the toolbar away, as a click elsewhere in Gmail.
        .onChange(of: body_) { meetingToolbar = false }
    }

    /// Gmail's toolbar over the card, without "Create a booking page" (DEC-190).
    private func meetingToolbarView(_ proposal: MeetingProposal) -> some View {
        HStack(spacing: 4) {
            Menu("\(proposal.minutes) min") {
                ForEach(MeetingProposal.durations, id: \.self) { minutes in
                    Button("\(minutes) min") { setMeetingMinutes(minutes) }
                }
            }
            .fixedSize()
            .accessibilityIdentifier("compose.meeting.duration")
            Menu(proposal.custom ? "Custom dates" : "Suggested times") {
                Button("Suggested times", action: suggestMeetingTimes)
                Button("Custom dates…", action: openHelpMeSchedule)
            }
            .fixedSize()
            .accessibilityIdentifier("compose.meeting.dates")
            Button(action: meetingToText) {
                Text("T").font(.system(size: 15, weight: .semibold))
            }
            .buttonStyle(.borderless)
            .help("Change to text format")
            .accessibilityLabel("Change to text format")
            .accessibilityIdentifier("compose.meeting.text")
            Menu {
                Toggle("Suggest times you're available", isOn: .constant(true))
            } label: {
                Image(systemName: "ellipsis").rotationEffect(.degrees(90))
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("More options")
            Button(action: removeMeeting) { Label("Remove", systemImage: "xmark") }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Remove")
                .accessibilityIdentifier("compose.meeting.remove")
            Button(action: openHelpMeSchedule) { Label("Edit times", systemImage: "pencil") }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Edit times")
                .accessibilityIdentifier("compose.meeting.window")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color(nsColor: .controlBackgroundColor), in: Capsule())
        .shadow(color: .black.opacity(0.2), radius: 4, y: 2)
    }

    /// The window and the card's draft bookkeeping, on their own view so
    /// the body's chain stays within the type checker's limit.
    private var meetingAnchor: some View {
        Color.clear
            .sheet(isPresented: presenting(.meeting), onDismiss: { meetingWindowProposal = nil }) {
                if let proposal = meetingWindowProposal {
                    HelpMeScheduleView(integration: store.calendarPanelIntegration, accountId: fromAccountId,
                                       offline: store.isOffline, proposal: proposal,
                                       onPropose: propose, onCancel: { accessory = nil })
                }
            }
            .onChange(of: meeting) { scheduleAutosave() }
            .onChange(of: meetingToolbar) { _, selected in selectMeeting(selected) }
            .onDisappear { selectMeeting(false) }
            // The grant is read once (a local read): the menu needs it.
            .task(id: fromAccountId) {
                guard CalendarFeatures.isEnabled, !fromAccountId.isEmpty else { return }
                await store.calendarPanelIntegration.loadIfNeeded(accountId: fromAccountId)
            }
    }

    /// Asks for Google's permission to send OpenPGP mail (DEC-104).
    /// Gmail's warning before Plain text mode drops the formatting; on its
    /// own view, as one view presents a single alert.
    private var plainTextAlertAnchor: some View {
        Color.clear
            .alert("Plain text mode", isPresented: $confirmPlainText) {
                Button("Cancel", role: .cancel) {}
                Button("OK", action: convertToPlainText)
            } message: {
                // Gmail's wording.
                Text("Converting this message to plain text will lose some formatting changes. Are you sure you want to continue?")
            }
    }

    private var sendPermissionAlertAnchor: some View {
        Color.clear
            .alert("Allow sending OpenPGP mail?",
                   isPresented: Binding(get: { sendPermissionPrompt != nil },
                                        set: { if !$0 { sendPermissionPrompt = nil } }),
                   presenting: sendPermissionPrompt) { kind in
                Button("Continue in Browser") { requestSendPermission(then: kind) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text(SMTPSendAuthorization.explanation(accountId: signingAccountId))
            }
    }

    /// The browser consent for sending OpenPGP mail from this account; the
    /// card stays locked meanwhile. Granted: the send goes on. Refused or
    /// failed: nothing is sent, and the card says why.
    private func requestSendPermission(then kind: ComposeSignedFinish) {
        guard !didFinish, !isSigning else { return }
        let account = signingAccountId
        let encrypting = encryptsOutgoing
        isSigning = true
        Task { @MainActor in
            do {
                try await store.allowOpenPGPSending(accountId: account)
                isSigning = false
                requestProtection(kind)
            } catch {
                isSigning = false
                self.error = SMTPSendAuthorization.refusedMessage(error, encrypting: encrypting)
            }
        }
    }

    /// The message is built, signed and/or encrypted, and only then queued
    /// (undo window) or scheduled, carrying the protected bytes: nothing is
    /// done again and no passphrase is asked later. Any failure leaves it
    /// in the card, unsent, with its draft; with Encrypt on it is never
    /// queued unencrypted. From the sheet, the sheet stays open until the
    /// message is made, and a wrong passphrase is said there.
    private func finishProtected(_ kind: ComposeSignedFinish, passphrase: Data?) {
        guard !didFinish, !isSigning else { return }
        // Fixed for this attempt: the card is locked from here on.
        let (encrypting, signing) = (encryptsOutgoing, signsOutgoing)
        isSigning = true
        Task { @MainActor in
            var typed = passphrase
            defer {
                // Best effort: this copy of the typed bytes goes now.
                if let count = typed?.count, count > 0 { typed?.resetBytes(in: 0..<count) }
                isSigning = false
            }
            // A save already on its way finishes first, so the draft the
            // message replaces is the one that exists.
            await awaitPersistIdle()
            guard let unprotected = buildPendingSend() else {
                signPrompt = nil
                return
            }
            var pending = unprotected
            do {
                if encrypting {
                    pending.rawMessage = try await store.encryptedRawMessage(
                        for: unprotected, sign: signing, passphrase: typed)
                    pending.rawMessageSigned = signing
                } else {
                    pending.rawMessage = try await store.signedRawMessage(for: unprotected, passphrase: typed)
                }
            } catch {
                if signing && PGPComposeSigning.asksForPassphrase(error) {
                    signPassphraseWrong = typed != nil
                    signPrompt = kind
                } else {
                    signPrompt = nil
                    self.error = encrypting ? PGPComposeEncryption.message(for: error, signing: signing)
                                            : PGPComposeSigning.message(for: error)
                }
                if hasContent { scheduleAutosave() }
                return
            }
            // Belt and braces: with Encrypt on only an encrypted message
            // leaves this card.
            guard let raw = pending.rawMessage,
                  !encrypting || PGPComposeEncryption.isEncrypted(raw: raw) else {
                signPrompt = nil
                self.error = PGPComposeEncryption.message(for: PGPComposeEncryptionError.planMismatch,
                                                          signing: signing)
                return
            }
            signPrompt = nil
            guard beginFinish(kind.finish) else { return }
            switch kind {
            case .send:
                retireLocalDraft()
                retireEncryptedDraft()
                store.queueSend(pending)
                archiveIfAsked(pending)
            case .schedule(let date):
                guard store.scheduleSend(pending, at: date, retiringLocalID: localDraft?.id,
                                         retiringEncryptedID: encryptedDraft?.id) else {
                    abortFinish()
                    return
                }
                localDraft = nil
                encryptedDraft = nil
            }
            close()
        }
    }

    private func signPassphraseSheet(_ kind: ComposeSignedFinish) -> some View {
        let encrypting = encryptsOutgoing
        return VStack(alignment: .leading, spacing: 10) {
            Text(encrypting ? "Sign and encrypt this message" : "Sign this message")
                .font(.headline)
            Text("Enter the passphrase of your OpenPGP key.")
                .font(.system(size: 12))
            SecureField("Passphrase", text: $signPassphrase)
                .textFieldStyle(.roundedBorder)
                .frame(width: 280)
                .onSubmit { submitSignPassphrase(kind) }
                .disabled(isSigning)
                .accessibilityIdentifier("compose.signPassphrase")
            if signPassphraseWrong && !isSigning {
                Text("That passphrase didn’t unlock your key.")
                    .font(.system(size: 11)).foregroundStyle(.red)
            }
            Text("Remembered in memory for 5 minutes for signing; never saved.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
            HStack {
                if isSigning { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", role: .cancel) {
                    signPassphrase = ""
                    signPrompt = nil
                }
                .keyboardShortcut(.cancelAction)
                .disabled(isSigning)
                Button(kind.finish == .send ? (encrypting ? "Encrypt and Send" : "Sign and Send")
                                            : (encrypting ? "Encrypt and Schedule" : "Sign and Schedule")) {
                    submitSignPassphrase(kind)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(signPassphrase.isEmpty || isSigning)
            }
        }
        .padding(20)
        // Not dismissed by Esc mid-signing: the result comes back here.
        .interactiveDismissDisabled(isSigning)
    }

    private func submitSignPassphrase(_ kind: ComposeSignedFinish) {
        guard !signPassphrase.isEmpty, !isSigning else { return }
        // Bytes at once; the field's text goes now. The sheet stays open
        // until the message is made.
        let passphrase = Data(signPassphrase.utf8)
        signPassphrase = ""
        finishProtected(kind, passphrase: passphrase)
    }

    /// The Outbox copy is superseded once the content is queued as mail
    /// (undo-send restores from `PendingSend`, not from the Outbox row).
    private func retireLocalDraft() {
        guard let localDraft else { return }
        store.deleteLocalDraft(localDraft, silent: true)
        self.localDraft = nil
    }

    // MARK: Insert files using Drive (DEC-210)

    /// The picker, the share dialog and the Drive permission alert, each on
    /// its own view (one view presents one sheet or alert).
    private var driveAnchors: some View {
        ZStack {
            Color.clear.sheet(isPresented: $drivePicker) {
                DriveInsertSheet(accountId: signingAccountId,
                                 onInsert: insertFromDrive,
                                 onUpload: { urls in loadThenUpload(urls) })
            }
            // Cancel leaves the card as it is, unsent. The send goes once the
            // sheet is gone, so a passphrase sheet can follow it.
            Color.clear.sheet(item: $driveShare, onDismiss: {
                if driveShareApproved { resumeHeldFinish() } else { driveHeldFinish = nil }
                driveShareApproved = false
            }) { prompt in
                DriveShareSheet(prompt: prompt, onSend: { driveShareApproved = true })
            }
            Color.clear.alert("Allow Google Drive access?",
                              isPresented: Binding(get: { drivePending != nil },
                                                   set: { if !$0 { drivePending = nil } }),
                              presenting: drivePending) { action in
                Button("Continue in Browser") { grantDrive(then: action) }
                Button("Cancel", role: .cancel) {
                    if case .upload(let files) = action {
                        error = "Not added: " + files.map(\.filename).joined(separator: ", ")
                    }
                }
            } message: { _ in
                Text(DriveAuthorization.explanation(accountId: signingAccountId))
            }
        }
    }

    /// Runs a Drive action, asking for the account's Drive permission first
    /// when it has none.
    private func runDrive(_ action: ComposeDriveAction) {
        guard store.hasDrivePermission(accountId: signingAccountId) else {
            drivePending = action
            return
        }
        switch action {
        case .picker:
            drivePicker = true
        case .upload(let files):
            let account = signingAccountId
            driveBusy += 1
            Task { @MainActor in
                defer { driveBusy -= 1 }
                do {
                    insertFromDrive(try await store.uploadToDrive(files, accountId: account), .link)
                } catch DriveError.notGranted {
                    drivePending = action
                } catch {
                    self.error = MailStore.driveMessage(for: error)
                }
            }
        }
    }

    private func grantDrive(then action: ComposeDriveAction) {
        let account = signingAccountId
        Task { @MainActor in
            do {
                try await store.allowDrive(accountId: account)
                runDrive(action)
            } catch {
                self.error = MailStore.driveMessage(for: error)
            }
        }
    }

    /// Picked files: links at the caret, or their bytes as attachments.
    private func insertFromDrive(_ files: [DriveFile], _ mode: DriveInsertMode) {
        guard !files.isEmpty else { return }
        if mode == .link {
            let next = DriveClient.insertingLinks(files, into: body_, atUTF16: bodySelection.location)
            setBody(next.body, caretUTF16: next.caret)
            bodyFocused = true
            scheduleAutosave()
            return
        }
        let account = signingAccountId
        driveBusy += 1
        Task { @MainActor in
            defer { driveBusy -= 1 }
            do {
                restoredAttachments += try await store.driveAttachments(files, accountId: account)
                scheduleAutosave()
            } catch {
                self.error = MailStore.driveMessage(for: error)
            }
        }
    }

    /// Local files to put in My Drive as links (Upload tab, or over 25 MB).
    private func loadThenUpload(_ urls: [URL]) {
        driveBusy += 1
        Task.detached { [urls] in
            let files = urls.compactMap { url -> MIMEBuilder.Attachment? in
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                // Mapped, not copied: these files can be large.
                guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
                let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType
                    ?? "application/octet-stream"
                return .init(filename: url.lastPathComponent, mimeType: mime, data: data)
            }
            await MainActor.run {
                driveBusy -= 1
                if files.count < urls.count { error = "Some files couldn’t be read." }
                if !files.isEmpty { runDrive(.upload(files)) }
            }
        }
    }

    /// Every To, Cc and Bcc address the message would go to now.
    private var driveRecipients: [String] {
        let lists = [toTokens + Self.typedRecipient(toDraft), ccTokens + Self.typedRecipient(ccDraft),
                     bccTokens + Self.typedRecipient(bccDraft)]
        var seen = Set<String>()
        return lists.flatMap { AddressHeader.entries($0.joined(separator: ", ")) }
            .compactMap { $0.mailbox?.address }
            .filter { seen.insert($0.lowercased()).inserted }
    }

    /// Gmail's check before a message with Drive links goes: true while it
    /// runs or its dialog is up (the send waits). Sharing changes only from
    /// the dialog.
    private func waitsForDriveAccess(_ kind: ComposeSignedFinish) -> Bool {
        guard !driveChecked else { return false }
        // A second ⌘↩ while the check runs waits with the first.
        if driveChecking || driveShare != nil { return true }
        // A send refused anyway (no recipient, an invalid one, Encrypt
        // blocked) shares nothing: it fails its own way first.
        let recipients = driveRecipients
        guard !recipients.isEmpty, !encryptionBlocksSend, !(signsOutgoing && signKey == nil),
              !(toTokens.isEmpty && !toDraft.contains("@") && bccTokens.isEmpty && !bccDraft.contains("@")),
              Self.invalidChips(toTokens + ccTokens + bccTokens).isEmpty,
              !DriveClient.fileIds(inBody: body_).isEmpty else { return false }
        driveChecking = true
        driveSnapshot = driveCheckKey
        let (body, account) = (body_, signingAccountId)
        let bcc = Set(AddressHeader.entries((bccTokens + Self.typedRecipient(bccDraft)).joined(separator: ", "))
            .compactMap { $0.mailbox?.address.lowercased() })
        Task { @MainActor in
            let lacking = await store.driveFilesWithoutAccess(body: body, recipients: recipients,
                                                              accountId: account)
            driveChecking = false
            driveHeldFinish = kind
            if lacking.isEmpty {
                resumeHeldFinish()
            } else {
                driveShare = DriveSharePrompt(lacking: lacking, accountId: account, bcc: bcc)
            }
        }
        return true
    }

    private var driveCheckKey: String { body_ + "\u{0}" + driveRecipients.joined(separator: ",") }

    /// The held send or schedule goes on, past the Drive check; checked
    /// again when the body or the recipients changed meanwhile.
    private func resumeHeldFinish() {
        guard let kind = driveHeldFinish else { return }
        driveHeldFinish = nil
        driveChecked = driveSnapshot == driveCheckKey
        defer { driveChecked = false }
        switch kind {
        case .send: send()
        case .schedule(let date): scheduleSend(at: date)
        }
    }

    private func scheduleSend(at date: Date) {
        guard !holdsPlaintextForPGPDefault else { return }
        if waitsForDriveAccess(.schedule(date)) { return }
        if protectsOutgoing { return requestProtection(.schedule(date)) }
        guard beginFinish(.schedule) else { return }
        guard let pending = buildPendingSend(),
              store.scheduleSend(pending, at: date, retiringLocalID: localDraft?.id,
                                 retiringEncryptedID: encryptedDraft?.id) else {
            abortFinish()
            return
        }
        localDraft = nil
        encryptedDraft = nil
        close()
    }
}

/// A Drive action of the composer waiting for the Drive permission.
private enum ComposeDriveAction {
    case picker
    /// Local files to upload to My Drive and insert as links.
    case upload([MIMEBuilder.Attachment])
}

/// A send or schedule that waits for its OpenPGP signature.

private enum ComposeSignedFinish: Identifiable, Equatable {
    case send
    case schedule(Date)

    var id: String {
        switch self {
        case .send: return "send"
        case .schedule(let date): return "schedule-\(date.timeIntervalSince1970)"
        }
    }

    var finish: ComposeFinish {
        switch self {
        case .send: return .send
        case .schedule: return .schedule
        }
    }
}

// MARK: - Subject field (BiDi base writing direction)

/// Borderless subject field with per-content base writing direction.
/// SwiftUI `TextField` can right-align RTL but leaves base direction LTR, so
/// Hebrew subjects with Latin/punctuation still reorder wrong.
struct ComposeSubjectField: NSViewRepresentable {
    @Binding var text: String
    @AppStorage(ComposeSpellCheck.spellingKey) private var spellCheck = true
    @AppStorage(ComposeSpellCheck.grammarKey) private var grammarCheck = true
    @AppStorage(ComposeSpellLanguages.storageKey) private var spellLanguages = ""

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> NSTextField {
        let field = SubjectTextField(string: text)
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 14, weight: .semibold)
        field.textColor = .labelColor
        field.placeholderString = "Subject"
        field.setAccessibilityIdentifier("composeSubject")
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.cell?.usesSingleLineMode = true
        field.delegate = context.coordinator
        applyDirection(to: field, text: text)
        applySpellCheck(to: field, context: context)
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.text = $text
        if field.stringValue != text {
            field.stringValue = text
        }
        applyDirection(to: field, text: text)
        applySpellCheck(to: field, context: context)
    }

    /// The subject's editor is its own, so a live Settings change reaches an
    /// active editing session. Only on change: every keystroke updates this
    /// view, and re-applying would undo a per-field Edit menu toggle.
    private func applySpellCheck(to field: NSTextField, context: Context) {
        let options = ComposeSpellCheck.Options(spelling: spellCheck, grammar: grammarCheck,
                                                languages: spellLanguages)
        guard context.coordinator.appliedSpellOptions != options,
              let cell = field.cell as? SubjectTextFieldCell else { return }
        ComposeSpellCheck.apply(options, to: cell.subjectEditor)
        context.coordinator.appliedSpellOptions = options
    }

    private func applyDirection(to field: NSTextField, text: String) {
        let direction: NSWritingDirection
        let alignment: NSTextAlignment
        switch TextDirection.base(of: text) {
        case .rtl:
            direction = .rightToLeft
            alignment = .right
        case .ltr:
            direction = .leftToRight
            alignment = .left
        case .neutral:
            direction = .natural
            alignment = .natural
        }
        // While a field editor is live, touch ONLY the editor. Writing
        // alignment/baseWritingDirection on the field itself goes through the
        // cell and ends the editing session — the first typed character flips
        // neutral→LTR, and that write silently dropped keyboard focus (the
        // "subject unselects while I type" glitch). The field-level values
        // catch up on the next update after editing ends.
        if let editor = field.currentEditor() {
            if editor.baseWritingDirection != direction {
                editor.baseWritingDirection = direction
            }
            if editor.alignment != alignment {
                editor.alignment = alignment
            }
        } else {
            if field.baseWritingDirection != direction {
                field.baseWritingDirection = direction
            }
            if field.alignment != alignment {
                field.alignment = alignment
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var text: Binding<String>
        var appliedSpellOptions: ComposeSpellCheck.Options?
        init(text: Binding<String>) { self.text = text }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            text.wrappedValue = field.stringValue
        }

    }
}

/// Subject field with its own field editor. The window's shared field editor
/// also serves To/Cc/search, where spell checking would underline addresses;
/// a dedicated one keeps the checks on from focus (not first keystroke) and
/// never leaks them to other fields.
final class SubjectTextField: NSTextField {
    override class var cellClass: AnyClass? {
        get { SubjectTextFieldCell.self }
        set { super.cellClass = newValue }
    }
}

final class SubjectTextFieldCell: NSTextFieldCell {
    lazy var subjectEditor: NSTextView = {
        let editor = MultilingualSpellTextView()
        editor.isFieldEditor = true
        return editor
    }()

    override func fieldEditor(for controlView: NSView) -> NSTextView? {
        subjectEditor
    }
}

/// The view the compose signature menu pops up from.
final class SignatureMenuAnchor {
    weak var view: NSView?
}

private struct SignatureMenuAnchorView: NSViewRepresentable {
    let anchor: SignatureMenuAnchor

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        anchor.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        anchor.view = view
    }
}

/// A menu item that runs a closure; a check mark when `checked`.
@MainActor
private final class ClosureMenuItem: NSMenuItem {
    private let handler: @MainActor () -> Void

    init(title: String, checked: Bool, handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
        state = checked ? .on : .off
    }

    required init(coder: NSCoder) {
        fatalError("not used")
    }

    @objc private func fire() { handler() }
}
