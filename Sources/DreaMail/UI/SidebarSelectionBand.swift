import AppKit
import SwiftUI

/// Keeps AppKit's own selection highlight off the sidebar list where the app
/// paints the selected row itself, so the one painter is the row background
/// (`AccentSelectionBackground`, driven by `MailStore.selectedView`) and no
/// stale `selectedRow` of the list's table can show a second selected row.
/// The view draws nothing. It sits behind the list on the sidebar content's
/// width (the UI tests measure the band against its frame, x 72-312 on macOS
/// 26) and finds the list's own table, the one whose scroll view's centre lies
/// inside it, to set `selectionHighlightStyle`.
struct SidebarSelectionBand: NSViewRepresentable {
    let accent: MailAccent

    /// A click on the row that was already selected (the current folder).
    /// It changes no selection, so SwiftUI reports nothing: the row's tap
    /// gesture does not fire reliably in a List on macOS 27, and the
    /// selection binding is also written back during clicks elsewhere.
    var onReselect: () -> Void = {}

    func makeNSView(context: Context) -> BandView {
        let view = BandView()
        view.accent = accent
        view.onReselect = onReselect
        return view
    }

    func updateNSView(_ view: BandView, context: Context) {
        view.accent = accent
        view.onReselect = onReselect
        view.refresh()
    }

    final class BandView: NSView {
        var accent = MailAccent.default
        var onReselect: () -> Void = {}
        private weak var table: NSTableView?
        private var observers: [NSObjectProtocol] = []
        private var clickMonitor: Any?
        /// The row under the mouse down, when it was already the selected one.
        private var pressedSelectedRow: Int?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        // Reported to the UI tests: the view's frame is the sidebar content
        // area the geometry test measures the band against.
        override func isAccessibilityElement() -> Bool { true }
        override func accessibilityIdentifier() -> String { "sidebarSelectionBand" }
        override func accessibilityRole() -> NSAccessibility.Role? { .group }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            detach()
            refresh()
            if window == nil {
                if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
                clickMonitor = nil
            } else if clickMonitor == nil {
                clickMonitor = NSEvent.addLocalMonitorForEvents(
                    matching: [.leftMouseDown, .leftMouseUp]
                ) { [weak self] event in
                    MainActor.assumeIsolated { self?.track(event) }
                    return event
                }
            }
        }

        /// A press and release on the row that was selected before the press.
        private func track(_ event: NSEvent) {
            guard let table, event.window === table.window else { return }
            let point = table.convert(event.locationInWindow, from: nil)
            let row = table.visibleRect.contains(point) ? table.row(at: point) : -1
            if event.type == .leftMouseDown {
                if row >= 0 { UITestBreadcrumbs.record("sidebar press row \(row), selected \(table.selectedRow)") }
                pressedSelectedRow = row >= 0 && row == table.selectedRow ? row : nil
                return
            }
            defer { pressedSelectedRow = nil }
            guard let pressed = pressedSelectedRow, row == pressed else { return }
            UITestBreadcrumbs.record("sidebar reselect row \(row)")
            onReselect()
        }

        override func layout() {
            super.layout()
            refresh()
        }

        deinit {
            observers.forEach(NotificationCenter.default.removeObserver)
            if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        }

        func refresh() {
            if table?.window == nil { attach() }
            apply()
        }

        /// No AppKit highlight on any row while the app paints the selection.
        private func apply() {
            guard let table else { return }
            if table.selectionHighlightStyle != .none {
                table.selectionHighlightStyle = .none
            }
        }

        private func detach() {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            table = nil
        }

        /// The table of the list in this view's column: the one whose scroll
        /// view's centre lies inside this view.
        private func attach() {
            guard window != nil, let root = window?.contentView else { return }
            let mine = convert(bounds, to: nil)
            var found: NSTableView?
            func walk(_ view: NSView) {
                guard found == nil else { return }
                if let candidate = view as? NSTableView {
                    let host = candidate.enclosingScrollView ?? candidate
                    let frame = host.convert(host.bounds, to: nil)
                    if mine.contains(CGPoint(x: frame.midX, y: frame.midY)) { found = candidate }
                    return
                }
                view.subviews.forEach(walk)
            }
            walk(root)
            guard let table = found else { return }
            detach()
            self.table = table
            let center = NotificationCenter.default
            func watch(_ name: Notification.Name, _ object: AnyObject) {
                observers.append(center.addObserver(forName: name, object: object, queue: .main) {
                    [weak self] _ in
                    MainActor.assumeIsolated { self?.apply() }
                })
            }
            watch(NSTableView.selectionDidChangeNotification, table)
            table.postsFrameChangedNotifications = true
            watch(NSView.frameDidChangeNotification, table)
            if let clip = table.enclosingScrollView?.contentView {
                clip.postsBoundsChangedNotifications = true
                watch(NSView.boundsDidChangeNotification, clip)
            }
            watch(NSOutlineView.itemDidExpandNotification, table)
            watch(NSOutlineView.itemDidCollapseNotification, table)
        }
    }
}
