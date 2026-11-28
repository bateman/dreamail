import XCTest

final class UndoToastTests: XCTestCase {

    /// 10 s, as assumed for Gmail web, with or without VoiceOver.
    func testDisplayDurationIsTenSeconds() {
        XCTAssertEqual(UndoToast.seconds, 10)
        XCTAssertEqual(UndoToast.displayDuration, UndoToast.seconds)
    }

    /// The latest notice wins: a mailbox action's 10 s toast covers a
    /// pending "Sending… Undo", as in Gmail, and the send's undo comes
    /// back when that toast ends while the send is still held.
    func testTheLatestNoticeCoversAPendingSendUndo() {
        XCTAssertEqual(UndoToast.visible(mailbox: "Moved to Trash", send: "Sending…"), "Moved to Trash")
        XCTAssertEqual(UndoToast.visible(mailbox: nil, send: "Sending…"), "Sending…")
    }

    /// Animation keys off presence, not identity — nil vs non-nil only.
    func testIsPresentedTracksPresenceOnly() {
        XCTAssertFalse(UndoToast.isPresented(nil as String?))
        XCTAssertTrue(UndoToast.isPresented("Archived" as String?))
        // Distinct stand-ins still present — callers must not re-animate on
        // label/id changes when something is already showing.
        XCTAssertTrue(UndoToast.isPresented("Moved to Trash" as String?))
    }

    /// Send-then-archive: when the short toast ends, cancel-send must return
    /// if the 10s window is still open.
    func testRestoreSendUndoWhenPending() {
        XCTAssertEqual(UndoToast.visible(mailbox: "Archive", send: "Send"), "Archive")
        XCTAssertEqual(UndoToast.visible(mailbox: nil, send: "Send"), "Send")
        XCTAssertEqual(UndoToast.visible(mailbox: "Archive", send: nil), "Archive")
        XCTAssertNil(UndoToast.visible(mailbox: nil as String?, send: nil))
    }
}

@MainActor
final class UndoShortcutBindingTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "UndoShortcutBindingTests"

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
    }

    /// Default `z` and the catalog entry must stay wired so keyboard undo
    /// remains discoverable after rebinds of other keys.
    func testUndoDefaultKeyIsZ() {
        let kb = KeyBindings(defaults: defaults)
        XCTAssertEqual(kb.key(for: .undo), "z")
        XCTAssertEqual(kb.command(for: "z"), .undo)
    }

    func testUndoRebindIsHonored() {
        let kb = KeyBindings(defaults: defaults)
        XCTAssertEqual(kb.rebind(.undo, to: "q"), .ok)
        XCTAssertEqual(kb.key(for: .undo), "q")
        XCTAssertEqual(kb.command(for: "q"), .undo)
        XCTAssertNil(kb.command(for: "z"))
    }
}
