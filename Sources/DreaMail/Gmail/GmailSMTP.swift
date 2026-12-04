import Foundation
import Network
import Security

/// Sends one signed or encrypted message through Gmail's SMTP server (DEC-104).
///
/// Gmail's API rebuilds the MIME of a message before delivering it, which
/// breaks RFC 3156 signatures and encrypted messages; SMTP delivers the
/// bytes as they are. Only signed or encrypted messages come here; every other message
/// still goes through `GmailClient.send(raw:)`.
///
/// One message per connection: implicit TLS on 465, EHLO, AUTH XOAUTH2,
/// MAIL FROM, one RCPT TO per To/Cc address, DATA, QUIT. The protocol
/// runs over `SMTPTransport`, so the tests drive it with a fake server.
/// Nothing here logs: not the token, not the message, not the replies.
enum GmailSMTP {
    static let host = "smtp.gmail.com"
    static let port: UInt16 = 465

    /// Sent as the EHLO domain: an address literal, so the Mac's name
    /// does not go into the Received header.
    static let ehloDomain = "[127.0.0.1]"

    /// Bounds on what the server may send back.
    static let maxReplyLineBytes = 2048
    static let maxReplyLines = 64

    /// The envelope of a message: the address in its From header and the
    /// addresses in its To and Cc headers. A message with a Bcc header is
    /// refused: SMTP would deliver the header itself to every recipient.
    static func envelope(of raw: Data) throws -> SMTPEnvelope {
        let headers = topHeaders(of: raw)
        if headers["bcc"] != nil { throw SMTPError.bccHeader }
        guard let fromHeader = headers["from"] else { throw SMTPError.badAddress }
        let from = MessageParser.emailAddress(fromHeader).trimmingCharacters(in: .whitespaces)
        guard isPlainAddress(from) else { throw SMTPError.badAddress }
        var seen: Set<String> = []
        var recipients: [String] = []
        // The parser that wrote the header reads it back (`AddressHeader`):
        // a looser split could cut a quoted name with `\"` and a comma into
        // extra recipients that no header shows.
        for field in ["to", "cc"] {
            for entry in AddressHeader.entries(headers[field] ?? "") {
                guard let address = entry.mailbox?.address, isPlainAddress(address) else {
                    throw SMTPError.badAddress
                }
                if seen.insert(address.lowercased()).inserted { recipients.append(address) }
            }
        }
        guard !recipients.isEmpty else { throw SMTPError.noRecipients }
        return SMTPEnvelope(from: from, recipients: recipients)
    }

    /// An address that can go between `<` and `>` in a command as it is:
    /// printable ASCII, one `@` with text on both sides, no space or
    /// bracket. Anything else (a group, a non-ASCII address) is refused
    /// rather than sent half-understood.
    static func isPlainAddress(_ address: String) -> Bool {
        let bytes = Array(address.utf8)
        guard !bytes.isEmpty, bytes.count <= 254,
              bytes.allSatisfy({ $0 > 0x20 && $0 < 0x7F && $0 != UInt8(ascii: "<")
                                   && $0 != UInt8(ascii: ">") && $0 != UInt8(ascii: ",") }) else {
            return false
        }
        let parts = address.split(separator: "@", omittingEmptySubsequences: false)
        return parts.count == 2 && !parts[0].isEmpty && !parts[1].isEmpty
    }

    /// The SASL XOAUTH2 initial response, base64: `user=<addr>^Aauth=Bearer
    /// <token>^A^A`.
    static func xoauth2(user: String, accessToken: String) -> String {
        Data("user=\(user)\u{01}auth=Bearer \(accessToken)\u{01}\u{01}".utf8).base64EncodedString()
    }

