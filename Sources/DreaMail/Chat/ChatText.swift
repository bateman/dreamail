import Foundation
import SwiftUI

// MARK: - Untrusted text

/// Cleaning for every piece of Chat text shown (`docs/chat-analysis.md`
/// §11): messages, display names, space names, the list's preview line.
/// Built on `CalendarInvite`'s rules for invitation text (controls, line
/// separators, bidi overrides and isolates, invisible characters), plus
/// the zero-width marks of U+200B–U+200F and the byte-order mark on single
/// lines too. The zero-width joiner (U+200D)
/// stays: emoji sequences need it, and it cannot reorder or hide text.
enum ChatText {
    /// Longest message the API accepts is 32,000 bytes; display names are
    /// far shorter. Bounds in Unicode scalars, as `CalendarInvite`.
    static let messageLimit = 32_000
    static let nameLimit = 200

    /// One line (names, the preview line): breaks and tabs become spaces.
    static func line(_ value: String, limit: Int = nameLimit) -> String {
        CalendarInvite.displaySafe(dropZeroWidth(value), limit: limit)
    }

    /// A message body: line breaks and tabs kept.
    static func body(_ value: String, limit: Int = messageLimit) -> String {
        CalendarInvite.textSafe(dropZeroWidth(value), limit: limit)
    }

    private static func dropZeroWidth(_ value: String) -> String {
        guard value.unicodeScalars.contains(where: isZeroWidthMark) else { return value }
        var out = String.UnicodeScalarView()
        out.append(contentsOf: value.unicodeScalars.lazy.filter { !isZeroWidthMark($0) })
        return String(out)
    }

    private static func isZeroWidthMark(_ u: Unicode.Scalar) -> Bool {
        switch u.value {
        case 0x200B, 0x200C, 0x200E, 0x200F, 0xFEFF: return true
        default: return false
        }
    }
}

// MARK: - Links

/// How a link in a message is shown (§11, DEC-121): its text followed by
/// the real host in secondary style, the full URL in the tooltip. The host
/// comes from the parsed URL, never from the text; a text that itself looks
/// like an address shows the destination instead, so a link cannot show
/// one place and open another.
enum ChatLinkRule {
    struct Display: Equatable {
        /// The link's visible text.
        let text: String
        /// Shown after the text in secondary style; nil when the text is
        /// already the destination.
        let host: String?
        /// The URL a click opens, and the tooltip.
        let url: URL
    }

    /// The link as shown, or nil when it may not be a link (another scheme,
    /// no host): the caller then shows `text` (or the raw URL) as plain text.
    static func display(url raw: String, text rawText: String?) -> Display? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              ["http", "https", "mailto"].contains(scheme) else { return nil }
        let destination: String
        if scheme == "mailto" {
            let address = String(trimmed.dropFirst("mailto:".count))
                .split(separator: "?", maxSplits: 1).first.map(String.init) ?? ""
            guard address.contains("@"), let domain = address.split(separator: "@").last,
                  let ascii = asciiHost(String(domain)) else { return nil }
            destination = address.split(separator: "@").dropLast().joined(separator: "@") + "@" + ascii
        } else {
            guard let host = URLComponents(url: url, resolvingAgainstBaseURL: false)?.host,
                  let ascii = asciiHost(host) else { return nil }
            destination = ascii
        }
        let text = ChatText.line(rawText ?? "")
        if text.isEmpty || looksLikeAddress(text) {
            return Display(text: ChatText.line(trimmed, limit: 2_000), host: nil, url: url)
        }
        return Display(text: text, host: destination, url: url)
    }

    /// A text a reader could take for a destination: a scheme, an address,
    /// or a dotted host name ("paypal.com", "www.example.com/login").
    static func looksLikeAddress(_ text: String) -> Bool {
        let lower = text.lowercased()
        if lower.contains("://") || lower.hasPrefix("mailto:") || lower.hasPrefix("www.") { return true }
        if lower.contains("@"), !lower.contains(" ") { return true }
        // A word with a dot and a final label of two or more letters.
        for word in lower.split(whereSeparator: { $0 == " " }) {
            let host = word.split(separator: "/", maxSplits: 1).first ?? word
            let labels = host.split(separator: ".", omittingEmptySubsequences: false)
            if labels.count >= 2, let last = labels.last, last.count >= 2,
               last.allSatisfy(\.isLetter), labels.dropLast().allSatisfy({ !$0.isEmpty }) {
                return true
            }
        }
        return false
    }

    /// The host as shown: lower case, IDN labels in punycode (`xn--`), so a
    /// look-alike Unicode host cannot pass for an ASCII one. Nil for an
    /// empty or malformed host.
    static func asciiHost(_ host: String) -> String? {
        let decoded = host.removingPercentEncoding ?? host
        guard !decoded.isEmpty, !decoded.contains(where: { $0 == "@" || $0 == " " }) else { return nil }
        var labels: [String] = []
        for label in decoded.lowercased().split(separator: ".", omittingEmptySubsequences: false) {
            if label.unicodeScalars.allSatisfy(\.isASCII) {
                labels.append(String(label))
            } else {
                guard let encoded = Punycode.encode(String(label)) else { return nil }
                labels.append("xn--" + encoded)
            }
        }
        return labels.joined(separator: ".")
    }
}

