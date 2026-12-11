import Foundation

/// Parsed search query (Cmd-K and the search field), in Gmail's syntax.
///
/// Reference: Google's "Search operators you can use with Gmail"
/// (https://support.google.com/mail/answer/7190). A small recursive-descent
/// parser turns the text into a `SearchNode` tree; `SearchThreadQuery` turns
/// the tree into parameterised SQL.
///
/// Grammar (Gmail's precedence: `OR` binds tighter than the implicit AND, so
/// `a b OR c` is `a AND (b OR c)`):
///
///     query   := and
///     and     := or ( ["AND"] or )*
///     or      := unary ( "OR" unary )*
///     unary   := "-" unary | "+" word | primary
///     primary := "(" and ")" | "{" and "}" (any of) | "\"phrase\"" | term
///
/// Operators are case-insensitive; `OR`, `AND` and `AROUND` only in capitals,
/// as in Gmail. Free words are full-text search; a word with an unknown
/// `name:` prefix (`re:`, `10:30`) is a free word too.
///
/// Answered locally: from/to/cc/bcc (and `me`), subject, label (by full
/// name or Gmail's "-" spelling of it, plus the system aliases),
/// in:/is: (inbox, trash, spam, anywhere, archive, snoozed, sent, drafts,
/// unread, read, starred, important, muted), category: (the five tabs the
/// API exposes), has:attachment/userlabels/nouserlabels, filename:,
/// rfc822msgid:, after/before/older/newer, older_than/newer_than, "phrase",
/// +word, OR, {}, (), -.
///
/// Needs Gmail (`needsServer`): data this Mac does not keep. `larger:`,
/// `smaller:`, `size:` (no message size is stored), `list:` (no List-Id),
/// `deliveredto:` (Delivered-To is stored only for mail fetched since v47,
/// so a local answer would miss older mail), `header:`, `has:` drive /
/// document / spreadsheet / presentation / youtube and the star / icon
/// values (they read the body, which is not indexed), `category:`
/// reservations / purchases (no API label), any other `is:` / `has:` value,
/// and `AROUND` (proximity in the body, which is not indexed).
struct SearchQuery: Equatable {
    /// Gmail-style mailbox scope. Default excludes trash + spam (gmail.com).
    enum Location: Equatable {
        /// All mail except trash and spam.
        case standard
        /// Trash only.
        case trash
        /// Spam only.
        case spam
        /// Include trash and spam.
        case anywhere
    }

    var root: SearchNode = .all([])

    /// True when an operator in the query can only be answered by Gmail's
    /// own search: the whole query then goes to "Search all of Gmail".
    var needsServer: Bool { root.contains { $0 == .server } }

    /// The trash/spam scope the query names anywhere (`in:trash`,
    /// `label:spam`, `in:anywhere`…). Gmail lifts its default exclusion of
    /// trash and spam once the query names one of them. Best effort for
    /// optimistic list updates; the SQL reload is the source of truth.
    var location: Location {
        var named = Set<Location>()
        root.forEachTerm { if case .location(let l) = $0 { named.insert(l) } }
        if named.isEmpty { return .standard }
        return named.count == 1 ? named.first! : .anywhere
    }

    /// The read state the query names (`is:unread` / `is:read`), if any.
    var unread: Bool? {
        var found: Bool?
        root.forEachTerm { if found == nil, case .unread(let u) = $0 { found = u } }
        return found
    }

    /// The query names starred mail (`is:starred`, `label:starred`).
    var starred: Bool {
        root.contains { $0 == .term(.label("STARRED")) }
    }

    /// Whether a thread falls inside this query's mailbox scope (trash/spam).
    /// Shared by the SQL reload path and optimistic list updates so trash /
    /// spam from a search result stay hidden after the async reload.
    func includesLocation(inTrash: Bool, inSpam: Bool) -> Bool {
        switch location {
        case .standard: return !inTrash && !inSpam
        case .trash: return inTrash
        case .spam: return inSpam
        case .anywhere: return true
        }
    }

    static func parse(_ raw: String, now: Date = Date()) -> SearchQuery {
        var parser = Parser(tokens: tokenize(raw), now: now)
        return SearchQuery(root: parser.parseAll())
    }

