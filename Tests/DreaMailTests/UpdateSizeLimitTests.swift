import XCTest

/// F-08: the updater caps what it downloads and what it unpacks, and it
/// refuses a release that publishes no checksum.
final class UpdateSizeLimitTests: XCTestCase {

    private lazy var scratch: URL = {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("UpdateSizeLimitTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        self.addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }()

    private func stream(_ count: Int) -> AsyncStream<UInt8> {
        AsyncStream { continuation in
            for i in 0..<count { continuation.yield(UInt8(i % 256)) }
            continuation.finish()
        }
    }

    // MARK: - Download cap

    func testDownloadWithinTheCapIsSavedWhole() async throws {
        let file = scratch.appendingPathComponent("ok.zip")
        try await UpdateChecker.save(stream(70_000), to: file, limit: 70_000)
        XCTAssertEqual(try Data(contentsOf: file).count, 70_000)
    }

    /// Counted on the bytes received, so it holds with no Content-Length.
    func testDownloadPastTheCapIsRefused() async throws {
        let file = scratch.appendingPathComponent("big.zip")
        do {
            try await UpdateChecker.save(stream(70_001), to: file, limit: 70_000)
            XCTFail("a download past the cap must be refused")
        } catch {
            XCTAssertEqual(error as? UpdateChecker.UpdateError, .downloadTooLarge)
        }
    }

    // MARK: - Archive check before extraction

    func testZipTotalsParse() {
        let line = "117 files, 4955350 bytes uncompressed, 1982549 bytes compressed:  60.0%\n"
        XCTAssertEqual(UpdateChecker.parseZipTotals(line)?.entries, 117)
        XCTAssertEqual(UpdateChecker.parseZipTotals(line)?.bytes, 4_955_350)
        XCTAssertEqual(UpdateChecker.parseZipTotals("1 file, 9 bytes uncompressed, 9 bytes compressed:  0.0%")?.entries, 1)
        XCTAssertNil(UpdateChecker.parseZipTotals("Empty zipfile."))
        XCTAssertNil(UpdateChecker.parseZipTotals(""))
    }

    func testArchiveOverTheEntryOrSizeLimitIsRefusedBeforeExtraction() throws {
        let dir = scratch.appendingPathComponent("Payload", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for i in 0..<3 {
            try Data(repeating: 7, count: 1_000).write(to: dir.appendingPathComponent("f\(i)"))
        }
        let zip = scratch.appendingPathComponent("payload.zip")
        let pack = Process()
        pack.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        pack.arguments = ["-c", "-k", "--keepParent", dir.path, zip.path]
        try pack.run()
        pack.waitUntilExit()
        XCTAssertEqual(pack.terminationStatus, 0)

        XCTAssertNoThrow(try UpdateChecker.checkArchiveSize(zip))
        XCTAssertThrowsError(try UpdateChecker.checkArchiveSize(zip, maxEntries: 2)) {
            XCTAssertEqual($0 as? UpdateChecker.UpdateError, .archiveTooLarge)
        }
        XCTAssertThrowsError(try UpdateChecker.checkArchiveSize(zip, maxBytes: 2_999)) {
            XCTAssertEqual($0 as? UpdateChecker.UpdateError, .archiveTooLarge)
        }

        let notAZip = scratch.appendingPathComponent("junk.zip")
        try Data("not a zip".utf8).write(to: notAZip)
        XCTAssertThrowsError(try UpdateChecker.checkArchiveSize(notAZip))
    }

    /// The zip's directory can lie: this one declares 1,000 bytes per entry
    /// and unpacks 3 MB. The pre-check believes it; extraction must not.
    func testArchiveThatLiesAboutItsSizeIsStoppedDuringExtraction() throws {
        let dir = scratch.appendingPathComponent("Bomb", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(count: 3_000_000).write(to: dir.appendingPathComponent("zeros"))
        let honest = scratch.appendingPathComponent("honest.zip")
        let pack = Process()
        pack.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        pack.arguments = ["-c", "-k", "--keepParent", dir.path, honest.path]
        try pack.run()
        pack.waitUntilExit()
        XCTAssertEqual(pack.terminationStatus, 0)

        // Central directory header: signature PK\1\2, uncompressed size at +24.
        var bytes = [UInt8](try Data(contentsOf: honest))
        var patched = 0
        for i in 0..<(bytes.count - 28)
        where bytes[i] == 0x50 && bytes[i + 1] == 0x4B && bytes[i + 2] == 1 && bytes[i + 3] == 2 {
            bytes.replaceSubrange((i + 24)..<(i + 28), with: [0xE8, 0x03, 0, 0])
            patched += 1
        }
        XCTAssertGreaterThan(patched, 0)
        let lying = scratch.appendingPathComponent("lying.zip")
        try Data(bytes).write(to: lying)

        XCTAssertNoThrow(try UpdateChecker.checkArchiveSize(lying, maxBytes: 1_000_000),
                         "the directory declares a few KB")
        let out = scratch.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        XCTAssertThrowsError(try UpdateChecker.unzip(lying, into: out, maxBytes: 1_000_000)) {
            XCTAssertEqual($0 as? UpdateChecker.UpdateError, .archiveTooLarge)
        }

        let fine = scratch.appendingPathComponent("fine", isDirectory: true)
        try FileManager.default.createDirectory(at: fine, withIntermediateDirectories: true)
        XCTAssertNoThrow(try UpdateChecker.unzip(lying, into: fine, maxBytes: 4_000_000))
        let many = scratch.appendingPathComponent("many", isDirectory: true)
        try FileManager.default.createDirectory(at: many, withIntermediateDirectories: true)
        XCTAssertThrowsError(try UpdateChecker.unzip(lying, into: many, maxEntries: 1)) {
            XCTAssertEqual($0 as? UpdateChecker.UpdateError, .archiveTooLarge)
        }
    }

    // MARK: - Checksum required

    func testReleaseWithoutAChecksumIsRefused() async throws {
        let zip = scratch.appendingPathComponent("download.tmp")
        try Data("zip".utf8).write(to: zip)
        let work = scratch.appendingPathComponent("work", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        do {
            _ = try await UpdateChecker.stageAndVerify(
                downloadedZip: zip, assetName: "DreaMail-1.0.0.zip", checksumURL: nil,
                expectedVersion: "1.0.0", runningAppURL: Bundle.main.bundleURL, workRoot: work)
            XCTFail("a release with no SHA256SUMS must not verify")
        } catch {
            XCTAssertEqual(error as? UpdateChecker.UpdateError, .checksumMissing)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: work.path), [])
    }
}
