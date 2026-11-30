import Foundation

/// Resize priorities of the three columns (sidebar, list, reading pane).
/// A higher holding priority resists resizing. With the SwiftUI defaults the
/// columns tie, so a divider drag redistributed width onto the column that
/// was not next to it (owner's report): 2|3 moved the sidebar, 1|2 moved the
/// reading pane. Sidebar > reading pane > list, applied only while a divider
/// is held down: the drag then changes only the two columns beside it. The
/// initial layout and window resizes keep AppKit's own priorities.
enum SplitColumnPriorities {
    static let sidebar: Float = 270
    static let list: Float = 250
    static let detail: Float = 260

    /// Priority for the column at `index` of `count`; nil for any other
    /// column count (the two-column layouts keep the defaults).
    static func priority(index: Int, count: Int) -> Float? {
        guard count == 3 else { return nil }
        return [sidebar, list, detail][index]
    }
}
