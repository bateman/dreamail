import AppKit
import Foundation
import GRDB
import Observation

// MARK: - What the panel shows

enum ChatSpaceKind: Equatable, Sendable {
    case directMessage, groupChat, space

    var title: String {
        switch self {
        case .directMessage: return "Direct message"
        case .groupChat: return "Group chat"
        case .space: return "Space"
        }
    }
}

/// One conversation as the list shows it: from `ChatStore` (the demo's
/// are in memory).
struct ChatSpaceItem: Identifiable, Equatable, Sendable {
    /// `account|spaces/…`: two accounts can share a space.
    var id: String { accountId + "|" + name }
    let accountId: String
    /// The API's resource name, `spaces/…`.
    let name: String
    var kind: ChatSpaceKind
    var displayName: String
    /// `lastActiveTime`; nil or the Unix epoch for a space never used.
    var lastActive: Date?
    /// Last message's sender first name and text, already plain.
    var preview: String?
    var unread = false
    /// An unread @mention of the user (counts in the badge for spaces).
    var mentioned = false
    /// A DM with a Chat app (`singleUserBotDm`): never listed in v1.
    var isBotDm = false
    var historyOff = false
    var memberCount: Int?
    /// A DM's other person, `users/{id}`: whose photo the row shows.
    var dmUser: String?
}

struct ChatMessageItem: Identifiable, Equatable, Sendable {
    enum State: Equatable, Sendable { case sent, sending, failed }

    let id: String
    let senderName: String
    let isOwn: Bool
    /// `users/{id}`, when Google names the sender: whose photo shows.
    var senderUser: String?
    let created: Date
    var text: String
    var syntax: ChatMarkup.Syntax = .chat
    var edited = false
    /// Content the client cannot show: "Message with a card",
    /// "Attachment: report.pdf".
    var placeholder: String?
    var threadReply = false
    /// `spaces/{space}/threads/{thread}`, when known.
    var threadName: String?
    /// Google's counts (the demo's own); `mine` only where known.
    var reactions: [ChatReaction] = []
    /// Drive, Meet, Calendar, Chat and Gmail links, shown as chips.
    var richLinks: [ChatRichLink] = []
    /// Images, files, Drive files and GIFs (DEC-144).
    var attachments: [ChatAttachment] = []
    /// Who each "@Name" mentions, in order; nil where unknown (DEC-154).
    var mentions: [ChatCompose.Pick]? = nil
    var state: State = .sent
    /// From someone else, after the read time: the "Unread" line goes
    /// above the first one (§10.4).
    var unread = false
}

extension ChatMessageItem {
    /// One header (name, time, photo) for consecutive messages from one
    /// sender within 5 minutes (§10.4). A sender is their user id, so two
    /// people with one name never share a header or a photo; the user's own
    /// messages (sent ones carry no id yet) are one sender.
    static func startsGroup(_ messages: [ChatMessageItem], at index: Int) -> Bool {
        guard index > 0 else { return true }
        let previous = messages[index - 1], current = messages[index]
        func sender(_ m: ChatMessageItem) -> String { m.isOwn ? "" : "|" + (m.senderUser ?? m.senderName) }
        return sender(previous) != sender(current)
            || current.created.timeIntervalSince(previous.created) > 5 * 60
    }

    /// The text as read, then the links its chips replaced, one per line:
    /// Copy text and Reply.
    var copyText: String {
        let body = text.isEmpty ? (placeholder ?? "")
            : ChatMarkup.plain(ChatMarkup.parse(text, syntax: syntax), lines: true)
        return ([body].filter { !$0.isEmpty } + richLinks.map(\.uri)).joined(separator: "\n")
    }
}

/// List order (§10.3, DEC-118): newest first; never-used spaces (no time,
/// or the Unix epoch) at the bottom; DMs with apps left out.
enum ChatSpaceOrder {
    static func isNeverUsed(_ date: Date?) -> Bool {
        guard let date else { return true }
        return date.timeIntervalSince1970 <= 0
    }

    static func listed(_ spaces: [ChatSpaceItem]) -> [ChatSpaceItem] {
        let shown = spaces.filter { !$0.isBotDm }
        let used = shown.filter { !isNeverUsed($0.lastActive) }
            .sorted { ($0.lastActive!, $1.id) > ($1.lastActive!, $0.id) }
        let never = shown.filter { isNeverUsed($0.lastActive) }
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        return used + never
    }
}

/// The rail button's indicator (§10.1, DEC-118): a number for unread DMs
/// and group chats plus spaces with an unread @mention; a dot for other
/// unread space activity when the number is zero; nothing otherwise.
enum ChatBadge: Equatable {
    case none, dot, count(Int)

    static func value(_ spaces: [ChatSpaceItem]) -> ChatBadge {
        let listed = spaces.filter { $0.unread && !$0.isBotDm }
        let counted = listed.filter { $0.kind != .space || $0.mentioned }.count
        if counted > 0 { return .count(counted) }
        return listed.isEmpty ? .none : .dot
    }

    /// "3 unread conversations", for VoiceOver.
    var accessibilityValue: String {
        switch self {
        case .none: return ""
        case .dot: return "new activity in spaces"
        case .count(let n): return n == 1 ? "1 unread conversation" : "\(n) unread conversations"
        }
    }
}

// MARK: - Panel geometry

/// Where the Chat panel sits (owner's decision of 3 December 2026, DEC-118,
/// "as Gmail"): a card docked at the window's bottom-trailing corner, like
/// the compose card (DEC-105), never a replacement of the mail columns.
/// Cards line up along the bottom from the right: the compose card takes
/// the rightmost place and the Chat card sits to its left. Where the Chat
/// card does not fit there, it shrinks to its title bar ("Chat" and the
/// unread badge); a click on the bar opens it again (the compose card is
/// minimized to make room). They never overlap, and nothing is lost: the
/// open conversation and the text being written stay. Full screen covers
/// the sidebar, the list and the reading pane (the rail stays), list and
/// conversation side by side when both fit.
enum ChatPanelLayout {
    static let cardWidth: CGFloat = 360
    /// The Chat card keeps its own height: only compose grew to 580 (0.8.2).
    static let cardHeight: CGFloat = 500
    /// Between the Chat card and a compose card beside it.
    static let gap: CGFloat = 12
    static let listWidth: CGFloat = 320
    static let conversationMinWidth: CGFloat = 420
    /// The title bar alone (collapsed), as the minimized compose strip.
    static let barWidth: CGFloat = 220
    static let barMinWidth: CGFloat = 100
    static let barHeight: CGFloat = 40

    struct Frame: Equatable {
        var width: CGFloat
        var height: CGFloat
        /// From the host's trailing edge.
        var trailing: CGFloat
        var bottom: CGFloat
        /// Full screen only: list and conversation in two columns.
        var sideBySide: Bool
        /// Only the title bar: no room beside the compose card.
        var collapsed = false
    }

    /// `composeSpan`: how far the compose card reaches from the host's
    /// trailing edge (its trailing gutter plus its width), nil when no
    /// compose card is open. `minimized`: the bar where the card would be.
    static func frame(host: CGSize, fullScreen: Bool, composeSpan: CGFloat?, minimized: Bool) -> Frame {
        let card = frame(host: host, fullScreen: fullScreen, composeSpan: composeSpan)
        guard minimized, !card.collapsed else { return card }
        return Frame(width: max(barMinWidth, min(barWidth, card.width)), height: barHeight, trailing: card.trailing,
                     bottom: card.bottom, sideBySide: false, collapsed: true)
    }

