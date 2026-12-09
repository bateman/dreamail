import XCTest

final class ListHeaderLayoutTests: XCTestCase {
    func testFieldWidthsAreOrdered() {
        XCTAssertLessThan(ListHeaderLayout.fieldMinWidth, ListHeaderLayout.fieldIdealWidth)
        XCTAssertLessThan(ListHeaderLayout.fieldIdealWidth, ListHeaderLayout.fieldMaxWidth)
    }
}

final class ListHeaderFieldWidthTests: XCTestCase {
    private typealias L = ListHeaderLayout

    /// The field's left edge moves by a few points with each hide/show: the
    /// decision must not follow it back and forth around the threshold.
    func testHiddenStateDoesNotFlipOnSmallEdgeMoves() {
        // Column 0...500, field edge e: room = 500 - e - inset.
        func hidden(_ e: CGFloat, was: Bool) -> Bool {
            L.fieldWidths(fieldMinX: e, columnMinX: 0, columnMaxX: 500, wasHidden: was).hidden
        }
        let edge = 500 - L.columnTrailingInset - L.fieldMinWidth // room == minimum
        XCTAssertFalse(hidden(edge, was: false))
        XCTAssertTrue(hidden(edge + 1, was: false))
        // Hidden: stays hidden until the room is clearly back.
        XCTAssertTrue(hidden(edge, was: true))
        XCTAssertTrue(hidden(edge - L.showHysteresis + 1, was: true))
        XCTAssertFalse(hidden(edge - L.showHysteresis, was: true))
        // Alternating inputs around the threshold settle at once.
        var state = false
        var seen: [Bool] = []
        for i in 0..<10 {
            state = hidden(edge + (i.isMultiple(of: 2) ? 1 : -10), was: state)
            seen.append(state)
        }
        XCTAssertEqual(Set(seen.dropFirst()).count, 1)
    }

