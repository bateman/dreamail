import XCTest

final class ListHeaderLayoutTests: XCTestCase {
    func testFieldWidthsAreOrdered() {
        XCTAssertLessThan(ListHeaderLayout.fieldMinWidth, ListHeaderLayout.fieldIdealWidth)
        XCTAssertLessThan(ListHeaderLayout.fieldIdealWidth, ListHeaderLayout.fieldMaxWidth)
    }
}

final class ListHeaderFieldWidthTests: XCTestCase {
    private typealias L = ListHeaderLayout

    func testNotMeasuredYetKeepsTheDefaults() {
        let w = L.fieldWidths(fieldMinX: nil, columnMinX: 0, columnMaxX: 800)
        XCTAssertEqual(w, .init(min: L.fieldMinWidth, ideal: L.fieldIdealWidth,
                                max: L.fieldMaxWidth, hidden: false))
    }

    func testWideColumnKeepsTheIdealWidth() {
        let w = L.fieldWidths(fieldMinX: 100, columnMinX: 0, columnMaxX: 1000)
        XCTAssertEqual(w.ideal, L.fieldIdealWidth)
        XCTAssertEqual(w.min, L.fieldMinWidth)
        XCTAssertEqual(w.max, L.fieldMaxWidth)
        XCTAssertFalse(w.hidden)
    }

    /// Narrow column: the field shrinks so its right edge stays left of the
    /// column's edge by the inset, and never grows past it.
    func testNarrowColumnShrinksTheFieldInsideTheColumn() {
        let w = L.fieldWidths(fieldMinX: 300, columnMinX: 0, columnMaxX: 508)
        XCTAssertEqual(w.ideal, 200)
        XCTAssertEqual(w.max, 200)
        XCTAssertLessThanOrEqual(300 + w.max, 508 - L.columnTrailingInset)
        XCTAssertEqual(w.min, L.fieldMinWidth)
        XCTAssertFalse(w.hidden)
    }

    /// Hidden when the field's left edge, inside the column, leaves less
    /// room than the minimum (CI, three panes: field at 486, divider at 584),
    /// and then it takes no width.
    func testBelowTheMinimumTheFieldIsHiddenAndTakesNoWidth() {
        let hidden = L.FieldWidths(min: 0, ideal: 0, max: 0, hidden: true)
        XCTAssertEqual(L.fieldWidths(fieldMinX: 300, columnMinX: 0, columnMaxX: 400), hidden)
        XCTAssertEqual(L.fieldWidths(fieldMinX: 486, columnMinX: 112, columnMaxX: 584), hidden)
        // Exactly the minimum: shown at the minimum.
        let edge = L.fieldWidths(fieldMinX: 300, columnMinX: 0,
                                  columnMaxX: 300 + L.fieldMinWidth + L.columnTrailingInset)
        XCTAssertEqual(edge, .init(min: L.fieldMinWidth, ideal: L.fieldMinWidth,
                                   max: L.fieldMinWidth, hidden: false))
    }

    /// The same placeholder edge, once the column widens again: shown. The
    /// hidden field's box is still measured, so its edge is current.
    func testHiddenFieldComesBackWhenTheColumnWidens() {
        XCTAssertTrue(L.fieldWidths(fieldMinX: 486, columnMinX: 112, columnMaxX: 584).hidden)
        let back = L.fieldWidths(fieldMinX: 486, columnMinX: 112, columnMaxX: 900)
        XCTAssertFalse(back.hidden)
        XCTAssertEqual(back.ideal, L.fieldIdealWidth)
    }

