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

    /// The sidebar list's table, once found (one main window).
    @MainActor static weak var sidebarTable: NSTableView?

    /// A mouse click inside the sidebar list: a click on its current row
    /// reaches the selection binding only as the same value written back,
    /// which macOS 27 also does on its own while another click is handled
    /// (showing the reading pane, for one).
    @MainActor static func isSidebarClick(_ event: NSEvent?) -> Bool {
        guard let event, event.type == .leftMouseDown || event.type == .leftMouseUp,
              let table = sidebarTable, event.window === table.window else { return false }
        let point = table.convert(event.locationInWindow, from: nil)
        return table.visibleRect.contains(point)
    }

    func makeNSView(context: Context) -> BandView {
        let view = BandView()
        view.accent = accent
        return view
    }

    func updateNSView(_ view: BandView, context: Context) {
        view.accent = accent
        view.refresh()
    }

    final class BandView: NSView {
        var accent = MailAccent.default
        private weak var table: NSTableView?
        private var observers: [NSObjectProtocol] = []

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
        }

        override func layout() {
            super.layout()
            refresh()
        }

        deinit { observers.forEach(NotificationCenter.default.removeObserver) }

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
            SidebarSelectionBand.sidebarTable = table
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