    func testNotMeasuredYetKeepsTheDefaults() {
        let w = L.fieldWidths(fieldMinX: nil, columnMinX: 0, columnMaxX: 1_000)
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

    /// Buttons after the field take their room off it: the minimum window,
    /// sidebar open, AI and Calendar on (field at 698, column end 1122).
    func testTrailingReserveShrinksTheField() {
        let w = L.fieldWidths(fieldMinX: 698, columnMinX: 422, columnMaxX: 1_122,
                              trailingReserve: 88 + 104)
        XCTAssertEqual(w.ideal, 1_122 - 698 - L.columnTrailingInset - 192)
        XCTAssertEqual(w.min, L.fieldMinWidth)
        XCTAssertEqual(L.fieldWidths(fieldMinX: 698, columnMinX: 422, columnMaxX: 1_122).ideal,
                       L.fieldIdealWidth)
    }

    /// A pushed Calendar panel (260 pt) or an open Ask AI panel ends the
    /// column before the window's edge: the buttons lie over the panel, and
    /// the field keeps the column's room (1200-pt window, list only).
    func testNoReserveWhenAPanelEndsTheColumnFirst() {
        let reserve = L.trailingReserve(buttons: 88 + 104, columnToWindowEdge: 260)
        XCTAssertEqual(reserve, 0)
        let w = L.fieldWidths(fieldMinX: 412, columnMinX: 132, columnMaxX: 620,
                              trailingReserve: reserve)
        XCTAssertFalse(w.hidden)
        XCTAssertEqual(w.ideal, 620 - 412 - L.columnTrailingInset)
        XCTAssertEqual(L.trailingReserve(buttons: 192, columnToWindowEdge: 0), 192)
        XCTAssertEqual(L.trailingReserve(buttons: 192, columnToWindowEdge: 100), 92)
    }

    /// No measured field edge: the reserve is not taken off, so a column at
    /// least `hiddenBelowColumnWidth` wide never hides the field (#130).
    func testFallbackIgnoresTheReserve() {
        let width = L.hiddenBelowColumnWidth
        let w = L.fieldWidths(fieldMinX: nil, columnMinX: 0, columnMaxX: width,
                              trailingReserve: 192)
        XCTAssertFalse(w.hidden)
        XCTAssertEqual(w, L.fieldWidths(fieldMinX: nil, columnMinX: 0, columnMaxX: width))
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

    /// A plausible edge with room for less than the ideal: shown, within the room.
    func testPlausibleEdgeBoundsTheWidth() {
        let w = L.fieldWidths(fieldMinX: 486, columnMinX: 112, columnMaxX: 664)
        XCTAssertFalse(w.hidden)
        XCTAssertEqual(w.ideal, 664 - 486 - L.columnTrailingInset)
        XCTAssertEqual(w.max, w.ideal)
        XCTAssertLessThanOrEqual(486 + w.max, 664 - L.columnTrailingInset)
    }

    /// A left edge more than `maxLead` right of the column's left edge, or
    /// left of the column, is not believed: the defaults, bounded by the
    /// column, never hidden in a column of `hiddenBelowColumnWidth` or more.
    func testImplausibleEdgeDoesNotHide() {
        for fieldMinX: CGFloat in [1_000, 1_100, 200] {
            let w = L.fieldWidths(fieldMinX: fieldMinX, columnMinX: 300, columnMaxX: 1_050)
            XCTAssertFalse(w.hidden, "\(fieldMinX)")
            XCTAssertEqual(w.ideal, L.fieldIdealWidth, "\(fieldMinX)")
            XCTAssertEqual(w.min, L.fieldMinWidth, "\(fieldMinX)")
            XCTAssertEqual(w.max, 1_050 - 300 - L.maxLead - L.columnTrailingInset, "\(fieldMinX)")
        }
        // Bounded by the column: room after the lead is 600 - 420 - 8 = 172.
        let narrow = L.fieldWidths(fieldMinX: 500, columnMinX: 0, columnMaxX: 600)
        XCTAssertFalse(narrow.hidden)
        XCTAssertEqual(narrow.ideal, 600 - L.maxLead - L.columnTrailingInset)
        XCTAssertEqual(narrow.max, narrow.ideal)
        // At least `hiddenBelowColumnWidth`: shown whatever the edge.
        for fieldMinX: CGFloat? in [nil, -5_000, 5_000, L.maxLead + 1] {
            XCTAssertFalse(L.fieldWidths(fieldMinX: fieldMinX, columnMinX: 0,
                                         columnMaxX: L.hiddenBelowColumnWidth).hidden)
        }
        XCTAssertTrue(L.fieldWidths(fieldMinX: nil, columnMinX: 0,
                                    columnMaxX: L.hiddenBelowColumnWidth - 1).hidden)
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
        XCTAssertEqual(L.fieldWidths(fieldMinX: 180, columnMinX: 300, columnMaxX: 1_300), defaults)
        // A column not measured yet (or empty) is not a reason to hide either.
        XCTAssertEqual(L.fieldWidths(fieldMinX: 180, columnMinX: nil, columnMaxX: 1_200), defaults)
        XCTAssertEqual(L.fieldWidths(fieldMinX: 180, columnMinX: 100, columnMaxX: 100), defaults)
    }

    /// Three panes: the field fills the room up to the column's end, follows
    /// its width, and stops at `fieldFillMaxWidth`.
    func testThreePanesFillTheListColumn() {
        // Owner's three panes: list column 290...1040, field at 340.
        let wide = L.fieldWidths(fieldMinX: 340, columnMinX: 290, columnMaxX: 1_040, fillsColumn: true)
        XCTAssertEqual(wide, .init(min: L.fieldMinWidth, ideal: 1_040 - 340 - L.columnTrailingInset,
                                   max: 1_040 - 340 - L.columnTrailingInset, hidden: false))
        // The divider dragged left: narrower, still to the column's end.
        let narrower = L.fieldWidths(fieldMinX: 340, columnMinX: 290, columnMaxX: 800, fillsColumn: true)
        XCTAssertEqual(narrower.ideal, 800 - 340 - L.columnTrailingInset)
        XCTAssertEqual(narrower.max, narrower.ideal)
        // A very wide column: capped.
        let capped = L.fieldWidths(fieldMinX: 340, columnMinX: 290, columnMaxX: 2_000, fillsColumn: true)
        XCTAssertEqual(capped.ideal, L.fieldFillMaxWidth)
        XCTAssertEqual(capped.max, L.fieldFillMaxWidth)
        // Too little room: hidden, as without filling.
        XCTAssertTrue(L.fieldWidths(fieldMinX: 486, columnMinX: 112, columnMaxX: 584, fillsColumn: true).hidden)
        // Not filling (list only): the usual ideal and maximum.
        let listOnly = L.fieldWidths(fieldMinX: 340, columnMinX: 290, columnMaxX: 2_000)
        XCTAssertEqual(listOnly.ideal, L.fieldIdealWidth)
        XCTAssertEqual(listOnly.max, L.fieldMaxWidth)
    }
}