    // MARK: - Lexer

    enum Token: Equatable {
        case open, close, openBrace, closeBrace, or, and, minus, plus
        /// A word; a quoted span inside it (`from:"Alice Smith"`) is kept.
        case word(String)
        /// A standalone `"…"` span, without its quotes.
        case phrase(String)
    }

    static func tokenize(_ raw: String) -> [Token] {
        var tokens: [Token] = []
        let chars = Array(raw)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if ch.isWhitespace { i += 1; continue }
            switch ch {
            case "(": tokens.append(.open); i += 1; continue
            case ")": tokens.append(.close); i += 1; continue
            case "{": tokens.append(.openBrace); i += 1; continue
            case "}": tokens.append(.closeBrace); i += 1; continue
            case "-", "+":
                // A prefix only when something follows it directly.
                if i + 1 < chars.count, !chars[i + 1].isWhitespace {
                    tokens.append(ch == "-" ? .minus : .plus); i += 1; continue
                }
            case "\"":
                var j = i + 1
                var phrase = ""
                while j < chars.count, chars[j] != "\"" { phrase.append(chars[j]); j += 1 }
                tokens.append(.phrase(phrase)); i = j + 1; continue
            default: break
            }
            var word = ""
            var inQuotes = false
            while i < chars.count {
                let c = chars[i]
                if c == "\"" { inQuotes.toggle() }
                else if !inQuotes, c.isWhitespace || "(){}".contains(c) { break }
                word.append(c); i += 1
            }
            switch word {
            case "OR": tokens.append(.or)
            case "AND": tokens.append(.and)
            default: tokens.append(.word(word))
            }
        }
        return tokens
    }

    // MARK: - Parser

    private struct Parser {
        let tokens: [Token]
        let now: Date
        var pos = 0

        init(tokens: [Token], now: Date) { self.tokens = tokens; self.now = now }

        var peek: Token? { pos < tokens.count ? tokens[pos] : nil }

        mutating func parseAll() -> SearchNode {
            var items: [SearchNode] = []
            while peek != nil {
                items += parseAnd(field: nil)
                pos += 1  // a stray ")" or "}" at the top level: skip it
            }
            return SearchNode.all(items).simplified
        }

        /// AND list up to a closing token (left for the caller) or the end.
        mutating func parseAnd(field: String?) -> [SearchNode] {
            var items: [SearchNode] = []
            while let t = peek, t != .close, t != .closeBrace {
                if t == .and || t == .or { pos += 1; continue }  // dangling
                if let node = parseOr(field: field) { items.append(node) }
            }
            return items
        }

        mutating func parseOr(field: String?) -> SearchNode? {
            guard let first = parseUnary(field: field) else { return nil }
            var any = [first]
            while peek == .or {
                pos += 1
                if let next = parseUnary(field: field) { any.append(next) }
            }
            return any.count == 1 ? first : .any(any)
        }

        mutating func parseUnary(field: String?) -> SearchNode? {
            // A loop, not recursion: a pasted "------…" cannot overflow the stack.
            var negate = false
            var exact = false
            while let t = peek, t == .minus || t == .plus {
                if t == .minus { negate.toggle() } else { exact = true }
                pos += 1
            }
            var node: SearchNode?
            if exact, case .word(let w)? = peek {
                // `+word`: that exact word, no prefix match.
                pos += 1
                node = field == nil ? .term(.phrase(w)) : term(field! + ":" + w)
            } else {
                node = parsePrimary(field: field)
            }
            return negate ? node.map { .not($0) } : node
        }

        /// Groups nest at most this deep; deeper "(" and "{" are ignored, so
        /// a pasted "((((…" can neither overflow the stack nor pass SQLite's
        /// expression depth limit.
        static let maxDepth = 32
        var depth = 0

        mutating func parsePrimary(field: String?) -> SearchNode? {
            guard let t = peek, t != .close, t != .closeBrace else { return nil }
            pos += 1
            switch t {
            case .open, .openBrace:
                guard depth < Self.maxDepth else { return nil }
                depth += 1
                defer { depth -= 1 }
                let items = parseAnd(field: field)
                let closer: Token = t == .open ? .close : .closeBrace
                if peek == closer { pos += 1 }
                return t == .open ? .all(items) : .any(items)
            case .phrase(let p):
                if p.trimmingCharacters(in: .whitespaces).isEmpty { return nil }
                if let field { return term(field + ":\"" + p + "\"") }
                // `"secret AROUND 25 birthday"`: proximity, Gmail only.
                let around = p.range(of: #"\sAROUND\s+\d+\s"#, options: .regularExpression)
                return around != nil ? .server : .term(.phrase(p))
            case .word(let w):
                // `subject:(dinner movie)`: the operator applies to each term.
                if w.hasSuffix(":"), Self.operators.contains(String(w.dropLast()).lowercased()),
                   peek == .open || peek == .openBrace {
                    return parsePrimary(field: String(w.dropLast()).lowercased())
                }
                if let field, !Self.hasOperator(w) { return term(field + ":" + w) }
                if w == "AROUND" { return .server }
                return term(w)
            default:
                return nil
            }
        }

        static let operators: Set<String> = [
            "from", "to", "cc", "bcc", "subject", "label", "in", "is", "has",
            "category", "after", "before", "older", "newer", "older_than",
            "newer_than", "larger", "smaller", "size", "filename", "deliveredto",
            "list", "rfc822msgid", "header",
        ]

        static func hasOperator(_ word: String) -> Bool {
            guard let colon = word.firstIndex(of: ":") else { return false }
            return operators.contains(word[..<colon].lowercased())
        }

        /// One word: an operator with its value, or a free word.
        func term(_ word: String) -> SearchNode? {
            guard let colon = word.firstIndex(of: ":") else { return .term(.text(word)) }
            let op = word[..<colon].lowercased()
            guard Self.operators.contains(op) else { return .term(.text(word)) }
            let value = Self.unquote(String(word[word.index(after: colon)...]))
            if value.isEmpty { return nil }  // `from: hello`: the operator is dropped
            let lower = value.lowercased()
            switch op {
            case "from": return .term(.from(value))
            case "to": return .term(.to(value))
            case "cc": return .term(.cc(value))
            case "bcc": return .term(.bcc(value))
            case "subject": return .term(.subject(value))
            case "filename": return .term(.filename(value))
            case "rfc822msgid": return .term(.messageId(value))
            case "label":
                return Self.systemLabel(lower) ?? .term(.label(value))
            case "in":
                switch lower {
                case "anywhere": return .term(.location(.anywhere))
                case "archive": return .term(.archived)
                default: return Self.systemLabel(lower) ?? .term(.label(value))
                }
            case "is":
                return Self.systemLabel(lower) ?? .server
            case "has":
                switch lower {
                case "attachment": return .term(.hasAttachment)
                case "userlabels": return .term(.userLabels)
                case "nouserlabels": return .not(.term(.userLabels))
                default: return .server
                }
            case "category":
                if let id = LabelChipSearch.categoryNames.first(where: { $0.value == lower })?.key {
                    return .term(.label(id))
                }
                return .server
            case "after", "newer":
                return SearchQuery.parseDate(value).map { .term(.after($0)) } ?? .term(.text(word))
            case "before", "older":
                return SearchQuery.parseDate(value).map { .term(.before($0)) } ?? .term(.text(word))
            case "older_than", "newer_than":
                guard let date = Self.relativeDate(lower, now: now) else { return .term(.text(word)) }
                return .term(op == "older_than" ? .before(date) : .after(date))
            default:
                // larger, smaller, size, deliveredto, list, header
                return .server
            }
        }

        /// Gmail's system names for `label:`, `in:` and `is:`.
        static func systemLabel(_ name: String) -> SearchNode? {
            switch name {
            case "inbox": return .term(.label("INBOX"))
            case "important": return .term(.label("IMPORTANT"))
            case "starred": return .term(.label("STARRED"))
            case "sent": return .term(.label("SENT"))
            case "draft", "drafts": return .term(.label("DRAFT"))
            case "unread": return .term(.unread(true))
            case "read": return .term(.unread(false))
            case "trash": return .term(.location(.trash))
            case "spam": return .term(.location(.spam))
            case "snoozed": return .term(.snoozed)
            case "muted": return .term(.muted)
            default: return nil
            }
        }

        /// `older_than:` / `newer_than:` value: a count and `d`, `m` or `y`.
        static func relativeDate(_ value: String, now: Date) -> Date? {
            guard let unit = value.last, let n = Int(value.dropLast()), n >= 0 else { return nil }
            let component: Calendar.Component
            switch unit {
            case "d": component = .day
            case "m": component = .month
            case "y": component = .year
            default: return nil
            }
            return Calendar.current.date(byAdding: component, value: -n, to: now)
        }

        static func unquote(_ s: String) -> String {
            var v = s
            if v.hasPrefix("\"") { v.removeFirst() }
            if v.hasSuffix("\"") { v.removeLast() }
            return v.trimmingCharacters(in: .whitespaces)
        }
    }

    /// Parses `YYYY/MM/DD`, `YYYY-MM-DD` or `MM/DD/YYYY` (Gmail's forms) into
    /// that day's start-of-day in the local calendar. Returns nil on anything
    /// else, so a bad date leaves the token as free text.
    static func parseDate(_ s: String) -> Date? {
        let parts = s.split(whereSeparator: { $0 == "/" || $0 == "-" }).compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        let (y, m, d) = parts[0] > 31 ? (parts[0], parts[1], parts[2]) : (parts[2], parts[0], parts[1])
        guard (1...12).contains(m), (1...31).contains(d), y >= 1970 else { return nil }
        var comps = DateComponents()
        comps.year = y; comps.month = m; comps.day = d
        guard let date = Calendar.current.date(from: comps) else { return nil }
        // Calendar.date(from:) rolls impossible days over (Feb 30 → Mar 2)
        // rather than failing, so reject anything that didn't round-trip.
        let check = Calendar.current.dateComponents([.year, .month, .day], from: date)
        guard check.year == y, check.month == m, check.day == d else { return nil }
        return Calendar.current.startOfDay(for: date)
    }
}

