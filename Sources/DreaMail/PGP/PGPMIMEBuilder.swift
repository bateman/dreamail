import Foundation

/// The RFC 3156 envelopes of an outgoing message: `multipart/signed` around
/// the content entity and its detached signature (§5), and
/// `multipart/encrypted` around the ciphertext of that entity (§4).
///
/// Signing and encrypting are not done here. The caller takes the entity
/// from `entity(_:)`, hands exactly `Entity.bytes` to the engine, and passes
/// the engine's armored output back with the same entity; the message then
/// carries the very bytes that were signed or encrypted. Nothing here calls
/// an engine or reads the build switch: it only arranges bytes.
///
/// The envelope headers (`From`, `To`, `Subject`, threading) are those of
/// the plain message and stay outside, in cleartext and unsigned; inside
/// are only the content's own headers.
enum PGPMIMEBuilder {
    /// The `micalg` parameter (RFC 3156 §5): the hash of the signature.
    enum Micalg: String, Sendable {
        case sha256 = "pgp-sha256"
        case sha384 = "pgp-sha384"
        case sha512 = "pgp-sha512"
    }

    enum BuildError: Error, Equatable {
        /// The entity would not reach the recipient byte for byte: a byte
        /// outside 7-bit ASCII, a line break other than CRLF, a line over
        /// 998 characters, or trailing white space (RFC 3156 §3).
        case entityNotTransportSafe
        /// The engine's output is not one ASCII-armored block of the
        /// expected kind.
        case notArmored
        /// A line of the content starts like the envelope's delimiter.
        case boundaryInContent
        /// Bcc on an encrypted message (DEC-097): its recipients would be
        /// named in the packet everyone receives. Refused here too, below
        /// the compose window, so no path can send one.
        case bccNotAllowed
    }

    /// The content entity to sign or encrypt, checked transport-safe.
    /// Only `entity(_:)` makes one.
    struct Entity: Sendable, Equatable {
        let bytes: Data
        fileprivate init(bytes: Data) { self.bytes = bytes }
    }

    static let crlf = "\r\n"

    /// The content as the entity RFC 3156 signs or encrypts: canonical
    /// CRLF, 7-bit (base64 bodies, RFC 2047 attachment names).
    static func entity(_ content: MIMEBuilder.Content,
                       boundary: () -> String = MIMEBuilder.newBoundary) throws -> Entity {
        let bytes = MIMEBuilder.entity(content, boundary: boundary)
        guard isTransportSafe(bytes) else { throw BuildError.entityNotTransportSafe }
        return Entity(bytes: bytes)
    }

    /// The signed message: `entity` unchanged as the first part, the armored
    /// detached signature made over `entity.bytes` as the second.
    static func signed(_ envelope: MIMEBuilder.Envelope, entity: Entity, signature: Data,
                       micalg: Micalg,
                       boundary: () -> String = MIMEBuilder.newBoundary) throws -> Data {
        let outer = "pm-signed-\(boundary())"
        guard !hasDelimiterLine(entity.bytes, outer) else { throw BuildError.boundaryInContent }
        let armor = try canonicalArmor(signature, kind: "SIGNATURE", outer: outer)

        var head = MIMEBuilder.headerLines(envelope)
        head.append("Content-Type: multipart/signed; boundary=\"\(outer)\"; micalg=\(micalg.rawValue); "
                    + "protocol=\"\(PGPStructure.signatureProtocol)\"")
        // Ends with the delimiter line's own CRLF: the entity starts right
        // after it, and the CRLF before the next delimiter is not part of it.
        head += ["", "--\(outer)", ""]
        let tail = ["", "--\(outer)",
                    "Content-Type: \(PGPStructure.signatureProtocol); name=\"signature.asc\"",
                    "Content-Description: OpenPGP digital signature",
                    "Content-Disposition: attachment; filename=\"signature.asc\"",
                    "",
                    armor,
                    "--\(outer)--"]
        var raw = Data(head.joined(separator: crlf).utf8)
        raw.append(entity.bytes)
        raw.append(Data(tail.joined(separator: crlf).utf8))
        return raw
    }

