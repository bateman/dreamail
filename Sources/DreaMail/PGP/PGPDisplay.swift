import Foundation

/// What the message view shows for a message's body once its OpenPGP state
/// is known. Decided here, from the engine's results and the indicator, so
/// the view cannot show more than the rules allow (S2, EFAIL).
enum PGPBodyDisplay: Sendable, Equatable {
    /// The body as for any message.
    case original
    /// This text in place of the body, as plain text: the decrypted text,
    /// or the exact text a good signature covers, when it has no HTML part.
    case text(String)
    /// The HTML part of the decrypted entity, or of the part a good
    /// signature covers, in place of the body, as Gmail shows such a
    /// message. Rendered like any HTML mail (`HTMLBodyView`: no scripts,
    /// the CSP, the app's link handling), with remote content under
    /// `PGPRenderPolicy.blocksRemoteContent`. `text` is the same entity's
    /// plain-text alternative (or the HTML as text), for "Show plain text"
    /// and printing. Both come only from the engine's output.
    case html(String, text: String)
    /// A notice in place of the body. Armor is never shown as if it were
    /// the message.
    case notice(PGPBodyNotice)

    /// The content as plain text: what a reply quotes and what is printed.
    /// For `.html`, its text alternative: decrypted HTML is never quoted.
    var shownText: String? {
        switch self {
        case .text(let text), .html(_, let text): return text
        case .original, .notice: return nil
        }
    }
}

enum PGPBodyNotice: Sendable, Equatable {
    case unavailable, noSecretKey, passphraseRequired, notIntegrityProtected
    /// Above the engine's size limit.
    case tooLarge
    /// The engine reported an unsupported or unreadable format (`malformed`
    /// or `unsupported`). Unauthenticated: anyone on the path can produce
    /// it by editing unprotected octets, so it reads exactly like a failed
    /// integrity check, apart from the detail line.
    case unsupportedFormat
    /// Decrypted or signed, but there is no text part to show.
    case noReadableText
    /// More text than the view shows (`PGPDisplay.maxShownBytes`).
    case tooLongToShow
    /// The keys could not be read just now; checked again at the next open.
    case cannotCheckNow

    /// The headline. Every failure an attacker could cause says the same:
    /// nothing reads as more harmless than a failed integrity check (no
    /// "update the app", no "ask for it unencrypted").
    var text: String {
        switch self {
        case .unavailable:
            return "This message is encrypted. This version of DreaMail can’t decrypt it."
        case .noSecretKey:
            return "This message is encrypted, and none of your keys can decrypt it."
        case .passphraseRequired:
            return "This message is encrypted. Enter the passphrase of your key to read it."
        case .notIntegrityProtected, .tooLarge, .unsupportedFormat:
            return "This message could not be decrypted."
        case .noReadableText:
            return "This message has no text to show."
        case .tooLongToShow:
            return "This message is too long to show here."
        case .cannotCheckNow:
            return "DreaMail can’t check this message right now. It will try again when you open it."
        }
    }

    /// The technical reason, shown smaller under the headline.
    var detail: String? {
        switch self {
        case .unavailable, .noSecretKey, .passphraseRequired, .noReadableText, .tooLongToShow, .cannotCheckNow: return nil
        case .notIntegrityProtected:
            return "Integrity check failed or missing: the encrypted data may have been changed, so nothing of it is shown."
        case .tooLarge: return "The encrypted data is larger than the decryption limit."
        case .unsupportedFormat: return "The decryption engine reported an unsupported or damaged format."
        }
    }
}

/// One signature as the details popover lists it.
struct PGPSignatureLine: Sendable, Equatable {
    enum Status: String, Sendable, Equatable {
        case valid = "Valid"
        case invalid = "Invalid"
        case unknownKey = "Can’t verify: unknown key"
        case expired = "Key expired"
        case revoked = "Key revoked"
        case unsupported = "Can’t verify: unsupported"
    }

    let status: Status
    /// The signer's user IDs, all unverified; empty when the key is unknown.
    let userIDs: [String]
    /// Full fingerprint, or the key ID the signature names.
    let keyIdentifier: String
}

