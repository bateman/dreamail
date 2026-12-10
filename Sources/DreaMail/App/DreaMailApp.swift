import SwiftUI

/// On quit: flush a pending undo-send (so mail isn't lost inside the 10s
/// window) and shut down database work before process teardown. Background
/// GRDB readers must finish before SQLCipher's atexit shutdown or we crash
/// in sqlcipher_page_hmac (use-after-free on a live reader connection).
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static weak var store: MailStore?
    private var memoryPressureSource: DispatchSourceMemoryPressure?

    /// The notification delegate goes in before launch finishes, as the
    /// framework asks: without it, new mail posted while DreaMail is
    /// frontmost never appears (DEC-122).
    func applicationWillFinishLaunching(_ notification: Notification) {
        Notifier.installPresenter()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Apply a forced Light/Dark theme before the first window draws so a
        // non-system choice doesn't flash the system appearance at launch.
        AppTheme.apply(.current)
        // Compile the remote-image content rule once so the first message open
        // never pays the WKContentRuleList async hop.
        HTMLRemoteImageBlocker.prepareAtLaunch()
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical],
            queue: .main)
        source.setEventHandler {
            HTMLWebViewPool.drain()
            // Delivered on the main queue (see `queue:` above).
            MainActor.assumeIsolated {
                AppDelegate.store?.releaseMemoryUnderPressure()
            }
        }
        source.resume()
        memoryPressureSource = source
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let store = Self.store else { return .terminateNow }
        // The updater quits via `NSApp.terminate` from inside a main-actor
        // task, after awaiting this same shutdown. Answering `.terminateLater`
        // there deadlocks: AppKit spins a nested event loop inside `terminate`
        // waiting for the reply, but a nested loop can't re-enter the main
        // dispatch queue while the updater's callout is still on the stack, so
        // the replying Task below never runs. When the shutdown has already
        // run to completion there is nothing left to wait for — quit
        // synchronously.
        guard !store.hasCompletedTermination else { return .terminateNow }
        Task { @MainActor in
            await store.prepareForTermination()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

/// The standard macOS About panel, with a short description and the credit
/// to the project DreaMail derives from added to the credits.
enum AboutPanel {
    @MainActor
    static func show() {
        let credits = NSMutableAttributedString(
            string: "A native, local-first Gmail client for macOS.\n\n"
                + "Based on MishMail.",
            attributes: [
                .font: NSFont.systemFont(ofSize: 11),
                .foregroundColor: NSColor.secondaryLabelColor,
            ])
        let upstream = (credits.string as NSString).range(of: "MishMail")
        credits.addAttribute(.link, value: URL(string: "https://github.com/ronboger/mishmail")!,
                             range: upstream)

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        credits.addAttribute(.paragraphStyle, value: paragraph,
                             range: NSRange(location: 0, length: credits.length))

        NSApplication.shared.activate(ignoringOtherApps: true)
        let info = Bundle.main.infoDictionary
        NSApplication.shared.orderFrontStandardAboutPanel(options: [
            .credits: credits,
            // Shown as "Version 0.7.0 (build 1234 · abc1234, 6 Dec 2026)".
            .version: BuildIdentity.text(build: info?["CFBundleVersion"] as? String,
                                         commit: info?["DreaMailCommit"] as? String,
                                         commitDate: info?["DreaMailCommitDate"] as? String),
        ])
    }
}

/// One shared, persisted scale ladder for Settings and the text-size commands.
/// Keeping the values discrete avoids floating-point drift after repeated Cmd +
/// or Cmd − presses and lets Settings always select a real option.
enum AppFontScale {
    struct Option: Identifiable {
        let value: Double
        let title: String
        var id: Double { value }
    }

    static let options: [Option] = [
        .init(value: 0.8, title: "Smallest"),
        .init(value: 0.9, title: "Small"),
        .init(value: 1.0, title: "Default"),
        .init(value: 1.15, title: "Large"),
        .init(value: 1.3, title: "Extra Large"),
        .init(value: 1.45, title: "Huge"),
        .init(value: 1.6, title: "Largest"),
    ]

    static func closest(_ value: Double) -> Double {
        options.min { abs($0.value - value) < abs($1.value - value) }?.value ?? 1.0
    }

    static func step(_ value: Double, direction: Int) -> Double {
        let current = closest(value)
        guard let index = options.firstIndex(where: { $0.value == current }) else {
            return current
        }
        let next = min(max(index + direction, 0), options.count - 1)
        return options[next].value
    }
}

@main
struct DreaMailApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    // UI tests: the settings a previous test left are cleared before the
    // store, or any view, reads them (`UITestLaunchDefaults`).
    @State private var store: MailStore = {
        // First: a UI test outside `make ui-test` (Xcode's Cmd+U, a plain
        // xcodebuild) launches the daily Debug app; it quits before reading
        // or writing anything.
        UITestIdentity.quitIfForeignUITestLaunch()
        UITestLaunchDefaults.resetIfUITest()
        return MailStore()
    }()
    @AppStorage("fontScale") private var fontScale = 1.0
    // Same key and default as ContentView; ←/→ animate it the same way.
    @AppStorage("sidebarHidden") private var sidebarHidden = true
    /// The Calendar side panel's open state (View › Show Calendar, ⌥⌘K).
    @AppStorage(CalendarPanelLayout.shownKey) private var calendarPanelShown = false
    @AppStorage(AppTheme.storageKey) private var appThemeRaw = AppTheme.system.rawValue

    init() {
        // Before any window reads the policy: a legacy "don't load" choice
        // must become an explicit `ask` before a card can fall back to the
        // `.always` default.
        RemoteImagePolicy.migrateIfNeeded()
        // Before any model call: removed subscription sign-ins lose their
        // tokens and become API-key rows (DEC-162). Not in demo or UI-test
        // runs: they share the Debug app's defaults but not its Keychain.
        if OAuthConfig.usesKeychain(environment: ProcessInfo.processInfo.environment) {
            LLMProviderStore.retireRemovedSignIns {
                [errSecSuccess, errSecItemNotFound].contains(Keychain.deleteReportingStatus($0))
            }
        }
        // The price editor is gone (DEC-166): drop its stored overrides.
        UserDefaults.standard.removeObject(forKey: LLMTokens.retiredPricesKey)
        // "Use Ollama" gets its first value: on if Ollama answers (DEC-167).
        Task { await Ollama.decideEnabledIfNeeded() }
    }

    private var hasMessageSelection: Bool {
        store.selectedThread != nil || !store.checkedThreadIds.isEmpty
    }

    private var hasSingleThreadSelection: Bool {
        store.selectedThread != nil
    }

    var body: some Scene {
        // A fixed id gives the window a stable frame autosave name
        // ("main-AppWindow-1"). Without it SwiftUI derives the name from the
        // root view's full type (module, every modifier, runtime addresses),
        // which differs between launches, so the saved size is never found.
        WindowGroup(id: "main") {
            ContentView()
                .environment(store)
                .environmentObject(store.listFocus)
                // The accent provider: environment value and `.tint` for
                // everything in the window, sheets and popovers included.
                .mailAccentRoot(tintsDefault: true)
                .frame(minWidth: 900 + AccountRail.width, minHeight: 560)
                .onChange(of: appThemeRaw) {
                    AppTheme.apply(.from(raw: appThemeRaw))
                }
                // `[store]`: the store this window already keeps alive, named
                // so the weak captures below do not imply a strong one
                // (#ImplicitStrongCapture, Swift 6.4).
                .onAppear { [store] in
                    AppDelegate.store = store
                    AppTheme.apply(.from(raw: appThemeRaw))
                    UpdateChecker.shared.prepareForQuit = { [weak store] in
                        await store?.prepareForTermination()
                    }
                    UpdateChecker.shared.hasOpenDraft = { [weak store] in
                        store?.composeRequest != nil
                    }
                    UpdateChecker.shared.startPeriodicChecks()
                }
                // mailto: from browsers / other apps when we're the default
                // email reader (Settings → General can claim that role).
                .onOpenURL { store.handleOpenURL($0) }
                // Route external URLs to the window that is already open.
                // Without this a WindowGroup answers a mailto: from another
                // app (browser, calendar app, …) by spawning a second
                // DreaMail window — and since both observe the same store,
                // the compose card shows up twice.
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
        }
        // Wide enough for the default reading-pane layout to open as three
        // panes (MailLayout.threePaneMinimumWidth) rather than swapping the
        // list and the conversation.
        .defaultSize(width: MailLayout.defaultWindowWidth, height: 640)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About DreaMail") { AboutPanel.show() }
            }
            CommandGroup(after: .newItem) {
                Button("Sync All") { Task { await store.syncAll() } }
                    .appShortcut(.syncAll)
            }
            // No key equivalents here on purpose: menu chords reach AppKit
            // even while a text field is typing (⌘⌫ would trash a thread from
            // inside compose). The single-key shortcuts in ContentView's key
            // monitor already carry the typing and focus gates.
            CommandMenu("Message") {
                Button("Reply") { store.perform(.reply) }
                    .disabled(!hasSingleThreadSelection)
                Button("Reply All") { store.perform(.replyAll) }
                    .disabled(!hasSingleThreadSelection)
                Button("Forward") { store.perform(.forward) }
                    .disabled(!hasSingleThreadSelection)
                Divider()
                // Gmail: Move to Inbox in place of Archive when no target
                // is in the Inbox.
                if store.targetsOfferMoveToInbox {
                    Button(InboxMove.title) { store.perform(.moveToInbox) }
                        .disabled(!hasMessageSelection)
                } else {
                    Button("Archive") { store.perform(.archive) }
                        .disabled(!hasMessageSelection)
                }
                Button("Delete") { store.perform(.trash) }
                    .disabled(!hasMessageSelection)
                Button("Star/Unstar") {
                    store.perform(.toggleStar)
                }
                .disabled(!hasMessageSelection)
                Button("Mark Read/Unread") { store.perform(.toggleRead) }
                    .disabled(!hasMessageSelection)
                Button("Snooze…") { store.perform(.snooze) }
                    .disabled(!hasMessageSelection)
                Button("Label…") { store.perform(.label) }
                    .disabled(!hasSingleThreadSelection)
                // Same targets as `v`: the checked rows, else the focused one.
                Button("Move to…") { store.perform(.moveTo) }
                    .disabled(!hasMessageSelection)
                Button("Mute/Unmute") { store.perform(.mute) }
                    .disabled(!hasMessageSelection)
                Button("Mark as Important") { store.perform(.markImportant) }
                    .disabled(!hasMessageSelection)
                Button("Mark as Not Important") { store.perform(.markNotImportant) }
                    .disabled(!hasMessageSelection)
                Divider()
                Button("Next Message") { store.perform(.nextMessage) }
                    .disabled(store.openedThreadId == nil)
                Button("Previous Message") { store.perform(.previousMessage) }
                    .disabled(store.openedThreadId == nil)
                Button("Expand All Messages") { store.perform(.expandAll) }
                    .disabled(store.openedThreadId == nil)
                Button("Collapse All Messages") { store.perform(.collapseAll) }
                    .disabled(store.openedThreadId == nil)
            }
            CommandMenu("Go") {
                Button("Inbox") { store.goTo(.inbox) }
                Button("Starred") { store.goTo(.starred) }
                Button("Important") { store.goTo(.important) }
                Button("Sent") { store.goTo(.sent) }
                Button("Drafts") { store.goTo(.drafts) }
                Button("All Mail") { store.goTo(.allMail) }
                Button("Spam") { store.goTo(.spam) }
                Button("Trash") { store.goTo(.trash) }
                Button("Snoozed") { store.goTo(.snoozed) }
                Button("Reminders") { store.goTo(.reminders) }
                // All labelled mail in one list (`g l`); the sidebar now
                // lists the labels themselves.
                Button("Labels") { store.goTo(.labels) }
                ForEach(store.visibleSavedViews) { view in
                    Button(view.name) {
                        store.goTo(.saved(view.id ?? -1, view.name))
                    }
                }
            }
            // Slack/Chrome/VS Code convention. System "Paste and Match Style"
            // stays on ⌥⇧⌘V; this is the muscle-memory chord for plain paste
            // in any focused text field (compose, subject, search, settings).
            CommandGroup(after: .pasteboard) {
                Button("Paste without Formatting") {
                    NSApp.sendAction(#selector(NSTextView.pasteAsPlainText(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("v", modifiers: [.command, .shift])
            }
            CommandGroup(after: .sidebar) {
                // ⌃⌘S writes `sidebarHidden` itself, like ←/→, so the menu,
                // the keys and the split view never disagree.
                Button(sidebarHidden ? "Show Sidebar" : "Hide Sidebar") {
                    withAnimation { sidebarHidden.toggle() }
                }
                .appShortcut(.sidebar)
                Divider()
                Button("Increase Text Size") {
                    fontScale = AppFontScale.step(fontScale, direction: 1)
                }
                    .keyboardShortcut("+", modifiers: .command)
                Button("Decrease Text Size") {
                    fontScale = AppFontScale.step(fontScale, direction: -1)
                }
                    .keyboardShortcut("-", modifiers: .command)
                Button("Reset Text Size") { fontScale = 1.0 }
                    .keyboardShortcut("0", modifiers: .command)
                Divider()
                Button("Reset Sidebar Order") { store.sidebarOrderResetToken &+= 1 }
                Divider()
                // The panels: one fixed title each (macOS remaps a shortcut by
                // the item's title, so it must not change with the state) and
                // a checkmark while open. Each works wherever the focus is.
                if CalendarFeatures.isEnabled {
                    Toggle("Calendar", isOn: Binding(get: { calendarPanelShown }, set: { open in
                        // Closing asks first when the panel's editor holds changes.
                        if open { calendarPanelShown = true } else {
                            CalendarPanelCloseGuard.shared.close { calendarPanelShown = false }
                        }
                    }))
                    .appShortcut(.calendar)
                }
                // ⌥⌘J opens and closes the Chat panel (DEC-118).
                if ChatFeatures.isEnabled {
                    Toggle("Chat", isOn: Binding(get: { ChatShell.shared.panelShown },
                                                 set: { _ in ChatShell.shared.toggle() }))
                        .appShortcut(.chat)
                }
                if AIFeatures.isEnabled {
                    Toggle("Ask AI", isOn: Binding(get: { store.showAskAI },
                                                   set: { store.showAskAI = $0 }))
                        .appShortcut(.askAI)
                }
                // As the rail's Contacts button: there once an account is.
                if !store.accounts.isEmpty {
                    Toggle("Contacts", isOn: Binding(get: { ContactsPanelShell.shared.panelShown },
                                                     set: { _ in ContactsPanelShell.shared.toggle() }))
                        .appShortcut(.contacts)
                }
                Divider()
            }
            CommandGroup(after: .help) {
                Button("Keyboard Shortcuts") { store.showShortcutsHelp = true }
            }
        }
        Settings {
            SettingsView()
                .environment(store)
                .mailAccentRoot(tintsDefault: false)
        }
    }
}
