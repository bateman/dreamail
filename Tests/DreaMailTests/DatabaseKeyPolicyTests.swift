import XCTest

final class DatabaseKeyPolicyTests: XCTestCase {
    func testDemoBuildAvoidsKeychainBackedDatabaseKey() {
        XCTAssertTrue(AppDatabase.usesFixtureDatabaseKey(
            environment: ["DREAMAIL_DEMO": "1"]
        ))
    }

    func testUITestAvoidsKeychainBackedDatabaseKey() {
        XCTAssertTrue(AppDatabase.usesFixtureDatabaseKey(
            environment: ["DREAMAIL_UI_TEST": "1"]
        ))
    }

    /// A fictional mailbox names none of the real accounts or keys: the
    /// launch sweep of removed accounts' residue never runs over it.
    func testFixtureMailboxSkipsTheLaunchResidueSweep() {
        for environment in [["DREAMAIL_DEMO": "1"], ["DREAMAIL_UI_TEST": "1"],
                            ["DREAMAIL_DEMO": "1", "DREAMAIL_UI_TEST": "1"]] {
            XCTAssertTrue(AppDatabase.isFixtureMailbox(environment: environment), "\(environment)")
            XCTAssertFalse(AccountLifecycle.sweepsLaunchResidue(environment: environment), "\(environment)")
        }
        for environment in [[:], ["DREAMAIL_DEMO": "0", "DREAMAIL_UI_TEST": "0"]] {
            XCTAssertFalse(AppDatabase.isFixtureMailbox(environment: environment), "\(environment)")
            XCTAssertTrue(AccountLifecycle.sweepsLaunchResidue(environment: environment), "\(environment)")
        }
    }

    func testRealInboxRequiresKeychainBackedDatabaseKey() {
        XCTAssertFalse(AppDatabase.usesFixtureDatabaseKey(environment: [:]))
        XCTAssertFalse(AppDatabase.usesFixtureDatabaseKey(
            environment: ["DREAMAIL_DEMO": "0", "DREAMAIL_UI_TEST": "0"]
        ))
    }
}