enum PGPDisplay {
    /// The most text shown in place of a body. The library releases up to
    /// 64 MiB of plaintext; one SwiftUI `Text` of that hangs the app.
    static let maxShownBytes = 1024 * 1024

    /// The signed mark only when the address the signature vouches for is
    /// the one the message card shows (`Message.fromHeader`, parsed by
    /// Gmail), not just the one read from the raw header: a crafted `From`
    /// (encoded words, comments, two mailboxes) could make them differ.
    /// Otherwise the signer is not the sender, as far as the user can see.
    static func bound(_ indicator: PGPIndicator, displayedFrom: String) -> PGPIndicator {
        let vouched: String
        switch indicator.reason {
        case .signed(let address), .encryptedAndSigned(let address): vouched = address
        default: return indicator
        }
        let shown = MessageParser.splitAddresses(displayedFrom)
        guard shown.count == 1,
              MessageParser.emailAddress(shown[0]).lowercased() == vouched.lowercased() else {
            return PGPIndicator(tone: .warning, reason: .signerIsNotSender, showsSignedMark: false,
                                showsLock: indicator.showsLock, render: indicator.render)
        }
        return indicator
    }

    private enum Readable {
        case text(String), html(String, text: String), tooLong, none
    }

    /// Text or HTML in place of the body, or the notice that it is too long.
    private static func shown(_ readable: Readable) -> PGPBodyDisplay? {
        switch readable {
        case .text(let text): return text.utf8.count > maxShownBytes ? .notice(.tooLongToShow) : .text(text)
        case .html(let html, let text):
            return html.utf8.count > maxShownBytes || text.utf8.count > maxShownBytes
                ? .notice(.tooLongToShow) : .html(html, text: text)
        case .tooLong: return .notice(.tooLongToShow)
        case .none: return nil
        }
    }

    /// What the message list shows in place of an encrypted message's
    /// snippet (Gmail shows the armour).
    static let encryptedSnippet = Message.encryptedSnippet

    /// The list's padlock: an encrypted OpenPGP entity by structure
    /// (`multipart/encrypted` or an armoured message block). A signed-only
    /// message gives nothing here: a signature verdict needs the raw message
    /// and the keys, and a mark in the list without that check could be forged.
    /// Only when the encrypted entity is the whole message (the rule of the
    /// reading pane): plain text with an armour block pasted in, or a reply
    /// quoting one, gets no padlock and keeps its own snippet.
    static func looksEncrypted(_ findings: [PGPLocatedFinding]) -> Bool {
        findings.contains {
            ($0.finding == .mimeEncrypted || $0.finding == .inlineEncrypted) && $0.coversWholeMessage
        }
    }

    /// The list's seal: only what the reading pane shows as the green
    /// "Body signed by …", a good signature over the whole body by a key
    /// bound to the sender. Never from the MIME structure (anyone can make a
    /// message look signed), and never for an unknown key, a bad, expired or
    /// revoked key, part of a message, or a signer who is not the sender.
    /// An encrypted conversation has the padlock instead (`ThreadRowDisplay`).
    ///
    /// Returns the address the signature is bound to, or nil for no seal.
    /// Also nil when the From's display name holds an address other than
    /// that one (`"ceo@company.com" <mallory@…>`): the row shows the name,
    /// and a seal next to it would vouch for the wrong address.
    static func listSealSigner(_ indicator: PGPIndicator, fromHeader: String) -> String? {
        guard indicator.tone == .positive, indicator.showsSignedMark, !indicator.showsLock,
              case .signed(let address) = indicator.reason else { return nil }
        let name = MessageParser.displayName(fromHeader: fromHeader).lowercased()
        let others = name.split(whereSeparator: { " \t<>\"'(),;:[]".contains($0) })
            .filter { $0.contains("@") && $0.lowercased() != address.lowercased() }
        return others.isEmpty ? address : nil
    }