    /// The encrypted message: the version part, then the armored
    /// ciphertext of an entity (encrypted, or signed and encrypted, by the
    /// engine).
    static func encrypted(_ envelope: MIMEBuilder.Envelope, ciphertext: Data,
                          boundary: () -> String = MIMEBuilder.newBoundary) throws -> Data {
        guard envelope.bcc.isEmpty else { throw BuildError.bccNotAllowed }
        let outer = "pm-encrypted-\(boundary())"
        let armor = try canonicalArmor(ciphertext, kind: "MESSAGE", outer: outer)
        var lines = MIMEBuilder.headerLines(envelope)
        lines += ["Content-Type: multipart/encrypted; boundary=\"\(outer)\"; "
                  + "protocol=\"\(PGPStructure.encryptedProtocol)\"",
                  "",
                  "--\(outer)",
                  "Content-Type: \(PGPStructure.encryptedProtocol)",
                  "Content-Description: PGP/MIME version identification",
                  "",
                  "Version: 1",
                  "",
                  "--\(outer)",
                  "Content-Type: application/octet-stream; name=\"encrypted.asc\"",
                  "Content-Description: OpenPGP encrypted message",
                  "Content-Disposition: inline; filename=\"encrypted.asc\"",
                  "",
                  armor,
                  "--\(outer)--"]
        return Data(lines.joined(separator: crlf).utf8)
    }

    // MARK: - Checks

    /// 7-bit, no control character but tab and CRLF, CRLF only, lines of at
    /// most 998 characters without trailing space or tab.
    static func isTransportSafe(_ data: Data) -> Bool {
        let b = [UInt8](data)
        var lineLength = 0
        for i in b.indices {
            let byte = b[i]
            switch byte {
            case 0x0D:
                guard i + 1 < b.count, b[i + 1] == 0x0A else { return false }
                if i > 0, b[i - 1] == 0x20 || b[i - 1] == 0x09 { return false }
            case 0x0A:
                guard i > 0, b[i - 1] == 0x0D else { return false }
                lineLength = 0
            case 0x00...0x08, 0x0B...0x0C, 0x0E...0x1F, 0x7F...:
                return false
            default:
                lineLength += 1
                if lineLength > 998 { return false }
            }
        }
        if let last = b.last, last == 0x20 || last == 0x09 { return false }
        return true
    }

    /// The armored block with CRLF line breaks and no trailing line break.
    /// LF or CRLF input; anything but one block of `kind`, in printable
    /// ASCII, is refused.
    private static func canonicalArmor(_ data: Data, kind: String, outer: String) throws -> String {
        guard !data.isEmpty, data.allSatisfy({ $0 >= 0x20 && $0 < 0x7F || $0 == 0x0A || $0 == 0x0D })
        else { throw BuildError.notArmored }
        // Foundation's split, not Swift's: "\r\n" is one Character, so a
        // Character split on "\n" would not break a CRLF line.
        var lines = String(decoding: data, as: UTF8.self)
            .components(separatedBy: "\n")
            .map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
        while lines.last?.isEmpty == true { lines.removeLast() }
        guard lines.first == "-----BEGIN PGP \(kind)-----", lines.last == "-----END PGP \(kind)-----",
              lines.filter({ $0.hasPrefix("-----") }).count == 2,
              lines.allSatisfy({ !$0.contains("\r") && $0.utf8.count <= 998 })
        else { throw BuildError.notArmored }
        guard !lines.contains(where: { $0.hasPrefix("--\(outer)") }) else {
            throw BuildError.boundaryInContent
        }
        return lines.joined(separator: crlf)
    }

    /// A line of `data` (CRLF-separated) that starts with `--boundary`.
    private static func hasDelimiterLine(_ data: Data, _ boundary: String) -> Bool {
        String(decoding: data, as: UTF8.self)
            .components(separatedBy: crlf)
            .contains { $0.hasPrefix("--\(boundary)") }
    }
}
