import SwiftUI

/// What the reading pane's toolbar needs from the mounted conversation.
///
/// The toolbar lives *outside* `.id(thread.id)` (see `ThreadDetailToolbar`),
/// so it cannot read `ThreadDetailView`'s `@State` directly. The mounted pane
/// publishes its messages here and installs the actions that touch its own
/// state (alerts, Markdown export).
@Observable
final class ThreadToolbarModel {
    struct Actions {
        var copyMarkdown: () -> Void
        var saveMarkdown: () -> Void
        var unsubscribe: (Message) -> Void
        var confirmBlock: (String, MailThread) -> Void
    }

    private(set) var threadId: String?
    private(set) var messages: [Message] = []
    /// Read only from button actions, never while rendering.
    @ObservationIgnored private(set) var actions: Actions?
    @ObservationIgnored private var actionsThreadId: String?

    func publish(threadId: String, messages: [Message]) {
        if self.threadId != threadId { self.threadId = threadId }
        if self.messages != messages { self.messages = messages }
    }

    func install(_ actions: Actions, threadId: String) {
        self.actions = actions
        actionsThreadId = threadId
    }

    /// The outgoing pane's `onDisappear` can run after the incoming pane's
    /// `onAppear`, so only the current owner may clear.
    func uninstall(threadId: String) {
        guard actionsThreadId == threadId else { return }
        actions = nil
        actionsThreadId = nil
    }
}

/// Reading-pane title and toolbar, applied by the pane's host *outside*
/// `.id(thread.id)`.
///
/// `ThreadDetailView` is remounted for every conversation. When the toolbar
/// was declared inside it, each open tore down and re-created every
/// `NSToolbarItem` — measured at over half of the main-thread work of opening
/// a thread. Declared here the items keep their identity and only their
/// content updates.
struct ThreadDetailToolbar: ViewModifier {
    @Environment(MailStore.self) private var store
    /// The ⋮ button's view, where its menu pops up.
    @State private var moreMenuAnchor = MoreMenuAnchor()
    let thread: MailThread
    let compactMode: Bool
    var focusMode: Bool = false
    var splitMode: Bool = false
    let model: ThreadToolbarModel
    /// Covers the frames before the remounted pane publishes: the host
    /// already holds the warm payload the pane seeds itself from.
    var initialMessages: [Message]? = nil
    let onBack: () -> Void
    let onReply: (Message) -> Void

    /// This conversation's messages, or nil until the remounted pane (or the
    /// host's warm payload) supplies them.
    private var loadedMessages: [Message]? {
        if model.threadId == thread.id { return model.messages }
        return initialMessages
    }

    private var messages: [Message] { loadedMessages ?? [] }

    /// Decides only *which* buttons exist. During the frames before a cold
    /// conversation loads, the previous conversation's shape stands in, so
    /// Reply / Reply all / Forward are not removed and re-inserted on every
    /// open. Those buttons stay disabled until the real messages arrive, so
    /// a stand-in message is never acted on.
    private var layoutMessages: [Message] { loadedMessages ?? model.messages }

    /// The three-pane reading pane: the window's pane buttons start its
    /// toolbar (`ContentView.mailboxLayout`). Previous/Next go with the
    /// actions at its end: as principal (centred) items they pulled the
    /// pane buttons, declared after them, toward the middle.
    private var readingPane: Bool { !(splitMode || focusMode || compactMode) }
    private var navPlacement: ToolbarItemPlacement { readingPane ? .automatic : .principal }

