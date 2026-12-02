import XCTest

/// The sidebar view remembered per account (`SidebarSelectionMemory`):
/// restore on switch, the Inbox the first time, the fallback when the view
/// is gone, the all-accounts view's own entry, and a removed account.
/// The `MailStore` wiring is covered by `SidebarSelectionPerAccountUITests`.
final class SidebarSelectionMemoryTests: XCTestCase {
    private let a = "a@example.com"
    private let b = "b@example.com"
    private let same: (MailboxView) -> MailboxView? = { $0 }

    func testFirstVisitIsTheInbox() {
        let memory = SidebarSelectionMemory()
        XCTAssertEqual(memory.view(for: a, resolve: same), .inbox)
        XCTAssertEqual(memory.view(for: nil, resolve: same), .inbox)
    }

    func testEachAccountGetsBackItsOwnView() {
        var memory = SidebarSelectionMemory()
        // A on Sent, switch to B (first time: Inbox), B on Starred, back to A.
        memory.remember(.sent, for: a)
        XCTAssertEqual(memory.view(for: b, resolve: same), .inbox)
        memory.remember(.starred, for: b)
        XCTAssertEqual(memory.view(for: a, resolve: same), .sent)
        XCTAssertEqual(memory.view(for: b, resolve: same), .starred)
    }

    func testAllAccountsKeepsItsOwnEntry() {
        var memory = SidebarSelectionMemory()
        memory.remember(.trash, for: nil)
        memory.remember(.sent, for: a)
        XCTAssertEqual(memory.view(for: nil, resolve: same), .trash)
        XCTAssertEqual(memory.view(for: a, resolve: same), .sent)
        XCTAssertEqual(memory.view(for: b, resolve: same), .inbox)
    }

    func testLaterVisitOverwrites() {
        var memory = SidebarSelectionMemory()
        memory.remember(.sent, for: a)
        memory.remember(.drafts, for: a)
        XCTAssertEqual(memory.view(for: a, resolve: same), .drafts)
    }

    func testMissingLabelFallsBackToTheInbox() {
        var memory = SidebarSelectionMemory()
        let label = MailboxView.label(account: a, labelId: "Label_1", name: "Work")
        memory.remember(label, for: a)
        XCTAssertEqual(memory.view(for: a, resolve: same), label, "still there: restored")
        XCTAssertEqual(memory.view(for: a, resolve: { $0 == label ? nil : $0 }), .inbox,
                       "label deleted: the Inbox")
    }

    func testMissingSavedViewFallsBackToTheInbox() {
        var memory = SidebarSelectionMemory()
        memory.remember(.saved(7, "Receipts"), for: nil)
        XCTAssertEqual(memory.view(for: nil, resolve: { _ in nil }), .inbox)
    }

    func testRemovedAccountIsForgotten() {
        var memory = SidebarSelectionMemory()
        memory.remember(.sent, for: a)
        memory.remember(.starred, for: b)
        memory.forget(account: a)
        XCTAssertNil(memory.views[.account(a)], "no entry left for the removed account")
        XCTAssertEqual(memory.view(for: a, resolve: same), .inbox,
                       "an address added again starts on the Inbox")
        XCTAssertEqual(memory.view(for: b, resolve: same), .starred, "others are untouched")
    }

    func testRemovedAccountsViewsLeaveOtherScopes() {
        var memory = SidebarSelectionMemory()
        // All accounts on A's label, B on a saved view of A.
        memory.remember(.label(account: a, labelId: "Label_1", name: "Work"), for: nil)
        memory.remember(.saved(7, "A's receipts"), for: b)
        memory.forget(account: a, savedViewIds: [7])
        XCTAssertTrue(memory.views.isEmpty, "nothing of A is left under another scope")
        XCTAssertEqual(memory.view(for: nil, resolve: same), .inbox)
        XCTAssertEqual(memory.view(for: b, resolve: same), .inbox)
    }

    func testForgetKeepsOtherAccountsViews() {
        var memory = SidebarSelectionMemory()
        let bLabel = MailboxView.label(account: b, labelId: "Label_2", name: "Home")
        memory.remember(bLabel, for: nil)
        memory.remember(.saved(8, "B's view"), for: b)
        memory.forget(account: a, savedViewIds: [7])
        XCTAssertEqual(memory.view(for: nil, resolve: same), bLabel)
        XCTAssertEqual(memory.view(for: b, resolve: same), .saved(8, "B's view"))
    }

