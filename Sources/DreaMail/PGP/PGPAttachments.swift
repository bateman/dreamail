import CryptoKit
import Foundation

/// An attachment found inside a decrypted OpenPGP message, as the reading
/// pane lists it. Metadata only: the decrypted bytes are not kept anywhere
/// (memory, disk, database, search index); a save decrypts the message
/// again and writes only the bytes whose digest is this one.
struct PGPDecryptedAttachment: Sendable, Equatable, Identifiable {
    /// Position among the message's attachments, in MIME order.
    let index: Int
    /// Safe to show and to offer as a file name (`PGPAttachments.safeFilename`).
    let filename: String
    /// From the decrypted part's `Content-Type`: what the sender declared,
    /// never used to open or preview anything.
    let mimeType: String
    /// Decoded size in bytes.
    let size: Int
    /// SHA-256 of the decoded bytes.
    let digest: Data

    var id: Int { index }
}

/// What the reading pane lists: at most `PGPAttachments.maxListed`, and how
/// many more the message holds.
struct PGPAttachmentListing: Sendable, Equatable {
    let shown: [PGPDecryptedAttachment]
    let notShown: Int

    static let empty = PGPAttachmentListing(shown: [], notShown: 0)
}

/// Why a decrypted attachment was not saved. One text for every cause the
/// message could have produced: nothing reads as more harmless than another.
enum PGPAttachmentError: Error, Equatable, LocalizedError {
    /// The switch is off, the message is no longer decrypted, or the
    /// attachment is not one the pane listed.
    case unavailable
    /// Decrypted again, the attachment is not the one listed.
    case changed
    /// The destination is a symbolic link.
    case refusedDestination
    /// Written, but the quarantine mark could not be set.
    case notQuarantined

    var errorDescription: String? {
        switch self {
        case .unavailable, .changed:
            return "DreaMail couldn’t save this attachment. Try again."
        case .refusedDestination:
            return "DreaMail can’t save over a link. Choose another name or folder."
        case .notQuarantined:
            return "The attachment was saved, but macOS couldn’t mark it as downloaded from the internet. Open it with care."
        }
    }
}

/// The attachments of a decrypted MIME entity: listing, extraction for a
/// save the user asked for, and the safe file name. Pure functions; the
/// reading pane reaches them only through `PGPCenter`.
///
/// No size limit of its own: the library already bounds the plaintext a
/// decryption returns, and an attachment is a part of it.
enum PGPAttachments {
    /// At most this many are listed; the rest are counted, not listed.
    static let maxListed = 100
    /// APFS and HFS+ limit for one path component, in UTF-8 bytes.
    static let maxFilenameBytes = 255
    static let fallbackFilename = "attachment"

    /// The attachments of `entity` (a decrypted message), in MIME order.
    static func list(inEntity entity: Data) -> PGPAttachmentListing {
        var out: [PGPDecryptedAttachment] = []
        let notShown = forEachAttachment(in: entity) { index, part, body in
            out.append(PGPDecryptedAttachment(
                index: index, filename: safeFilename(rawFilename(part)),
                mimeType: part.contentType.mimeType, size: body.count,
                digest: Data(SHA256.hash(data: body))))
        }
        return PGPAttachmentListing(shown: out, notShown: notShown)
    }

    /// The bytes of `attachment` in `entity`, only if the part at its
    /// position is still that attachment (same digest and size). Nil
    /// otherwise.
    static func data(of attachment: PGPDecryptedAttachment, inEntity entity: Data) -> Data? {
        var found: Data?
        _ = forEachAttachment(in: entity) { index, _, body in
            guard index == attachment.index, body.count == attachment.size,
                  Data(SHA256.hash(data: body)) == attachment.digest else { return }
            found = body
        }
        return found
    }

    /// Walks the leaves that are attachments, the first `maxListed` of
    /// them, and returns how many more there are. Every leaf is one except
    /// the part shown as the body (`PGPDisplay.bodyPart`), a text part with
    /// no name that is not marked as an attachment (the HTML alternative,
    /// say), a signature part (a signature inside the encryption, already
    /// checked), and a part whose non-empty body decodes to nothing (broken
    /// base64). Multipart containers are not attachments; their children are.
    private static func forEachAttachment(in entity: Data,
                                          _ visit: (Int, RawMIMEPart, Data) -> Void) -> Int {
        let root = RawMIME.parse(entity)
        let body = PGPDisplay.bodyPart(of: root)
        var index = 0
        var notShown = 0
        // Depth first, in MIME order; `RawMIME` bounds depth and part count.
        var pending = [root]
        while let part = pending.popLast() {
            if part.contentType.isMultipart {
                pending.append(contentsOf: part.children.reversed())
                continue
            }
            guard part.range != body?.range, isAttachment(part) else { continue }
            guard index < maxListed else {
                notShown += 1
                continue
            }
            let decoded = RawMIME.decodedBody(part, in: entity)
            if decoded.isEmpty, hasContent(RawMIME.bytes(entity, part.bodyRange)) { continue }
            visit(index, part, decoded)
            index += 1
        }
        return notShown
    }

