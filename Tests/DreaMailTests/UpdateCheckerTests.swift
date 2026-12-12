import XCTest

final class UpdateCheckerTests: XCTestCase {
    func testTeamRequirementStringAnchorsAppleCertificateTeam() {
        XCTAssertEqual(
            UpdateChecker.teamRequirementString(for: "ABCDE12345"),
            #"anchor apple generic and certificate leaf[subject.OU] = "ABCDE12345""#)
    }

    func testMinimumSystemVersion() {
        let os = OperatingSystemVersion(majorVersion: 27, minorVersion: 1, patchVersion: 2)
        for met in ["27", "27.0", "27.1", "27.1.2", "14.0", "26.4.1"] {
            XCTAssertTrue(UpdateChecker.runs(minimumSystemVersion: met, on: os), met)
        }
        for unmet in ["27.1.3", "27.2", "28.0", "100", "", "27.x", "27..0", "-1", "27.0.0.0"] {
            XCTAssertFalse(UpdateChecker.runs(minimumSystemVersion: unmet, on: os), unmet)
        }
    }

    func testNewerVersionsDetected() {
        XCTAssertTrue(UpdateChecker.isNewer("0.2.0", than: "0.1.0"))
        XCTAssertTrue(UpdateChecker.isNewer("0.1.1", than: "0.1.0"))
        XCTAssertTrue(UpdateChecker.isNewer("1.0", than: "0.9.9"))
        XCTAssertTrue(UpdateChecker.isNewer("0.10.0", than: "0.9.0"))   // numeric, not lexicographic
    }

    func testEqualOrOlderVersionsNotDetected() {
        XCTAssertFalse(UpdateChecker.isNewer("0.1.0", than: "0.1.0"))
        XCTAssertFalse(UpdateChecker.isNewer("0.1.0", than: "0.2.0"))
        XCTAssertFalse(UpdateChecker.isNewer("0.1", than: "0.1.0"))     // padded with zeros
    }

    func testJunkComponentsDoNotCrash() {
        XCTAssertFalse(UpdateChecker.isNewer("abc", than: "0.1.0"))
        XCTAssertTrue(UpdateChecker.isNewer("0.1.1", than: "abc"))
    }

    /// A suffixed tag is never offered: "0.6.0-beta.1" used to parse as
    /// [0, 6, 0, 1] and outrank the final 0.6.0.
    func testPreReleaseSuffixIsNeverNewer() {
        XCTAssertFalse(UpdateChecker.isNewer("0.6.0-beta.1", than: "0.6.0"))
        XCTAssertFalse(UpdateChecker.isNewer("0.6.0-beta.1", than: "0.5.0"))
        XCTAssertFalse(UpdateChecker.isNewer("0.6.0-rc1", than: "0.5.0"))
        XCTAssertFalse(UpdateChecker.isNewer("0.6.x", than: "0.5.0"))
        XCTAssertFalse(UpdateChecker.isNewer("0.-6.0", than: "0.5.0"))
        XCTAssertFalse(UpdateChecker.isNewer("", than: "0.5.0"))
        // Surrounding whitespace is not a suffix.
        XCTAssertTrue(UpdateChecker.isNewer(" 0.6.0 ", than: "0.5.0"))
    }

    func testFindAppPrefersDreaMailName() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("pm-update-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let other = root.appendingPathComponent("Other.app", isDirectory: true)
        let pm = root.appendingPathComponent("nested/DreaMail.app", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: pm, withIntermediateDirectories: true)
        // Drop a marker so the directories look real to the enumerator.
        try Data().write(to: other.appendingPathComponent("Contents"))
        try Data().write(to: pm.appendingPathComponent("Contents"))

        let found = UpdateChecker.findApp(in: root)
        XCTAssertEqual(found?.lastPathComponent, "DreaMail.app")
    }

    /// Version pinning is what stops a GitHub-account compromise from rolling
    /// the app back to an old, correctly signed, still-vulnerable release
    /// republished under a higher tag.
    func testBundleVersionReadsShortVersionString() throws {
        let app = try Self.stubApp(version: "0.4.1")
        defer { try? FileManager.default.removeItem(at: app.deletingLastPathComponent()) }
        XCTAssertEqual(UpdateChecker.bundleVersion(of: app), "0.4.1")
    }

    func testBundleVersionIsNilWithoutAnInfoPlist() throws {
        let app = try Self.stubApp(version: nil)
        defer { try? FileManager.default.removeItem(at: app.deletingLastPathComponent()) }
        XCTAssertNil(UpdateChecker.bundleVersion(of: app),
                     "a bundle with no readable version must not pass as any version")
    }

    /// A `.app` under a fresh temp directory, with an Info.plist when a
    /// version is given.
    private static func stubApp(version: String?) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("pm-version-\(UUID().uuidString)", isDirectory: true)
        let app = root.appendingPathComponent("DreaMail.app", isDirectory: true)
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        if let version {
            let plist = try PropertyListSerialization.data(
                fromPropertyList: ["CFBundleShortVersionString": version],
                format: .xml, options: 0)
            try plist.write(to: contents.appendingPathComponent("Info.plist"))
        }
        return app
    }