    func body(content: Content) -> some View {
        content
                .navigationTitle(store.isSearchActive ? "Search" : store.selectedView.title)
                // `.navigation` placement pins to the window's far leading edge
                // (traffic lights / above the sidebar) on macOS 26. Use
                // `.principal` so the close/prev/next trio sits in the detail
                // column's title region — left of the thread chrome, not over
                // the sidebar.
                .toolbarRole(.editor)
                .toolbar {
                // Left cluster: close the pane, prev/next thread.
                // Separate ToolbarItems (not a group) + hidden shared glass so
                // they don't merge into one capsule that lights up
                // when the thread scrolls. Spacers keep the trio off the title.
                if !readingPane {
                    ToolbarSpacer(.fixed, placement: .principal)
                }
                // Nothing here in the three-pane reading pane: the window's
                // pane toggle (⌥⌘0) shows and hides it.
                if splitMode || focusMode || compactMode {
                ToolbarItem(placement: .principal) {
                    if splitMode {
                        Button(action: onBack) {
                            Label("Exit Side by Side",
                                  systemImage: "arrow.down.right.and.arrow.up.left")
                        }
                        .help("Exit side by side (esc or \(AppShortcut.sideBySide.glyphs))")
                        .accessibilityIdentifier("exitSplitButton")
                        .focusable(false)
                        .focusEffectDisabled()
                    } else if focusMode {
                        Button(action: onBack) {
                            Label("Exit Focus",
                                  systemImage: "arrow.down.right.and.arrow.up.left")
                        }
                        .help("Exit full-app conversation (esc or \(AppShortcut.focusConversation.glyphs))")
                        .accessibilityIdentifier("exitFocusButton")
                        .focusable(false)
                        .focusEffectDisabled()
                    } else if compactMode {
                        Button(action: onBack) {
                            Label("Back to inbox", systemImage: "chevron.left")
                        }
                        .help("Back to conversation list (esc)")
                        .accessibilityIdentifier("compactBackButton")
                        .focusable(false)
                        .focusEffectDisabled()
                    }
                }
                .pmHideSharedBackground()
                }
                // Prev/next drive the list selection, which split's conversation
                // column is decoupled from — hide them there.
                if !splitMode {
                    ToolbarItem(placement: navPlacement) {
                        Button { store.moveSelection(-1, intent: .explicitOpen) } label: {
                            Label("Previous", systemImage: "chevron.up")
                        }
                        .help("Previous conversation (\(store.keyBindings.displayKey(for: .prev)))")
                        .focusable(false)
                        .focusEffectDisabled()
                    }
                    .pmHideSharedBackground()
                    ToolbarItem(placement: navPlacement) {
                        Button { store.moveSelection(1, intent: .explicitOpen) } label: {
                            Label("Next", systemImage: "chevron.down")
                        }
                        .help("Next conversation (\(store.keyBindings.displayKey(for: .next)))")
                        .focusable(false)
                        .focusEffectDisabled()
                    }
                    .pmHideSharedBackground()
                }
                if !readingPane {
                    ToolbarSpacer(.fixed, placement: .principal)
                }
                ToolbarItemGroup {
                    // Gmail: Archive for Inbox mail, Move to Inbox otherwise.
                    if InboxMove.offered(for: thread) {
                        Button { store.moveToInboxTargets(thread) } label: {
                            Label(InboxMove.title, systemImage: ThreadRowMenuItem.moveToInbox.symbol)
                        }
                        .help(store.keyBindings.key(for: .moveToInbox).map {
                            "\(InboxMove.title) (\($0))" } ?? InboxMove.title)
                        .accessibilityIdentifier("toolbar.moveToInbox")
                    } else {
                        Button { store.archive(thread) } label: {
                            Label("Archive", systemImage: ThreadRowMenuItem.archive.symbol)
                        }
                        .help("Archive (\(store.keyBindings.displayKey(for: .archive)))")
                        .disabled(store.isPartlyTrashedRow(thread))
                    }
                    Button { store.toggleStar(thread) } label: {
                        Label(thread.isStarred ? "Unstar" : "Star",
                              systemImage: (thread.isStarred ? ThreadRowMenuItem.unstar : .star).symbol)
                            .foregroundStyle(thread.isStarred ? .yellow : .primary)
                    }
                    .help(thread.isStarred
                          ? "Unstar (\(store.keyBindings.displayKey(for: .toggleStar)))"
                          : "Star (\(store.keyBindings.displayKey(for: .toggleStar)))")
                    .disabled(store.isPartlyTrashedRow(thread))
                    Button { store.openLabelPicker() } label: {
                        Label("Label", systemImage: ThreadRowMenuItem.labelAs.symbol)
                    }
                    .help("Labels (\(store.keyBindings.displayKey(for: .label)))")
                    Button(role: .destructive) { store.trash(thread) } label: {
                        Label("Delete", systemImage: ThreadRowMenuItem.delete.symbol)
                    }
                    .help("Delete (\(store.keyBindings.displayKey(for: .trash)))")
                    .disabled(thread.inTrash || store.isPartlyTrashedRow(thread))
                    // Reply/forward target the newest *sent* message — never a draft
                    // (shared ForwardComposer.newestSentMessage; drafts open via
                    // Continue / editDraft, not Reply).
                    if let layoutLast = ForwardComposer.newestSentMessage(in: layoutMessages) {
                        let loaded = loadedMessages != nil
                        let last = ForwardComposer.newestSentMessage(in: messages) ?? layoutLast
                        Button { onReply(last) } label: {
                            Label("Reply", systemImage: ThreadRowMenuItem.reply.symbol)
                        }
                        .help("Reply (\(store.keyBindings.displayKey(for: .reply)))")
                        .disabled(!loaded)
                        if AIFeatures.isEnabled {
                            Button { store.handleSelectedThreadWithAI() } label: {
                                Label("Handle with AI", systemImage: "wand.and.sparkles")
                            }
                            .help("Handle with AI · the agent works this conversation and stops before anything is sent")
                        }
                        if ReplyComposer.hasAdditionalReplyAllRecipients(
                            last, ownAddresses: store.ownEmailAddresses) {
                            Button {
                                store.openCompose(.init(replyTo: last, replyAll: true))
                            } label: {
                                Label("Reply all", systemImage: ThreadRowMenuItem.replyAll.symbol)
                            }
                            .help("Reply all (\(store.keyBindings.displayKey(for: .replyAll)))")
                            .disabled(!loaded)
                        }
                        Button {
                            store.openCompose(.init(replyTo: last, forward: true))
                        } label: {
                            Label("Forward", systemImage: ThreadRowMenuItem.forward.symbol)
                        }
                        .help("Forward newest message (\(store.keyBindings.displayKey(for: .forward))) · starts a new conversation")
                        .disabled(!loaded)
                    }
                    // Gmail's "⋮". A Button, as its neighbours: a SwiftUI `Menu` in
                    // a toolbar is a pop-up button of 30×28, smaller than they
                    // are (36–38×52, train 14's accessibility tree). The click pops up
                    // the same items as an NSMenu.
                    Button {
                        showMoreMenu()
                    } label: {
                        // Only the image is rotated: a ready-made template image.
                        Label { Text("More") } icon: { Image(nsImage: VerticalEllipsis.image) }
                            .background(MoreMenuAnchorView(anchor: moreMenuAnchor))
                    }
                    .accessibilityIdentifier("toolbar.more")
                    .help("More actions")
                }
            }
    }
}

