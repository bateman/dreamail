import Foundation

/// Someone the compose box can @mention: `users/{id}` and the name shown.
struct ChatMember: Equatable, Sendable {
    let user: String
    let name: String
    /// Tells apart two members with one name in the list ("…4821", the
    /// id's end: memberships carry no address).
    var hint: String? = nil

    /// Chat web's "@all": everyone in a named space (`<users/all>`).
    static let all = ChatMember(user: "users/all", name: "all")
}

/// The compose box's formatting and @mentions (DEC-150). The field holds
/// Chat's own markup (`*bold*`, `_italic_`, `~strike~`, backticks, `- `
/// lists, `<url|text>`), as Google Chat web shows the markers while they
/// are typed: what the user sees is what is sent. A picked mention shows
/// as "@Name" and becomes `<users/{id}>` only on sending. Offsets are
/// UTF-16 (the text view's `NSRange`).
enum ChatCompose {
    /// Google Chat web's format bar, without what the API cannot send
    /// (underline, colours, numbered lists).
    enum Style: String, CaseIterable, Sendable {
        case bold, italic, strike, code, codeBlock, bullet, link

        var title: String {
            switch self {
            case .bold: return "Bold (⌘B)"
            case .italic: return "Italic (⌘I)"
            case .strike: return "Strikethrough (⌘⇧X)"
            case .code: return "Inline code"
            case .codeBlock: return "Code block"
            case .bullet: return "Bulleted list"
            case .link: return "Link"
            }
        }

        var symbol: String {
            switch self {
            case .bold: return "bold"
            case .italic: return "italic"
            case .strike: return "strikethrough"
            case .code: return "chevron.left.forwardslash.chevron.right"
            case .codeBlock: return "curlybraces.square"
            case .bullet: return "list.bullet"
            case .link: return "link"
            }
        }

        /// The inline marker; nil for the block styles and links.
        var marker: String? {
            switch self {
            case .bold: return "*"
            case .italic: return "_"
            case .strike: return "~"
            case .code: return "`"
            default: return nil
            }
        }
    }

    /// One replacement in the field, and the selection after it.
    struct Edit: Equatable {
        let range: NSRange
        let replacement: String
        let selection: NSRange
    }

    // MARK: Formatting

    static func format(_ style: Style, text: String, selection: NSRange) -> Edit {
        let ns = text as NSString
        let sel = NSRange(location: min(selection.location, ns.length),
                          length: min(selection.length, max(0, ns.length - selection.location)))
        if let marker = style.marker { return inline(marker, ns, sel) }
        switch style {
        case .codeBlock:
            let body = ns.substring(with: sel)
            let lead = sel.location > 0 && ns.character(at: sel.location - 1) != 10 ? "\n" : ""
            let open = lead + "```\n"
            return Edit(range: sel, replacement: open + body + "\n```",
                        selection: NSRange(location: sel.location + (open as NSString).length,
                                           length: (body as NSString).length))
        case .bullet:
            return bullets(ns, sel)
        default:
            // The label stays text: `<` and `>` would end the link early, a
            // line break would split it. "https://" is selected, so typing
            // the address replaces it.
            let label = ns.substring(with: sel)
                .replacingOccurrences(of: "\n", with: " ")
                .filter { $0 != "<" && $0 != ">" }
            let replacement = "<https://" + (label.isEmpty ? "" : "|" + label) + ">"
            return Edit(range: sel, replacement: replacement,
                        selection: NSRange(location: sel.location + 1, length: ("https://" as NSString).length))
        }
    }

