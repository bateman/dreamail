import Foundation

/// One address of a Google contact, as completion uses it.
struct PeopleContact: Equatable, Sendable {
    var name: String
    var email: String
    var source: ContactSource
    var starred: Bool
}

/// Completion over every source (DEC-145): saved contacts first (starred
/// ones, then those the user mails most), then mined mail by weight, then
/// Google's "Other contacts". Gmail does not publish its formula. Matching
/// is the substring match on name and address of `ContactMiner`. Pure.
enum ContactSuggestions {
    static func suggestions(saved: [PeopleContact], mined: [ContactMiner.Contact],
                            other: [PeopleContact], matching query: String,
                            excluding ownAddresses: Set<String> = [],
                            limit: Int = 6) -> [ContactMiner.Contact] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty, limit > 0 else { return [] }
        func matches(_ name: String, _ email: String) -> Bool {
            email.contains(q) || (!name.isEmpty && name.lowercased().contains(q))
        }
        let minedMatches = mined.filter { matches($0.name, $0.email) }
        let weights = Dictionary(minedMatches.map { ($0.email, $0.weight) }, uniquingKeysWith: max)
        let savedMatches = saved.filter { matches($0.name, $0.email) }.sorted {
            let a = (s: $0.starred ? 1 : 0, w: weights[$0.email] ?? 0)
            let b = (s: $1.starred ? 1 : 0, w: weights[$1.email] ?? 0)
            return a.s != b.s ? a.s > b.s : a.w != b.w ? a.w > b.w : $0.name < $1.name
        }
        let ordered = savedMatches.map { ContactMiner.Contact(name: $0.name, email: $0.email,
                                                              weight: weights[$0.email] ?? 0) }
            + minedMatches
            + other.filter { matches($0.name, $0.email) }
                .map { ContactMiner.Contact(name: $0.name, email: $0.email, weight: 0) }
        var seen = ownAddresses
        var out: [ContactMiner.Contact] = []
        for contact in ordered where seen.insert(contact.email).inserted {
            out.append(contact)
            if out.count == limit { break }
        }
        return out
    }
}
