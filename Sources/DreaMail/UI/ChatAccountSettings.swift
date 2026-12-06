import SwiftUI

/// Settings → Accounts, one account: connect or disconnect Google Chat.
/// Once connected, one line from the cache the polling keeps: "29
/// conversations, 2 unread"; no name or content. No manual refresh: Chat
/// is read on its own, as in Gmail. Shown only when
/// `MailStore.chatUIEnabled`, and only for personal Gmail accounts.
struct ChatAccountSettings: View {
    @Environment(MailStore.self) private var store
    let accountId: String
    @State private var confirmingDisconnect = false

    private var chat: ChatIntegration { .shared }

    var body: some View {
        let status = chat.status(for: accountId)
        if status != .off, status != .notOffered {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label("Google Chat", systemImage: "bubble.left.and.bubble.right")
                    statusBadge(status)
                    Spacer()
                    buttons(status)
                }
                if status == .connected {
                    Text(chat.summary(accountId: accountId) ?? "Reading your conversations…")
                        .font(.caption).foregroundStyle(.secondary)
                        .accessibilityIdentifier("settings.chat.counts")
                }
            }
            .task(id: accountId) { chat.load(accountId: accountId) }
            .confirmationDialog("Disconnect Google Chat?", isPresented: $confirmingDisconnect) {
                Button("Disconnect \(accountId)", role: .destructive) {
                    Task { await store.disconnectChat(accountId: accountId) }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("DreaMail forgets the Chat sign-in and the conversations saved on this Mac for this account. Mail is not affected.")
            }
        }
    }

    @ViewBuilder
    private func statusBadge(_ status: ChatAccountStatus) -> some View {
        switch status {
        case .off, .notOffered:
            EmptyView()
        case .notConnected:
            Text("Not connected").font(.caption).foregroundStyle(.secondary)
        case .connected where chat.needsWriteScopes(accountId):
            Label("Needs new permissions", systemImage: "exclamationmark.triangle.fill")
                .labelStyle(.titleAndIcon)
                .font(.caption)
                .foregroundStyle(.orange)
                .help("Sending, reacting, and editing or deleting your messages need more permissions than this connection gave. Reading goes on; reconnect to give them.")
        case .connected:
            Text("Connected").font(.caption).foregroundStyle(.secondary)
        case .needsConsent:
            Label("Needs permission again", systemImage: "exclamationmark.triangle.fill")
                .labelStyle(.titleAndIcon)
                .font(.caption)
                .foregroundStyle(.orange)
                .help("Google no longer accepts this account's Chat access (revoked or expired). Reconnect to use it again.")
        case .needsUpgrade:
            Label("Needs new permissions", systemImage: "exclamationmark.triangle.fill")
                .labelStyle(.titleAndIcon)
                .font(.caption)
                .foregroundStyle(.orange)
                .help("DreaMail now shows your conversations, which needs more permissions than this connection gave. Reconnect to give them.")
        case .unavailable(let reason):
            Label("Not available", systemImage: "exclamationmark.triangle.fill")
                .labelStyle(.titleAndIcon)
                .font(.caption)
                .foregroundStyle(.orange)
                .help(ChatError.http(403, reason: reason).localizedDescription)
        }
    }

    @ViewBuilder
    private func buttons(_ status: ChatAccountStatus) -> some View {
        let busy = chat.connecting.contains(accountId)
        switch status {
        case .off, .notOffered:
            EmptyView()
        case .notConnected:
            Button(busy ? "Connecting…" : "Connect Google Chat…") {
                Task { await store.connectChat(accountId: accountId) }
            }
            .disabled(busy)
            .accessibilityIdentifier("settings.chat.connect")
        case .connected where chat.needsWriteScopes(accountId):
            Button(busy ? "Connecting…" : "Reconnect…") {
                Task { await store.connectChat(accountId: accountId) }
            }
            .disabled(busy)
            .accessibilityIdentifier("settings.chat.reconnect")
            Button("Disconnect", role: .destructive) { confirmingDisconnect = true }
                .disabled(busy)
        case .connected, .unavailable:
            Button("Disconnect", role: .destructive) { confirmingDisconnect = true }
                .disabled(busy)
                .accessibilityIdentifier("settings.chat.disconnect")
        case .needsConsent, .needsUpgrade:
            Button(busy ? "Connecting…" : "Reconnect…") {
                Task { await store.connectChat(accountId: accountId) }
            }
            .disabled(busy)
            .accessibilityIdentifier("settings.chat.reconnect")
            Button("Disconnect", role: .destructive) { confirmingDisconnect = true }
                .disabled(busy)
        }
    }
}
