import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Rail button

/// Gmail Chat's icon buttons: a round tinted background under the pointer.
/// Applied to a control's label, so the lit circle is also its click area.
private struct ChatHoverCircle: ViewModifier {
    let size: CGFloat
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    func body(content: Content) -> some View {
        content
            .frame(width: size, height: size)
            .background(Circle().fill(Color.accentColor.opacity(hovering && enabled ? 0.15 : 0)))
            .contentShape(Circle())
            .onHover { hovering = $0 }
    }
}

/// The segments of Gmail Chat's split Send: the field's light rounded
/// background, as the label, so the whole pill takes the click.
private struct ChatSendPill: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(width: 36, height: 38)
            .background(RoundedRectangle(cornerRadius: 18).fill(Color.secondary.opacity(0.12)))
            .contentShape(RoundedRectangle(cornerRadius: 18))
    }
}

private extension View {
    func chatHoverCircle(size: CGFloat = 30) -> some View { modifier(ChatHoverCircle(size: size)) }
    func chatSendPill() -> some View { modifier(ChatSendPill()) }
}

/// The Chat button in the account rail, directly above the gear (§10.1):
/// opens and closes the Chat panel, with the unread indicator. A plain
/// glyph drawn as the gear is (owner's decision of 3 December 2026): the
/// ring belongs to the account avatars only.
struct ChatRailButton: View {
    @Environment(MailStore.self) private var store
    private var shell: ChatShell { ChatShell.shared }

    var body: some View {
        let badge = shell.badge(scope: store.activeAccountId, accounts: store.accounts.map(\.id))
        let shown = shell.panelShown
        Button { shell.toggle() } label: {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.system(size: 18))
                .foregroundStyle(AccountRailPalette.glyph)
                .frame(width: AccountRail.avatarSize, height: AccountRail.avatarSize)
                .overlay(alignment: .topTrailing) { indicator(badge) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Chat", shortcut: .chat)
        .accessibilityLabel("Chat")
        .accessibilityValue(badge.accessibilityValue)
        .accessibilityAddTraits(shown ? .isSelected : [])
        .accessibilityIdentifier("accountRail.chat")
    }

    @ViewBuilder
    private func indicator(_ badge: ChatBadge) -> some View {
        let red = Color(red: 0.78, green: 0.13, blue: 0.11)
        switch badge {
        case .none:
            EmptyView()
        case .dot:
            Circle().fill(red)
                .frame(width: 8, height: 8)
                .overlay(Circle().strokeBorder(AccountRailPalette.background, lineWidth: 1.5))
                .offset(x: 2, y: -2)
                .accessibilityIdentifier("accountRail.chat.dot")
        case .count(let n):
            Text(DockBadge.avatarLabel(for: n))
                .font(.system(size: 9.5, weight: .bold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 4)
                .frame(minWidth: 15, minHeight: 15)
                .background(Capsule().fill(red))
                .overlay(Capsule().strokeBorder(AccountRailPalette.background, lineWidth: 1.5))
                .fixedSize()
                .offset(x: 5, y: -5)
                .accessibilityIdentifier("accountRail.chat.badge")
        }
    }
}

// MARK: - Panel

/// The Chat panel: a card docked like the compose card (owner's change of
/// 3 December 2026 to DEC-118). The list, then a conversation with a Back
/// to the list; in full screen, both side by side when they fit.
struct ChatPanelView: View {
    @Environment(MailStore.self) private var store
    let shell: ChatShell
    let frame: ChatPanelLayout.Frame
    /// The collapsed bar's click: makes room, then the card shows again.
    let onExpand: () -> Void
    @State private var infoShown = false

    var body: some View {
        if frame.collapsed { collapsedBar } else { card }
    }

    /// The title bar alone, as Gmail Chat's minimized chat: the open
    /// conversation's name (or "Chat") and the unread badge. The panel's
    /// state (open conversation, draft, scroll) stays.
    private var collapsedBar: some View {
        let badge = shell.badge(scope: store.activeAccountId, accounts: store.accounts.map(\.id))
        let name = shell.openedId.flatMap { shell.space($0) }.map { ChatText.line($0.displayName) }
        return PanelCollapsedBar(title: name ?? "Chat", frame: frame, action: onExpand) {
            if case .count(let n) = badge {
                Text(DockBadge.avatarLabel(for: n))
                    .font(.system(size: 10, weight: .bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .frame(minHeight: 16)
                    .background(Capsule().fill(Color(red: 0.78, green: 0.13, blue: 0.11)))
            } else if badge == .dot {
                Circle().fill(Color(red: 0.78, green: 0.13, blue: 0.11)).frame(width: 8, height: 8)
            }
        }
        .help("Open Chat")
        .accessibilityLabel(name.map { "Chat, \($0)" } ?? "Chat")
        .accessibilityValue(badge.accessibilityValue)
        .accessibilityHint("Opens the Chat panel")
        .accessibilityIdentifier("chatPanel.bar")
    }

    private var card: some View {
        let opened = shell.openedId.flatMap { shell.space($0) }
        return VStack(spacing: 0) {
            header(opened)
            Divider()
            if let integration = shell.integration {
                ChatPanelNotices(integration: integration, offline: store.isOffline,
                                 accounts: Self.scoped(store.activeAccountId, store.accounts.map(\.id)),
                                 panelShown: shell.panelShown)
            }
            if frame.sideBySide {
                HStack(spacing: 0) {
                    ChatListView(shell: shell, scope: store.activeAccountId, accounts: store.accounts.map(\.id))
                        .frame(width: ChatPanelLayout.listWidth)
                    Divider()
                    if let opened {
                        ChatConversationView(shell: shell, space: opened)
                    } else {
                        Text("Select a conversation")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            } else if let opened {
                ChatConversationView(shell: shell, space: opened)
            } else {
                ChatListView(shell: shell, scope: store.activeAccountId, accounts: store.accounts.map(\.id))
            }
        }
        .frame(width: frame.width, height: frame.height)
        .background(Color(nsColor: .windowBackgroundColor))
        .background(ChatPanelFrameReader(shell: shell).accessibilityHidden(true))
        .clipShape(RoundedRectangle(cornerRadius: PMRadius.lg))
        .pmCardElevation(cornerRadius: PMRadius.lg, intense: true)
        .environment(\.openURL, OpenURLAction { url in
            if let target = PlainTextLinks.externalURL(for: url) { NSWorkspace.shared.open(target) }
            return .handled
        })
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chatPanel")
    }

    /// The accounts the rail's scope shows: one, or all.
    static func scoped(_ scope: String?, _ accounts: [String]) -> [String] {
        scope.map { accounts.contains($0) ? [$0] : [] } ?? accounts
    }

    private func header(_ opened: ChatSpaceItem?) -> some View {
        HStack(spacing: 8) {
            if opened != nil, !frame.sideBySide {
                iconButton("chevron.left", help: "Back to conversations", id: "chatPanel.back") {
                    shell.back()
                }
            }
            Text(opened.map { ChatText.line($0.displayName) } ?? "Chat")
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.tail)
                .accessibilityIdentifier("chatPanel.title")
            if let opened {
                iconButton("info.circle", help: "Conversation info", id: "chatPanel.info") {
                    infoShown.toggle()
                }
                .popover(isPresented: $infoShown, arrowEdge: .bottom) { infoPopover(opened) }
                .onChange(of: opened.id) { infoShown = false }
            }
            Spacer(minLength: 0)
            if let opened, let url = ChatShell.webURL(spaceName: opened.name, kind: opened.kind) {
                iconButton("arrow.up.right.square", help: "Open in Google Chat", id: "chatPanel.openInChat") {
                    NSWorkspace.shared.open(url)
                }
            }
            iconButton("minus", help: "Minimize", id: "chatPanel.minimize") {
                shell.minimized = true
            }
            iconButton(shell.fullScreen ? "arrow.down.right.and.arrow.up.left"
                                        : "arrow.up.left.and.arrow.down.right",
                       help: shell.fullScreen ? "Exit full screen" : "Full screen",
                       id: "chatPanel.fullScreen") {
                shell.fullScreen.toggle()
            }
            iconButton("xmark", help: "Close", id: "chatPanel.close") {
                shell.panelShown = false
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
    }

    /// Gmail's Chat "details": the kind, the member count and the history setting.
    private func infoPopover(_ space: ChatSpaceItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(space.kind.title).font(.headline)
            if let count = space.memberCount, space.kind != .directMessage {
                Text("\(count) members")
            }
            Text(space.historyOff ? "History is off. Messages are deleted after 24 hours" : "History is on")
                .foregroundStyle(.secondary)
        }
        .font(.callout)
        .padding(12)
        .frame(width: 240, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chatPanel.infoPopover")
    }

    private func iconButton(_ symbol: String, help: String, id: String,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .pmHitTarget()
        .accessibilityLabel(help)
        .accessibilityIdentifier(id)
    }
}

/// The Chat or Contacts card as its title bar alone, as the minimized
/// compose strip: the title, a badge, and a click that opens the card.
struct PanelCollapsedBar<Badge: View>: View {
    let title: String
    let frame: ChatPanelLayout.Frame
    let action: () -> Void
    @ViewBuilder var badge: Badge

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title).font(.headline).lineLimit(1).truncationMode(.tail)
                badge
                Spacer(minLength: 0)
                Image(systemName: "chevron.up").font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .frame(width: frame.width, height: frame.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: PMRadius.md))
        .pmCardElevation(cornerRadius: PMRadius.md, intense: true)
    }
}

/// Records the panel card's frame in window coordinates: the key monitor
/// sends keys to the panel only while the focus is inside it.
private struct ChatPanelFrameReader: NSViewRepresentable {
    let shell: ChatShell

    func makeNSView(context: Context) -> FrameView {
        let view = FrameView()
        view.shell = shell
        return view
    }

    func updateNSView(_ view: FrameView, context: Context) { view.report() }

    static func dismantleNSView(_ view: FrameView, coordinator: ()) {
        view.shell?.panelWindowFrame = .zero
        view.shell?.panelWindow = nil
    }

    final class FrameView: NSView {
        weak var shell: ChatShell?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func layout() { super.layout(); report() }
        override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); report() }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); report() }

        override func setFrameOrigin(_ newOrigin: NSPoint) { super.setFrameOrigin(newOrigin); report() }
        /// The focus anchor: Esc in the compose box leaves the focus here.
        override var acceptsFirstResponder: Bool { true }

        func report() {
            shell?.panelWindowFrame = window == nil ? .zero : convert(bounds, to: nil)
            shell?.panelWindow = window
            if window != nil { shell?.focusAnchor = self }
        }
    }
}