    /// A left edge outside the column (another space, or past its right
    /// edge) does not hide the field in a column wide enough: the defaults,
    /// bounded by the column. Only a column narrower than the title plus the
    /// minimum hides it then.
    func testLeftEdgeOutsideTheColumnDoesNotHide() {
        let far = L.fieldWidths(fieldMinX: 1_100, columnMinX: 300, columnMaxX: 1_050)
        XCTAssertFalse(far.hidden)
        XCTAssertEqual(far.ideal, L.fieldIdealWidth)
        XCTAssertEqual(far.min, L.fieldMinWidth)
        // Column 400 wide: room after the title is 400 - 160 - 8 = 232.
        let narrow = L.fieldWidths(fieldMinX: 500, columnMinX: 0, columnMaxX: 400)
        XCTAssertFalse(narrow.hidden)
        XCTAssertEqual(narrow.ideal, 400 - L.titleAllowance - L.columnTrailingInset)
        XCTAssertEqual(narrow.max, narrow.ideal)
        // Too narrow even for the minimum after the title: hidden.
        XCTAssertTrue(L.fieldWidths(fieldMinX: nil, columnMinX: 0,
                                    columnMaxX: L.hiddenBelowColumnWidth - 1).hidden)
        XCTAssertFalse(L.fieldWidths(fieldMinX: nil, columnMinX: 0,
                                     columnMaxX: L.hiddenBelowColumnWidth).hidden)
    }

    /// The window away from the screen's origin (another monitor at its
    /// left, x = 2560, or right, -1920): in screen space every edge carries
    /// the offset, and the rule gives the same widths as at the origin.
    func testWindowAwayFromTheScreenOriginGivesTheSameWidths() {
        for offset: CGFloat in [0, 200, 2_560, -1_920] {
            // List only: a wide column.
            XCTAssertEqual(L.fieldWidths(fieldMinX: 180 + offset, columnMinX: 70 + offset,
                                         columnMaxX: 1_200 + offset),
                           L.fieldWidths(fieldMinX: 180, columnMinX: 70, columnMaxX: 1_200),
                           "offset \(offset)")
            let wide = L.fieldWidths(fieldMinX: 180 + offset, columnMinX: 70 + offset,
                                     columnMaxX: 1_200 + offset)
            XCTAssertFalse(wide.hidden, "offset \(offset)")
            XCTAssertEqual(wide.ideal, L.fieldIdealWidth, "offset \(offset)")
            // Three panes, a ~750 pt list column.
            let three = L.fieldWidths(fieldMinX: 420 + offset, columnMinX: 300 + offset,
                                      columnMaxX: 1_050 + offset)
            XCTAssertFalse(three.hidden, "offset \(offset)")
            XCTAssertEqual(three.ideal, L.fieldIdealWidth, "offset \(offset)")
            // Narrow column: shrinks by the same rule.
            XCTAssertEqual(L.fieldWidths(fieldMinX: 300 + offset, columnMinX: 100 + offset,
                                         columnMaxX: 508 + offset).ideal, 200, "offset \(offset)")
        }
    }

    /// Edges from two spaces (the field in screen space at x 2560 + 180, the
    /// column in window space): the field's left edge cannot be left of its
    /// column, so these do not describe one layout and the field keeps its
    /// defaults instead of hiding. The reverse mix (field in window space,
    /// column in screen space) puts the field left of its column too.
    func testMixedSpacesNeverHideTheField() {
        let defaults = L.FieldWidths(min: L.fieldMinWidth, ideal: L.fieldIdealWidth,
                                     max: L.fieldMaxWidth, hidden: false)
        XCTAssertEqual(L.fieldWidths(fieldMinX: 180, columnMinX: 2_560 + 70,
                                     columnMaxX: 2_560 + 1_200), defaults)
        XCTAssertEqual(L.fieldWidths(fieldMinX: 180, columnMinX: 300, columnMaxX: 1_050), defaults)
        // A column not measured yet (or empty) is not a reason to hide either.
        XCTAssertEqual(L.fieldWidths(fieldMinX: 180, columnMinX: nil, columnMaxX: 1_200), defaults)
        XCTAssertEqual(L.fieldWidths(fieldMinX: 180, columnMinX: 100, columnMaxX: 100), defaults)
    }
}
