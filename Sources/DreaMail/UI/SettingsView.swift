import AppKit
import GRDB
import SwiftUI
import UniformTypeIdentifiers

/// Settings window: a slim sidebar of panes on the left,
/// the selected pane on the right. Opens with Cmd-, or from the app sidebar.
struct SettingsView: View {
    @Environment(MailStore.self) var store

    enum Pane: String, Identifiable {
        case accounts, googleAPI, filters, snippets, signatures, openPGP, general, appearance, shortcuts, ai, updates, diagnostics

        var id: String { rawValue }

        var title: String {
            switch self {
            case .accounts: return "Accounts"
            case .googleAPI: return "Google API"
            case .filters: return "Gmail filters"
            case .snippets: return "Snippets"
            case .signatures: return "Signatures"
            case .openPGP: return "OpenPGP keys"
            case .general: return "General"
            case .appearance: return "Appearance"
            case .shortcuts: return "Keyboard shortcuts"
            case .ai: return "AI"
            case .updates: return "Updates"
            case .diagnostics: return "Diagnostics"
            }
        }

        var icon: String {
            switch self {
            case .accounts: return "person.2"
            case .googleAPI: return "key"
            case .filters: return "line.3.horizontal.decrease"
            case .snippets: return "curlybraces"
            case .signatures: return "signature"
            case .openPGP: return "key.horizontal"
            case .general: return "gearshape"
            case .appearance: return "textformat.size"
            case .shortcuts: return "keyboard"
            case .ai: return "sparkles"
            case .updates: return "arrow.down.circle"
            case .diagnostics: return "stethoscope"
            }
        }
    }

    @AppStorage("settingsPane") private var pane: Pane = .accounts
    @ObservedObject private var updates = UpdateChecker.shared
    @Environment(\.mailAccent) private var accent