/// RFC 3492 encoding of one label (the part after `xn--`).
enum Punycode {
    static func encode(_ input: String) -> String? {
        let base = 36, tMin = 1, tMax = 26, skew = 38, damp = 700
        let scalars = input.unicodeScalars.map { Int($0.value) }
        var output = scalars.filter { $0 < 0x80 }.map { Character(Unicode.Scalar(UInt8($0))) }
        let basicCount = output.count
        var handled = basicCount
        if basicCount > 0 { output.append("-") }
        var n = 0x80, delta = 0, bias = 72
        func adapt(_ delta: Int, _ count: Int, _ first: Bool) -> Int {
            var d = first ? delta / damp : delta / 2
            d += d / count
            var k = 0
            while d > ((base - tMin) * tMax) / 2 { d /= base - tMin; k += base }
            return k + (base - tMin + 1) * d / (d + skew)
        }
        func digit(_ d: Int) -> Character {
            Character(Unicode.Scalar(UInt8(d < 26 ? d + 97 : d + 22)))
        }
        while handled < scalars.count {
            guard let m = scalars.filter({ $0 >= n }).min() else { return nil }
            let (product, overflow) = (m - n).multipliedReportingOverflow(by: handled + 1)
            guard !overflow else { return nil }
            delta += product
            n = m
            for c in scalars {
                if c < n { delta += 1 }
                if c == n {
                    var q = delta, k = base
                    while true {
                        let t = k <= bias ? tMin : (k >= bias + tMax ? tMax : k - bias)
                        if q < t { break }
                        output.append(digit(t + (q - t) % (base - t)))
                        q = (q - t) / (base - t)
                        k += base
                    }
                    output.append(digit(q))
                    bias = adapt(delta, handled + 1, handled == basicCount)
                    delta = 0
                    handled += 1
                }
            }
            delta += 1
            n += 1
        }
        return String(output)
    }
}

// MARK: - Markup

/// Chat's message markup (§5.3), parsed by our own small parser (§11):
/// never `AttributedString(markdown:)`, which accepts any link scheme and
/// images. Linear in the text: every delimiter's closer is found through a
/// precomputed "next occurrence" table, an opener without a valid closer
/// stays literal and is never searched again, and nesting stops at
/// `maxDepth`. Only the first `maxScanLength` characters are parsed; the
/// rest stays plain text.
enum ChatMarkup {
    enum Syntax: Equatable { case chat, markdown }

    struct Style: OptionSet, Hashable {
        let rawValue: Int
        static let bold = Style(rawValue: 1)
        static let italic = Style(rawValue: 2)
        static let strike = Style(rawValue: 4)
        static let code = Style(rawValue: 8)
    }

    enum Inline: Equatable {
        case text(String, Style)
        case link(ChatLinkRule.Display)
        /// `<users/…>`: the member's name, or "someone"; never the raw id.
        case mention(String)
    }

    enum Block: Equatable {
        case paragraph([Inline])
        case bullet([Inline])
        case code(String)
    }

    static let maxScanLength = PlainTextLinks.maxScanLength
    static let maxLinks = PlainTextLinks.maxLinks
    static let maxDepth = 3

