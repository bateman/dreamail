import SwiftUI
import AppKit

/// Applies `SplitColumnPriorities` to the `NSSplitViewController` that hosts
/// the surrounding `NavigationSplitView`, but only while a divider is held
/// down: the initial layout and window resizes keep AppKit's own priorities.
struct SplitColumnPrioritiesApplier: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Probe: NSView {
        private var monitor: Any?
        private var resignObserver: NSObjectProtocol?
        /// The priorities AppKit had before a drag; non-nil while one is on.
        private var saved: [Float]?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
            resignObserver = nil
            restore()
            guard let window else { return }
            // NSSplitView tracks a drag in its own loop, so the mouse-up may
            // not reach the monitor; losing focus restores too.
            resignObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.restore() }
            }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
                MainActor.assumeIsolated { self?.handle(event) }
                return event
            }
        }

        private func splitView() -> (NSSplitView, NSSplitViewController)? {
            var ancestor = superview
            while let view = ancestor {
                if let split = view as? NSSplitView, let controller = split.delegate as? NSSplitViewController {
                    return (split, controller)
                }
                ancestor = view.superview
            }
            return nil
        }

        private func handle(_ event: NSEvent) {
            guard let (split, controller) = splitView() else { return }
            let items = controller.splitViewItems
            // Any click first puts back what the last drag changed (its own
            // mouse-up can be swallowed by the split view's tracking loop).
            restore()
            if event.type == .leftMouseUp { return }
            guard event.window === window, saved == nil, items.count == 3,
                  onDivider(split, at: split.convert(event.locationInWindow, from: nil)) else { return }
            saved = items.map { $0.holdingPriority.rawValue }
            for (index, item) in items.enumerated() {
                if let value = SplitColumnPriorities.priority(index: index, count: items.count) {
                    item.holdingPriority = NSLayoutConstraint.Priority(value)
                }
            }
        }

        /// Puts back the priorities read before the drag.
        private func restore() {
            guard let saved, let (_, controller) = splitView() else { self.saved = nil; return }
            let items = controller.splitViewItems
            if saved.count == items.count {
                for (item, value) in zip(items, saved) { item.holdingPriority = NSLayoutConstraint.Priority(value) }
            }
            self.saved = nil
        }

        /// The point lies on a divider, a few points of slack on each side.
        private func onDivider(_ split: NSSplitView, at point: NSPoint) -> Bool {
            let views = split.arrangedSubviews
            guard views.count > 1, point.y >= 0, point.y <= split.bounds.height else { return false }
            return (0..<(views.count - 1)).contains { index in
                point.x >= views[index].frame.maxX - 4 && point.x <= views[index + 1].frame.minX + 4
            }
        }
    }
}