    private static func isAttachment(_ part: RawMIMEPart) -> Bool {
        let type = part.contentType.mimeType
        if type == PGPStructure.signatureProtocol { return false }
        let disposition = part.header("content-disposition")?.lowercased()
            .trimmingCharacters(in: .whitespaces) ?? ""
        if disposition.hasPrefix("attachment") { return true }
        return !type.hasPrefix("text/") || rawFilename(part) != nil
    }

    private static func hasContent(_ bytes: Data) -> Bool {
        bytes.contains { ![0x20, 0x09, 0x0D, 0x0A].contains($0) }
    }

    // MARK: - File names

    /// The declared file name, decoded: RFC 2231 (`filename*`, with
    /// continuations) from `Content-Disposition`, then `filename`, then the
    /// `name` parameter of `Content-Type`; RFC 2047 encoded words undone.
    /// Unsafe as it is: always pass it through `safeFilename`.
    static func rawFilename(_ part: RawMIMEPart) -> String? {
        let disposition = part.header("content-disposition").map(MIMEContentType.parameters(of:)) ?? [:]
        for (parameters, key) in [(disposition, "filename"), (part.contentType.parameters, "name")] {
            if let extended = extendedValue(parameters, name: key), !extended.isEmpty { return extended }
            if let plain = parameters[key], !plain.isEmpty { return decodeEncodedWords(plain) }
        }
        return nil
    }