// MARK: - List

struct ChatListView: View {
    @Bindable var shell: ChatShell
    let scope: String?
    let accounts: [String]
    /// The highlighted row: arrows, j and k move it; a click or Return opens.
    @State private var highlighted: String?
    @FocusState private var focused: Bool

    var body: some View {
        let spaces = shell.listed(scope: scope, accounts: accounts)
        Group {
            if spaces.isEmpty {
                Text(emptyText)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("chatPanel.empty")
            } else {
                List(selection: $highlighted) {
                    ForEach(spaces) { space in
                        ChatRow(space: space, photo: shell.avatar(accountId: space.accountId, user: space.dmUser))
                            .tag(space.id)
                    }
                }
                .listStyle(.plain)
                .contextMenu(forSelectionType: String.self, menu: { ids in
                    // Gmail's label (§10.3); Mark as unread is deferred.
                    let unread = ids.filter { id in shell.space(id)?.unread == true }
                    if !unread.isEmpty {
                        Button { unread.forEach { shell.markRead($0) } } label: {
                            Label("Mark as read", systemImage: "checkmark.bubble")
                        }
                        // macOS menus draw a Label's icon only with this.
                        .labelStyle(.titleAndIcon)
                        .accessibilityIdentifier("chatPanel.markRead")
                    }
                }, primaryAction: { ids in
                    if let id = ids.first { shell.open(id) }
                })
                .onKeyPress(keys: ["j", "k"]) { press in
                    move(by: press.key == "j" ? 1 : -1, in: spaces)
                    return .handled
                }
                .onChange(of: highlighted) { _, id in
                    // A click opens, as Gmail; keys only move the highlight.
                    let type = NSApp.currentEvent?.type
                    if let id, type == .leftMouseDown || type == .leftMouseUp { shell.open(id) }
                }
                .focused($focused)
                .onChange(of: focused) { _, now in shell.listFocused = now }
                .accessibilityIdentifier("chatPanel.list")
            }
        }
        .onAppear { highlighted = shell.openedId }
        .onDisappear { shell.listFocused = false }
    }

    private var emptyText: String {
        guard let integration = shell.integration else { return "No conversations" }
        let ids = ChatPanelView.scoped(scope, accounts)
        let connected = ids.filter { integration.status(for: $0) != .notConnected
            && integration.status(for: $0) != .notOffered }
        if connected.isEmpty { return "Connect Google Chat in Settings → Accounts." }
        if connected.allSatisfy({ integration.status(for: $0) == .needsUpgrade }) {
            return "Reconnect Google Chat in Settings → Accounts to show your conversations."
        }
        if connected.contains(where: { integration.polledAt[$0] == nil }) { return "Loading conversations…" }
        return "No conversations"
    }

    private func move(by step: Int, in spaces: [ChatSpaceItem]) {
        let index = highlighted.flatMap { id in spaces.firstIndex { $0.id == id } }
        let next = index.map { $0 + step } ?? (step > 0 ? 0 : spaces.count - 1)
        guard spaces.indices.contains(next) else { return }
        highlighted = spaces[next].id
    }
}

private struct ChatRow: View {
    let space: ChatSpaceItem
    /// The DM's other person's photo; nil: initials.
    let photo: NSImage?