    func testRenamedLabelComesBackUnderItsCurrentName() {
        var memory = SidebarSelectionMemory()
        memory.remember(.label(account: a, labelId: "Label_1", name: "Work"), for: a)
        memory.remember(.saved(7, "Receipts"), for: nil)
        let current: (MailboxView) -> MailboxView? = {
            switch $0 {
            case .label(let owner, let id, _): return .label(account: owner, labelId: id, name: "Job")
            case .saved(let id, _): return .saved(id, "Bills")
            default: return $0
            }
        }
        XCTAssertEqual(memory.view(for: a, resolve: current),
                       .label(account: a, labelId: "Label_1", name: "Job"))
        XCTAssertEqual(memory.view(for: nil, resolve: current), .saved(7, "Bills"))
    }

    func testRemovedLabelsAndViewsLeaveMemory() {
        var memory = SidebarSelectionMemory()
        memory.remember(.label(account: a, labelId: "Label_1", name: "Work"), for: a)
        memory.remember(.label(account: b, labelId: "Label_1", name: "Work"), for: b)
        memory.remember(.saved(7, "Receipts"), for: nil)
        let removed = LabelRow(id: "\(a):Label_1", accountId: a, gmailLabelId: "Label_1",
                               name: "Work", type: "user", color: nil)
        memory.forget(labels: [removed], savedViewIds: [7])
        XCTAssertNil(memory.views[.account(a)], "A's label is gone")
        XCTAssertNil(memory.views[.all], "the saved view is gone")
        XCTAssertEqual(memory.views[.account(b)], .label(account: b, labelId: "Label_1", name: "Work"),
                       "the same label id of another account stays")
    }

    func testForgetAll() {
        var memory = SidebarSelectionMemory()
        memory.remember(.sent, for: a)
        memory.remember(.trash, for: nil)
        memory.forgetAll()
        XCTAssertTrue(memory.views.isEmpty)
    }

    // MARK: - Selected thread

    func testSelectedThreadComesBackPerScope() {
        var memory = SidebarSelectionMemory()
        memory.remember(.inbox, for: a, threadId: "a:t1")
        memory.remember(.inbox, for: nil, threadId: "b:t9")
        XCTAssertEqual(memory.threadId(for: a, in: .inbox), "a:t1")
        XCTAssertEqual(memory.threadId(for: nil, in: .inbox), "b:t9")
        XCTAssertNil(memory.threadId(for: b, in: .inbox), "first visit: nothing")
    }

    func testNoThreadWhenTheViewIsNotTheOneItWasSelectedIn() {
        var memory = SidebarSelectionMemory()
        memory.remember(.sent, for: a, threadId: "a:t1")
        XCTAssertNil(memory.threadId(for: a, in: .inbox), "view fell back to the Inbox")
    }

    func testLeavingWithoutSelectionForgetsTheOldThread() {
        var memory = SidebarSelectionMemory()
        memory.remember(.inbox, for: a, threadId: "a:t1")
        memory.remember(.inbox, for: a)
        XCTAssertNil(memory.threadId(for: a, in: .inbox))
    }

    func testRemovedAccountAndLabelForgetTheirThread() {
        var memory = SidebarSelectionMemory()
        memory.remember(.inbox, for: a, threadId: "a:t1")
        memory.remember(.label(account: b, labelId: "Label_1", name: "Work"), for: b, threadId: "b:t2")
        memory.remember(.label(account: a, labelId: "Label_1", name: "Work"), for: nil, threadId: "a:t3")
        memory.forget(account: a)
        XCTAssertNil(memory.threadId(for: a, in: .inbox))
        XCTAssertNil(memory.threadIds[.all], "an entry showing the account's label")
        XCTAssertEqual(memory.threadIds[.account(b)], "b:t2")
        let removed = LabelRow(id: "\(b):Label_1", accountId: b, gmailLabelId: "Label_1",
                               name: "Work", type: "user", color: nil)
        memory.forget(labels: [removed], savedViewIds: [])
        XCTAssertTrue(memory.threadIds.isEmpty)
    }

    func testForgetAllDropsThreads() {
        var memory = SidebarSelectionMemory()
        memory.remember(.inbox, for: a, threadId: "a:t1")
        memory.forgetAll()
        XCTAssertTrue(memory.threadIds.isEmpty)
    }
}
