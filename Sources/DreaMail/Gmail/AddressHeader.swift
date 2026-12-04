import Foundation

/// The address headers DreaMail writes (From, To, Cc, Bcc), built so Gmail
/// takes them: one RFC 5322 mailbox per entry, a display name quoted or
/// RFC 2047-encoded as it needs, an IDN domain in its ASCII form, no empty
/// entry or stray separator, and long lists folded.
///
/// Gmail's `drafts.create` and `messages.send` refuse the whole message with
/// 400 "Invalid To header" for one bad mailbox. Compose chips are free text
/// (a half-typed `name@` becomes a chip on close), so the list is parsed
/// here and an entry that is not a mailbox is left out of the header
/// (`line`). Callers that must not lose it (send) check `invalid` first.
enum AddressHeader {
    struct Mailbox: Equatable {
        /// Display name as the user sees it (unquoted, decoded); may be empty.
        var name: String
        /// `local@domain`, as typed (the domain may be Unicode).
        var address: String
    }

    /// One entry of an address list: the text as given and, when it is a
    /// valid mailbox, the mailbox.
    struct Entry: Equatable {
        var text: String
        var mailbox: Mailbox?
    }

    // MARK: - Parsing

    /// The entries of an address list. Separators are `,` `;` and line
    /// breaks outside quoted strings, angle addresses and comments; empty
    /// entries (a trailing comma, `a@x.com,,b@x.com`, an empty group's
    /// `;`) are dropped.
    static func entries(_ list: String) -> [Entry] {
        split(list).map { Entry(text: $0, mailbox: mailbox($0)) }
    }

    /// The entries of `lists` that are not valid mailboxes, as given.
    static func invalid(_ lists: String...) -> [String] {
        invalid(lists)
    }

    static func invalid(_ lists: [String]) -> [String] {
        lists.flatMap(entries).filter { $0.mailbox == nil }.map(\.text)
    }

    /// True when `token` (one compose chip) is exactly one valid mailbox.
    static func isValidMailbox(_ token: String) -> Bool {
        let all = entries(token)
        return all.count == 1 && all[0].mailbox != nil
    }