    /// The seal's text for a list row, or nil for no seal: only when the
    /// row's newest message (date, sender, snippet) has a verified reading
    /// that earns it (`PGPCenter.listSeals`), and never for an encrypted
    /// conversation, which has the padlock. The switch is enforced by
    /// `listSeals`, empty with the center off.
    static func listSealText(for thread: MailThread, seals: [PGPCenter.ListSealKey: String]) -> String? {
        guard !thread.isEncrypted, !seals.isEmpty,
              let signer = seals[PGPCenter.ListSealKey(thread: thread)] else { return nil }
        return listSealText(signer: signer)
    }

    /// The tooltip and VoiceOver text of the list's seal: what it vouches
    /// for, and no more (the body of the latest message, not its headers
    /// or the rest of the conversation).
    static func listSealText(signer: String) -> String {
        "Latest message body signed by \(signer)"
    }

    /// Gmail-style one-line summary next to the sender, with an SF Symbol.
    /// Nil when there is nothing to show.
    static func summary(_ indicator: PGPIndicator) -> (title: String, symbol: String)? {
        switch indicator.reason {
        case .none: return nil
        case .signed(let address): return ("Body signed by \(address)", "checkmark.seal.fill")
        case .encrypted: return ("Encrypted", "lock.fill")
        case .encryptedAndSigned(let address):
            return ("Encrypted, body signed by \(address)", "lock.fill")
        case .partlySigned: return ("Only part of this message is signed", "exclamationmark.triangle.fill")
        case .partlyEncrypted:
            return ("Only part of this message is encrypted", "exclamationmark.triangle.fill")
        case .signerIsNotSender: return ("Signed, but not by the sender", "exclamationmark.triangle.fill")
        case .unknownKey: return ("Can’t verify the signature: unknown key", "questionmark.circle")
        case .badSignature: return ("Invalid signature", "xmark.seal.fill")
        case .keyNotValid: return ("Signed with an expired or revoked key", "exclamationmark.triangle.fill")
        case .unsupported, .notChecked: return ("Can’t verify the signature", "questionmark.circle")
        case .decryptionUnavailable: return ("Encrypted", "lock")
        // Not the green "Encrypted" of a decrypted message.
        case .passphraseRequired: return ("Encrypted — enter your passphrase to read it", "lock")
        case .decryptionFailed, .notIntegrityProtected: return ("This message could not be decrypted", "lock.slash")
        }
    }

    /// What replaces the body. Only a positive indicator ever replaces it
    /// with content, and only with what the engine returned.
    static func body(for security: PGPMessageSecurity, indicator: PGPIndicator) -> PGPBodyDisplay {
        switch security.encryption {
        case .failed(let error):
            switch error {
            case .unavailable: return .notice(.unavailable)
            case .noSecretKey: return .notice(.noSecretKey)
            case .passphraseRequired: return .notice(.passphraseRequired)
            case .notIntegrityProtected: return .notice(.notIntegrityProtected)
            case .malformed, .unsupported: return .notice(.unsupportedFormat)
            case .tooLarge: return .notice(.tooLarge)
            // Never cached as a reading (`PGPCenter.check`); here only for
            // completeness.
            case .keysUnavailable: return .notice(.cannotCheckNow)
            }
        case .decrypted(let result, let whole):
            guard whole, indicator.render.decryptedContent == .inline else { return .original }
            return shown(readable(result.plaintext, html: true)) ?? .notice(.noReadableText)
        case .notDecrypted:
            return .original
        case .notEncrypted:
            guard indicator.showsSignedMark else { return .original }
            if let text = security.signedText {
                guard text.count <= maxShownBytes else { return .notice(.tooLongToShow) }
                return .text(decode(text, contentType: nil))
            }
            if let content = security.signedContent, let display = shown(readable(content, html: true)) {
                return display
            }
            // Signed, but nothing readable in the signed part: the body as
            // Gmail shows it is not what was signed, so it is not shown.
            return .notice(.noReadableText)
        }
    }

    /// The decrypted text of an encrypted part inside a larger message,
    /// decrypted on request: shown apart from the rest (`separateView`).
    static func separatePart(for security: PGPMessageSecurity) -> String? {
        guard case .decrypted(let result, false) = security.encryption else { return nil }
        // Apart from the rest of a larger message: text only, as before.
        switch shown(readable(result.plaintext, html: false)) {
        case .text(let text)?: return text
        case .notice(let notice)?: return notice.text
        default: return nil
        }
    }

