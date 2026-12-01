import XCTest

final class UITestLaunchDefaultsTests: XCTestCase {
    private let domain = "io.github.bateman.DreaMail.UITestLaunchDefaultsTests"
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: domain)
        defaults.setPersistentDomain([
            "readingPaneHidden": true,
            "sidebarHidden": false,
            "sidebarDensity": "compact",
            "NSWindow Frame main-AppWindow-1": "0 0 1024 640",
            "AppleLanguages": ["en"],
        ], forName: domain)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: domain)
        super.tearDown()
    }

    func testAUITestLaunchClearsTheAppsSettingsAndKeepsAppKitState() {
        UITestLaunchDefaults.resetIfUITest(environment: ["DREAMAIL_UI_TEST": "1"],
                                           defaults: defaults, domain: domain,
                                           bundleIdentifier: UITestIdentity.bundleID)
        let kept = defaults.persistentDomain(forName: domain) ?? [:]
        XCTAssertEqual(Set(kept.keys), ["NSWindow Frame main-AppWindow-1", "AppleLanguages"])
    }

    func testAnyOtherLaunchKeepsEverything() {
        for environment in [[:], ["DREAMAIL_UI_TEST": "0"], ["DREAMAIL_DEMO": "1"],
                            ["DREAMAIL_UI_TEST": "1", "DREAMAIL_UI_TEST_KEEP_DEFAULTS": "1"]] {
            UITestLaunchDefaults.resetIfUITest(environment: environment, defaults: defaults,
                                               domain: domain, bundleIdentifier: UITestIdentity.bundleID)
            XCTAssertEqual(defaults.persistentDomain(forName: domain)?.count, 5, "\(environment)")
        }
    }

    /// The incident: UI tests run against the daily Debug app wiped its
    /// settings (OAuth client id included). Any build but the UI-test one
    /// keeps everything, whatever the environment says.
    func testAUITestLaunchOfAnotherBuildKeepsEverything() {
        for bundleIdentifier in ["io.github.bateman.DreaMail.debug", "io.github.bateman.DreaMail", nil] {
            UITestLaunchDefaults.resetIfUITest(environment: ["DREAMAIL_UI_TEST": "1"],
                                               defaults: defaults, domain: domain,
                                               bundleIdentifier: bundleIdentifier)
            XCTAssertEqual(defaults.persistentDomain(forName: domain)?.count, 5,
                           String(describing: bundleIdentifier))
        }
    }

    func testOnlyTheUITestBuildAllowsAStateReset() {
        let uiTest = ["DREAMAIL_UI_TEST": "1"]
        XCTAssertTrue(UITestIdentity.allowsStateReset(environment: uiTest,
                                                      bundleIdentifier: "io.github.bateman.DreaMail.uitest"))
        XCTAssertFalse(UITestIdentity.allowsStateReset(environment: [:],
                                                       bundleIdentifier: UITestIdentity.bundleID))
        XCTAssertFalse(UITestIdentity.allowsStateReset(environment: ["DREAMAIL_UI_TEST": "0"],
                                                       bundleIdentifier: UITestIdentity.bundleID))
        for other in ["io.github.bateman.DreaMail.debug", "io.github.bateman.DreaMail",
                      "io.github.bateman.DreaMail.uitest.x", "", nil] {
            XCTAssertFalse(UITestIdentity.allowsStateReset(environment: uiTest, bundleIdentifier: other),
                           String(describing: other))
        }
    }

    /// Cmd+U or a plain xcodebuild builds the Debug id: that launch quits.
    func testAUITestLaunchOfAnotherBuildIsForeign() {
        let uiTest = ["DREAMAIL_UI_TEST": "1"]
        for other in ["io.github.bateman.DreaMail.debug", "io.github.bateman.DreaMail", nil] {
            XCTAssertTrue(UITestIdentity.isForeignUITestLaunch(environment: uiTest, bundleIdentifier: other),
                          String(describing: other))
        }
        XCTAssertFalse(UITestIdentity.isForeignUITestLaunch(environment: uiTest,
                                                            bundleIdentifier: UITestIdentity.bundleID))
        for environment in [[:], ["DREAMAIL_DEMO": "1"], ["DREAMAIL_UI_TEST": "0"]] {
            XCTAssertFalse(UITestIdentity.isForeignUITestLaunch(
                environment: environment, bundleIdentifier: "io.github.bateman.DreaMail.debug"))
        }
        // The guard returns, so the test process goes on.
        UITestIdentity.quitIfForeignUITestLaunch(environment: [:], bundleIdentifier: nil)
    }

    func testDevelopmentBundles() {
        XCTAssertTrue(UITestIdentity.isDevelopmentBundle("io.github.bateman.DreaMail.debug"))
        XCTAssertTrue(UITestIdentity.isDevelopmentBundle(UITestIdentity.bundleID))
        XCTAssertFalse(UITestIdentity.isDevelopmentBundle("io.github.bateman.DreaMail"))
        XCTAssertFalse(UITestIdentity.isDevelopmentBundle(nil))
    }

    /// The Makefile builds the app under test with the id the app checks.
    func testMakefileBuildsTheUITestAppWithTheCheckedBundleIdentifier() throws {
        let makefile = try ForkIdentityTests.repoFile("Makefile")
        XCTAssertTrue(makefile.contains("\nUI_TEST_BUNDLE_ID = \(UITestIdentity.bundleID)\n"))
        XCTAssertTrue(makefile.contains("DREAMAIL_DEBUG_BUNDLE_ID=$(UI_TEST_BUNDLE_ID)"))
        // `make ui-test` clears only its own defaults domain.
        let deletes = makefile.split(separator: "\n").filter { $0.contains("defaults delete") }
        XCTAssertEqual(deletes.map { $0.trimmingCharacters(in: .whitespaces) },
                       ["-defaults delete $(UI_TEST_BUNDLE_ID) 2>/dev/null || true"])
    }

    func testKeysToReset() {
        XCTAssertEqual(UITestLaunchDefaults.keysToReset(
            ["sidebarHidden", "NSSplitView Subview Frames x", "AppleInterfaceStyle", "readingPaneHidden"]),
            ["readingPaneHidden", "sidebarHidden"])
        XCTAssertEqual(UITestLaunchDefaults.keysToReset(
            ["sidebarHidden", "NSSplitView Subview Frames x", "NSWindow Frame main", "AppleInterfaceStyle"],
            splits: true),
            ["NSSplitView Subview Frames x", "sidebarHidden"])
    }
}
