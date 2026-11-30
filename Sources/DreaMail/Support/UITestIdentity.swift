import Foundation

/// The UI-test build's own identity. `make ui-test` (local and CI) builds
/// the Debug app with this bundle id (`UI_TEST_BUNDLE_ID` in the Makefile,
/// routed through `DREAMAIL_DEBUG_BUNDLE_ID` in project.yml), so the app
/// under test has its own sandbox container: its own defaults, window state,
/// database and caches. The Debug app a developer uses daily
/// (`io.github.bateman.DreaMail.debug`) is never the one under test.
///
/// Defence in depth: whatever a UI-test launch clears (defaults, the UI-test
/// database) is cleared only when the running app carries this id, so
/// `DREAMAIL_UI_TEST=1` on any other build changes nothing.
enum UITestIdentity {
    static let bundleID = "io.github.bateman.DreaMail.uitest"

    static func isUITestBundle(_ bundleIdentifier: String?) -> Bool {
        bundleIdentifier == bundleID
    }

    /// A UI-test launch may wipe state only in the UI-test build.
    static func allowsStateReset(environment: [String: String],
                                 bundleIdentifier: String?) -> Bool {
        environment["DREAMAIL_UI_TEST"] == "1" && isUITestBundle(bundleIdentifier)
    }

    /// Debug and UI-test builds: never offered or claimed as the default
    /// mail app (stale LaunchServices paths, and a prompt would block tests).
    static func isDevelopmentBundle(_ bundleIdentifier: String?) -> Bool {
        bundleIdentifier?.hasSuffix(".debug") == true || isUITestBundle(bundleIdentifier)
    }
}
