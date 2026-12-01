import Foundation

/// The UI-test build's own identity. `make ui-test` (local and CI) builds
/// the Debug app with this bundle id (`UI_TEST_BUNDLE_ID` in the Makefile,
/// routed through `DREAMAIL_DEBUG_BUNDLE_ID` in project.yml), so the app
/// under test has its own sandbox container: its own defaults, window state,
/// database and caches. The Debug app a developer uses daily
/// (`io.github.bateman.DreaMail.debug`) is never the one under test.
///
/// Any other build launched with `DREAMAIL_UI_TEST=1` (Xcode's Cmd+U or a
/// plain `xcodebuild test`, which build the Debug id) quits at launch, before
/// it reads or writes anything; the UI-test resets of defaults and database
/// check the id again on their own.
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

    /// A UI test driving any build but the UI-test one.
    static func isForeignUITestLaunch(environment: [String: String],
                                      bundleIdentifier: String?) -> Bool {
        environment["DREAMAIL_UI_TEST"] == "1" && !isUITestBundle(bundleIdentifier)
    }

    static let foreignLaunchMessage =
        "DreaMail: UI tests run only through `make ui-test` (bundle id \(bundleID)); "
        + "this build's settings and data are not touched. Quitting."

    /// At the very start of launch, before anything reads a setting.
    static func quitIfForeignUITestLaunch(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        bundleIdentifier: String? = Bundle.main.bundleIdentifier) {
        guard isForeignUITestLaunch(environment: environment,
                                    bundleIdentifier: bundleIdentifier) else { return }
        NSLog("%@", foreignLaunchMessage)
        FileHandle.standardError.write(Data((foreignLaunchMessage + "\n").utf8))
        exit(1)
    }

    /// Debug and UI-test builds: never offered or claimed as the default
    /// mail app (stale LaunchServices paths, and a prompt would block tests).
    static func isDevelopmentBundle(_ bundleIdentifier: String?) -> Bool {
        bundleIdentifier?.hasSuffix(".debug") == true || isUITestBundle(bundleIdentifier)
    }
}
