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
            "NSSplitView Subview Frames main-AppWindow-1": ["0 0 220 640"],
            "AppleLanguages": ["en"],
        ], forName: domain)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: domain)
        super.tearDown()
    }

    func testAUITestLaunchClearsTheAppsSettingsAndSplitWidthsAndKeepsOtherAppKitState() {
        UITestLaunchDefaults.resetIfUITest(environment: ["DREAMAIL_UI_TEST": "1"],
                                           defaults: defaults, domain: domain)
        let kept = defaults.persistentDomain(forName: domain) ?? [:]
        XCTAssertEqual(Set(kept.keys), ["NSWindow Frame main-AppWindow-1", "AppleLanguages"])
    }

    func testAnyOtherLaunchKeepsEverything() {
        for environment in [[:], ["DREAMAIL_UI_TEST": "0"], ["DREAMAIL_DEMO": "1"],
                            ["DREAMAIL_UI_TEST": "1", "DREAMAIL_UI_TEST_KEEP_DEFAULTS": "1"]] {
            UITestLaunchDefaults.resetIfUITest(environment: environment, defaults: defaults, domain: domain)
            XCTAssertEqual(defaults.persistentDomain(forName: domain)?.count, 6, "\(environment)")
        }
    }

    func testKeysToReset() {
        XCTAssertEqual(UITestLaunchDefaults.keysToReset(
            ["sidebarHidden", "NSSplitView Subview Frames x", "AppleInterfaceStyle",
             "NSWindow Frame x", "readingPaneHidden"]),
            ["NSSplitView Subview Frames x", "readingPaneHidden", "sidebarHidden"])
    }
}
