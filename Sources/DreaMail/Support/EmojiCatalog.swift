import Foundation

/// The emoji of the in-app picker behind the reaction picker's "+"
/// (DEC-139), as Gmail's own picker: grouped by category with Gmail's
/// headings, searchable by name. The list is `EmojiCatalog+Data.swift`,
/// generated from Unicode's emoji-test.txt (`scripts/gen_emoji_catalog.py`).
enum EmojiCatalog {
    struct Emoji: Hashable, Identifiable {
        var id: String { emoji }
        let emoji: String
        /// The CLDR name, e.g. "face with open mouth".
        let name: String
    }

    struct Group: Identifiable {
        var id: String { title }
        let title: String
        let emoji: [Emoji]
    }

    /// Gmail's quick reactions in the picker, in a fixed order: Gmail's
    /// help documents no ordering by recent use. The "+" after them opens
    /// the full grid for any other.
    static let quickReactions = ["👍", "❤️", "🎉", "😂", "😮", "🙏"]

    static let groupTitles = ["Smileys & People", "Animals & Nature", "Food & Drink", "Activity",
                              "Travel & Places", "Objects", "Symbols", "Flags"]

    static let groups: [Group] = parse(data)

    static func parse(_ text: String) -> [Group] {
        var byGroup = Array(repeating: [Emoji](), count: groupTitles.count)
        for line in text.split(separator: "\n") {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count == 3, let index = Int(fields[0]), byGroup.indices.contains(index) else { continue }
            byGroup[index].append(Emoji(emoji: String(fields[1]), name: String(fields[2])))
        }
        return zip(groupTitles, byGroup).map { Group(title: $0, emoji: $1) }
    }

    /// The emoji whose name holds every word of `query`, ignoring case and
    /// accents, in catalog order. Empty for an empty query.
    static func search(_ query: String) -> [Emoji] {
        let words = fold(query).split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return [] }
        return groups.flatMap(\.emoji).filter { emoji in
            let name = fold(emoji.name)
            return words.allSatisfy { name.contains($0) }
        }
    }

    /// Case and accents ignored; the names' ’ matches a typed '.
    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: "\u{2019}", with: "'")
    }
}