    /// Wraps each selected line in `marker`, inside its spaces (Chat needs
    /// a non-space after an opener and before a closer); an empty
    /// selection gets a pair with the caret between; a selection already
    /// wrapped is unwrapped.
    private static func inline(_ marker: String, _ ns: NSString, _ sel: NSRange) -> Edit {
        let m = (marker as NSString).length
        if sel.length == 0 {
            return Edit(range: sel, replacement: marker + marker, selection: NSRange(location: sel.location + m, length: 0))
        }
        let inner = ns.substring(with: sel)
        // The marker among those around the selection, mirrored on both
        // sides: "bold" in `*_bold_*` loses its `*`.
        let markers = Set("*_~`".utf16), mark = (marker as NSString).character(at: 0)
        var depth = 0
        while sel.location - depth - 1 >= 0, sel.location + sel.length + depth < ns.length {
            let left = sel.location - depth - 1, right = sel.location + sel.length + depth
            let l = ns.character(at: left)
            guard markers.contains(l), l == ns.character(at: right) else { break }
            if l == mark {
                return Edit(range: NSRange(location: left, length: right - left + 1),
                            replacement: ns.substring(with: NSRange(location: left + 1, length: right - left - 1)),
                            selection: NSRange(location: sel.location - m, length: sel.length))
            }
            depth += 1
        }
        if sel.length > 2 * m, !inner.contains("\n"), inner.hasPrefix(marker), inner.hasSuffix(marker) {
            let bare = String(inner.dropFirst(marker.count).dropLast(marker.count))
            return Edit(range: sel, replacement: bare,
                        selection: NSRange(location: sel.location, length: (bare as NSString).length))
        }
        let lines = inner.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            let core = line.trimmingCharacters(in: .whitespaces)
            guard !core.isEmpty, let range = line.range(of: core) else { return String(line) }
            return String(line[..<range.lowerBound]) + marker + core + marker + String(line[range.upperBound...])
        }
        let out = lines.joined(separator: "\n")
        // One line: the text stays selected inside its markers, as Chat web.
        let core = inner.trimmingCharacters(in: .whitespaces)
        if !inner.contains("\n"), !core.isEmpty, let lead = inner.range(of: core)?.lowerBound {
            let offset = (String(inner[..<lead]) as NSString).length + m
            return Edit(range: sel, replacement: out,
                        selection: NSRange(location: sel.location + offset, length: (core as NSString).length))
        }
        return Edit(range: sel, replacement: out, selection: NSRange(location: sel.location, length: (out as NSString).length))
    }

    /// "- " before each line the selection touches, or taken off when every
    /// non-empty one has it (`- ` or `* `).
    private static func bullets(_ ns: NSString, _ sel: NSRange) -> Edit {
        var range = ns.lineRange(for: sel)
        // The block's own line break stays outside it.
        if range.length > 0, ns.character(at: range.location + range.length - 1) == 10 {
            range.length -= 1
        }
        let lines = ns.substring(with: range).components(separatedBy: "\n")
        let marked = { (line: String) in line.hasPrefix("- ") || line.hasPrefix("* ") }
        let remove = lines.contains { !$0.isEmpty } && lines.filter { !$0.isEmpty }.allSatisfy(marked)
        let out = lines.map { line -> String in
            if remove { return marked(line) ? String(line.dropFirst(2)) : line }
            return lines.count > 1 && line.isEmpty ? line : "- " + line
        }.joined(separator: "\n")
        let length = (out as NSString).length
        let caret = sel.length == 0 ? NSRange(location: range.location + length, length: 0)
                                    : NSRange(location: range.location, length: length)
        return Edit(range: range, replacement: out, selection: caret)
    }

    // MARK: Emoticons

    /// Text emoticons and their emoji. Gmail's old chat converted these
    /// (not documented for Google Chat: a reasonable default). Only a whole
    /// word matches, so "a:b", "x:Dy" and "http://" stay as typed.
    static let emoticons: [String: String] = [
        ":)": "🙂", ":-)": "🙂", ":(": "🙁", ":-(": "🙁", ":D": "😀", ":-D": "😀",
        ";)": "😉", ";-)": "😉", ":P": "😛", ":-P": "😛", ":p": "😛", ":-p": "😛",
        ":O": "😮", ":-O": "😮", ":o": "😮", ":-o": "😮", "<3": "❤️", ":'(": "😢", "XD": "😆",
    ]

    /// The emoticon just finished by typing one boundary character (a
    /// space, a line break or `.,!?`) at `caret`, as the edit that makes it
    /// an emoji. Nil for any other change, so undoing the emoji does not
    /// convert it again.
    static func emoticon(old: String, new: String, caret: Int) -> Edit? {
        let ns = new as NSString
        guard caret > 0, caret <= ns.length, ns.length == (old as NSString).length + 1,
              let typed = Unicode.Scalar(ns.character(at: caret - 1)),
              CharacterSet.whitespacesAndNewlines.contains(typed) || ".,!?".unicodeScalars.contains(typed),
              ns.replacingCharacters(in: NSRange(location: caret - 1, length: 1), with: "") == old
        else { return nil }
        return emoticon(in: new, end: caret - 1, caret: caret)
    }

    /// The emoticon that ends the text, on sending.
    static func trailingEmoticon(_ text: String) -> Edit? {
        let trimmed = text.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
        return emoticon(in: text, end: (trimmed as NSString).length, caret: (text as NSString).length)
    }

    /// The word ending at `end` when it is an emoticon outside code; the
    /// caret stays where it was relative to the text after it.
    private static func emoticon(in text: String, end: Int, caret: Int) -> Edit? {
        let ns = text as NSString
        let before = ns.substring(to: end)
        guard let word = before.split(whereSeparator: \.isWhitespace).last.map(String.init),
              before.hasSuffix(word), let emoji = emoticons[word] else { return nil }
        let start = end - (word as NSString).length
        let head = ns.substring(to: start)
        // Inside a ``` block, or inside `inline code` on its line.
        let fences = head.components(separatedBy: "```")
        if fences.count % 2 == 0 { return nil }
        let line = head.split(separator: "\n", omittingEmptySubsequences: false).last.map(String.init) ?? ""
        if line.replacingOccurrences(of: "```", with: "").filter({ $0 == "`" }).count % 2 == 1 { return nil }
        let range = NSRange(location: start, length: end - start)
        return Edit(range: range, replacement: emoji,
                    selection: NSRange(location: caret - range.length + (emoji as NSString).length, length: 0))
    }

    // MARK: Mentions

    /// The "@…" the caret ends, as Chat web opens its list: an "@" at the
    /// start or after a space, then up to 40 characters on one line, no
    /// trailing space (a pick leaves one, closing the list).
    static func mentionQuery(text: String, caret: Int) -> (at: Int, query: String)? {
        let ns = text as NSString
        guard caret > 0, caret <= ns.length else { return nil }
        var i = caret - 1
        while i >= 0, caret - i <= 41 {
            let c = ns.character(at: i)
            if c == 10 { return nil }
            if c == 64 {   // "@"
                guard i == 0 || CharacterSet.whitespacesAndNewlines.contains(Unicode.Scalar(ns.character(at: i - 1)) ?? " ")
                else { return nil }
                let query = ns.substring(with: NSRange(location: i + 1, length: caret - i - 1))
                guard !query.hasPrefix(" "), !query.hasSuffix(" "), !query.contains("  ") else { return nil }
                return (i, query)
            }
            i -= 1
        }
        return nil
    }

    /// Members whose name, or a word of it, starts with `query`, ignoring
    /// case and accents; all of them for an empty query.
    static func filter(_ members: [ChatMember], query: String) -> [ChatMember] {
        let q = fold(query)
        guard !q.isEmpty else { return members }
        return members.filter { member in
            let name = fold(member.name)
            return name.hasPrefix(q) || name.split(separator: " ").contains { $0.hasPrefix(q) }
        }
    }

    private static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// The name a member shows: Google's display name (with user
    /// authentication only for people who share a space or have affinity),
    /// else the one a message gave them as sender, else their id.
    static func name(display: String?, sender: String?, user: String) -> String {
        for candidate in [display, sender] {
            if let name = candidate.map({ ChatText.line($0) }), !name.isEmpty { return name }
        }
        return String(user.dropFirst("users/".count))
    }


    /// One @mention picked from the list: the "@Name" it wrote and whom.
    struct Pick: Codable, Equatable, Sendable {
        let token: String
        let user: String
    }

    /// What is sent: each picked "@Name" as `<users/…>`, the n-th "@Name"
    /// in the text taking the n-th pick of that name (two people may share
    /// one); the longest name first, only where the name ends ("@Ada" does
    /// not take "@Adam"). An "@Name" with no pick left stays text, and so
    /// does anything in code (`…`, ``` blocks), which Chat shows as typed.
    static func wire(_ draft: String, picks: [Pick]) -> String {
        guard !picks.isEmpty, draft.contains("@") else { return draft }
        var queues: [String: [String]] = [:]
        for pick in picks { queues[pick.token, default: []].append(pick.user) }
        var inBlock = false
        return draft.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            if line.hasPrefix("```") {
                if !(line.count > 6 && line.hasSuffix("```")) { inBlock.toggle() }
                return String(line)
            }
            if inBlock { return String(line) }
            // Inline code: a backtick with another later on the line.
            var out = "", rest = line
            while let open = rest.firstIndex(of: "`"),
                  let close = rest[rest.index(after: open)...].firstIndex(of: "`") {
                out += mentions(rest[..<open], &queues) + rest[open...close]
                rest = rest[rest.index(after: close)...]
            }
            return out + mentions(rest, &queues)
        }.joined(separator: "\n")
    }

    /// A sent message's text back in the field, for editing (DEC-154), its
    /// mentions picked again so saving keeps them (Google's text names
    /// people as "@Name", without whom). From the message's own mentions
    /// when known; else, for rows cached before them, from the members by
    /// name. Nil when it cannot be told who an "@Name" is: `wire` would
    /// mention the wrong person, or drop one. `<users/…>` is sent as is.
    static func editable(_ text: String, mentions: [Pick]?,
                         members: [ChatMember]) -> (draft: String, picks: [Pick])? {
        guard text.contains("@") else { return (text, []) }
        if let mentions {
            // `wire` takes the n-th "@Name" for the n-th pick of that name:
            // each must be a mention, none plain text.
            var counts: [String: Int] = [:]
            for pick in mentions { counts[pick.token, default: 0] += 1 }
            var found: [String: Int] = [:]
            for case let token? in tokens(in: text, among: Array(counts.keys)) { found[token, default: 0] += 1 }
            return found == counts ? (text, mentions) : nil
        }
        var picks: [Pick] = []
        let named = members.filter { !$0.name.isEmpty }
        for token in tokens(in: text, among: named.map { "@" + $0.name }, everyAt: true) {
            // An "@" no member's name follows, or a name two people share.
            guard let token, Set(named.filter { "@" + $0.name == token }.map(\.user)).count == 1,
                  let user = named.first(where: { "@" + $0.name == token })?.user else { return nil }
            picks.append(Pick(token: token, user: user))
        }
        return (text, picks)
    }

    /// The longest of `tokens` at each "@" of `text`, where the name ends
    /// (as `wire` matches them); with `everyAt`, nil for an "@" none takes.
    private static func tokens(in text: String, among tokens: [String], everyAt: Bool = false) -> [String?] {
        let byLength = tokens.sorted { $0.count > $1.count }
        var out: [String?] = []
        var rest = Substring(text)
        while let at = rest.firstIndex(of: "@") {
            rest = rest[at...]
            let found = byLength.first { token in
                guard rest.hasPrefix(token) else { return false }
                let next = rest.dropFirst(token.count).first
                return next.map { !($0.isLetter || $0.isNumber) } ?? true
            }
            if let found {
                out.append(found)
                rest = rest.dropFirst(found.count)
            } else {
                if everyAt { out.append(nil) }
                rest = rest.dropFirst()
            }
        }
        return out
    }

    private static func mentions(_ text: Substring, _ queues: inout [String: [String]]) -> String {
        var out = ""
        var rest = text
        while let at = rest.firstIndex(of: "@") {
            out += rest[..<at]
            rest = rest[at...]
            let found = queues.filter { !$0.value.isEmpty }.keys.sorted { $0.count > $1.count }.first { token in
                guard rest.hasPrefix(token) else { return false }
                let next = rest.dropFirst(token.count).first
                return next.map { !($0.isLetter || $0.isNumber) } ?? true
            }
            if let token = found, let user = queues[token]?.removeFirst() {
                out += "<" + user + ">"
                rest = rest.dropFirst(token.count)
            } else {
                out += "@"
                rest = rest.dropFirst()
            }
        }
        return out + rest
    }

    /// The list's people: none named "all" (that is "@all"), and a hint on
    /// those who share a name.
    static func listed(_ members: [ChatMember]) -> [ChatMember] {
        let kept = members.filter { fold($0.name) != "all" }
        let counts = Dictionary(kept.map { (fold($0.name), 1) }, uniquingKeysWith: +)
        return kept.map { member in
            guard counts[fold(member.name), default: 0] > 1 else { return member }
            var hinted = member
            hinted.hint = "…" + member.user.suffix(4)
            return hinted
        }
    }
}
