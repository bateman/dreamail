import XCTest

/// The Outbox flush: a draft Gmail refuses (400 "Invalid To header") used
/// to come back as a raw API error at every flush. It must not hold up the
/// other drafts, must stay in the Outbox, and the message names the draft.
@MainActor
final class OutboxUploadTests: XCTestCase {
    private struct Row: Equatable { var name: String }
    private let rejected = GmailError.http(400, "Invalid To header")

    private func run(_ rows: [String], failing: [String: Error]) async
        -> (report: OutboxUpload.Report<Row>, tried: [String]) {
        var tried: [String] = []
        let report = await OutboxUpload.run(
            rows.map(Row.init),
            needsReauthorization: { error in
                if case GmailError.noRefreshToken = error { return true }
                return false
            }
        ) { row in
            tried.append(row.name)
            if let error = failing[row.name] { throw error }
            return true
        }
        return (report, tried)
    }

    func testRejectedDraftDoesNotBlockTheOthers() async {
        let (report, tried) = await run(["a", "b", "c"], failing: ["a": rejected])
        XCTAssertEqual(tried, ["a", "b", "c"])
        XCTAssertEqual(report.uploaded, [Row(name: "b"), Row(name: "c")])
        XCTAssertEqual(report.rejected.map(\.row), [Row(name: "a")])
        XCTAssertNil(report.stoppedBy)
    }

    func testConnectivityFailureStopsTheRun() async {
        let (report, tried) = await run(["a", "b", "c"],
                                        failing: ["b": URLError(.notConnectedToInternet)])
        XCTAssertEqual(tried, ["a", "b"])
        XCTAssertEqual(report.uploaded, [Row(name: "a")])
        XCTAssertTrue(report.rejected.isEmpty)
        XCTAssertEqual(report.stoppedBy, .offline)
    }

    func testSignInToRenewStopsTheRun() async {
        let (report, tried) = await run(["a", "b"], failing: ["a": GmailError.noRefreshToken("a@example.com")])
        XCTAssertEqual(tried, ["a"])
        XCTAssertEqual(report.stoppedBy, .reauthorization)
        XCTAssertTrue(report.rejected.isEmpty)
    }

    func testSkippedRowIsNeitherUploadedNorRejected() async {
        let report = await OutboxUpload.run(["a", "b"].map(Row.init),
                                            needsReauthorization: { _ in false }) { $0.name == "b" }
        XCTAssertEqual(report.uploaded, [Row(name: "b")])
        XCTAssertTrue(report.rejected.isEmpty)
    }

    func testCancelledRunStops() async {
        var count = 0
        let report = await OutboxUpload.run(["a", "b"].map(Row.init),
                                            isCancelled: { count > 0 },
                                            needsReauthorization: { _ in false }) { _ in
            count += 1
            return true
        }
        XCTAssertEqual(report.uploaded, [Row(name: "a")])
    }

    // MARK: - Messages

    func testRejectionMessageNamesTheDraftNotTheAPIError() {
        let text = OutboxUpload.rejectionMessage(subject: "Budget 2027")
        XCTAssertTrue(text.contains("“Budget 2027”"))
        XCTAssertTrue(text.contains("Outbox"))
        XCTAssertFalse(text.contains("400"))
        XCTAssertFalse(text.contains("invalidArgument"))
        XCTAssertTrue(OutboxUpload.rejectionMessage(subject: " ").contains("(no subject)"))
        // Gmail's reason, when there is one, comes after the advice.
        let withReason = OutboxUpload.rejectionMessage(subject: "Hi", reason: "Message too large")
        XCTAssertTrue(withReason.hasSuffix("discard it. (Message too large)"), withReason)
        XCTAssertTrue(OutboxUpload.rejectionMessage(count: 3).contains("3 offline drafts"))
    }

    func testDraftNameIsClippedAndOnOneLine() {
        XCTAssertEqual(OutboxUpload.draftName(subject: "a\nb"), "“a b”")
        let long = OutboxUpload.draftName(subject: String(repeating: "x", count: 100))
        XCTAssertEqual(long.count, 42)
        XCTAssertTrue(long.hasSuffix("…”"))
    }

    func testSavedWithoutMessageListsTheDroppedEntries() {
        XCTAssertEqual(OutboxUpload.savedWithoutMessage(dropped: ["mario@"], subject: nil),
                       "Draft saved to Drafts without “mario@”: it isn't a valid email address.")
        XCTAssertEqual(OutboxUpload.savedWithoutMessage(dropped: ["a@", "b"], subject: "Hi"),
                       "Draft “Hi” saved to Drafts without “a@” and “b”: they aren't valid email addresses.")
        XCTAssertEqual(OutboxUpload.savedWithoutMessage(dropped: ["a@", "b", "c", "d"], subject: nil, several: true),
                       "Offline drafts saved to Drafts without “a@”, “b” and 2 more: they aren't valid email addresses.")
    }
}