    var body: some View {
        let never = ChatSpaceOrder.isNeverUsed(space.lastActive)
        HStack(alignment: .top, spacing: 10) {
            avatar
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(ChatText.line(space.displayName))
                        .fontWeight(space.unread ? .bold : .regular)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if !never, let date = space.lastActive {
                        Text(date, format: date.threadListFormat)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if !never, let preview = space.preview {
                    Text(ChatText.line(preview))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            if space.unread {
                Circle().fill(Color.accentColor).frame(width: 8, height: 8)
                    .padding(.top, 6)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText(never: never))
        .accessibilityIdentifier("chatPanel.row.\(space.name)")
    }

    @ViewBuilder private var avatar: some View {
        if space.kind == .directMessage {
            // Keyed by the person: the same initial color as in their messages.
            AccountAvatarView(name: ChatText.line(space.displayName), key: space.dmUser ?? space.name,
                              size: 32, photo: photo, decorative: true)
        } else {
            Image(systemName: space.kind == .space ? "number" : "person.2.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 32, height: 32)
                .background(Circle().fill(Color.secondary.opacity(0.15)))
        }
    }

    /// "Ada, direct message, unread, mentioned you, last message 10:42: text".
    private func accessibilityText(never: Bool) -> String {
        var parts = [ChatText.line(space.displayName), space.kind.title.lowercased()]
        if space.unread { parts.append("unread") }
        if space.mentioned { parts.append("mentioned you") }
        if !never, let date = space.lastActive, let preview = space.preview {
            parts.append("last message \(date.formatted(date.threadListFormat)): \(ChatText.line(preview))")
        }
        return parts.joined(separator: ", ")
    }
}

// MARK: - Conversation

struct ChatConversationView: View {
    @Bindable var shell: ChatShell
    let space: ChatSpaceItem

    var body: some View {
        let messages = shell.messages[space.id] ?? []
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        let firstUnread = messages.firstIndex(where: \.unread)
                        ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                            if index == firstUnread { unreadLine }
                            ChatPanelMessageRow(shell: shell, spaceId: space.id, accountId: space.accountId,
                                                message: message,
                                                showsHeader: Self.startsGroup(messages, at: index),
                                                onReply: { shell.reply(to: message, in: space.id) },
                                                onRetry: {
                                                    Task { await shell.retry(space.id, messageId: message.id) }
                                                })
                                .id(message.id)
                        }
                    }
                    .padding(12)
                    .scrollTargetLayout()
                }
                .scrollPosition(id: Binding(get: { shell.scrollAnchors[space.id] },
                                            set: { shell.scrollAnchors[space.id] = $0 }), anchor: .top)
                .onAppear {
                    // Restored from the bar (or a layout change): where it was.
                    if let top = shell.scrollAnchors[space.id] {
                        proxy.scrollTo(top, anchor: .top)
                    } else {
                        scrollToEnd(proxy, messages)
                    }
                }
                .onChange(of: messages.count) { scrollToEnd(proxy, messages) }
                // ↑ may open a message scrolled out of sight.
                .onChange(of: shell.editing) { _, open in
                    guard let open, open.spaceId == space.id else { return }
                    withAnimation { proxy.scrollTo(open.messageId) }
                }
            }
            .accessibilityIdentifier("chatPanel.conversation")
            // A message arriving while this is on screen is seen at once.
            .onChange(of: space.unread) { _, unread in if unread { shell.markSeen() } }
            if let notice = shell.reactionNotice[space.id] {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .accessibilityIdentifier("chatPanel.reactionNotice")
            }
            let scheduled = shell.scheduled(in: space.id)
            if !scheduled.isEmpty {
                Divider()
                ChatScheduledList(shell: shell, rows: scheduled)
            }
            Divider()
            ChatComposeBox(shell: shell, space: space)
        }
    }

    /// "Unread" above the first unread message, as Gmail (§10.4).
    private var unreadLine: some View {
        HStack(spacing: 6) {
            Rectangle().fill(Color.accentColor).frame(height: 1)
            Text("Unread").font(.caption.weight(.semibold)).foregroundStyle(Color.accentColor)
            Rectangle().fill(Color.accentColor).frame(height: 1)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Unread")
        .accessibilityIdentifier("chatPanel.unreadLine")
    }

    private func scrollToEnd(_ proxy: ScrollViewProxy, _ messages: [ChatMessageItem]) {
        if let last = messages.last?.id { proxy.scrollTo(last, anchor: .bottom) }
    }

    static func startsGroup(_ messages: [ChatMessageItem], at index: Int) -> Bool {
        ChatMessageItem.startsGroup(messages, at: index)
    }
}

private struct ChatPanelMessageRow: View {
    let shell: ChatShell
    let spaceId: String
    let accountId: String
    let message: ChatMessageItem
    let showsHeader: Bool
    let onReply: () -> Void
    let onRetry: () -> Void
    @Environment(MailStore.self) private var store
    @State private var hovering = false
    @State private var confirmingDelete = false
    @FocusState private var editFocused: Bool
    @AppStorage(ChatLinkPreviews.enabledKey) private var linkPreviewsOn = true

    private var isEditing: Bool { shell.editing == .init(spaceId: spaceId, messageId: message.id) }

    /// The emoji picker of this message is open. Through the mail
    /// reaction picker's state (`MailStore.reactionPickerMessageId`), so the
    /// key monitor closes it on Esc and types into its search.
    private var pickerShown: Binding<Bool> {
        let id = "chat|" + message.id
        return Binding(get: { store.reactionPickerMessageId == id },
                       set: { shown in
                           if shown {
                               store.reactionPickerMessageId = id
                               store.reactionSearch = ""
                           } else if store.reactionPickerMessageId == id {
                               store.reactionPickerMessageId = nil
                           }
                       })
    }

    private func react(_ emoji: String) {
        pickerShown.wrappedValue = false
        Task { await shell.toggleReaction(emoji, on: message, in: spaceId) }
    }