    /// The DATA payload: every line break CRLF (a lone LF or CR becomes
    /// CRLF), a line starting with "." gets one more (RFC 5321 §4.5.2),
    /// then the final CRLF and the ".\r\n" terminator. The receiver undoes
    /// the dot-stuffing, so it gets the message's own bytes.
    static func dataPayload(_ raw: Data) -> Data {
        var out: [UInt8] = []
        out.reserveCapacity(raw.count + raw.count / 64 + 8)
        var atLineStart = true
        var previousWasCR = false
        for byte in raw {
            if previousWasCR {
                previousWasCR = false
                // CRLF already written for the CR; drop this LF.
                if byte == 0x0A { continue }
            }
            switch byte {
            case 0x0D:
                out.append(contentsOf: [0x0D, 0x0A])
                atLineStart = true
                previousWasCR = true
            case 0x0A:
                out.append(contentsOf: [0x0D, 0x0A])
                atLineStart = true
            default:
                if atLineStart && byte == UInt8(ascii: ".") { out.append(UInt8(ascii: ".")) }
                out.append(byte)
                atLineStart = false
            }
        }
        if !atLineStart { out.append(contentsOf: [0x0D, 0x0A]) }
        out.append(contentsOf: Array(".\r\n".utf8))
        return Data(out)
    }

    /// Whether any byte is outside 7-bit ASCII (then `BODY=8BITMIME`).
    static func needs8Bit(_ raw: Data) -> Bool {
        raw.contains { $0 >= 0x80 }
    }

    /// The top-level header fields, up to the first empty line: names
    /// lowercased, folded lines joined, the first field of each name kept.
    static func topHeaders(of raw: Data) -> [String: String] {
        var fields: [(name: String, value: String)] = []
        // Split on the bytes: as a String, CRLF is one Character and would
        // never match "\n".
        let crlf = raw.range(of: Data("\r\n\r\n".utf8))?.upperBound
        let lf = raw.range(of: Data("\n\n".utf8), in: raw.startIndex..<(crlf ?? raw.endIndex))?.upperBound
        let block = raw[raw.startIndex..<([crlf, lf].compactMap { $0 }.min() ?? raw.endIndex)]
        for line in block.split(separator: 0x0A, omittingEmptySubsequences: false) {
            let bytes = line.last == 0x0D ? line.dropLast() : line
            let text = String(decoding: bytes, as: UTF8.self)
            if text.isEmpty { break }
            if let first = text.first, first == " " || first == "\t" {
                if !fields.isEmpty { fields[fields.count - 1].value += " " + text.trimmingCharacters(in: .whitespaces) }
                continue
            }
            guard let colon = text.firstIndex(of: ":") else { continue }
            fields.append((text[..<colon].trimmingCharacters(in: .whitespaces).lowercased(),
                           text[text.index(after: colon)...].trimmingCharacters(in: .whitespaces)))
        }
        var headers: [String: String] = [:]
        for field in fields where headers[field.name] == nil { headers[field.name] = field.value }
        return headers
    }

    // MARK: - The conversation

    /// Sends `raw` as it is, from `user`'s mailbox. Returns once the server
    /// accepted the DATA (250); QUIT failing after that does not matter.
    /// `accessToken` is used for AUTH only and not kept.
    static func send(raw: Data, user: String, accessToken: String,
                     over transport: SMTPTransport) async throws {
        defer { transport.close() }
        let mail = try Self.envelope(of: raw)
        guard isPlainAddress(user) else { throw SMTPError.badAddress }
        var session = SMTPSession(transport: transport)

        _ = try await session.read(expecting: 220)
        try await session.command("EHLO \(ehloDomain)")
        let ehlo = try await session.read(expecting: 250)
        let capabilities = ehlo.lines.dropFirst().map { $0.uppercased() }
        guard capabilities.contains(where: { line in
            line.hasPrefix("AUTH") && line.split(separator: " ").contains("XOAUTH2")
        }) else {
            throw SMTPError.unsupportedServer
        }
        let eightBit = needs8Bit(raw)
        if eightBit && !capabilities.contains(where: { $0 == "8BITMIME" }) {
            throw SMTPError.unsupportedServer
        }

        try await session.command("AUTH XOAUTH2 \(xoauth2(user: user, accessToken: accessToken))")
        var auth = try await session.read()
        if auth.code == 334 {
            // Google's error challenge (base64 JSON): an empty line ends
            // the exchange and the final reply follows.
            try await session.command("")
            auth = try await session.read()
        }
        switch auth.code {
        case 235: break
        // Only 535 says the token was refused; any other reply is not
        // about the permission (no new consent asked for it).
        case 535: throw SMTPError.authenticationFailed
        default: throw SMTPError.reply(auth)
        }

        try await session.command("MAIL FROM:<\(mail.from)>" + (eightBit ? " BODY=8BITMIME" : ""))
        _ = try await session.read(expecting: 250)
        for recipient in mail.recipients {
            try await session.command("RCPT TO:<\(recipient)>")
            let reply = try await session.read()
            guard reply.code == 250 || reply.code == 251 else {
                throw SMTPError.reply(reply)
            }
        }
        try await session.command("DATA")
        _ = try await session.read(expecting: 354)
        // From the first byte of the message on, only the server's reply
        // says whether it was taken: a lost connection, a timeout or a
        // garbled reply leaves it unknown, and the caller must look in Sent
        // before ever sending it again.
        do {
            try await transport.send(dataPayload(raw), timeout: SMTPSession.dataTimeout(bytes: raw.count))
            // The server may take a while to scan a large message.
            _ = try await session.read(expecting: 250, timeout: SMTPSession.finalReplyTimeout)
        } catch let error as SMTPError where error.isServerReply {
            throw error
        } catch {
            throw SMTPError.outcomeUnknown
        }

        // Delivered. A failed QUIT changes nothing.
        try? await session.command("QUIT")
        _ = try? await session.read(timeout: .seconds(5))
    }
}

