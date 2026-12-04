import AppKit
import Foundation
import SwiftUI

/// Link detection for plain-text message bodies shown in a SwiftUI `Text`,
/// and for the text nodes of HTML bodies (`HTMLAutolink`).
///
/// The body is untrusted. Only `http`, `https` and `mailto` become links, and
/// the visible text of a link is always its destination (a bare address gets
/// `mailto:` in front, a bare `www.` host gets `http://`, as in Gmail), so a
/// link cannot show one target and open another.
enum PlainTextLinks {
    struct Link: Equatable {
        /// UTF-16 range in the source text.
        let range: NSRange
        let url: URL
    }

    /// Only this many UTF-16 units from the start are scanned; the rest of a
    /// huge body stays plain text.
    static let maxScanLength = 200_000
    /// Bound on attributed runs: `Text` layout slows with thousands of them.
    static let maxLinks = 1_000

    private static let allowedSchemes: Set<String> = ["http", "https", "mailto"]

    /// Brackets are allowed inside (`…/Swift_(language)`); `trimmed` removes
    /// the unbalanced ones at the end. A bare `www.` must not continue a
    /// longer token (`x.www.a.com`, `a@www.b.com`). One character class, no
    /// nested quantifier: linear time on any input.
    private static let urlRegex: NSRegularExpression = {
        try! NSRegularExpression(
            pattern: #"(?i)(?:\b(?:https?://|mailto:)|(?<![\w.@/\-])www\.)[^\s<>"]+"#)
    }()

    /// ASCII mailbox with a dotted domain. The lookbehind keeps a match from
    /// starting inside a longer token; the lookahead rejects `git@host:path`.
    private static let emailRegex: NSRegularExpression = {
        try! NSRegularExpression(
            pattern: #"(?<![\w.+\-/:@=])[A-Za-z0-9][A-Za-z0-9._+\-]{0,63}@(?:[A-Za-z0-9](?:[A-Za-z0-9\-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,24}(?![\w@\-]|\.\w|:[\w/~])"#)
    }()

    /// Sentence punctuation and closing quotes, typographic ones included.
    private static let trailingPunctuation = Set(".,;:!?'\"\u{2019}\u{201D}\u{00BB}".utf16)
    private static let closers: [unichar: unichar] = [
        0x29: 0x28,  // ) (
        0x5D: 0x5B,  // ] [
        0x7D: 0x7B,  // } {
    ]

    // MARK: - Detection

    /// Links in `text`, sorted by position, never overlapping.
    static func links(in text: String) -> [Link] {
        // Cheap reject: most bodies with no link have neither marker.
        guard text.contains("@") || text.contains("://")
                || text.range(of: "www.", options: .caseInsensitive) != nil else { return [] }
        let ns = text as NSString
        let scan = NSRange(location: 0, length: min(ns.length, maxScanLength))
        let truncated = scan.length < ns.length

        var found: [Link] = []
        var urlSpans: [NSRange] = []
        urlRegex.enumerateMatches(in: text, options: [], range: scan) { match, _, stop in
            guard let match else { return }
            // `www.a.com@b.com` is an address, as in Gmail, not a web link
            // whose host is `b.com`: leave it to the address pass.
            if isBareWWWWithUserInfo(match.range, in: ns) { return }
            urlSpans.append(match.range)
            // A match that runs into the cap may be the front of a longer URL.
            if truncated, NSMaxRange(match.range) == scan.length { return }
            guard let range = trimmed(match.range, in: ns),
                  let url = linkURL(ns.substring(with: range)),
                  isOpenable(url) else { return }
            found.append(Link(range: range, url: url))
            if found.count >= maxLinks { stop.pointee = true }
        }
        if found.count < maxLinks {
            var nextURL = 0
            emailRegex.enumerateMatches(in: text, options: [], range: scan) { match, _, stop in
                guard let match else { return }
                if truncated, NSMaxRange(match.range) == scan.length { return }
                // Part of a URL (`?email=a@b.com`, `mailto:a@b.com`).
                // Both regexes enumerate in source order, so each URL span
                // can be retired once its end is behind this address.
                while nextURL < urlSpans.count, NSMaxRange(urlSpans[nextURL]) <= match.range.location {
                    nextURL += 1
                }
                if nextURL < urlSpans.count, urlSpans[nextURL].location < NSMaxRange(match.range) {
                    return
                }
                guard let url = URL(string: "mailto:" + ns.substring(with: match.range))
                else { return }
                found.append(Link(range: match.range, url: url))
                if found.count >= maxLinks { stop.pointee = true }
            }
        }
        return found.sorted { $0.range.location < $1.range.location }
    }

    /// Drop sentence punctuation and unbalanced closing brackets from the end
    /// of a URL match: `(see https://a.com/x).` links `https://a.com/x`.
    private static func trimmed(_ range: NSRange, in ns: NSString) -> NSRange? {
        var r = range
        while r.length > 0, trailingPunctuation.contains(ns.character(at: NSMaxRange(r) - 1)) {
            r.length -= 1
        }
        guard r.length > 0 else { return nil }
        // Ordinary URLs need no scan of their interior.
        guard closers[ns.character(at: NSMaxRange(r) - 1)] != nil else { return r }
        var counts: [unichar: Int] = [:]
        for i in r.location..<NSMaxRange(r) {
            let ch = ns.character(at: i)
            if closers[ch] != nil || closers.values.contains(ch) {
                counts[ch, default: 0] += 1
            }
        }
        while r.length > 0 {
            let last = ns.character(at: NSMaxRange(r) - 1)
            if trailingPunctuation.contains(last) {
                r.length -= 1
            } else if let opener = closers[last],
                      counts[last, default: 0] > counts[opener, default: 0] {
                counts[last, default: 0] -= 1
                r.length -= 1
            } else {
                break
            }
        }
        return r.length > 0 ? r : nil
    }

    /// A bare `www.` match with an `@` before its first `/`.
    private static func isBareWWWWithUserInfo(_ range: NSRange, in ns: NSString) -> Bool {
        guard range.length > 4,
              ns.substring(with: NSRange(location: range.location, length: 4)).lowercased() == "www."
        else { return false }
        let at = ns.range(of: "@", options: [], range: range)
        guard at.location != NSNotFound else { return false }
        let slash = ns.range(of: "/", options: [], range: range)
        return slash.location == NSNotFound || at.location < slash.location
    }

    /// `www.example.com/x` opens as `http://www.example.com/x`, as in Gmail,
    /// and only when the host looks real (known TLD, as compose autolink).
    private static func linkURL(_ matched: String) -> URL? {
        guard matched.prefix(4).lowercased() == "www." else { return URL(string: matched) }
        guard let url = URL(string: "http://" + matched), let host = url.host,
              TextDirection.isLinkableHost(host) else { return nil }
        return url
    }

    private static func isOpenable(_ url: URL) -> Bool {
        switch (url.scheme ?? "").lowercased() {
        case "http", "https":
            return !(url.host ?? "").isEmpty
        case "mailto":
            return url.absoluteString.count > "mailto:".count
        default:
            return false
        }
    }

    // MARK: - Attributed text

    /// `text` unchanged, with `.link` on each detected range, coloured with
    /// the accent's text colour. Memoized per accent: the reading pane asks
    /// again on every view update.
    static func attributed(_ text: String, accent: MailAccent = .default) -> AttributedString {
        let key = "\(accent.custom?.hexString ?? "default")\u{0}\(text)" as NSString
        if let hit = cache.object(forKey: key) { return hit.value }
        let value = buildAttributed(text, accent: accent)
        cache.setObject(Box(value), forKey: key, cost: key.length)
        return value
    }

    private static func buildAttributed(_ text: String, accent: MailAccent) -> AttributedString {
        let found = links(in: text)
        guard !found.isEmpty else { return AttributedString(text) }
        let ns = text as NSString
        var out = AttributedString()
        var cursor = 0
        for link in found {
            if link.range.location > cursor {
                out.append(AttributedString(ns.substring(
                    with: NSRange(location: cursor, length: link.range.location - cursor))))
            }
            var piece = AttributedString(ns.substring(with: link.range))
            piece.link = link.url
            // SwiftUI `Text` draws the SwiftUI color. The selectable text
            // view draws the AppKit color. Set both, or the link stays black.
            piece.foregroundColor = accent.text
            piece.underlineStyle = .single
            piece.appKit.foregroundColor = accent.nsColor(\.text)
            piece.appKit.underlineStyle = .single
            out.append(piece)
            cursor = NSMaxRange(link.range)
        }
        if cursor < ns.length {
            out.append(AttributedString(ns.substring(from: cursor)))
        }
        return out
    }

    private final class Box {
        let value: AttributedString
        init(_ value: AttributedString) { self.value = value }
    }

    private static let cache: NSCache<NSString, Box> = {
        let cache = NSCache<NSString, Box>()
        cache.countLimit = 32
        cache.totalCostLimit = 4_000_000
        return cache
    }()

    // MARK: - Opening

    /// The URL to hand to the system for a clicked link, or nil to keep the
    /// click inert. Same scheme allow-list as `ExternalLinkRecovery`, without
    /// its schemeless-host recovery: every link here was built with a scheme.
    static func externalURL(for url: URL) -> URL? {
        allowedSchemes.contains((url.scheme ?? "").lowercased()) ? url : nil
    }
}
