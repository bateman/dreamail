import Foundation

/// The sidebar view (folder, label, saved view) each account was last on, so
/// switching accounts comes back to where that account was left, as Gmail
/// does with one tab per account. The all-accounts view keeps its own.
///
/// In memory only, like the selected view itself (a launch starts on the
/// Inbox). Pure and hostless-tested (`SidebarSelectionMemoryTests`);
/// `MailStore.setActiveAccount` applies it.
struct SidebarSelectionMemory {
    typealias Scope = SidebarSystemOrder.Scope

    private(set) var views: [Scope: MailboxView] = [:]
    /// The thread selected in that view when the scope was left. Only an
    /// entry of `views` may have one (see `pruneThreads`).
    private(set) var threadIds: [Scope: String] = [:]

    static func scope(_ account: String?) -> Scope {
        account.map(Scope.account) ?? .all
    }

    /// Records `view` as the one `account` (nil = all accounts) is on.
    mutating func remember(_ view: MailboxView, for account: String?, threadId: String? = nil) {
        views[Self.scope(account)] = view
        threadIds[Self.scope(account)] = threadId
    }

    /// The thread to select again on returning to `account`, only if the view
    /// being shown is the one it was selected in. The caller still checks
    /// that the thread is in the reloaded list.
    func threadId(for account: String?, in view: MailboxView) -> String? {
        let scope = Self.scope(account)
        guard views[scope] == view else { return nil }
        return threadIds[scope]
    }

    private mutating func pruneThreads() {
        threadIds = threadIds.filter { views[$0.key] != nil }
    }

    /// The view to show on switching to `account`: the one it was left on,
    /// the Inbox the first time, or the Inbox when that view is gone (label
    /// deleted, saved view removed or hidden, account removed). `resolve`
    /// gives a remembered view as it is now (a renamed label or saved view
    /// under its current name), or nil when it is gone.
    func view(for account: String?, resolve: (MailboxView) -> MailboxView?) -> MailboxView {
        views[Self.scope(account)].flatMap(resolve) ?? .inbox
    }

    /// A removed account leaves memory (DEC-019): its own entry, and every
    /// entry of another scope that shows one of its views (its inbox, a
    /// label, or a saved view of it: `savedViewIds`).
    mutating func forget(account: String, savedViewIds: Set<Int64> = []) {
        views[.account(account)] = nil
        views = views.filter { _, view in
            switch view {
            case .account(let owner), .label(let owner, _, _): return owner != account
            case .saved(let id, _): return !savedViewIds.contains(id)
            default: return true
            }
        }
        pruneThreads()
    }

    /// Labels and saved views removed from the app leave memory too.
    mutating func forget(labels: [LabelRow], savedViewIds: Set<Int64>) {
        views = views.filter { _, view in
            switch view {
            case .label(let owner, let labelId, _):
                return !labels.contains { $0.accountId == owner && $0.gmailLabelId == labelId }
            case .saved(let id, _): return !savedViewIds.contains(id)
            default: return true
            }
        }
        pruneThreads()
    }

    mutating func forgetAll() {
        views.removeAll()
        threadIds.removeAll()
    }
}
