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
        /// The reading pane's column, panel included.
        var column: CGFloat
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
        let views = split.arrangedSubviews
        return Widths(list: views[1].frame.width, column: views[2].frame.width)
    }

    /// Moves divider 1 left by `listGives` points (right when negative).
    /// The sidebar keeps its width by construction.
    @MainActor
    func moveListDivider(by listGives: CGFloat) {
        guard let split, split.window != nil, split.arrangedSubviews.count == 3 else { return }
        if listGives != 0 {
            let position = split.arrangedSubviews[1].frame.maxX - listGives
            split.setPosition(position.rounded(), ofDividerAt: 1)
        }
        listAfterMove = split.arrangedSubviews[1].frame.width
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
