import XCTest

/// Smoke the update zip → extract → signature path against a real codesigned
/// app bundle when DerivedData has one (skipped cleanly otherwise).
final class UpdateVerifySmokeTests: XCTestCase {

    func testVerifyBuiltAppIfPresent() throws {
        guard let app = Self.builtAppURL() else {
            throw XCTSkip("No built DreaMail app in DerivedData; run `make build` first")
        }
        // The Debug app is ad-hoc signed; SecStaticCodeCheckValidity should
        // still accept a structurally valid signature.
        XCTAssertNoThrow(try UpdateChecker.verifyCodeSignature(of: app))
    }

    func testZipRoundTripFindsAndVerifiesApp() throws {
        guard let app = Self.builtAppURL() else {
            throw XCTSkip("No built DreaMail app in DerivedData; run `make build` first")
        }

        let fm = FileManager.default
        let work = fm.temporaryDirectory
            .appendingPathComponent("pm-zip-smoke-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: work) }
        try fm.createDirectory(at: work, withIntermediateDirectories: true)

        let zip = work.appendingPathComponent("release.zip")
        let extract = work.appendingPathComponent("extract", isDirectory: true)
        try fm.createDirectory(at: extract, withIntermediateDirectories: true)

        // Pack the .app the same way `make release` does (ditto zip).
        let pack = Process()
        pack.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        pack.arguments = ["-c", "-k", "--keepParent", app.path, zip.path]
        try pack.run()
        pack.waitUntilExit()
        XCTAssertEqual(pack.terminationStatus, 0, "ditto zip failed")

        try UpdateChecker.unzip(zip, into: extract)
        let found = UpdateChecker.findApp(in: extract)
        XCTAssertNotNil(found, "unzipped archive should contain an .app")
        // Debug app is "DreaMail Debug.app"; findApp falls back to any .app.
        XCTAssertEqual(found?.pathExtension, "app")
        try UpdateChecker.verifyCodeSignature(of: found!)
    }

    /// A SHA256SUMS next to `zip` that lists it under `assetName`: the
    /// updater refuses a release without one.
    static func checksumFile(for zip: URL, assetName: String) throws -> URL {
        let sums = zip.deletingLastPathComponent()
            .appendingPathComponent("SHA256SUMS-\(UUID().uuidString)")
        try "\(UpdateChecker.sha256Hex(ofFile: zip))  \(assetName)\n"
            .write(to: sums, atomically: true, encoding: .utf8)
        return sums
    }

    /// Prefer Debug, then Release products under the project's DerivedData:
    /// `make build` (and CI, which builds before it tests) refreshes Debug,
    /// while the Release product is whatever `make install` last left there
    /// and can be weeks old. Resolve from this source file so cwd (often not
    /// the repo root under xcodebuild) doesn't matter.
    static func builtAppURL() -> URL? {
        // …/Tests/DreaMailTests/ThisFile.swift → repo root
        let repo = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let candidates = [
            "build/dd.noindex/Build/Products/Debug/DreaMail Debug.app",
            "build/dd.noindex/Build/Products/Release/DreaMail.app",
            "build/Build/Products/Debug/DreaMail Debug.app",
            "build/Build/Products/Release/DreaMail.app",
        ]
        for rel in candidates {
            let url = repo.appendingPathComponent(rel)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return nil
    }
}
