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

    static func scope(_ account: String?) -> Scope {
        account.map(Scope.account) ?? .all
    }

    /// Records `view` as the one `account` (nil = all accounts) is on.
    mutating func remember(_ view: MailboxView, for account: String?) {
        views[Self.scope(account)] = view
    }

    /// The view to show on switching to `account`: the one it was left on,
    /// the Inbox the first time, or the Inbox when that view is gone (label
    /// deleted, saved view removed or hidden, account removed): `exists`
    /// says which views still are.
    func view(for account: String?, exists: (MailboxView) -> Bool) -> MailboxView {
        guard let view = views[Self.scope(account)], exists(view) else { return .inbox }
        return view
    }

    /// A removed account leaves memory (DEC-019); views of all accounts
    /// that pointed at it fall back to the Inbox through `exists`.
    mutating func forget(account: String) {
        views[.account(account)] = nil
    }

    mutating func forgetAll() {
        views.removeAll()
    }
}
