import Foundation

/// One emoji under a message: how many reacted with it, and whether the
/// user is one of them.
struct ChatReaction: Codable, Equatable, Sendable {
    let emoji: String
    var count: Int
    /// Not stored: Google's counts never say it (`emojiReactionSummaries`).
    var mine = false

    private enum CodingKeys: String, CodingKey { case emoji, count }
}

/// Reactions under Chat messages, as Google Chat on the web (DEC-142): the
/// pure rules, for the panel and the tests.
enum ChatReactions {
    /// The hover bar's quick reactions before the user has reacted with
    /// anything here.
    static let defaults = ["👍", "❤️", "😂"]
    static let quickCount = 3

    /// The user's most used emoji first (ties in a fixed order), then the
    /// defaults, three in all.
    static func quick(usage: [String: Int]) -> [String] {
        let used = usage.filter { $0.value > 0 && isEmoji($0.key) }
            .sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map(\.key)
        return Array((used + defaults.filter { !used.contains($0) }).prefix(quickCount))
    }

    /// One emoji, as a reaction takes it: a single character with at least
    /// one non-ASCII scalar, and no quote, backslash or control character
    /// (it goes between quotes in a list filter).
    static func isEmoji(_ text: String) -> Bool {
        text.count == 1 && text.unicodeScalars.count <= 16
            && text.unicodeScalars.contains { !$0.isASCII && $0.properties.isEmoji }
            && text.unicodeScalars.allSatisfy { !$0.isASCII || "0123456789#*".unicodeScalars.contains($0) }
    }

    /// The user's reaction with `emoji` added, or taken off when there.
    static func toggled(_ list: [ChatReaction], _ emoji: String) -> [ChatReaction] {
        var out = list
        guard let index = out.firstIndex(where: { $0.emoji == emoji }) else {
            return out + [ChatReaction(emoji: emoji, count: 1, mine: true)]
        }
        out[index].mine.toggle()
        out[index].count += out[index].mine ? 1 : -1
        if out[index].count <= 0 { out.remove(at: index) }
        return out
    }

    /// Google's counts (`emojiReactionSummaries`): Unicode emoji only.
    static func summaries(_ message: GChatMessage) -> [ChatReaction] {
        (message.emojiReactionSummaries ?? []).compactMap { summary in
            guard let emoji = summary.emoji?.unicode, isEmoji(emoji),
                  let count = summary.reactionCount, count > 0 else { return nil }
            return ChatReaction(emoji: emoji, count: count)
        }
    }

    /// The reactions as reactions.list names them: the counts in the
    /// summary's order, the user's own, and who reacted ("You" first;
    /// people with no known name are left to "and N others"). With `more`
    /// pages, the counts stay the summary's.
    static func fromList(_ list: [GChatReaction], more: Bool, summary: [ChatReaction], me: String?,
                         names: [String: String]) -> (reactions: [ChatReaction], names: [String: [String]]) {
        var users: [String: [String]] = [:]
        var order = summary.map(\.emoji)
        for reaction in list {
            guard let emoji = reaction.emoji?.unicode, isEmoji(emoji), let user = reaction.user?.name else { continue }
            if users[emoji] == nil, !order.contains(emoji) { order.append(emoji) }
            users[emoji, default: []].append(user)
        }
        var reactions: [ChatReaction] = []
        var who: [String: [String]] = [:]
        for emoji in order {
            let listed = users[emoji] ?? []
            let mine = me.map(listed.contains) ?? false
            let summed = summary.first { $0.emoji == emoji }?.count ?? 0
            let count = more ? max(summed, listed.count) : listed.count
            guard count > 0 else { continue }
            reactions.append(ChatReaction(emoji: emoji, count: count, mine: mine))
            who[emoji] = (mine ? ["You"] : []) + listed.filter { $0 != me }.compactMap { names[$0] }
        }
        return (reactions, who)
    }

    /// "You, Ada and 2 others": a chip's tooltip; past ten names, a count.
    static func tooltip(names: [String], count: Int) -> String {
        let shown = Array(names.prefix(10))
        let rest = count - shown.count
        guard !shown.isEmpty else { return rest == 1 ? "1 person" : "\(rest) people" }
        guard rest > 0 else { return shown.joined(separator: ", ") }
        return shown.joined(separator: ", ") + (rest == 1 ? " and 1 other" : " and \(rest) others")
    }

    /// A message's name for the API: the cache's ids are already names;
    /// the demo's short ids are put under their space.
    static func messageName(_ id: String, space: String) -> String {
        id.hasPrefix("spaces/") ? id : space + "/messages/" + id
    }
}
