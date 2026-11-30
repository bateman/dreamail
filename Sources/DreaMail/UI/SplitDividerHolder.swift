import SwiftUI
import AppKit

/// Keeps the far column's width while the user drags a divider of the
/// three-pane `NavigationSplitView` (`SplitDividerHold`): during the drag the
/// far column's holding priority is raised above the drag's own, then put back.
/// Reacts only to a resize whose userInfo carries a divider index (a user
/// drag), never to a window resize or a layout pass.
struct SplitDividerHolder: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Probe: NSView {
        private var observer: NSObjectProtocol?
        /// The holding priorities before the drag; non-nil while one is held.
        private var saved: [NSLayoutConstraint.Priority]?
        private var restoreWork: DispatchWorkItem?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            restore()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            guard window != nil, let split = splitView() else { return }
            observer = NotificationCenter.default.addObserver(
                forName: NSSplitView.willResizeSubviewsNotification, object: split, queue: .main
            ) { [weak self] notification in
                MainActor.assumeIsolated { self?.hold(split, notification) }
            }
            settleOnce(split)
        }

        /// Windows whose divider 1 was already settled.
        private static let settled = NSHashTable<NSWindow>.weakObjects()

        /// The first hold after launch squeezed the reading pane (macOS 27):
        /// once per window, after the first layout, set divider 1 where it
        /// already is, so the first drag finds a settled layout. Never again:
        /// the split is rebuilt on every layout change (pane shown, full-window
        /// conversation closed), and a settle then fixed a stale position.
        private func settleOnce(_ split: NSSplitView, attempt: Int = 0) {
            guard let window = split.window, !Self.settled.contains(window), attempt < 20 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self, weak split] in
                MainActor.assumeIsolated {
                    guard let self, let split, let window = split.window,
                          !Self.settled.contains(window) else { return }
                    let views = split.arrangedSubviews
                    guard window.isVisible, views.count == 3,
                          views[1].frame.width > 0, views[2].frame.width > 0,
                          !split.isSubviewCollapsed(views[2]) else {
                        return self.settleOnce(split, attempt: attempt + 1)
                    }
                    Self.settled.add(window)
                    split.setPosition(views[1].frame.maxX, ofDividerAt: 1)
                }
            }
        }

        private func splitView() -> NSSplitView? {
            var ancestor = superview
            while let view = ancestor {
                if let split = view as? NSSplitView, split.arrangedSubviews.count == 3 { return split }
                ancestor = view.superview
            }
            return nil
        }

        private func hold(_ split: NSSplitView, _ notification: Notification) {
            // Only a drag of the divider by the mouse: a collapse, a pane
            // shown or hidden, or a window move also carry a divider index.
            guard let event = NSApp.currentEvent, event.window === split.window,
                  event.type == .leftMouseDown || event.type == .leftMouseDragged,
                  let index = notification.userInfo?["NSSplitViewDividerIndex"] as? Int,
                  let column = SplitDividerHold.heldColumn(draggedDivider: index),
                  let controller = split.delegate as? NSSplitViewController,
                  controller.splitViewItems.count == 3 else { return }
            let items = controller.splitViewItems
            if saved == nil {
                saved = items.map { $0.holdingPriority }
            }
            items[column].holdingPriority = NSLayoutConstraint.Priority(SplitDividerHold.heldPriority)
            // The drag ends without a notification of its own: put the
            // priorities back shortly after the last drag step.
            restoreWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated { self?.restore() }
            }
            restoreWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
        }

        private func restore() {
            restoreWork?.cancel()
            restoreWork = nil
            guard let saved, let split = splitView(),
                  let controller = split.delegate as? NSSplitViewController else { self.saved = nil; return }
            let items = controller.splitViewItems
            if saved.count == items.count {
                for (item, value) in zip(items, saved) { item.holdingPriority = value }
            }
            self.saved = nil
        }
    }
}
