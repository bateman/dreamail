import SwiftUI
import AppKit

/// Keeps the far column's width while the user drags a divider of the
/// three-pane `NavigationSplitView`: during the drag the far column's holding
/// priority is raised above the drag's own (`dragThatCannotResizeWindow`,
/// 490), then put back. The columns' own priorities (260, 255, 250) sit below
/// it, so AppKit let a drag spill onto the column not next to the divider.
/// Acts only on a mouse drag of a divider: a collapse, a pane shown or
/// hidden, or a window move also post a resize with a divider index, without
/// a left-mouse event; a window resize or a layout pass posts none.
struct SplitDividerHolder: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { HolderView() }
    func updateNSView(_ view: NSView, context: Context) {}

    /// The three-column split view a view of the list column sits in: its
    /// first ancestor `NSSplitView` with three arranged subviews. Shared
    /// with `SplitColumns`, which moves divider 1 for the Calendar panel.
    static func threeColumnSplit(above view: NSView) -> NSSplitView? {
        var ancestor = view.superview
        while let candidate = ancestor {
            if let split = candidate as? NSSplitView, split.arrangedSubviews.count == 3 { return split }
            ancestor = candidate.superview
        }
        return nil
    }

    private final class HolderView: NSView {
        private var observer: NSObjectProtocol?
        private weak var controller: NSSplitViewController?
        /// The holding priorities before the drag, and the column held; non-nil
        /// while one is held.
        private var saved: (priorities: [NSLayoutConstraint.Priority], column: Int)?
        private var restoreWork: DispatchWorkItem?
        /// True while the first drag settles divider 1: its own resize is not a drag.
        private var settling = false
        /// Split views whose divider 1 was already settled by a first drag.
        private static let settled = NSHashTable<NSSplitView>.weakObjects()

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        // TEMP probe (test/fix-divider-drag-flake), removed before review:
        // what the split view and the window see around a divider drag.
        // UI tests only; read through the accessibility value.
        private let probing = ProcessInfo.processInfo.environment["DREAMAIL_UI_TEST"] == "1"
        private var probeLog: [String] = []
        private var probeObservers: [NSObjectProtocol] = []
        private var probeMonitor: Any?
        /// Probe only: block the main thread this long at the first mouse down
        /// on the split, so the drag's events reach it in one burst.
        private var probeStall = Double(ProcessInfo.processInfo.environment["DREAMAIL_PROBE_STALL_MS"] ?? "") ?? 0

        private func note(_ text: String) {
            guard probing, probeLog.last != text else { return }
            probeLog.append(text)
            if probeLog.count > 40 { probeLog.removeFirst(probeLog.count - 40) }
            setAccessibilityValue(probeLog.joined(separator: " | "))
        }

        private static func positions(_ split: NSSplitView) -> String {
            let ends = split.arrangedSubviews.dropLast().map { String(format: "%.1f", $0.frame.maxX) }
            return "[" + ends.joined(separator: ",") + "]"
        }

        private func startProbe(_ split: NSSplitView) {
            guard probing else { return }
            setAccessibilityElement(true)
            setAccessibilityIdentifier("splitDividerProbe")
            setAccessibilityLabel("splitDividerProbe")
            note("attach split#\(ObjectIdentifier(split).hashValue % 10_000) \(Self.positions(split))")
            let center = NotificationCenter.default
            probeObservers.append(center.addObserver(
                forName: NSSplitView.didResizeSubviewsNotification, object: split, queue: .main
            ) { [weak self, weak split] notification in
                MainActor.assumeIsolated {
                    guard let self, let split else { return }
                    let index = notification.userInfo?["NSSplitViewDividerIndex"] as? Int
                    self.note("did d\(index.map { "\($0)" } ?? "-") \(Self.positions(split))")
                }
            })
            probeMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) {
                [weak self, weak split] event in
                guard let self, let split, let window = split.window, event.window === window else { return event }
                let point = event.locationInWindow
                if event.type == .leftMouseDown {
                    let root = window.contentView?.superview ?? window.contentView
                    let hit = root?.hitTest(point)
                    let name = hit.map { String(describing: type(of: $0)) } ?? "nil"
                    let lag = Int((ProcessInfo.processInfo.systemUptime - event.timestamp) * 1000)
                    self.note("down (\(Int(point.x)),\(Int(point.y))) lag \(lag) ms hit \(name)\(hit === split ? "=split" : "")"
                              + " key \(window.isKeyWindow) \(Self.positions(split))")
                    if hit === split, self.probeStall > 0 {
                        self.note("stall \(Int(self.probeStall)) ms")
                        Thread.sleep(forTimeInterval: self.probeStall / 1000)
                        self.probeStall = 0
                    }
                } else {
                    let lag = Int((ProcessInfo.processInfo.systemUptime - event.timestamp) * 1000)
                    self.note("up (\(Int(point.x)),\(Int(point.y))) lag \(lag) ms \(Self.positions(split))")
                }
                return event
            }
        }

        /// A 1 pt frame at the window's bottom-left corner: covering the list column,
        /// the probe took XCUITest's hit points from the views under it.
        override func accessibilityFrame() -> NSRect {
            guard probing, let window else { return super.accessibilityFrame() }
            return NSRect(origin: window.frame.origin, size: NSSize(width: 1, height: 1))
        }

        private func stopProbe() {
            for item in probeObservers { NotificationCenter.default.removeObserver(item) }
            probeObservers = []
            if let probeMonitor { NSEvent.removeMonitor(probeMonitor) }
            probeMonitor = nil
        }
        // End of TEMP probe.

        deinit {
            if let observer { NotificationCenter.default.removeObserver(observer) }
            restoreWork?.cancel()
            for item in probeObservers { NotificationCenter.default.removeObserver(item) }
            if let probeMonitor { NSEvent.removeMonitor(probeMonitor) }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            restore()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            stopProbe()
            guard window != nil, let split = splitView() else { return }
            startProbe(split)
            observer = NotificationCenter.default.addObserver(
                forName: NSSplitView.willResizeSubviewsNotification, object: split, queue: .main
            ) { [weak self, weak split] notification in
                MainActor.assumeIsolated {
                    guard let self, let split else { return }
                    let index = notification.userInfo?["NSSplitViewDividerIndex"] as? Int
                    self.note("will d\(index.map { "\($0)" } ?? "-") ev \(NSApp.currentEvent.map { "\($0.type.rawValue)" } ?? "nil")"
                              + " \(Self.positions(split))")
                    self.hold(split, notification)
                }
            }
        }

        private func splitView() -> NSSplitView? { SplitDividerHolder.threeColumnSplit(above: self) }

        private func hold(_ split: NSSplitView, _ notification: Notification) {
            guard !settling, let event = NSApp.currentEvent, event.window === split.window,
                  event.type == .leftMouseDown || event.type == .leftMouseDragged,
                  let index = notification.userInfo?["NSSplitViewDividerIndex"] as? Int,
                  index == 0 || index == 1,
                  let controller = split.delegate as? NSSplitViewController,
                  controller.splitViewItems.count == 3 else { return }
            // The first hold on a split squeezed the reading pane (macOS 27):
            // on its first drag, set divider 1 where it already is, so the
            // hold finds a settled layout. Never before the user drags.
            if !Self.settled.contains(split) {
                Self.settled.add(split)
                settling = true
                note("settle d1 to \(split.arrangedSubviews[1].frame.maxX) from \(Self.positions(split))")
                split.setPosition(split.arrangedSubviews[1].frame.maxX, ofDividerAt: 1)
                note("settled \(Self.positions(split))")
                settling = false
            }
            // 1|2 holds the reading pane, 2|3 the sidebar.
            let column = index == 0 ? 2 : 0
            // Another divider within 0.3 s: put the other column back first.
            if let saved, saved.column != column { restore() }
            let items = controller.splitViewItems
            if saved == nil {
                saved = (items.map { $0.holdingPriority }, column)
                self.controller = controller
            }
            items[column].holdingPriority = NSLayoutConstraint.Priority(600)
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
            defer { saved = nil; controller = nil }
            guard let saved, let items = controller?.splitViewItems,
                  saved.priorities.count == items.count else { return }
            for (item, value) in zip(items, saved.priorities) { item.holdingPriority = value }
        }
    }
}
