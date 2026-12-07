import SwiftUI

/// The Contacts button in the account rail, above Chat: opens and closes the
/// Contacts panel. Drawn as the gear and the Chat button are.
struct ContactsRailButton: View {
    private var shell: ContactsPanelShell { .shared }

    var body: some View {
        Button {
            shell.panelShown.toggle()
            // One card at a time in the Chat card's place.
            if shell.panelShown { ChatShell.shared.panelShown = false }
        } label: {
            Image(systemName: "person.2")
                .font(.system(size: 18))
                .foregroundStyle(AccountRailPalette.glyph)
                .frame(width: AccountRail.avatarSize, height: AccountRail.avatarSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Contacts")
        .accessibilityLabel("Contacts")
        .accessibilityAddTraits(shell.panelShown ? .isSelected : [])
        .accessibilityIdentifier("accountRail.contacts")
    }
}

/// The Contacts panel: a card placed like the Chat card (`ChatPanelLayout`),
/// a search field and the saved and other contacts of the rail's scope.
/// Read-only; a row starts a new message to the address, as Google
/// Contacts' email button does.
struct ContactsPanelView: View {
    @Environment(MailStore.self) private var store
    @Bindable var shell: ContactsPanelShell
    let frame: ChatPanelLayout.Frame
    /// The collapsed bar's click: makes room, then the card shows again.
    let onExpand: () -> Void
    @FocusState private var searchFocused: Bool
    @FocusState private var focusedRow: String?

    var body: some View {
        if frame.collapsed { collapsedBar } else { card }
    }

    private var collapsedBar: some View {
        Button(action: onExpand) {
            HStack(spacing: 8) {
                Text("Contacts").font(.headline)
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
        .help("Open Contacts")
        .accessibilityLabel("Contacts")
        .accessibilityHint("Opens the Contacts panel")
        .accessibilityIdentifier("contactsPanel.bar")
    }

    private var card: some View {
        let people = store.peopleContacts
        let accounts = ChatPanelView.scoped(store.activeAccountId, store.accounts.map(\.id))
        let target = ContactsPanelModel.connectTarget(accounts: accounts) { people.status(for: $0) }
        let sections = ContactsPanelModel.sections(saved: people.saved, other: people.other,
                                                   accounts: Set(accounts), matching: shell.query)
        return VStack(spacing: 0) {
            header
            Divider()
            if let target {
                connectState(target, busy: people.connecting.contains(target))
            } else {
                TextField("Search contacts", text: $shell.query)
                    .textFieldStyle(.roundedBorder)
                    .focused($searchFocused)
                    .padding(10)
                    .accessibilityIdentifier("contactsPanel.search")
                list(sections, accounts: accounts)
            }
        }
        .frame(width: frame.width, height: frame.height)
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: PMRadius.lg))
        .pmCardElevation(cornerRadius: PMRadius.lg, intense: true)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("contactsPanel")
        .onAppear { searchFocused = true }
        .onChange(of: searchFocused) { _, _ in shell.hasFocus = searchFocused || focusedRow != nil }
        .onChange(of: focusedRow) { _, _ in shell.hasFocus = searchFocused || focusedRow != nil }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("Contacts").font(.headline)
            Spacer(minLength: 0)
            Button { shell.panelShown = false } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Close")
            .pmHitTarget()
            .accessibilityLabel("Close")
            .accessibilityIdentifier("contactsPanel.close")
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
    }

    private func connectState(_ accountId: String, busy: Bool) -> some View {
        VStack(spacing: 12) {
            Text("Connect Google Contacts to see your saved contacts and other contacts here.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button(busy ? "Connecting…" : "Connect contacts") {
                Task { await store.connectContacts(accountId: accountId) }
            }
            .disabled(busy)
            .help("Connect Google Contacts for \(accountId)")
            .accessibilityIdentifier("contactsPanel.connect")
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("contactsPanel.empty")
        // No search field here: the panel itself owns Esc.
        .onAppear { shell.hasFocus = true }
        .onDisappear { shell.hasFocus = false }
    }

    @ViewBuilder
    private func list(_ sections: ContactsPanelModel.Sections, accounts: [String]) -> some View {
        let people = store.peopleContacts
        if sections.isEmpty, shell.query.isEmpty,
           let notice = ContactsPanelModel.emptyNotice(accounts: accounts, status: { people.status(for: $0) },
                                                       syncing: people.syncing, errors: people.syncErrors) {
            VStack(spacing: 12) {
                Text(notice)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("contactsPanel.notice")
                if let reconnect = accounts.first(where: { people.status(for: $0) == .needsConsent }) {
                    let busy = people.connecting.contains(reconnect)
                    Button(busy ? "Connecting…" : "Reconnect contacts") {
                        Task { await store.connectContacts(accountId: reconnect) }
                    }
                    .disabled(busy)
                    .help("Connect Google Contacts again for \(reconnect)")
                    .accessibilityIdentifier("contactsPanel.reconnect")
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if sections.isEmpty {
            Text(shell.query.isEmpty ? "No contacts" : "No matches")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("contactsPanel.noMatches")
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    section("Contacts", sections.saved)
                    section("Other contacts", sections.other)
                }
            }
            .accessibilityIdentifier("contactsPanel.list")
        }
    }

    @ViewBuilder
    private func section(_ title: String, _ rows: [ContactsPanelRow]) -> some View {
        if !rows.isEmpty {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 4)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("contactsPanel.section." + title)
            ForEach(rows) { row in
                Button {
                    store.openCompose(.init(replyTo: nil, prefillTo: row.email))
                } label: {
                    HStack(spacing: 10) {
                        AccountAvatarView(name: row.title, key: row.email, size: 28,
                                          photo: store.peopleContacts.photos.photo(email: row.email),
                                          decorative: true)
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 4) {
                                Text(row.title).lineLimit(1)
                                if row.starred {
                                    Image(systemName: "star.fill").font(.system(size: 9))
                                        .foregroundStyle(.yellow).accessibilityHidden(true)
                                }
                            }
                            if !row.name.isEmpty {
                                Text(row.email).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 5)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focused($focusedRow, equals: row.id)
                .help("New message to \(row.email)")
                .accessibilityLabel(row.name.isEmpty ? row.email : "\(row.name), \(row.email)")
                .accessibilityHint("Writes a new message to this address")
                .accessibilityIdentifier("contactsPanel.row." + row.email)
            }
        }
    }
}
