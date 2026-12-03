import SwiftUI
import AppKit

/// Settings ▸ Accounts: whether macOS allows DreaMail's notifications and
/// when this account's last new-mail notification was handed to it, so a
/// missing notification can be told apart from a refused one. States, times
/// and error codes only, never mail content.
struct MailNotificationStatusRow: View {
    @Environment(MailStore.self) private var store
    let accountId: String
    @State private var authorization: NotificationAuthorization?

    var body: some View {
        let last = MailNotificationPost.summary(store.lastMailNotification[accountId]) {
            $0.formatted(date: .abbreviated, time: .shortened)
        }
        VStack(alignment: .leading, spacing: 2) {
            Text("Notifications: \(authorization?.label ?? "…") · Last mail notification: \(last)")
                .font(.caption).foregroundStyle(.secondary)
                .accessibilityIdentifier("settings.account.notificationStatus.\(accountId)")
            if let authorization, authorization != .allowed(alerts: true) {
                Button("Open Notification Settings…") { Notifier.openNotificationSettings() }
                    .controlSize(.small)
            }
        }
        .task { authorization = await Notifier.authorization() }
        .onReceive(NotificationCenter.default.publisher(
            for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { authorization = await Notifier.authorization() }
        }
    }
}