    static func frame(host: CGSize, fullScreen: Bool, composeSpan: CGFloat?) -> Frame {
        let pad = ComposePlacement.floatingTrailingPadding
        let bottom = ComposePlacement.floatingBottomPadding
        if fullScreen {
            // Left of an open compose card here too: never under it.
            let trailing = composeSpan.map { $0 > 0 ? $0 + gap : pad } ?? pad
            let width = max(0, host.width - trailing - pad)
            return Frame(width: width,
                         height: ComposePlacement.fullScreenCardHeight(hostHeight: host.height),
                         trailing: trailing, bottom: bottom,
                         sideBySide: width >= listWidth + conversationMinWidth)
        }
        let measured = host.width > 1
        let height = ComposePlacement.effectiveFloatingCardHeight(
            hostHeight: host.height, preferred: cardHeight)
        guard let span = composeSpan, span > 0 else {
            let width = measured ? max(0, min(cardWidth, host.width - pad * 2)) : cardWidth
            return Frame(width: width, height: height, trailing: pad, bottom: bottom, sideBySide: false)
        }
        let trailing = span + gap
        let room = measured ? host.width - trailing - pad : .greatestFiniteMagnitude
        if room >= cardWidth {
            return Frame(width: cardWidth, height: height, trailing: trailing, bottom: bottom,
                         sideBySide: false)
        }
        return Frame(width: max(barMinWidth, min(barWidth, room)), height: barHeight, trailing: trailing,
                     bottom: bottom, sideBySide: false, collapsed: true)
    }
}

// MARK: - Keys

/// Who gets a key press while the Chat panel is open. The mail columns stay
/// usable beside the panel, so a key goes to mail unless the focus is in
/// the panel; there, no mail shortcut fires on a chat row (§16).
enum ChatPanelKeys {
    enum Route: Equatable {
        /// Not the panel's: the mail key handling runs as without Chat.
        case mail
        /// The panel's own views handle it (list keys, typing).
        case panel
        /// Esc while not typing (owner's change of 3 December 2026).
        case closePanel
        /// Esc in the compose box: leave the box, the panel stays.
        case leaveCompose
        /// Shift+Return in the compose box: a new line (Return sends, §10.5).
        case newLine
        /// ⌘B, ⌘I, ⌘⇧X in the compose box, as Google Chat web.
        case format(ChatCompose.Style)
        /// The @mention list is open: ↑/↓ move, Return or Tab pick, Esc closes.
        case mentionMove(Int)
        case mentionPick
        case mentionClose
        /// ↑ in the empty compose box: edit the user's last message, as
        /// Google Chat web (DEC-154).
        case editLast
    }

    static let escape: UInt16 = 53
    static let returnKey: UInt16 = 36
    static let tab: UInt16 = 48
    static let up: UInt16 = 126
    static let down: UInt16 = 125

    static func route(keyCode: UInt16, shift: Bool, command: Bool = false, panelShown: Bool,
                      panelHasFocus: Bool, editingText: Bool, mentionOpen: Bool = false,
                      composeEmpty: Bool = false) -> Route {
        guard panelShown, panelHasFocus else { return .mail }
        if editingText, command {
            switch (keyCode, shift) {
            case (11, false): return .format(.bold)      // B
            case (34, false): return .format(.italic)    // I
            case (7, true): return .format(.strike)      // X
            default: break
            }
        }
        if editingText, mentionOpen {
            switch keyCode {
            case up: return .mentionMove(-1)
            case down: return .mentionMove(1)
            case returnKey where !shift, tab: return .mentionPick
            case escape: return .mentionClose
            default: break
            }
        }
        if keyCode == escape { return editingText ? .leaveCompose : .closePanel }
        if keyCode == returnKey, shift, editingText { return .newLine }
        if keyCode == up, editingText, composeEmpty, !shift, !command { return .editLast }
        return .panel
    }
}

// MARK: - Panel state

/// The Chat panel's state and data. Under `DREAMAIL_DEMO=1` it shows
/// `ChatDemo`'s fictional conversations, in memory, and sends through
/// `ChatDemo.transport`, a fake that echoes. Otherwise the conversations
/// are those of the connected accounts, from `ChatIntegration` (its cache
/// and polling), and Send needs `chat.messages.create` (DEC-141).
@MainActor
@Observable
final class ChatShell {
    static let shared: ChatShell = {
        // Copies of files attached in a previous run.
        ChatUpload.sweep()
        let shell = ChatShell(demo: DemoSeed.isActive, integration: DemoSeed.isActive ? nil : .shared)
        shell.contactPhotos = DemoSeed.isActive ? ContactsDemo.integration.photos : ContactsIntegration.shared.photos
        return shell
    }()

    /// Where a person without a Chat photo finds one: their Google
    /// contact's (DEC-161). Nil in tests.
    @ObservationIgnored var contactPhotos: ContactPhotos?