    func testVerifyRejectsPlainDirectory() {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pm-unsigned-\(UUID().uuidString).app", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        XCTAssertThrowsError(try UpdateChecker.verifyCodeSignature(of: dir))
    }

    func testParseChecksumGNUAndBare() {
        let gnu = """
        # comment
        e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855  DreaMail-0.2.0.zip
        deadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeef  other.zip
        """
        XCTAssertEqual(
            UpdateChecker.parseChecksum(gnu, assetName: "DreaMail-0.2.0.zip"),
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        )
        // Binary-mode asterisk form
        let star = "aabbccddeeff00112233445566778899aabbccddeeff00112233445566778899 *DreaMail-0.2.0.zip\n"
        XCTAssertEqual(
            UpdateChecker.parseChecksum(star, assetName: "DreaMail-0.2.0.zip"),
            "aabbccddeeff00112233445566778899aabbccddeeff00112233445566778899"
        )
        let bare = "ccddeeff00112233445566778899aabbccddeeff00112233445566778899aabb\n"
        XCTAssertEqual(
            UpdateChecker.parseChecksum(bare, assetName: "anything.zip"),
            "ccddeeff00112233445566778899aabbccddeeff00112233445566778899aabb"
        )
        XCTAssertNil(UpdateChecker.parseChecksum("not-a-hash  file.zip", assetName: "file.zip"))
    }

    /// `make release` publishes the DMG next to the zip and lists both in
    /// SHA256SUMS: the zip still gets its own line (UpdateChannelTests and
    /// UpdateScriptTests cover picking the zip asset next to the DMG).
    func testSHA256SUMSWithTheDMGStillGivesTheZipItsOwnHash() {
        let sums = """
        1111111111111111111111111111111111111111111111111111111111111111  DreaMail-1.0.0.zip
        2222222222222222222222222222222222222222222222222222222222222222  DreaMail-1.0.0.dmg
        """
        XCTAssertEqual(UpdateChecker.parseChecksum(sums, assetName: "DreaMail-1.0.0.zip"),
                       String(repeating: "1", count: 64))
        XCTAssertEqual(UpdateChecker.parseChecksum(sums, assetName: "DreaMail-1.0.0.dmg"),
                       String(repeating: "2", count: 64))
        let names = ["DreaMail-1.0.0.dmg", "DreaMail-1.0.0.zip", "SHA256SUMS"]
        let urls = names.map { URL(string: "https://example.com/\($0)")! }
        XCTAssertEqual(UpdateChecker.pickChecksumAsset(from: names, urls: urls,
                                                       zipName: "DreaMail-1.0.0.zip")?.lastPathComponent,
                       "SHA256SUMS")
    }

    func testPickChecksumAssetPrefersSHA256SUMS() {
        let names = ["DreaMail-1.0.0.zip", "SHA256SUMS", "notes.txt"]
        let urls = names.map { URL(string: "https://example.com/\($0)")! }
        let picked = UpdateChecker.pickChecksumAsset(from: names, urls: urls,
                                                     zipName: "DreaMail-1.0.0.zip")
        XCTAssertEqual(picked?.lastPathComponent, "SHA256SUMS")
    }

    func testEvaluateTrustRejectsAdHocSourceUpdate() throws {
        guard let app = Self.builtAppIfPresent() else {
            throw XCTSkip("No built app for trust smoke")
        }
        guard UpdateChecker.teamIdentifier(of: app) == nil else {
            throw XCTSkip("Built app has a Team ID; ad-hoc behavior not applicable")
        }
        XCTAssertThrowsError(
            try UpdateChecker.evaluateTrust(updateApp: app, runningApp: app)
        ) { error in
            XCTAssertEqual(error as? UpdateChecker.UpdateError, .notDeveloperID)
        }
    }

    private static func builtAppIfPresent() -> URL? {
        let repo = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        for rel in [
            "build/dd.noindex/Build/Products/Debug/DreaMail Debug.app",
            "build/dd.noindex/Build/Products/Release/DreaMail.app",
        ] {
            let url = repo.appendingPathComponent(rel)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return nil
    }
}
