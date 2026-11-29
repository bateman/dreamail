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
    /// Above `PGPAttachments.maxSavedBytes` it is listed but cannot be saved.
    var canBeSaved: Bool { size <= PGPAttachments.maxSavedBytes }
}

/// Why a decrypted attachment was not saved. One text for every cause the
/// message could have produced: nothing reads as more harmless than another.
enum PGPAttachmentError: Error, Equatable, LocalizedError {
    /// The switch is off, the message is no longer decrypted, or the
    /// attachment is not one the pane listed.
    case unavailable
    /// Decrypted again, the attachment is not the one listed.
    case changed
    case tooLarge
    /// The destination is a symbolic link.
    case refusedDestination

    var errorDescription: String? {
        switch self {
        case .unavailable, .changed:
            return "DreaMail couldn’t save this attachment. Open the message again and retry."
        case .tooLarge:
            return "This attachment is too large to save (32 MB limit)."
        case .refusedDestination:
            return "DreaMail can’t save over a link. Choose another name or folder."
        }
    }
}

/// The attachments of a decrypted MIME entity: listing, extraction for a
/// save the user asked for, and the safe file name. Pure functions; the
/// reading pane reaches them only through `PGPCenter`.
enum PGPAttachments {
    /// The library's plaintext limit (`max_payload`): no attachment above it
    /// is written.
    static let maxSavedBytes = 32 * 1024 * 1024
    /// At most this many are listed; the rest are left out.
    static let maxListed = 100
    /// APFS and HFS+ limit for one path component, in UTF-8 bytes.
    static let maxFilenameBytes = 255
    static let fallbackFilename = "attachment"

    /// The attachments of `entity` (a decrypted message), in MIME order.
    static func list(inEntity entity: Data) -> [PGPDecryptedAttachment] {
        var out: [PGPDecryptedAttachment] = []
        forEachAttachment(in: entity) { index, part, body in
            out.append(PGPDecryptedAttachment(
                index: index, filename: safeFilename(rawFilename(part)),
                mimeType: part.contentType.mimeType, size: body.count,
                digest: Data(SHA256.hash(data: body))))
        }
        return out
    }

    /// The bytes of `attachment` in `entity`, only if the part at its
    /// position is still that attachment (same digest and size). Nil
    /// otherwise.
    static func data(of attachment: PGPDecryptedAttachment, inEntity entity: Data) -> Data? {
        var found: Data?
        forEachAttachment(in: entity) { index, _, body in
            guard index == attachment.index, body.count == attachment.size,
                  Data(SHA256.hash(data: body)) == attachment.digest else { return }
            found = body
        }
        return found
    }

    /// Walks the leaves that are attachments: `Content-Disposition:
    /// attachment`, or any part with a file name except a text part shown
    /// as the body. Multipart containers are not attachments; their
    /// children are.
    private static func forEachAttachment(in entity: Data,
                                          _ visit: (Int, RawMIMEPart, Data) -> Void) {
        var index = 0
        // Depth first, in MIME order; `RawMIME` bounds depth and part count.
        var pending = [RawMIME.parse(entity)]
        while let part = pending.popLast(), index < maxListed {
            if part.contentType.isMultipart {
                pending.append(contentsOf: part.children.reversed())
                continue
            }
            guard isAttachment(part) else { continue }
            visit(index, part, RawMIME.decodedBody(part, in: entity))
            index += 1
        }
    }

    private static func isAttachment(_ part: RawMIMEPart) -> Bool {
        let disposition = part.header("content-disposition")?.lowercased()
            .trimmingCharacters(in: .whitespaces) ?? ""
        if disposition.hasPrefix("attachment") { return true }
        guard rawFilename(part) != nil else { return false }
        let type = part.contentType.mimeType
        return type != "text/plain" && type != "text/html"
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
    /// formatting or bidirectional characters (an RTL override that shows
    /// `exe.pdf` for `fdp.exe`), no leading dots (hidden files, `..`), at
    /// most `maxFilenameBytes` of UTF-8 with the extension kept. Empty
    /// becomes `attachment`.
    static func safeFilename(_ raw: String?) -> String {
        var cleaned = String.UnicodeScalarView()
        for scalar in (raw ?? "").precomposedStringWithCanonicalMapping.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .unassigned:
                continue
            default:
                break
            }
            if scalar == "/" || scalar == "\\" || scalar == ":" {
                cleaned.append("_")
            } else if scalar.properties.isWhitespace {
                cleaned.append(" ")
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
    /// and nowhere else. Refuses a destination that is a symbolic link.
    static func write(_ data: Data, to destination: URL) throws {
        // The attributes of the link itself, not of what it points at.
        let existing = try? FileManager.default.attributesOfItem(atPath: destination.path)
        if existing?[.type] as? FileAttributeType == .typeSymbolicLink {
            throw PGPAttachmentError.refusedDestination
        }
        try data.write(to: destination, options: .atomic)
    }
}
