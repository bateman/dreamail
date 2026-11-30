import CoreGraphics

/// Which column of the three-pane split must not change width while the user
/// drags a divider. AppKit lets the divider drag cascade past the neighbour's
/// minimum onto the next column (owner's report): 1|2 moved the reading pane,
/// 2|3 moved the sidebar. Divider 0 is sidebar | list, divider 1 is list |
/// reading pane. Columns are 0 sidebar, 1 list, 2 reading pane.
enum SplitDividerHold {
    /// Above the priority of the divider drag itself (AppKit's
    /// `dragThatCannotResizeWindow`, 490): a column held at this priority
    /// resists the drag instead of giving way. The default holding priorities
    /// (about 250 to 260) are below it, which is why the far column gave way.
    static let heldPriority: Float = 600

    /// The column to hold while `draggedDivider` is dragged; nil for any other
    /// divider.
    static func heldColumn(draggedDivider: Int) -> Int? {
        switch draggedDivider {
        case 0: return 2
        case 1: return 0
        default: return nil
        }
    }
}