    var panelShown = false {
        didSet {
            if !panelShown { fullScreen = false; minimized = false }
            if panelShown, !oldValue { integration?.pollNow(); markSeen() }
        }
    }
    var fullScreen = false
    /// Only the title bar, as Gmail Chat's minimize: the conversation,
    /// draft and scroll stay for the session; nothing is marked read.
    var minimized = false {
        didSet { if !minimized, oldValue { integration?.pollNow(); markSeen() } }
    }
    /// The open card: shown, not minimized. What marks messages read.
    var panelVisible: Bool { panelShown && !minimized }
    /// The message at the top of each conversation's view, so a restored
    /// card shows what it showed (`ChatConversationView`).
    @ObservationIgnored var scrollAnchors: [String: String] = [:]
    /// The open conversation; nil shows the list.
    var openedId: String? {
        didSet {
            // Opening a conversation shows its end; only a restore keeps the place.
            scrollAnchors = [:]
            if openedId == nil { markReadTask?.cancel(); integration?.close() }
        }
    }
    /// The compose box's text per conversation, in memory only (§10.5).
    var drafts: [String: String] = [:]
    /// The @mentions picked per conversation, in order; in
    /// memory only, gone with the draft on sending (DEC-150).
    var mentionPicks: [String: [ChatCompose.Pick]] = [:]
    /// The open @mention list, if any.
    var mention: MentionList?
    /// The format bar above the compose field (Chat web's "A").
    var formatBarShown = false
    /// The demo's last sent text as sent, for the UI tests only (fictional
    /// people; never with a real account).
    var demoSentText: String?
    /// Messages sending, not sent, or sent and not yet in the cache, per
    /// conversation; in memory only.
    var outbox: [String: [ChatMessageItem]] = [:]
    /// Files attached in the compose box, per conversation; in memory only.
    var uploads: [String: [ChatUpload]] = [:]
    /// The compose field has the focus: where ⌘V attaches files.
    @ObservationIgnored var composeFocused = false
    /// Conversations whose Send is uploading its files.
    var uploadingSend: Set<String> = []
    /// Each running upload, by chip: removing the chip cancels it.
    @ObservationIgnored var uploadTasks: [UUID: Task<Result<GChatAttachmentRef, Error>, Never>] = [:]
    /// The uploaded files of a message in the outbox, by message id: what
    /// Retry sends again.
    @ObservationIgnored var outboxRefs: [String: [GChatAttachmentRef]] = [:]
    /// The thread Reply chose, per conversation (named spaces only).
    var replyThread: [String: String] = [:]
    /// Bumped by Reply: the compose box takes the focus.
    var composeFocusRequest = 0
    /// What this Mac knows of a message's reactions beyond the cache's
    /// counts, by message id: who reacted and the user's own (from
    /// reactions.list), or a change made here. In memory only.
    var reactionDetails: [String: ReactionDetail] = [:]
    /// A reaction that could not be changed, or an attachment that could
    /// not be opened, per conversation.
    var reactionNotice: [String: String] = [:]
    /// The images shown, by `imageKey`; in memory only (the cache keeps
    /// them on disk, encrypted).
    var images: [String: NSImage] = [:]
    /// When an image last failed to load, by `imageKey`.
    @ObservationIgnored var failedImages: [String: Date] = [:]
    /// The link previews shown, by `linkPreviewKey`; in memory only.
    var linkPreviews: [String: ShownLinkPreview] = [:]
    /// When a link had no preview or failed, by `linkPreviewKey`.
    @ObservationIgnored var failedLinkPreviews: [String: Date] = [:]
    /// How often the user reacted with each emoji here: the hover bar's
    /// quick reactions. Kept in the defaults, except in the demo.
    var reactionUsage: [String: Int] {
        didSet { if integration != nil { UserDefaults.standard.set(reactionUsage, forKey: Self.usageKey) } }
    }
    @ObservationIgnored fileprivate var reacting: Set<String> = []
    @ObservationIgnored fileprivate var loadingReactions: Set<String> = []
    /// Bumped by each change made here, per message: a read of who reacted
    /// started before one never overwrites it.
    @ObservationIgnored fileprivate var reactionChanges: [String: Int] = [:]
    @ObservationIgnored fileprivate var noticeSerial = 0
    private var demoSpaces: [ChatSpaceItem]
    private var demoMessages: [String: [ChatMessageItem]]
    private let demoAvatars: [String: NSImage]
    /// The real conversations; nil in the demo and in tests.
    let integration: ChatIntegration?
    /// The fake transport in the demo; nil: Send is off.
    let transport: ChatTransport?
    /// The panel card's frame in its window's coordinates, and that window,
    /// for key routing.
    @ObservationIgnored var panelWindowFrame: CGRect = .zero
    @ObservationIgnored weak var panelWindow: NSWindow?
    /// A focusable view covering the card: where Esc in the compose box
    /// leaves the focus, so the next Esc still belongs to the panel.
    @ObservationIgnored weak var focusAnchor: NSView?
    /// The panel's list has SwiftUI focus (its first responder is not
    /// always a view inside the card).
    @ObservationIgnored var listFocused = false
    /// How long an opened conversation stays on screen before it is marked
    /// read (§12): 1 s, Chat's own rule; mail's "Mark a conversation as
    /// read" setting (DEC-123) is for the reading pane.
    static let markReadDwell: UInt64 = 1_000_000_000
    /// The 1 s dwell before an opened conversation is marked read.
    @ObservationIgnored private var markReadTask: Task<Void, Never>?
    /// `markSeen`'s dwell, apart from `open`'s (which also loads the messages).
    @ObservationIgnored private var seenTask: Task<Void, Never>?
    /// Messages scheduled to send later, soonest first (DEC-153).
    var scheduledMessages: [ChatScheduledRecord] = []
    /// Scheduled messages posting right now: shown in the outbox meanwhile.
    var scheduleSending: Set<String> = []
    /// Per conversation, the scheduled message whose text is in the field
    /// for editing: paused until the field is sent or scheduled.
    var scheduleEditing: [String: String] = [:]
    @ObservationIgnored var scheduleTimer: Task<Void, Never>?
    /// Bumped by each change made here: a database read started before it
    /// is stale.
    @ObservationIgnored var scheduleRevision = 0
    /// Where they are kept: the encrypted database; nil in the demo and in
    /// tests (memory only).
    @ObservationIgnored let scheduleDatabase: (@MainActor () -> any DatabaseWriter)?
    @ObservationIgnored let scheduleClock: @MainActor () -> Date
    /// The message whose text is being edited in its row (DEC-154); its
    /// text and picks are the field `editKey(spaceId)`'s.
    var editing: Editing?
    /// The edit field has the focus: where Esc cancels and ⌘B formats.
    @ObservationIgnored var editFocused = false
    /// Text saved and not yet confirmed, by message id: shown at once,
    /// put back on failure.
    var editedText: [String: String] = [:]
    /// Messages being deleted: hidden at once, back on failure.
    var deletedIds: Set<String> = []

    init(demo: Bool, integration: ChatIntegration? = nil, now: Date = AppClock.now,
         demoTransport: ChatTransport = ChatDemo.transport,
         scheduleDatabase: (@MainActor () -> any DatabaseWriter)? = nil,
         scheduleClock: @escaping @MainActor () -> Date = { Date() }) {
        self.integration = demo ? nil : integration
        let stored = demo ? nil : integration.flatMap { $0.deps.enabled ? $0.deps.database : nil }
        self.scheduleDatabase = scheduleDatabase ?? stored
        self.scheduleClock = scheduleClock
        if demo {
            demoSpaces = ChatDemo.spaces(now: now)
            demoMessages = ChatDemo.messages(now: now)
            demoAvatars = ChatDemo.avatars().compactMapValues { NSImage(data: $0) }
            transport = demoTransport
            reactionUsage = [:]
            for message in demoMessages.values.joined() {
                guard let names = ChatDemo.reactors[message.id] else { continue }
                reactionDetails[message.id] = ReactionDetail(
                    base: message.reactions, reactions: message.reactions,
                    names: Dictionary(names.map { ($0.emoji, $0.names) }, uniquingKeysWith: { a, _ in a }),
                    at: .distantFuture)
            }
        } else {
            demoSpaces = []
            demoMessages = [:]
            demoAvatars = [:]
            transport = nil
            reactionUsage = (UserDefaults.standard.dictionary(forKey: Self.usageKey) as? [String: Int]) ?? [:]
        }
        self.integration?.onForget = { [weak self] in self?.forget(accountId: $0) }
        self.integration?.onRefusal = { [weak self] in self?.dropFiles(accountId: $0) }
        loadScheduled()
    }

    /// Google refused the account (DEC-119): its files leave the Mac and
    /// memory (uploads cancelled, copies deleted, uploaded references and
    /// thumbnails dropped), but typed text, the chips' names and unsent
    /// messages stay, as a draft does in Google Chat; reconnecting fixes the
    /// account. A chip without its file cannot be sent and says why.
    func dropFiles(accountId: String) {
        let mine = { (key: String) in key.hasPrefix(accountId + "|") }
        // Scheduled messages went with the spaces (cascade).
        forgetScheduled(accountId: accountId)
        for (key, files) in uploads where mine(key) {
            uploads[key] = files.map { file in
                uploadTasks.removeValue(forKey: file.id)?.cancel()
                file.discard()
                images[Self.uploadKey(file.id)] = nil
                var dropped = file
                dropped.file = nil
                dropped.state = .failed("Reconnect Google Chat in Settings, then attach it again")
                return dropped
            }
        }
        for (key, items) in outbox where mine(key) {
            for item in items {
                outboxRefs[item.id] = nil
                for shown in item.attachments { images[Self.imageKey(item, shown)] = nil }
            }
        }
    }

    /// An account disconnected or removed: what the panel kept of it in
    /// memory goes too. Who reacted goes for every account: it is read
    /// again when shown.
    func forget(accountId: String) {
        let mine = { (key: String) in key.hasPrefix(accountId + "|") }
        drafts = drafts.filter { !mine($0.key) }
        for (key, items) in outbox where mine(key) { items.forEach { outboxRefs[$0.id] = nil } }
        outbox = outbox.filter { !mine($0.key) }
        for (key, files) in uploads where mine(key) {
            for file in files {
                uploadTasks.removeValue(forKey: file.id)?.cancel()
                file.discard()
            }
        }
        uploads = uploads.filter { !mine($0.key) }
        if let open = editing?.spaceId, mine(open) { editing = nil }
        replyThread = replyThread.filter { !mine($0.key) }
        mentionPicks = mentionPicks.filter { !mine($0.key) }
        if let open = mention?.spaceId, mine(open) { mention = nil }
        reactionNotice = reactionNotice.filter { !mine($0.key) }
        // Their rows went with the account's (cascade).
        forgetScheduled(accountId: accountId)
        reactionDetails = [:]
        images = [:]
        failedImages = [:]
        linkPreviews = [:]
        failedLinkPreviews = [:]
    }

