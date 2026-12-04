import XCTest

/// Closing the Calendar panel over an editor with changes asks first
/// (DEC-129): the close waits for "Discard", "Cancel" undoes what started it.
@MainActor
final class CalendarPanelCloseGuardTests: XCTestCase {
    func testClosesAtOnceWithoutChanges() {
        let guardian = CalendarPanelCloseGuard()
        var closed = false
        guardian.close { closed = true }
        XCTAssertTrue(closed)
        XCTAssertNil(guardian.pending)
    }

    func testAsksWithChangesAndDiscardCloses() {
        let guardian = CalendarPanelCloseGuard()
        guardian.editorHasChanges = true
        var closed = false
        guardian.close { closed = true }
        XCTAssertFalse(closed, "not before the answer")
        XCTAssertNotNil(guardian.pending, "the question is up")
        guardian.discard()
        XCTAssertTrue(closed)
        XCTAssertNil(guardian.pending)
        XCTAssertFalse(guardian.editorHasChanges, "the changes are gone")
    }

    func testCancelKeepsEditingAndUndoesWhatStartedIt() {
        let guardian = CalendarPanelCloseGuard()
        guardian.editorHasChanges = true
        var closed = false, undone = false
        guardian.close({ closed = true }, onKeep: { undone = true })
        guardian.keep()
        XCTAssertFalse(closed)
        XCTAssertTrue(undone, "Ask AI does not open")
        XCTAssertNil(guardian.pending)
        XCTAssertTrue(guardian.editorHasChanges, "still editing")
        guardian.keep()
        XCTAssertFalse(closed, "a second Cancel does nothing")
    }
}
