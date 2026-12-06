import AppKit
import Foundation
import SwiftUI

// MARK: - Untrusted text

/// Cleaning for every piece of Chat text shown (`docs/chat-analysis.md`
/// §11): messages, display names, space names, the list's preview line.
/// Built on `CalendarInvite`'s rules for invitation text (controls, line
/// separators, bidi overrides and isolates), plus, on single lines too, the
/// characters that can hide or fake text: zero-width marks (U+200B, 200C,
/// 200E, 200F), word joiner and invisible operators, the byte-order mark,
/// tag characters and the Hangul fillers. The zero-width joiner (U+200D)
/// stays: emoji sequences need it, and it cannot reorder or hide text.
enum ChatText {
    /// Longest message the API accepts is 32,000 bytes; display names are
    /// far shorter. Bounds in Unicode scalars, as `CalendarInvite`.
    static let messageLimit = 32_000
    static let nameLimit = 200

    /// One line (names, the preview line): breaks and tabs become spaces.
    static func line(_ value: String, limit: Int = nameLimit) -> String {
        CalendarInvite.displaySafe(dropHidden(value), limit: limit)
    }

    /// A message body: line breaks and tabs kept.
    static func body(_ value: String, limit: Int = messageLimit) -> String {
        CalendarInvite.textSafe(dropHidden(value), limit: limit)
    }

    private static func dropHidden(_ value: String) -> String {
        guard value.unicodeScalars.contains(where: isHidden) else { return value }
        var out = String.UnicodeScalarView()
        out.append(contentsOf: value.unicodeScalars.lazy.filter { !isHidden($0) })
        return String(out)
    }

    private static func isHidden(_ u: Unicode.Scalar) -> Bool {
        switch u.value {
        case 0x200B, 0x200C, 0x200E, 0x200F, 0x2060...0x2064, 0xFEFF, 0xE0000...0xE007F,
             0x115F, 0x1160, 0x3164, 0xFFA0:
            return true
        default:
            return false
        }
    }
}

// MARK: - Links

