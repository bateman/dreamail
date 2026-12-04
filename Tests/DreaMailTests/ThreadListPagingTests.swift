import XCTest

final class ThreadListPagingTests: XCTestCase {
    func testHasMore() {
        XCTAssertTrue(ThreadListPaging.hasMore(fetchedCount: 100))
        XCTAssertTrue(ThreadListPaging.hasMore(fetchedCount: 150))
        XCTAssertFalse(ThreadListPaging.hasMore(fetchedCount: 99))
        XCTAssertFalse(ThreadListPaging.hasMore(fetchedCount: 0))
        // Expanded window: full page at that depth still means "maybe more".
        XCTAssertTrue(ThreadListPaging.hasMore(fetchedCount: 200, pageSize: 200))
        XCTAssertFalse(ThreadListPaging.hasMore(fetchedCount: 150, pageSize: 200))
    }

    func testSplitPageUsesProbeRow() {
        let mk: (String) -> MailThread = { id in
            MailThread(
                id: id, accountId: "a", gmailThreadId: id,
                subject: "s", snippet: "", fromDisplay: "F",
                lastDate: Date(), isUnread: false, isStarred: false,
                inInbox: true, inTrash: false, labelIds: "INBOX",
                snoozeUntil: nil, participants: "F", messageCount: 1,
                hasAttachment: false, reminderAt: nil)
        }
        let rows = (0..<5).map { mk("t\($0)") }
        let (page, more) = ThreadListPaging.splitPage(rows, pageSize: 4)
        XCTAssertEqual(page.count, 4)
        XCTAssertTrue(more)
        let (exact, noMore) = ThreadListPaging.splitPage(Array(rows.prefix(4)), pageSize: 4)
        XCTAssertEqual(exact.count, 4)
        XCTAssertFalse(noMore, "exact pageSize without probe row → no more")
        XCTAssertEqual(ThreadListPaging.probeLimit(pageSize: 100), 101)
    }

    func testNextCursorFromLast() {
        let t = MailThread(
            id: "a:t1", accountId: "a", gmailThreadId: "t1",
            subject: "s", snippet: "", fromDisplay: "F",
            lastDate: Date(timeIntervalSince1970: 1000),
            isUnread: false, isStarred: false, inInbox: true, inTrash: false,
            labelIds: "INBOX", snoozeUntil: nil, participants: "F",
            messageCount: 1, hasAttachment: false, reminderAt: nil,
            lastInboundDate: Date(timeIntervalSince1970: 500))
        let c = ThreadListPaging.nextCursor(after: [t])
        XCTAssertEqual(c?.id, "a:t1")
        XCTAssertEqual(c?.sortDate, t.lastDate, "cursor pages on the date the row shows")
        XCTAssertNil(ThreadListPaging.nextCursor(after: []))
    }

    /// DEC-124: the sort, the cursor and the row's date are one column.
    func testSortCursorAndDisplayUseTheSameDate() {
        XCTAssertEqual(ThreadListPaging.sortDateSQL, "lastDate")
        XCTAssertEqual(ThreadListQuery.orderSQL, "lastDate DESC, id DESC")
        XCTAssertEqual(ThreadListPaging.olderThanSQL,
                       "(lastDate < ? OR (lastDate = ? AND id < ?))")
        XCTAssertFalse(ThreadListPaging.olderThanSQL.contains("lastInboundDate"))
    }

    /// Headline contract (DEC-124, as Gmail): after you reply, the
    /// conversation moves to the date of your reply. The section it sits in,
    /// its place in the list and the date on the row all follow `lastDate`.
    func testOwnReplyBumpsThreadIntoTodayAndSortsByShownDate() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        // "Now" = 2026-07-11 12:00 UTC.
        let now = Date(timeIntervalSince1970: 1_783_771_200)
        let fiveDaysAgo = now.addingTimeInterval(-5 * 86_400)
        func thread(_ id: String, last: Date, inbound: Date?) -> MailThread {
            MailThread(
                id: id, accountId: "a", gmailThreadId: id,
                subject: "s", snippet: "", fromDisplay: "me",
                lastDate: last, isUnread: false, isStarred: false,
                inInbox: true, inTrash: false, labelIds: "INBOX SENT",
                snoozeUntil: nil, participants: "Sam .. me", messageCount: 2,
                hasAttachment: false, reminderAt: nil, lastInboundDate: inbound)
        }
        // Their last mail is five days old; your reply is from now.
        let justReplied = thread("a:t1", last: now, inbound: fiveDaysAgo)
        // Received two days ago, no reply.
        let received = thread("a:t2", last: now.addingTimeInterval(-2 * 86_400),
                              inbound: now.addingTimeInterval(-2 * 86_400))

        let sections = ThreadDateSections.group(
            [justReplied, received], dateKey: { $0.lastDate }, now: now, calendar: cal)
        XCTAssertEqual(sections.map(\.0), ["Today", "Last 7 days"])
        XCTAssertTrue(PriorityCandidates.isInListOrder(justReplied, received),
                      "the reply sorts the conversation above the newer received mail")
        let cursor = try XCTUnwrap(ThreadListPaging.nextCursor(after: [justReplied]))
        XCTAssertEqual(cursor.sortDate, justReplied.lastDate)
    }

    func testDateSectionsAcrossSpringForwardAndRollingCutoffs() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 9, hour: 12)))
        let today = calendar.startOfDay(for: now)
        let yesterday = try XCTUnwrap(calendar.date(byAdding: .day, value: -1, to: today))
        let tomorrow = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: today))
        let dates = [yesterday, today, tomorrow, today.addingTimeInterval(-1),
                     yesterday.addingTimeInterval(-1), now.addingTimeInterval(-7 * 86_400),
                     now.addingTimeInterval(-30 * 86_400)]
        let rows = dates.enumerated().map { index, date in
            MailThread(id: String(index), accountId: "a", gmailThreadId: String(index),
                       subject: "", snippet: "", fromDisplay: "", lastDate: date, isUnread: false,
                       isStarred: false, inInbox: true, inTrash: false, labelIds: "INBOX",
                       snoozeUntil: nil, participants: "", messageCount: 1,
                       hasAttachment: false, reminderAt: nil)
        }
        let sections = ThreadDateSections.group(rows, dateKey: { $0.lastDate }, now: now, calendar: calendar)
        XCTAssertEqual(sections.map(\.0), ThreadDateSections.order)
        XCTAssertEqual(sections.map { $0.1.map(\.id) }, [["1"], ["0", "3"], ["2", "4"], ["5"], ["6"]])
    }

    func testNeighborPrefetch() {
        let order = ["a", "b", "c"]
        let mid = NeighborPrefetch.neighbors(selected: "b", in: order)
        XCTAssertEqual(mid.prev, "a")
        XCTAssertEqual(mid.next, "c")
        let first = NeighborPrefetch.neighbors(selected: "a", in: order)
        XCTAssertNil(first.prev)
        XCTAssertEqual(first.next, "b")
        let miss = NeighborPrefetch.neighbors(selected: "z", in: order)
        XCTAssertNil(miss.prev)
        XCTAssertNil(miss.next)
    }
}
