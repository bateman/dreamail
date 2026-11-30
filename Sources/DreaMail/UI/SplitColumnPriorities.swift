import SwiftUI
import AppKit

/// Resize priorities of the three columns (sidebar, list, reading pane).
/// A higher holding priority resists resizing. With the SwiftUI defaults the
/// columns tie, so a divider drag redistributed width onto the column that
/// was not next to it (owner's report): 2|3 moved the sidebar, 1|2 moved the
/// reading pane. Sidebar > reading pane > list: each drag then changes only
/// the two columns beside the divider, and a window resize goes to the list.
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

/// Applies `SplitColumnPriorities` to the `NSSplitViewController` that hosts
/// the surrounding `NavigationSplitView`.
struct SplitColumnPrioritiesApplier: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ view: NSView, context: Context) { (view as? Probe)?.apply() }

    private final class Probe: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
            // The split controller may attach its items after this view lands.
            DispatchQueue.main.async { [weak self] in self?.apply() }
        }

        func apply() {
            var ancestor = superview
            while let view = ancestor {
                if let split = view as? NSSplitView,
                   let controller = split.delegate as? NSSplitViewController {
                    let items = controller.splitViewItems
                    for (index, item) in items.enumerated() {
                        if let value = SplitColumnPriorities.priority(index: index, count: items.count),
                           item.holdingPriority.rawValue != value {
                            item.holdingPriority = NSLayoutConstraint.Priority(value)
                        }
                    }
                    return
                }
                ancestor = view.superview
            }
        }
    }
}