    var body: some View {
        let blocks = message.text.isEmpty ? [] : ChatMarkup.parse(message.text, syntax: message.syntax,
                                                                  name: { shell.mentionName(spaceId, user: $0) })
        let reactions = shell.reactions(of: message)
        // Google Chat's layout: the sender's photo beside a group's first
        // message; the group's other messages keep its column empty.
        HStack(alignment: .top, spacing: 8) {
            if showsHeader { avatar } else { Color.clear.frame(width: Self.avatarSize, height: 0) }
            VStack(alignment: .leading, spacing: 2) {
                if isEditing { editField } else { content(blocks) }
                let shownImages = message.attachments.filter(\.isImage)
                if !shownImages.isEmpty { imageGrid(shownImages) }
                ForEach(message.attachments.filter { !$0.isImage }, id: \.self) { fileCard($0) }
                ForEach(message.richLinks, id: \.uri) { richLink($0) }
                if linkPreviewsOn, message.state == .sent,
                   let link = ChatLinkPreviews.link(in: blocks, richLinks: message.richLinks) {
                    linkPreview(link)
                }
                if !reactions.isEmpty { chips(reactions) }
                if message.state == .failed {
                    Button("Retry", action: onRetry)
                        .buttonStyle(.link)
                        .font(.caption)
                        .accessibilityIdentifier("chatPanel.retry")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background((hovering || pickerShown.wrappedValue) && !isEditing ? Color.primary.opacity(0.05) : .clear)
        .contentShape(Rectangle())
        // Google Chat's hover bar: quick reactions and the picker, Reply,
        // and ⋮ with what needs nothing new. Kept while its picker is open.
        .overlay(alignment: .topTrailing) {
            if hovering || pickerShown.wrappedValue, message.state == .sent, !isEditing { hoverBar(blocks) }
        }
        // After the overlay: the pointer on the bar still hovers the row.
        .onHover { hovering = $0 }
        // Google Chat web's confirmation before Delete.
        .alert("Delete message?", isPresented: $confirmingDelete) {
            Button("Delete", role: .destructive) { Task { await shell.delete(message, in: spaceId) } }
                .accessibilityIdentifier("chatPanel.deleteConfirm")
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This message will be deleted for everyone. This can't be undone.")
        }
        // Who reacted and the user's own: read when the counts show.
        .task(id: message.reactions) { await shell.loadReactions(of: message, in: spaceId) }
    }

    static let avatarSize: CGFloat = 32

    /// The sender's photo, else initials; the user's own falls back to the
    /// account's Google photo.
    private var avatar: some View {
        let name = message.isOwn ? "You" : ChatText.line(message.senderName)
        let photo = shell.avatar(accountId: accountId, user: message.senderUser)
            ?? (message.isOwn ? store.accountPhotos[accountId] : nil)
        return AccountAvatarView(name: name, key: message.senderUser ?? name, size: Self.avatarSize,
                                 photo: photo, label: photo == nil ? name : "Photo of \(name)")
            .accessibilityIdentifier("chatPanel.avatar")
            .padding(.top, 6)
    }

    /// A Google object linked in the message, as Google Chat's chip: the
    /// object type's icon, its name and the link. No title (the API gives
    /// none, and nothing is fetched). A click opens it in the browser, through
    /// the panel's link rule.
    @ViewBuilder
    private func richLink(_ link: ChatRichLink) -> some View {
        if let shown = ChatLinkRule.display(url: link.uri, text: nil) {
            Link(destination: shown.url) {
                HStack(spacing: 8) {
                    Image(systemName: link.kind.symbol)
                        .foregroundStyle(Color.accentColor)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(link.kind.title).font(.callout.weight(.medium))
                        Text(shown.text).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: PMRadius.sm))
                .overlay(RoundedRectangle(cornerRadius: PMRadius.sm).strokeBorder(Color.secondary.opacity(0.25)))
            }
            .buttonStyle(.plain)
            .padding(.top, 2)
            .help(shown.url.absoluteString)
            .accessibilityLabel("\(link.kind.title), \(shown.text)")
            .accessibilityIdentifier("chatPanel.richLink.\(link.kind.rawValue)")
        }
    }

    /// A linked page's card, as Google Chat web's: the site, the title, a
    /// short description and the image; a click opens the link. Loaded
    /// when the row shows (DEC-147); nothing until there is a preview.
    private func linkPreview(_ url: String) -> some View {
        let shown = shell.linkPreviews[ChatShell.linkPreviewKey(accountId: accountId, url: url)]
        // The link's real host first, as Google Chat web shows the domain;
        // the page's own site name only beside it.
        let host = ChatLinkPreviews.host(of: url)
        let site = [host, shown?.preview.siteName.flatMap { $0.lowercased() == host ? nil : $0 }]
            .compactMap { $0 }.joined(separator: " · ")
        return Group {
            if let shown, !host.isEmpty, let target = ChatLinkRule.display(url: url, text: nil)?.url {
                Link(destination: target) {
                    HStack(alignment: .top, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(site).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            Text(shown.preview.title).font(.callout.weight(.semibold))
                                .foregroundStyle(Color.accentColor).lineLimit(2)
                            if let summary = shown.preview.summary {
                                Text(summary).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        if let image = shown.image {
                            Color.clear.frame(width: 64, height: 64)
                                .overlay(Image(nsImage: image).resizable().scaledToFill())
                                .clipShape(RoundedRectangle(cornerRadius: PMRadius.sm))
                        }
                    }
                    .multilineTextAlignment(.leading)
                    .padding(10)
                    .frame(maxWidth: 360, alignment: .leading)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: PMRadius.sm))
                    .overlay(RoundedRectangle(cornerRadius: PMRadius.sm).strokeBorder(Color.secondary.opacity(0.25)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.top, 2)
                .help(target.absoluteString)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel([shown.preview.title, site, shown.preview.summary]
                    .compactMap { $0 }.joined(separator: ", "))
                .accessibilityValue(shown.image == nil ? "" : "With image")
                .accessibilityAddTraits(.isLink)
                .accessibilityIdentifier("chatPanel.linkPreview")
            } else {
                Color.clear.frame(width: 0, height: 0)
            }
        }
        .task(id: "\(url)|\(shown == nil)") { await shell.loadLinkPreview(url, in: spaceId) }
    }

    /// Images as Google Chat web shows them: one alone, larger; more in a
    /// grid of square tiles. Each loads when its row shows; a click opens
    /// the full image in Quick Look.
    private func imageGrid(_ images: [ChatAttachment]) -> some View {
        let single = images.count == 1
        let side: CGFloat = single ? 240 : 116
        return ChipFlow(spacing: 4) {
            ForEach(images, id: \.self) { image in
                Button { open(image) } label: {
                    tile(image, side: side, single: single)
                }
                .buttonStyle(.plain)
                .help(image.name)
                .accessibilityLabel("Image, \(image.name)")
                .accessibilityValue(shell.images[ChatShell.imageKey(message, image)] == nil ? "Loading" : "Shown")
                .accessibilityIdentifier("chatPanel.image")
                // The shown state in the id: an image the memory cap dropped
                // loads again (from the cache) while its row is on screen.
                .task(id: "\(image.ref)|\(shell.images[ChatShell.imageKey(message, image)] == nil)") {
                    await shell.loadImage(image, of: message, in: spaceId)
                }
            }
        }
        .padding(.top, 2)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chatPanel.images")
    }

    @ViewBuilder
    private func tile(_ attachment: ChatAttachment, side: CGFloat, single: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: PMRadius.sm)
        if let image = shell.images[ChatShell.imageKey(message, attachment)] {
            if single {
                Image(nsImage: image).resizable().scaledToFit()
                    .frame(maxWidth: side, maxHeight: side * 0.75, alignment: .leading)
                    .clipShape(shape)
            } else {
                // An overlay hidden from accessibility: the filled image is
                // wider than the tile, and its frame must not be the tile's.
                Color.clear.frame(width: side, height: side)
                    .overlay(Image(nsImage: image).resizable().scaledToFill().accessibilityHidden(true))
                    .clipShape(shape)
                    .contentShape(shape)
            }
        } else {
            shape.fill(Color.secondary.opacity(0.12))
                .frame(width: side, height: single ? side * 0.75 : side)
                .overlay(Image(systemName: "photo").foregroundStyle(.secondary))
        }
    }

    /// A file as Google Chat web's card: its icon, name and type. An
    /// uploaded file downloads and opens; a Drive file opens Drive in the
    /// browser (no Drive access is asked for).
    private func fileCard(_ file: ChatAttachment) -> some View {
        let type = ChatAttachments.typeLabel(file)
        return Button { open(file) } label: {
            HStack(spacing: 8) {
                if file.kind == .drive {
                    Image(systemName: "doc.fill").foregroundStyle(Color.accentColor)
                        .frame(width: 24, height: 24)
                } else {
                    Image(nsImage: NSWorkspace.shared.icon(for: UTType(mimeType: file.contentType) ?? .data))
                        .resizable().frame(width: 24, height: 24)
                }
                VStack(alignment: .leading, spacing: 0) {
                    Text(file.name).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                    Text(type).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .accessibilityHidden(true)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: 260, alignment: .leading)
            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: PMRadius.sm))
            .overlay(RoundedRectangle(cornerRadius: PMRadius.sm).strokeBorder(Color.secondary.opacity(0.25)))
        }
        .buttonStyle(.plain)
        .padding(.top, 2)
        .help(file.kind == .drive ? "Open in Google Drive" : "Open \(file.name)")
        .accessibilityLabel("\(file.name), \(type)")
        .accessibilityIdentifier(file.kind == .drive ? "chatPanel.driveFile" : "chatPanel.file")
    }

    /// A Drive file in the browser; an image in Quick Look; another file in
    /// its app, after mail's warning for apps, scripts and installers.
    private func open(_ attachment: ChatAttachment) {
        if attachment.kind == .drive {
            if let url = ChatAttachments.driveURL(fileId: attachment.ref) { NSWorkspace.shared.open(url) }
            return
        }
        if attachment.kind == .file, MessageParser.isRiskyAttachmentFilename(attachment.name) {
            let alert = NSAlert()
            alert.messageText = "Open potentially dangerous attachment?"
            alert.informativeText = "“\(attachment.name)” looks like an app, script, or installer. "
                + "Only open it if you trust the sender."
            alert.alertStyle = .warning
            alert.addButton(withTitle: "Open")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        Task {
            guard let url = await shell.attachmentFile(attachment, of: message, in: spaceId) else { return }
            if attachment.isImage {
                QuickLookController.shared.show([url])
            } else {
                NSWorkspace.shared.open(url)
            }
        }
    }

    /// One chip per emoji with its count, the user's own highlighted; a
    /// click adds or takes off the user's; hovering names who reacted.
    /// Read-only without the reactions permission. They wrap onto more
    /// lines in a narrow card, as in Google Chat.
    private func chips(_ reactions: [ChatReaction]) -> some View {
        let canReact = shell.canReact(spaceId)
        return ChipFlow(spacing: 4) {
            ForEach(reactions, id: \.emoji) { reaction in
                let names = shell.reactionTooltip(reaction, of: message)
                Button { react(reaction.emoji) } label: {
                    HStack(spacing: 4) {
                        Text(verbatim: reaction.emoji)
                        Text(verbatim: "\(reaction.count)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(reaction.mine ? Color.accentColor : Color.secondary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(reaction.mine ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.12),
                                in: Capsule())
                    .overlay(Capsule().strokeBorder(reaction.mine ? Color.accentColor.opacity(0.6) : Color.clear))
                }
                .buttonStyle(.plain)
                .disabled(!canReact || message.state != .sent)
                .help(canReact ? names : names + "\nReconnect Google Chat in Settings → Accounts to react.")
                .onHover { if $0 { Task { await shell.loadReactions(of: message, in: spaceId) } } }
                .accessibilityLabel("\(reaction.emoji) \(reaction.count)" + (reaction.mine ? ", your reaction" : "")
                                    + ": \(names)")
                .accessibilityIdentifier("chatPanel.reaction.\(reaction.emoji)")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chatPanel.reactions")
    }

    private func hoverBar(_ blocks: [ChatMarkup.Block]) -> some View {
        HStack(spacing: 2) {
            if shell.canReact(spaceId) {
                ForEach(shell.quickReactions, id: \.self) { emoji in
                    Button { react(emoji) } label: {
                        Text(verbatim: emoji).chatHoverCircle(size: 26)
                    }
                    .help("React with \(emoji)")
                    .accessibilityLabel("React with \(emoji)")
                    .accessibilityIdentifier("chatPanel.quickReaction")
                }
                Button { pickerShown.wrappedValue = true } label: {
                    Image(systemName: "face.smiling")
                        .overlay(alignment: .topTrailing) {
                            Image(systemName: "plus")
                                .font(.system(size: 7, weight: .bold))
                                .padding(1)
                                .background(Color(nsColor: .windowBackgroundColor), in: Circle())
                                .offset(x: 3, y: -3)
                        }
                        .chatHoverCircle(size: 26)
                }
                .help("Add reaction")
                .accessibilityLabel("Add reaction")
                .accessibilityIdentifier("chatPanel.addReaction")
                .popover(isPresented: pickerShown, arrowEdge: .bottom) {
                    EmojiGridPicker(onPick: react)
                        .environment(store)
                        .onDisappear { store.reactionSearch = nil }
                }
            }
            Button(action: onReply) {
                Image(systemName: "arrowshape.turn.up.left").chatHoverCircle(size: 26)
            }
            .help("Reply")
            .accessibilityLabel("Reply")
            .accessibilityIdentifier("chatPanel.reply")
            Menu {
                // Icons on every item, as Gmail and Chat web.
                Group {
                    Button { Self.copy(message) } label: { Label("Copy text", systemImage: "doc.on.doc") }
                        .accessibilityIdentifier("chatPanel.copyText")
                    // Your own messages only (DEC-154), as Google Chat web.
                    if shell.canEdit(message, in: spaceId) {
                        Button { shell.startEdit(message, in: spaceId) } label: {
                            Label("Edit", systemImage: "pencil")
                        }
                        .accessibilityIdentifier("chatPanel.edit")
                    }
                    if shell.canDelete(message, in: spaceId) {
                        Button(role: .destructive) { confirmingDelete = true } label: {
                            Label("Delete", systemImage: "trash")
                        }
                        .accessibilityIdentifier("chatPanel.delete")
                    }
                }
                // macOS menus draw a Label's icon only with this.
                .labelStyle(.titleAndIcon)
            } label: {
                // Pre-turned: a borderless Menu drops a rotation effect.
                Image(nsImage: VerticalEllipsis.image).chatHoverCircle(size: 26)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More options")
            .accessibilityLabel("More options")
            .accessibilityIdentifier("chatPanel.more")
        }
        .buttonStyle(.plain)
        .padding(2)
        .background(RoundedRectangle(cornerRadius: PMRadius.sm).fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: PMRadius.sm).strokeBorder(Color.secondary.opacity(0.25)))
    }

    /// Google Chat web's inline edit: the text with its markup and
    /// @mentions as in the compose box, Cancel and Save; Return saves, Esc
    /// cancels, the @mention list's keys as in the compose box.
    private var editField: some View {
        let key = ChatShell.editKey(spaceId)
        let text = shell.drafts[key] ?? ""
        let wire = shell.wireText(key)
        let blank = wire.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let tooLong = wire.utf8.count > ChatShell.maxBytes
        return VStack(alignment: .leading, spacing: 6) {
            if showsHeader { header }
            if shell.mention?.spaceId == key, shell.mentionListShown {
                ChatMentionList(shell: shell, accountId: accountId) { editFocused = true }
            }
            TextField("Edit message", text: Binding(get: { shell.drafts[key] ?? "" },
                                                    set: { shell.drafts[key] = $0 }), axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...8)
                .focused($editFocused)
                .onSubmit { if !blank && !tooLong { Task { await shell.saveEdit() } } }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.12)))
                .accessibilityLabel("Edit message")
                .accessibilityIdentifier("chatPanel.editField")
            if tooLong { Text("Message too long").font(.caption).foregroundStyle(.red) }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button("Cancel") { shell.cancelEdit() }
                    .accessibilityIdentifier("chatPanel.editCancel")
                Button("Save") { Task { await shell.saveEdit() } }
                    .disabled(blank || tooLong)
                    .accessibilityIdentifier("chatPanel.editSave")
            }
            .controlSize(.small)
        }
        .task {
            // Once the ⋮ menu has closed: a focus given while it closes is lost.
            try? await Task.sleep(nanoseconds: 150_000_000)
            editFocused = true
            // Focusing selects all: typing would replace the text.
            try? await Task.sleep(nanoseconds: 50_000_000)
            (NSApp.keyWindow?.firstResponder as? NSTextView)?.moveToEndOfDocument(nil)
        }
        .onChange(of: editFocused) { shell.editFocused = editFocused }
        .onDisappear { shell.editFocused = false }
        .onChange(of: text) {
            let field = (NSApp.keyWindow?.firstResponder as? NSTextView).flatMap { $0.string == text ? $0 : nil }
            shell.noteComposeChange(key, text: text, caret: field?.selectedRange().location ?? (text as NSString).length)
        }
    }

    /// The group's first message: the sender and the time.
    private var header: some View {
        HStack(spacing: 6) {
            Text(message.isOwn ? "You" : ChatText.line(message.senderName))
                .font(.callout.weight(.semibold))
            Text(message.created, format: message.created.threadListFormat)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.top, 6)
    }

    /// The text as read, without the markup's characters.
    static func copy(_ message: ChatMessageItem) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(message.copyText, forType: .string)
    }