    /// A name that cannot leave the folder the user chose or mislead them:
    /// no path separators (`/`, `\`, `:` become `_`), no control,
    /// formatting, bidirectional or invisible characters (an RTL override
    /// that shows `exe.pdf` for `fdp.exe`; Hangul fillers or blanks that push
    /// `.command` out of sight after `invoice.pdf`), runs of spaces as one,
    /// no leading dots (hidden files, `..`), at most `maxFilenameBytes` of
    /// UTF-8 with the extension kept. Empty becomes `attachment`.
    static func safeFilename(_ raw: String?) -> String {
        var cleaned = String.UnicodeScalarView()
        for scalar in (raw ?? "").precomposedStringWithCanonicalMapping.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .unassigned:
                continue
            default:
                break
            }
            if scalar.properties.isDefaultIgnorableCodePoint || invisible.contains(scalar.value) { continue }
            if scalar == "/" || scalar == "\\" || scalar == ":" {
                cleaned.append("_")
            } else if scalar.properties.isWhitespace {
                if cleaned.last != " " { cleaned.append(" ") }
            } else {
                cleaned.append(scalar)
            }
        }
        var name = String(cleaned).trimmingCharacters(in: .whitespaces)
        while name.hasPrefix(".") { name.removeFirst() }
        while let last = name.last, last == "." || last == " " { name.removeLast() }
        name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return fallbackFilename }
        return truncated(name)
    }

    /// Blank-looking letters that are not default-ignorable everywhere:
    /// Hangul fillers, the halfwidth Hangul filler, the blank Braille pattern.
    private static let invisible: Set<UInt32> = [0x115F, 0x1160, 0x3164, 0xFFA0, 0x2800]

    /// Cut to `maxFilenameBytes`, keeping a short extension.
    private static func truncated(_ name: String) -> String {
        guard name.utf8.count > maxFilenameBytes else { return name }
        let ext = (name as NSString).pathExtension
        let keep = ext.isEmpty || ext.utf8.count > 16 ? "" : "." + ext
        var stem = keep.isEmpty ? name : String(name.dropLast(keep.count))
        while stem.utf8.count + keep.utf8.count > maxFilenameBytes { stem.removeLast() }
        let out = stem.trimmingCharacters(in: .whitespaces) + keep
        return out.isEmpty || out == keep ? fallbackFilename : out
    }

    /// RFC 2231: `name*=charset'lang'value` or `name*0*=…; name*1=…`.
    private static func extendedValue(_ parameters: [String: String], name: String) -> String? {
        var bytes = Data()
        var charset: String?
        if let single = parameters[name + "*"] {
            return decodeExtended(single, first: true, charset: &charset, into: &bytes)
                ? decodeCharset(bytes, charset) : nil
        }
        guard parameters[name + "*0"] != nil || parameters[name + "*0*"] != nil else { return nil }
        for n in 0..<64 {
            if let encoded = parameters["\(name)*\(n)*"] {
                guard decodeExtended(encoded, first: n == 0, charset: &charset, into: &bytes) else { return nil }
            } else if let plain = parameters["\(name)*\(n)"] {
                bytes.append(Data(plain.utf8))
            } else {
                break
            }
        }
        return decodeCharset(bytes, charset)
    }

    private static func decodeExtended(_ value: String, first: Bool, charset: inout String?,
                                       into bytes: inout Data) -> Bool {
        var encoded = Substring(value)
        if first {
            let pieces = value.split(separator: "'", maxSplits: 2, omittingEmptySubsequences: false)
            guard pieces.count == 3 else { return false }
            charset = String(pieces[0])
            encoded = pieces[2]
        }
        guard let decoded = percentDecoded(encoded) else { return false }
        bytes.append(decoded)
        return true
    }

    private static func percentDecoded(_ text: Substring) -> Data? {
        var out = Data()
        var utf8 = Array(text.utf8)[...]
        while let byte = utf8.popFirst() {
            guard byte == UInt8(ascii: "%") else { out.append(byte); continue }
            guard utf8.count >= 2,
                  let value = UInt8(String(decoding: utf8.prefix(2), as: UTF8.self), radix: 16) else { return nil }
            out.append(value)
            utf8 = utf8.dropFirst(2)
        }
        return out
    }

    private static func decodeCharset(_ bytes: Data, _ charset: String?) -> String {
        let name = (charset ?? "").split(separator: "*").first.map(String.init) ?? ""
        let safe = name.allSatisfy { $0.isLetter || $0.isNumber || "-_.:".contains($0) } ? name : ""
        return MessageParser.decodeText(bytes, contentType: safe.isEmpty ? nil : "text/plain; charset=\(safe)")
            ?? String(decoding: bytes, as: UTF8.self)
    }

    /// RFC 2047 encoded words (`=?charset?B|Q?text?=`), with the space
    /// between two adjacent words dropped. Anything else is kept.
    static func decodeEncodedWords(_ text: String) -> String {
        guard text.contains("=?"),
              let pattern = try? NSRegularExpression(pattern: #"=\?([^?\s]+)\?([bBqQ])\?([^?\s]*)\?="#)
        else { return text }
        let ns = text as NSString
        var out = ""
        var cursor = 0
        var lastWasWord = false
        for match in pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let between = ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            if !(lastWasWord && between.allSatisfy(\.isWhitespace)) { out += between }
            let charset = ns.substring(with: match.range(at: 1))
            let encoding = ns.substring(with: match.range(at: 2)).lowercased()
            let payload = ns.substring(with: match.range(at: 3))
            let bytes: Data?
            if encoding == "b" {
                bytes = Data(base64Encoded: payload, options: .ignoreUnknownCharacters)
            } else {
                bytes = RawMIME.decodeQuotedPrintable(Data(payload.replacingOccurrences(of: "_", with: " ").utf8))
            }
            if let bytes {
                out += decodeCharset(bytes, charset)
            } else {
                out += ns.substring(with: match.range)
            }
            cursor = match.range.location + match.range.length
            lastWasWord = true
        }
        out += ns.substring(from: cursor)
        return out
    }

    // MARK: - Writing

    /// Writes `data` to `destination`, which the user picked in a save panel,
    /// and nowhere else, then marks it quarantined. Refuses a destination
    /// that is a symbolic link. The file is not revealed in the Finder
    /// afterwards, on purpose: the Finder would draw a thumbnail of the
    /// decrypted content.
    static func write(_ data: Data, to destination: URL) throws {
        // The attributes of the link itself, not of what it points at.
        let existing = try? FileManager.default.attributesOfItem(atPath: destination.path)
        if existing?[.type] as? FileAttributeType == .typeSymbolicLink {
            throw PGPAttachmentError.refusedDestination
        }
        try data.write(to: destination, options: .atomic)
        guard quarantine(destination) else { throw PGPAttachmentError.notQuarantined }
    }

    static let quarantineAttribute = "com.apple.quarantine"

    /// `com.apple.quarantine` without the "user approved" bit, as for any
    /// saved attachment (the attachment cache's `markQuarantined`), on the file itself
    /// (never through a link). False when it could not be set.
    static func quarantine(_ url: URL) -> Bool {
        let stamp = String(format: "%08x", UInt32(truncatingIfNeeded: Int(Date().timeIntervalSince1970)))
        let value = "0001;\(stamp);DreaMail;\(UUID().uuidString)"
        return value.withCString { cstr in
            setxattr(url.path, quarantineAttribute, cstr, strlen(cstr), 0, XATTR_NOFOLLOW) == 0
        }
    }
}