/// The "ellipsis" symbol turned a quarter, as a template image the toolbar
/// tints and sizes like its other symbols.
enum VerticalEllipsis {
    static let image: NSImage = {
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        guard let symbol = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: nil)?
            .withSymbolConfiguration(config) else { return NSImage() }
        let size = NSSize(width: symbol.size.height, height: symbol.size.width)
        let turned = NSImage(size: size, flipped: false) { rect in
            let t = NSAffineTransform()
            t.translateX(by: rect.midX, yBy: rect.midY)
            t.rotate(byDegrees: 90)
            t.concat()
            symbol.draw(in: NSRect(x: -symbol.size.width / 2, y: -symbol.size.height / 2,
                                   width: symbol.size.width, height: symbol.size.height))
            return true
        }
        turned.isTemplate = true
        return turned
    }()
}

// MARK: "More" (⋮) menu

/// One row of the "More" menu; no action is a divider.
private struct MoreMenuRow {
    var title = ""
    var symbol = ""
    var enabled = true
    var tip: String? = nil
    var action: (@MainActor () -> Void)? = nil
    static let divider = MoreMenuRow()
}

/// A menu item that runs a closure.
@MainActor
private final class MoreMenuItem: NSMenuItem {
    private let handler: @MainActor () -> Void

    init(_ row: MoreMenuRow, handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        super.init(title: row.title, action: #selector(fire), keyEquivalent: "")
        target = self
        isEnabled = row.enabled
        toolTip = row.tip
        // The accessibility identifier of a menu item defaults to its action
        // ("menuAction:"), the same for every row: a UI test needs its own.
        identifier = NSUserInterfaceItemIdentifier("toolbar.more.\(row.title)")
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        let symbol = NSImage(systemSymbolName: row.symbol, accessibilityDescription: row.title)
        image = symbol?.withSymbolConfiguration(config) ?? symbol
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func fire() { handler() }
}

extension ThreadDetailToolbar {
    /// The rows of the menu as the SwiftUI menu had them: same items, order,
    /// groups, icons (one per action, `ThreadRowMenuItem`) and disabled states.
    @MainActor
    fileprivate func moreMenuRows() -> [MoreMenuRow] {
        let partlyTrashed = store.isPartlyTrashedRow(thread)
        var rows: [MoreMenuRow] = []
        // Hidden when only one non-draft message (drafts are excluded from the
        // package, so counting them would falsely enable this).
        if ForwardComposer.forwardableMessages(messages).count > 1,
           let last = ForwardComposer.newestSentMessage(in: messages) {
            rows.append(.init(title: "Forward all", symbol: "arrowshape.turn.up.forward") {
                store.openCompose(.init(replyTo: last, forward: true, forwardAll: true))
            })
        }
        rows.append(.divider)
        rows.append(.init(title: "Copy as Markdown", symbol: "doc.on.clipboard") {
            model.actions?.copyMarkdown()
        })
        rows.append(.init(title: "Save as Markdown…", symbol: "square.and.arrow.down") {
            model.actions?.saveMarkdown()
        })
        // Tooltip as `.help(_:shortcut:)` wrote it (`AppShortcut.help`).
        rows.append(.init(title: "Copy Gmail link", symbol: ThreadRowMenuItem.copyLink.symbol,
                          tip: "Copy Gmail link (\(AppShortcut.copyLink.glyphs))") {
            store.copyThreadLink(thread)
        })
        rows.append(.divider)
        let read = (thread.isUnread ? ThreadRowMenuItem.markRead : .markUnread)
        rows.append(.init(title: thread.isUnread ? "Mark as read" : "Mark as unread",
                          symbol: read.symbol, enabled: !partlyTrashed) {
            store.setRead(thread, read: thread.isUnread)
        })
        rows.append(.init(title: "Snooze", symbol: ThreadRowMenuItem.snooze.symbol,
                          enabled: !partlyTrashed) {
            store.mailboxOverlay = .snoozeThread(thread)
        })
        let mute = (thread.isMuted ? ThreadRowMenuItem.unmute : .mute)
        let muteTitle = thread.isMuted ? "Unmute" : "Mute"
        rows.append(.init(title: muteTitle, symbol: mute.symbol, enabled: !partlyTrashed,
                          tip: "\(muteTitle) (\(store.keyBindings.displayKey(for: .mute)))") {
            store.toggleMuteTargets(thread)
        })
        rows.append(.init(
            title: thread.isImportant ? "Mark as not important" : "Mark as important",
            symbol: thread.isImportant ? "flag.slash" : "flag", enabled: !partlyTrashed,
            tip: thread.isImportant
                ? "Mark as not important (\(store.keyBindings.displayKey(for: .markNotImportant)))"
                : "Mark as important (\(store.keyBindings.displayKey(for: .markImportant)))") {
            store.setImportantTargets(!thread.isImportant, thread: thread)
        })
        rows.append(.init(title: "Move to…", symbol: ThreadRowMenuItem.moveTo.symbol,
                          tip: "Move to (\(store.keyBindings.displayKey(for: .moveTo)))") {
            store.openMovePicker(thread: thread)
        })
        rows.append(.divider)
        if thread.inSpam {
            rows.append(.init(title: "Not spam", symbol: SelectionBarAction.notSpamSymbol,
                              enabled: !partlyTrashed,
                              tip: "Not spam (\(store.keyBindings.displayKey(for: .markSpam)))") {
                store.markNotSpam(thread)
            })
        } else {
            rows.append(.init(title: "Report spam", symbol: SelectionBarAction.reportSpamSymbol,
                              enabled: !partlyTrashed,
                              tip: "Report spam (\(store.keyBindings.displayKey(for: .markSpam)))") {
                store.markSpam(thread)
            })
        }
        // Report phishing deferred — public Gmail API has no phishing endpoint
        // (docs/plans/2026-07-11-report-phishing-deferred.md). Block is the
        // local equivalent (From → Spam on sight).
        let blockEmail = thread.fromEmail
        if !blockEmail.isEmpty,
           !store.accounts.contains(where: { $0.id.lowercased() == blockEmail.lowercased() }) {
            if store.isBlocked(blockEmail) {
                rows.append(.init(title: "Unblock \(blockEmail)",
                                  symbol: "person.crop.circle.badge.checkmark") {
                    store.unblockSender(blockEmail)
                })
            } else {
                rows.append(.init(title: "Block sender", symbol: "person.crop.circle.badge.xmark") {
                    model.actions?.confirmBlock(blockEmail, thread)
                })
            }
        }
        if !thread.inSpam, let msg = ListUnsubscribe.preferredMessage(in: messages) {
            rows.append(.init(title: "Unsubscribe", symbol: "envelope.badge.minus") {
                model.actions?.unsubscribe(msg)
            })
        }
        rows.append(.init(title: "Open in Gmail", symbol: "safari") {
            store.openInGmail(thread)
        })
        return rows
    }

    /// Pops the menu up under the button. A leading, doubled or trailing
    /// divider is left out.
    @MainActor
    fileprivate func showMoreMenu() {
        let menu = NSMenu()
        menu.autoenablesItems = false
        var pendingDivider = false
        for row in moreMenuRows() {
            if row.action == nil {
                pendingDivider = !menu.items.isEmpty
                continue
            }
            if pendingDivider { menu.addItem(.separator()); pendingDivider = false }
            menu.addItem(MoreMenuItem(row, handler: row.action!))
        }
        // Just under the button, in its own view (as the Compose signature
        // menu); at the pointer when the view is not in a window yet.
        if let view = moreMenuAnchor.view, view.window != nil {
            let y = view.isFlipped ? view.bounds.maxY + 2 : -2
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: y), in: view)
        } else {
            menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        }
    }
}

/// Holds the ⋮ button's view.
@MainActor
final class MoreMenuAnchor {
    weak var view: NSView?
}

private struct MoreMenuAnchorView: NSViewRepresentable {
    let anchor: MoreMenuAnchor

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        anchor.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        anchor.view = view
    }
}
