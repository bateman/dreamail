import Foundation

/// The Google Chat actions of Settings → Accounts (PR 1, behind
/// `ChatFeatures`). Each goes through `ChatIntegration`, the Chat folder's
/// only door. Nothing is logged.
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

    /// Account removal: the integration's memory of the account goes with
    /// it (DEC-019). The Keychain token goes with the purge.
    func forgetChat(accountId: String) {
        guard ChatFeatures.isEnabled else { return }
        Task { await ChatIntegration.shared.forget(accountId: accountId) }
    }
}