    /// The signatures, for the details popover.
    static func signatureLines(_ security: PGPMessageSecurity) -> [PGPSignatureLine] {
        var results: [PGPSignatureResult] = []
        if case .decrypted(let decryption, _) = security.encryption {
            results = decryption.signatures
        }
        if results.isEmpty, case .checked(let checked, _) = security.signature {
            results = checked
        }
        return results.map { result in
            switch result {
            case .good(let signer):
                return PGPSignatureLine(status: .valid, userIDs: signer.userIDs,
                                        keyIdentifier: signer.key.fingerprint)
            case .keyNotValid(let signer):
                return PGPSignatureLine(status: signer.validity == .revoked ? .revoked : .expired,
                                        userIDs: signer.userIDs, keyIdentifier: signer.key.fingerprint)
            case .bad:
                return PGPSignatureLine(status: .invalid, userIDs: [], keyIdentifier: "")
            case .unknownKey(let keyID):
                return PGPSignatureLine(status: .unknownKey, userIDs: [], keyIdentifier: keyID)
            case .unsupported:
                return PGPSignatureLine(status: .unsupported, userIDs: [], keyIdentifier: "")
            }
        }
    }

    /// The short note under a signature line in the details popover.
    static func note(for status: PGPSignatureLine.Status) -> String? {
        switch status {
        case .expired:
            return "The key may have been valid when the message was signed; DreaMail can’t tell."
        default: return nil
        }
    }

    /// Groups of four, as key tools print fingerprints.
    static func grouped(_ fingerprint: String) -> String {
        stride(from: 0, to: fingerprint.count, by: 4).map { start in
            let from = fingerprint.index(fingerprint.startIndex, offsetBy: start)
            let to = fingerprint.index(from, offsetBy: 4, limitedBy: fingerprint.endIndex)
                ?? fingerprint.endIndex
            return String(fingerprint[from..<to])
        }.joined(separator: " ")
    }

    /// The text of a MIME entity (a decrypted message, a signed part): the
    /// first `text/plain` part that is not an attachment, else the first
    /// `text/html` part turned into text. Never HTML. Nil when there is none.
    static func readableText(ofEntity data: Data) -> String? {
        if case .text(let text) = readable(data, html: false) { return text }
        return nil
    }

    /// With `html`, the HTML alternative of the body wins, as Gmail prefers
    /// it: the `text/html` part in the same `multipart/alternative` as the
    /// text, or, with no text part, the first `text/html` part that is not
    /// an attachment and has no file name. Its `cid:` images are inlined
    /// from the same entity. Every byte comes from `data` alone (the
    /// engine's output), never from the rest of the message.
    private static func readable(_ data: Data, html wantsHTML: Bool) -> Readable {
        let root = RawMIME.parse(data)
        let plainPart = firstLeaf(root, type: "text/plain")
        let htmlPart: RawMIMEPart? = {
            if let plainPart {
                return alternative(containing: plainPart, in: root)
                    .flatMap { firstLeaf($0, type: "text/html") }
            }
            return firstLeaf(root, type: "text/html").flatMap { isNamed($0) ? nil : $0 }
        }()
        // Decoding and regex stripping cost time: text far above what is
        // shown is not processed at all.
        func text(of part: RawMIMEPart) -> String? {
            let body = RawMIME.decodedBody(part, in: data)
            guard body.count <= 4 * maxShownBytes else { return nil }
            return decode(body, contentType: part.header("content-type"))
        }
        if wantsHTML, let htmlPart {
            guard let raw = text(of: htmlPart) else { return .tooLong }
            // Images inlined within what is shown; above it (or one image
            // referenced many times), the text alternative instead.
            if let html = CIDImageInliner.inlined(raw, parts: inlineImages(root, in: data),
                                                  maxOutputBytes: maxShownBytes),
               html.utf8.count <= maxShownBytes {
                if let plainPart {
                    guard let plain = text(of: plainPart) else { return .tooLong }
                    return .html(html, text: plain)
                }
                return .html(html, text: MessageParser.stripHTML(raw))
            }
        }
        if let plainPart {
            guard let plain = text(of: plainPart) else { return .tooLong }
            return .text(plain)
        }
        if let htmlPart = htmlPart ?? firstLeaf(root, type: "text/html") {
            guard let html = text(of: htmlPart) else { return .tooLong }
            return .text(MessageParser.stripHTML(html))
        }
        return .none
    }

