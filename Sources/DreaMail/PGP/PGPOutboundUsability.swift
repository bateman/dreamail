import CryptoKit
import Foundation

/// Whether a key can be used outbound with this app (DEC-097): signing only
/// with native Ed25519 or P-256 subkeys whose secret half is protected with
/// Argon2id and AES-GCM; encryption only to keys with an X25519 or P-256
/// encryption subkey that take SEIPD v2. Typical GnuPG keys (RSA, legacy
/// EdDSA, iterated S2K) do not qualify.
///
/// The library's `inspect_keys` does not report this per key, so it is read
/// from the key packets here: algorithm numbers, the S2K of a secret subkey
/// and the "features" subpacket. Nothing is verified cryptographically and
/// nothing is stored or logged; the answer only decides whether a notice is
/// shown. The library's own refusal (`policyViolation`,
/// `noCommonAlgorithm`) stays the authority at send time.
///
/// shortcut: the AES-GCM preference subpacket is not read, so a key with
/// SEIPD v2 but no GCM preference shows no notice and fails at send time.
struct PGPOutboundUsability: Sendable, Equatable {
    /// A signing subkey of a supported kind exists (and, for a secret key,
    /// is protected as the library requires).
    var canSign: Bool
    /// An encryption subkey of a supported kind exists and the key takes
    /// SEIPD v2.
    var canEncrypt: Bool
    /// The data held the key's secret half, so `canSign` is complete.
    var hasSecret: Bool
}

enum PGPOutboundUsabilityReader {
    /// One entry per primary key found in `data` (armored or binary, any
    /// number of keys), by fingerprint. Data it cannot read gives no entry:
    /// no verdict, no notice.
    static func read(_ data: Data) -> [PGPKeyReference: PGPOutboundUsability] {
        var result: [PGPKeyReference: PGPOutboundUsability] = [:]
        for bytes in binaryBlocks(data) {
            for cert in certificates(bytes) {
                result[cert.reference] = cert.usability
            }
        }
        return result
    }

    /// The notice for a key, or nil when there is nothing to say: the key
    /// is not valid (its own state is shown instead), or it works. Signing
    /// matters only for the user's own (secret) keys.
    static func notice(_ usability: PGPOutboundUsability, key: PGPKeySummary) -> String? {
        guard key.validity == .valid else { return nil }
        let cannotSign = key.hasSecretKey && !usability.canSign
        let cannotEncrypt = !usability.canEncrypt
        switch (cannotSign, cannotEncrypt) {
        case (true, true):
            return "This key can decrypt mail, but DreaMail can’t sign or encrypt with it: it uses an older format. Generate a new key to send protected mail."
        case (true, false):
            return "DreaMail can’t sign with this key: it needs an Ed25519 or P-256 signing subkey protected with a modern passphrase setting. Generate a new key to sign mail."
        case (false, true):
            return key.hasSecretKey
                ? "DreaMail can’t encrypt mail to this key, so nobody using DreaMail can send you encrypted mail with it: it uses an older format."
                : "DreaMail can’t send encrypted mail to this key: it uses an older format. You can still check its signatures."
        case (false, false):
            return nil
        }
    }

    // MARK: - Reading

    private struct Subkey {
        let algorithm: UInt8
        let curve: [UInt8]
        /// Secret subkeys only: AEAD protection with an Argon2id S2K.
        let argon2: Bool?

        /// Ed25519, or ECDSA on P-256.
        var isSigning: Bool {
            algorithm == 27 || (algorithm == 19 && curve == PGPOutboundUsabilityReader.p256)
        }

        /// X25519, or ECDH on P-256.
        var isEncryption: Bool {
            algorithm == 25 || (algorithm == 18 && curve == PGPOutboundUsabilityReader.p256)
        }
    }

    private struct Certificate {
        let reference: PGPKeyReference
        let version: UInt8
        var subkeys: [Subkey] = []
        var seipd2 = false
        var hasSecret = false

        var usability: PGPOutboundUsability {
            let signing = subkeys.contains { $0.isSigning && ($0.argon2 ?? true) }
            let encrypting = subkeys.contains { $0.isEncryption } && (version == 6 || seipd2)
            return PGPOutboundUsability(canSign: signing, canEncrypt: encrypting, hasSecret: hasSecret)
        }
    }

    private static let p256: [UInt8] = [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07]

