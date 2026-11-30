import SwiftUI
import AppKit

/// Keeps the far column's width while the user drags a divider of the
/// three-pane `NavigationSplitView` (`SplitDividerHold`). Reacts only to a
/// resize that carries a divider index in its userInfo (a user drag), never
/// to a window resize or a programmatic change.
///
/// Under `DREAMAIL_UI_TEST=1` the view is an accessibility element
/// (`splitDividerProbe`) whose value says what it saw, for the UI test.
struct SplitDividerHolder: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Probe: NSView {
        private var observers: [NSObjectProtocol] = []
        private var before: (sidebar: CGFloat, pane: CGFloat, divider: Int)?
        private var correcting = false
        /// Timestamp of the mouse event whose drag step was last corrected: the
        /// resize notifications our own correction causes arrive later, for the
        /// same event, and must not be corrected again (they ping-ponged).
        private var correctedEvent: TimeInterval = -1
        private var log = "installed"
        private let reporting = ProcessInfo.processInfo.environment["DREAMAIL_UI_TEST"] == "1"

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard window != nil, let split = splitView() else { return }
            if reporting {
                setAccessibilityElement(true)
                setAccessibilityIdentifier("splitDividerProbe")
                setAccessibilityLabel("splitDividerProbe")
                note("attached, \(split.arrangedSubviews.count) columns")
            }
            observers.append(NotificationCenter.default.addObserver(
                forName: NSSplitView.willResizeSubviewsNotification, object: split, queue: .main
            ) { [weak self] note in
                MainActor.assumeIsolated { self?.willResize(split, note) }
            })
            observers.append(NotificationCenter.default.addObserver(
                forName: NSSplitView.didResizeSubviewsNotification, object: split, queue: .main
            ) { [weak self] note in
                MainActor.assumeIsolated { self?.didResize(split, note) }
            })
        }

        private func splitView() -> NSSplitView? {
            var ancestor = superview
            while let view = ancestor {
                if let split = view as? NSSplitView, split.arrangedSubviews.count == 3 { return split }
                ancestor = view.superview
            }
            return nil
        }

        private func dividerIndex(_ note: Notification) -> Int? {
            note.userInfo?["NSSplitViewDividerIndex"] as? Int
        }

        /// The mouse event of a user drag step in progress; nil for anything else
        /// (window resize, layout pass, programmatic change).
        private func dragEvent() -> NSEvent? {
            guard let event = NSApplication.shared.currentEvent,
                  event.type == .leftMouseDragged || event.type == .leftMouseDown else { return nil }
            return event
        }

        private func willResize(_ split: NSSplitView, _ note: Notification) {
            guard !correcting, let event = dragEvent(), event.timestamp != correctedEvent else { return }
            guard let index = dividerIndex(note) else { self.note("will: no divider index"); return }
            let views = split.arrangedSubviews
            before = (views[0].frame.width, views[2].frame.width, index)
            self.note("will: divider \(index), sidebar \(views[0].frame.width), pane \(views[2].frame.width)")
        }

        private func didResize(_ split: NSSplitView, _ note: Notification) {
            guard !correcting, let start = before, let event = dragEvent(),
                  event.timestamp != correctedEvent else { return }
            before = nil
            correctedEvent = event.timestamp
            guard let move = SplitDividerHold.move(
                draggedDivider: start.divider, boundsWidth: split.bounds.width,
                sidebarWidth: start.sidebar, paneWidth: start.pane,
                dividerThickness: split.dividerThickness) else { return }
            correcting = true
            split.setPosition(move.position, ofDividerAt: move.divider)
            correcting = false
            let views = split.arrangedSubviews
            self.note("did: held divider \(move.divider) at \(move.position), now sidebar \(views[0].frame.width), pane \(views[2].frame.width)")
        }

        private func note(_ text: String) {
            guard reporting else { return }
            log = String(([text] + log.split(separator: "|").map(String.init)).prefix(6).joined(separator: "|"))
            setAccessibilityValue(log)
        }
    }
}