    private func content(_ blocks: [ChatMarkup.Block]) -> some View {
        let urls = ChatMarkup.linkURLs(blocks)
        return VStack(alignment: .leading, spacing: 2) {
            if showsHeader { header }
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                blockView(block)
            }
            if let placeholder = message.placeholder {
                Text(ChatText.line(placeholder))
                    .italic()
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                if message.edited { Text("Edited") }
                if message.threadReply { Text("Reply in a thread") }
                switch message.state {
                case .sent: EmptyView()
                case .sending: Text("Sending…")
                case .failed: Text("Not sent").foregroundStyle(.red)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .opacity(message.state == .sending ? 0.6 : 1)
        // The full URL of each link (§11): a run of `Text` has no tooltip.
        .help(urls.joined(separator: "\n"))
        .textSelection(.enabled)
        // One element per message, read as "Ada, 10:42: text" (§16).
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText(blocks))
        .accessibilityIdentifier("chatPanel.message.\(message.id)")
        // The hover bar's actions, for VoiceOver and the keyboard.
        .accessibilityAction(named: "Reply", onReply)
        .accessibilityAction(named: "Copy text") { Self.copy(message) }
        .accessibilityActions {
            if shell.canEdit(message, in: spaceId) {
                Button("Edit") { shell.startEdit(message, in: spaceId) }
            }
            if shell.canDelete(message, in: spaceId) {
                Button("Delete") { confirmingDelete = true }
            }
            if message.state == .sent, shell.canReact(spaceId) {
                ForEach(shell.quickReactions, id: \.self) { emoji in
                    Button("React with \(emoji)") { react(emoji) }
                }
            }
        }
    }

    private func accessibilityText(_ blocks: [ChatMarkup.Block]) -> String {
        let sender = message.isOwn ? "You" : ChatText.line(message.senderName)
        let body = ([ChatMarkup.plain(blocks)] + [message.placeholder.map { ChatText.line($0) }].compactMap { $0 }
                    + message.attachments.map(\.name))
            .filter { !$0.isEmpty }.joined(separator: " ")
        var parts = ["\(sender), \(message.created.formatted(message.created.threadListFormat)): \(body)"]
        if message.edited { parts.append("Edited") }
        if message.threadReply { parts.append("Reply in a thread") }
        switch message.state {
        case .sent: break
        case .sending: parts.append("Sending")
        case .failed: parts.append("Not sent")
        }
        return parts.joined(separator: ", ")
    }

    @ViewBuilder
    private func blockView(_ block: ChatMarkup.Block) -> some View {
        switch block {
        case .paragraph(let inlines):
            Text(ChatMarkup.attributed(inlines))
        case .bullet(let inlines):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("•")
                Text(ChatMarkup.attributed(inlines))
            }
        case .code(let text):
            Text(text)
                .font(.body.monospaced())
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: PMRadius.sm)
                    .fill(Color.secondary.opacity(0.12)))
        }
    }
}

