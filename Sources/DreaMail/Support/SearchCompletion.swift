import Foundation

/// Completion for the search field, as Gmail web's: the word at the caret is
/// completed to an operator (`label` → `label:unread`), an operator value
/// (`is:unr` → `is:unread`), a label in Gmail's search spelling (`collab` or
/// `label:coll` → `label:c-collab` for "C/Collab") or a contact address after
/// `from:` / `to:` / `cc:` / `bcc:`. Pure: the store hands in the labels, the
/// contacts and the recent searches it keeps in memory, so a keystroke costs
/// no database query.
enum SearchCompletion {
    struct Suggestion: Equatable {
        enum Kind: Equatable { case op, label, contact }
        /// The term as it goes into the query (`label:c-collab`, `from:`).
        let text: String
        let kind: Kind
        /// A second line: the label's own name, the contact's name.
        var detail: String = ""
    }

    struct Result: Equatable {
        var suggestions: [Suggestion] = []
        /// The word the suggestions complete, as typed (without `-` / `+`).
        var typed: String = ""
        /// Grey text after the caret: the rest of the first suggestion, when
        /// it extends the typed word and the caret is at the end.
        var inline: String = ""
    }

    /// Operator names, in the order they are offered.
    static let operators = [
        "from:", "to:", "subject:", "label:", "has:", "is:", "in:", "cc:", "bcc:",
        "filename:", "after:", "before:", "older_than:", "newer_than:", "category:",
        "list:", "larger:", "smaller:", "deliveredto:", "rfc822msgid:",
    ]

    /// Fixed values per operator. `label:`'s are Gmail's system aliases;
    /// `unread` first, as Gmail offers it for "label".
    static let values: [String: [String]] = [
        "label": ["unread", "read", "starred", "important", "inbox", "sent", "drafts",
                  "snoozed", "muted", "trash", "spam"],
        "is": ["unread", "read", "starred", "important", "snoozed", "muted"],
        "in": ["inbox", "sent", "drafts", "starred", "important", "snoozed", "archive",
               "trash", "spam", "anywhere"],
        "has": ["attachment", "userlabels", "nouserlabels"],
        "category": ["primary", "social", "promotions", "updates", "forums"],
    ]

    static let addressOperators: Set<String> = ["from", "to", "cc", "bcc"]

    /// The chips under the field: label and the term each adds.
    static let chips: [(label: String, term: String)] = [
        ("Has attachment", "has:attachment"), ("Last 7 days", "newer_than:7d"), ("From me", "from:me"),
    ]

    /// Suggestions for the word ending at `caret` (UTF-16 offset).
    static func suggestions(query: String, caret: Int, labels: [String],
                            contacts: [ContactMiner.Contact], recent: [String] = [],
                            limit: Int = 4) -> Result {
        let range = tokenRange(query, caret: caret)
        let typed = String(query[range.lowerBound..<caretIndex(query, caret)])
        guard !typed.isEmpty, !typed.hasPrefix("\""), typed != "OR", typed != "AND" else { return Result() }
        let recentTerms = Set(recent.flatMap { $0.lowercased().split(separator: " ").map(String.init) })

        // (text, kind, detail, tier): tier 0 = the value starts with what was
        // typed, 1 = a later word of it does (`collab` in `c-collab`).
        var found: [(Suggestion, Int)] = []
        func add(_ text: String, _ kind: Suggestion.Kind, _ detail: String = "", keys: [String], typed v: String) {
            guard let tier = keys.firstIndex(where: { $0.hasPrefix(v) }) else { return }
            found.append((Suggestion(text: text, kind: kind, detail: detail), min(tier, 1)))
        }
        func addLabels(_ v: String) {
            for name in labels {
                let token = LabelChipSearch.token(name)
                add("label:" + token, .label, name, keys: labelKeys(token), typed: v)
            }
        }

        if let colon = typed.firstIndex(of: ":") {
            let op = typed[..<colon].lowercased()
            var value = String(typed[typed.index(after: colon)...])
            if value.hasPrefix("\"") { value.removeFirst() }
            let v = value.lowercased()
            for fixed in values[op] ?? [] { add("\(op):\(fixed)", op == "label" ? .label : .op, keys: [fixed], typed: v) }
            if op == "label" { addLabels(LabelChipSearch.token(v)) }
            if addressOperators.contains(op) {
                add("\(op):me", .op, keys: ["me"], typed: v)
                for c in contacts {
                    let words = c.name.lowercased().split(separator: " ").map(String.init)
                    add("\(op):\(c.email)", .contact, c.name, keys: [c.email.lowercased()] + words, typed: v)
                }
            }
        } else {
            let v = typed.lowercased()
            // Full terms first (`label` → `label:unread`), then bare operators.
            for op in ["label", "is", "has", "in", "category"] {
                for fixed in values[op] ?? [] { add("\(op):\(fixed)", op == "label" ? .label : .op, keys: ["\(op):\(fixed)"], typed: v) }
            }
            for op in operators { add(op, .op, keys: [op], typed: v) }
            addLabels(LabelChipSearch.token(v))
        }

        var seen = Set<String>()
        let ranked = found.enumerated().sorted { a, b in
            let ka = (a.element.1, recentTerms.contains(a.element.0.text.lowercased()) ? 0 : 1, a.offset)
            let kb = (b.element.1, recentTerms.contains(b.element.0.text.lowercased()) ? 0 : 1, b.offset)
            return ka < kb
        }
        .map(\.element.0)
        .filter { seen.insert($0.text.lowercased()).inserted && $0.text.lowercased() != typed.lowercased() }
        let top = Array(ranked.prefix(limit))

        var result = Result(suggestions: top, typed: typed)
        if caret >= query.utf16.count, let first = top.first,
           first.text.lowercased().hasPrefix(typed.lowercased()) {
            result.inline = String(first.text.dropFirst(typed.count))
        }
        return result
    }