    /// The innermost `multipart/alternative` holding `target`.
    private static func alternative(containing target: RawMIMEPart, in part: RawMIMEPart) -> RawMIMEPart? {
        guard part.range.contains(target.range.lowerBound) else { return nil }
        for child in part.children {
            if let found = alternative(containing: target, in: child) { return found }
        }
        return part.contentType.mimeType == "multipart/alternative" ? part : nil
    }

    /// A file name in `Content-Disposition` or `Content-Type`: a file, even
    /// when marked `inline` (Apple Mail).
    private static func isNamed(_ part: RawMIMEPart) -> Bool {
        part.contentType.parameters["name"] != nil
            || (part.header("content-disposition")?.lowercased().contains("filename") ?? false)
    }

    /// The entity's images with a Content-ID, for `cid:` references in its
    /// HTML, each at most `CIDImageInliner.maxPersistedBlobBytes`.
    private static func inlineImages(_ root: RawMIMEPart, in data: Data) -> [String: (mimeType: String, data: Data)] {
        var out: [String: (mimeType: String, data: Data)] = [:]
        var pending = [root]
        while let part = pending.popLast() {
            pending.append(contentsOf: part.children)
            guard part.children.isEmpty, part.contentType.mimeType.hasPrefix("image/"),
                  let rawID = part.header("content-id") else { continue }
            // Encoded size first: a part far above the cap is not decoded.
            guard part.bodyRange.count <= 2 * CIDImageInliner.maxPersistedBlobBytes else { continue }
            let id = CIDImageInliner.normalize(rawID)
            let bytes = RawMIME.decodedBody(part, in: data)
            guard !id.isEmpty, !bytes.isEmpty, bytes.count <= CIDImageInliner.maxPersistedBlobBytes else { continue }
            out[id] = (part.contentType.mimeType, bytes)
        }
        return out
    }

    /// The part `readableText` shows as the body: the first `text/plain`
    /// leaf that is not an attachment, else the first such `text/html`.
    static func bodyPart(of root: RawMIMEPart) -> RawMIMEPart? {
        firstLeaf(root, type: "text/plain") ?? firstLeaf(root, type: "text/html")
    }

    static func firstLeaf(_ part: RawMIMEPart, type: String) -> RawMIMEPart? {
        if part.children.isEmpty {
            let attachment = part.header("content-disposition")?.lowercased()
                .trimmingCharacters(in: .whitespaces).hasPrefix("attachment") ?? false
            return part.contentType.mimeType == type && !attachment ? part : nil
        }
        for child in part.children {
            if let found = firstLeaf(child, type: type) { return found }
        }
        return nil
    }

    private static func decode(_ data: Data, contentType: String?) -> String {
        MessageParser.decodeText(data, contentType: contentType) ?? String(decoding: data, as: UTF8.self)
    }

    /// Whether a stored message may carry OpenPGP and is worth fetching in
    /// raw form: a PGP/MIME structure recorded at sync (`Message.isPGPMIME`,
    /// whose structural parts are not attachments), an OpenPGP attachment
    /// by type or name, or an armor header line in its text. A cheap first
    /// look only; `PGPInspection` decides.
    static func isCandidate(bodyText: String, attachments: [AttachmentRow], pgpMIME: Bool = false,
                            enabled: Bool) -> Bool {
        guard enabled else { return false }
        if pgpMIME { return true }
        if bodyText.contains("-----BEGIN PGP SIGNED MESSAGE-----")
            || bodyText.contains("-----BEGIN PGP MESSAGE-----") {
            return true
        }
        return attachments.contains { row in
            let type = row.mimeType.lowercased()
            let name = row.filename.lowercased()
            return type == PGPStructure.signatureProtocol || type == PGPStructure.encryptedProtocol
                || [".asc", ".sig", ".gpg", ".pgp"].contains { name.hasSuffix($0) }
        }
    }

