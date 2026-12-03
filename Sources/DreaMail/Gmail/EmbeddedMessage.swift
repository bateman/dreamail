import Foundation

/// A `message/rfc822` part: a message attached to another one, such as the
/// `postacert.eml` of an Italian certified-mail (PEC) delivery or a forward
/// sent as an attachment.
///
/// As in Gmail, it is shown inline after the body of the message that
/// carries it (a short header block, then its own body, nested ones
/// recursively) and it is also listed as an .eml file. Its HTML joins the
/// outer body, so it is loaded by the same trusted wrapper, CSP and
/// remote-image rules as any message body (`HTMLBodyDocument`): no
/// separate path for untrusted markup.
struct EmbeddedMessage {
    /// Attached messages inside attached messages are shown this deep; any
    /// deeper one is only listed as a file.
    static let maxDepth = 8

    /// `gmailAttachmentId` prefix for an attached message without a Gmail
    /// attachment id: the part's path in the tree follows (`embedded:0.2`).
    /// Download reads the raw message and cuts the part out
    /// (`EmbeddedMessage.rawPart`).
    static let attachmentIdPrefix = "embedded:"

    /// Header lines shown above the attached message, in this order.
    static let shownHeaders = ["From", "To", "Cc", "Date", "Subject"]

    /// The attached message's own headers, from Gmail's tree.
    let headers: [GMessage.Header]
    /// Its plain text, attached messages inside it included.
    let text: String
    /// Its HTML (plain text made HTML when it has none), attached messages
    /// inside it included.
    let html: String

    init(headers: [GMessage.Header], text: String, html: String?) {
        self.headers = headers
        self.text = text
        self.html = html.map(Self.withoutStyleSheets) ?? Self.plainTextHTML(text)
    }

    func header(_ name: String) -> String {
        headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value ?? ""
    }

    /// Class of the block an attached message is shown in.
    static let blockClass = "dreamail-embedded-message"

    /// Start of the first attached-message block in a body.
    static let blockMarker = "<div class=\"\(blockClass)\""

    /// Start of the first attached message in a plain-text body.
    static let textSeparator = "\n\n---------- Attached message ----------\n"

    /// A body split before its first attached message: the message's own
    /// HTML, then the attached messages (empty when there are none).
    static func splitOuter(_ html: String) -> (outer: String, attached: String) {
        guard let start = html.range(of: blockMarker)?.lowerBound else { return (html, "") }
        return (String(html[..<start]), String(html[start...]))
    }

    /// The body shows an attached message. A sender can fake the marker,
    /// which only makes their own message stricter (`RemoteImagePolicy`).
    static func isShown(in html: String?) -> Bool {
        html?.contains(blockMarker) ?? false
    }

    /// The attached message's markup without style sheets: `<style>` (and
    /// `<link>`) apply to the whole document, so a third party's message
    /// could hide or restyle the text around it, the PEC envelope or the
    /// header block above it included. Its inline `style` attributes stay,
    /// boxed in by `contain:paint` on the block. Gmail scopes those sheets
    /// instead (DEC-125).
    static func withoutStyleSheets(_ html: String) -> String {
        var s = html.replacingOccurrences(
            of: #"<style\b[^>]*>[\s\S]*?</style\s*>"#, with: "",
            options: [.regularExpression, .caseInsensitive])
        // An unclosed `<style>` would read the rest of the document as CSS.
        s = s.replacingOccurrences(
            of: #"</?(style|link)\b[^>]*>"#, with: "",
            options: [.regularExpression, .caseInsensitive])
        return s
    }

    /// The shown header lines that have a value, as (label, value).
    var headerLines: [(String, String)] {
        Self.shownHeaders.compactMap { name in
            let value = header(name).trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? nil : (name, value)
        }
    }

