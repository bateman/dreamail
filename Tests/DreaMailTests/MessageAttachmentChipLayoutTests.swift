import XCTest

final class MessageAttachmentChipLayoutTests: XCTestCase {
    private typealias Layout = MessageAttachmentChipLayout

    /// The reported bug: tiles in one row ran off the right edge. At any
    /// count and any pane width every tile lies inside the pane.
    func testNoTileLeavesThePaneAtAnyCountOrWidth() {
        for width: CGFloat in [1, 80, 150, 219, 220, 300, 460, 700, 1200] {
            for count in [1, 2, 3, 4, 8, 25] {
                let laidOut = Layout.frames(count: count, available: width)
                XCTAssertEqual(laidOut.frames.count, count)
                for frame in laidOut.frames {
                    XCTAssertGreaterThanOrEqual(frame.minX, 0)
                    XCTAssertLessThanOrEqual(frame.maxX, width + 0.001,
                                             "count \(count), pane \(width)")
                    XCTAssertGreaterThan(frame.width, 0)
                }
                XCTAssertLessThanOrEqual(laidOut.size.width, width + 0.001)
            }
        }
    }

    func testTilesKeepAFixedWidthExceptInANarrowPane() {
        XCTAssertEqual(Layout.effectiveTileWidth(available: 900), Layout.tileWidth)
        XCTAssertEqual(Layout.effectiveTileWidth(available: 140), 140)
        XCTAssertEqual(Layout.effectiveTileWidth(available: .infinity), Layout.tileWidth)
    }

    func testTilesWrapOntoNewRowsWithoutOverlap() {
        // 500 pt: two 220 pt tiles and one 8 pt gap = 448 fit; a third does not.
        XCTAssertEqual(Layout.columns(available: 500), 2)
        let laidOut = Layout.frames(count: 5, available: 500)
        let row = Layout.tileHeight + Layout.spacing
        XCTAssertEqual(laidOut.frames.map(\.minY), [0, 0, row, row, 2 * row])
        for (i, a) in laidOut.frames.enumerated() {
            for b in laidOut.frames[(i + 1)...] {
                XCTAssertFalse(a.intersects(b), "\(a) overlaps \(b)")
            }
        }
        XCTAssertEqual(laidOut.size.height, 3 * Layout.tileHeight + 2 * Layout.spacing)
    }

    func testAtLeastOneColumnEvenInATinyPane() {
        XCTAssertEqual(Layout.columns(available: 0), 1)
        XCTAssertEqual(Layout.columns(available: 30), 1)
    }

    func testFewTilesShareOneRowAndEmptyStripHasNoSize() {
        XCTAssertEqual(Set(Layout.frames(count: 3, available: 900).frames.map(\.minY)), [0])
        XCTAssertEqual(Layout.frames(count: 0, available: 900).size, .zero)
    }

    func testHeaderTitle() {
        XCTAssertEqual(Layout.headerTitle(count: 1), "1 attachment")
        XCTAssertEqual(Layout.headerTitle(count: 4), "4 attachments")
    }

    /// Kept from the old "Download all (N)" button.
    func testDownloadAllKeepsItsAccessibilityLabel() {
        XCTAssertEqual(Layout.downloadAllLabel(count: 4), "Download all (4)")
    }

    /// The tile's accessibility label (and tooltip) carry the full name, not
    /// the middle-truncated one.
    func testTileLabelHasTheFullName() {
        let name = "PEOPLEWAREAI_Quarterly_Business_Review_Final_Version.pdf"
        let label = Layout.tileAccessibilityLabel(filename: name, sizeText: "2.4 MB")
        XCTAssertTrue(label.hasPrefix(name))
        XCTAssertTrue(label.hasSuffix("2.4 MB"))
    }

    /// A click on the tile body still previews (never opens); eye and
    /// download are the hover buttons.
    func testPrimaryClickQuickLooksAndHoverOffersPreviewAndSave() {
        XCTAssertEqual(Layout.tileAction, "quickLook")
        XCTAssertEqual(Layout.hoverActions, ["quickLook", "save"])
    }

    func testCornerRadiusMatchesChipChrome() {
        XCTAssertEqual(Layout.cornerRadius, 8)
    }
}
