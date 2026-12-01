import Foundation

/// UI tests only (`DREAMAIL_UI_TEST=1`): every launch starts from the app's
/// own defaults. The Debug app's settings outlive a launch and `make
/// ui-test` clears them once per shard, so a setting one test changed (a
/// hidden reading pane, a collapsed sidebar, a density) reached every test
/// after it in the shard: with the pane left hidden a conversation opened
/// full window, without the sidebar (CI run 46315530164).
/// The window frame (`NSWindow Frame …`) and the split-view widths
/// (`NSSplitView Subview Frames …`) go too: a test that narrowed the window
/// or moved a divider left that layout to every class after it in the shard.
/// The rest of AppKit's state (`NS…` and `Apple…` keys) stays as before.
/// WindowFrameRestoreUITests relaunches to read the saved frame, so its
/// second launch keeps everything (`DREAMAIL_UI_TEST_KEEP_DEFAULTS`).
/// A launch argument still sets a value for its launch.
/// A relaunch that checks a stored setting survived (UnifiedInboxUITests)
/// sets `DREAMAIL_UI_TEST_KEEP_DEFAULTS=1` on that launch: nothing is cleared.
/// Only in the UI-test build (`UITestIdentity`): the same variable on the
/// Debug or Release app clears nothing.
enum UITestLaunchDefaults {
    /// The keys a UI test launch clears: the app's own, and AppKit's window
    /// frames and split-view widths; not the rest of AppKit's.
    static func keysToReset(_ keys: some Sequence<String>) -> [String] {
        keys.filter {
            $0.hasPrefix("NSWindow Frame ") || $0.hasPrefix("NSSplitView Subview Frames")
                || (!$0.hasPrefix("NS") && !$0.hasPrefix("Apple"))
        }.sorted()
    }

    /// Before anything reads a setting (the store's initializer).
    static func resetIfUITest(environment: [String: String] = ProcessInfo.processInfo.environment,
                              defaults: UserDefaults = .standard,
                              domain: String? = Bundle.main.bundleIdentifier,
                              bundleIdentifier: String? = Bundle.main.bundleIdentifier) {
        guard UITestIdentity.allowsStateReset(environment: environment,
                                              bundleIdentifier: bundleIdentifier),
              environment["DREAMAIL_UI_TEST_KEEP_DEFAULTS"] != "1", let domain,
              var values = defaults.persistentDomain(forName: domain) else { return }
        let keys = keysToReset(values.keys)
        guard !keys.isEmpty else { return }
        for key in keys { values.removeValue(forKey: key) }
        defaults.setPersistentDomain(values, forName: domain)
    }
}