    /// Header block, then the body. Every header value is escaped; the body
    /// is the attached message's own (untrusted) markup.
    var htmlBlock: String {
        let lines = headerLines.map { label, value in
            "<b>\(label):</b> \(ComposeLinks.escapeText(value))"
        }.joined(separator: "<br>")
        return "<div class=\"\(Self.blockClass)\" style=\"margin-top:16px;"
            + "padding-top:8px;border-top:1px solid #dadce0;contain:paint\">"
            + "<div class=\"dreamail-embedded-headers\" style=\"color:#5f6368;"
            + "font-size:0.9em;margin-bottom:12px\">\(lines)</div>"
            + "<div class=\"dreamail-embedded-body\">\(html)</div></div>"
    }

    var textBlock: String {
        let lines = headerLines.map { "\($0): \($1)" }.joined(separator: "\n")
        return Self.textSeparator + "\(lines)\n\n\(text)"
    }

    static func plainTextHTML(_ text: String) -> String {
        "<div style=\"white-space:pre-wrap\">\(ComposeLinks.escapeText(text))</div>"
    }

    /// The body of a message (or of an attached one) with its attached
    /// messages after it: the text gets their text, the HTML their blocks.
    /// A message with only HTML takes its text from it.
    static func joined(text: String, html: String?,
                       embedded: [EmbeddedMessage]) -> (text: String, html: String?) {
        var text = text
        if text.isEmpty, let html { text = MessageParser.stripHTML(html) }
        guard !embedded.isEmpty else { return (text, html) }
        let base = html ?? (text.isEmpty ? "" : plainTextHTML(text))
        return (text + embedded.map(\.textBlock).joined(),
                base + embedded.map(\.htmlBlock).joined())
    }

    /// The attachment row of an attached message: always an .eml file.
    static func attachmentRow(_ part: GMessage.Part, messageId: String,
                              path: [Int]) -> AttachmentRow {
        let given = (part.filename ?? "").trimmingCharacters(in: .whitespaces)
        let name: String
        if given.isEmpty {
            let subject = part.parts?.first?.headers?.first {
                $0.name.caseInsensitiveCompare("Subject") == .orderedSame
            }?.value ?? ""
            name = MessageActions.downloadFilename(subject: subject)
        } else {
            name = given.lowercased().hasSuffix(".eml") ? given : given + ".eml"
        }
        let id = part.body?.attachmentId.flatMap { $0.isEmpty ? nil : $0 }
            ?? attachmentIdPrefix + path.map(String.init).joined(separator: ".")
        return AttachmentRow(id: nil, messageId: messageId, gmailAttachmentId: id,
                             filename: name, mimeType: "message/rfc822",
                             size: part.body?.size ?? 0)
    }

    /// The part path of an `embedded:` attachment id, nil for any other id.
    static func path(fromAttachmentId id: String) -> [Int]? {
        guard id.hasPrefix(attachmentIdPrefix) else { return nil }
        let rest = id.dropFirst(attachmentIdPrefix.count)
        if rest.isEmpty { return [] }
        var path: [Int] = []
        for field in rest.split(separator: ".", omittingEmptySubsequences: false) {
            guard let index = Int(field), index >= 0 else { return nil }
            path.append(index)
        }
        return path
    }

    /// The bytes of the attached message at `path` (Gmail's part path) in a
    /// raw message, or nil when the path does not lead to one. In Gmail's
    /// tree an attached message has its root as only child (index 0); in
    /// the raw message that root is the part's body, read as a message.
    static func rawPart(in data: Data, path: [Int]) -> Data? {
        var data = data
        var node = RawMIME.parse(data)
        var depth = 0
        for index in path {
            if node.contentType.mimeType == "message/rfc822" {
                guard index == 0, depth < maxDepth else { return nil }
                depth += 1
                data = RawMIME.decodedBody(node, in: data)
                node = RawMIME.parse(data)
            } else {
                guard node.children.indices.contains(index) else { return nil }
                node = node.children[index]
            }
        }
        guard node.contentType.mimeType == "message/rfc822" else { return nil }
        return RawMIME.decodedBody(node, in: data)
    }
}
