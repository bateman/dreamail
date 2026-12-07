import SwiftUI

/// Settings → Accounts, one account: connect or disconnect Google Contacts
/// (DEC-145). Connected, address suggestions add the account's saved
/// contacts and "Other contacts".
struct ContactsAccountSettings: View {
    @Environment(MailStore.self) private var store
    let accountId: String
    @State private var confirmingDisconnect = false

    /// The demo's own integration in the demo inbox, as the panel.
    private var contacts: ContactsIntegration { store.peopleContacts }

    var body: some View {
        let status = contacts.status(for: accountId)
        let busy = contacts.connecting.contains(accountId)
        HStack {
            Label("Google Contacts", systemImage: "person.2")
            switch status {
            case .notConnected:
                Text("Not connected").font(.caption).foregroundStyle(.secondary)
            case .connected:
                if let failure = contacts.syncErrors[accountId] {
                    // The last sync stored nothing new: say why, in plain words.
                    Label(failure, systemImage: "exclamationmark.triangle.fill")
                        .labelStyle(.titleAndIcon)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .lineLimit(3)
                        .help(failure)
                        .accessibilityIdentifier("settings.contacts.syncError")
                } else {
                    Text(contacts.syncing.contains(accountId) ? "Syncing…" : "Connected")
                        .font(.caption).foregroundStyle(.secondary)
                }
            case .needsConsent:
                Label("Reconnect and allow Contacts", systemImage: "exclamationmark.triangle.fill")
                    .labelStyle(.titleAndIcon)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .help(ContactsPanelModel.needsConsentNotice)
                    .accessibilityLabel("Google Contacts needs your permission again")
            }
            Spacer()
            if status != .connected {
                Button(busy ? "Connecting…" : (status == .notConnected ? "Connect…" : "Reconnect…")) {
                    Task { await store.connectContacts(accountId: accountId) }
                }
                .disabled(busy)
                .help("Suggest your saved Google contacts and \"Other contacts\" when you type an address.")
                .accessibilityIdentifier("settings.contacts.connect")
            }
            if status != .notConnected {
                Button("Disconnect", role: .destructive) { confirmingDisconnect = true }
                    .disabled(busy)
            }
        }
        .confirmationDialog("Disconnect Google Contacts?", isPresented: $confirmingDisconnect) {
            Button("Disconnect \(accountId)", role: .destructive) {
                Task { await store.disconnectContacts(accountId: accountId) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("DreaMail forgets the Contacts sign-in and the contacts it copied for this account. Mail is not affected.")
        }
    }
}