    /// `name(userId)` gives a member's display name for `<users/{id}>`.
    static func parse(_ raw: String, syntax: Syntax = .chat,
                      name: @escaping (String) -> String? = { _ in nil }) -> [Block] {
        let cleaned = ChatText.body(raw)
        let chars = Array(cleaned)
        let scanned = Array(chars.prefix(maxScanLength))
        let rest = chars.count > scanned.count ? String(chars[scanned.count...]) : ""
        var parser = Parser(syntax: syntax, name: name)
        var blocks: [Block] = []
        var paragraph: [String] = []
        func flush() {
            guard !paragraph.isEmpty else { return }
            blocks.append(.paragraph(parser.inlines(Array(paragraph.joined(separator: "\n")))))
            paragraph = []
        }
        let lines = String(scanned).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var index = 0
        while index < lines.count {
            let line = lines[index]
            if line.hasPrefix("```"),
               let close = line.count > 6 && line.hasSuffix("```")
                ? Optional(index) : lines[(index + 1)...].firstIndex(where: { $0.hasPrefix("```") }) {
                flush()
                if close == index {
                    blocks.append(.code(String(line.dropFirst(3).dropLast(3))))
                } else {
                    var body = [String(line.dropFirst(3))].filter { !$0.isEmpty }
                    body += lines[(index + 1)..<close]
                    blocks.append(.code(body.joined(separator: "\n")))
                }
                index = close + 1
                continue
            }
            if line.hasPrefix("* ") || line.hasPrefix("- ") {
                flush()
                blocks.append(.bullet(parser.inlines(Array(line.dropFirst(2)))))
            } else {
                paragraph.append(line)
            }
            index += 1
        }
        flush()
        if !rest.isEmpty { blocks.append(.paragraph([.text(rest, [])])) }
        return blocks
    }

    private struct Parser {
        let syntax: Syntax
        let name: (String) -> String?
        var links = 0

        /// Delimiters, longest first: `**` must win over `*` in Markdown.
        var delimiters: [(String, Style)] {
            switch syntax {
            case .chat: return [("*", .bold), ("_", .italic), ("~", .strike), ("`", .code)]
            case .markdown: return [("**", .bold), ("~~", .strike), ("*", .italic), ("`", .code)]
            }
        }

        mutating func inlines(_ text: [Character]) -> [Inline] {
            var out: [Inline] = []
            parse(text[...], style: [], depth: 0, into: &out)
            return merged(out)
        }

        /// Whether `token` starts at `index`, without copying.
        private func has(_ token: [Character], in text: ArraySlice<Character>, at index: Int) -> Bool {
            guard text.endIndex - index >= token.count else { return false }
            for (offset, character) in token.enumerated() where text[index + offset] != character {
                return false
            }
            return true
        }

        /// `table[i]`: the first index ≥ startIndex + i where `token` starts.
        private func nextTable(_ text: ArraySlice<Character>, _ token: [Character]) -> [Int] {
            let start = text.startIndex, count = text.count
            var table = [Int](repeating: Int.max, count: count + 1)
            var i = count - 1
            while i >= 0 {
                table[i] = has(token, in: text, at: start + i) ? start + i : table[i + 1]
                i -= 1
            }
            return table
        }