/// Subviews left to right at their own size, onto a new line when the
/// next one does not fit the proposed width.
private struct ChipFlow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames = Self.frames(subviews, width: proposal.width ?? .infinity, spacing: spacing)
        return CGSize(width: frames.map(\.maxX).max() ?? 0, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, Self.frames(subviews, width: bounds.width, spacing: spacing)) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          proposal: ProposedViewSize(frame.size))
        }
    }

    private static func frames(_ subviews: Subviews, width: CGFloat, spacing: CGFloat) -> [CGRect] {
        var frames: [CGRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += lineHeight + spacing
                lineHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        return frames
    }
}

// MARK: - Notices

/// One line per thing the panel must say (§15): offline or stale data, an
/// account to reconnect, Google refusing an account, a failure. Never a
/// response body.
private struct ChatPanelNotices: View {
    let integration: ChatIntegration
    let offline: Bool
    let accounts: [String]
    let panelShown: Bool

    var body: some View {
        // Read again as time passes: the staleness note appears on its own.
        TimelineView(.periodic(from: .now, by: 30)) { context in
            content(lines(now: context.date))
        }
    }

    @ViewBuilder
    private func content(_ lines: [String]) -> some View {
        if !lines.isEmpty {
            // One stack: inside TimelineView two sibling views were laid
            // over each other, and the divider crossed the text.
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                        Text(line).lineLimit(2)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("chatPanel.notice")
                Divider()
            }
        }
    }

    private func lines(now: Date) -> [String] {
        let connected = accounts.filter { integration.connected.contains($0) }
        var out: [String] = []
        let period = ChatPolling.listInterval(panelShown: panelShown, appActive: true,
                                              lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
        if let note = ChatPolling.staleness(polled: connected.map { integration.polledAt[$0] }, offline: offline,
                                            period: period, now: now,
                                            time: { $0.formatted(date: .omitted, time: .shortened) }) {
            out.append(note)
        }
        for id in connected {
            switch integration.status(for: id) {
            case .needsConsent: out.append("Reconnect Google Chat for \(id) in Settings → Accounts.")
            case .needsUpgrade:
                out.append("Reconnect Google Chat for \(id) in Settings → Accounts to show its conversations.")
            case .unavailable: out.append("Google Chat isn't available for \(id).")
            default:
                if integration.needsSendScope(id) {
                    out.append("Reconnect Google Chat for \(id) in Settings → Accounts to send messages.")
                }
                if let failure = integration.failures[id] { out.append(failure) }
            }
        }
        return out
    }
}

// MARK: - Compose box

/// Gmail Chat's compose bar: a pill holding the text ("History is on" /
/// "History is off" until typed), Formatting, Emoji and Upload; to its
/// right the split Send, a schedule caret and the send arrow, each in its
/// own pill.
/// Return sends, Shift+Return adds a line (the key monitor inserts it,
/// `ChatPanelKeys.newLine`). After Reply in a named space, a line says the
/// message goes in the thread, with a way out.
private struct ChatComposeBox: View {
    @Environment(MailStore.self) private var store
    @Bindable var shell: ChatShell
    let space: ChatSpaceItem
    @FocusState private var focused: Bool
    /// Where the picked emoji goes: the field's selection when the button opened the picker.
    @State private var emojiSelection = NSRange(location: 0, length: 0)
    @State private var picking = false
    @State private var scheduling = false

