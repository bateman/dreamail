import Foundation

/// UI tests only (`DREAMAIL_UI_TEST=1`): every launch starts from the app's
/// own defaults. The Debug app's settings outlive a launch and `make
/// ui-test` clears them once per shard, so a setting one test changed (a
/// hidden reading pane, a collapsed sidebar, a density) reached every test
/// after it in the shard: with the pane left hidden a conversation opened
/// full window, without the sidebar (CI run 46315530164).
/// AppKit's own state (`NS…` and `Apple…` keys: window frames, split views,
/// toolbars) stays as before: WindowFrameRestoreUITests relaunches to read
/// the saved frame. A launch argument still sets a value for its launch.
/// A relaunch that checks a stored setting survived (UnifiedInboxUITests)
/// sets `DREAMAIL_UI_TEST_KEEP_DEFAULTS=1` on that launch: nothing is cleared.
/// Only in the UI-test build (`UITestIdentity`): the same variable on the
/// Debug or Release app clears nothing.
enum UITestLaunchDefaults {
    /// The keys a UI test launch clears: the app's own, not AppKit's. With
    /// `splits` (a launch with `DREAMAIL_UI_TEST_RESET_SPLITS=1`), also the
    /// saved split-view widths, which macOS 27 keeps from one launch to the
    /// next: a test that moved a divider no longer sets the next one's layout.
    static func keysToReset(_ keys: some Sequence<String>, splits: Bool = false) -> [String] {
        keys.filter {
            (!$0.hasPrefix("NS") && !$0.hasPrefix("Apple")) || (splits && $0.hasPrefix("NSSplitView"))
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
        let keys = keysToReset(values.keys,
                               splits: environment["DREAMAIL_UI_TEST_RESET_SPLITS"] == "1")
        guard !keys.isEmpty else { return }
        for key in keys { values.removeValue(forKey: key) }
        defaults.setPersistentDomain(values, forName: domain)
    }
}
