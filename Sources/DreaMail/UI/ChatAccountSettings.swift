import SwiftUI

/// Settings → Accounts, one account: connect or disconnect Google Chat
/// (PR 1). Once connected, only two numbers are shown: conversations and
/// unread ones; no name or content. Shown only when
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
                    HStack(alignment: .firstTextBaseline) {
                        Text(countsText)
                            .font(.caption).foregroundStyle(.secondary)
                            .accessibilityIdentifier("settings.chat.counts")
                        Spacer()
                        Button("Count Again") { Task { await chat.count(accountId: accountId) } }
                            .disabled(chat.counts[accountId] == .counting)
                            .accessibilityIdentifier("settings.chat.count")
                    }
                }
            }
            .task(id: accountId) { chat.load(accountId: accountId) }
            .confirmationDialog("Disconnect Google Chat?", isPresented: $confirmingDisconnect) {
                Button("Disconnect \(accountId)", role: .destructive) {
                    Task { await store.disconnectChat(accountId: accountId) }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("DreaMail no longer uses Google Chat for this account. To remove its access, open your Google Account's third-party access page. Mail is not affected.")
            }
        }
    }

    private var countsText: String {
        switch chat.counts[accountId] {
        case nil: return "Choose Count Again to count your conversations."
        case .counting?: return "Counting conversations…"
        case .failed(let message)?: return message
        case .counted(let counts)?:
            let conversations = counts.conversations == 1 ? "1 conversation" : "\(counts.conversations) conversations"
            guard let unread = counts.unread else { return conversations + " (unread not allowed)" }
            return "\(conversations), \(unread) unread"
        }
    }

    @ViewBuilder
    private func statusBadge(_ status: ChatAccountStatus) -> some View {
        switch status {
        case .off, .notOffered:
            EmptyView()
        case .notConnected:
            Text("Not connected").font(.caption).foregroundStyle(.secondary)
        case .connected:
            Text("Connected").font(.caption).foregroundStyle(.secondary)
        case .needsConsent:
            Label("Needs permission again", systemImage: "exclamationmark.triangle.fill")
                .labelStyle(.titleAndIcon)
                .font(.caption)
                .foregroundStyle(.orange)
                .help("Google no longer accepts this account's Chat access (revoked or expired). Reconnect to use it again.")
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
        case .connected, .unavailable:
            Button("Disconnect", role: .destructive) { confirmingDisconnect = true }
                .disabled(busy)
                .accessibilityIdentifier("settings.chat.disconnect")
        case .needsConsent:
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
