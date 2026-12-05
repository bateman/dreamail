import AppKit
import Foundation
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
}

struct ChatMessageItem: Identifiable, Equatable, Sendable {
    enum State: Equatable, Sendable { case sent, sending, failed }

    let id: String
    let senderName: String
    let isOwn: Bool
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
    var state: State = .sent
    /// From someone else, after the read time: the "Unread" line goes
    /// above the first one (§10.4).
    var unread = false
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
    /// compose card is open.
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
        let height = ComposePlacement.effectiveFloatingCardHeight(hostHeight: host.height)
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
    }

    static let escape: UInt16 = 53
    static let returnKey: UInt16 = 36

    static func route(keyCode: UInt16, shift: Bool, panelShown: Bool, panelHasFocus: Bool,
                      editingText: Bool) -> Route {
        guard panelShown, panelHasFocus else { return .mail }
        if keyCode == escape { return editingText ? .leaveCompose : .closePanel }
        if keyCode == returnKey, shift, editingText { return .newLine }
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
    static let shared = ChatShell(demo: DemoSeed.isActive,
                                  integration: DemoSeed.isActive ? nil : .shared)

    var panelShown = false {
        didSet {
            if !panelShown { fullScreen = false }
            if panelShown, !oldValue { integration?.pollNow() }
        }
    }
    var fullScreen = false
    /// The open conversation; nil shows the list.
    var openedId: String? {
        didSet { if openedId == nil { markReadTask?.cancel(); integration?.close() } }
    }
    /// The compose box's text per conversation, in memory only (§10.5).
    var drafts: [String: String] = [:]
    /// Messages sending, not sent, or sent and not yet in the cache, per
    /// conversation; in memory only.
    var outbox: [String: [ChatMessageItem]] = [:]
    /// The thread Reply chose, per conversation (named spaces only).
    var replyThread: [String: String] = [:]
    /// Bumped by Reply: the compose box takes the focus.
    var composeFocusRequest = 0
    private var demoSpaces: [ChatSpaceItem]
    private var demoMessages: [String: [ChatMessageItem]]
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

    init(demo: Bool, integration: ChatIntegration? = nil, now: Date = AppClock.now,
         demoTransport: ChatTransport = ChatDemo.transport) {
        self.integration = demo ? nil : integration
        if demo {
            demoSpaces = ChatDemo.spaces(now: now)
            demoMessages = ChatDemo.messages(now: now)
            transport = demoTransport
        } else {
            demoSpaces = []
            demoMessages = [:]
            transport = nil
        }
    }

    var spaces: [ChatSpaceItem] { integration?.spaces ?? demoSpaces }
    /// The cached (or demo) messages, then the outbox's not yet among them.
    var messages: [String: [ChatMessageItem]] {
        var all = integration?.messages ?? demoMessages
        for (id, items) in outbox {
            let known = Set((all[id] ?? []).map(\.id))
            all[id, default: []] += items.filter { !known.contains($0.id) }
        }
        return all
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

    func toggle() { panelShown.toggle() }

    /// Opens a conversation: its messages, read again from Google, and
    /// after a 1 s dwell with the app frontmost it is marked read (§12).
    /// The demo marks it read in memory at once.
    func open(_ id: String) {
        guard let space = self.space(id) else { return }
        openedId = id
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
            guard let self, !Task.isCancelled, self.openedId == id, self.panelShown,
                  NSApp?.isActive ?? false else { return }
            // Only the dwell is cancelled by leaving: a request already sent
            // runs to its end in a task of its own.
            Task { await integration.markRead(space.key) }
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
        guard panelShown else { return false }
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
    func send(_ id: String) async {
        let text = (drafts[id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSend(id), !text.isEmpty, text.utf8.count <= Self.maxBytes, space(id) != nil else { return }
        let messageId = "client-" + UUID().uuidString.lowercased()
        drafts[id] = nil
        let thread = replyThread.removeValue(forKey: id)
        outbox[id, default: []].append(ChatMessageItem(id: messageId, senderName: "You", isOwn: true,
                                                       created: Date(), text: text, threadName: thread,
                                                       state: .sending))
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

    private func deliver(_ id: String, messageId: String) async {
        guard let item = outbox[id]?.first(where: { $0.id == messageId }), let space = space(id) else { return }
        var sentName: String?
        if let integration {
            sentName = try? await integration.send(space.key, text: item.text, thread: item.threadName,
                                                   messageId: messageId)
        } else if let transport {
            sentName = await Self.post(text: item.text, space: space.name, thread: item.threadName,
                                       messageId: messageId, transport: transport)
        }
        guard let index = outbox[id]?.firstIndex(where: { $0.id == messageId }) else { return }
        guard let sentName else {
            outbox[id]?[index].state = .failed
            return
        }
        outbox[id]?[index] = ChatMessageItem(id: sentName, senderName: "You", isOwn: true, created: item.created,
                                             text: item.text, threadName: item.threadName)
        if let integration {
            let cached = Set((integration.messages[id] ?? []).map(\.id))
            outbox[id]?.removeAll { $0.state == .sent && cached.contains($0.id) }
        } else if let at = demoSpaces.firstIndex(where: { $0.id == id }) {
            demoSpaces[at].lastActive = Date()
            demoSpaces[at].preview = "You: " + ChatText.line(item.text)
        }
    }

    /// Reply on a message: its text quoted into the box (`> ` lines, as
    /// plain-text mail quotes), and in a named space the reply goes in the
    /// message's thread (Google answers in threads only there).
    func reply(to message: ChatMessageItem, in id: String) {
        let plain = message.text.isEmpty ? (message.placeholder ?? "")
            : ChatMarkup.plain(ChatMarkup.parse(message.text, syntax: message.syntax), lines: true)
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
                                 transport: ChatTransport) async -> String? {
        guard let parts = try? ChatClient.createParts(space: space, text: text, thread: thread,
                                                      messageId: messageId),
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