    /// `text` as one mailbox (`Name <a@x.com>`, `"Last, First" <a@x.com>`,
    /// `a@x.com`, `a@x.com (Name)`); nil when its address is not valid.
    /// Commas are not separators here: a From line is one mailbox.
    static func mailbox(_ text: String) -> Mailbox? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let chars = Array(trimmed)
        if let (lt, gt) = angle(in: chars) {
            let address = String(chars[(lt + 1)..<gt]).trimmingCharacters(in: .whitespaces)
            let rest = String(chars[(gt + 1)...]).trimmingCharacters(in: .whitespaces)
            // Only a comment may follow the angle address.
            guard isValidAddress(address), rest.isEmpty || isComment(rest) else { return nil }
            var name = unquote(String(chars[..<lt]))
            if name.isEmpty, !rest.isEmpty { name = String(rest.dropFirst().dropLast()) }
            return Mailbox(name: cleanName(name), address: address)
        }
        // addr-spec, optionally followed by a `(comment)` naming it.
        var address = trimmed
        var name = ""
        if trimmed.hasSuffix(")"), let open = trimmed.firstIndex(of: "(") {
            name = String(trimmed[trimmed.index(after: open)..<trimmed.index(before: trimmed.endIndex)])
            address = trimmed[..<open].trimmingCharacters(in: .whitespaces)
        }
        guard isValidAddress(address) else { return nil }
        return Mailbox(name: cleanName(name), address: address)
    }

    /// Splits at top-level separators. An unterminated quote would turn the
    /// rest of the list into one entry, so the scan is redone ignoring
    /// quotes: `"Mario <m@x.com>, b@x.com` still yields `b@x.com`.
    private static func split(_ list: String) -> [String] {
        for honorQuotes in [true, false] {
            var pieces: [String] = []
            var current = ""
            var inQuote = false, escaped = false
            var angle = 0, paren = 0
            for ch in list {
                if inQuote {
                    current.append(ch)
                    if escaped { escaped = false }
                    else if ch == "\\" { escaped = true }
                    else if ch == "\"" { inQuote = false }
                    continue
                }
                switch ch {
                case "\"" where honorQuotes: inQuote = true
                case "<": angle += 1
                case ">": angle = max(0, angle - 1)
                case "(": paren += 1
                case ")": paren = max(0, paren - 1)
                case ",", ";", "\n", "\r", "\r\n":
                    if angle == 0 && paren == 0 {
                        pieces.append(current)
                        current = ""
                        continue
                    }
                default: break
                }
                current.append(ch)
            }
            if inQuote && honorQuotes { continue }
            pieces.append(current)
            return pieces.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        return []
    }

    /// The angle address of a name-addr: the last `<` outside quotes and
    /// comments and the first `>` after it. A name with an unterminated
    /// quote is read again with quotes as plain text.
    private static func angle(in chars: [Character]) -> (Int, Int)? {
        angle(in: chars, honorQuotes: true) ?? angle(in: chars, honorQuotes: false)
    }

    private static func angle(in chars: [Character], honorQuotes: Bool) -> (Int, Int)? {
        var inQuote = false, escaped = false, paren = 0
        var lt: Int?
        var gt: Int?
        for (i, ch) in chars.enumerated() {
            if inQuote {
                if escaped { escaped = false }
                else if ch == "\\" { escaped = true }
                else if ch == "\"" { inQuote = false }
                continue
            }
            switch ch {
            case "\"" where honorQuotes: inQuote = true
            case "(": paren += 1
            case ")": paren = max(0, paren - 1)
            case "<" where paren == 0: lt = i; gt = nil
            case ">" where paren == 0 && lt != nil && gt == nil: gt = i
            default: break
            }
        }
        guard let lt, let gt else { return nil }
        return (lt, gt)
    }

    private static func isComment(_ text: String) -> Bool {
        text.hasPrefix("(") && text.hasSuffix(")")
    }

    /// A display name as written: surrounding quotes removed, `\x` escapes
    /// resolved.
    private static func unquote(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 2, trimmed.hasPrefix("\""), trimmed.hasSuffix("\"") else {
            return trimmed
        }
        var out = ""
        var escaped = false
        for ch in trimmed.dropFirst().dropLast() {
            if escaped { out.append(ch); escaped = false }
            else if ch == "\\" { escaped = true }
            else { out.append(ch) }
        }
        return out
    }

    /// Control characters and line breaks become spaces; runs of white space
    /// collapse to one.
    private static func cleanName(_ name: String) -> String {
        let spaced = String(name.unicodeScalars.map { scalar -> Character in
            CharacterSet.controlCharacters.contains(scalar)
                || CharacterSet.newlines.contains(scalar) ? " " : Character(scalar)
        })
        return spaced.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    // MARK: - Validation

    /// ASCII characters allowed in a dot-atom (RFC 5322 `atext`).
    private static let atext = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789!#$%&'*+-/=?^_`{|}~")

    /// `local@domain` that Gmail takes: a dot-atom local part (or a quoted
    /// one) of at most 64 bytes, and a domain of at least two labels, each
    /// letters, digits and inner hyphens, with a non-numeric last label.
    /// Non-ASCII letters are allowed in both parts (RFC 6531/6532; the
    /// domain goes out in its `xn--` form). No white space or control
    /// characters anywhere.
    static func isValidAddress(_ address: String) -> Bool {
        guard address.utf8.count <= 254,
              let at = address.lastIndex(of: "@") else { return false }
        let local = String(address[..<at])
        let domain = String(address[address.index(after: at)...])
        return isValidLocalPart(local) && asciiDomain(domain) != nil
    }

    private static func isValidLocalPart(_ local: String) -> Bool {
        guard !local.isEmpty, local.utf8.count <= 64 else { return false }
        let scalars = local.unicodeScalars
        if local.count >= 2, local.hasPrefix("\""), local.hasSuffix("\"") {
            // quoted-string: printable characters and spaces, `\` escapes.
            var escaped = false
            for scalar in scalars.dropFirst().dropLast() {
                if CharacterSet.controlCharacters.contains(scalar) { return false }
                if escaped { escaped = false; continue }
                if scalar == "\\" { escaped = true }
                else if scalar == "\"" { return false }
            }
            return !escaped
        }
        guard !local.hasPrefix("."), !local.hasSuffix("."), !local.contains("..") else {
            return false
        }
        return scalars.allSatisfy { scalar in
            scalar == "." || atext.contains(scalar)
                || (scalar.value > 0x7F && !CharacterSet.whitespacesAndNewlines.contains(scalar)
                    && !CharacterSet.controlCharacters.contains(scalar)
                    && !CharacterSet.illegalCharacters.contains(scalar))
        }
    }

    /// The domain in ASCII (IDNA labels as `xn--` Punycode), lower-cased
    /// where it was Unicode; nil when it is not a host name.
    static func asciiDomain(_ domain: String) -> String? {
        guard !domain.isEmpty, domain.utf8.count <= 253 else { return nil }
        let labels = domain.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard labels.count >= 2 else { return nil }
        var out: [String] = []
        for label in labels {
            guard !label.isEmpty, !label.hasPrefix("-"), !label.hasSuffix("-") else { return nil }
            let ascii: String
            if label.unicodeScalars.allSatisfy(\.isASCII) {
                ascii = label
            } else {
                let normalized = label.precomposedStringWithCanonicalMapping.lowercased()
                guard normalized.unicodeScalars.allSatisfy({ scalar in
                    scalar.isASCII ? (CharacterSet.alphanumerics.contains(scalar) || scalar == "-")
                        : CharacterSet.alphanumerics.contains(scalar)
                            || CharacterSet.nonBaseCharacters.contains(scalar)
                }), let encoded = Punycode.encode(normalized) else { return nil }
                ascii = "xn--" + encoded
            }
            guard ascii.count <= 63, ascii.unicodeScalars.allSatisfy({ scalar in
                scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || scalar == "-")
            }) else { return nil }
            out.append(ascii)
        }
        // A top-level domain is never all digits (`a@1.2.3.4` is no host name).
        guard let tld = out.last, !tld.allSatisfy(\.isNumber) else { return nil }
        return out.joined(separator: ".")
    }

    // MARK: - Writing

    /// `field: mailbox, mailbox` for the valid entries of `list`, folded;
    /// nil when none is valid (the header is then left out: an empty `To:`
    /// is no address list).
    static func line(_ field: String, _ list: String) -> String? {
        let mailboxes = entries(list).compactMap(\.mailbox)
        guard !mailboxes.isEmpty else { return nil }
        return fold("\(field): " + mailboxes.map(render).joined(separator: ", "))
    }

    /// `From: mailbox` for a sender written as one mailbox (a name with an
    /// unquoted comma stays one name); nil when its address is not valid.
    static func fromLine(_ from: String) -> String? {
        mailbox(from).map { fold("From: " + render($0)) }
    }

    /// One mailbox as it goes in a header.
    static func render(_ mailbox: Mailbox) -> String {
        let address = renderAddress(mailbox.address)
        let name = cleanName(mailbox.name)
        guard !name.isEmpty, name.caseInsensitiveCompare(mailbox.address) != .orderedSame else {
            return address
        }
        return "\(phrase(name)) <\(address)>"
    }

    private static func renderAddress(_ address: String) -> String {
        guard let at = address.lastIndex(of: "@"),
              let domain = asciiDomain(String(address[address.index(after: at)...])) else {
            return address
        }
        return String(address[..<at]) + "@" + domain
    }

    /// A display name: plain words as they are, ASCII with specials as a
    /// quoted string, anything non-ASCII as RFC 2047 encoded words.
    static func phrase(_ name: String) -> String {
        if name.unicodeScalars.allSatisfy(\.isASCII) {
            let plain = name.unicodeScalars.allSatisfy { $0 == " " || atext.contains($0) }
            if plain { return name }
            let escaped = name.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            return "\"\(escaped)\""
        }
        return encodedWords(name)
    }

    /// RFC 2047 B-encoded words, each at most 75 characters (45 bytes of
    /// UTF-8 per word), split between characters, separated by spaces so
    /// the header can fold between them.
    static func encodedWords(_ text: String) -> String {
        var words: [String] = []
        var chunk = ""
        for ch in text {
            if chunk.utf8.count + String(ch).utf8.count > 45, !chunk.isEmpty {
                words.append(chunk)
                chunk = ""
            }
            chunk.append(ch)
        }
        if !chunk.isEmpty { words.append(chunk) }
        return words.map { "=?UTF-8?B?\(Data($0.utf8).base64EncodedString())?=" }
            .joined(separator: " ")
    }

    /// Folds a header line at spaces outside quoted strings and angle
    /// addresses, so each line stays within 78 bytes where it can
    /// (RFC 5322 §2.2.3). The fold is CRLF before the space.
    static func fold(_ line: String, limit: Int = 78) -> String {
        var lines: [String] = []
        var current = ""
        var pending = ""      // text since the last fold point
        var inQuote = false, escaped = false, angle = 0
        func flush() {
            if !current.isEmpty, current.utf8.count + pending.utf8.count > limit {
                lines.append(current)
                current = pending
            } else {
                current += pending
            }
            pending = ""
        }
        for ch in line {
            if ch == " ", !inQuote, angle == 0, !pending.isEmpty {
                flush()
            }
            pending.append(ch)
            if inQuote {
                if escaped { escaped = false }
                else if ch == "\\" { escaped = true }
                else if ch == "\"" { inQuote = false }
                continue
            }
            switch ch {
            case "\"": inQuote = true
            case "<": angle += 1
            case ">": angle = max(0, angle - 1)
            default: break
            }
        }
        flush()
        lines.append(current)
        return lines.joined(separator: "\r\n")
    }
}