        private mutating func parse(_ text: ArraySlice<Character>, style: Style, depth: Int,
                                    into out: inout [Inline]) {
            let start = text.startIndex
            let delims = delimiters.map { (Array($0.0), $0.1) }
            let tables = delims.map { nextTable(text, $0.0) }
            let gt = nextTable(text, [">"])
            let closeBracket = nextTable(text, ["]", "("])
            let closeParen = nextTable(text, [")"])
            var plain = ""
            var i = text.startIndex
            func next(_ table: [Int], from index: Int) -> Int? {
                let offset = index - start
                guard offset <= text.count else { return nil }
                let found = table[offset]
                return found == Int.max ? nil : found
            }
            func emitPlain() {
                if !plain.isEmpty { out.append(.text(plain, style)); plain = "" }
            }
            scan: while i < text.endIndex {
                let c = text[i]
                // <url|text>, <url>, <users/id> (Chat syntax).
                if syntax == .chat, c == "<", let close = next(gt, from: i + 1), close > i + 1 {
                    let inner = String(text[(i + 1)..<close])
                    if inner.hasPrefix("users/") {
                        emitPlain()
                        let id = String(inner.dropFirst("users/".count))
                        out.append(.mention("@" + (name(id).map { ChatText.line($0) } ?? "someone")))
                        i = close + 1
                        continue
                    }
                    let parts = inner.split(separator: "|", maxSplits: 1).map(String.init)
                    if links < ChatMarkup.maxLinks, let url = parts.first,
                       let display = ChatLinkRule.display(url: url, text: parts.count > 1 ? parts[1] : nil) {
                        emitPlain()
                        links += 1
                        out.append(.link(display))
                        i = close + 1
                        continue
                    }
                }
                // [text](url) (Markdown syntax).
                if syntax == .markdown, c == "[", let mid = next(closeBracket, from: i + 1),
                   let close = next(closeParen, from: mid + 2) {
                    let label = String(text[(i + 1)..<mid])
                    let url = String(text[(mid + 2)..<close])
                    if links < ChatMarkup.maxLinks, !url.contains(" "),
                       let display = ChatLinkRule.display(url: url, text: label) {
                        emitPlain()
                        links += 1
                        out.append(.link(display))
                        i = close + 1
                        continue
                    }
                }
                for (index, (token, tokenStyle)) in delims.enumerated() {
                    let end = i + token.count
                    guard has(token, in: text, at: i) else { continue }
                    // An opener: not inside the same style, followed by a
                    // non-space; its closer the next occurrence, after a
                    // non-space. Else the delimiter is literal.
                    if !style.contains(tokenStyle), end < text.endIndex, !text[end].isWhitespace,
                       let close = next(tables[index], from: end), close > end,
                       !text[close - 1].isWhitespace {
                        emitPlain()
                        let inner = text[end..<close]
                        if tokenStyle == .code || depth >= ChatMarkup.maxDepth {
                            out.append(.text(String(inner), style.union(tokenStyle)))
                        } else {
                            parse(inner, style: style.union(tokenStyle), depth: depth + 1, into: &out)
                        }
                        i = close + token.count
                        continue scan
                    }
                    plain += String(token)
                    i = end
                    continue scan
                }
                plain.append(c)
                i += 1
            }
            emitPlain()
        }

        private func merged(_ items: [Inline]) -> [Inline] {
            var out: [Inline] = []
            for item in items {
                if case .text(let b, let s) = item, case .text(let a, let t)? = out.last, s == t {
                    out[out.count - 1] = .text(a + b, s)
                } else {
                    out.append(item)
                }
            }
            return out
        }
    }

    // MARK: Rendering

    /// One block as native attributed text. Links get `.link` (the app's
    /// link handler opens only http, https and mailto) and the host after
    /// them in secondary colour.
    static func attributed(_ inlines: [Inline]) -> AttributedString {
        var out = AttributedString()
        for inline in inlines {
            switch inline {
            case .text(let text, let style):
                var piece = AttributedString(text)
                var font = Font.body
                if style.contains(.code) { font = .body.monospaced() }
                if style.contains(.bold) { font = font.bold() }
                if style.contains(.italic) { font = font.italic() }
                piece.font = font
                if style.contains(.strike) { piece.strikethroughStyle = .single }
                out.append(piece)
            case .link(let display):
                var piece = AttributedString(display.text)
                piece.link = display.url
                piece.underlineStyle = .single
                out.append(piece)
                if let host = display.host {
                    var suffix = AttributedString(" (\(host))")
                    suffix.foregroundColor = .secondary
                    out.append(suffix)
                }
            case .mention(let name):
                var piece = AttributedString(name)
                piece.font = .body.bold()
                out.append(piece)
            }
        }
        return out
    }

    /// The list's preview line: the text, no formatting, one line.
    static func plain(_ blocks: [Block]) -> String {
        blocks.map { block -> String in
            switch block {
            case .code(let text): return text
            case .paragraph(let inlines), .bullet(let inlines):
                return inlines.map { inline -> String in
                    switch inline {
                    case .text(let text, _): return text
                    case .link(let d): return d.text
                    case .mention(let name): return name
                    }
                }.joined()
            }
        }.joined(separator: " ")
    }
}