    private static func certificates(_ bytes: [UInt8]) -> [Certificate] {
        var certs: [Certificate] = []
        var offset = 0
        while let packet = nextPacket(bytes, &offset) {
            switch packet.tag {
            case 5, 6:
                guard let key = parseKey(packet.body, secret: packet.tag == 5) else {
                    // An unreadable primary: its subkeys and signatures are
                    // not attributed to the key before it.
                    certs.append(Certificate(reference: PGPKeyReference(fingerprint: ""), version: 0))
                    continue
                }
                var cert = Certificate(reference: key.reference, version: key.version)
                cert.hasSecret = packet.tag == 5
                certs.append(cert)
            case 7, 14:
                guard !certs.isEmpty, let key = parseKey(packet.body, secret: packet.tag == 7) else { continue }
                certs[certs.count - 1].subkeys.append(
                    Subkey(algorithm: key.algorithm, curve: key.curve, argon2: key.argon2))
            case 2:
                if !certs.isEmpty, signatureAdvertisesSEIPD2(packet.body) { certs[certs.count - 1].seipd2 = true }
            default:
                continue
            }
        }
        return certs.filter { !$0.reference.fingerprint.isEmpty }
    }

    private struct Packet {
        let tag: UInt8
        let body: [UInt8]
    }

    /// The next packet, or nil at the end or at anything it cannot frame
    /// (partial lengths, which keys never use, included).
    private static func nextPacket(_ bytes: [UInt8], _ offset: inout Int) -> Packet? {
        guard offset < bytes.count else { return nil }
        let first = bytes[offset]
        guard first & 0x80 != 0 else { return nil }
        var pos = offset + 1
        let tag: UInt8
        var length = 0
        if first & 0x40 != 0 {
            tag = first & 0x3F
            guard pos < bytes.count else { return nil }
            let o1 = Int(bytes[pos])
            pos += 1
            if o1 < 192 {
                length = o1
            } else if o1 < 224 {
                guard pos < bytes.count else { return nil }
                length = ((o1 - 192) << 8) + Int(bytes[pos]) + 192
                pos += 1
            } else if o1 == 255 {
                guard pos + 4 <= bytes.count else { return nil }
                length = bytes[pos..<pos + 4].reduce(0) { ($0 << 8) | Int($1) }
                pos += 4
            } else {
                return nil
            }
        } else {
            tag = (first >> 2) & 0x0F
            switch first & 0x03 {
            case 0:
                guard pos < bytes.count else { return nil }
                length = Int(bytes[pos]); pos += 1
            case 1:
                guard pos + 2 <= bytes.count else { return nil }
                length = (Int(bytes[pos]) << 8) | Int(bytes[pos + 1]); pos += 2
            case 2:
                guard pos + 4 <= bytes.count else { return nil }
                length = bytes[pos..<pos + 4].reduce(0) { ($0 << 8) | Int($1) }; pos += 4
            default:
                length = bytes.count - pos
            }
        }
        guard length >= 0, pos + length <= bytes.count else { return nil }
        offset = pos + length
        return Packet(tag: tag, body: Array(bytes[pos..<pos + length]))
    }

    private struct ParsedKey {
        let version: UInt8
        let algorithm: UInt8
        let curve: [UInt8]
        let reference: PGPKeyReference
        let argon2: Bool?
    }

    /// Public-key material layouts (RFC 4880 and RFC 9580), enough to find
    /// where the public part ends.
    private static func parseKey(_ body: [UInt8], secret: Bool) -> ParsedKey? {
        var r = Reader(body)
        guard let version = r.byte(), version == 4 || version == 6, r.skip(4),
              let algorithm = r.byte() else { return nil }
        var curve: [UInt8] = []
        if version == 6 {
            guard let count = r.u32() else { return nil }
            if [18, 19, 22].contains(algorithm) {
                var peek = r
                guard let n = peek.byte(), let oid = peek.bytes(Int(n)) else { return nil }
                curve = oid
            }
            guard r.skip(count) else { return nil }
        } else {
            switch algorithm {
            case 1, 2, 3: guard r.mpi(), r.mpi() else { return nil }
            case 16: guard r.mpi(), r.mpi(), r.mpi() else { return nil }
            case 17: guard r.mpi(), r.mpi(), r.mpi(), r.mpi() else { return nil }
            case 18, 19, 22:
                guard let n = r.byte(), n > 0, n < 255, let oid = r.bytes(Int(n)), r.mpi() else { return nil }
                curve = oid
                if algorithm == 18 {
                    guard let kdf = r.byte(), r.skip(Int(kdf)) else { return nil }
                }
            case 25, 27: guard r.skip(32) else { return nil }
            case 26: guard r.skip(56) else { return nil }
            case 28: guard r.skip(57) else { return nil }
            default: return nil
            }
        }
        let publicEnd = r.position
        let framed: [UInt8]
        let digest: [UInt8]
        let publicPart = Array(body[0..<publicEnd])
        if version == 4 {
            framed = [0x99, UInt8(publicEnd >> 8), UInt8(publicEnd & 0xFF)] + publicPart
            digest = Array(Insecure.SHA1.hash(data: framed))
        } else {
            framed = [0x9B] + withUnsafeBytes(of: UInt32(publicEnd).bigEndian) { Array($0) } + publicPart
            digest = Array(SHA256.hash(data: framed))
        }
        let hex = digest.map { String(format: "%02X", $0) }.joined()
        var argon2: Bool?
        if secret {
            argon2 = argon2Protected(&r, version: version)
        }
        return ParsedKey(version: version, algorithm: algorithm, curve: curve,
                         reference: PGPKeyReference(fingerprint: hex), argon2: argon2)
    }

