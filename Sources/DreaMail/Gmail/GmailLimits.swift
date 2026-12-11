import Foundation

/// Ceilings on what DreaMail decodes from Gmail, so a malformed or hostile
/// message cannot make a sync pass decode or walk without bound (issue #384).
/// Each one sits well above Gmail's own documented limit, so no message Gmail
/// delivers is refused (DEC-200). A message over a limit is skipped like a
/// permanent per-message error (`MissingMessages`, counted as not downloaded
/// in the status line); in a whole-thread fetch it is left out of the
/// thread. The rest of the sync goes on. Pure — tested.
enum GmailLimits {
    enum Kind: String, Sendable {
        case responseBytes, headerBytes, mimeParts, mimeDepth
    }

    /// Gmail receives messages of up to 70 MB after encoding (Workspace
    /// Enterprise Plus; 50 MB otherwise). `format=raw` returns that as
    /// base64url, 4/3 larger (~93 MB), inside JSON: 128 MiB leaves a margin.
    static let maxResponseBytes = 128 * 1024 * 1024
    /// Gmail caps all headers of one message at 500 KB: twice that.
    static let maxHeaderBytes = 1024 * 1024
    /// Gmail accepts at most 500 attachments per message; multipart
    /// containers and inline parts come on top: ten times that.
    static let maxMimeParts = 5_000
    /// Gmail documents no nesting limit; this is Postfix's default
    /// `mime_nesting_limit`, which real mail passes through every day.
    static let maxMimeDepth = 100

    static func responseFits(bytes: Int) -> Bool { bytes <= maxResponseBytes }

    /// The first limit `message` breaks, or nil. Headers counted are the
    /// message's own (the top-level header block, as Gmail counts them);
    /// the walk never goes deeper than `maxMimeDepth` + 1 levels.
    static func violation(in message: GMessage) -> Kind? {
        guard let root = message.payload else { return nil }
        let headerBytes = (root.headers ?? []).reduce(0) {
            $0 + $1.name.utf8.count + $1.value.utf8.count
        }
        if headerBytes > maxHeaderBytes { return .headerBytes }
        var count = 0
        func walk(_ part: GMessage.Part, depth: Int) -> Kind? {
            count += 1
            if count > maxMimeParts { return .mimeParts }
            if depth > maxMimeDepth { return .mimeDepth }
            for child in part.parts ?? [] {
                if let kind = walk(child, depth: depth + 1) { return kind }
            }
            return nil
        }
        return walk(root, depth: 1)
    }
}
