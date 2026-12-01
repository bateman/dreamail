import SwiftUI
import AppKit

/// The three-pane split view's column widths, and the one move the Calendar
/// panel makes on it: divider 1 (list | reading pane), never divider 0, so
/// the sidebar's width is never set (DEC-111, §8.2 of
/// `docs/calendar-side-panel-analysis.md`).
///
/// `NSSplitView.setPosition(_:ofDividerAt:)` resizes only the two views
/// beside the divider. It is called from a button's mouse-up, ⌥⌘K's key
/// down, or the end of the panel's own edge drag, and always on the next
/// main-queue turn: never during a mouse drag on the split, so
/// `SplitDividerHolder` (which acts only on left-mouse down or drag) does
/// not take part.
final class SplitColumns {
    struct Widths {
        var list: CGFloat
    }

    fileprivate weak var split: NSSplitView?
    /// What the list has given the pushed panel (divider 1 moved left by
    /// it): given back if the split view goes away first (layout change,
    /// window closed), so the next three-pane layout does not start with a
    /// narrower list.
    var listGave: CGFloat = 0
    /// The list's width right after the panel last moved divider 1: if it
    /// is still that on close, nobody dragged, and the list gets back
    /// exactly `listGave`.
    var listAfterMove: CGFloat?

    /// The current widths, or nil when the three-pane split is not on
    /// screen.
    @MainActor
    func widths() -> Widths? {
        guard let split, split.window != nil, split.arrangedSubviews.count == 3 else { return nil }
        return Widths(list: Self.visibleList(split))
    }

    /// The list as seen between the two dividers. On macOS 26 a column's
    /// view can extend under the sidebar (CI run 46743304374: 628 pt of
    /// frame for a list drawn about 300 pt narrower), so its frame width
    /// is not the list's width.
    @MainActor
    private static func visibleList(_ split: NSSplitView) -> CGFloat {
        let views = split.arrangedSubviews
        let sidebarEnd = split.isSubviewCollapsed(views[0]) || views[0].isHidden
            ? views[1].frame.minX : views[0].frame.maxX + split.dividerThickness
        return max(0, views[1].frame.maxX - max(sidebarEnd, views[1].frame.minX))
    }

    /// Moves divider 1 left by `listGives` points (right when negative),
    /// never past where the split view itself lets it go: a position under
    /// the list's minimum made the split view push divider 0 left, and the
    /// sidebar lost its width (CI run 46743304374). Returns what moved.
    @MainActor
    @discardableResult
    func moveListDivider(by listGives: CGFloat) -> CGFloat {
        guard let split, split.window != nil, split.arrangedSubviews.count == 3 else { return 0 }
        let before = split.arrangedSubviews[1].frame.maxX
        if listGives != 0 {
            let lowest = split.minPossiblePositionOfDivider(at: 1)
            let highest = split.maxPossiblePositionOfDivider(at: 1)
            let position = min(max((before - listGives).rounded(), lowest), highest)
            split.setPosition(position, ofDividerAt: 1)
        }
        listAfterMove = Self.visibleList(split)
        return before - split.arrangedSubviews[1].frame.maxX
    }

    /// The split view is leaving its window with the panel still pushed.
    @MainActor
    fileprivate func giveBack() {
        guard listGave != 0 else { return }
        moveListDivider(by: -listGave)
        listGave = 0
    }
}

/// Finds the three-pane split for `SplitColumns`, from inside the list
/// column, the same way `SplitDividerHolder` does.
struct SplitColumnsLocator: NSViewRepresentable {
    let columns: SplitColumns

    func makeNSView(context: Context) -> NSView { LocatorView(columns: columns) }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class LocatorView: NSView {
        private let columns: SplitColumns

        init(columns: SplitColumns) {
            self.columns = columns
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { return nil }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { columns.giveBack() }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            columns.split = SplitDividerHolder.threeColumnSplit(above: self)
        }
    }
}