    /// The secret part starts with the S2K usage octet: 253 is AEAD, whose
    /// S2K type 4 is Argon2.
    private static func argon2Protected(_ r: inout Reader, version: UInt8) -> Bool {
        guard let usage = r.byte() else { return false }
        guard usage == 253 else { return false }
        guard r.skip(2) else { return false }          // cipher, AEAD mode
        if version == 6 { guard r.skip(1) else { return false } } // S2K specifier length
        return r.byte() == 4
    }

    /// Whether a self-signature or binding signature lists SEIPD v2 among
    /// the features (subpacket 30, bit 0x08).
    private static func signatureAdvertisesSEIPD2(_ body: [UInt8]) -> Bool {
        var r = Reader(body)
        guard let version = r.byte(), version == 4 || version == 6,
              let type = r.byte(), [0x10, 0x11, 0x12, 0x13, 0x18, 0x1F].contains(type),
              r.skip(2) else { return false }
        let hashedLength = version == 6 ? r.u32() : r.u16()
        guard let count = hashedLength, let area = r.bytes(count) else { return false }
        var s = Reader(area)
        while s.position < area.count {
            guard let o1 = s.byte() else { return false }
            let length: Int
            if o1 < 192 {
                length = Int(o1)
            } else if o1 < 255 {
                guard let o2 = s.byte() else { return false }
                length = ((Int(o1) - 192) << 8) + Int(o2) + 192
            } else {
                guard let n = s.u32() else { return false }
                length = n
            }
            guard length > 0, let sub = s.bytes(length) else { return false }
            if sub[0] & 0x7F == 30, sub.count > 1, sub[1] & 0x08 != 0 { return true }
        }
        return false
    }

    // MARK: - Armor

    /// Each armored block decoded, or `data` itself when it is binary.
    private static func binaryBlocks(_ data: Data) -> [[UInt8]] {
        guard let first = data.first(where: { $0 != 0x20 && $0 != 0x0A && $0 != 0x0D && $0 != 0x09 }) else {
            return []
        }
        guard first == UInt8(ascii: "-") else { return [Array(data)] }
        return PGPArmorBlocks.split(data).compactMap { block in
            let lines = String(decoding: block, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
            guard let blank = lines.firstIndex(where: { $0.isEmpty }) else { return nil }
            let payload = lines[(blank + 1)...]
                .prefix { !$0.hasPrefix("=") && !$0.hasPrefix("-----") }
                .joined()
            return Data(base64Encoded: payload).map { Array($0) }
        }
    }

    // MARK: - Reader

    private struct Reader {
        let data: [UInt8]
        private(set) var position = 0
        init(_ data: [UInt8]) { self.data = data }

        mutating func byte() -> UInt8? {
            guard position < data.count else { return nil }
            defer { position += 1 }
            return data[position]
        }

        mutating func skip(_ count: Int) -> Bool {
            guard count >= 0, position + count <= data.count else { return false }
            position += count
            return true
        }

        mutating func bytes(_ count: Int) -> [UInt8]? {
            guard count >= 0, position + count <= data.count else { return nil }
            defer { position += count }
            return Array(data[position..<position + count])
        }

        mutating func u16() -> Int? {
            guard let b = bytes(2) else { return nil }
            return (Int(b[0]) << 8) | Int(b[1])
        }

        mutating func u32() -> Int? {
            guard let b = bytes(4) else { return nil }
            return b.reduce(0) { ($0 << 8) | Int($1) }
        }

        /// An MPI: a two-octet bit count, then that many bits.
        mutating func mpi() -> Bool {
            guard let bits = u16() else { return false }
            return skip((bits + 7) / 8)
        }
    }
}