    var body: some View {
        HStack(spacing: 0) {
            List(selection: $pane) {
                // What is set for each account apart, then what applies to
                // the whole app.
                Section("Per account") {
                    row(.accounts)
                    row(.filters)
                    row(.signatures)
                    // OpenPGP (step 4B): only in a build that turns it on.
                    if PGPFeatures.isEnabled {
                        row(.openPGP)
                    }
                }
                Section("App") {
                    row(.googleAPI)
                    row(.snippets)
                    row(.general)
                    row(.appearance)
                    row(.shortcuts)
                    // The AI pane also holds the MCP server settings.
                    if AIFeatures.isEnabled {
                        row(.ai)
                    }
                    row(.updates)
                    row(.diagnostics)
                }
            }
            .listStyle(.sidebar)
            .scrollIndicators(.never)
            .frame(width: 190)

            Divider()

            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(width: 800, height: 520)
        // Above the mail windows while DreaMail is active (DEC-122).
        .background(SettingsWindowKeeper())
        // The system builds "<app name> Settings"; the window is just "Settings".
        .navigationTitle("Settings")
        .onAppear {
            // The demo inbox needs no Google client: a pane asked for (compose's
            // "Manage signatures") stays.
            if !OAuthConfig.isConfigured, !store.demoMode { pane = .googleAPI }
        }
    }

    private func row(_ p: Pane) -> some View {
        HStack {
            // Monochrome like the main sidebar, not the accent.
            Label {
                Text(p.title).mailRowTitleStyle()
            } icon: {
                Image(systemName: p.icon).mailIconStyle(selected: pane == p)
            }
            .listItemTint(.monochrome)
            .environment(\.sidebarRowSelected, pane == p)
            if p == .updates, updates.available != nil {
                Spacer()
                Circle().fill(.accentForegroundOrSystem).frame(width: 7, height: 7)
            }
        }
        .accessibilityIdentifier("settings.pane.\(p.rawValue)")
        // The selection band in the custom accent (`AccentSelectionBackground`).
        .listRowBackground(AccentSelectionBackground.sidebar(selected: pane == p, accent: accent))
        .tag(p)
    }

    @ViewBuilder
    private var detail: some View {
        switch pane {
        case .accounts: AccountsSettings()
        case .googleAPI: GoogleAPISettings()
        case .filters: GmailFiltersSettings()
        case .snippets: SnippetsSettings()
        case .signatures: SignatureSettings()
        case .openPGP:
            // A pane remembered from a build with OpenPGP shows Accounts.
            if PGPFeatures.isEnabled { PGPKeySettings() } else { AccountsSettings() }
        case .general: GeneralSettings()
        case .appearance: AppearanceSettings()
        case .shortcuts: ShortcutsSettings(bindings: store.keyBindings)
        case .ai:
            // A pane remembered from a build with AI features shows General.
            if AIFeatures.isEnabled { AISettings() } else { GeneralSettings() }
        case .updates: UpdatesSettings()
        case .diagnostics: DiagnosticsSettings()
        }
    }
}

/// Shared pane layout: big title with a hairline under it.
struct PaneScaffold<Content: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.title2.weight(.semibold))
                if let subtitle {
                    Text(subtitle).font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 12)
            Divider().padding(.horizontal, 20)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct GoogleAPISettings: View {
    @State private var clientID: String = OAuthConfig.clientID
    @State private var clientSecret: String = OAuthConfig.clientSecret
    // Start in edit mode only when nothing is saved yet; otherwise show the
    // saved credentials read-only behind an explicit Edit button.
    @State private var editing = !OAuthConfig.isConfigured

    private var trimmedID: String { clientID.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedSecret: String { clientSecret.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Demo/UI-test processes never touch Keychain, so a pasted secret would
    /// be silently dropped (and the Client ID would leak into the shared
    /// Debug preferences). Don't offer the form there at all.
    private var isFixtureProcess: Bool {
        !OAuthConfig.usesKeychain(environment: ProcessInfo.processInfo.environment)
    }

    var body: some View {
        PaneScaffold(title: "Google API") {
            Form {
                if isFixtureProcess {
                    Section {
                        Text("The fictional demo can't store Google API credentials — nothing here syncs or signs in. Quit and run make run DEMO=0 to configure a real inbox.")
                            .foregroundStyle(.secondary)
                    } header: {
                        Text("Google OAuth (Desktop app client)")
                    }
                } else if editing {
                    Section {
                        TextField("Client ID", text: $clientID)
                        SecureField("Client Secret", text: $clientSecret)
                        HStack {
                            Spacer()
                            if OAuthConfig.isConfigured {
                                Button("Cancel") {
                                    clientID = OAuthConfig.clientID
                                    clientSecret = OAuthConfig.clientSecret
                                    editing = false
                                }
                            }
                            Button("Save") {
                                OAuthConfig.clientID = trimmedID
                                OAuthConfig.clientSecret = trimmedSecret
                                clientID = trimmedID
                                clientSecret = trimmedSecret
                                editing = false
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(trimmedID.isEmpty)
                        }
                    } header: {
                        Text("Google OAuth (Desktop app client)")
                    } footer: {
                        Text("Create a free OAuth client in Google Cloud Console → APIs & Services → Credentials → Create Credentials → OAuth client ID → Desktop app. The secret is stored in your Keychain.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Section {
                        LabeledContent("Client ID") {
                            Text(clientID)
                                .textSelection(.enabled)
                                .lineLimit(1).truncationMode(.middle)
                                .foregroundStyle(.secondary)
                        }
                        LabeledContent("Client Secret") {
                            Text(clientSecret.isEmpty ? "Not set" : "••••••••••••")
                                .foregroundStyle(.secondary)
                        }
                        HStack {
                            Label("Configured", systemImage: "checkmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(.green)
                            Spacer()
                            Button("Edit") { editing = true }
                        }
                    } header: {
                        Text("Google OAuth (Desktop app client)")
                    } footer: {
                        Text("These credentials are saved — the Client ID in app preferences, the secret in your Keychain. Click Edit to change them.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)
        }
        // First-run safety net: nothing is configured yet and the user
        // navigates away mid-paste — keep what they typed instead of
        // silently dropping it (the pane's @State dies with the pane).
        .onDisappear {
            if !isFixtureProcess, editing, !OAuthConfig.isConfigured, !trimmedID.isEmpty {
                OAuthConfig.clientID = trimmedID
                OAuthConfig.clientSecret = trimmedSecret
            }
        }
    }
}

struct UpdatesSettings: View {
    @ObservedObject private var updates = UpdateChecker.shared

    var body: some View {
        if let channel = updates.channel {
            enabledBody(channel)
        } else {
            disabledBody
        }
    }

    /// Updates off — no channel (the tracked default) or an ad-hoc signed
    /// copy: say which, and offer nothing that would check, download, or
    /// install.
    private var disabledBody: some View {
        PaneScaffold(title: "Updates", subtitle: "Automatic updates are disabled") {
            Form {
                Section {
                    LabeledContent("Current version", value: updates.currentVersion)
                    Text(updates.disabledStatus ?? UpdateChecker.noChannelStatus)
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .accessibilityIdentifier("updatesDisabledNotice")
                } footer: {
                    Text(disabledFooter)
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
        }
    }

    private var disabledFooter: String {
        switch updates.availability {
        case .unsignedInstall:
            return "A release channel is configured, but an ad-hoc signed app has no Team ID to match an update's publisher against, so DreaMail never contacts the releases server and never replaces itself. Sign the build with your team (Config/Local.xcconfig) to use the channel."
        case .noChannel, .enabled:
            return "This build has no release channel, so DreaMail never contacts a releases server and never replaces itself. A channel is set at build time with DREAMAIL_UPDATE_CHANNEL (owner/repo) in Config/Local.xcconfig, and is used only by a build signed with a Team ID."
        }
    }

    private func enabledBody(_ channel: UpdateChannel) -> some View {
        PaneScaffold(title: "Updates",
                     subtitle: "Releases are published on GitHub (\(channel.slug))") {
            Form {
                Section {
                    LabeledContent("Current version", value: updates.currentVersion)
                    if let release = updates.available {
                        LabeledContent("Latest version", value: release.version)
                        if !release.notes.isEmpty {
                            Text(release.notes)
                                .font(.system(size: 12)).foregroundStyle(.secondary)
                                .lineLimit(8)
                        }
                        HStack {
                            Button {
                                updates.openUpdate()
                            } label: {
                                if updates.installing {
                                    HStack(spacing: 6) {
                                        ProgressView().controlSize(.small)
                                        Text("Updating…")
                                    }
                                } else {
                                    Text("Install and Relaunch")
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(updates.activity != .idle)
                            Button("View on GitHub") { updates.openReleasePage() }
                        }
                    }
                    if let status = updates.status {
                        Text(status).font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                } footer: {
                    Text("Installing downloads the release zip, checks SHA-256 (when published), code signature, Team ID, and notarization for Developer ID builds, then replaces DreaMail where it's installed and restarts it. The first update asks once for permission to that folder, since the app is sandboxed. Failed checks open the GitHub release page; a failed install reveals the verified app in Finder to drag in by hand. Quiet daily checks also surface an update button in the sidebar.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section {
                    HStack {
                        Button {
                            Task { await updates.check() }
                        } label: {
                            if updates.checking {
                                HStack(spacing: 6) {
                                    ProgressView().controlSize(.small)
                                    Text("Checking…")
                                }
                            } else {
                                Text("Check for Updates")
                            }
                        }
                        // A check during an install would overwrite its
                        // progress status; `check` refuses anyway.
                        .disabled(updates.checking || updates.installing)
                        Spacer()
                        if let last = updates.lastChecked {
                            Text("Checked \(last, format: .relative(presentation: .named))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .formStyle(.grouped)
        }
    }
}

/// Settings → Diagnostics (#403): the redacted report, shown whole before
/// it leaves the Mac. Nothing is sent by the app: Copy, Save… or Send…
/// (a new message the user addresses and sends) are the only exits.
struct DiagnosticsSettings: View {
    @Environment(MailStore.self) private var store
    @State private var report = ""
    @State private var status: String?

    var body: some View {
        PaneScaffold(title: "Diagnostics",
                     subtitle: "No addresses, names, subjects or keys. Nothing leaves this Mac unless you copy, save or send it.") {
            VStack(alignment: .leading, spacing: 10) {
                ScrollView {
                    Text(report.isEmpty ? "Building the report…" : report)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .accessibilityIdentifier("diagnostics.report")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .background(Color(nsColor: .textBackgroundColor))
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color(nsColor: .separatorColor)))
                HStack {
                    Button("Refresh") { Task { await refresh() } }
                    Spacer()
                    if let status {
                        Text(status).font(.caption).foregroundStyle(.secondary)
                    }
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(report, forType: .string)
                        status = "Copied"
                    }
                    .accessibilityIdentifier("diagnostics.copy")
                    Button("Save…", action: save)
                        .accessibilityIdentifier("diagnostics.save")
                    Button("Send…", action: send)
                        .accessibilityIdentifier("diagnostics.send")
                        .disabled(store.accounts.isEmpty)
                }
                .disabled(report.isEmpty)
            }
            .padding(20)
        }
        .task { await refresh() }
    }

    private func refresh() async {
        report = await store.diagnosticsReport(chat: ChatFeatures.isEnabled)
        status = nil
    }

    private func save() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "DreaMail diagnostics.txt"
        panel.allowedContentTypes = [.plainText]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            try Data(report.utf8).write(to: url, options: .atomic)
            status = "Saved"
        } catch {
            status = "That file couldn’t be saved. Choose another place or name."
        }
    }

    /// A new message with the report as its body and no recipient: the
    /// user types the address and decides whether to send it.
    private func send() {
        store.openCompose(.init(replyTo: nil, prefillSubject: "DreaMail diagnostics report",
                                prefillBody: report))
        // The mail window holds the compose card; Settings would cover it.
        NSApp.keyWindow?.performClose(nil)
    }
}

struct AccountsSettings: View {
    @Environment(MailStore.self) var store
    @State private var accountToRemove: Account?
    @AppStorage("settingsPane") private var pane: SettingsView.Pane = .accounts

    private var confirmingAccountRemoval: Binding<Bool> {
        Binding(
            get: { accountToRemove != nil },
            set: { if !$0 { accountToRemove = nil } }
        )
    }

    var body: some View {
        PaneScaffold(title: "Accounts") {
            ScrollViewReader { proxy in
            Form {
                ForEach(store.accounts) { account in
                    Section {
                        HStack {
                            AccountAvatarView(
                                name: AccountLabelColor.title(account),
                                key: account.id, size: 35,
                                photo: store.accountPhotos[account.id],
                                ring: .init(storedHex: account.labelColor, surface: .groupedForm))
                                .contextMenu {
                                    if !store.demoMode {
                                        Button("Refresh Profile Photo") {
                                            store.refreshAccountPhoto(accountId: account.id, force: true)
                                        }
                                    }
                                }
                            VStack(alignment: .leading) {
                                HStack {
                                    // The title explains the avatar's initial.
                                    if AccountLabelColor.title(account) != account.id {
                                        Text(AccountLabelColor.title(account))
                                            .fontWeight(.semibold)
                                    }
                                    Text(account.id)
                                    if store.accountsNeedingReauth.contains(account.id) {
                                        Image(systemName: "exclamationmark.triangle.fill")
                                            .foregroundStyle(.orange)
                                            .help("Google no longer accepts this account's saved sign-in (expired or revoked). Reauthorize to resume syncing.")
                                    }
                                }
                                TimelineView(.periodic(from: .now, by: SyncHealth.refreshInterval)) { context in
                                    if let text = SyncHealth.settingsText(
                                        lastSuccess: store.lastSyncByAccount[account.id],
                                        failed: store.syncHealth.failed(
                                            account: account.id,
                                            needsReauth: store.accountsNeedingReauth.contains(account.id)),
                                        undownloaded: store.syncHealth.undownloaded[account.id] ?? 0,
                                        now: context.date) {
                                        Text(text)
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            Spacer()
                            if store.accountsNeedingReauth.contains(account.id) {
                                Button("Reauthorize…") { store.addAccount(reauthorizing: account.id) }
                                    .disabled(store.connectingAccount)
                            }
                            if store.demoMode, account.id == DemoSeed.account {
                                Button("Exit Demo") { store.exitDemoMode() }
                            } else {
                                Button("Remove Account", role: .destructive) {
                                    accountToRemove = account
                                }
                                .disabled(store.connectingAccount)
                            }
                        }
                        AccountIdentitySettings(account: account)
                        SyncWindowPicker(accountId: account.id)
                        mailNotificationsPicker(account)
                        notificationToggle(account)
                        MailNotificationStatusRow(accountId: account.id)
                        categoryRowsToggle(account)
                        LabeledContent("Gmail filters") {
                            Button("Show Filters…") {
                                store.settingsFiltersAccount = account.id
                                pane = .filters
                            }
                            .accessibilityIdentifier("settings.account.filters.\(account.id)")
                            .accessibilityLabel("Show Gmail filters of \(account.id)")
                        }
                        ShowSignaturesButton(accountId: account.id)
                        if store.calendarUIEnabled {
                            CalendarAccountSettings(accountId: account.id)
                        }
                        if store.chatUIEnabled, ChatFeatures.isOffered(accountId: account.id) {
                            ChatAccountSettings(accountId: account.id)
                        }
                        if !store.demoMode {
                            ContactsAccountSettings(accountId: account.id)
                        }
                    } footer: {
                        Text("Settings in this box apply to \(account.id) only.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .id(account.id)
                }
                Section {
                    if store.connectingAccount {
                        // The browser sign-in can wait up to five minutes;
                        // Cancel gives up without storing anything.
                        HStack {
                            ProgressView().controlSize(.small)
                            Text("Connecting…").foregroundStyle(.secondary)
                            Spacer()
                            Button("Cancel") { store.cancelAccountSignIn() }
                                .accessibilityIdentifier("settings.accounts.cancelConnecting")
                        }
                    } else {
                        Button(store.demoMode ? "Connect Google and exit demo…"
                                              : "Add Google Account…") {
                            store.addAccount()
                        }
                    }
                } footer: {
                    Text(store.demoMode
                         ? "After Google sign-in succeeds, DreaMail removes the fictional inbox and starts syncing your account."
                         : "Keep mail from controls what is stored on this Mac per account — Gmail itself is never changed. Narrowing it (or choosing Nothing) removes the older local copies; widening downloads older mail in the background. Starred mail is always kept and downloaded regardless of age.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .onAppear { scrollToFocusedAccount(proxy) }
            .onChange(of: store.settingsAccountFocus) { scrollToFocusedAccount(proxy) }
            }
            .confirmationDialog(
                "Remove account?",
                isPresented: confirmingAccountRemoval,
                presenting: accountToRemove
            ) { account in
                Button("Remove \(account.id)", role: .destructive) {
                    store.removeAccount(account.id)
                    accountToRemove = nil
                }
                Button("Cancel", role: .cancel) { accountToRemove = nil }
            } message: { _ in
                Text(AccountLifecycle.removalConfirmationMessage(
                    aiFeaturesEnabled: AIFeatures.isEnabled))
            }
        }
    }

    /// "Account Settings…" in the rail: bring that account's box into view.
    private func scrollToFocusedAccount(_ proxy: ScrollViewProxy) {
        guard let id = store.settingsAccountFocus else { return }
        store.settingsAccountFocus = nil
        DispatchQueue.main.async { proxy.scrollTo(id, anchor: .top) }
    }

    /// On by default. Off closes the Promotions and Social views for this
    /// account; its mail stays where it is (`CategoryRows`).
    private func categoryRowsToggle(_ account: Account) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Toggle("Show Promotions and Social", isOn: Binding(
                get: { store.showsPromotionsAndSocial(account.id) },
                set: { store.setShowsPromotionsAndSocial(account.id, $0) }))
                .accessibilityIdentifier("settings.account.categoryRows.\(account.id)")
                .accessibilityLabel("Show Promotions and Social for \(account.id)")
            Text("Off: this account has no Promotions and Social views. Its mail stays in the Inbox, All Mail and search.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    /// Gmail's Desktop notifications, per account (DEC-122).
    private func mailNotificationsPicker(_ account: Account) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Picker("Mail notifications", selection: Binding(
                get: { MailNotificationMode(stored: account.mailNotifications) },
                set: { store.setMailNotifications(account.id, $0) })) {
                ForEach(MailNotificationMode.allCases) { Text($0.title).tag($0) }
            }
            .accessibilityIdentifier("settings.account.mailNotifications.\(account.id)")
            .accessibilityLabel("Mail notifications for \(account.id)")
            Text("New mail in the Inbox, or only mail Gmail marks important. Off: no notifications for this account's mail, and those already in Notification Center are removed; unread counts and the Dock badge stay.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    /// Off by default (generic notifications); each account has its own.
    private func notificationToggle(_ account: Account) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Toggle("Show sender and subject in notifications", isOn: Binding(
                get: { account.notificationDetails },
                set: { store.setNotificationDetails(account.id, $0) }))
                .accessibilityIdentifier("settings.account.notificationDetails.\(account.id)")
                .accessibilityLabel("Show sender and subject in notifications for \(account.id)")
            Text("Off: notifications about this account only say “New mail”, so none of its mail details are kept in Notification Center. Turning it off also removes this account's notifications already there.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Gmail filters (plain-language sentences; editor in GmailFilterEditorSheet)

struct GmailFiltersSettings: View {
    @Environment(MailStore.self) var store
    @State private var editing: GmailFilterEditTarget?
    @State private var deleting: GmailFilterEditTarget?
    @State private var deleteError: String?

    /// Filters are per account: the pane shows one account's at a time
    /// (`FiltersPaneAccount`).
    private var shownAccount: String? {
        FiltersPaneAccount.shown(chosen: store.settingsFiltersAccount,
                                 active: store.activeAccountId,
                                 accounts: store.accounts.map(\.id))
    }

    private var anyLoading: Bool {
        shownAccount.map { store.filtersLoading.contains($0) } ?? false
    }

    var body: some View {
        PaneScaffold(title: "Gmail filters",
                     subtitle: "Each account has its own filters. Gmail applies them to the account's incoming mail; changes here are saved to Gmail.") {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if store.accounts.isEmpty {
                        Text("Add a Google account to see its filters.")
                            .foregroundStyle(.secondary)
                            .padding(20)
                    }
                    if store.accounts.count > 1, let shown = shownAccount {
                        Picker("Account", selection: Binding(
                            get: { shown },
                            set: { store.settingsFiltersAccount = $0 })) {
                            ForEach(store.accounts) { account in
                                Text(account.id).tag(account.id)
                            }
                        }
                        .fixedSize()
                        .padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 4)
                        .accessibilityIdentifier("settings.filters.account")
                    }
                    if let accountId = shownAccount {
                        accountSection(accountId)
                        Button("New filter…") {
                            deleteError = nil
                            editing = GmailFilterEditTarget(accountId: accountId, original: nil)
                        }
                        .font(.system(size: 12))
                        .disabled(store.demoMode || store.filtersByAccount[accountId] == nil)
                        .padding(.horizontal, 20).padding(.vertical, 8)
                        .accessibilityIdentifier("newGmailFilter")
                    }
                    if let deleteError {
                        Label(deleteError, systemImage: "exclamationmark.triangle")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                            .padding(.horizontal, 20).padding(.vertical, 6)
                    }
                    HStack {
                        if anyLoading { ProgressView().controlSize(.small) }
                        Spacer()
                        Button("Edit filters in Gmail…") {
                            // The shown account's authuser: Gmail's
                            // #settings/filters is per signed-in session.
                            let email = shownAccount ?? ""
                            if let url = GmailWebLinks.filtersSettingsURL(accountEmail: email) {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .font(.system(size: 12))
                        .disabled(store.demoMode)
                        .help(store.demoMode ? "Gmail is unavailable in the fictional inbox"
                                             : "Open Gmail filter settings")
                    }
                    .padding(20)
                }
            }
        }
        .task(id: shownAccount) { await load() }
        .sheet(item: $editing) { target in
            GmailFilterEditorSheet(target: target)
        }
        .confirmationDialog("Delete this filter?",
                            isPresented: Binding(get: { deleting != nil },
                                                 set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { target in
            Button("Delete", role: .destructive) {
                Task { await delete(target) }
            }
            Button("Cancel", role: .cancel) { deleting = nil }
        } message: { _ in
            Text("Gmail stops applying it to new mail. Mail it already sorted stays as it is.")
        }
    }

    private func delete(_ target: GmailFilterEditTarget) async {
        guard let filter = target.original else { return }
        deleting = nil
        deleteError = nil
        do {
            try await store.deleteFilter(filter, account: target.accountId)
        } catch {
            deleteError = "\(target.accountId): \(error.localizedDescription)"
        }
    }

    @ViewBuilder
    private func filterRow(_ filter: GFilter, accountId: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            GmailFilterSentenceRow(filter: filter, accountId: accountId)
            Button {
                deleteError = nil
                editing = GmailFilterEditTarget(accountId: accountId, original: filter)
            } label: { Image(systemName: "pencil") }
            .buttonStyle(.borderless)
            .disabled(store.demoMode || filter.action?.forward != nil)
            .help(filter.action?.forward != nil ? "Filters that forward mail are edited in Gmail"
                                                : "Edit filter")
            Button {
                deleting = GmailFilterEditTarget(accountId: accountId, original: filter)
            } label: { Image(systemName: "trash") }
            .buttonStyle(.borderless)
            .disabled(store.demoMode)
            .help("Delete filter")
        }
    }

    @ViewBuilder
    private func accountSection(_ accountId: String) -> some View {
        if let error = store.filtersLoadError[accountId],
           store.filtersByAccount[accountId] == nil {
            Label(error, systemImage: "exclamationmark.triangle")
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .padding(.horizontal, 20).padding(.vertical, 10)
        } else if let filters = store.filtersByAccount[accountId] {
            if filters.isEmpty {
                Text("No filters set up in Gmail for this account.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .padding(.horizontal, 20).padding(.vertical, 10)
            }
            ForEach(filters) { filter in
                filterRow(filter, accountId: accountId)
                    .padding(.horizontal, 20).padding(.vertical, 12)
                Divider().padding(.leading, 20)
            }
        } else if store.filtersLoading.contains(accountId) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Loading filters…")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20).padding(.vertical, 10)
        } else {
            EmptyView()
        }
    }

    private func load() async {
        deleteError = nil
        // Shared cache with the per-message matching-filters disclosure.
        // Force refresh when opening the pane or choosing another account,
        // so edits made in Gmail show up.
        guard let id = shownAccount else { return }
        await store.ensureFiltersLoaded(for: id, force: true)
    }
}

// MARK: - Snippets (table with search + editor sheet)

/// Runs a Snippets → Import file pick and returns the status line to show.
enum SnippetFileImport {
    @MainActor
    static func apply(_ result: Result<URL, Error>, store: MailStore) -> String? {
        switch result {
        case .success(let url):
            do {
                let counts = try store.importSnippets(from: url)
                var msg = counts.skipped == 0
                    ? "Imported \(counts.added)"
                    : "Imported \(counts.added), skipped \(counts.skipped)"
                if counts.unknownAccountIds > 0 {
                    msg += "; \(counts.unknownAccountIds) unknown account id"
                        + (counts.unknownAccountIds == 1 ? "" : "s")
                        + " (snippet hidden until fixed)"
                }
                if counts.added == 0, counts.skipped == 0 {
                    msg = "No snippets found in that file"
                }
                return msg
            } catch {
                return "Import failed: \(error.localizedDescription)"
            }
        case .failure:
            return nil
        }
    }
}

struct SnippetsSettings: View {
    @Environment(MailStore.self) var store
    @State private var search = ""
    @State private var editing: Snippet?
    @State private var showImporter = false
    @State private var importResult: String?
    @State private var listContentHeight: CGFloat = 0
    @State private var listViewportHeight: CGFloat = 0

    private var filtered: [Snippet] {
        store.allSnippets.filter { $0.matches(search) }
    }

    /// True when the snippet list is taller than its viewport (overflow).
    private var listOverflows: Bool {
        listContentHeight > listViewportHeight + 8 && listViewportHeight > 0
    }

    var body: some View {
        PaneScaffold(title: "Snippets",
                     subtitle: "Reusable text you can drop into any email by typing / in compose. Import JSON or CSV with name and body fields.") {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    SearchField(prompt: "Search snippets…", text: $search)
                        .frame(maxWidth: 280)

                    Spacer()

                    if let importResult {
                        Text(importResult)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Button("Import…") { showImporter = true }
                        .help("Import a JSON array or CSV with name and body columns")
                    Button("Create new") {
                        editing = Snippet(id: nil, name: "", body: "")
                    }
                }
                .padding(.horizontal, 20).padding(.vertical, 12)

                HStack(spacing: 0) {
                    Text("Shortcut")
                        .frame(width: 170, alignment: .leading)
                    Text("Preview")
                    Spacer()
                    Text("Accounts")
                        .frame(width: 110, alignment: .trailing)
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 20).padding(.bottom, 6)
                Divider().padding(.horizontal, 20)

                // Constrain the list to the remaining pane height so it
                // actually scrolls (unbounded ScrollViews in a top-aligned
                // VStack get clipped with no scroll). Always-visible
                // indicators + a bottom fade make overflow obvious.
                ZStack(alignment: .bottom) {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(filtered, id: \.listId) { snippet in
                                SnippetTableRow(snippet: snippet,
                                                knownAccountIds: store.accounts.map(\.id),
                                                edit: { editing = snippet },
                                                delete: { store.deleteSnippet(snippet) })
                                Divider().padding(.leading, 20)
                            }
                            if filtered.isEmpty {
                                Text(search.isEmpty
                                     ? "No snippets yet — create one to reuse text in compose."
                                     : "No snippets match “\(search)”.")
                                    .font(.system(size: 12)).foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(20)
                            }
                        }
                        .background(
                            GeometryReader { geo in
                                Color.clear.preference(
                                    key: SnippetScrollHeightKey.self,
                                    value: geo.size.height)
                            }
                        )
                    }
                    .scrollIndicators(.visible)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .background(
                        GeometryReader { geo in
                            Color.clear.preference(
                                key: SnippetViewportHeightKey.self,
                                value: geo.size.height)
                        }
                    )

                    if listOverflows {
                        VStack(spacing: 0) {
                            LinearGradient(
                                colors: [.clear, Color(nsColor: .windowBackgroundColor).opacity(0.92)],
                                startPoint: .top, endPoint: .bottom)
                                .frame(height: 28)
                            HStack(spacing: 4) {
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 9, weight: .semibold))
                                Text("Scroll for more")
                                    .font(.system(size: 10, weight: .medium))
                            }
                            .foregroundStyle(.secondary)
                            .padding(.bottom, 6)
                            .frame(maxWidth: .infinity)
                            .background(Color(nsColor: .windowBackgroundColor).opacity(0.92))
                        }
                        .allowsHitTesting(false)
                        .transition(.opacity)
                    }
                }
                .onPreferenceChange(SnippetScrollHeightKey.self) { listContentHeight = $0 }
                .onPreferenceChange(SnippetViewportHeightKey.self) { listViewportHeight = $0 }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .sheet(item: $editing) { snippet in
            SnippetEditor(snippet: snippet)
        }
        .fileImporter(isPresented: $showImporter,
                      allowedContentTypes: [.json, .commaSeparatedText, .tabSeparatedText, .plainText]) { result in
            if let msg = SnippetFileImport.apply(result, store: store) {
                importResult = msg
            }
        }
    }
}

private struct SnippetScrollHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct SnippetViewportHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct SnippetTableRow: View {
    let snippet: Snippet
    let knownAccountIds: [String]
    let edit: () -> Void
    let delete: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            // Click the row to edit — not a toggle or menu.
            Button(action: edit) {
                HStack(spacing: 0) {
                    HStack(spacing: 6) {
                        Text("/\(snippet.name)")
                            .font(.system(size: 13, weight: .medium))
                            .lineLimit(1)
                        if snippet.movesToBcc { MovesToBccBadge() }
                    }
                    .frame(width: 170, alignment: .leading)
                    Text(snippet.previewLine)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text(scopeLabel)
                        .font(.system(size: 11))
                        .foregroundStyle(hasRemovedAccounts ? Color.orange : .secondary)
                        .lineLimit(1)
                        .frame(width: 110, alignment: .trailing)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Edit “\(snippet.name)”")

            if hovering {
                Button(action: delete) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Delete “\(snippet.name)”")
                .accessibilityLabel("Delete \(snippet.name)")
            } else {
                // Keep row width stable when the × appears on hover.
                Color.clear.frame(width: 22, height: 22)
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 10)
        .background(hovering ? Color.primary.opacity(0.04) : .clear)
        .onHover { hovering = $0 }
    }

    private var partitioned: (live: [String], removed: [String]) {
        snippet.accountIds(among: knownAccountIds)
    }

    private var hasRemovedAccounts: Bool { !partitioned.removed.isEmpty }

    private var scopeLabel: String {
        let ids = snippet.accountIds
        if ids.isEmpty { return "All accounts" }
        let live = partitioned.live
        let removed = partitioned.removed
        if live.isEmpty {
            return removed.count == 1 ? "Removed account" : "\(removed.count) removed"
        }
        if removed.isEmpty {
            if live.count == 1 { return live[0] }
            return "\(live.count) accounts"
        }
        // Mix of live + signed-out accounts.
        if live.count == 1 {
            return "\(live[0]) +\(removed.count)"
        }
        return "\(live.count) accts +\(removed.count)"
    }
}

private struct SnippetEditor: View {
    @Environment(MailStore.self) var store
    @Environment(\.dismiss) private var dismiss
    let snippet: Snippet
    @State private var name: String
    @State private var body_: String
    @State private var movesToBcc: Bool
    /// Empty = available on every account (default). Includes any still-
    /// selected removed-account emails until the user clears them.
    @State private var selectedAccountIds: Set<String>
    @State private var limitToAccounts = false

    init(snippet: Snippet) {
        self.snippet = snippet
        _name = State(initialValue: snippet.name)
        _body_ = State(initialValue: snippet.body)
        _movesToBcc = State(initialValue: snippet.movesToBcc)
        let ids = Set(snippet.accountIds)
        _selectedAccountIds = State(initialValue: ids)
        _limitToAccounts = State(initialValue: !ids.isEmpty)
    }

    /// Scope emails not among currently signed-in accounts.
    private var orphanAccountIds: [String] {
        let known = Set(store.accounts.map { $0.id.lowercased() })
        return selectedAccountIds
            .filter { !known.contains($0.lowercased()) }
            .sorted()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(snippet.id == nil ? "New snippet" : "Edit snippet")
                .font(.headline)
            TextField("Shortcut name (typed after /)", text: $name)
            TemplateTextEditor(text: $body_)
                .frame(minHeight: 140)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
            Text("Type { for variables: {first_name} {name} {email} {date} {my_first_name} {my_name} — and on move-to-Bcc snippets, {bcc_first_name} for the introducer. Anything else in braces stays as a fill-in prompt.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 2) {
                Toggle("Move recipients to Bcc when inserted", isOn: $movesToBcc)
                    .font(.system(size: 12.5))
                Text("Intro etiquette: To (the introducer) moves to Bcc, Cc moves up to To.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            // Account scope — same “per mailbox” grouping idea as Gmail filters.
            VStack(alignment: .leading, spacing: 6) {
                Toggle("Limit to specific accounts", isOn: $limitToAccounts)
                    .font(.system(size: 12.5))
                    .onChange(of: limitToAccounts) {
                        if !limitToAccounts {
                            selectedAccountIds = []
                        } else if selectedAccountIds.isEmpty,
                                  let first = store.accounts.first {
                            selectedAccountIds = [first.id]
                        }
                    }
                Text(limitToAccounts
                     ? "Only show this snippet when composing from the accounts below."
                     : "Available when composing from any account.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)

                if limitToAccounts {
                    if store.accounts.isEmpty && orphanAccountIds.isEmpty {
                        Text("Add a Google account first — until then this stays available everywhere.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    } else {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(store.accounts) { account in
                                Toggle(isOn: Binding(
                                    get: { selectedAccountIds.contains(where: {
                                        $0.caseInsensitiveCompare(account.id) == .orderedSame
                                    }) },
                                    set: { on in
                                        // Drop any case-variant of this id, then re-add canonical.
                                        selectedAccountIds = Set(selectedAccountIds.filter {
                                            $0.caseInsensitiveCompare(account.id) != .orderedSame
                                        })
                                        if on { selectedAccountIds.insert(account.id) }
                                    }
                                )) {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(account.id)
                                            .font(.system(size: 12.5))
                                        if AccountLabelColor.title(account) != account.id {
                                            Text(AccountLabelColor.title(account))
                                                .font(.system(size: 11))
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                .toggleStyle(.checkbox)
                                .padding(.vertical, 4)
                            }

                            // Signed-out / typo’d scope entries — removable so
                            // the snippet can become visible again.
                            ForEach(orphanAccountIds, id: \.self) { orphan in
                                HStack(spacing: 8) {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(orphan)
                                            .font(.system(size: 12.5))
                                            .strikethrough()
                                        Text("Removed account — not signed in")
                                            .font(.system(size: 11))
                                            .foregroundStyle(.orange)
                                    }
                                    Spacer(minLength: 8)
                                    Button("Remove") {
                                        selectedAccountIds.remove(orphan)
                                        if selectedAccountIds.isEmpty,
                                           store.accounts.isEmpty {
                                            limitToAccounts = false
                                        }
                                    }
                                    .font(.system(size: 11))
                                }
                                .padding(.vertical, 4)
                            }
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.04),
                                    in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    // ⌘↩ — plain Return inserts a newline in the body editor
                    // (NSTextView), same contract as compose Send.
                    .appShortcut(.commandReturn)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSave)
                    .help("Save", shortcut: .commandReturn)
            }
        }
        .padding(16)
        .frame(width: 480)
    }

    private var canSave: Bool {
        let named = !name.trimmingCharacters(in: .whitespaces).isEmpty
            && !body_.trimmingCharacters(in: .whitespaces).isEmpty
        // Allow saving a scoped snippet that only has removed-account ids so
        // the user can open the editor and clear them; block truly empty scope
        // when live accounts exist and limit is on.
        if limitToAccounts && selectedAccountIds.isEmpty && !store.accounts.isEmpty {
            return false
        }
        return named
    }

    private func save() {
        guard canSave else { return }
        // Persist currently selected ids. Orphans the user didn't Remove stay
        // on purpose (nothing dropped silently). Empty selection with limit
        // off → unscoped (all accounts).
        let ids = limitToAccounts ? Array(selectedAccountIds).sorted() : []
        if snippet.id == nil {
            store.saveSnippet(name: name, body: body_, movesToBcc: movesToBcc,
                              accountIds: ids)
        } else {
            var updated = snippet
            updated.name = name
            updated.body = body_
            updated.movesToBcc = movesToBcc
            updated.accountIds = ids
            store.updateSnippet(updated)
        }
        dismiss()
    }
}

/// System integration (default email reader, etc.) — not look-and-feel.
struct GeneralSettings: View {
    /// Lazy: don't hit LaunchServices on every view construction.
    @State private var isDefaultMailApp = false
    @State private var settingDefaultMail = false
    @State private var defaultMailError: String?
    @AppStorage(MailStore.sendAndArchiveKey) private var showSendAndArchive = false

    /// Debug builds use a separate bundle id + sandbox; claiming mailto: only
    /// affects this build (not the installed Release app in /Applications).
    private var isDebugBundle: Bool {
        UITestIdentity.isDevelopmentBundle(Bundle.main.bundleIdentifier)
    }

    private var defaultMailFooter: String {
        var parts = [
            "When set, clicking a mailto: link in a browser or another app opens compose here (To, Cc, Bcc, subject, and body when the link includes them).",
            "Opening .eml files is not supported yet.",
            "There is no in-app “unset”; change it in Apple Mail → Settings → General → Default email reader."
        ]
        if isDebugBundle {
            parts.append(
                "This is the Debug build — it claims mailto for itself only, from its build folder; a clean/rebuild can leave links pointing at a stale path. Use the installed Release app for a durable default.")
        }
        return parts.joined(separator: " ")
    }

    var body: some View {
        PaneScaffold(title: "General") {
            Form {
                Section {
                    if isDefaultMailApp {
                        Label("\(DefaultMailClient.appDisplayName) is your default email app",
                              systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.secondary)
                    } else {
                        HStack {
                            Button {
                                settingDefaultMail = true
                                defaultMailError = nil
                                DefaultMailClient.makeDefault { error in
                                    Task { @MainActor in
                                        settingDefaultMail = false
                                        if let error {
                                            defaultMailError = error.localizedDescription
                                        }
                                        isDefaultMailApp = DefaultMailClient.isDefault
                                    }
                                }
                            } label: {
                                if settingDefaultMail {
                                    HStack(spacing: 6) {
                                        ProgressView().controlSize(.small)
                                        Text("Setting…")
                                    }
                                } else {
                                    Text("Make \(DefaultMailClient.appDisplayName) your default email app")
                                }
                            }
                            .disabled(settingDefaultMail)
                            Spacer()
                        }
                        if let defaultMailError {
                            Text(defaultMailError)
                                .font(.system(size: 11))
                                .foregroundStyle(.red)
                        }
                    }
                } header: {
                    Text("Default email app")
                } footer: {
                    Text(defaultMailFooter)
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section {
                    Text("Whether notifications show sender and subject is set for each account, in Accounts.")
                        .foregroundStyle(.secondary)
                } header: {
                    Text("Notifications")
                }
                Section {
                    // Gmail's Settings → General → "Send and Archive".
                    Picker("Send and Archive", selection: $showSendAndArchive) {
                        Text("Show “Send & Archive” button in reply").tag(true)
                        Text("Hide “Send & Archive” button in reply").tag(false)
                    }
                    .pickerStyle(.radioGroup)
                    .accessibilityIdentifier("settings.sendAndArchive")
                } footer: {
                    Text("Send & Archive sends your reply and archives the conversation, then moves on as archiving does.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
        }
        .onAppear { isDefaultMailApp = DefaultMailClient.isDefault }
        // Re-check after changing the default in Apple Mail (or another app).
        .onReceive(NotificationCenter.default.publisher(
            for: NSApplication.didBecomeActiveNotification)) { _ in
            isDefaultMailApp = DefaultMailClient.isDefault
        }
    }
}

struct AppearanceSettings: View {
    @Environment(MailStore.self) var store
    @AppStorage("fontScale") private var fontScale = 1.0
    @AppStorage(ListDensity.storageKey) private var listDensityRaw = ListDensity.comfortable.rawValue
    @AppStorage(ImportanceMarkers.markersKey) private var showImportanceMarkers = ImportanceMarkers.markersDefault
    @AppStorage(ImportanceMarkers.indicatorsKey) private var showPersonalIndicators = ImportanceMarkers.indicatorsDefault
    @AppStorage(SidebarDensity.storageKey) private var sidebarDensityRaw =
        SidebarDensity.comfortable.rawValue
    @AppStorage("badgeScope") private var badgeScopeRaw = MailStore.BadgeScope.all.rawValue
    @AppStorage("priorityMode") private var priorityModeRaw = PrioritySplit.Mode.starred.rawValue
    @AppStorage("vipAlwaysPins") private var vipAlwaysPins = true
    /// Days of recency for Priority hoist; 0 = all starred. Default 7.
    @AppStorage("priorityWindowDays") private var priorityWindowDays = 7
    /// Cap on Priority section size; 0 = no limit. Default 10.
    @AppStorage("priorityMaxCount") private var priorityMaxCount = 10
    @AppStorage(MarkReadDelay.storageKey) private var markReadDelayRaw =
        MarkReadDelay.defaultDelay.rawValue
    @AppStorage(ThreadOpenStyle.storageKey) private var threadOpenStyleRaw =
        ThreadOpenStyle.defaultStyle.rawValue
    /// Unset follows `RemoteImagePolicy.defaultPolicy`.
    @AppStorage(RemoteImagePolicy.defaultsKey) private var remoteImagePolicyRaw =
        RemoteImagePolicy.defaultPolicy.rawValue
    @AppStorage(SenderLogoSettings.defaultsKey) private var showSenderLogos = SenderLogoSettings.defaultValue
    @AppStorage(ChatLinkPreviews.enabledKey) private var chatLinkPreviews = true
    @AppStorage(AppTheme.storageKey) private var appThemeRaw = AppTheme.system.rawValue
    /// Comma-separated raw values of compose footer / format buttons the user hid.
    @AppStorage(ComposeToolbarVisibility.storageKey) private var composeToolbarHidden = ""
    @AppStorage(ComposeToolbarVisibility.orderKey) private var composeToolbarOrder = ""
    @State private var draggingToolbarItem: String?
    @AppStorage(ComposeSpellCheck.spellingKey) private var composeSpellCheck = true
    @AppStorage(GreetingAutocomplete.settingKey) private var greetingSuggestions = true
    @AppStorage(ComposeSpellCheck.grammarKey) private var composeGrammarCheck = true
    @AppStorage(AccountRail.showAddAccountKey) private var showAddAccountInRail =
        AccountRail.showAddAccountDefault
    @State private var showVIPManager = false

    private var priorityMode: PrioritySplit.Mode {
        PrioritySplit.Mode(rawValue: priorityModeRaw) ?? .starred
    }

    /// Keyboard / VoiceOver move of one Compose toolbar row.
    private func moveComposeToolbarItem(_ item: ComposeToolbarItem, by step: Int) {
        let rows = ComposeToolbarVisibility.settingsItems(
            aiFeatures: AIFeatures.isEnabled, orderRaw: composeToolbarOrder)
        guard let at = rows.firstIndex(of: item), rows.indices.contains(at + step),
              let moved = ComposeToolbarVisibility.moving(
                item, to: rows[at + step], in: rows, orderRaw: composeToolbarOrder) else { return }
        composeToolbarOrder = moved
    }

    var body: some View {
        PaneScaffold(title: "Appearance") {
            Form {
                Section {
                    Picker("Theme", selection: $appThemeRaw) {
                        ForEach(AppTheme.allCases) { theme in
                            Text(theme.title).tag(theme.rawValue)
                        }
                    }
                    .pickerStyle(.segmented)
                    // Apply here too: the main-window observer can't fire
                    // when Settings is the only open window.
                    .onChange(of: appThemeRaw) {
                        AppTheme.apply(.from(raw: appThemeRaw))
                    }
                } footer: {
                    Text("System follows your Mac's light/dark appearance; Light and Dark keep DreaMail fixed regardless of macOS.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section {
                    Toggle("Show Add Account button in the account rail", isOn: $showAddAccountInRail)
                        .accessibilityIdentifier("settings.showAddAccountInRail")
                    Toggle("Show unified inbox (All accounts)", isOn: Bindable(store).unifiedInboxEnabled)
                        .accessibilityIdentifier("settings.showUnifiedInbox")
                } footer: {
                    Text("You can always add an account in Settings → Accounts. Without the unified inbox, DreaMail always shows one account; views saved for all accounts come back when you turn it on again.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section {
                    AccentColorSetting()
                } footer: {
                    Text("Default keeps DreaMail's blue, and your Mac's accent colour for selected rows. A colour you pick is used for buttons, links, badges and highlights, and for selected rows too; text on it turns white or black to stay readable.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section {
                    Picker("Opening a conversation", selection: $threadOpenStyleRaw) {
                        Text("Fills the window").tag(ThreadOpenStyle.fullWindow.rawValue)
                        Text("Shows in a reading pane").tag(ThreadOpenStyle.readingPane.rawValue)
                        Text("Opens in a centered card").tag(ThreadOpenStyle.centerPeek.rawValue)
                    }
                } footer: {
                    Text("The reading pane (the default, as in Gmail) shows the conversation beside the message list; a narrow window swaps between the two. Fills the window: click a conversation (or press o or ↩) and it takes over the window; Esc, u or g i (any go-to) returns to the list. The centered card (center peek) floats the conversation over the list; Esc, u or clicking outside it returns to the list.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section {
                    Picker("Mark a conversation as read", selection: $markReadDelayRaw) {
                        ForEach(MarkReadDelay.allCases, id: \.rawValue) { delay in
                            Text(delay.title).tag(delay.rawValue)
                        }
                    }
                    .accessibilityIdentifier("settings.markReadDelay")
                } footer: {
                    Text("As in Gmail: how long a conversation stays in the reading pane before it is marked read, also when new mail arrives in the conversation you are reading. Mail that arrives while DreaMail is in the background stays unread until you come back to it. A conversation that fills the window or opens in a centered card is marked read at once.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section {
                    Picker("Priority section in Inbox", selection: $priorityModeRaw) {
                        ForEach(PrioritySplit.Mode.allCases, id: \.rawValue) { mode in
                            Text(mode.title).tag(mode.rawValue)
                        }
                    }
                    if priorityMode == .starred || priorityMode == .starredImportant {
                        VStack(alignment: .leading, spacing: 2) {
                            Toggle("Also pin mail from VIP senders", isOn: $vipAlwaysPins)
                            Text("VIP mail joins the Priority section even when it isn't \(priorityMode == .starred ? "starred" : "starred or important").")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        Picker("Only pin recent mail", selection: $priorityWindowDays) {
                            Text("Last 3 days").tag(3)
                            Text("Last 7 days").tag(7)
                            Text("Last 14 days").tag(14)
                            Text("Last 30 days").tag(30)
                            Text("All starred").tag(0)
                        }
                        Picker("Pin at most", selection: $priorityMaxCount) {
                            Text("5 conversations").tag(5)
                            Text("10 conversations").tag(10)
                            Text("25 conversations").tag(25)
                            Text("No limit").tag(0)
                        }
                    }
                } footer: {
                    Text("What pins to the top of the Inbox. VIPs only is the tightest — just mail from your VIP senders. Starred is what you've hand-picked; Starred + Important adds everything Gmail predicts matters, which can be a lot. Older starred mail stays in its place in the date list instead of pinning. When more qualify, only the newest pin; the rest stay in the date list.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section {
                    HStack {
                        Text(store.vipEmails.isEmpty
                             ? "No VIP senders yet"
                             : "\(store.vipEmails.count) VIP sender\(store.vipEmails.count == 1 ? "" : "s")")
                            .foregroundStyle(store.vipEmails.isEmpty ? AnyShapeStyle(.secondary)
                                                                     : AnyShapeStyle(.primary))
                        Spacer()
                        Button("Edit…") { showVIPManager = true }
                    }
                } header: {
                    Text("VIP senders")
                } footer: {
                    Text("New mail from these addresses pins to Priority the moment it arrives. You can also click a sender name in a message, or right-click any thread → Add sender to VIPs.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section {
                    Picker("List density", selection: Binding(
                        get: { ListDensity.from(raw: listDensityRaw).rawValue },
                        set: { listDensityRaw = $0 })) {
                        ForEach(ListDensity.allCases) { density in
                            Text(density.title).tag(density.rawValue)
                        }
                    }
                    .pickerStyle(.radioGroup)
                    .accessibilityIdentifier("settings.listDensity")
                } footer: {
                    Text("How much space the conversation list leaves around each row. Applies to every account.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section {
                    Toggle("Show importance markers", isOn: $showImportanceMarkers)
                        .accessibilityIdentifier("settings.importanceMarkers")
                    Toggle("Show personal level indicators", isOn: $showPersonalIndicators)
                        .accessibilityIdentifier("settings.personalLevelIndicators")
                } footer: {
                    Text("As in Gmail. Markers: a tag after the star, blue when the conversation is important; click it to change. Indicators: › for mail sent to you and others, » for mail sent only to you.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section {
                    Picker("Sidebar density", selection: Binding(
                        get: { SidebarDensity.from(raw: sidebarDensityRaw).rawValue },
                        set: { sidebarDensityRaw = $0 })) {
                        ForEach(SidebarDensity.allCases) { density in
                            Text(density.title).tag(density.rawValue)
                        }
                    }
                    .pickerStyle(.radioGroup)
                    .accessibilityIdentifier("settings.sidebarDensity")
                } footer: {
                    Text("How much space the sidebar leaves around each row. Separate from the list density.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section {
                    Picker("Text size", selection: fontScaleSelection) {
                        ForEach(AppFontScale.options) { option in
                            Text(option.title).tag(option.value)
                        }
                    }
                    .pickerStyle(.segmented)
                } footer: {
                    Text("Also adjustable anywhere with Cmd + and Cmd −.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section {
                    Picker("Load remote images", selection: $remoteImagePolicyRaw) {
                        ForEach(RemoteImagePolicy.allCases) { policy in
                            Text(policy.title).tag(policy.rawValue)
                        }
                    }
                } header: {
                    Text("Remote images")
                } footer: {
                    Text(RemoteImagePolicy.from(raw: remoteImagePolicyRaw).footer
                         + " " + RemoteImagePolicy.alwaysBlockedNote)
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section {
                    Toggle("Show sender logos", isOn: $showSenderLogos)
                        .disabled(RemoteImagePolicy.from(raw: remoteImagePolicyRaw) == .ask)
                        .accessibilityIdentifier("settings.senderLogos")
                } footer: {
                    Text("A brand's logo (BIMI) as the avatar of mail that passed Gmail's authentication checks under a strict policy, as in Gmail. Gmail fetches logos through Google's servers; DreaMail cannot, so this Mac asks the sender's DNS for the logo record and downloads the logo from the sender's server, at most once a day per sender domain: they learn your IP address and that mail from them was shown. Off while remote images are on Ask each time, and never for mail in Spam.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                // Shown in the demo too: its Chat panel has a link card.
                if ChatFeatures.isEnabled {
                    Section {
                        Toggle("Show link previews", isOn: $chatLinkPreviews)
                            .accessibilityIdentifier("settings.chat.linkPreviews")
                    } header: {
                        Text("Google Chat")
                    } footer: {
                        Text("A card with the page's title, site and image under a message with a link. To make it, this Mac contacts the linked site when the message is shown, which tells the site your IP address and that the message was read.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }

                Section {
                    ForEach(ComposeToolbarVisibility.settingsItems(
                        aiFeatures: AIFeatures.isEnabled, orderRaw: composeToolbarOrder)) { item in
                        HStack {
                            Toggle(isOn: Binding(
                                get: { ComposeToolbarVisibility.isVisible(item, hiddenRaw: composeToolbarHidden) },
                                set: { show in
                                    composeToolbarHidden = ComposeToolbarVisibility.setting(
                                        item, hidden: !show, in: composeToolbarHidden)
                                }
                            )) {
                                Label(item.title, systemImage: item.systemImage)
                            }
                            // The drag handle: drag a row to move it.
                            Image(systemName: "line.3.horizontal")
                                .foregroundStyle(.secondary)
                                .onDrag {
                                    draggingToolbarItem = item.rawValue
                                    return NSItemProvider(object: item.rawValue as NSString)
                                }
                                .help("Drag to reorder")
                                .accessibilityIdentifier("settings.composeToolbar.handle.\(item.rawValue)")
                        }
                        .help(item.help)
                        .onDrop(of: [.text], delegate: ComposeToolbarDropDelegate(
                            target: item, draggingId: $draggingToolbarItem, order: $composeToolbarOrder,
                            shown: ComposeToolbarVisibility.settingsItems(
                                aiFeatures: AIFeatures.isEnabled, orderRaw: composeToolbarOrder)))
                        .accessibilityElement(children: .contain)
                        .accessibilityAction(named: "Move up") {
                            moveComposeToolbarItem(item, by: -1)
                        }
                        .accessibilityAction(named: "Move down") {
                            moveComposeToolbarItem(item, by: 1)
                        }
                    }
                    if !composeToolbarOrder.isEmpty {
                        Button("Reset toolbar order") { composeToolbarOrder = "" }
                            .font(.system(size: 12))
                    }
                    if !composeToolbarHidden.isEmpty {
                        Button("Show all compose buttons") {
                            composeToolbarHidden = ""
                        }
                        .font(.system(size: 12))
                    }
                } header: {
                    Text("Compose toolbar")
                } footer: {
                    Text("Drag a row by its handle to reorder the toolbar; hide buttons you don't use (math, \(AIFeatures.isEnabled ? "AI draft, " : "")format tools…) so the footer stays roomy on narrow windows. Keyboard shortcuts (⌘B, ⌘⇧M, ⌘/, …) and markdown you type still work.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section {
                    Toggle("Greeting suggestions", isOn: $greetingSuggestions)
                        .accessibilityIdentifier("settings.greetingSuggestions")
                } header: {
                    Text("Greeting")
                } footer: {
                    Text("In a reply, suggests the greeting in grey (Hi, Ciao, Gentile…) in the language and tone of the message you answer; press Tab to accept. It works on this Mac, with no AI.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section {
                    Toggle("Check spelling while typing", isOn: $composeSpellCheck)
                    Toggle("Check grammar with spelling", isOn: $composeGrammarCheck)
                        .disabled(!composeSpellCheck)
                    ComposeSpellLanguageSettings(enabled: composeSpellCheck)
                } header: {
                    Text("Spelling and grammar")
                } footer: {
                    Text("Uses the macOS spell checker on this Mac in the message body, subject, and snippets. Automatic follows System Settings ▸ Keyboard ▸ Text Input ▸ Spelling. With specific languages, each paragraph is checked in the language it is written in, and a word spelled correctly in any of them is not underlined. Grammar is checked only in languages macOS supports. Right-click an underlined word for suggestions, or use Edit ▸ Spelling and Grammar (⌘;).")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section {
                    Picker("Unread badge counts", selection: $badgeScopeRaw) {
                        Text("All accounts").tag(MailStore.BadgeScope.all.rawValue)
                        Text("Focused inbox").tag(MailStore.BadgeScope.focused.rawValue)
                        ForEach(store.accounts) { account in
                            Text(AccountLabelColor.title(account) == account.id
                                 ? account.id
                                 : "\(AccountLabelColor.title(account)) — \(account.id)")
                                .tag(MailStore.BadgeScope.account(account.id).rawValue)
                        }
                    }
                    .onChange(of: badgeScopeRaw) { store.refreshBadge() }
                    DockBadgeStatusRow()
                } header: {
                    Text("Dock badge")
                } footer: {
                    Text("What the red unread count on the app icon covers. Focused inbox follows the account picked in the sidebar (all accounts when unified). Capped at 999+.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
        }
        .onAppear { fontScale = AppFontScale.closest(fontScale) }
        .sheet(isPresented: $showVIPManager) { VIPManager() }
    }

    private var fontScaleSelection: Binding<Double> {
        Binding(
            get: { AppFontScale.closest(fontScale) },
            set: { fontScale = AppFontScale.closest($0) }
        )
    }
}

/// Full VIP list editor. Quick add-one field on top, hover-to-remove rows,
/// and a separate bulk section whose paste box pulls every email address out
/// of free-form text (commas, newlines, "Name <email>", CSV columns).
private struct VIPManager: View {
    @Environment(MailStore.self) var store
    @Environment(\.dismiss) private var dismiss
    @State private var newVIP = ""
    @State private var addGroup = ""
    @State private var pasteText = ""
    @State private var bulkGroup = ""
    @State private var filter = ""
    @State private var highlighted = 0
    @State private var dropTargeted = false
    @FocusState private var addFieldFocused: Bool

    private var visibleEmails: [String] {
        let all = store.vipEmails.sorted()
        let f = filter.trimmingCharacters(in: .whitespaces).lowercased()
        return f.isEmpty ? all : all.filter { $0.contains(f) }
    }

    private var groupedEmails: [String: [String]] {
        var groups: [String: [String]] = [:]
        for email in visibleEmails {
            let tags = store.vipGroups[email] ?? []
            if tags.isEmpty {
                groups["No group", default: []].append(email)
            } else {
                // Multi-group: list the sender under every tagged section.
                for group in tags {
                    groups[group, default: []].append(email)
                }
            }
        }
        return groups
    }

    private var hasGroupedEmails: Bool {
        store.allVIPGroupNames.count > 0
    }

    private var pendingEmails: [String] {
        PrioritySplit.parseEmails(pasteText).filter { !store.vipEmails.contains($0) }
    }

    private var addSuggestions: [MailStore.Contact] {
        let token = newVIP.trimmingCharacters(in: .whitespaces)
        guard !token.isEmpty else { return [] }
        return store.contactSuggestions(for: token).filter { !store.vipEmails.contains($0.email) }
    }

    private func addOne() {
        guard newVIP.contains("@") else { return }
        store.addVIP(newVIP, group: addGroup.isEmpty ? nil : addGroup)
        newVIP = ""
    }

    private func accept(_ contact: MailStore.Contact) {
        store.addVIP(contact.email, group: addGroup.isEmpty ? nil : addGroup)
        newVIP = ""
    }

    /// Reads dropped .csv/.txt (any plain-text) files into the paste box.
    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        var handled = false
        for provider in providers where provider.hasItemConformingToTypeIdentifier("public.file-url") {
            handled = true
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url, url.isFileURL,
                      let text = (try? String(contentsOf: url, encoding: .utf8))
                                 ?? (try? String(contentsOf: url, encoding: .isoLatin1))
                else { return }
                DispatchQueue.main.async {
                    pasteText = pasteText.isEmpty ? text : pasteText + "\n" + text
                }
            }
        }
        return handled
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("VIP senders")
                    .font(.headline)
                Spacer()
                if store.vipEmails.count > 8 {
                    TextField("Filter", text: $filter)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 160)
                }
            }

            HStack(spacing: 8) {
                TextField("Add a sender: email@example.com", text: $newVIP)
                    .textFieldStyle(.roundedBorder)
                    .focused($addFieldFocused)
                    .onChange(of: newVIP) { highlighted = 0 }
                    .onKeyPress(.downArrow) {
                        guard !addSuggestions.isEmpty else { return .ignored }
                        highlighted = min(highlighted + 1, addSuggestions.count - 1)
                        return .handled
                    }
                    .onKeyPress(.upArrow) {
                        guard !addSuggestions.isEmpty else { return .ignored }
                        highlighted = max(highlighted - 1, 0)
                        return .handled
                    }
                    .onSubmit {
                        if let pick = addSuggestions[safe: highlighted] { accept(pick) }
                        else { addOne() }
                    }
                GroupPickerCompact(selectedGroup: $addGroup, allGroups: store.allVIPGroupNames)
                Button("Add", action: addOne)
                    .disabled(!newVIP.contains("@"))
            }
            .overlay(alignment: .topLeading) {
                if addFieldFocused, !addSuggestions.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(addSuggestions.enumerated()), id: \.element.id) { idx, contact in
                            Button {
                                accept(contact)
                            } label: {
                                HStack {
                                    Text(contact.name.isEmpty ? contact.email : contact.name)
                                        .font(.system(size: 12))
                                    if !contact.name.isEmpty {
                                        Text(contact.email)
                                            .font(.system(size: 11)).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                }
                                .padding(.horizontal, 8).padding(.vertical, 5)
                                .background(.accentFill.opacity(idx == highlighted ? 0.18 : 0))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .onHover { if $0 { highlighted = idx } }
                        }
                    }
                    .frame(width: 380, alignment: .leading)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
                    .shadow(radius: 10)
                    .offset(y: 26)
                }
            }
            .zIndex(10)

            if hasGroupedEmails {
                List {
                    ForEach(store.allVIPGroupNames.sorted(), id: \.self) { groupName in
                        let enabled = store.vipGroupEnabled[groupName] ?? true
                        // Header toggle pauses the whole group's VIP status.
                        Section(header: HStack {
                            Text(groupName).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { enabled },
                                set: { store.setVIPGroupEnabled(groupName, $0) }))
                                .toggleStyle(.switch)
                                .controlSize(.mini)
                                .labelsHidden()
                                .help(enabled ? "Group counts as VIP — click to pause"
                                              : "Group paused — members aren't treated as VIPs")
                        }) {
                            ForEach(groupedEmails[groupName]?.sorted() ?? [], id: \.self) { email in
                                VIPRow(email: email,
                                       groupNames: store.vipGroups[email] ?? [],
                                       allGroups: store.allVIPGroupNames,
                                       remove: { store.removeVIP(email) },
                                       setGroups: { store.setVIPGroups(email, groups: $0) },
                                       toggleGroup: { store.toggleVIPGroup(email, group: $0) })
                                    .opacity(enabled ? 1 : 0.45)
                            }
                        }
                    }
                    if let noGroupEmails = groupedEmails["No group"]?.sorted() {
                        Section(header: Text("No group").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)) {
                            ForEach(noGroupEmails, id: \.self) { email in
                                VIPRow(email: email,
                                       groupNames: store.vipGroups[email] ?? [],
                                       allGroups: store.allVIPGroupNames,
                                       remove: { store.removeVIP(email) },
                                       setGroups: { store.setVIPGroups(email, groups: $0) },
                                       toggleGroup: { store.toggleVIPGroup(email, group: $0) })
                            }
                        }
                    }
                    if store.vipEmails.isEmpty {
                        Text("No VIP senders yet — add one above, paste a list below, click a sender name in a message, or right-click any thread → Add sender to VIPs.")
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(minHeight: 180)
            } else {
                List {
                    ForEach(visibleEmails, id: \.self) { email in
                        VIPRow(email: email,
                               groupNames: store.vipGroups[email] ?? [],
                               allGroups: store.allVIPGroupNames,
                               remove: { store.removeVIP(email) },
                               setGroups: { store.setVIPGroups(email, groups: $0) },
                               toggleGroup: { store.toggleVIPGroup(email, group: $0) })
                    }
                    if store.vipEmails.isEmpty {
                        Text("No VIP senders yet — add one above, paste a list below, click a sender name in a message, or right-click any thread → Add sender to VIPs.")
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(minHeight: 180)
            }

            Text("Bulk add")
                .font(.system(size: 12.5, weight: .medium))

            VStack(alignment: .leading, spacing: 6) {
                Text("Paste any text that contains email addresses — an address book export, a CSV column, To/Cc lines, or one address per line — or drag a CSV file in. Every address is picked up automatically; duplicates and ones already on the list are skipped.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                TextEditor(text: $pasteText)
                    .font(.system(size: 12.5))
                    .frame(height: 96)
                    .overlay(alignment: .topLeading) {
                        if pasteText.isEmpty {
                            Text("Ada Lovelace <ada@example.org>, grace@example.mil\njudith@example.com\n…or drop a .csv / .txt file here")
                                .font(.system(size: 12.5))
                                .foregroundStyle(.tertiary)
                                .padding(.top, 1).padding(.leading, 5)
                                .allowsHitTesting(false)
                        }
                    }
                    .overlay(RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(style: StrokeStyle(lineWidth: dropTargeted ? 2 : 1, dash: [5, 3]))
                        .foregroundStyle(dropTargeted ? AnyShapeStyle(.accentForeground) : AnyShapeStyle(Color(nsColor: .separatorColor))))
                    .onDrop(of: ["public.file-url"], isTargeted: $dropTargeted) { handleDrop($0) }
                HStack {
                    Text(pasteText.isEmpty ? " "
                         : pendingEmails.isEmpty
                            ? "No new addresses found in the pasted text."
                            : "Found \(pendingEmails.count) new address\(pendingEmails.count == 1 ? "" : "es").")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                    GroupPickerCompact(selectedGroup: $bulkGroup, allGroups: store.allVIPGroupNames)
                    Button("Add \(pendingEmails.count) sender\(pendingEmails.count == 1 ? "" : "s")") {
                        store.addVIPs(pendingEmails, group: bulkGroup.isEmpty ? nil : bulkGroup)
                        pasteText = ""
                        bulkGroup = ""
                    }
                    .disabled(pendingEmails.isEmpty)
                }
            }

            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 500, height: 660)
        // Escape closes it: "Done" is only the default action.
        .onExitCommand { dismiss() }
        .onDrop(of: ["public.file-url"], isTargeted: nil) { handleDrop($0) }
    }
}

/// Shared group menu. Single-select mode (`select`) for the add/bulk fields;
/// multi-select mode (`toggle` + `clear`) for VIP rows that can hold several tags.
private struct GroupMenuButton: View {
    /// Neutral starter group names — no personal taxonomy committed in-repo.
    /// Hidden once the user has created them (or an equivalent).
    static let suggested = ["work", "family", "friends"]

    /// Currently assigned groups (empty = ungrouped).
    let current: [String]
    let allGroups: [String]
    /// Single-select path: replace membership with one group or clear.
    var select: ((String?) -> Void)? = nil
    /// Multi-select path: toggle one group on/off.
    var toggle: ((String) -> Void)? = nil
    /// Multi-select clear-all.
    var clear: (() -> Void)? = nil
    @State private var showNewGroup = false
    @State private var newGroupText = ""

    private var multi: Bool { toggle != nil }

    private var remainingSuggestions: [String] {
        Self.suggested.filter { !allGroups.contains($0) }
    }

    private var labelText: String {
        if current.isEmpty { return "No group" }
        if current.count == 1 { return current[0] }
        return current.sorted().joined(separator: ", ")
    }

    var body: some View {
        Menu {
            Button {
                if multi { clear?() } else { select?(nil) }
            } label: {
                if current.isEmpty { Label("No group", systemImage: "checkmark") }
                else { Text("No group") }
            }
            if !allGroups.isEmpty {
                Divider()
                ForEach(allGroups.sorted(), id: \.self) { group in
                    Button {
                        if multi { toggle?(group) } else { select?(group) }
                    } label: {
                        if current.contains(group) { Label(group, systemImage: "checkmark") }
                        else { Text(group) }
                    }
                }
            }
            if !remainingSuggestions.isEmpty {
                Divider()
                Section("Suggested") {
                    ForEach(remainingSuggestions, id: \.self) { group in
                        Button(group) {
                            if multi { toggle?(group) } else { select?(group) }
                        }
                    }
                }
            }
            Divider()
            Button("New group…") { showNewGroup = true }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "folder")
                    .font(.system(size: 11))
                Text(labelText)
                    .font(.system(size: 12))
                    .lineLimit(1)
            }
            .foregroundStyle(.secondary)
        }
        .fixedSize()
        .popover(isPresented: $showNewGroup, arrowEdge: .bottom) {
            HStack(spacing: 6) {
                TextField("Group name", text: $newGroupText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 160)
                    .onSubmit(commitNewGroup)
                Button("Create", action: commitNewGroup)
                    .disabled(newGroupText.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(10)
        }
    }

    private func commitNewGroup() {
        let name = newGroupText.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        if multi { toggle?(name) } else { select?(name) }
        newGroupText = ""
        showNewGroup = false
    }
}

/// Group menu bound to a String selection ("" = no group), for add/bulk fields.
private struct GroupPickerCompact: View {
    @Binding var selectedGroup: String
    let allGroups: [String]

    var body: some View {
        GroupMenuButton(
            current: selectedGroup.isEmpty ? [] : [selectedGroup],
            allGroups: allGroups,
            select: { selectedGroup = $0 ?? "" })
    }
}

/// One VIP list row with multi-group picker and always-visible remove button.
private struct VIPRow: View {
    let email: String
    let groupNames: [String]
    let allGroups: [String]
    let remove: () -> Void
    let setGroups: ([String]) -> Void
    let toggleGroup: (String) -> Void

    var body: some View {
        HStack {
            Text(email)
                .lineLimit(1)
            Spacer()
            GroupMenuButton(
                current: groupNames,
                allGroups: allGroups,
                toggle: toggleGroup,
                clear: { setGroups([]) })
                .help("Tag with one or more groups — click again to remove a tag")
            Button(action: remove) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Remove from VIPs")
        }
    }
}

struct AISettings: View {
    @State private var url: String = Ollama.baseURL
    @State private var model: String = Ollama.model
    @State private var allowRemote: Bool = Ollama.allowRemoteEndpoint
    @State private var keepAlive: Int = Ollama.keepAliveSeconds
    @State private var contextTokens: Int = Ollama.contextTokens
    @State private var ollamaOn = Ollama.isEnabled()
    @AppStorage(MailStore.autoClassifyKey) private var autoClassify = true
    @AppStorage(MailStore.suggestRepliesKey) private var suggestReplies = true
    @AppStorage(InlineSuggestions.settingKey) private var writingSuggestions = false
    @AppStorage(AIWritingPreferences.storageKey) private var writingInstructions = ""
    @AppStorage(ThreadSummaryPolicy.autoSummarizeKey) private var autoSummarizeLocal = false
    @State private var providers: [LLMProviderConfig] = LLMProviderStore.load()
    private enum ProviderEditor: Identifiable {
        case add, edit(LLMProviderConfig)
        var provider: LLMProviderConfig? {
            if case .edit(let config) = self { return config }
            return nil
        }
        var id: String { provider?.id.uuidString ?? "add" }
    }
    @State private var providerEditor: ProviderEditor?
    @State private var usage: [LLMUsageLog.TaskSpend] = []
    @State private var showingClearUsageAlert = false
    /// Models installed in the local Ollama, from /api/tags. Empty when
    /// Ollama is not running.
    @State private var ollamaModels: [String] = []
    @State private var ollamaListError = ""
    @State private var disabledOllama = Ollama.disabledModels
    @State private var ollamaLoadID: UUID?
    @State private var providerToRemove: LLMProviderConfig?

    private var confirmingProviderRemoval: Binding<Bool> {
        Binding(
            get: { providerToRemove != nil },
            set: { if !$0 { providerToRemove = nil } }
        )
    }

    private var endpointIsRemote: Bool {
        guard let host = URL(string: url)?.host?.lowercased() else { return false }
        return host != "127.0.0.1" && host != "localhost" && host != "::1"
    }

    var body: some View {
        PaneScaffold(title: "AI") {
            Form {
                Section {
                    Toggle("Use Ollama (local models)", isOn: Binding(get: { ollamaOn }, set: setOllama))
                        .accessibilityIdentifier("settings.aiUseOllama")
                    if ollamaOn {
                        TextField("Ollama URL", text: $url)
                            .onChange(of: url) { Ollama.baseURL = url }
                            .accessibilityIdentifier("settings.ollamaURL")
                        TextField("Model", text: $model)
                            .onChange(of: model) { Ollama.model = model }
                        if endpointIsRemote {
                            Toggle("Allow remote Ollama (sends mail content over HTTPS)", isOn: $allowRemote)
                                .onChange(of: allowRemote) { Ollama.allowRemoteEndpoint = allowRemote }
                        }
                        if !ollamaModels.isEmpty {
                            ForEach(ollamaModels, id: \.self) { name in
                                Toggle(name, isOn: Binding(
                                    get: { !disabledOllama.contains(name) },
                                    set: { enabled in
                                        if enabled { disabledOllama.remove(name) }
                                        else { disabledOllama.insert(name) }
                                        Ollama.disabledModels = disabledOllama
                                    }))
                            }
                        } else if !ollamaListError.isEmpty {
                            Text(ollamaListError).font(.caption).foregroundStyle(.secondary)
                        }
                        Button("Refresh installed models") { Task { await loadOllamaModels() } }
                        .buttonStyle(.borderless)
                    }
                } header: {
                    Text("Local AI drafting (Ollama)")
                } footer: {
                    Text(!ollamaOn
                         ? "Off: DreaMail sends nothing to Ollama and lists no local model. Auto-sort and on-Mac summaries need a local model."
                         : endpointIsRemote
                         ? "This URL is not on this Mac. DreaMail will only send message content there if you enable the toggle above, and only over HTTPS."
                         : "AI drafting runs entirely on this Mac via Ollama. Install from ollama.com, then run: ollama pull \(model). The Draft with AI button appears when replying.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                if ollamaOn {
                    Section {
                        Picker("Keep model in memory", selection: $keepAlive) {
                            Text("Unload right after the reply").tag(0)
                            Text("1 minute").tag(60)
                            Text("5 minutes").tag(300)
                            Text("Until I quit DreaMail").tag(-1)
                        }
                        .onChange(of: keepAlive) { Ollama.keepAliveSeconds = keepAlive }
                        Picker("Context length", selection: $contextTokens) {
                            Text("4K — smallest memory use").tag(4_096)
                            Text("8K").tag(8_192)
                            Text("16K — recommended").tag(16_384)
                            Text("32K").tag(32_768)
                            Text("Model default").tag(0)
                        }
                        .onChange(of: contextTokens) { Ollama.contextTokens = contextTokens }
                        Button("Unload local model now") {
                            Task { await Ollama.unloadAllLoadedByDreaMail() }
                        }
                        .buttonStyle(.borderless)
                    } header: {
                        Text("Local model memory")
                    } footer: {
                        Text("A local model holds its weights in memory after it answers. A shorter time frees memory sooner but reloads the model on the next request. Context length sizes the key/value cache — “Model default” can reserve many gigabytes on a large model.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }

                Section {
                    thinkingPicker("Ask AI", task: .askAI)
                    thinkingPicker("Handle with AI", task: .handle)
                    thinkingPicker("Drafts", task: .drafts)
                    thinkingPicker("Summaries", task: .summaries)
                    thinkingPicker("Auto-sort", task: .triage)
                } header: {
                    Text("Thinking")
                } footer: {
                    Text("A thinking model reasons before it answers. That helps Ask AI, and mostly wastes time on a one-word category or a short draft — one classification measured 11.4 s with thinking and 0.85 s without. Models that cannot think ignore this. Hosted models that support thinking use the same setting.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section {
                    ForEach(LLMProviderStore.hostedVendors, id: \.self) { vendor in
                        HostedKeyRow(vendor: vendor, providers: providers) {
                            providers = LLMProviderStore.load()
                        }
                    }
                } header: {
                    Text("API keys")
                } footer: {
                    Text("Paste an API key from the provider's site to use its models. The key stays in your Keychain, and the provider bills its use. OpenRouter can also create a key for DreaMail when you sign in.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section {
                    ForEach(providers) { provider in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(provider.label)
                                Text("\(provider.kind.rawValue) · \(provider.defaultModel)")
                                    .font(.caption).foregroundStyle(.secondary)
                                if let notice = LLMProviderStore.signInRemovedNotice(for: provider.id) {
                                    Text(notice).font(.caption).foregroundStyle(.orange)
                                }
                            }
                            Spacer()
                            if provider.id != LLMProviderStore.builtInOllamaID {
                                Button("Edit") { providerEditor = .edit(provider) }
                                    .buttonStyle(.borderless)
                                Button(role: .destructive) { providerToRemove = provider } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help("Remove provider and its API key")
                                .accessibilityLabel("Remove provider and its API key")
                            }
                        }
                    }
                    Button { providerEditor = .add } label: {
                        Label("Add provider", systemImage: "plus")
                    }
                    .buttonStyle(.borderless)
                } header: {
                    Text("Model providers")
                } footer: {
                    Text("Add other OpenAI-compatible services (Groq, custom endpoints) here. Keys stay in your Keychain.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section {
                    if providers.isEmpty {
                        Text("Save an API key above, or turn on Ollama, to pick a model.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(providers.isEmpty ? [] : LLMTask.allCases, id: \.self) { task in
                        TaskModelPicker(task: task, providers: providers,
                                        ollamaModels: Ollama.enabledModels(installed: ollamaModels))
                    }
                } header: {
                    Text("Model per task")
                } footer: {
                    Text("Pick which model each feature uses. A task you have not set uses the first provider with an API key, triage on its fastest model, or Ollama when it is on and no provider has a key.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section {
                    if usage.isEmpty {
                        Text("No model usage in the last 30 days.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(usage, id: \.task) { spend in
                            HStack(spacing: 8) {
                                Text(taskTitle(spend.task))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Text("\(LLMTokens.compactCount(spend.promptTokens)) in / \(LLMTokens.compactCount(spend.completionTokens)) out")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    Button("Clear usage data", role: .destructive) {
                        showingClearUsageAlert = true
                    }
                    .buttonStyle(.borderless)
                } header: {
                    Text("Usage (30 days)")
                } footer: {
                    Text("Tokens each feature used. Your provider's console shows what they cost.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section {
                    Toggle("Auto-sort new mail", isOn: $autoClassify)
                    // Ollama off, and Triage has no model on this Mac or the LAN.
                    if autoClassify, !ollamaOn,
                       LLMTaskRunner.resolve(.triage) == nil || triageSendsOffDevice {
                        Text("Auto-sort needs a local model. Turn on “Use Ollama (local models)” above.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if autoClassify, triageSendsOffDevice {
                        Text("Auto-sort is on, but Triage uses a hosted model. New mail is not sent there. Pick a local model for Triage, or turn auto-sort off.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } footer: {
                    Text("After each sync, quietly tag new inbox threads (Reply needed, FYI, Newsletter, Receipt) with the Triage model. Auto-sort only runs when that model is local (Ollama on this Mac or on your LAN). A cloud triage model would send every new snippet off this Mac, so auto-sort skips it. A small fast model like llama3.2:3b is ideal here.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section {
                    TextField("E.g. Keep it brief, use a warm tone, sign off with my first name",
                              text: $writingInstructions, axis: .vertical)
                        .lineLimit(3...6)
                        .onChange(of: writingInstructions) {
                            let normalized = AIWritingPreferences.normalized(writingInstructions)
                            if writingInstructions.count > AIWritingPreferences.characterLimit {
                                writingInstructions = normalized
                            }
                        }
                        .accessibilityLabel("AI writing preferences")
                        .accessibilityIdentifier("settings.aiWritingPreferences")
                } header: {
                    Text("How I write")
                } footer: {
                    Text("Remember your tone, sign-off, or booking link for drafts, suggested replies, and Ask AI. Specific instructions for an email take precedence.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                if ollamaOn {
                    Section {
                        Toggle("Summarize long threads on this Mac", isOn: $autoSummarizeLocal)
                    } footer: {
                        Text("When you open a long conversation, prepare a short summary and next action using local Ollama. Completed summaries are saved and flag new replies. Hosted and LAN models require the Summarize button.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }

                Section {
                    Toggle("Suggest replies when you reply", isOn: $suggestReplies)
                } footer: {
                    Text("Opening a reply shows up to three suggested responses inside the compose card. Uses the Triage model above; the strip names the model it used.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section {
                    Toggle("Writing suggestions", isOn: $writingSuggestions)
                        .accessibilityIdentifier("settings.aiWritingSuggestions")
                } footer: {
                    Text("Suggests how to finish your sentence as you type, in grey; press Tab or → to accept. Each pause sends the text before the cursor (up to 2,000 characters), the subject, the recipients, in a reply the message you are answering, and up to 3 of your earlier messages to the same recipients to the Writing suggestions model above. Never while Encrypt is on.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                MCPSettingsSection()
            }
            .formStyle(.grouped)
            .sheet(item: $providerEditor) { editor in
                ProviderEditSheet(provider: editor.provider, onSave: { _ in
                    providers = LLMProviderStore.load()
                }, onOpenExisting: { providerEditor = .edit($0) })
            }
            .onAppear {
                loadUsage()
                Task {
                    await Ollama.decideEnabledIfNeeded()
                    ollamaOn = Ollama.isEnabled()
                    providers = LLMProviderStore.load()
                    if ollamaOn { await loadOllamaModels() }
                }
            }
            .alert("Clear usage data?", isPresented: $showingClearUsageAlert) {
                Button("Clear", role: .destructive) { clearUsage() }
                Button("Cancel", role: .cancel) { }
            } message: {
                Text("This removes all saved model usage data.")
            }
            .confirmationDialog(
                "Remove provider?",
                isPresented: confirmingProviderRemoval,
                presenting: providerToRemove
            ) { provider in
                Button("Remove \(provider.label)", role: .destructive) {
                    remove(provider)
                    providerToRemove = nil
                }
                Button("Cancel", role: .cancel) { providerToRemove = nil }
            } message: { _ in
                Text("This removes the provider's API key or sign-in. Tasks assigned to it move to another provider with an API key, or to Ollama when it is on.")
            }
        }
    }

    private var triageSendsOffDevice: Bool {
        let assignment = LLMProviderStore.assignment(for: .triage)
        let config = providers.first { $0.id == assignment.providerID }
        return AITriage.shouldSkipSilentAutoSort(config: config, model: assignment.model)
    }

    /// "Use Ollama": off sends nothing more to the Ollama URL, and the
    /// built-in row leaves Model providers and every model menu (DEC-167).
    private func setOllama(_ on: Bool) {
        ollamaOn = on
        Task {
            // Before the switch closes the URL: free what DreaMail loaded.
            if !on { await Ollama.unloadAllLoadedByDreaMail() }
            // Turned back on during the unload: the later choice stands.
            guard ollamaOn == on else { return }
            Ollama.setEnabled(on)
            providers = LLMProviderStore.load()
            if on {
                await loadOllamaModels()
            } else {
                ollamaModels = []
                ollamaListError = ""
            }
        }
    }

    private func loadOllamaModels() async {
        let id = UUID()
        ollamaLoadID = id
        defer { if ollamaLoadID == id { ollamaLoadID = nil } }
        do {
            let installed = try await Ollama.installedModels()
            guard ollamaLoadID == id else { return }
            ollamaModels = installed
            ollamaListError = installed.isEmpty
                ? "Ollama has no models installed. Run: ollama pull llama3.2" : ""
        } catch {
            guard ollamaLoadID == id else { return }
            ollamaModels = []
            ollamaListError = "Couldn't reach Ollama at \(Ollama.baseURL)."
        }
    }

    /// Thinking-effort picker for one task. Bound straight to UserDefaults
    /// through `Ollama`, so it needs no view state of its own.
    private func thinkingPicker(_ label: String, task: LLMTask) -> some View {
        Picker(label, selection: Binding(
            get: { Ollama.thinking(for: task).rawValue },
            set: { Ollama.setThinking(LLMThinking(rawValue: $0), for: task) })) {
                Text("Off — fastest").tag("off")
                Text("Low").tag("low")
                Text("Medium").tag("medium")
                Text("High").tag("high")
                Text("Extra high").tag("xhigh")
                Text("Model default").tag("default")
            }
    }

    private func taskTitle(_ task: LLMTask) -> String {
        switch task {
        case .drafts: return "Drafts"
        case .summaries: return "Summaries"
        case .triage: return "Triage"
        case .askAI: return "Ask AI"
        case .handle: return "Handle with AI"
        case .suggest: return "Writing suggestions"
        }
    }

    private func loadUsage() {
        let cutoff = Date().addingTimeInterval(-30 * 24 * 60 * 60)
        Task {
            let rows = (try? await AppDatabase.shared.dbPool.read { db in
                try LLMUsageRow
                    .filter(Column("createdAt") >= cutoff)
                    .fetchAll(db)
            }) ?? []
            let summary = LLMUsageLog.summarize(rows: rows, since: cutoff)
            await MainActor.run {
                usage = summary
            }
        }
    }

    private func clearUsage() {
        Task {
            do {
                _ = try await AppDatabase.shared.dbPool.write { db in
                    try LLMUsageRow.deleteAll(db)
                }
                await MainActor.run {
                    usage = []
                }
            } catch {
                // The button is intentionally quiet if the database is closing.
            }
        }
    }

    /// Drops the provider, its secrets, and any task still pointing at it, so
    /// no task is left assigned to a provider that no longer exists.
    private func remove(_ provider: LLMProviderConfig) {
        if OAuthConfig.usesKeychain(environment: ProcessInfo.processInfo.environment) {
            Keychain.delete(LLMProviderStore.keychainKey(for: provider.id))
            Keychain.delete(LLMProviderStore.oauthKeychainKey(for: provider.id))
        }
        LLMProviderStore.clearCredentialOrigins(for: provider.id)
        var list = LLMProviderStore.load()
        list.removeAll { $0.id == provider.id }
        LLMProviderStore.save(list)
        LLMProviderStore.clearSignInRemovedNotice(for: provider.id)
        LLMProviderStore.dropAssignments(to: provider.id)
        providers = LLMProviderStore.load()
    }
}

/// One row of "Model per task": pick the exact provider + model a feature
/// uses. Hosted providers list their fetched models; Ollama lists the
/// locally installed (and not disabled) ones.
private struct TaskModelPicker: View {
    struct Entry: Hashable {
        let providerID: UUID
        let model: String
        let label: String
    }

    let task: LLMTask
    let providers: [LLMProviderConfig]
    let ollamaModels: [String]
    @State private var assignment: LLMTaskAssignment

    init(task: LLMTask, providers: [LLMProviderConfig], ollamaModels: [String]) {
        self.task = task
        self.providers = providers
        self.ollamaModels = ollamaModels
        _assignment = State(initialValue: LLMProviderStore.assignment(for: task))
    }

    private var entries: [Entry] {
        providers.flatMap { provider -> [Entry] in
            let models: [String]
            if provider.kind == .ollama {
                // Keep the stored default visible even if Ollama is down.
                models = ollamaModels.isEmpty ? [provider.defaultModel] : ollamaModels
            } else {
                var listed = provider
                var list = provider.models ?? []
                if !list.contains(provider.defaultModel) && !provider.defaultModel.isEmpty {
                    list.append(provider.defaultModel)
                }
                if let vendor = AskAIModelMenu.hostedVendor(of: provider) {
                    let preset = LLMProviderStore.hostedPreset(for: vendor)
                    for m in preset.fallbackModels where !list.contains(m) {
                        list.append(m)
                    }
                }
                listed.models = list
                let assigned = provider.id == assignment.providerID ? assignment.model : nil
                let curated = AskAIModelMenu.models(for: listed, selected: assigned).models
                models = curated.isEmpty ? [provider.defaultModel] : curated
            }
            return models.map {
                Entry(providerID: provider.id, model: $0, label: "\(provider.label) · \($0)")
            }
        }
    }

    private var title: String {
        switch task {
        case .drafts: return "Drafts"
        case .summaries: return "Summaries"
        case .triage: return "Triage"
        case .askAI: return "Ask AI"
        case .handle: return "Handle with AI"
        case .suggest: return "Writing suggestions"
        }
    }

    /// A stored assignment can name a provider or model that is gone. Fall
    /// back to that provider's first entry, then to the built-in Ollama row.
    private var selected: Entry {
        let all = entries
        if let exact = all.first(where: {
            $0.providerID == assignment.providerID && $0.model == assignment.model
        }) { return exact }
        if let sameProvider = all.first(where: { $0.providerID == assignment.providerID }) {
            return sameProvider
        }
        return all.first(where: { $0.providerID == LLMProviderStore.builtInOllamaID })
            ?? all.first
            ?? Entry(providerID: LLMProviderStore.builtInOllamaID,
                     model: Ollama.model, label: "Ollama (local) · \(Ollama.model)")
    }

    var body: some View {
        Picker(title, selection: Binding(
            get: { selected },
            set: { entry in
                assignment = LLMTaskAssignment(providerID: entry.providerID, model: entry.model)
                LLMProviderStore.setAssignment(assignment, for: task)
            })) {
            ForEach(entries, id: \.self) { entry in
                Text(entry.label).tag(entry)
            }
        }
        // The provider list changes under us (add/edit/remove rewrites
        // assignments), so re-read the stored choice instead of trusting
        // the value this row started with.
        .onChange(of: providers) { assignment = LLMProviderStore.assignment(for: task) }
    }
}

/// One row of Settings → AI → API keys: paste a vendor's key to create or
/// update its provider. The key is checked with a model listing, stored in
/// the Keychain and never shown again (DEC-162).
private struct HostedKeyRow: View {
    let vendor: LLMOAuthVendor
    let providers: [LLMProviderConfig]
    let onSave: () -> Void
    @State private var key = ""
    @State private var status = ""
    @State private var busy = false

    private var preset: LLMProviderStore.HostedPreset { LLMProviderStore.hostedPreset(for: vendor) }
    private var existing: LLMProviderConfig? {
        LLMProviderStore.hostedProvider(for: vendor, in: providers)
    }
    /// Demo and UI-test processes never touch the Keychain.
    private var canStoreSecrets: Bool {
        OAuthConfig.usesKeychain(environment: ProcessInfo.processInfo.environment)
    }

    private var showsNotice: Bool {
        status.isEmpty && existing.flatMap { LLMProviderStore.signInRemovedNotice(for: $0.id) } != nil
    }

    private var caption: String {
        if !status.isEmpty { return status }
        if let existing {
            if let notice = LLMProviderStore.signInRemovedNotice(for: existing.id) { return notice }
            let count = existing.models?.count ?? 1
            if case .oauth = existing.authMode { return "Signed in · \(count) models" }
            return "Key saved · \(count) models"
        }
        return canStoreSecrets ? "" : "This build cannot store keys."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(preset.label).frame(width: 110, alignment: .leading)
                SecureField("\(preset.label) API key", text: $key,
                            prompt: Text(existing == nil ? "Paste API key"
                                         : "Paste a new key to replace it"))
                    .labelsHidden()
                    // A grouped Form gives an unlabeled field no width.
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("\(preset.label) API key")
                    .accessibilityIdentifier("settings.aiKey.\(vendor.rawValue)")
                    .onSubmit { Task { await save(key) } }
                Button("Save") { Task { await save(key) } }
                    .disabled(key.isEmpty || busy || !canStoreSecrets)
                if vendor == .openRouter {
                    Button("Sign in") { Task { await signIn() } }
                        .disabled(busy || !canStoreSecrets)
                        .help("Sign in to OpenRouter, which creates a key for DreaMail")
                }
            }
            HStack {
                if !caption.isEmpty {
                    Text(caption).font(.caption)
                        .foregroundStyle(showsNotice ? .orange : .secondary)
                        .textSelection(.enabled)
                }
                Spacer()
                if let url = URL(string: preset.keyPage) {
                    Link("Get a key", destination: url).font(.caption)
                }
            }
        }
    }

    private func signIn() async {
        guard !busy else { return }
        busy = true
        status = "Waiting for browser sign-in…"
        do {
            let minted = try await LLMOAuthFlow.signInOpenRouter()
            busy = false
            await save(minted)
        } catch {
            busy = false
            status = error.localizedDescription
        }
    }

    /// Checks the key with a model listing (a 400, 401 or 403 keeps nothing),
    /// then stores it and updates or creates the vendor's row. The row keeps
    /// its id, so tasks assigned to it stay assigned.
    private func save(_ newKey: String) async {
        let newKey = newKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newKey.isEmpty, canStoreSecrets, !busy else { return }
        busy = true
        defer { busy = false }
        status = "Checking the key…"
        let existing = self.existing
        let draft = LLMProviderStore.hostedKeyRow(for: vendor, existing: existing, fetched: [])
        var fetched: [String] = []
        var listError: String?
        do {
            fetched = try await LLMClient.shared.listModels(config: draft, typedKey: newKey)
        } catch LLMClientError.http(let code, _) where [400, 401, 403].contains(code) {
            // Gemini and xAI answer a bad key with 400.
            status = "\(preset.label) rejected this key. Check it and paste it again."
            return
        } catch {
            listError = error.localizedDescription
        }
        let id = draft.id
        do {
            try Keychain.set(newKey, forKey: LLMProviderStore.keychainKey(for: id))
        } catch {
            status = error.localizedDescription
            return
        }
        LLMProviderStore.setCredentialOrigin(LLMRemotePolicy.origin(of: draft.baseURL),
                                             for: id, .apiKey)
        if case .oauth = existing?.authMode {
            Keychain.delete(LLMProviderStore.oauthKeychainKey(for: id))
            LLMProviderStore.setCredentialOrigin(nil, for: id, .signIn)
        }
        LLMProviderStore.clearSignInRemovedNotice(for: id)
        let row = LLMProviderStore.hostedKeyRow(for: vendor, existing: existing,
                                                fetched: fetched, newID: id)
        var list = LLMProviderStore.load()
        if let index = list.firstIndex(where: { $0.id == id }) {
            list[index] = row
        } else {
            list.append(row)
        }
        LLMProviderStore.save(list)
        key = ""
        status = listError.map { "Key saved. Could not list models (\($0)); showing known models." } ?? ""
        onSave()
    }
}

/// Add or edit one provider. The key goes straight to the Keychain on save;
/// the sheet never re-displays a stored key.
private struct ProviderEditSheet: View {
    let provider: LLMProviderConfig?
    let onSave: (LLMProviderConfig) -> Void
    /// Add mode: a vendor preset whose row exists opens that row instead.
    let onOpenExisting: (LLMProviderConfig) -> Void
    @Environment(\.dismiss) private var dismiss

    private struct Preset {
        let name: String
        let kind: LLMProviderKind
        let baseURL: String
        let defaultModel: String
        let keyHint: String
    }
    private static let presets: [Preset] = [
        Preset(name: "Anthropic", kind: .anthropic, baseURL: "https://api.anthropic.com",
               defaultModel: "claude-opus-5", keyHint: "console.anthropic.com"),
        Preset(name: "OpenAI", kind: .openAICompatible, baseURL: "https://api.openai.com/v1",
               defaultModel: "gpt-5", keyHint: "platform.openai.com"),
        Preset(name: "Google Gemini", kind: .openAICompatible,
               baseURL: "https://generativelanguage.googleapis.com/v1beta/openai",
               defaultModel: "gemini-3.7-flash", keyHint: "aistudio.google.com"),
        Preset(name: "OpenRouter", kind: .openAICompatible, baseURL: "https://openrouter.ai/api/v1",
               defaultModel: "openai/gpt-5", keyHint: "openrouter.ai/keys"),
        Preset(name: "Grok (xAI)", kind: .openAICompatible, baseURL: "https://api.x.ai/v1",
               defaultModel: "grok-4.6", keyHint: "console.x.ai"),
        Preset(name: "Groq", kind: .openAICompatible, baseURL: "https://api.groq.com/openai/v1",
               defaultModel: "", keyHint: "console.groq.com"),
    ]

    @State private var presetIndex = 0
    @State private var label = ProviderEditSheet.presets[0].name
    @State private var baseURL = ProviderEditSheet.presets[0].baseURL
    @State private var modelID = ProviderEditSheet.presets[0].defaultModel
    @State private var apiKey = ""
    /// OpenRouter only: Save signs in and OpenRouter creates the key.
    @State private var useOAuth = true
    @State private var models: [String] = []
    @State private var status = ""
    /// One id per sheet lifetime for a brand-new provider. Both fetchModels()
    /// and save() must use it, or the key written before a fetch becomes
    /// unreachable under a second, different UUID.
    @State private var draftID = UUID()
    /// onAppear sets presetIndex programmatically, which fires onChange. Suppress
    /// the preset-applied reset once so a stored custom Base URL survives editing.
    @State private var suppressPresetApply = false
    /// The custom origin the consent toggle was turned on for, if any. Kept
    /// as an origin, not a flag, so consent can never carry over to another
    /// scheme, host or port: the toggle reads as on only while the Base URL
    /// still has this origin, and Save persists it only then (F-06).
    @State private var confirmedOrigin: String?

    private var hostConsent: Binding<Bool> {
        Binding(
            get: { customOrigin != nil && confirmedOrigin == customOrigin },
            set: { confirmedOrigin = $0 ? customOrigin : nil })
    }

    /// The origin the stored provider's API key was given for.
    private var storedCredentialOrigin: String? {
        provider.flatMap { LLMProviderStore.authorizedCredentialOrigin(for: $0.id, .apiKey) }
    }

    /// Editing a provider to a new origin without entering its key (or
    /// signing in) again would point the saved credential at that origin.
    /// Save and Fetch models refuse until a new one is given (F-12).
    private var needsNewCredential: Bool {
        guard let provider, !signsIn, apiKey.isEmpty else { return false }
        // A row signed in before (OpenRouter) or left without a key (DEC-162)
        // has no API key to keep.
        if provider.authMode != .apiKey
            || LLMProviderStore.signInRemovedNotice(for: provider.id) != nil { return true }
        return LLMRemotePolicy.origin(of: baseURL) != storedCredentialOrigin
    }

    /// A vendor row whose key Settings → AI → API keys saves: one key, one
    /// place. Edit does not ask for it while the Base URL keeps the origin
    /// the key was given for.
    private var keyManagedUnderAPIKeys: Bool {
        guard let provider, provider.authMode == .apiKey,
              LLMProviderStore.shippedVendor(of: provider) != nil,
              LLMProviderStore.signInRemovedNotice(for: provider.id) == nil else { return false }
        return LLMRemotePolicy.origin(of: baseURL) == storedCredentialOrigin
    }

    /// A saved custom provider: its key stays unless a new one is typed.
    private var keepsSavedKey: Bool {
        guard let provider else { return false }
        return provider.authMode == .apiKey && !needsNewCredential
    }

    /// Add mode: the stored row of preset `index`'s vendor, if it has one.
    private func vendorRow(_ index: Int) -> LLMProviderConfig? {
        guard provider == nil else { return nil }
        let preset = Self.presets[index]
        return LLMProviderStore.existingVendorRow(kind: preset.kind, baseURL: preset.baseURL,
                                                  in: LLMProviderStore.load())
    }

    private var kind: LLMProviderKind { Self.presets[presetIndex].kind }
    /// Only OpenRouter documents a sign-in for third-party apps (DEC-162).
    private var offersSignIn: Bool { Self.presets[presetIndex].name == "OpenRouter" }
    /// Shipped models for a known vendor's host, else none.
    private var presetVendor: LLMOAuthVendor? {
        AskAIModelMenu.hostedVendor(of: LLMProviderConfig(
            id: UUID(), kind: kind, label: "", baseURL: baseURL, defaultModel: "",
            authMode: .apiKey))
    }

    /// Demo and UI-test processes never touch the Keychain, so a pasted key
    /// would be dropped without a word. Block saving there instead.
    private var canStoreSecrets: Bool {
        OAuthConfig.usesKeychain(environment: ProcessInfo.processInfo.environment)
    }

    private var customOrigin: String? {
        guard let origin = LLMRemotePolicy.origin(of: baseURL),
              let host = LLMRemotePolicy.host(of: baseURL),
              !LLMRemotePolicy.isKnownHost(host),
              let url = URL(string: LLMEndpoint.trimmedBase(baseURL)),
              !LLMEndpoint.isLoopback(url) else { return nil }
        return origin
    }

    private var signsIn: Bool { offersSignIn && useOAuth }

    private var saveDisabled: Bool {
        !canStoreSecrets || label.isEmpty || modelID.isEmpty
            || (!signsIn && apiKey.isEmpty && provider == nil)
            || (customOrigin != nil && !hostConsent.wrappedValue)
            || needsNewCredential
    }

    /// Model listing sends the key too: same consent and credential rules.
    private var fetchDisabled: Bool {
        !canStoreSecrets
            || (customOrigin != nil && !hostConsent.wrappedValue)
            || needsNewCredential
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(provider == nil ? "Add provider" : "Edit provider").font(.headline)
            Picker("Preset", selection: $presetIndex) {
                ForEach(Self.presets.indices, id: \.self) { i in
                    Text(Self.presets[i].name).tag(i)
                }
            }
            .onChange(of: presetIndex) {
                // A programmatic change from onAppear must not overwrite the
                // stored Base URL of an existing provider.
                if suppressPresetApply {
                    suppressPresetApply = false
                    return
                }
                if let row = vendorRow(presetIndex) {
                    onOpenExisting(row)
                    return
                }
                let preset = Self.presets[presetIndex]
                baseURL = preset.baseURL
                label = preset.name
                modelID = preset.defaultModel
                useOAuth = offersSignIn && provider == nil
                if let vendor = presetVendor {
                    let fallback = LLMProviderStore.hostedPreset(for: vendor).fallbackModels
                    models = fallback
                    if modelID.isEmpty, let first = fallback.first { modelID = first }
                }
            }
            if offersSignIn, !keyManagedUnderAPIKeys {
                Picker("Sign in with", selection: $useOAuth) {
                    Text("OpenRouter account").tag(true)
                    Text("API key").tag(false)
                }
                .pickerStyle(.segmented)
            }
            Text(keyManagedUnderAPIKeys
                 ? "Key saved in Keychain. Change it under API keys."
                 : signsIn
                 ? "Save opens your browser to sign in. OpenRouter creates an API key for this app. Usage uses your OpenRouter credits."
                 : "Paste an API key from \(Self.presets[presetIndex].keyHint). The key stays in your Keychain.")
                .font(.caption).foregroundStyle(.secondary)
            if let provider, let notice = LLMProviderStore.signInRemovedNotice(for: provider.id) {
                Text(notice).font(.caption).foregroundStyle(.orange)
            }
            if !signsIn, !keyManagedUnderAPIKeys {
                SecureField("API key", text: $apiKey,
                            prompt: Text(keepsSavedKey ? "Key saved · leave empty to keep it" : "API key"))
            }
            TextField("Label", text: $label)
            TextField("Base URL", text: $baseURL)
            if let origin = customOrigin {
                Toggle("Mail from this Mac will go to \(origin).", isOn: hostConsent)
                    .font(.caption)
            }
            if needsNewCredential {
                Text("The saved key is for \(storedCredentialOrigin ?? "another address"). Enter the API key again to use it with this Base URL.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                TextField("Model", text: $modelID)
                Button("Fetch models") { Task { await fetchModels() } }
                    .disabled(fetchDisabled)
            }
            if !models.isEmpty {
                Picker("Available", selection: $modelID) {
                    ForEach(models, id: \.self) { Text($0).tag($0) }
                }
            }
            if !canStoreSecrets {
                Text("This build cannot store keys. Quit and run make run DEMO=0 to add a provider.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !status.isEmpty {
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { Task { await save() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(saveDisabled)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear {
            guard let existing = provider else {
                // Start on a preset that adds a row; Groq never has one.
                if let free = Self.presets.indices.first(where: { vendorRow($0) == nil }),
                   free != presetIndex {
                    presetIndex = free
                    return
                }
                if let vendor = presetVendor {
                    models = LLMProviderStore.hostedPreset(for: vendor).fallbackModels
                }
                return
            }
            label = existing.label
            baseURL = existing.baseURL
            modelID = existing.defaultModel
            models = existing.models ?? []
            if existing.baseURL.contains("generativelanguage.googleapis.com") {
                let fallback = LLMProviderStore.hostedPreset(for: .gemini).fallbackModels
                for m in fallback where !models.contains(m) {
                    models.append(m)
                }
            }
            if !models.contains(modelID) && !modelID.isEmpty {
                models.append(modelID)
            }
            let matched = Self.presets.firstIndex { $0.baseURL == existing.baseURL }
                ?? Self.presets.firstIndex { $0.kind == existing.kind }
                ?? 0
            if matched != presetIndex {
                suppressPresetApply = true
                presetIndex = matched
            }
            useOAuth = existing.authMode == .oauth(.openRouter)
            // Full origin only; a legacy host-only record binds to the saved
            // row's origin (LLMProviderStore.consentedOrigin).
            confirmedOrigin = LLMProviderStore.consentedOrigin(for: existing.id)
        }
    }

    private func currentConfig(id: UUID) -> LLMProviderConfig {
        var allModels = models
        if !modelID.isEmpty && !allModels.contains(modelID) {
            allModels.append(modelID)
        }
        if let vendor = presetVendor {
            let preset = LLMProviderStore.hostedPreset(for: vendor)
            for m in preset.fallbackModels where !allModels.contains(m) {
                allModels.append(m)
            }
        }
        // A sign-in (OpenRouter) also ends as an API key: the minted one.
        return LLMProviderConfig(
            id: id, kind: kind, label: label, baseURL: baseURL, defaultModel: modelID,
            authMode: .apiKey,
            models: allModels.isEmpty ? nil : allModels.sorted(),
            // Editing a provider must not wipe the user's picker pins.
            pinnedModels: provider?.pinnedModels)
    }

    private func fetchModels() async {
        guard !fetchDisabled else { return }
        status = "Fetching…"
        let id = provider?.id ?? draftID
        let config = currentConfig(id: id)
        do {
            // A typed key is used for this one listing and stored only by
            // Save, so a Cancel leaves the saved key and its origin as they were.
            let fetched = try await LLMClient.shared.listModels(
                config: config,
                sheetConsent: LLMProviderStore.consentToSave(
                    confirmed: confirmedOrigin, saving: customOrigin),
                typedKey: signsIn || keyManagedUnderAPIKeys ? nil : apiKey)
            var combined = Set(fetched)
            if let vendor = presetVendor {
                let preset = LLMProviderStore.hostedPreset(for: vendor)
                combined.formUnion(preset.fallbackModels)
            }
            models = Array(combined).sorted()
            status = models.isEmpty ? "No models returned." : "Found \(models.count) models."
        } catch {
            if let vendor = presetVendor {
                let preset = LLMProviderStore.hostedPreset(for: vendor)
                models = preset.fallbackModels
                status = "Using known models (\(models.count))."
            } else {
                status = error.localizedDescription
            }
        }
    }

    private func save() async {
        // Re-checked here, not only in the button state.
        guard !saveDisabled else { return }
        let id = provider?.id ?? draftID
        let config = currentConfig(id: id)
        let origin = LLMRemotePolicy.origin(of: config.baseURL)
        // Captured before the sign-in await, so a later edit cannot change
        // what is persisted.
        let consent = LLMProviderStore.consentToSave(
            confirmed: confirmedOrigin, saving: customOrigin)
        do {
            // Each saved secret without a record yet is bound to the row's
            // current origin before the row can move (both the key and the
            // sign-in, whichever this Save replaces).
            LLMProviderStore.pinCredentialOrigins(for: id)
            var key = keyManagedUnderAPIKeys ? "" : apiKey // a hidden field saves nothing
            if signsIn {
                status = "Waiting for browser sign-in…"
                key = try await LLMOAuthFlow.signInOpenRouter()
            }
            if !key.isEmpty {
                try Keychain.set(key, forKey: LLMProviderStore.keychainKey(for: id))
                LLMProviderStore.setCredentialOrigin(origin, for: id, .apiKey)
                LLMProviderStore.clearSignInRemovedNotice(for: id)
                // The row is API-key mode from now on: drop an older sign-in.
                Keychain.delete(LLMProviderStore.oauthKeychainKey(for: id))
                LLMProviderStore.setCredentialOrigin(nil, for: id, .signIn)
            }
            var list = LLMProviderStore.load().filter { $0.id != id }
            list.append(config)
            LLMProviderStore.save(list)
            // Consent is bound to the full origin being saved; any other
            // value (a changed scheme, host or port, or a preset host)
            // clears it.
            LLMProviderStore.setConsentedHost(consent, for: id)
            onSave(config)
            dismiss()
        } catch {
            status = error.localizedDescription
        }
    }
}

/// Settings block for the in-process MCP Streamable HTTP server.
private struct MCPSettingsSection: View {
    @Environment(MailStore.self) private var store
    @State private var copied = false
    @State private var client: MCPConnectSnippets.Client = .claudeCode
    @State private var portText = ""

    var body: some View {
        Section {
            Toggle("Enable MCP server", isOn: Binding(
                get: { store.isMCPEnabled },
                set: { store.isMCPEnabled = $0 }
            ))
            LabeledContent("Port") {
                // Labels hidden: macOS shows a field's title next to it, and the
                // title "41888" beside the value read as the port twice.
                TextField("Port", text: $portText, prompt: Text("41888"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 90)
                    .multilineTextAlignment(.trailing)
                    .onSubmit(applyPort)
                    .onAppear { portText = "\(store.mcpPreferredPort)" }
            }
            if store.mcpRunning, let port = store.mcpPort {
                LabeledContent("Discovery file") {
                    Text(store.mcpDiscoveryURL.path)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                if let token = store.mcpToken {
                    VStack(alignment: .leading, spacing: 6) {
                        Picker("Connect command", selection: $client) {
                            ForEach(MCPConnectSnippets.Client.allCases) { c in
                                Text(c.rawValue).tag(c)
                            }
                        }
                        .pickerStyle(.menu)
                        Text(MCPConnectSnippets.snippet(for: client, port: port, token: token))
                            .font(.system(size: 11, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(
                                MCPConnectSnippets.snippet(for: client, port: port, token: token),
                                forType: .string)
                            copied = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                                copied = false
                            }
                        } label: {
                            Label(copied ? "Copied" : "Copy connect command",
                                  systemImage: copied ? "checkmark" : "doc.on.doc")
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
        } header: {
            Text("MCP")
        } footer: {
            Text("Lets local AI agents (Claude Code, Codex, etc.) read mail, manage drafts, set thread summaries, and edit VIPs over 127.0.0.1. Off by default; the bearer token lives in your Keychain and is not written to mcp.json. A fixed port keeps agent configs valid across relaunches — set 0 for a random port each launch.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    /// Persist the port field (restarts the server if running). Non-numeric
    /// input reverts to the stored value.
    private func applyPort() {
        guard let n = Int(portText.trimmingCharacters(in: .whitespaces)), (0...65535).contains(n) else {
            portText = "\(store.mcpPreferredPort)"
            return
        }
        store.mcpPreferredPort = n
        portText = "\(store.mcpPreferredPort)"
    }
}

/// Settings → Appearance → Accent color: the system colour well, the
/// label palette's swatches and "Default". Writes the preference only; the
/// window roots provide it (`mailAccentRoot`).
struct AccentColorSetting: View {
    @AppStorage(AccentPreference.storageKey) private var raw = ""
    @Environment(\.colorScheme) private var colorScheme
    /// A colour-well pick not yet written: dragging in the colour panel
    /// sends a pick per tick, and every window re-renders on each write.
    @State private var pending: String?

    /// How long a colour-well pick settles before it is saved.
    private static let settle: Duration = .milliseconds(200)

    var body: some View {
        let custom = AccentPreference.custom(raw: pending ?? raw)
        // What the well shows: the custom colour, or the default blue.
        let shown = custom ?? AccentPalette.defaultAccent(.init(colorScheme))
        HStack {
            Text("Accent color")
            Spacer()
            Text(custom == nil ? "Default" : shown.hexString)
                .font(.system(size: 11).monospaced())
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("accentColorValue")
            ColorPicker("Accent color", selection: Binding(
                get: { Color(shown) },
                set: { color in
                    // Opening the well echoes the shown colour back: that
                    // must not turn Default into a pick of the blue.
                    if let hex = PickedColor.pickedHex(color, shown: shown.hexString) {
                        pending = AccentPreference.storedValue(hex)
                    }
                }
            ), supportsOpacity: false)
            .labelsHidden()
            .accessibilityIdentifier("accentColorPicker")
        }
        .task(id: pending) {
            guard let pick = pending else { return }
            try? await Task.sleep(for: Self.settle)
            guard !Task.isCancelled else { return }
            save(pick)
        }
        // The shared colour panel would otherwise stay open, still bound
        // to this row, after the pane or the window goes away. A pick still
        // settling is saved first.
        .onDisappear {
            if let pick = pending { save(pick) }
            PickedColor.closeSharedPanel()
        }
        HStack(spacing: 5) {
            ForEach(AccentPreference.presets, id: \.hex) { swatch in
                ColorSwatch(name: swatch.name, hex: swatch.hex,
                            selected: custom != nil
                                && custom?.hexString == LabelRGB.normalizedHex(swatch.hex),
                            accessibilityID: "accentSwatch.\(swatch.name)") {
                    save(AccentPreference.storedValue(swatch.hex))
                }
            }
            Spacer(minLength: 4)
            Button("Default") { save("") }
                .controlSize(.small)
                .disabled(custom == nil)
                .help("Use DreaMail's blue and the system selection colour")
                .accessibilityLabel("Default accent color")
                .accessibilityIdentifier("accentColorDefault")
        }
    }

    private func save(_ value: String) {
        pending = nil
        raw = value
    }
}