    var spaces: [ChatSpaceItem] { integration?.spaces ?? demoSpaces }
    /// The cached (or demo) messages, then the outbox's not yet among them.
    var messages: [String: [ChatMessageItem]] {
        var all = integration?.messages ?? demoMessages
        for (id, items) in outbox {
            let known = Set((all[id] ?? []).map(\.id))
            all[id, default: []] += items.filter { !known.contains($0.id) }
        }
        guard !editedText.isEmpty || !deletedIds.isEmpty else { return all }
        return all.mapValues { items in
            items.compactMap { item in
                guard !deletedIds.contains(item.id) else { return nil }
                guard let text = editedText[item.id] else { return item }
                var shown = item
                shown.text = text
                shown.edited = true
                return shown
            }
        }
    }

    /// The rail button: with the switch on, in the demo, or with a personal
    /// account (§10.1); never with the switch off.
    static func railShown(enabled: Bool, demo: Bool, accountIds: [String]) -> Bool {
        enabled && (demo || accountIds.contains(where: ChatFeatures.isOffered(accountId:)))
    }

    /// The rail's scope: every account (nil), or one; only accounts the app
    /// has (`accounts`).
    func listed(scope: String?, accounts: [String]) -> [ChatSpaceItem] {
        ChatSpaceOrder.listed(inScope(scope, accounts))
    }

    func badge(scope: String?, accounts: [String]) -> ChatBadge {
        ChatBadge.value(inScope(scope, accounts))
    }

    private func inScope(_ scope: String?, _ accounts: [String]) -> [ChatSpaceItem] {
        spaces.filter { accounts.contains($0.accountId) && (scope == nil || $0.accountId == scope) }
    }

    func space(_ id: String) -> ChatSpaceItem? { spaces.first { $0.id == id } }

    /// A person's stored photo (the demo's drawn ones), else their Google
    /// contact's (DEC-161); nil: initials.
    func avatar(accountId: String, user: String?) -> NSImage? {
        guard let user else { return nil }
        let key = accountId + "|" + user
        return (integration.map { $0.avatars[key] } ?? demoAvatars[key]) ?? contactPhotos?.photo(chatUser: user)
    }

    /// The rail button and ⌥⌘J: a minimized card opens again, as its bar's click.
    func toggle() { if minimized { minimized = false } else { panelShown.toggle() } }

    /// Opens a conversation: its messages, read again from Google, and
    /// after a 1 s dwell with the app frontmost it is marked read (§12).
    /// The demo marks it read in memory at once.
    func open(_ id: String) {
        guard let space = self.space(id) else { return }
        openedId = id
        mention = nil
        reactionNotice[id] = nil
        guard let integration else {
            if let index = demoSpaces.firstIndex(where: { $0.id == id }) {
                demoSpaces[index].unread = false
                demoSpaces[index].mentioned = false
            }
            return
        }
        markReadTask?.cancel()
        markReadTask = Task { [weak self] in
            await integration.open(space.key)
            try? await Task.sleep(nanoseconds: Self.markReadDwell)
            guard let self, !Task.isCancelled, self.openedId == id, self.panelVisible,
                  NSApp?.isActive ?? false else { return }
            // Only the dwell is cancelled by leaving: a request already sent
            // runs to its end in a task of its own.
            Task { await integration.markRead(space.key) }
        }
    }

