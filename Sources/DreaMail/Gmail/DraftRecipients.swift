import Foundation

/// Recipients of a draft that are not email addresses (a half-typed
/// `name@`), kept with the draft as Gmail on the web keeps its red chips:
/// the draft reopens with them, even after a relaunch, and only Send
/// refuses them (`RecipientCheck`).
///
/// Gmail's API refuses the whole draft for one such entry in To, Cc or Bcc
/// (DEC-130), so `AddressHeader.line` leaves them out of those headers and
/// they travel in a header of their own, put back when the draft is read.
/// Each entry is `field:text`, the text percent-encoded (ASCII only, no
/// spaces), the entries separated by folding white space. To and Cc only:
/// the draft could still be sent from Gmail, header included, and a Bcc
/// entry must never reach the other recipients.
enum DraftRecipients {
    static let headerName = "X-DreaMail-Invalid-Recipients"

    /// At most this many entries, each at most this many encoded bytes, so
    /// the header stays small and every line under RFC 5322's 998.
    static let maxEntries = 50
    static let maxEncodedEntry = 600

    private static let fields = ["To", "Cc"]
    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    /// The header line for the invalid entries of the lists, folded; nil
    /// when there are none (always on a send: `RecipientCheck` refuses them
    /// first).
    static func headerLine(to: String, cc: String) -> String? {
        var tokens: [String] = []
        for (field, list) in zip(fields, [to, cc]) {
            for text in AddressHeader.invalid(list) {
                guard let encoded = encode(text) else { continue }
                tokens.append("\(field.lowercased()):\(encoded)")
            }
        }
        guard !tokens.isEmpty else { return nil }
        // Folded between entries at 78 bytes; one entry may run longer.
        let start = "\(headerName):"
        var lines: [String] = []
        var line = start
        for token in tokens.prefix(maxEntries) {
            if line != start, line.utf8.count + 1 + token.utf8.count > 78 {
                lines.append(line)
                line = ""
            }
            line += " " + token
        }
        lines.append(line)
        return lines.joined(separator: "\r\n")
    }

    /// The draft's To and Cc with the kept entries added back after the
    /// valid ones. Only entries that are still not addresses come back, so
    /// the header can never add a recipient a message would be sent to.
    static func restore(to: String, cc: String, header: String) -> (to: String, cc: String) {
        var lists = [to, cc]
        var seen = Set(lists.flatMap(AddressHeader.entries).map(\.text))
        let tokens = header.split(whereSeparator: { $0.isWhitespace || $0.isNewline })
        for token in tokens.prefix(maxEntries) {
            guard let colon = token.firstIndex(of: ":"),
                  let index = fields.firstIndex(where: {
                      $0.caseInsensitiveCompare(token[..<colon]) == .orderedSame }),
                  let decoded = token[token.index(after: colon)...].removingPercentEncoding
            else { continue }
            let text = decoded.unicodeScalars
                .map { CharacterSet.controlCharacters.contains($0) ? " " : String($0) }
                .joined().trimmingCharacters(in: .whitespaces)
            // One entry, still not a mailbox, not already in the lists.
            let entries = AddressHeader.entries(text)
            guard entries.count == 1, entries[0].mailbox == nil,
                  !seen.contains(entries[0].text) else { continue }
            seen.insert(entries[0].text)
            lists[index] = lists[index].trimmingCharacters(in: .whitespaces).isEmpty
                ? entries[0].text : lists[index] + ", " + entries[0].text
        }
        return (lists[0], lists[1])
    }

    /// A draft's recipients as compose chips: a mailbox as its address, an
    /// entry that is not one as typed, so it comes back red (as Gmail keeps
    /// it) instead of being lost at the next save.
    static func chips(_ header: String) -> [String] {
        AddressHeader.entries(header).map { entry in
            entry.mailbox == nil ? entry.text : MessageParser.emailAddress(entry.text)
        }
    }

    /// Percent-encoded, clipped to whole characters under the cap.
    private static func encode(_ text: String) -> String? {
        var text = String(text.prefix(maxEncodedEntry))
        while !text.isEmpty {
            if let encoded = text.addingPercentEncoding(withAllowedCharacters: unreserved),
               encoded.utf8.count <= maxEncodedEntry {
                return encoded
            }
            text.removeLast()
        }
        return nil
    }
}