/// How a link in a message is shown (§11, DEC-121): its text followed by
/// the real host in secondary style, the full URL in the message's tooltip.
/// The host comes from the parsed URL, never from the text; a link without
/// text, or whose text itself looks like an address, shows the parsed
/// destination instead (scheme, ASCII host, path: never the user-info part
/// and never Unicode look-alikes), so a link cannot show one place and open
/// another.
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
        let destination: String, shown: String
        if scheme == "mailto" {
            let address = String(trimmed.dropFirst("mailto:".count))
                .split(separator: "?", maxSplits: 1).first.map(String.init) ?? ""
            guard address.contains("@"), let domain = address.split(separator: "@").last,
                  let ascii = asciiHost(String(domain)) else { return nil }
            let local = address.split(separator: "@").dropLast().joined(separator: "@")
            destination = ChatText.line(local, limit: 64) + "@" + ascii
            shown = destination
        } else {
            guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let host = components.host, let ascii = asciiHost(host) else { return nil }
            destination = ascii
            let port = components.port.map { ":\($0)" } ?? ""
            shown = scheme + "://" + ascii + port + ChatText.line(components.path, limit: 200)
        }
        let text = ChatText.line(rawText ?? "")
        if text.isEmpty || looksLikeAddress(text) {
            return Display(text: shown, host: nil, url: url)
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
        // `URLComponents.host` is already decoded: no second decoding, and
        // no host with characters a host name cannot hold. DNS bounds
        // (253, 63) also bound the punycode encoder's work.
        guard !host.isEmpty, host.unicodeScalars.count <= 253,
              !host.unicodeScalars.contains(where: { "@ %/\\".unicodeScalars.contains($0)
                  || $0.properties.generalCategory == .control }) else { return nil }
        var labels: [String] = []
        for label in host.lowercased().split(separator: ".", omittingEmptySubsequences: false) {
            guard label.unicodeScalars.count <= 63 else { return nil }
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
/// `maxDepth`. A link candidate (`<…>`, `[…](…)`) holds no other opener
/// of its kind and spans at most `maxLinkSpan` characters, so no character
/// is examined by two candidates. The input bound is `ChatText.body`'s
/// (32,000 scalars).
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

    static let maxLinks = PlainTextLinks.maxLinks
    static let maxLinkSpan = 2_048
    static let maxDepth = 3

    /// `name(userId)` gives a member's display name for `<users/{id}>`.
    static func parse(_ raw: String, syntax: Syntax = .chat,
                      name: @escaping (String) -> String? = { _ in nil }) -> [Block] {
        let cleaned = ChatText.body(raw)
        var parser = Parser(syntax: syntax, name: name)
        var blocks: [Block] = []
        var paragraph: [String] = []
        func flush() {
            guard !paragraph.isEmpty else { return }
            blocks.append(.paragraph(parser.inlines(Array(paragraph.joined(separator: "\n")))))
            paragraph = []
        }
        let lines = cleaned.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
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
            nextTable(text) { has(token, in: text, at: $0) }
        }

        /// `table[i]`: the first index ≥ startIndex + i where `matches` holds.
        private func nextTable(_ text: ArraySlice<Character>, where matches: (Int) -> Bool) -> [Int] {
            let start = text.startIndex, count = text.count
            var table = [Int](repeating: Int.max, count: count + 1)
            var i = count - 1
            while i >= 0 {
                table[i] = matches(start + i) ? start + i : table[i + 1]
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
            let lt = nextTable(text, ["<"])
            let openBracket = nextTable(text, ["["])
            let closeBracket = nextTable(text, ["]", "("])
            let closeParen = nextTable(text, [")"])
            let space = nextTable(text) { text[$0].isWhitespace }
            let span = ChatMarkup.maxLinkSpan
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
                if syntax == .chat, c == "<", let close = next(gt, from: i + 1), close > i + 1,
                   close - i <= span, (next(lt, from: i + 1) ?? Int.max) > close {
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
                   mid - i <= span, (next(openBracket, from: i + 1) ?? Int.max) > mid,
                   let close = next(closeParen, from: mid + 2), close - mid <= span,
                   (next(openBracket, from: mid + 2) ?? Int.max) > close,
                   (next(space, from: mid + 2) ?? Int.max) > close {
                    let label = String(text[(i + 1)..<mid])
                    let url = String(text[(mid + 2)..<close])
                    if links < ChatMarkup.maxLinks,
                       let display = ChatLinkRule.display(url: url, text: label) {
                        emitPlain()
                        links += 1
                        out.append(.link(display))
                        i = close + 1
                        continue
                    }
                }
                // A bare address (`https://…`, `www.…`), as Google Chat shows
                // it: a link, and never styled inside (`_` in a path).
                if links < ChatMarkup.maxLinks, "hHwW".contains(c),
                   i == start || !(text[i - 1].isLetter || text[i - 1].isNumber) {
                    let token = String(text[i...].prefix { !$0.isWhitespace && $0 != "<" && $0 != ">" }.prefix(ChatMarkup.maxLinkSpan + 1))
                    // Over-long: stays text, never a link to a cut address.
                    if token.count <= ChatMarkup.maxLinkSpan, let found = PlainTextLinks.links(in: token).first, found.range.location == 0,
                       ["http", "https"].contains(found.url.scheme?.lowercased() ?? ""),
                       let display = ChatLinkRule.display(url: found.url.absoluteString, text: nil) {
                        emitPlain()
                        links += 1
                        out.append(.link(display))
                        i += (token as NSString).substring(with: found.range).count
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
                // SwiftUI and AppKit attributes both: the selectable text
                // view draws the AppKit ones (as `PlainTextLinks`).
                var piece = AttributedString(display.text)
                piece.link = display.url
                piece.foregroundColor = Color(nsColor: .linkColor)
                piece.underlineStyle = .single
                piece.appKit.foregroundColor = .linkColor
                piece.appKit.underlineStyle = .single
                out.append(piece)
                if let host = display.host {
                    var suffix = AttributedString(" (\(host))")
                    suffix.foregroundColor = .secondary
                    suffix.appKit.foregroundColor = .secondaryLabelColor
                    out.append(suffix)
                }
            case .mention(let name):
                // Google Chat web: the name in the accent colour, not bold.
                var piece = AttributedString(name)
                piece.font = .body
                piece.foregroundColor = .accentColor
                piece.appKit.foregroundColor = .controlAccentColor
                out.append(piece)
            }
        }
        return out
    }

    /// Every link's full URL, for the message's tooltip (§11).
    static func linkURLs(_ blocks: [Block]) -> [String] {
        blocks.flatMap { block -> [String] in
            switch block {
            case .code: return []
            case .paragraph(let inlines), .bullet(let inlines):
                return inlines.compactMap { inline in
                    if case .link(let display) = inline { return display.url.absoluteString }
                    return nil
                }
            }
        }
    }

    /// The text without formatting, links with their host: the preview line
    /// and VoiceOver's reading of a message, on one line; with `lines`,
    /// one line per block (Reply's quote, Copy text).
    static func plain(_ blocks: [Block], lines: Bool = false) -> String {
        blocks.map { block -> String in
            switch block {
            case .code(let text): return text
            case .paragraph(let inlines), .bullet(let inlines):
                return inlines.map { inline -> String in
                    switch inline {
                    case .text(let text, _): return text
                    // No label of its own: the real address, query included.
                    case .link(let d): return d.host.map { "\(d.text) (\($0))" } ?? d.url.absoluteString
                    case .mention(let name): return name
                    }
                }.joined()
            }
        }.joined(separator: lines ? "\n" : " ")
    }
}
