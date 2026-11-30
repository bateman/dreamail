import SwiftUI
import AppKit

/// Keeps the far column's width while the user drags a divider of the
/// three-pane `NavigationSplitView` (`SplitDividerHold`): during the drag the
/// far column's holding priority is raised above the drag's own, then put back.
/// Reacts only to a resize whose userInfo carries a divider index (a user
/// drag), never to a window resize or a layout pass.
///
/// Under `DREAMAIL_UI_TEST=1` the view is an accessibility element
/// (`splitDividerProbe`) whose value says what it saw, for the UI test.
struct SplitDividerHolder: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Probe: NSView {
        private var observer: NSObjectProtocol?
        /// The holding priorities before the drag; non-nil while one is held.
        private var saved: [NSLayoutConstraint.Priority]?
        private var restoreWork: DispatchWorkItem?
        private var log = "installed"
        private let reporting = ProcessInfo.processInfo.environment["DREAMAIL_UI_TEST"] == "1"

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            restore()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            guard window != nil, let split = splitView() else { return }
            if reporting {
                setAccessibilityElement(true)
                setAccessibilityIdentifier("splitDividerProbe")
                setAccessibilityLabel("splitDividerProbe")
                note("attached, \(split.arrangedSubviews.count) columns")
            }
            observer = NotificationCenter.default.addObserver(
                forName: NSSplitView.willResizeSubviewsNotification, object: split, queue: .main
            ) { [weak self] notification in
                MainActor.assumeIsolated { self?.hold(split, notification) }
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
            guard let index = notification.userInfo?["NSSplitViewDividerIndex"] as? Int,
                  let column = SplitDividerHold.heldColumn(draggedDivider: index),
                  let controller = split.delegate as? NSSplitViewController,
                  controller.splitViewItems.count == 3 else { return }
            let items = controller.splitViewItems
            if saved == nil {
                saved = items.map { $0.holdingPriority }
                note("hold: divider \(index) dragged, column \(column) held (was \(items[column].holdingPriority.rawValue))")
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
            note("restored")
        }

        private func note(_ text: String) {
            guard reporting else { return }
            log = ([text] + log.split(separator: "|").map(String.init)).prefix(6).joined(separator: "|")
            setAccessibilityValue(log)
        }
    }
}