    var body: some View {
        let text = shell.drafts[space.id] ?? ""
        let files = shell.uploads[space.id] ?? []
        let tooLong = shell.wireText(space.id).utf8.count > ChatShell.maxBytes
        // A file past the limit, or a Send uploading, holds the arrow too.
        let empty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && files.isEmpty
            || files.contains { $0.file == nil } || shell.uploadingSend.contains(space.id)
        let canSend = shell.canSend(space.id)
        VStack(alignment: .leading, spacing: 4) {
            if !files.isEmpty { ChatUploadChips(shell: shell, spaceId: space.id, files: files) }
            if shell.replyThread[space.id] != nil {
                HStack(spacing: 6) {
                    Label("Replying in thread", systemImage: "arrowshape.turn.up.left")
                    Spacer(minLength: 4)
                    Button { shell.replyThread[space.id] = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless)
                        .help("Send as a new message")
                        .accessibilityLabel("Send as a new message")
                        .accessibilityIdentifier("chatPanel.replyThread.cancel")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("chatPanel.replyThread")
            }
            if shell.mention?.spaceId == space.id, shell.mentionListShown {
                ChatMentionList(shell: shell, accountId: space.accountId) { focused = true }
            }
            if shell.formatBarShown { formatBar }
            HStack(alignment: .bottom, spacing: 6) {
                HStack(alignment: .center, spacing: 2) {
                    TextField(space.historyOff ? "History is off" : "History is on", text: Binding(
                        get: { shell.drafts[space.id] ?? "" },
                        set: { shell.drafts[space.id] = $0 }), axis: .vertical)
                        .textFieldStyle(.plain)
                        .lineLimit(1...6)
                        .focused($focused)
                        .onSubmit { send(disabled: tooLong || empty) }
                        .accessibilityLabel("Message \(ChatText.line(space.displayName))")
                        .accessibilityIdentifier("chatPanel.compose")
                    Button { shell.formatBarShown.toggle() } label: {
                        Image(systemName: "textformat").font(.system(size: 14))
                            .foregroundStyle(shell.formatBarShown ? Color.accentColor : Color.secondary)
                            .chatHoverCircle()
                    }
                    .buttonStyle(.plain)
                    .help(shell.formatBarShown ? "Hide formatting options" : "Show formatting options")
                    .accessibilityLabel("Formatting options")
                    .accessibilityValue(shell.formatBarShown ? "shown" : "hidden")
                    .accessibilityIdentifier("chatPanel.formatToggle")
                    // Gmail Chat's picker, the reactions' one; the system's
                    // Character Viewer stays in Edit ▸ Emoji & Symbols.
                    Button {
                        emojiSelection = composeField(text)?.selectedRange()
                            ?? NSRange(location: (text as NSString).length, length: 0)
                        emojiShown.wrappedValue = true
                    } label: {
                        Image(systemName: "face.smiling").font(.system(size: 14))
                            .foregroundStyle(.secondary)
                            .chatHoverCircle()
                    }
                    .buttonStyle(.plain)
                    .help("Emoji")
                    .accessibilityLabel("Emoji")
                    .accessibilityIdentifier("chatPanel.emoji")
                    .popover(isPresented: emojiShown, arrowEdge: .top) {
                        EmojiGridPicker(onPick: insertEmoji)
                            .environment(store)
                            .onDisappear { store.reactionSearch = nil }
                    }
                    // Upload, as Gmail's Chat: only what the API can send.
                    Menu {
                        Button("Upload from computer") { picking = true }
                            .accessibilityIdentifier("chatPanel.upload.fromComputer")
                    } label: {
                        Image(systemName: "tray.and.arrow.up").font(.system(size: 14))
                            .foregroundStyle(.secondary)
                            .chatHoverCircle()
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .disabled(!canSend)
                    .help("Upload from computer")
                    .accessibilityLabel("Add attachment")
                    .accessibilityIdentifier("chatPanel.add")
                }
                .padding(.leading, 14)
                .padding(.trailing, 6)
                .padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 18).fill(Color.secondary.opacity(0.12)))
                // Gmail Chat's split button: the caret opens the schedule menu, the arrow sends.
                let scheduleOff = shell.scheduleOffReason(space.id)
                Menu {
                    Button("Schedule send") { scheduling = true }
                        .accessibilityIdentifier("chatPanel.scheduleSend")
                } label: {
                    Image(systemName: "chevron.down").font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .chatSendPill()
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(scheduleOff != nil || tooLong
                          || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help(scheduleOff ?? "More send options")
                .accessibilityLabel("More send options")
                .accessibilityIdentifier("chatPanel.sendOptions")
                Button { send(disabled: tooLong || empty) } label: {
                    Image(systemName: "paperplane.fill").font(.system(size: 14))
                        .foregroundStyle(canSend && !empty && !tooLong ? Color.accentColor : Color.secondary)
                        .chatSendPill()
                }
                .buttonStyle(.plain)
                .disabled(!canSend || tooLong || empty)
                .help(canSend ? "Send message" : shell.sendOffReason(space.id))
                .accessibilityLabel("Send message")
                .accessibilityIdentifier("chatPanel.send")
            }
            if tooLong {
                Text("Message too long").font(.caption).foregroundStyle(.red)
                    .padding(.horizontal, 12)
            }
            if UITestCalendarProbe.isOn, let sent = shell.demoSentText {
                Text(sent).font(.system(size: 1)).opacity(0.01).accessibilityIdentifier("chatPanel.demoSent")
            }
        }
        .padding(10)
        .onChange(of: text) { old, new in
            let field = composeField(new)
            let caret = field?.selectedRange().location ?? (new as NSString).length
            shell.noteComposeChange(space.id, text: new, caret: caret)
            // After this change lands in the field: ":) " becomes "🙂 ".
            if let field, let edit = ChatCompose.emoticon(old: old, new: new, caret: caret) {
                let id = space.id
                DispatchQueue.main.async { shell.convertEmoticon(edit, in: id, typed: new, textView: field) }
            }
        }
        .sheet(isPresented: $scheduling) {
            // The mail compose's picker: presets, or a typed time.
            DatePickSheet(
                placeholder: "Send when? — try \"tomorrow 9am\", \"mon\", \"3:45pm\"",
                presets: SendSchedule.allCases.map { .init(title: $0.title, date: $0.date()) },
                footnote: ChatSchedule.footnote,
                minDate: Date()
            ) { date in
                if let date { Task { await shell.schedule(space.id, at: date) } }
            }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { shell.attach(urls: urls, to: space.id) }
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            guard canSend else { return false }
            let id = space.id
            ComposeAttachmentDrop.fileURLs(from: providers) { shell.attach(urls: $0, to: id) }
            return providers.contains { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        }
        .onChange(of: focused) { shell.composeFocused = focused }
        .onDisappear { shell.composeFocused = false }
        .onChange(of: shell.composeFocusRequest) {
            focused = true
            // Focusing selects all: typing would replace the quote.
            DispatchQueue.main.async {
                (NSApp.keyWindow?.firstResponder as? NSTextView)?.moveToEndOfDocument(nil)
            }
        }
    }

    /// Google Chat web's format bar: the styles Chat's markup can send.
    private var formatBar: some View {
        HStack(spacing: 2) {
            ForEach(ChatCompose.Style.allCases, id: \.self) { style in
                Button {
                    focused = true
                    shell.format(style, in: space.id, textView: NSApp.keyWindow?.firstResponder as? NSTextView)
                } label: {
                    Image(systemName: style.symbol).font(.system(size: 13)).frame(width: 26, height: 22)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help(style.title)
                .accessibilityLabel(style.title)
                .accessibilityIdentifier("chatPanel.format.\(style.rawValue)")
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chatPanel.formatBar")
    }

    /// The field's text view, when it has the focus.
    private func composeField(_ text: String) -> NSTextView? {
        (NSApp.keyWindow?.firstResponder as? NSTextView).flatMap { $0.string == text ? $0 : nil }
    }

    /// The emoji picker of the compose box, through the reaction picker's
    /// state (`MailStore.reactionPickerMessageId`): Esc closes it and
    /// typing goes to its search.
    private var emojiShown: Binding<Bool> {
        let id = "chat-compose|" + space.id
        return Binding(get: { store.reactionPickerMessageId == id },
                       set: { shown in
                           if shown {
                               store.reactionPickerMessageId = id
                               store.reactionSearch = ""
                           } else if store.reactionPickerMessageId == id {
                               store.reactionPickerMessageId = nil
                           }
                       })
    }

    /// The picked emoji replaces the selection; the caret goes after it.
    private func insertEmoji(_ emoji: String) {
        emojiShown.wrappedValue = false
        let caret = shell.insert(emoji, in: space.id, replacing: emojiSelection)
        focused = true
        DispatchQueue.main.async {
            (NSApp.keyWindow?.firstResponder as? NSTextView)?.setSelectedRange(NSRange(location: caret, length: 0))
        }
    }

    private func send(disabled: Bool) {
        guard shell.canSend(space.id), !disabled else { return }
        let id = space.id
        // An emoticon the message ends with, as if a space followed it.
        let draft = shell.drafts[id] ?? ""
        if let edit = ChatCompose.trailingEmoticon(draft) {
            shell.drafts[id] = (draft as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
        }
        Task { await shell.send(id) }
    }
}

/// Chat web's @mention list above a field: the compose box's, or a
/// message's being edited (DEC-150, DEC-154).
private struct ChatMentionList: View {
    let shell: ChatShell
    let accountId: String
    /// After a click: the focus back in the field.
    let onPick: () -> Void

    /// Chat web's @mention list above the field: name and photo, the
    /// highlighted row as the keys move it (↑/↓, Return or Tab, Esc).
    var body: some View {
        let candidates = shell.mentionCandidates
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(candidates.enumerated()), id: \.element.user) { index, member in
                Button {
                    shell.pickMention(member, textView: NSApp.keyWindow?.firstResponder as? NSTextView)
                    onPick()
                } label: {
                    HStack(spacing: 8) {
                        if member == .all {
                            Image(systemName: "person.3.fill").frame(width: 24, height: 24)
                                .foregroundStyle(.secondary)
                            Text("@all").font(.body.weight(.medium))
                            Text("Notify everyone").font(.caption).foregroundStyle(.secondary)
                        } else {
                            AccountAvatarView(name: member.name, key: member.user, size: 24,
                                              photo: shell.avatar(accountId: accountId, user: member.user))
                                .accessibilityHidden(true)
                            Text(member.name).lineLimit(1)
                            if let hint = member.hint {
                                Text(hint).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(index == shell.mention?.highlighted ? Color.accentColor.opacity(0.18) : .clear)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(member == .all ? "@all, notify everyone"
                                    : [member.name, member.hint].compactMap { $0 }.joined(separator: " "))
                .accessibilityAddTraits(index == shell.mention?.highlighted ? .isSelected : [])
                .accessibilityIdentifier("chatPanel.mention.\(member.user)")
            }
        }
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25)))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chatPanel.mentions")
    }
}

// MARK: - Scheduled messages

/// Google Chat web's scheduled messages above the field: the text, when it
/// sends (or why it did not), Edit, Send now (Retry) and Cancel; and that
/// this Mac sends them (DEC-153).
private struct ChatScheduledList: View {
    let shell: ChatShell
    let rows: [ChatScheduledRecord]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Label("Scheduled", systemImage: "clock").font(.caption.weight(.semibold))
                Spacer(minLength: 4)
                Text(ChatSchedule.footnote).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            // A few rows, then it scrolls: the conversation keeps its room.
            ScrollView {
                VStack(alignment: .leading, spacing: 4) { ForEach(rows) { row($0) } }
            }
            .frame(height: min(120, CGFloat(rows.count) * 40))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chatPanel.scheduled")
    }

    private func row(_ row: ChatScheduledRecord) -> some View {
        let when = shell.isEditing(row) ? "Paused while you edit it"
            : row.failure ?? "Sends " + SendSchedule.describe(row.sendAt)
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(ChatText.line(row.draft)).lineLimit(1)
                Text(when).font(.caption).foregroundStyle(row.failure == nil ? Color.secondary : Color.red)
            }
            Spacer(minLength: 4)
            Button("Edit") { shell.editScheduled(row) }
                .accessibilityIdentifier("chatPanel.scheduled.edit")
            Button(row.failure == nil ? "Send now" : "Retry") { Task { await shell.post(row) } }
                .disabled(!shell.canSend(row.spaceId))
                .accessibilityIdentifier("chatPanel.scheduled.sendNow")
            Button("Cancel") { Task { await shell.cancelScheduled(row) } }
                .accessibilityIdentifier("chatPanel.scheduled.cancel")
        }
        .buttonStyle(.borderless)
        .font(.callout)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Scheduled: \(ChatText.line(row.draft)), \(when)")
        .accessibilityIdentifier("chatPanel.scheduled.row")
    }
}

// MARK: - Attachment chips

/// The files attached in the compose box, as Google Chat web's chips: a
/// thumbnail for an image, else the file's icon; name, size, the upload's
/// progress or failure, and remove (which cancels a running upload).
private struct ChatUploadChips: View {
    let shell: ChatShell
    let spaceId: String
    let files: [ChatUpload]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(files) { chip($0) }
            }
            .padding(.horizontal, 12)
        }
        .accessibilityIdentifier("chatPanel.uploads")
    }