    /// Gmail marks a conversation read once it is seen, not only when it
    /// is picked from the list: the card shown or restored on it, a message
    /// arriving while it is on screen, the app coming to the front. Not
    /// while closed, minimized or in the background; the same 1 s dwell
    /// as `open` (the demo at once).
    func markSeen() {
        guard panelVisible, let id = openedId, space(id)?.unread == true else { return }
        guard integration != nil else { return markRead(id) }
        seenTask?.cancel()
        seenTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.markReadDwell)
            guard let self, !Task.isCancelled, self.openedId == id, self.panelVisible,
                  NSApp?.isActive ?? false else { return }
            self.markRead(id)
        }
    }

    /// "Mark as read" in the list's menu (Gmail's label).
    func markRead(_ id: String) {
        guard let space = self.space(id) else { return }
        guard let integration else {
            if let index = demoSpaces.firstIndex(where: { $0.id == id }) {
                demoSpaces[index].unread = false
                demoSpaces[index].mentioned = false
            }
            return
        }
        Task { await integration.markRead(space.key) }
    }

    func back() { openedId = nil }

    /// What the polling reads of the panel at each tick.
    var openSpace: ChatSpaceItem.Key? {
        guard panelShown, let openedId else { return nil }
        return space(openedId)?.key
    }

    /// Whether the first responder is inside the panel card: in the card's
    /// window, its whole visible rect within the card. A mail column or the
    /// compose card never fits in it, even where the card covers part of it.
    func ownsFocus(_ responder: NSResponder?) -> Bool {
        guard panelVisible else { return false }
        let responderWindow = (responder as? NSWindow) ?? (responder as? NSView)?.window
        if listFocused, responderWindow != nil, responderWindow === panelWindow { return true }
        guard panelWindowFrame.width > 0, let view = responder as? NSView,
              let window = view.window, window === panelWindow else { return false }
        let rect = view.convert(view.visibleRect, to: nil)
        return panelWindowFrame.insetBy(dx: -1, dy: -1).contains(rect)
    }

    /// Why the send arrow is off: a grant that cannot send, or not known
    /// yet (before the first token refresh, offline).
    func sendOffReason(_ id: String) -> String {
        if let integration, let space = space(id), integration.needsSendScope(space.accountId) {
            return "Reconnect Google Chat in Settings → Accounts to send messages"
        }
        return "Sending is not available right now"
    }

    /// The demo sends; a real account needs `chat.messages.create`.
    func canSend(_ id: String) -> Bool {
        guard let integration else { return transport != nil }
        return space(id).map { integration.canSend($0.accountId) } ?? false
    }

    /// "Open in Google Chat" (§10.4): built from the space id, never taken
    /// from the server, and only for an id of letters, digits, `_` and `-`.
    nonisolated static func webURL(spaceName: String, kind: ChatSpaceKind) -> URL? {
        guard isValidSpaceName(spaceName) else { return nil }
        let id = spaceName.dropFirst("spaces/".count)
        return URL(string: "https://chat.google.com/\(kind == .directMessage ? "dm" : "room")/\(id)")
    }

    /// `spaces/` and an id of ASCII letters, digits, `_` and `-`.
    nonisolated static func isValidSpaceName(_ name: String) -> Bool {
        guard name.hasPrefix("spaces/") else { return false }
        let id = name.dropFirst("spaces/".count)
        return !id.isEmpty && id.unicodeScalars.allSatisfy { $0.isASCII
            && (CharacterSet.alphanumerics.contains($0) || $0 == "_" || $0 == "-") }
    }

    /// Google's limit on a message's text.
    static let maxBytes = 32_000

    /// Sends the conversation's draft: shown at once as "Sending…", in the
    /// thread Reply chose; on failure it stays, "Not sent", with Retry.
    /// `client-` message id as §10.5.
    /// With files attached, they upload first (their chips show the
    /// progress); if one fails, nothing is posted and the text and the
    /// chips stay, the failure on its chip.
    func send(_ id: String) async {
        func draft() -> String { wireText(id).trimmingCharacters(in: .whitespacesAndNewlines) }
        guard canSend(id), space(id) != nil, !uploadingSend.contains(id), draft().utf8.count <= Self.maxBytes,
              !draft().isEmpty || !(uploads[id] ?? []).isEmpty else { return }
        if !(uploads[id] ?? []).isEmpty {
            uploadingSend.insert(id)
            // Again for files attached while the others uploaded.
            repeat { await uploadAll(id) } while space(id) != nil
                && uploads[id]?.contains { $0.state == .waiting } == true
            uploadingSend.remove(id)
        }
        // Read again: typed or removed while the files uploaded.
        let text = draft(), files = uploads[id] ?? []
        guard canSend(id), text.utf8.count <= Self.maxBytes, !text.isEmpty || !files.isEmpty,
              files.allSatisfy({ $0.ref != nil }) else { return }
        let messageId = "client-" + UUID().uuidString.lowercased()
        drafts[id] = nil
        sentEditedField(id)
        mentionPicks[id] = nil
        if mention?.spaceId == id { mention = nil }
        uploads[id] = nil
        let thread = replyThread.removeValue(forKey: id)
        var item = ChatMessageItem(id: messageId, senderName: "You", isOwn: true, created: Date(), text: text,
                                   threadName: thread, state: .sending)
        item.attachments = files.compactMap(\.attachment)
        // Google has the files: the copies and the chips' thumbnails go.
        for file in files {
            file.discard()
            let image = images.removeValue(forKey: Self.uploadKey(file.id))
            if let shown = file.attachment, let image { images[Self.imageKey(item, shown)] = image }
        }
        outboxRefs[messageId] = files.compactMap(\.ref)
        outbox[id, default: []].append(item)
        await deliver(id, messageId: messageId)
    }

    /// Retry on a message not sent: the same ids, so a message Google
    /// already has (its answer was lost) comes back, not posted twice.
    func retry(_ id: String, messageId: String) async {
        guard canSend(id),
              let index = outbox[id]?.firstIndex(where: { $0.id == messageId && $0.state == .failed }) else { return }
        outbox[id]?[index].state = .sending
        await deliver(id, messageId: messageId)
    }

    func deliver(_ id: String, messageId: String) async {
        guard let item = outbox[id]?.first(where: { $0.id == messageId }), let space = space(id) else { return }
        // Its files were dropped (Google refused the account): never post the
        // text without them.
        if !item.attachments.isEmpty, outboxRefs[messageId] == nil, item.state != .sent {
            if let index = outbox[id]?.firstIndex(where: { $0.id == messageId }) { outbox[id]?[index].state = .failed }
            return
        }
        var sentName: String?
        let refs = outboxRefs[messageId] ?? []
        if let integration {
            sentName = try? await integration.send(space.key, text: item.text, thread: item.threadName,
                                                   messageId: messageId, attachments: refs)
        } else if let transport {
            sentName = await Self.post(text: item.text, space: space.name, thread: item.threadName,
                                       messageId: messageId, attachments: refs, transport: transport)
        }
        guard let index = outbox[id]?.firstIndex(where: { $0.id == messageId }) else { return }
        guard let sentName else {
            outbox[id]?[index].state = .failed
            return
        }
        outboxRefs[messageId] = nil
        var sent = ChatMessageItem(id: sentName, senderName: "You", isOwn: true, created: item.created,
                                   text: item.text, threadName: item.threadName)
        sent.attachments = item.attachments
        for shown in item.attachments {
            images[Self.imageKey(sent, shown)] = images.removeValue(forKey: Self.imageKey(item, shown))
        }
        outbox[id]?[index] = sent
        if let integration {
            let cached = Set((integration.messages[id] ?? []).map(\.id))
            outbox[id]?.removeAll { $0.state == .sent && cached.contains($0.id) }
        } else if let at = demoSpaces.firstIndex(where: { $0.id == id }) {
            demoSpaces[at].lastActive = Date()
            demoSpaces[at].preview = "You: " + ChatText.line(item.text.isEmpty ? item.attachments.first?.name ?? ""
                : ChatMarkup.plain(ChatMarkup.parse(item.text, name: { self.mentionName(id, user: $0) })))
            demoSentText = item.text
        }
    }

    /// Reply on a message: its text quoted into the box (`> ` lines, as
    /// plain-text mail quotes), and in a named space the reply goes in the
    /// message's thread (Google answers in threads only there).
    func reply(to message: ChatMessageItem, in id: String) {
        let plain = message.copyText
        let quote = plain.split(separator: "\n", omittingEmptySubsequences: false)
            .map { "> " + $0 }.joined(separator: "\n")
        drafts[id] = quote + "\n" + (drafts[id] ?? "")
        if space(id)?.kind == .space, let thread = message.threadName {
            replyThread[id] = thread
        }
        composeFocusRequest += 1
    }

    /// `spaces.messages.create` through the given transport (the demo's):
    /// the created message's name, or nil on any failure.
    nonisolated static func post(text: String, space: String, thread: String? = nil, messageId: String,
                                 attachments: [GChatAttachmentRef] = [], transport: ChatTransport) async -> String? {
        guard let parts = try? ChatClient.createParts(space: space, text: text, thread: thread,
                                                      messageId: messageId, attachments: attachments),
              let url = try? ChatClient.url(path: parts.path, query: parts.query) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = parts.body
        guard let reply = try? await transport.data(request),
              (reply.1 as? HTTPURLResponse)?.statusCode == 200,
              let sent = try? JSONDecoder().decode(GChatMessage.self, from: reply.0) else { return nil }
        return sent.name
    }
}

// MARK: - Formatting and @mentions (DEC-150)

extension ChatShell {
    struct MentionList: Equatable {
        let spaceId: String
        /// Where its "@" is (UTF-16) and what follows it up to the caret.
        let at: Int
        let query: String
        var highlighted = 0
    }

    /// Rows the list shows at most, as Chat web's short list.
    static let maxMentionRows = 6

    /// What Send posts: the draft with each picked "@Name" as `<users/…>`.
    func wireText(_ id: String) -> String {
        ChatCompose.wire(drafts[id] ?? "", picks: mentionPicks[id] ?? [])
    }

    /// Whom the list offers: "@all" in a named space (as Chat web), then the
    /// cached members (the demo's own).
    func members(_ id: String) -> [ChatMember] {
        let id = Self.fieldSpace(id)
        guard let space = space(id) else { return [] }
        let people = ChatCompose.listed(integration.map { $0.members[id] ?? [] } ?? ChatDemo.members[space.name] ?? [])
        return (space.kind == .space ? [ChatMember.all] : []) + people
    }

    /// A `<users/{id}>`'s name in a message: "all", or a member's.
    func mentionName(_ id: String, user: String) -> String? {
        user == "all" ? "all" : members(id).first { $0.user == "users/" + user }?.name
    }

    /// The list shows, and owns ↑/↓, Return, Tab and Esc: only in the open
    /// conversation's box.
    var mentionListShown: Bool {
        mention != nil && mention.map { Self.fieldSpace($0.spaceId) } == openedId && !mentionCandidates.isEmpty
    }

    var mentionCandidates: [ChatMember] {
        guard let mention else { return [] }
        return Array(ChatCompose.filter(members(mention.spaceId), query: mention.query).prefix(Self.maxMentionRows))
    }

    /// The field changed: opens, follows or closes the @mention list.
    func noteComposeChange(_ id: String, text: String, caret: Int) {
        guard let found = ChatCompose.mentionQuery(text: text, caret: caret) else {
            if mention != nil { mention = nil }
            return
        }
        if mention?.spaceId == id, mention?.at == found.at, mention?.query == found.query { return }
        mention = MentionList(spaceId: id, at: found.at, query: found.query)
        if mentionCandidates.isEmpty { mention = nil }
    }

