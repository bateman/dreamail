import AppKit
import SwiftUI

/// Brings the thread list back to its first row when `token` changes (a
/// click on the current folder, as Gmail web). Scrolls the list's own
/// NSScrollView: `ScrollViewProxy.scrollTo` on a long list lands short, at
/// the estimated height of rows not laid out yet (CI: 65% down). The view
/// draws nothing and takes no clicks; it finds the table whose scroll view's
/// centre lies inside it, as `SidebarSelectionBand` does.
struct ListScrollToTop: NSViewRepresentable {
    let token: Int

    func makeNSView(context: Context) -> ScrollerView {
        let view = ScrollerView()
        view.token = token
        return view
    }

    func updateNSView(_ view: ScrollerView, context: Context) {
        guard view.token != token else { return }
        view.token = token
        // After this update's layout, so the reloaded rows are in.
        DispatchQueue.main.async { [weak view] in view?.scrollToTop() }
    }

    final class ScrollerView: NSView {
        var token = 0

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func scrollToTop() {
            guard let root = window?.contentView else { return }
            let mine = convert(bounds, to: nil)
            var found: NSScrollView?
            func walk(_ view: NSView) {
                guard found == nil else { return }
                if let table = view as? NSTableView, let scroll = table.enclosingScrollView {
                    let frame = scroll.convert(scroll.bounds, to: nil)
                    if mine.contains(CGPoint(x: frame.midX, y: frame.midY)) { found = scroll }
                    return
                }
                view.subviews.forEach(walk)
            }
            walk(root)
            guard let scroll = found else { return }
            let clip = scroll.contentView
            // The topmost origin the clip view allows, content insets included.
            let top = clip.constrainBoundsRect(NSRect(
                origin: NSPoint(x: clip.bounds.origin.x, y: -1_000_000),
                size: clip.bounds.size)).origin
            UITestBreadcrumbs.record("list scroll to top from y \(clip.bounds.origin.y) to \(top.y)")
            clip.scroll(to: top)
            scroll.reflectScrolledClipView(clip)
            traceMoves(of: clip)
        }

        /// UI tests only: who moves the list in the next seconds (CI saw it
        /// land at 64% after the scroll to the top).
        private var moveObserver: NSObjectProtocol?
        private func traceMoves(of clip: NSClipView) {
            guard ProcessInfo.processInfo.environment["DREAMAIL_UI_TEST"] == "1" else { return }
            if let moveObserver { NotificationCenter.default.removeObserver(moveObserver) }
            clip.postsBoundsChangedNotifications = true
            moveObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification, object: clip, queue: .main
            ) { [weak clip] _ in
                MainActor.assumeIsolated {
                    guard let clip else { return }
                    UITestBreadcrumbs.record("list moved to y \(clip.bounds.origin.y)")
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self, let observer = self.moveObserver else { return }
                NotificationCenter.default.removeObserver(observer)
                self.moveObserver = nil
            }
        }
    }
}