    private func chip(_ file: ChatUpload) -> some View {
        let size = ByteCountFormatter.string(fromByteCount: Int64(file.size), countStyle: .file)
        let failure: String? = if case .failed(let reason) = file.state { reason } else { nil }
        return HStack(spacing: 6) {
            Group {
                if let image = shell.images[ChatShell.uploadKey(file.id)] {
                    Image(nsImage: image).resizable().scaledToFill()
                } else {
                    Image(nsImage: NSWorkspace.shared.icon(for: UTType(mimeType: file.contentType) ?? .data))
                        .resizable()
                }
            }
            .frame(width: 28, height: 28)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            VStack(alignment: .leading, spacing: 1) {
                Text(file.name).font(.caption.weight(.medium)).lineLimit(1).truncationMode(.middle)
                if let failure {
                    Text(failure).font(.caption2).foregroundStyle(.red).lineLimit(1)
                } else if case .uploading(let share) = file.state {
                    ProgressView(value: share).progressViewStyle(.linear).controlSize(.mini).frame(width: 80)
                } else {
                    Text(size).font(.caption2).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: 140, alignment: .leading)
            Button { shell.removeUpload(file.id, in: spaceId) } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .help("Remove \(file.name)")
                .accessibilityLabel("Remove \(file.name)")
                .accessibilityIdentifier("chatPanel.upload.remove")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: PMRadius.sm))
        .overlay(RoundedRectangle(cornerRadius: PMRadius.sm)
            .strokeBorder(failure == nil ? Color.secondary.opacity(0.25) : Color.red.opacity(0.6)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(file.name), \(size)")
        .accessibilityValue(Self.state(file.state))
        .accessibilityIdentifier("chatPanel.upload")
    }

    private static func state(_ state: ChatUpload.State) -> String {
        switch state {
        case .waiting: return "Ready"
        case .uploading(let share): return "Uploading, \(Int(share * 100)) percent"
        case .uploaded: return "Uploaded"
        case .failed(let reason): return reason
        }
    }
}