/// A parsed search: AND / OR / NOT over terms.
indirect enum SearchNode: Equatable {
    case all([SearchNode])
    case any([SearchNode])
    case not(SearchNode)
    case term(SearchTerm)
    /// An operator only Gmail's own search can answer.
    case server

    /// One-item groups unwrapped and adjacent free words merged into one
    /// full-text term ("flight sfo" stays one FTS match, as before).
    var simplified: SearchNode {
        switch self {
        case .all(let items):
            var words: [String] = []
            var rest: [SearchNode] = []
            for item in items.map(\.simplified) {
                if case .term(.text(let w)) = item { words.append(w) } else { rest.append(item) }
            }
            if !words.isEmpty { rest.insert(.term(.text(words.joined(separator: " "))), at: 0) }
            return rest.count == 1 ? rest[0] : .all(rest)
        case .any(let items):
            let s = items.map(\.simplified)
            return s.count == 1 ? s[0] : .any(s)
        case .not(let inner): return .not(inner.simplified)
        default: return self
        }
    }

    func contains(_ match: (SearchNode) -> Bool) -> Bool {
        if match(self) { return true }
        switch self {
        case .all(let items), .any(let items): return items.contains { $0.contains(match) }
        case .not(let inner): return inner.contains(match)
        default: return false
        }
    }

    /// Every term outside a negation (`-in:trash` names no trash scope).
    func forEachTerm(_ body: (SearchTerm) -> Void) {
        switch self {
        case .all(let items), .any(let items): items.forEach { $0.forEachTerm(body) }
        case .term(let t): body(t)
        case .not, .server: break
        }
    }
}

enum SearchTerm: Equatable {
    /// Free words: full-text prefix match (fuzzy fallback).
    case text(String)
    /// `"…"` or `+word`: that exact phrase.
    case phrase(String)
    case from(String), to(String), cc(String), bcc(String)
    case subject(String), filename(String), messageId(String)
    /// A label name, or a system label id (`INBOX`, `STARRED`, `CATEGORY_*`).
    case label(String)
    case unread(Bool)
    case location(SearchQuery.Location)
    case archived, snoozed, muted, hasAttachment, userLabels
    /// Inclusive lower bound (start of day, or now minus `newer_than:`).
    case after(Date)
    /// Exclusive upper bound.
    case before(Date)
}