struct SMTPEnvelope: Equatable, Sendable {
    let from: String
    let recipients: [String]
}

/// One server reply: its code and the text of each line.
struct SMTPReply: Equatable, Sendable {
    let code: Int
    let lines: [String]

    /// The text for an error message: first line, bounded.
    var summary: String { String((lines.first ?? "").prefix(200)) }
}

enum SMTPError: LocalizedError, Equatable {
    /// The server refused the access token: the grant no longer covers
    /// SMTP (scope removed, token revoked). Only a new consent fixes it.
    case authenticationFailed
    /// 4xx: try again later.
    case temporary(Int, String)
    /// 5xx (or an unexpected code): this message will not go as it is.
    case rejected(Int, String)
    /// The server did not speak SMTP as expected (garbled or oversized
    /// reply, early close). Whether the message went is unknown.
    case protocolError
    /// The message was being handed over when the exchange broke: Gmail
    /// may or may not have it. Never resent before Sent is checked.
    case outcomeUnknown
    /// The server does not offer what is needed (XOAUTH2, 8BITMIME).
    case unsupportedServer
    /// The secure connection could not be set up.
    case tls
    case badAddress
    case noRecipients
    case bccHeader

    static func reply(_ reply: SMTPReply) -> SMTPError {
        (400..<500).contains(reply.code) ? .temporary(reply.code, reply.summary)
                                         : .rejected(reply.code, reply.summary)
    }

    /// 4xx: the message waits in Scheduled and is tried again.
    var isTemporary: Bool {
        if case .temporary = self { return true }
        return false
    }

    /// A definite answer from the server (4xx or 5xx).
    var isServerReply: Bool {
        switch self {
        case .temporary, .rejected: return true
        default: return false
        }
    }

    var errorDescription: String? {
        switch self {
        case .authenticationFailed:
            return "Google no longer allows DreaMail to send signed or encrypted mail for this account. Allow it again to send signed or encrypted messages."
        case .temporary(let code, let text):
            return "Gmail couldn’t take the message right now (\(code) \(text)). It will be tried again."
        case .rejected(let code, let text):
            return "Gmail refused the message (\(code) \(text))."
        case .protocolError:
            return "Gmail’s mail server answered in an unexpected way."
        case .outcomeUnknown:
            return "The connection to Gmail broke while the message was being sent. DreaMail checks Sent before trying again."
        case .unsupportedServer:
            return "Gmail’s mail server doesn’t offer the sign-in DreaMail needs."
        case .tls:
            return "A secure connection to Gmail’s mail server couldn’t be made."
        case .badAddress:
            return "An address in this message can’t be used for sending."
        case .noRecipients:
            return "This message has no recipients."
        case .bccHeader:
            return "Bcc can’t be used with a signed or encrypted message."
        }
    }
}

