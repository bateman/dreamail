import Foundation

/// The search a label chip in the reading pane runs when its name is
/// clicked, as Gmail web does: Gmail fills the search field with
/// `label:<name>`, the name lowercased and with "/" and spaces turned into
/// "-" ("Projects/Alpha Beta" → `label:projects-alpha-beta`). System chips
/// search by their own operator (`in:inbox`, `is:important`,
/// `category:updates`). `SearchThreadQuery` resolves the token back with
/// `token(_:)` on both sides.
enum LabelChipSearch {
    /// Gmail's search spelling of a label name: lowercased, every "/",
    /// whitespace character, double quote, parenthesis and brace turned
    /// into "-". The quote, parentheses and braces are not Gmail's rule:
    /// they keep the token one search term whatever the name holds (they
    /// open a quoted span or a group in `SearchQuery`).
    static func token(_ name: String) -> String {
        String(name.lowercased().map { ch in
            ch == "/" || "\"(){}".contains(ch) || ch.isWhitespace ? "-" : ch
        })
    }

    /// Gmail's search operator value for its categories, by label id.
    static let categoryNames: [String: String] = [
        "CATEGORY_PERSONAL": "primary",
        "CATEGORY_SOCIAL": "social",
        "CATEGORY_PROMOTIONS": "promotions",
        "CATEGORY_UPDATES": "updates",
        "CATEGORY_FORUMS": "forums",
    ]

    /// The ids Gmail's system names (`in:inbox`, `is:important`,
    /// `label:starred`, `in:sent`, `in:drafts`, `category:`) put in a
    /// `SearchTerm.label`, matched as system labels, never by name.
    static let systemLabelIds: Set<String> =
        Set(categoryNames.keys).union(["INBOX", "IMPORTANT", "STARRED", "SENT", "DRAFT"])

    /// The query for the chip of `labelId`, shown as `name`.
    static func query(labelId: String, name: String) -> String {
        switch labelId {
        case "INBOX": return "in:inbox"
        case "IMPORTANT": return "is:important"
        default:
            if let category = categoryNames[labelId] { return "category:\(category)" }
            return "label:\(token(name))"
        }
    }

    /// The chip name's tooltip (Gmail's wording).
    static func help(name: String) -> String {
        "Search for all messages with label \(name)"
    }
}
