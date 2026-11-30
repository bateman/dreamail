import XCTest

/// The sidebar view remembered per account (`SidebarSelectionMemory`):
/// restore on switch, the Inbox the first time, the fallback when the view
/// is gone, the all-accounts view's own entry, and a removed account.
/// The `MailStore` wiring is covered by `SidebarSelectionPerAccountUITests`.
final class SidebarSelectionMemoryTests: XCTestCase {
    private let a = "a@example.com"
    private let b = "b@example.com"
    private let always: (MailboxView) -> Bool = { _ in true }

    func testFirstVisitIsTheInbox() {
        let memory = SidebarSelectionMemory()
        XCTAssertEqual(memory.view(for: a, exists: always), .inbox)
        XCTAssertEqual(memory.view(for: nil, exists: always), .inbox)
    }

    func testEachAccountGetsBackItsOwnView() {
        var memory = SidebarSelectionMemory()
        // A on Sent, switch to B (first time: Inbox), B on Starred, back to A.
        memory.remember(.sent, for: a)
        XCTAssertEqual(memory.view(for: b, exists: always), .inbox)
        memory.remember(.starred, for: b)
        XCTAssertEqual(memory.view(for: a, exists: always), .sent)
        XCTAssertEqual(memory.view(for: b, exists: always), .starred)
    }

    func testAllAccountsKeepsItsOwnEntry() {
        var memory = SidebarSelectionMemory()
        memory.remember(.trash, for: nil)
        memory.remember(.sent, for: a)
        XCTAssertEqual(memory.view(for: nil, exists: always), .trash)
        XCTAssertEqual(memory.view(for: a, exists: always), .sent)
        XCTAssertEqual(memory.view(for: b, exists: always), .inbox)
    }

    func testLaterVisitOverwrites() {
        var memory = SidebarSelectionMemory()
        memory.remember(.sent, for: a)
        memory.remember(.drafts, for: a)
        XCTAssertEqual(memory.view(for: a, exists: always), .drafts)
    }

    func testMissingLabelFallsBackToTheInbox() {
        var memory = SidebarSelectionMemory()
        let label = MailboxView.label(account: a, labelId: "Label_1", name: "Work")
        memory.remember(label, for: a)
        XCTAssertEqual(memory.view(for: a, exists: always), label, "still there: restored")
        XCTAssertEqual(memory.view(for: a, exists: { $0 != label }), .inbox,
                       "label deleted: the Inbox")
    }

    func testMissingSavedViewFallsBackToTheInbox() {
        var memory = SidebarSelectionMemory()
        memory.remember(.saved(7, "Receipts"), for: nil)
        XCTAssertEqual(memory.view(for: nil, exists: { _ in false }), .inbox)
    }

    func testRemovedAccountIsForgotten() {
        var memory = SidebarSelectionMemory()
        memory.remember(.sent, for: a)
        memory.remember(.starred, for: b)
        memory.remember(.label(account: a, labelId: "Label_1", name: "Work"), for: nil)
        memory.forget(account: a)
        XCTAssertNil(memory.views[.account(a)], "no entry left for the removed account")
        XCTAssertEqual(memory.view(for: a, exists: always), .inbox,
                       "an address added again starts on the Inbox")
        XCTAssertEqual(memory.view(for: b, exists: always), .starred, "others are untouched")
        // The all-accounts entry pointed at the removed account's label: the
        // label is gone with it, so `exists` sends it to the Inbox.
        let removedLabelGone: (MailboxView) -> Bool = {
            if case .label(let owner, _, _) = $0 { return owner != self.a }
            return true
        }
        XCTAssertEqual(memory.view(for: nil, exists: removedLabelGone), .inbox)
    }

    func testForgetAll() {
        var memory = SidebarSelectionMemory()
        memory.remember(.sent, for: a)
        memory.remember(.trash, for: nil)
        memory.forgetAll()
        XCTAssertTrue(memory.views.isEmpty)
    }
}