    func moveMention(_ step: Int) {
        let count = mentionCandidates.count
        guard count > 0, let current = mention?.highlighted else { return }
        mention?.highlighted = (current + step + count) % count
    }

    /// The highlighted (or given) member replaces the "@…" typed, as
    /// "@Name " (Chat web's chip, as text), remembered for sending.
    func pickMention(_ member: ChatMember? = nil, textView: NSTextView?) {
        let candidates = mentionCandidates
        guard let list = mention,
              let chosen = member ?? (candidates.indices.contains(list.highlighted)
                  ? candidates[list.highlighted] : candidates.first) else { return }
        let token = "@" + chosen.name
        let range = NSRange(location: list.at, length: 1 + (list.query as NSString).length)
        mention = nil
        mentionPicks[list.spaceId, default: []].append(ChatCompose.Pick(token: token, user: chosen.user))
        apply(ChatCompose.Edit(range: range, replacement: token + " ",
                               selection: NSRange(location: list.at + (token as NSString).length + 1, length: 0)),
              in: list.spaceId, textView: textView)
    }

    /// A style from the format bar or its shortcut, on the selection.
    func format(_ style: ChatCompose.Style, in id: String, textView: NSTextView?) {
        let text = drafts[id] ?? ""
        let field = textView.flatMap { $0.string == text ? $0 : nil }
        let selection = field?.selectedRange() ?? NSRange(location: (text as NSString).length, length: 0)
        apply(ChatCompose.format(style, text: text, selection: selection), in: id, textView: field)
    }

    /// An emoticon just typed, as its emoji (`ChatCompose.emoticon`), when
    /// nothing was typed since: its own undo step, so ⌘Z gives the text back.
    func convertEmoticon(_ edit: ChatCompose.Edit, in id: String, typed: String, textView: NSTextView) {
        guard drafts[id] == typed, textView.string == typed else { return }
        textView.breakUndoCoalescing()
        Self.swap(textView, at: edit.range.location, old: (typed as NSString).substring(with: edit.range),
                  new: edit.replacement, caret: edit.selection.location, back: textView.selectedRange().location)
        textView.breakUndoCoalescing()
    }

    /// Replaces `old` with `new` through the field (the binding follows),
    /// with an undo of its own that puts the caret back where it was:
    /// the text view's would leave the restored ":)" selected, and the next
    /// key typed would replace it.
    private static func swap(_ field: NSTextView, at location: Int, old: String, new: String, caret: Int, back: Int) {
        let range = NSRange(location: location, length: (old as NSString).length)
        let text = field.string as NSString
        guard NSMaxRange(range) <= text.length, text.substring(with: range) == old else { return }
        field.undoManager?.registerUndo(withTarget: field) { field in
            swap(field, at: location, old: new, new: old, caret: back, back: caret)
        }
        field.undoManager?.disableUndoRegistration()
        field.insertText(new, replacementRange: range)
        field.undoManager?.enableUndoRegistration()
        field.setSelectedRange(NSRange(location: caret, length: 0))
    }

    /// An emoji from the compose box's picker in place of `selection`;
    /// returns the caret after it.
    func insert(_ emoji: String, in id: String, replacing selection: NSRange) -> Int {
        let ns = (drafts[id] ?? "") as NSString
        let location = min(selection.location, ns.length)
        let range = NSRange(location: location, length: min(selection.length, ns.length - location))
        drafts[id] = ns.replacingCharacters(in: range, with: emoji)
        return location + (emoji as NSString).length
    }

    /// Through the field when it is the box's (typing's own path: undo, the
    /// binding), else on the draft.
    private func apply(_ edit: ChatCompose.Edit, in id: String, textView: NSTextView?) {
        let text = drafts[id] ?? ""
        let ns = text as NSString
        guard edit.range.location + edit.range.length <= ns.length else { return }
        if let field = textView, field.string == text {
            field.insertText(edit.replacement, replacementRange: edit.range)
            field.setSelectedRange(edit.selection)
        } else {
            drafts[id] = ns.replacingCharacters(in: edit.range, with: edit.replacement)
        }
    }
}

// MARK: - Reactions (DEC-142)

extension ChatShell {
    struct ReactionDetail: Equatable {
        /// The cache's counts it was made over: when they change, Google's
        /// counts win and only the user's own are carried over.
        var base: [ChatReaction]
        var reactions: [ChatReaction]
        /// Who reacted, per emoji, "You" first.
        var names: [String: [String]]
        /// When Google's list was read; `distantPast` for a change made
        /// here before any read.
        var at: Date
    }

    static let usageKey = "chatReactionUsage"
    /// Who reacted is read again past this age, on hover.
    static let reactionsFresh: TimeInterval = 60
    /// Reads of who reacted in flight at once.
    static let maxReactionReads = 3
    /// How long a reaction failure stays on screen.
    static let noticeLifetime: UInt64 = 6_000_000_000

    /// The demo reacts; a real account needs `chat.messages.reactions`.
    /// Without it reactions show read-only.
    func canReact(_ id: String) -> Bool {
        guard let integration else { return transport != nil }
        return space(id).map { integration.canReact($0.accountId) } ?? false
    }

    /// The hover bar's three: the most used here, then Google Chat's.
    var quickReactions: [String] { ChatReactions.quick(usage: reactionUsage) }

    /// A message's reactions as the panel shows them.
    func reactions(of message: ChatMessageItem) -> [ChatReaction] {
        guard let detail = reactionDetails[message.id] else { return message.reactions }
        if detail.base == message.reactions { return detail.reactions }
        return message.reactions.map { reaction in
            var shown = reaction
            shown.mine = detail.reactions.first { $0.emoji == reaction.emoji }?.mine ?? false
            return shown
        }
    }

    /// "You, Ada and 2 others": who reacted with a chip's emoji.
    func reactionTooltip(_ reaction: ChatReaction, of message: ChatMessageItem) -> String {
        let names = reactionDetails[message.id]?.names[reaction.emoji] ?? (reaction.mine ? ["You"] : [])
        return ChatReactions.tooltip(names: names, count: reaction.count)
    }

    /// Adds the user's `emoji` to a message, or takes it off when there:
    /// shown at once, rolled back with a notice when Google refuses.
    func toggleReaction(_ emoji: String, on message: ChatMessageItem, in id: String) async {
        guard canReact(id), message.state == .sent, ChatReactions.isEmoji(emoji),
              let space = space(id) else { return }
        let key = message.id + "|" + emoji
        guard reacting.insert(key).inserted else { return }
        defer { reacting.remove(key) }
        let adding = !(reactions(of: message).first { $0.emoji == emoji }?.mine ?? false)
        flip(emoji, messageId: message.id, in: id)
        reactionNotice[id] = nil
        let name = ChatReactions.messageName(message.id, space: space.name)
        var done = false
        if let integration {
            done = (try? await integration.react(space.key, message: name, emoji: emoji, add: adding)) != nil
        } else if let transport {
            done = await Self.demoReact(message: name, emoji: emoji, add: adding, transport: transport)
        }
        guard done else {
            // Only this emoji goes back: another changed meanwhile stays.
            flip(emoji, messageId: message.id, in: id)
            showNotice(adding ? "Couldn't add the reaction. Try again." : "Couldn't remove the reaction. Try again.",
                       in: id)
            return
        }
        if adding { reactionUsage[emoji, default: 0] += 1 }
    }

