import SwiftUI
import AppKit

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
