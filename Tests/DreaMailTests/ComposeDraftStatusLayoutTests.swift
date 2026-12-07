import XCTest

final class ComposeDraftStatusLayoutTests: XCTestCase {

    /// Reserved slot must be sized to a label at least as long as every
    /// painted status — otherwise idle → "Draft saved" (or failed) still
    /// inserts width into the compose footer and nudges the card chrome.
    func testWidthSizerIsLongestVisibleLabel() {
        XCTAssertTrue(ComposeDraftStatusLayout.sizerIsLongestLabel())
        XCTAssertEqual(
            ComposeDraftStatusLayout.widthSizerLabel,
            ComposeDraftStatusLayout.failedLabel)
    }

    func testVisibleLabelsCoverEveryNonIdleStatus() {
        let labels = Set(ComposeDraftStatusLayout.visibleLabels)
        XCTAssertEqual(labels, [
            ComposeDraftStatusLayout.savingLabel,
            ComposeDraftStatusLayout.savedLabel,
            ComposeDraftStatusLayout.failedLabel,
            ComposeDraftStatusLayout.savedOfflineLabel,
        ])
        // Idle must not paint a string into the slot.
        XCTAssertFalse(labels.contains(""))
    }

    /// Footer status row matches the Send control height so status paint
    /// never changes the HStack's vertical size.
    func testRowHeightMatchesSendControl() {
        XCTAssertEqual(ComposeDraftStatusLayout.rowHeight, 22)
        XCTAssertGreaterThan(ComposeDraftStatusLayout.fontSize, 0)
        XCTAssertLessThanOrEqual(
            ComposeDraftStatusLayout.fontSize,
            ComposeDraftStatusLayout.rowHeight)
    }

    func testStatusCopyIsStable() {
        // Accessibility ids and UI copy depend on these exact strings.
        XCTAssertEqual(ComposeDraftStatusLayout.savingLabel, "Saving…")
        XCTAssertEqual(ComposeDraftStatusLayout.savedLabel, "Draft saved")
        XCTAssertEqual(ComposeDraftStatusLayout.failedLabel, "Draft not saved")
    }

    /// The status sits in the header, not in the footer, so the tools keep
    /// the footer's width; its reserved slot stays (the sizer) so a status
    /// change never moves the title or the buttons.
    func testStatusLivesInTheHeaderWithItsReservedSlot() throws {
        let compose = try ForkIdentityTests.repoFile("Sources/DreaMail/UI/ComposeView.swift")
        XCTAssertEqual(compose.components(separatedBy: "draftStatusLabel").count - 1, 2,
                       "defined once and used once")
        let header = try XCTUnwrap(compose.range(of: "private var expandedHeader: some View {"))
        XCTAssertTrue(compose[header.upperBound...].prefix(600).contains("draftStatusLabel\n                .layoutPriority(1)"))
        XCTAssertTrue(compose.contains("Text(ComposeDraftStatusLayout.widthSizerLabel)"))
    }
}