    /// The query with `suggestion` in place of the word at `caret`, and the
    /// caret after it (UTF-16 offset).
    static func accept(_ suggestion: Suggestion, in query: String, caret: Int) -> (text: String, caret: Int) {
        let range = tokenRange(query, caret: caret)
        let head = String(query[..<range.lowerBound]) + suggestion.text
        return (head + query[range.upperBound...], head.utf16.count)
    }

    /// The query with a chip's term added, unless it already has it.
    static func adding(_ term: String, to query: String) -> String {
        let q = query.trimmingCharacters(in: .whitespaces)
        if q.lowercased().split(separator: " ").contains(Substring(term)) { return q }
        return q.isEmpty ? term : q + " " + term
    }

    /// The part of `text` to show bold for `typed`: the typed word itself,
    /// else its value in Gmail's label spelling (`label:coll` in
    /// `label:c-collab`).
    static func boldRange(of typed: String, in text: String) -> Range<String.Index>? {
        if let r = text.range(of: typed, options: [.caseInsensitive, .anchored]) { return r }
        let value = typed.split(separator: ":", maxSplits: 1).last.map(String.init) ?? typed
        let spelled = LabelChipSearch.token(value.hasPrefix("\"") ? String(value.dropFirst()) : value)
        guard !spelled.isEmpty else { return nil }
        return text.range(of: spelled, options: .caseInsensitive)
    }

    // MARK: - Helpers

    /// A label's spelling, then each later "-" word of it with what follows
    /// (`c-collab` → `c-collab`, `collab`), so a nested label is found by its
    /// own name without its parent's.
    private static func labelKeys(_ token: String) -> [String] {
        var keys = [token]
        var rest = Substring(token)
        while let dash = rest.firstIndex(of: "-") {
            rest = rest[rest.index(after: dash)...]
            if !rest.isEmpty { keys.append(String(rest)) }
        }
        return keys
    }

    private static func caretIndex(_ query: String, _ caret: Int) -> String.Index {
        String.Index(utf16Offset: min(max(caret, 0), query.utf16.count), in: query)
    }

    /// The word around `caret`: from after the last space or bracket outside
    /// quotes (and after a leading `-` / `+`) to the next one.
    static func tokenRange(_ query: String, caret: Int) -> Range<String.Index> {
        let end = caretIndex(query, caret)
        var start = query.startIndex
        var inQuotes = false
        var i = query.startIndex
        while i < end {
            let c = query[i]
            if c == "\"" { inQuotes.toggle() }
            else if !inQuotes, c.isWhitespace || "(){}".contains(c) { start = query.index(after: i) }
            i = query.index(after: i)
        }
        while start < end, "-+".contains(query[start]) { start = query.index(after: start) }
        var stop = end
        while stop < query.endIndex, !inQuotes, !(query[stop].isWhitespace || "(){}".contains(query[stop])) {
            stop = query.index(after: stop)
        }
        return start..<stop
    }
}