/// RFC 3492 Punycode, the encoder only: IDN domains go out as `xn--` labels.
enum Punycode {
    private static let base = 36, tMin = 1, tMax = 26, skew = 38, damp = 700
    private static let initialBias = 72, initialN = 128

    static func encode(_ input: String) -> String? {
        let scalars = input.unicodeScalars.map(\.value)
        var output = scalars.filter { $0 < 0x80 }.map { Character(UnicodeScalar($0)!) }
        let basicCount = output.count
        var handled = basicCount
        if basicCount > 0 { output.append("-") }
        var n = initialN, delta = 0, bias = initialBias
        while handled < scalars.count {
            guard let m = scalars.filter({ $0 >= UInt32(n) }).min() else { return nil }
            let (product, overflow) = (Int(m) - n).multipliedReportingOverflow(by: handled + 1)
            guard !overflow else { return nil }
            delta += product
            n = Int(m)
            for c in scalars {
                if Int(c) < n { delta += 1 }
                if Int(c) == n {
                    var q = delta
                    var k = base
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

    private static func digit(_ d: Int) -> Character {
        Character(UnicodeScalar(UInt8(d < 26 ? d + 97 : d + 22)))
    }

    private static func adapt(_ delta: Int, _ points: Int, _ first: Bool) -> Int {
        var delta = first ? delta / damp : delta / 2
        delta += delta / points
        var k = 0
        while delta > ((base - tMin) * tMax) / 2 {
            delta /= base - tMin
            k += base
        }
        return k + (base - tMin + 1) * delta / (delta + skew)
    }
}
