import AppKit
import SwiftUI

/// Applies `SettingsWindowLevel` to the window it is placed in, now and at
/// every activation change. Placed in the Settings view only.
struct SettingsWindowKeeper: NSViewRepresentable {
    func makeNSView(context: Context) -> KeeperView { KeeperView() }
    func updateNSView(_ nsView: KeeperView, context: Context) {}

    final class KeeperView: NSView {
        /// Dropped when the view leaves its window (Settings closed).
        private var observers: [NSObjectProtocol] = []

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard window != nil else { return }
            apply()
            for name in [NSApplication.didBecomeActiveNotification,
                         NSApplication.didResignActiveNotification] {
                observers.append(NotificationCenter.default.addObserver(
                    forName: name, object: nil, queue: .main) { [weak self] _ in
                        MainActor.assumeIsolated { self?.apply() }
                    })
            }
        }

        private func apply() {
            window?.level = SettingsWindowLevel.level(appActive: NSApp.isActive)
        }
    }
}