    /// A failure under the conversation, for `noticeLifetime`.
    func showNotice(_ text: String, in id: String) {
        reactionNotice[id] = text
        noticeSerial += 1
        let serial = noticeSerial
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.noticeLifetime)
            if self?.noticeSerial == serial { self?.reactionNotice[id] = nil }
        }
    }

    /// The user's `emoji` on or off in what the panel shows.
    private func flip(_ emoji: String, messageId: String, in id: String) {
        guard let message = messages[id]?.first(where: { $0.id == messageId }) else { return }
        let current = reactions(of: message)
        let wasMine = current.first { $0.emoji == emoji }?.mine ?? false
        var detail = reactionDetails[messageId]
            ?? ReactionDetail(base: message.reactions, reactions: current, names: [:], at: .distantPast)
        detail.base = message.reactions
        detail.reactions = ChatReactions.toggled(current, emoji)
        let others = (detail.names[emoji] ?? []).filter { $0 != "You" }
        detail.names[emoji] = wasMine ? others : ["You"] + others
        reactionDetails[messageId] = detail
        reactionChanges[messageId, default: 0] += 1
    }

    /// Who reacted and the user's own, read from Google for a message that
    /// shows reactions, again on hover past a minute; never in the demo,
    /// never while the user's change is on its way.
    func loadReactions(of message: ChatMessageItem, in id: String) async {
        guard let integration, !message.reactions.isEmpty, message.state == .sent,
              let space = space(id) else { return }
        if let detail = reactionDetails[message.id], detail.base == message.reactions,
           Date().timeIntervalSince(detail.at) < Self.reactionsFresh { return }
        // A few reads at a time: Google allows 15 a second per space, and
        // a 429 pauses the whole account. Rows that leave the screen stop
        // waiting (their task is cancelled).
        while loadingReactions.count >= Self.maxReactionReads, !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        let busy = { self.reacting.contains { $0.hasPrefix(message.id + "|") } }
        guard !Task.isCancelled, !busy(), loadingReactions.insert(message.id).inserted else { return }
        defer { loadingReactions.remove(message.id) }
        let change = reactionChanges[message.id]
        guard let found = try? await integration.reactions(
                  space.key, message: ChatReactions.messageName(message.id, space: space.name),
                  summary: message.reactions),
              reactionChanges[message.id] == change, !busy() else { return }
        reactionDetails[message.id] = ReactionDetail(base: message.reactions, reactions: found.reactions,
                                                     names: found.names, at: Date())
    }

    /// reactions.create or .delete through the demo's transport. The demo
    /// keeps no reaction names: any one is deleted.
    nonisolated static func demoReact(message: String, emoji: String, add: Bool,
                                      transport: ChatTransport) async -> Bool {
        guard let path = try? ChatClient.reactionsPath(message: message),
              let url = try? ChatClient.url(path: add ? path : path + "/demo", query: [:]) else { return false }
        var request = URLRequest(url: url)
        request.httpMethod = add ? "POST" : "DELETE"
        if add {
            guard let body = try? ChatClient.reactionBody(emoji: emoji) else { return false }
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        guard let reply = try? await transport.data(request) else { return false }
        return (reply.1 as? HTTPURLResponse)?.statusCode == 200
    }
}

/// A link preview as the card shows it, its image decoded (DEC-147).
struct ShownLinkPreview {
    let preview: ChatLinkPreview
    let image: NSImage?
}

// MARK: - Attachments (DEC-144)

extension ChatShell {
    /// Images kept in memory at most; past it they are read again.
    static let maxShownImages = 60
    /// An image that failed is not asked for again before this: a refused
    /// or too large one would be downloaded each time its row shows.
    static let imageRetryAfter: TimeInterval = 300

    static func imageKey(_ message: ChatMessageItem, _ attachment: ChatAttachment) -> String {
        message.id + "|" + attachment.ref
    }

    /// Loads one image of a message shown (the row's task: only visible
    /// rows ask), from the cache or Google; the demo's from its fake
    /// transport.
    func loadImage(_ attachment: ChatAttachment, of message: ChatMessageItem, in id: String) async {
        let key = Self.imageKey(message, attachment)
        guard attachment.isImage, images[key] == nil,
              Date().timeIntervalSince(failedImages[key] ?? .distantPast) > Self.imageRetryAfter,
              let space = space(id) else { return }
        let name = ChatReactions.messageName(message.id, space: space.name)
        var data: Data?
        if let integration {
            data = await integration.image(space.key, message: name, attachment: attachment)
        } else if let transport, attachment.kind == .image,
                  let raw = try? await Self.demoMedia(attachment.ref, maxBytes: ChatAttachments.maxImageBytes,
                                                      transport: transport) {
            data = await Task.detached(priority: .utility) { ChatAttachments.thumbnail(raw)?.data }.value
        }
        guard let data, let image = NSImage(data: data) else {
            if !Task.isCancelled { failedImages[key] = Date() }
            return
        }
        // shortcut: drops them all past the cap; an LRU if scrolling long
        // conversations ever shows it.
        if images.count >= Self.maxShownImages { images = [:] }
        images[key] = image
    }

    /// The private copy of a file or an image of a message, to open or
    /// show in Quick Look; a notice under the conversation on failure.
    func attachmentFile(_ attachment: ChatAttachment, of message: ChatMessageItem, in id: String) async -> URL? {
        guard attachment.kind != .drive, let space = space(id) else { return nil }
        let name = ChatReactions.messageName(message.id, space: space.name)
        do {
            if let integration {
                return try await integration.file(space.key, message: name, attachment: attachment)
            }
            guard let transport, attachment.kind != .gif else { throw ChatError.badResponse }
            let image = attachment.kind == .image
            guard let fileName = image ? ChatAttachments.imageCopyName(attachment) : attachment.name else {
                throw ChatError.badResponse
            }
            return try await AttachmentCache.copy(
                named: fileName,
                in: AttachmentCache.chatDirectory(accountId: space.accountId, message: name, ref: attachment.ref),
                mayStore: { true },
                download: {
                    let data = try await Self.demoMedia(attachment.ref, maxBytes: ChatAttachments.maxFileBytes,
                                                        transport: transport)
                    return image ? try ChatAttachments.checkedImage(data, for: attachment) : data
                })
        } catch {
            if !(error is CancellationError) {
                showNotice((error as? ChatError) == .tooLarge ? ChatError.tooLarge.localizedDescription
                                                              : "Couldn't open \(attachment.name). Try again.", in: id)
            }
            return nil
        }
    }

    static func linkPreviewKey(accountId: String, url: String) -> String { accountId + "|" + url }

    /// Loads the preview of a message's link (the row's task: only visible
    /// rows ask), from the cache or the page; the demo's from its fake
    /// pages. Nothing with the setting off (DEC-147).
    func loadLinkPreview(_ url: String, in id: String) async {
        guard ChatLinkPreviews.isEnabled, let space = space(id) else { return }
        let key = Self.linkPreviewKey(accountId: space.accountId, url: url)
        guard linkPreviews[key] == nil,
              Date().timeIntervalSince(failedLinkPreviews[key] ?? .distantPast) > Self.imageRetryAfter else { return }
        var preview: ChatLinkPreview?
        if let integration {
            preview = await integration.linkPreview(accountId: space.accountId, url: url)
        } else if transport != nil {
            preview = try? await ChatLinkPreviews.fetch(url, transport: ChatDemo.linkTransport)
        }
        guard let preview, ChatLinkPreviews.isEnabled else {
            if !Task.isCancelled { failedLinkPreviews[key] = Date() }
            return
        }
        // shortcut: drops them all past the cap, as the images.
        if linkPreviews.count >= Self.maxShownImages { linkPreviews = [:] }
        linkPreviews[key] = ShownLinkPreview(preview: preview, image: preview.image.flatMap { NSImage(data: $0) })
    }

