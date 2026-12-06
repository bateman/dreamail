import XCTest

/// The build identity in About's "Version 0.7.0 (…)": commit count, short
/// hash and commit date, each left out when the build does not know it.
final class BuildIdentityTests: XCTestCase {

    private let date = Date(timeIntervalSince1970: 1_796_558_400)  // 6 Dec 2026, 12:00 UTC
    private var day: String { date.formatted(date: .abbreviated, time: .omitted) }

    func testFullIdentity() {
        XCTAssertEqual(BuildIdentity.text(build: "1234", commit: "abc1234", commitDate: "1796558400"),
                       "build 1234 · abc1234, \(day)")
    }

    /// A shallow clone passes count 0: hash and date only.
    func testUnknownCountIsLeftOut() {
        XCTAssertEqual(BuildIdentity.text(build: "0", commit: "abc1234", commitDate: "1796558400"),
                       "abc1234, \(day)")
    }

    /// Built from Xcode or without git: no commit info at all.
    func testWithoutCommitInfo() {
        XCTAssertEqual(BuildIdentity.text(build: "0", commit: "", commitDate: ""), "")
        XCTAssertEqual(BuildIdentity.text(build: nil, commit: nil, commitDate: nil), "")
        XCTAssertEqual(BuildIdentity.text(build: "1234", commit: "", commitDate: ""), "build 1234")
    }

    /// Info.plist forwards the build settings; the tracked defaults are "unknown".
    func testInfoPlistForwardsTheBuildIdentity() throws {
        let plistData = try Data(contentsOf: ForkIdentityTests.repoRoot
            .appendingPathComponent("Sources/DreaMail/Info.plist"))
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(
            from: plistData, format: nil) as? [String: Any])
        XCTAssertEqual(plist["DreaMailCommit"] as? String, "$(DREAMAIL_COMMIT)")
        XCTAssertEqual(plist["DreaMailCommitDate"] as? String, "$(DREAMAIL_COMMIT_DATE)")
        let xcconfig = try ForkIdentityTests.repoFile("Config/Signing.xcconfig")
        XCTAssertTrue(xcconfig.contains("\nDREAMAIL_BUILD_NUMBER = 0\n"))
        XCTAssertTrue(try ForkIdentityTests.repoFile("project.yml")
            .contains("CURRENT_PROJECT_VERSION: $(DREAMAIL_BUILD_NUMBER)"))
    }
}
