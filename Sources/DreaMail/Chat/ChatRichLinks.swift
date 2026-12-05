import Foundation

/// A Google object linked in a message (`RICH_LINK` annotation): Drive file,
/// Chat space, Gmail message, Meet space, Calendar event. The API gives the
/// type and the address, never a title: the chip shows the type's icon and
/// the link, with no network call (DEC-121).
struct ChatRichLink: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case drive, chatSpace, gmail, meet, calendar

        init?(apiType: String?) {
            switch apiType {
            case "DRIVE_FILE": self = .drive
            case "CHAT_SPACE": self = .chatSpace
            case "GMAIL_MESSAGE": self = .gmail
            case "MEET_SPACE": self = .meet
            case "CALENDAR_EVENT": self = .calendar
            default: return nil
            }
        }

        var title: String {
            switch self {
            case .drive: return "Drive file"
            case .chatSpace: return "Chat space"
            case .gmail: return "Gmail message"
            case .meet: return "Meet"
            case .calendar: return "Calendar event"
            }
        }

        var symbol: String {
            switch self {
            case .drive: return "doc.fill"
            case .chatSpace: return "bubble.left.and.bubble.right.fill"
            case .gmail: return "envelope.fill"
            case .meet: return "video.fill"
            case .calendar: return "calendar"
            }
        }
    }

    let kind: Kind
    let uri: String
}

enum ChatRichLinks {
    static let maxPerMessage = 10

    /// The message's rich links, and its text without the ones the text
    /// itself shows: `startIndex` and `length` count UTF-16 code units, and
    /// are 0 for Workspace chips (then the text keeps its address, which
    /// shows as an ordinary link). Only http and https addresses pass
    /// `ChatLinkRule`; the rest are dropped.
    static func extract(_ message: GChatMessage) -> (links: [ChatRichLink], text: String) {
        let text = message.text ?? ""
        var links: [ChatRichLink] = []
        var cuts: [Range<Int>] = []
        let units = Array(text.utf16)
        for annotation in message.annotations ?? [] where annotation.type == "RICH_LINK" {
            guard links.count < maxPerMessage,
                  let meta = annotation.richLinkMetadata,
                  let kind = ChatRichLink.Kind(apiType: meta.richLinkType),
                  let uri = meta.uri,
                  let shown = ChatLinkRule.display(url: uri, text: nil),
                  ["http", "https"].contains(shown.url.scheme?.lowercased() ?? "") else { continue }
            let address = shown.url.absoluteString
            if !links.contains(where: { $0.uri == address }) { links.append(ChatRichLink(kind: kind, uri: address)) }
            // Cut the covered text only when it is the address itself.
            if let start = annotation.startIndex, let length = annotation.length, start >= 0, length > 0,
               start <= units.count - length,
               !cuts.contains(where: { $0.overlaps(start..<(start + length)) }),
               String(decoding: units[start..<(start + length)], as: UTF16.self) == uri {
                cuts.append(start..<(start + length))
            }
        }
        var kept = units
        for cut in cuts.sorted(by: { $0.lowerBound > $1.lowerBound }) { kept.removeSubrange(cut) }
        let rest = String(decoding: kept, as: UTF16.self).trimmingCharacters(in: .whitespacesAndNewlines)
        // A message that is only the link: the chip stands for it.
        return (links, links.contains { $0.uri == rest } ? "" : rest)
    }
}
