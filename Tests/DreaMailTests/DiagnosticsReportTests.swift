import XCTest

final class DiagnosticsReportTests: XCTestCase {
    private let address = "jane.roe@example.com"
    private let other = "Sales Team <sales@example.com>"
    private let subject = "Quarterly budget for Project Falcon"
    private let label = "Clients/Falcon"
    private let token = "ya29.a0AfH6SMBx3kQ8tYvLzPq9rW2nE5uV7cD1fG4hJ6kL8mN0pQ"
    private let messageId = "18c2f3a4b5d6e7f8"

    private func input(logLines: [String]) -> DiagnosticsReport.Input {
        let httpBody = #"{"error":{"code":400,"message":"Invalid query \#(subject) from \#(address)","#
            + #""errors":[{"reason":"invalidArgument","message":"label \#(label)"}],"status":"INVALID_ARGUMENT"}}"#
        let described = NSError(domain: "NSURLErrorDomain", code: -1001, userInfo: [
            NSLocalizedDescriptionKey: "Timed out fetching \(subject) for \(address) token \(token)",
        ])
        return DiagnosticsReport.Input(
            version: "0.9.2", build: "1234", commit: "abc1234",
            macOS: "Version 26.1 (Build 25B78)", appleSilicon: true,
            ai: true, aiProviderKinds: ["anthropic", "ollama", "anthropic"],
            calendar: true, chat: false, pgp: true, mcp: false, offline: true,
            accounts: [
                .init(id: address, lastSuccess: Date(timeIntervalSince1970: 1_800_000_000),
                      failed: true, needsReauth: false,
                      lastError: GmailError.http(400, httpBody),
                      undownloaded: 3, outboxDrafts: 1, queuedEdits: 2,
                      dueSends: [.retry, nil], laterSends: 4),
                .init(id: other, lastSuccess: nil, failed: false, needsReauth: true,
                      lastError: described, undownloaded: 0, outboxDrafts: 0,
                      queuedEdits: 0, dueSends: [], laterSends: 0),
            ],
            logLines: logLines,
            now: Date(timeIntervalSince1970: 1_800_000_600),
            salt: "test-salt")
    }

    func testNoAddressNameSubjectLabelTokenOrPathSurvives() {
        let log = [
            DiagnosticLog.headerPrefix + "2026-12-01T10:00:00Z",
            "2026-12-01T10:00:01Z GMAIL-HTTP account=acct-1a2b3c4d GET /gmail/v1/users/me/messages/{id} status=500 body-bytes=12",
            // A line in the right shape that still carries data must be masked.
            "2026-12-01T10:00:02Z SYNC-FAIL account=\(address) token=\(token) /Users/jroe/Library",
            // Older formats or torn writes are dropped whole.
            "{\"error\": \"\(subject)\", \"label\": \"\(label)\"}",
            "2026-12-01T10:00:03Z SUBJECT \(subject) \(messageId)",
        ]
        let report = DiagnosticsReport.build(input(logLines: log))

        for secret in [address, "sales@example.com", "Sales Team", "jane", "Jane",
                       subject, "Falcon", label, token, "ya29", messageId, "jroe", "@"] {
            XCTAssertFalse(report.contains(secret), "\(secret) leaked into:\n\(report)")
        }
        // The useful parts stay.
        XCTAssertTrue(report.contains(DiagnosticLog.accountTag(address, salt: "test-salt")))
        XCTAssertTrue(report.contains(DiagnosticLog.accountTag(other, salt: "test-salt")))
        XCTAssertTrue(report.contains("http=400 reason=invalidArgument gstatus=INVALID_ARGUMENT"))
        XCTAssertTrue(report.contains("domain=NSURLErrorDomain code=-1001"))
        XCTAssertTrue(report.contains("Hardware: Apple silicon"))
        XCTAssertTrue(report.contains("AI: on (providers: anthropic, ollama)"))
        XCTAssertTrue(report.contains("Chat: off"))
        XCTAssertTrue(report.contains("State: sign-in required"))
        XCTAssertTrue(report.contains("Messages not downloaded: 3"))
        XCTAssertTrue(report.contains(
            "outbox drafts=1 queued edits=2 due sends=2 scheduled sends=4 (why: offline, due=1, hold-retry=1)"))
        XCTAssertTrue(report.contains("GMAIL-HTTP account=acct-1a2b3c4d GET /gmail/v1/users/me/messages/{id} status=500"))
        XCTAssertTrue(report.contains("SYNC-FAIL account=<address> token=<redacted> /Users/<user>/Library"))
        XCTAssertTrue(report.contains("Log (last 3 lines, redacted):"))
    }

    func testLogTailKeepsOnlyTheNewestLines() {
        let lines = (0..<(DiagnosticsReport.logLineLimit + 5)).map {
            "2026-12-01T10:00:00Z REMOTE-IMAGES fetch attempted=\($0)"
        }
        let tail = DiagnosticsReport.logTail(lines)
        XCTAssertEqual(tail.count, DiagnosticsReport.logLineLimit)
        XCTAssertEqual(tail.last, lines.last)
    }

    func testScrubMasksAddressesTokensAndHomePaths() {
        XCTAssertEqual(DiagnosticsReport.scrub("to a.b+c@sub.example.org now"), "to <address> now")
        XCTAssertEqual(DiagnosticsReport.scrub("/Users/someone/Library/x"), "/Users/<user>/Library/x")
        XCTAssertEqual(DiagnosticsReport.scrub("key \(token)"), "key <redacted>")
        XCTAssertEqual(DiagnosticsReport.scrub("status=500 body-bytes=12"), "status=500 body-bytes=12")
    }
}
