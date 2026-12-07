import AppKit
import Foundation

/// The Google Chat actions of Settings → Accounts and the Chat polling
/// (behind `ChatFeatures`). Each goes through `ChatIntegration`, the Chat
/// folder's only door. Nothing is logged.
extension MailStore {
    /// Whether any Chat UI is shown: the build switch on, and a real
    /// account (the demo inbox has no Google account behind it).
    var chatUIEnabled: Bool {
        ChatFeatures.isEnabled && !demoMode
    }

    func connectChat(accountId: String) async {
        guard chatUIEnabled else { return }
        do {
            if try await ChatIntegration.shared.connect(accountId: accountId) {
                showNotice("Google Chat connected for \(accountId)")
            }
        } catch {
            lastError = ChatIntegration.message(for: error)
        }
    }

    func disconnectChat(accountId: String) async {
        guard chatUIEnabled else { return }
        do {
            try await ChatIntegration.shared.disconnect(accountId: accountId)
            showNotice("Google Chat disconnected for \(accountId)")
        } catch {
            lastError = ChatIntegration.message(for: error)
        }
    }

    /// Starts Chat's polling (§9.2), once, with the mail polling: it reads
    /// the panel's state, the app's and the connection's at each tick.
    /// Opening Chat, the app becoming active and waking the Mac poll at
    /// once.
    func startChatSync() {
        guard chatUIEnabled else { return }
        // Created now, not at the first poll: its scheduled messages' timer.
        _ = ChatShell.shared
        let chat = ChatIntegration.shared
        chat.startSync { [weak self] in
            let shell = ChatShell.shared
            return ChatPollContext(
                accountIds: self?.accounts.map(\.id).filter(ChatFeatures.isOffered(accountId:)) ?? [],
                panelShown: shell.panelVisible, openSpace: shell.openSpace,
                // Frontmost and on screen: a minimized or covered window, or
                // the display asleep, stops the open conversation's 3 s reads.
                appActive: (NSApp?.isActive ?? true)
                    && (shell.panelWindow?.occlusionState.contains(.visible)
                        ?? NSApp?.occlusionState.contains(.visible) ?? true),
                lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled,
                offline: self?.isOffline ?? true)
        }
        activityObservers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { _ in
            Task { @MainActor in ChatIntegration.shared.pollNow(); ChatShell.shared.markSeen() }
        })
        activityObservers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { _ in
            Task { @MainActor in ChatIntegration.shared.pollNow() }
        })
    }

    /// Account removal: the integration's memory of the account goes with
    /// it (DEC-019). The Keychain token goes with the purge.
    func forgetChat(accountId: String) {
        guard ChatFeatures.isEnabled else { return }
        Task { await ChatIntegration.shared.forget(accountId: accountId) }
    }
}