    /// A sender's display name shown next to an OpenPGP badge, without the
    /// trailing symbols that imitate one (check marks, seals, padlocks), so
    /// an unsigned "Acme ✅" cannot pass for a signed "Acme". A name made only
    /// of them is kept as it is.
    static func withoutBadgeLookalikes(_ name: String) -> String {
        let lookalikes: Set<UInt32> = [
            0x2713, 0x2714, 0x2611, 0x2705, 0x2716, 0x2717, 0x2718, 0x274C, 0x274E,
            0x1F50F, 0x1F510, 0x1F512, 0x1F513, 0x1F6E1, 0x1F3C5, 0x1F396, 0x1F4DB,
            0x2B50, 0x1F31F, 0xFE0E, 0xFE0F, 0x200D, 0x20E3,
        ]
        var scalars = Array(name.unicodeScalars)
        while let last = scalars.last,
              lookalikes.contains(last.value) || last.properties.isWhitespace {
            scalars.removeLast()
        }
        let trimmed = String(String.UnicodeScalarView(scalars))
        return trimmed.isEmpty ? name : trimmed
    }

    /// A user ID as text that cannot mislead: control characters (a
    /// newline that fakes a second user ID), bidirectional formatting
    /// characters (which reorder what is shown) and other invisible format
    /// characters (zero-width space, word joiner, BOM, soft hyphen) are
    /// written as visible `U+XXXX` escapes.
    static func safeUserID(_ userID: String) -> String {
        var out = ""
        for scalar in userID.unicodeScalars {
            let bidi = (0x202A...0x202E).contains(scalar.value) || (0x2066...0x2069).contains(scalar.value)
                || [0x200E, 0x200F, 0x061C].contains(scalar.value)
            let category = scalar.properties.generalCategory
            if category == .control || category == .format || bidi {
                out += String(format: "\u{27E8}U+%04X\u{27E9}", scalar.value)
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    /// The sending addresses that use `key` ("For …" in Settings → OpenPGP
    /// keys), without those its user IDs already show in the row title:
    /// only an alias, or another address, is worth saying. Only keys
    /// generated here have such bindings. The match folds ASCII case only:
    /// Unicode folding would let a lookalike (the Kelvin sign for "k")
    /// hide the line.
    static func forAddresses(_ key: PGPKeySummary, identities: [String: PGPKeyReference]) -> [String] {
        let shown = Set(key.userIDs.map { asciiLowercased(MessageParser.emailAddress($0)) })
        return identities.filter { $0.value == key.key && !shown.contains($0.key) }.keys.sorted()
    }

    /// The "nobody has verified them" note: for others' keys, and for a
    /// secret key imported without a sending address (it may carry someone
    /// else's user IDs). Keys generated here always have one.
    static func showsUnverifiedNote(_ key: PGPKeySummary, identities: [String: PGPKeyReference]) -> Bool {
        !key.hasSecretKey || !identities.values.contains(key.key)
    }

    private static func asciiLowercased(_ text: String) -> String {
        String(String.UnicodeScalarView(text.trimmingCharacters(in: .whitespaces).unicodeScalars.map {
            (0x41...0x5A).contains($0.value) ? Unicode.Scalar($0.value + 0x20)! : $0
        }))
    }

    /// For each key about to be imported, the addresses of its user IDs
    /// that another stored key of the account already claims: the import
    /// screen flags them, since a signature by either key would show that
    /// address as signed.
    static func addressesClaimedElsewhere(_ incoming: [PGPKeySummary],
                                          stored: [PGPKeySummary]) -> [PGPKeyReference: [String]] {
        var out: [PGPKeyReference: [String]] = [:]
        for key in incoming {
            let mine = PGPSecurityRules.signerAddresses(key)
            // Other stored keys, and the other keys of the same file.
            let others = (stored + incoming).filter { $0.key != key.key }
                .reduce(into: Set<String>()) { $0.formUnion(PGPSecurityRules.signerAddresses($1)) }
            let clash = mine.intersection(others).sorted()
            if !clash.isEmpty { out[key.key] = clash }
        }
        return out
    }
}
