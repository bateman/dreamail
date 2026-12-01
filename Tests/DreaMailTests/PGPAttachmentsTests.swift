import XCTest
import GRDB

/// Attachments inside a decrypted OpenPGP message (plan item 11): listed
/// from the decrypted MIME, names made safe, saved only when the user picks
/// a file, only that file, and nothing of them kept, cached or indexed.
@MainActor
final class PGPAttachmentsTests: XCTestCase {

    private static let report = Data("%PDF-1.4 the plan\n".utf8)
    private static let photo = Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0xFF, 0x10, 0x0D, 0x0A])

    /// A decrypted message: a text/HTML body, a PDF (base64), an inline
    /// image with a name, and a quoted-printable text attachment.
    private static var decrypted: Data {
        PGPCorpus.crlf("""
            Content-Type: multipart/mixed; boundary="outer"

            --outer
            Content-Type: multipart/alternative; boundary="alt"

            --alt
            Content-Type: text/plain; charset=utf-8

            The plan is attached.
            --alt
            Content-Type: text/html; charset=utf-8

            <p>The plan is attached.</p>
            --alt--
            --outer
            Content-Type: application/pdf; name="plan.pdf"
            Content-Disposition: attachment; filename="plan.pdf"
            Content-Transfer-Encoding: base64

            \(report.base64EncodedString())
            --outer
            Content-Type: image/png; name="photo.png"
            Content-Disposition: inline; filename="photo.png"
            Content-Transfer-Encoding: base64

            \(photo.base64EncodedString())
            --outer
            Content-Type: text/plain; charset=utf-8
            Content-Disposition: attachment; filename="notes.txt"
            Content-Transfer-Encoding: quoted-printable

            caf=C3=A9
            --outer--
            """)
    }

    // MARK: - Listing

    func testListsTheAttachmentsOfADecryptedMultipart() throws {
        let listing = PGPAttachments.list(inEntity: Self.decrypted)
        XCTAssertEqual(listing.notShown, 0)
        let listed = listing.shown
        XCTAssertEqual(listed.map(\.filename), ["plan.pdf", "photo.png", "notes.txt"])
        XCTAssertEqual(listed.map(\.mimeType), ["application/pdf", "image/png", "text/plain"])
        XCTAssertEqual(listed.map(\.size), [Self.report.count, Self.photo.count, 5])
        XCTAssertEqual(listed.map(\.index), [0, 1, 2])
        XCTAssertEqual(PGPAttachments.data(of: listed[0], inEntity: Self.decrypted), Self.report)
        XCTAssertEqual(PGPAttachments.data(of: listed[1], inEntity: Self.decrypted), Self.photo)
        XCTAssertEqual(PGPAttachments.data(of: listed[2], inEntity: Self.decrypted), Data("café".utf8))
        // The body is still the text part.
        XCTAssertEqual(PGPDisplay.readableText(ofEntity: Self.decrypted), "The plan is attached.")
    }

    func testABodyAloneListsNothing() {
        XCTAssertEqual(PGPAttachments.list(inEntity: PGPCorpus.crlf("Content-Type: text/plain\n\nhi")), .empty)
        let named = PGPCorpus.crlf("""
            Content-Type: text/plain; name="body.txt"
            Content-Disposition: inline

            hi
            """)
        XCTAssertEqual(PGPAttachments.list(inEntity: named), .empty, "the part shown as the body")
    }

    private func entity(_ parts: [String]) -> Data {
        PGPCorpus.crlf("Content-Type: multipart/mixed; boundary=\"b\"\n\n"
                       + parts.map { "--b\n\($0)\n" }.joined() + "--b--\n")
    }

    private func names(_ parts: [String]) -> [String] {
        PGPAttachments.list(inEntity: entity(parts)).shown.map(\.filename)
    }

    /// Every part but the body, a nameless text alternative, a signature
    /// and broken base64 is listed: nothing the sender attached is hidden.
    func testNoAttachmentIsHidden() {
        let body = "Content-Type: text/plain\n\nthe body"
        XCTAssertEqual(names([body, "Content-Type: text/plain; name=\"notes.txt\"\nContent-Disposition: inline\n\nnotes"]),
                       ["notes.txt"], "a named text part that is not the body")
        XCTAssertEqual(names([body, "Content-Type: text/plain\nContent-Disposition: inline\n\nmore text"]), [],
                       "a nameless inline text part")
        XCTAssertEqual(names([body, "Content-Type: text/html\n\n<p>alt</p>"]), [], "the HTML alternative")
        XCTAssertEqual(names([body, "Content-Type: application/pdf\nContent-Transfer-Encoding: base64\n\nJVBERg=="]),
                       [PGPAttachments.fallbackFilename], "no name, no disposition")
        XCTAssertEqual(names([body, "Content-Type: message/rfc822\n\nSubject: inner\n\nhi"]),
                       [PGPAttachments.fallbackFilename], "a forwarded message")
        XCTAssertEqual(names([body, "Content-Type: application/pgp-signature; name=\"signature.asc\"\n\nsig"]), [],
                       "a signature inside the encryption")
        XCTAssertEqual(names([body, "Content-Type: application/pdf; name=\"bad.pdf\"\nContent-Transfer-Encoding: base64\n\n!!!!"]),
                       [], "broken base64 that decodes to nothing")
        XCTAssertEqual(names([body, "Content-Type: application/octet-stream; name=\"empty.bin\"\n\n"]),
                       ["empty.bin"], "an empty attachment is still one")
    }

    func testAnAttachmentThatChangedIsNotFound() throws {
        let listed = try XCTUnwrap(PGPAttachments.list(inEntity: Self.decrypted).shown.first)
        let other = PGPDecryptedAttachment(index: listed.index, filename: listed.filename,
                                           mimeType: listed.mimeType, size: listed.size,
                                           digest: Data(repeating: 0, count: 32))
        XCTAssertNil(PGPAttachments.data(of: other, inEntity: Self.decrypted))
        let moved = PGPDecryptedAttachment(index: 1, filename: listed.filename, mimeType: listed.mimeType,
                                           size: listed.size, digest: listed.digest)
        XCTAssertNil(PGPAttachments.data(of: moved, inEntity: Self.decrypted))
    }

    func testTheListIsBounded() {
        let many = (0..<(PGPAttachments.maxListed + 20)).map {
            "Content-Type: application/octet-stream\nContent-Disposition: attachment; filename=\"f\($0).bin\"\n\nx"
        }
        let listing = PGPAttachments.list(inEntity: entity(many))
        XCTAssertEqual(listing.shown.count, PGPAttachments.maxListed)
        XCTAssertEqual(listing.notShown, 20)

        // More parts than `RawMIME` reads: bounded, no crash.
        let huge = PGPAttachments.list(inEntity: entity(Array(repeating: many[0], count: 600)))
        XCTAssertEqual(huge.shown.count, PGPAttachments.maxListed)
        XCTAssertEqual(huge.shown.count + huge.notShown, RawMIME.maxParts - 1)

        // Deeper than `RawMIME` reads: the attachment at the bottom is not reached.
        var deep = "Content-Type: application/pdf; name=\"deep.pdf\"\nContent-Disposition: attachment\n\nx\n"
        for level in 0..<20 {
            deep = "Content-Type: multipart/mixed; boundary=\"l\(level)\"\n\n--l\(level)\n\(deep)--l\(level)--\n"
        }
        XCTAssertEqual(PGPAttachments.list(inEntity: PGPCorpus.crlf(deep)), .empty)
    }

    // MARK: - File names

    func testFilenamesCannotLeaveTheFolderOrMislead() {
        let cases: [(String?, String)] = [
            ("../../etc/passwd", "_.._etc_passwd"),
            ("..\\..\\Startup\\run.bat", "_.._Startup_run.bat"),
            ("/Users/someone/.zshrc", "_Users_someone_.zshrc"),
            ("a:b.txt", "a_b.txt"),
            ("invoice\u{202E}fdp.exe", "invoicefdp.exe"),
            ("\u{2067}photo\u{2069}.png", "photo.png"),
            ("re\u{200F}port.pdf", "report.pdf"),
            ("line\nbreak\r\u{0}.txt", "linebreak.txt"),
            ("tab\there.txt", "tabhere.txt"),
            ("zero\u{200B}width.txt", "zerowidth.txt"),
            (".hidden", "hidden"),
            ("..", PGPAttachments.fallbackFilename),
            ("....", PGPAttachments.fallbackFilename),
            ("  spaced  .pdf.  ", "spaced .pdf"),
            ("invoice.pdf" + String(repeating: "\u{3164}", count: 200) + ".command", "invoice.pdf.command"),
            ("invoice.pdf" + String(repeating: "\u{115F}\u{FFA0}\u{2800}", count: 50) + ".app", "invoice.pdf.app"),
            ("invoice.pdf" + String(repeating: " ", count: 200) + ".command", "invoice.pdf .command"),
            ("invoice.pdf" + String(repeating: "\u{3000}\u{00A0}", count: 100) + ".sh", "invoice.pdf .sh"),
            ("soft\u{00AD}hyphen\u{034F}.txt", "softhyphen.txt"),
            ("", PGPAttachments.fallbackFilename),
            (nil, PGPAttachments.fallbackFilename),
            ("\u{202E}", PGPAttachments.fallbackFilename),
            ("e\u{0301}te\u{0301}.txt", "\u{E9}t\u{E9}.txt"),
            ("Résumé 2026.pdf", "Résumé 2026.pdf"),
        ]
        for (raw, expected) in cases {
            XCTAssertEqual(PGPAttachments.safeFilename(raw), expected, String(describing: raw))
        }
        let long = PGPAttachments.safeFilename(String(repeating: "é", count: 300) + ".pdf")
        XCTAssertLessThanOrEqual(long.utf8.count, PGPAttachments.maxFilenameBytes)
        XCTAssertTrue(long.hasSuffix(".pdf"))
        XCTAssertFalse(PGPAttachments.safeFilename(String(repeating: "x", count: 400)).isEmpty)
    }

    func testEncodedFilenamesAreDecodedThenMadeSafe() {
        func name(_ disposition: String, type: String = "application/octet-stream") -> String {
            let entity = PGPCorpus.crlf("""
                Content-Type: multipart/mixed; boundary="b"

                --b
                Content-Type: \(type)
                Content-Disposition: \(disposition)

                x
                --b--
                """)
            return PGPAttachments.list(inEntity: entity).shown.first?.filename ?? "<none>"
        }
        XCTAssertEqual(name("attachment; filename*=UTF-8''r%C3%A9sum%C3%A9.pdf"), "résumé.pdf")
        XCTAssertEqual(name("attachment; filename*0*=UTF-8''r%C3%A9; filename*1=sum.pdf"), "résum.pdf")
        XCTAssertEqual(name("attachment; filename=\"=?UTF-8?B?cmFwcG9ydG8uZG9jeA==?=\""), "rapporto.docx")
        XCTAssertEqual(name("attachment; filename=\"=?ISO-8859-1?Q?caf=E9_menu.txt?=\""), "café menu.txt")
        XCTAssertEqual(name("attachment; filename*=UTF-8''..%2F..%2Fevil.sh"), "_.._evil.sh")
        XCTAssertEqual(name("attachment; filename*=UTF-8''a%E2%80%AEfdp.exe"), "afdp.exe")
        XCTAssertEqual(name("attachment", type: "application/pdf; name=\"from-type.pdf\""), "from-type.pdf")
        XCTAssertEqual(name("attachment"), PGPAttachments.fallbackFilename)
        XCTAssertEqual(name("attachment; filename*=bad%zz"), PGPAttachments.fallbackFilename)
    }

    // MARK: - Center: listing, saving, nothing kept

    private let encryptedRows = [AttachmentRow(
        id: nil, messageId: "a@x.com:m1", gmailAttachmentId: "x", filename: "encrypted.asc",
        mimeType: "application/octet-stream", size: 1)]

    private func message() -> Message {
        Message(id: "a@x.com:m1", accountId: "a@x.com", gmailId: "m1", threadId: "a@x.com:t1",
                fromHeader: "Alice Example <alice@example.org>", toHeader: "a@x.com", ccHeader: "",
                subject: "Plan", date: Date(timeIntervalSince1970: 1_800_000_000),
                snippet: "", bodyText: "", bodyHTML: nil,
                messageIdHeader: "<m1@example.com>", referencesHeader: "", labelIds: "INBOX",
                isUnread: false, hasAttachment: true)
    }

    private final class RawSource: @unchecked Sendable {
        private let lock = NSLock()
        private var asked = 0
        var raw: Data
        init(_ raw: Data) { self.raw = raw }
        var requests: Int { lock.withLock { asked } }
        func fetch(_ id: String) async throws -> Data {
            lock.withLock { asked += 1 }
            return raw
        }
    }

    private struct Setup {
        let center: PGPCenter
        let engine: FakeOpenPGPEngine
        let database: DatabaseQueue
        let source: RawSource
        let folder: URL
    }

    private func makeSetup(enabled: Bool = true, raw: String = PGPCorpus.encrypted) throws -> Setup {
        let database = try DatabaseQueue()
        try AppDatabase.migrator.migrate(database)
        let engine = FakeOpenPGPEngine()
        engine.decryption = .success(PGPDecryptionResult(plaintext: Self.decrypted, signatures: []))
        let center = PGPCenter(database: database, enabled: enabled, secrets: MemorySecretKeys(),
                               defaults: UserDefaults(suiteName: "PGPAttachmentsTests-\(UUID().uuidString)")!,
                               makeEngine: { _ in engine },
                  forgetSendPermission: { _ in })
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("PGPAttachmentsTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return Setup(center: center, engine: engine, database: database,
                     source: RawSource(PGPCorpus.crlf(raw)), folder: folder)
    }

    private func decryptions(_ engine: FakeOpenPGPEngine) -> Int {
        engine.calls.filter { if case .decrypt = $0 { return true }; return false }.count
    }

    private func contents(_ folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }

    func testTheReadingListsTheAttachmentsAndKeepsNoBytes() async throws {
        let s = try makeSetup()
        await s.center.check(message(), attachments: encryptedRows, fetchRaw: s.source.fetch)
        let reading = try XCTUnwrap(s.center.readings["a@x.com:m1"])
        XCTAssertEqual(reading.body, .html("<p>The plan is attached.</p>", text: "The plan is attached."),
                       "the HTML alternative, as Gmail shows it; the text for plain view and replies")
        XCTAssertEqual(reading.attachments.shown.map(\.filename), ["plan.pdf", "photo.png", "notes.txt"])
        // Names, sizes and digests only: nothing in the reading holds the bytes.
        let mirror = String(describing: reading)
        XCTAssertFalse(mirror.contains("PDF-1.4"))
        XCTAssertEqual(try contents(s.folder), [], "listing writes nothing")
    }

    func testSavingWritesOnlyTheChosenFileOnlyWhenAsked() async throws {
        let s = try makeSetup()
        await s.center.check(message(), attachments: encryptedRows, fetchRaw: s.source.fetch)
        let listed = try XCTUnwrap(s.center.readings["a@x.com:m1"]?.attachments.shown)
        XCTAssertEqual(decryptions(s.engine), 1)
        XCTAssertEqual(try contents(s.folder), [])

        let destination = s.folder.appendingPathComponent("chosen name.pdf")
        try await s.center.saveAttachment(listed[0], of: message(), to: destination, fetchRaw: s.source.fetch)
        XCTAssertEqual(try contents(s.folder), ["chosen name.pdf"], "that file only")
        XCTAssertEqual(try Data(contentsOf: destination), Self.report)
        XCTAssertGreaterThan(getxattr(destination.path, PGPAttachments.quarantineAttribute, nil, 0, 0, XATTR_NOFOLLOW), 0,
                             "quarantined like any saved attachment")
        XCTAssertEqual(decryptions(s.engine), 2, "decrypted again for the save; nothing was kept")
        XCTAssertEqual(s.source.requests, 2)
    }

    func testASaveThatNoLongerMatchesWritesNothing() async throws {
        let s = try makeSetup()
        await s.center.check(message(), attachments: encryptedRows, fetchRaw: s.source.fetch)
        let listed = try XCTUnwrap(s.center.readings["a@x.com:m1"]?.attachments.shown.first)
        let destination = s.folder.appendingPathComponent("plan.pdf")

        // Not an attachment the pane listed.
        let forged = PGPDecryptedAttachment(index: 0, filename: "plan.pdf", mimeType: "application/pdf",
                                            size: listed.size, digest: Data(repeating: 1, count: 32))
        await assertThrows(PGPAttachmentError.unavailable) {
            try await s.center.saveAttachment(forged, of: self.message(), to: destination, fetchRaw: s.source.fetch)
        }
        // The message decrypts to something else now.
        s.engine.decryption = .success(PGPDecryptionResult(
            plaintext: PGPCorpus.crlf("Content-Type: text/plain\n\nother"), signatures: []))
        await assertThrows(PGPAttachmentError.changed) {
            try await s.center.saveAttachment(listed, of: self.message(), to: destination, fetchRaw: s.source.fetch)
        }
        // It no longer decrypts (passphrase gone).
        s.engine.decryption = .failure(.passphraseRequired)
        await assertThrows(PGPAttachmentError.unavailable) {
            try await s.center.saveAttachment(listed, of: self.message(), to: destination, fetchRaw: s.source.fetch)
        }
        // A link in place of the chosen file is not written through.
        s.engine.decryption = .success(PGPDecryptionResult(plaintext: Self.decrypted, signatures: []))
        let target = s.folder.appendingPathComponent("target")
        try FileManager.default.createSymbolicLink(at: destination, withDestinationURL: target)
        await assertThrows(PGPAttachmentError.refusedDestination) {
            try await s.center.saveAttachment(listed, of: self.message(), to: destination, fetchRaw: s.source.fetch)
        }
        XCTAssertEqual(try contents(s.folder), ["plan.pdf"], "only the link that was there")
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))

        // Readings dropped (lock, sleep): the list is gone and so is the save.
        try FileManager.default.removeItem(at: destination)
        s.center.lockedOrAsleep()
        await assertThrows(PGPAttachmentError.unavailable) {
            try await s.center.saveAttachment(listed, of: self.message(), to: destination, fetchRaw: s.source.fetch)
        }
        XCTAssertEqual(try contents(s.folder), [])
    }

    /// Nothing reaches the database (attachment rows, the search index) or
    /// the attachment cache, neither when listing nor when saving.
    func testNothingGoesToTheDatabaseOrTheAttachmentCache() async throws {
        let s = try makeSetup()
        let rowsBefore = try rowCounts(s.database)
        let cacheBefore = cacheFiles()
        await s.center.check(message(), attachments: encryptedRows, fetchRaw: s.source.fetch)
        let listed = try XCTUnwrap(s.center.readings["a@x.com:m1"]?.attachments.shown)
        for attachment in listed {
            try await s.center.saveAttachment(attachment, of: message(),
                                              to: s.folder.appendingPathComponent(attachment.filename),
                                              fetchRaw: s.source.fetch)
        }
        XCTAssertEqual(try rowCounts(s.database), rowsBefore)
        XCTAssertEqual(cacheFiles(), cacheBefore)
        XCTAssertEqual(try contents(s.folder), ["notes.txt", "photo.png", "plan.pdf"])
    }

    func testAPartDecryptedOnRequestListsNoAttachments() async throws {
        let s = try makeSetup(raw: PGPCorpus.partlyEncrypted)
        let row = [AttachmentRow(id: nil, messageId: "a@x.com:m1", gmailAttachmentId: "x",
                                 filename: "encrypted.asc", mimeType: "application/pgp-encrypted", size: 1)]
        await s.center.check(message(), attachments: row, fetchRaw: s.source.fetch, decryptPart: true)
        let reading = try XCTUnwrap(s.center.readings["a@x.com:m1"])
        XCTAssertNotNil(reading.separatePart)
        XCTAssertEqual(reading.attachments, .empty)
    }

    func testSwitchedOffNothingIsListedOrWritten() async throws {
        let s = try makeSetup(enabled: false)
        await s.center.check(message(), attachments: encryptedRows, fetchRaw: s.source.fetch)
        XCTAssertEqual(s.center.readings, [:])
        let listed = try XCTUnwrap(PGPAttachments.list(inEntity: Self.decrypted).shown.first)
        await assertThrows(PGPAttachmentError.unavailable) {
            try await s.center.saveAttachment(listed, of: self.message(),
                                              to: s.folder.appendingPathComponent("plan.pdf"),
                                              fetchRaw: s.source.fetch)
        }
        XCTAssertEqual(s.source.requests, 0)
        XCTAssertEqual(s.engine.calls, [])
        XCTAssertEqual(try contents(s.folder), [])
    }

    // MARK: - The view

    /// The list offers Save only: no preview, Quick Look, thumbnail or
    /// "Open" of a decrypted attachment, and no path to a cache.
    func testTheViewOffersNoPreviewAndNoCache() throws {
        let views = try ForkIdentityTests.repoFile("Sources/DreaMail/UI/PGPMessageViews.swift")
        let start = try XCTUnwrap(views.range(of: "struct PGPDecryptedAttachmentsView"))
        let view = String(views[start.lowerBound...])
        for forbidden in ["QuickLook", "QLPreview", "QLThumbnail", "quickLook", "openAttachment",
                          "NSWorkspace", "NSImage", "AsyncImage", "temporaryDirectory", "write("] {
            XCTAssertFalse(view.contains(forbidden), forbidden)
        }
        XCTAssertTrue(view.contains("NSSavePanel()"))
        for file in ["PGPAttachments.swift", "PGPCenter.swift"] {
            let text = try ForkIdentityTests.repoFile("Sources/DreaMail/PGP/\(file)")
            for forbidden in ["AttachmentCache", "temporaryDirectory", "cachesDirectory", "QuickLook",
                              "activateFileViewerSelecting", "NSWorkspace.shared.open"] {
                XCTAssertFalse(text.contains(forbidden), "\(file): \(forbidden)")
            }
        }
    }

    // MARK: - Helpers

    private func assertThrows(_ expected: PGPAttachmentError, _ body: () async throws -> Void,
                              file: StaticString = #filePath, line: UInt = #line) async {
        do {
            try await body()
            XCTFail("expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? PGPAttachmentError, expected, file: file, line: line)
        }
    }

    private func rowCounts(_ database: DatabaseQueue) throws -> [String: Int] {
        try database.read { db in
            let tables = try String.fetchAll(db, sql: """
                SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'
                """)
            var counts: [String: Int] = [:]
            for table in tables {
                counts[table] = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \"\(table)\"") ?? 0
            }
            return counts
        }
    }

    private func cacheFiles() -> [String] {
        let root = AttachmentCache.defaultRoot
        guard let walk = FileManager.default.enumerator(atPath: root.path) else { return [] }
        return walk.compactMap { $0 as? String }.sorted()
    }
}
