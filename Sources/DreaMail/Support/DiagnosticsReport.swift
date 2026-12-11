import Foundation

/// The text Settings → Diagnostics shows, copies, saves or puts in a new
/// message (#403). Pure: the store gathers the inputs, this only formats
/// them, so a unit test can feed it sample data and check what survives.
///
/// Privacy by construction, on top of `DiagnosticLog`'s own redaction:
/// - accounts appear only as `DiagnosticLog.accountTag`, never the address
///   or a display name;
/// - errors go through `DiagnosticLog.describe` (type, domain, code, Google
///   reason tokens), never their localized description;
/// - AI providers by kind only, no label, URL, model or key;
/// - log lines are kept only in the shape `DiagnosticLog` writes (a
///   timestamp, then a known kind) and then pass `scrub`.
/// The report is never sent by the app: the user copies, saves or mails it.
enum DiagnosticsReport {
    /// How many log lines the report keeps, newest last.
    static let logLineLimit = 200

    struct Account {
        /// The address: hashed here, never printed.
        var id: String
        var lastSuccess: Date?
        var failed: Bool
        var needsReauth: Bool
        var lastError: Error?
        /// Missing-message count (`MissingMessages`).
        var undownloaded: Int
        /// Drafts in the Outbox (saved offline).
        var outboxDrafts: Int
        /// Thread edits waiting to replay (`PendingThreadOp`).
        var queuedEdits: Int
        /// Scheduled sends that are due and not sent yet, with each one's
        /// hold when the last sweep kept it.
        var dueSends: [ScheduledSendPolicy.Hold?]
        /// Scheduled sends not due yet.
        var laterSends: Int
    }

    struct Input {
        var version: String
        var build: String
        var commit: String
        var macOS: String
        var appleSilicon: Bool
        var ai: Bool
        var aiProviderKinds: [String]
        var calendar: Bool
        var chat: Bool
        var pgp: Bool
        var mcp: Bool
        var offline: Bool
        var accounts: [Account]
        /// Raw lines of the diagnostic log, oldest first.
        var logLines: [String]
        var now: Date
        var salt: String = DiagnosticLog.accountSalt
    }

    static func build(_ input: Input) -> String {
        var out: [String] = []
        out.append("DreaMail diagnostics report")
        out.append("Generated: \(iso(input.now))")
        out.append("")
        out.append("App: \(input.version) (build \(input.build), commit \(input.commit))")
        out.append("macOS: \(input.macOS)")
        out.append("Hardware: \(input.appleSilicon ? "Apple silicon" : "Intel")")
        out.append("Network: \(input.offline ? "offline" : "online")")
        let kinds = Array(Set(input.aiProviderKinds)).sorted()
        out.append("AI: \(onOff(input.ai))"
            + (input.ai && !kinds.isEmpty ? " (providers: \(kinds.joined(separator: ", ")))" : ""))
        out.append("Calendar: \(onOff(input.calendar))")
        out.append("Chat: \(onOff(input.chat))")
        out.append("PGP: \(onOff(input.pgp))")
        out.append("MCP server: \(onOff(input.mcp))")
        out.append("")
        out.append("Accounts: \(input.accounts.count)")
        for account in input.accounts {
            out.append(contentsOf: lines(for: account, input: input))
        }
        out.append("")
        let log = logTail(input.logLines)
        out.append("Log (last \(log.count) lines, redacted):")
        out.append(contentsOf: log)
        return out.map(scrub).joined(separator: "\n") + "\n"
    }

    private static func lines(for a: Account, input: Input) -> [String] {
        var state = "ok"
        if a.needsReauth { state = "sign-in required" } else if a.failed { state = "last sync failed" }
        var out = ["- \(DiagnosticLog.accountTag(a.id, salt: input.salt))",
                   "  State: \(state)",
                   "  Last successful sync: \(a.lastSuccess.map(iso) ?? "never")"]
        if let error = a.lastError {
            out.append("  Last error: \(DiagnosticLog.describe(error))")
        }
        out.append("  Messages not downloaded: \(a.undownloaded)")
        var waiting = "  Waiting: outbox drafts=\(a.outboxDrafts) queued edits=\(a.queuedEdits) "
            + "due sends=\(a.dueSends.count) scheduled sends=\(a.laterSends)"
        let pending = a.outboxDrafts + a.queuedEdits + a.dueSends.count
        if pending > 0 {
            var why: [String] = []
            if input.offline { why.append("offline") }
            if a.needsReauth { why.append("sign-in required") }
            for (hold, n) in holdCounts(a.dueSends) { why.append("\(hold)=\(n)") }
            if why.isEmpty { why.append("next sync") }
            waiting += " (why: \(why.joined(separator: ", ")))"
        }
        out.append(waiting)
        return out
    }

    private static func holdCounts(_ holds: [ScheduledSendPolicy.Hold?]) -> [(String, Int)] {
        var counts: [String: Int] = [:]
        for hold in holds {
            let name: String
            switch hold {
            case nil: name = "due"
            case .signIn: name = "hold-sign-in"
            case .retry: name = "hold-retry"
            case .rejected: name = "hold-rejected"
            case .sendPermission: name = "hold-send-permission"
            }
            counts[name, default: 0] += 1
        }
        return counts.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    /// The last `logLineLimit` lines in `DiagnosticLog`'s shape: its header,
    /// or an ISO timestamp followed by one of the kinds it writes. Anything
    /// else (a line from an older format, a torn write) is dropped whole.
    static func logTail(_ lines: [String]) -> [String] {
        let kinds: Set<Substring> = ["GMAIL-HTTP", "SYNC-FAIL", "CONTACTS-SYNC-FAIL", "REMOTE-IMAGES"]
        let iso = ISO8601DateFormatter()
        // Newest first and stop at the limit: the two files can hold
        // thousands of lines, and this runs on the main actor.
        var kept: [String] = []
        for line in lines.reversed() where kept.count < logLineLimit {
            if line.hasPrefix(DiagnosticLog.headerPrefix) { kept.append(line); continue }
            let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
            if parts.count >= 2, kinds.contains(parts[1]), iso.date(from: String(parts[0])) != nil {
                kept.append(line)
            }
        }
        return kept.reversed()
    }

    private static let addressPattern = try! NSRegularExpression(
        pattern: #"[^\s<>"'(),;:=]+@[^\s<>"'(),;:=]+"#)
    /// A long run of token characters: an OAuth token, a key. `/` and `=`
    /// end a run so API paths and `key=value` pairs stay readable.
    private static let secretPattern = try! NSRegularExpression(
        pattern: #"[A-Za-z0-9_\-+.]{33,}"#)
    private static let homePattern = try! NSRegularExpression(pattern: #"/Users/[^/\s]+"#)

    /// Last line of defence for every line of the report: addresses, long
    /// token-like strings and home-folder user names are masked.
    static func scrub(_ line: String) -> String {
        var s = line
        for (regex, mask) in [(addressPattern, "<address>"), (homePattern, "/Users/<user>"),
                              (secretPattern, "<redacted>")] {
            s = regex.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s),
                                               withTemplate: mask)
        }
        return s
    }

    private static func onOff(_ on: Bool) -> String { on ? "on" : "off" }

    private static func iso(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }
}