/// What the protocol needs from a connection. Each call has its own
/// deadline; the transport fails with `URLError(.timedOut)` past it.
protocol SMTPTransport: AnyObject {
    func send(_ data: Data, timeout: Duration) async throws
    /// Some bytes, at most `maxLength`; empty once the server closed.
    func receive(maxLength: Int, timeout: Duration) async throws -> Data
    func close()
}

/// Commands out, replies in, with a bounded line buffer.
struct SMTPSession {
    static let commandTimeout: Duration = .seconds(30)
    static let finalReplyTimeout: Duration = .seconds(120)

    /// Writing the message: a minute plus 20 KB/s.
    static func dataTimeout(bytes: Int) -> Duration {
        .seconds(60 + bytes / 20_000)
    }

    let transport: SMTPTransport
    private var buffer = Data()

    init(transport: SMTPTransport) { self.transport = transport }

    func command(_ line: String) async throws {
        try await transport.send(Data((line + "\r\n").utf8), timeout: Self.commandTimeout)
    }

    /// A reply that must carry `code`; any other is an error.
    mutating func read(expecting code: Int,
                       timeout: Duration = SMTPSession.commandTimeout) async throws -> SMTPReply {
        let reply = try await read(timeout: timeout)
        guard reply.code == code else { throw SMTPError.reply(reply) }
        return reply
    }

    /// One reply, single- or multi-line (`250-…` lines, then `250 …`),
    /// whole within `timeout`: a server trickling bytes cannot stretch it.
    mutating func read(timeout: Duration = SMTPSession.commandTimeout) async throws -> SMTPReply {
        let deadline = ContinuousClock.now + timeout
        var code: Int?
        var lines: [String] = []
        while true {
            let line = try await readLine(until: deadline)
            guard let parsed = Self.parse(line) else { throw SMTPError.protocolError }
            if let code, code != parsed.code { throw SMTPError.protocolError }
            code = parsed.code
            lines.append(parsed.text)
            if parsed.last { return SMTPReply(code: parsed.code, lines: lines) }
            guard lines.count < GmailSMTP.maxReplyLines else { throw SMTPError.protocolError }
        }
    }

    /// `ddd text`, `ddd-text` or a bare `ddd`. Nil for anything else.
    static func parse(_ line: String) -> (code: Int, last: Bool, text: String)? {
        let chars = Array(line.utf8)
        guard chars.count >= 3, chars[0...2].allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }),
              (0x32...0x35).contains(chars[0]),
              let code = Int(String(decoding: chars[0...2], as: UTF8.self)) else { return nil }
        if chars.count == 3 { return (code, true, "") }
        let text = String(decoding: chars[4...], as: UTF8.self)
        switch chars[3] {
        case UInt8(ascii: " "): return (code, true, text)
        case UInt8(ascii: "-"): return (code, false, text)
        default: return nil
        }
    }

    private mutating func readLine(until deadline: ContinuousClock.Instant) async throws -> String {
        while true {
            if let end = buffer.range(of: Data("\r\n".utf8)) {
                let line = buffer.subdata(in: buffer.startIndex..<end.lowerBound)
                buffer.removeSubrange(buffer.startIndex..<end.upperBound)
                guard line.count <= GmailSMTP.maxReplyLineBytes else { throw SMTPError.protocolError }
                return String(decoding: line, as: UTF8.self)
            }
            guard buffer.count <= GmailSMTP.maxReplyLineBytes else { throw SMTPError.protocolError }
            let left = deadline - ContinuousClock.now
            guard left > .zero else { throw URLError(.timedOut) }
            let chunk = try await transport.receive(maxLength: 4096, timeout: left)
            // Closed before the reply ended.
            guard !chunk.isEmpty else { throw SMTPError.protocolError }
            buffer.append(chunk)
        }
    }
}

// MARK: - Network.framework transport

