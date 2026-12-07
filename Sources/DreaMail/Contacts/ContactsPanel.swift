import Foundation
import Observation

/// One row of the Contacts panel: a name and an address of a cached Google
/// contact (DEC-145, read-only).
struct ContactsPanelRow: Identifiable, Equatable, Sendable {
    var id: String { accountId + "|" + email }
    let accountId: String
    let name: String
    let email: String
    let starred: Bool
    /// The name, or the address of a contact without one.
    var title: String { name.isEmpty ? email : name }
}

/// The panel's sections, built from the cache. Pure.
enum ContactsPanelModel {
    struct Sections: Equatable {
        var saved: [ContactsPanelRow] = []
        var other: [ContactsPanelRow] = []
        var isEmpty: Bool { saved.isEmpty && other.isEmpty }
    }

    /// "Contacts" and "Other contacts" for `accounts`, from lists already in
    /// `order` (`ContactsStore.contacts` sorts them once). An address shows
    /// once: a saved contact hides the same address among the others.
    /// Filtering is a substring match on name and address, ignoring case and
    /// diacritics.
    static func sections(saved: [PeopleContact], other: [PeopleContact], accounts: Set<String>,
                         matching query: String) -> Sections {
        let q = PeopleContact.fold(query.trimmingCharacters(in: .whitespaces))
        func rows(_ contacts: [PeopleContact], skipping seen: inout Set<String>) -> [ContactsPanelRow] {
            contacts.filter { accounts.contains($0.accountId) && matches($0, q) }
                .compactMap { contact in
                    guard seen.insert(contact.email.lowercased()).inserted else { return nil }
                    return ContactsPanelRow(accountId: contact.accountId, name: contact.name,
                                            email: contact.email, starred: contact.starred)
                }
        }
        var seen = Set<String>()
        let savedRows = rows(saved, skipping: &seen)
        return Sections(saved: savedRows, other: rows(other, skipping: &seen))
    }

    private static func matches(_ contact: PeopleContact, _ q: String) -> Bool {
        q.isEmpty || contact.searchKey.contains(q)
    }

    /// Starred, then named before unnamed, by name, by address.
    static func order(_ a: PeopleContact, _ b: PeopleContact) -> Bool {
        if a.starred != b.starred { return a.starred }
        if a.name.isEmpty != b.name.isEmpty { return !a.name.isEmpty }
        let byName = a.name.localizedStandardCompare(b.name)
        if byName != .orderedSame { return byName == .orderedAscending }
        return a.email < b.email
    }

    /// What the empty panel says for `accounts` instead of "No contacts": a
    /// missing permission or the last sync's failure, else the first sync
    /// running. Prefixed with the account when the scope has several.
    static func emptyNotice(accounts: [String], status: (String) -> ContactsAccountStatus,
                            syncing: Set<String>, errors: [String: String]) -> String? {
        let lines = accounts.compactMap { id -> String? in
            let line = status(id) == .needsConsent ? needsConsentNotice : errors[id]
            return line.map { accounts.count > 1 ? "\(id): \($0)" : $0 }
        }
        if !lines.isEmpty { return lines.joined(separator: "\n") }
        return accounts.contains(where: syncing.contains) ? "Syncing contacts…" : nil
    }

    static let needsConsentNotice = "Google no longer gives DreaMail access to your contacts. Reconnect and allow Contacts."

    /// What the panel offers without a consent: nothing while an account in
    /// scope is connected; else the first account without one.
    static func connectTarget(accounts: [String], status: (String) -> ContactsAccountStatus) -> String? {
        guard !accounts.contains(where: { status($0) == .connected }) else { return nil }
        return accounts.first { status($0) == .notConnected }
    }
}

/// The Contacts panel's state: shown or not, the search text and whether the
/// search field has the focus (Esc acts only from inside the panel).
@MainActor
@Observable
final class ContactsPanelShell {
    static let shared = ContactsPanelShell()

    var panelShown = false {
        didSet { if !panelShown { query = ""; hasFocus = false } }
    }
    var query = ""
    var hasFocus = false

    /// The rail button and ⌥⌘P: one card at a time in the Chat card's place.
    func toggle() {
        panelShown.toggle()
        if panelShown { ChatShell.shared.panelShown = false }
    }

    /// Esc: clears the search first, then closes. True when it was handled.
    func escape() -> Bool {
        guard panelShown, hasFocus else { return false }
        if query.isEmpty { panelShown = false } else { query = "" }
        return true
    }
}
