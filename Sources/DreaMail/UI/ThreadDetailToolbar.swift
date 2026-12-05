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

/// The items of the "More" menu, as SwiftUI: shown by an `NSHostingMenu`
/// popped up from the ⋮ button (a toolbar `Menu` is a pop-up button smaller
/// than the other toolbar buttons). Hand-built `NSMenuItem`s with an `image`
/// showed no icons on the CI runner; SwiftUI `Label`s with `.titleAndIcon` do.
private struct MoreMenuContent: View {
    let store: MailStore
    let thread: MailThread
    let messages: [Message]
    let model: ThreadToolbarModel

    var body: some View {
        Group {
            // Hide when only one non-draft message (drafts are excluded
            // from the package — counting them would falsely enable this).
            if ForwardComposer.forwardableMessages(messages).count > 1,
               let last = ForwardComposer.newestSentMessage(in: messages) {
                Button {
                    store.openCompose(.init(
                        replyTo: last, forward: true, forwardAll: true))
                } label: {
                    Label("Forward all", systemImage: "arrowshape.turn.up.forward")
                }
            }
            Divider()
            Button {
                model.actions?.copyMarkdown()
            } label: {
                Label("Copy as Markdown", systemImage: "doc.on.clipboard")
            }
            Button {
                model.actions?.saveMarkdown()
            } label: {
                Label("Save as Markdown…", systemImage: "square.and.arrow.down")
            }
            Button {
                store.copyThreadLink(thread)
            } label: {
                Label("Copy Gmail link", systemImage: ThreadRowMenuItem.copyLink.symbol)
            }
            .help("Copy Gmail link", shortcut: .copyLink)
            Divider()
            Button {
                store.setRead(thread, read: thread.isUnread)
            } label: {
                Label(thread.isUnread ? "Mark as read" : "Mark as unread",
                      systemImage: (thread.isUnread
                        ? ThreadRowMenuItem.markRead : .markUnread).symbol)
            }
            .disabled(store.isPartlyTrashedRow(thread))
            Button {
                store.mailboxOverlay = .snoozeThread(thread)
            } label: {
                Label("Snooze", systemImage: ThreadRowMenuItem.snooze.symbol)
            }
            .disabled(store.isPartlyTrashedRow(thread))
            Button {
                store.toggleMuteTargets(thread)
            } label: {
                Label(thread.isMuted ? "Unmute" : "Mute",
                      systemImage: (thread.isMuted ? ThreadRowMenuItem.unmute : .mute).symbol)
            }
            .help("\(thread.isMuted ? "Unmute" : "Mute") (\(store.keyBindings.displayKey(for: .mute)))")
            .disabled(store.isPartlyTrashedRow(thread))
            Button {
                store.setImportantTargets(!thread.isImportant, thread: thread)
            } label: {
                Label(thread.isImportant ? "Mark as not important" : "Mark as important",
                      systemImage: thread.isImportant ? "flag.slash" : "flag")
            }
            .help(thread.isImportant
                  ? "Mark as not important (\(store.keyBindings.displayKey(for: .markNotImportant)))"
                  : "Mark as important (\(store.keyBindings.displayKey(for: .markImportant)))")
            .disabled(store.isPartlyTrashedRow(thread))
            Button {
                store.openMovePicker(thread: thread)
            } label: {
                Label("Move to…", systemImage: ThreadRowMenuItem.moveTo.symbol)
            }
            .help("Move to (\(store.keyBindings.displayKey(for: .moveTo)))")
            Divider()
            if thread.inSpam {
                Button {
                    store.markNotSpam(thread)
                } label: {
                    Label("Not spam", systemImage: SelectionBarAction.notSpamSymbol)
                }
                .help("Not spam (\(store.keyBindings.displayKey(for: .markSpam)))")
                .disabled(store.isPartlyTrashedRow(thread))
            } else {
                Button {
                    store.markSpam(thread)
                } label: {
                    Label("Report spam", systemImage: SelectionBarAction.reportSpamSymbol)
                }
                .help("Report spam (\(store.keyBindings.displayKey(for: .markSpam)))")
                .disabled(store.isPartlyTrashedRow(thread))
            }
            // Report phishing deferred — public Gmail API has no
            // phishing endpoint (other clients may soft-map to spam). See
            // docs/plans/2026-07-11-report-phishing-deferred.md.
            // Block is the local equivalent (From → Spam on sight).
            let blockEmail = thread.fromEmail
            if !blockEmail.isEmpty,
               !store.accounts.contains(where: {
                   $0.id.lowercased() == blockEmail.lowercased()
               }) {
                if store.isBlocked(blockEmail) {
                    Button {
                        store.unblockSender(blockEmail)
                    } label: {
                        Label("Unblock \(blockEmail)",
                              systemImage: "person.crop.circle.badge.checkmark")
                    }
                } else {
                    Button(role: .destructive) {
                        model.actions?.confirmBlock(blockEmail, thread)
                    } label: {
                        Label("Block sender",
                              systemImage: "person.crop.circle.badge.xmark")
                    }
                }
            }
            if !thread.inSpam,
               let msg = ListUnsubscribe.preferredMessage(in: messages) {
                Button {
                    model.actions?.unsubscribe(msg)
                } label: {
                    Label("Unsubscribe",
                          systemImage: "envelope.badge.minus")
                }
            }
            Button {
                store.openInGmail(thread)
            } label: {
                Label("Open in Gmail", systemImage: "safari")
            }
        }
        // macOS menus draw a Label's icon only with this.
        .labelStyle(.titleAndIcon)
    }
}

extension ThreadDetailToolbar {
    /// Pops the menu up under the button, in the button's own view; at the
    /// pointer when the view is not in a window yet.
    @MainActor
    fileprivate func showMoreMenu() {
        let menu = NSHostingMenu(rootView: MoreMenuContent(
            store: store, thread: thread, messages: messages, model: model))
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
private final class MoreMenuAnchor {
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