/// TLS 1.2 or later from the first byte (port 465), the system's trust
/// evaluation for `smtp.gmail.com`, no override. Every handler runs on one
/// serial queue, so each operation resumes exactly once: with its result
/// or, past its deadline, with a timeout that also cancels the connection.
final class NWSMTPTransport: SMTPTransport, @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "DreaMail.SMTP")

    private init(connection: NWConnection) { self.connection = connection }

    static func connect(host: String = GmailSMTP.host, port: UInt16 = GmailSMTP.port,
                        timeout: Duration = .seconds(20)) async throws -> NWSMTPTransport {
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = Int(timeout.components.seconds)
        let parameters = NWParameters(tls: tls, tcp: tcp)
        let connection = NWConnection(host: NWEndpoint.Host(host),
                                      port: NWEndpoint.Port(rawValue: port)!,
                                      using: parameters)
        let transport = NWSMTPTransport(connection: connection)
        do {
            try await transport.start(timeout: timeout)
        } catch {
            // A connection left waiting for a path would stay alive.
            transport.close()
            throw error
        }
        return transport
    }

    private func start(timeout: Duration) async throws {
        let _: Void = try await once(timeout: timeout) { (finish: @escaping (Result<Void, Error>) -> Void) in
            self.connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    finish(.success(()))
                case .waiting(let error), .failed(let error):
                    // No path to the server: offline, as far as sending is
                    // concerned. Failing now lets the Outbox take over.
                    finish(.failure(Self.map(error)))
                case .cancelled:
                    finish(.failure(URLError(.cancelled)))
                default:
                    break
                }
            }
            self.connection.start(queue: self.queue)
        }
    }

    func send(_ data: Data, timeout: Duration) async throws {
        let _: Void = try await once(timeout: timeout) { (finish: @escaping (Result<Void, Error>) -> Void) in
            self.connection.send(content: data, completion: .contentProcessed { error in
                if let error { finish(.failure(Self.map(error))) } else { finish(.success(())) }
            })
        }
    }

    func receive(maxLength: Int, timeout: Duration) async throws -> Data {
        try await once(timeout: timeout) { (finish: @escaping (Result<Data, Error>) -> Void) in
            self.connection.receive(minimumIncompleteLength: 1, maximumLength: maxLength) {
                data, _, _, error in
                if let data, !data.isEmpty { return finish(.success(data)) }
                if let error { return finish(.failure(Self.map(error))) }
                // Nothing and no error: the server closed its side.
                finish(.success(Data()))
            }
        }
    }

    func close() {
        queue.async {
            self.connection.stateUpdateHandler = nil
            self.connection.cancel()
        }
    }

    /// Runs `body` on the queue and waits for its first `finish`, or for
    /// the deadline, which cancels the connection.
    private func once<T>(timeout: Duration,
                         _ body: @escaping (@escaping (Result<T, Error>) -> Void) -> Void) async throws -> T {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
            queue.async {
                var done = false
                let finish: (Result<T, Error>) -> Void = { result in
                    // Always called on `queue`.
                    guard !done else { return }
                    done = true
                    continuation.resume(with: result)
                }
                let seconds = Double(timeout.components.seconds)
                    + Double(timeout.components.attoseconds) / 1e18
                self.queue.asyncAfter(deadline: .now() + seconds) {
                    guard !done else { return }
                    self.connection.cancel()
                    finish(.failure(URLError(.timedOut)))
                }
                body { result in
                    self.queue.async { finish(result) }
                }
            }
        }
    }

    /// Network failures as the URL errors the rest of the app already
    /// treats as "offline, keep it for later"; TLS failures as their own.
    static func map(_ error: NWError) -> Error {
        switch error {
        case .dns:
            return URLError(.cannotFindHost)
        case .tls:
            return SMTPError.tls
        case .posix(let code):
            switch code {
            case .ETIMEDOUT: return URLError(.timedOut)
            case .ECONNRESET, .EPIPE, .ENOTCONN: return URLError(.networkConnectionLost)
            case .ECONNREFUSED, .EHOSTUNREACH, .EHOSTDOWN: return URLError(.cannotConnectToHost)
            case .ENETDOWN, .ENETUNREACH: return URLError(.notConnectedToInternet)
            default: return URLError(.networkConnectionLost)
            }
        default:
            return URLError(.networkConnectionLost)
        }
    }
}
