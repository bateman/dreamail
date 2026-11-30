import CoreGraphics

/// After a user drag of one divider of the three-pane split, which other
/// divider to move so that the column on the far side keeps its width.
/// AppKit spreads a drag over the columns it likes (owner's report): 1|2
/// moved the reading pane, 2|3 moved the sidebar. Divider 0 is sidebar | list,
/// divider 1 is list | reading pane.
enum SplitDividerHold {
    struct Move: Equatable {
        let divider: Int
        let position: CGFloat
    }

    /// `sidebarWidth` and `paneWidth` are the widths before the drag.
    /// Nil for any divider other than 0 and 1.
    static func move(draggedDivider: Int, boundsWidth: CGFloat, sidebarWidth: CGFloat,
                     paneWidth: CGFloat, dividerThickness: CGFloat) -> Move? {
        switch draggedDivider {
        case 0: return Move(divider: 1, position: boundsWidth - paneWidth - dividerThickness)
        case 1: return Move(divider: 0, position: sidebarWidth)
        default: return nil
        }
    }
}