    /// media.download through the demo's transport, with no token.
    nonisolated static func demoMedia(_ resourceName: String, maxBytes: Int,
                                      transport: ChatTransport) async throws -> Data {
        let request = try ChatClient.mediaRequest(resourceName: resourceName, maxBytes: maxBytes)
        let (data, response) = try await transport.data(request)
        return try ChatClient.mediaBody(data, response: response, maxBytes: maxBytes)
    }
}

// MARK: - Edit and delete your own messages (DEC-154)

extension ChatShell {
    struct Editing: Equatable {
        let spaceId: String
        let messageId: String
    }

    /// The edit field's key in `drafts` and `mentionPicks`: formatting and
    /// @mentions work there as in the compose box.
    nonisolated static func editKey(_ spaceId: String) -> String { spaceId + "|edit" }

    /// The conversation a field key belongs to.
    nonisolated static func fieldSpace(_ key: String) -> String {
        key.hasSuffix("|edit") ? String(key.dropLast("|edit".count)) : key
    }

    /// The demo edits and deletes; a real account needs `chat.messages`.
    func canChangeOwn(_ id: String) -> Bool {
        guard let integration else { return transport != nil }
        return space(id).map { integration.canEditOwn($0.accountId) } ?? false
    }

    /// Chat web's Edit: the user's own sent messages with text. Not one
    /// whose links became chips (their addresses are not in the cached
    /// text, and saving it would drop them), nor one whose @mentions cannot
    /// be told apart.
    func canEdit(_ message: ChatMessageItem, in id: String) -> Bool {
        canChangeOwn(id) && message.isOwn && message.state == .sent && !message.text.isEmpty
            && message.richLinks.isEmpty && !deletedIds.contains(message.id)
            && editable(message, in: id) != nil
    }

    private func editable(_ message: ChatMessageItem, in id: String) -> (draft: String, picks: [ChatCompose.Pick])? {
        ChatCompose.editable(message.text, mentions: message.mentions, members: members(id))
    }

    /// Chat web's Delete: the user's own sent messages only, never others'
    /// (even where the user manages the space).
    func canDelete(_ message: ChatMessageItem, in id: String) -> Bool {
        canChangeOwn(id) && message.isOwn && message.state == .sent && !deletedIds.contains(message.id)
    }

    /// The message's text into its row's field, its mentions picked again.
    func startEdit(_ message: ChatMessageItem, in id: String) {
        guard canEdit(message, in: id) else { return }
        cancelEdit()
        guard let shown = editable(message, in: id) else { return }
        let key = Self.editKey(id)
        drafts[key] = shown.draft
        mentionPicks[key] = shown.picks
        editing = Editing(spaceId: id, messageId: message.id)
    }

    func cancelEdit() {
        guard let open = editing else { return }
        let key = Self.editKey(open.spaceId)
        drafts[key] = nil
        mentionPicks[key] = nil
        if mention?.spaceId == key { mention = nil }
        editing = nil
        editFocused = false
    }

    /// ↑ in an empty compose box: the user's last message that can be
    /// edited, as Chat web.
    func editLast(_ id: String) {
        guard let last = messages[id]?.last(where: { canEdit($0, in: id) }) else { return }
        startEdit(last, in: id)
    }

    /// Save: the new text shows at once, "Edited"; on failure the original
    /// comes back, the field reopens with what was typed, and a notice says
    /// why. An unchanged text sends nothing.
    func saveEdit() async {
        guard let open = editing else { return }
        guard let space = space(open.spaceId),
              let message = messages[open.spaceId]?.first(where: { $0.id == open.messageId }) else {
            // Gone meanwhile (deleted elsewhere, conversation left).
            cancelEdit()
            return
        }
        let key = Self.editKey(open.spaceId)
        let typed = drafts[key] ?? "", picks = mentionPicks[key] ?? []
        let text = wireText(key).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= Self.maxBytes else { return }
        cancelEdit()
        // As typed, "@Name" and all: what Google's text will read.
        let shown = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard shown != message.text else { return }
        editedText[message.id] = shown
        reactionNotice[open.spaceId] = nil
        let name = ChatReactions.messageName(message.id, space: space.name)
        var done = false
        if let integration {
            done = (try? await integration.editMessage(space.key, message: name, text: text)) != nil
        } else if let transport {
            done = await Self.demoChange(message: name, text: text, transport: transport)
            if done {
                updateDemo(open.spaceId, message.id) {
                    $0.text = shown; $0.edited = true; $0.mentions = shown.contains("@") ? picks : nil
                }
            }
        }
        // A later save of the same message may be showing its own text.
        if editedText[message.id] == shown { editedText[message.id] = nil }
        guard done else {
            if editing == nil, space.id == openedId {
                drafts[key] = typed
                mentionPicks[key] = picks
                editing = open
            }
            showNotice("Couldn't edit the message. Try again.", in: open.spaceId)
            return
        }
    }

    /// Delete, after the confirmation: the row goes at once; on Google's
    /// side then here with its images, previews and file copies. On failure
    /// it comes back with a notice.
    func delete(_ message: ChatMessageItem, in id: String) async {
        guard canDelete(message, in: id), let space = space(id) else { return }
        if editing?.messageId == message.id { cancelEdit() }
        deletedIds.insert(message.id)
        reactionNotice[id] = nil
        let name = ChatReactions.messageName(message.id, space: space.name)
        var done = false
        var notice = "Couldn't delete the message. Try again."
        if let integration {
            do {
                try await integration.deleteMessage(space.key, message: name)
                done = true
            } catch ChatError.http(400, "FAILED_PRECONDITION") {
                // Google keeps a message that has replies (no `force`).
                notice = "Messages with replies can't be deleted."
            } catch {}
        } else if let transport {
            done = await Self.demoChange(message: name, text: nil, transport: transport)
            if done, let index = demoMessages[id]?.firstIndex(where: { $0.id == message.id }) {
                demoMessages[id]?.remove(at: index)
            }
        }
        guard done else {
            deletedIds.remove(message.id)
            showNotice(notice, in: id)
            return
        }
        // Memory: its images, who reacted, and its links' previews.
        for shown in message.attachments { images[Self.imageKey(message, shown)] = nil }
        reactionDetails[message.id] = nil
        let blocks = ChatMarkup.parse(message.text, syntax: message.syntax)
        for url in ChatMarkup.linkURLs(blocks) {
            linkPreviews[Self.linkPreviewKey(accountId: space.accountId, url: url)] = nil
        }
        outbox[id]?.removeAll { $0.id == message.id }
        deletedIds.remove(message.id)
    }

    private func updateDemo(_ id: String, _ messageId: String, _ change: (inout ChatMessageItem) -> Void) {
        if let index = demoMessages[id]?.firstIndex(where: { $0.id == messageId }) {
            change(&demoMessages[id]![index])
        } else if let index = outbox[id]?.firstIndex(where: { $0.id == messageId }) {
            // Sent in this run: the demo keeps it in the outbox.
            change(&outbox[id]![index])
        }
    }

    /// spaces.messages.patch (with `text`) or .delete through the demo's
    /// transport.
    nonisolated static func demoChange(message: String, text: String?, transport: ChatTransport) async -> Bool {
        var request: URLRequest
        if let text {
            guard let parts = try? ChatClient.updateTextParts(message: message, text: text),
                  let url = try? ChatClient.url(path: parts.path, query: parts.query) else { return false }
            request = URLRequest(url: url)
            request.httpMethod = "PATCH"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = parts.body
        } else {
            guard let path = try? ChatClient.deletePath(message: message),
                  let url = try? ChatClient.url(path: path, query: [:]) else { return false }
            request = URLRequest(url: url)
            request.httpMethod = "DELETE"
        }
        guard let reply = try? await transport.data(request) else { return false }
        return (reply.1 as? HTTPURLResponse)?.statusCode == 200
    }
}
