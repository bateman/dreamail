import AppKit
import os
import XCTest

/// Sending files and images in Google Chat: media.upload's request, the
/// 200 MB limit, the message that carries them (one request id across
/// retries), failures on the chip, cancel on remove.
@MainActor
final class ChatUploadTests: XCTestCase {
    private let ada = ChatDemo.account + "|spaces/demoAda"

    // MARK: - Requests

    func testUploadRequestIsMultipartToChatsUploadPath() throws {
        let request = try ChatClient.uploadRequest(space: "spaces/AB-1_x", filename: "../secret/report.pdf",
                                                   contentType: "application/pdf", data: Data([1, 2, 3]),
                                                   boundary: "B0")
        XCTAssertEqual(request.url?.absoluteString,
                       "https://chat.googleapis.com/upload/v1/spaces/AB-1_x/attachments:upload?uploadType=multipart")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "multipart/related; boundary=B0")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"), "the client adds the token")
        let expected = Data("--B0\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n{\"filename\":\"report.pdf\"}"
                            .utf8) + Data("\r\n--B0\r\nContent-Type: application/pdf\r\n\r\n".utf8)
            + Data([1, 2, 3]) + Data("\r\n--B0--\r\n".utf8)
        XCTAssertEqual(request.httpBody, expected, "only the name, never the path")
        XCTAssertEqual(ChatDemo.uploadedFile(try XCTUnwrap(request.httpBody), boundary: "B0"), Data([1, 2, 3]))

        // A type that would add a header becomes a plain octet stream.
        let odd = try ChatClient.uploadRequest(space: "spaces/AB", filename: "a.txt",
                                               contentType: "text/plain\r\nX-Evil: 1", data: Data(), boundary: "B")
        XCTAssertTrue(String(decoding: try XCTUnwrap(odd.httpBody), as: UTF8.self)
            .contains("\r\nContent-Type: application/octet-stream\r\n\r\n"))

        for bad in ["spaces/a/../b", "users/me", "spaces/", "spaces/a?b", "spaces/a b", "spaces/é"] {
            XCTAssertThrowsError(try ChatClient.uploadRequest(space: bad, filename: "a", contentType: "text/plain",
                                                              data: Data()), bad)
        }
    }

    func testPast200MBIsRefusedBeforeAnythingIsSent() async throws {
        let big = Data(count: ChatAttachments.maxFileBytes + 1)
        XCTAssertThrowsError(try ChatClient.uploadRequest(space: "spaces/AB", filename: "a.bin",
                                                          contentType: "application/octet-stream", data: big)) {
            XCTAssertEqual($0 as? ChatError, .tooLarge)
        }
        let net = ChatStubTransport()
        do {
            _ = try await client(net).upload(space: "spaces/AB", filename: "a.bin",
                                             contentType: "application/octet-stream", data: big)
            XCTFail("expected tooLarge")
        } catch {
            XCTAssertEqual(error as? ChatError, .tooLarge)
        }
        XCTAssertEqual(net.requests.count, 0)

        // A file past the limit is a failed chip, never read.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("big-\(UUID()).bin")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: url) }
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(ChatAttachments.maxFileBytes + 1))
        try handle.close()
        let chip = try XCTUnwrap(ChatUpload.read(url))
        XCTAssertNil(chip.file, "never copied")
        XCTAssertEqual(chip.state, .failed(ChatUpload.tooLarge))
        XCTAssertNil(ChatUpload.read(FileManager.default.temporaryDirectory), "a folder is not a file")
    }

    func testUploadSendsTheTokenAndNeedsTheSendScope() async throws {
        let net = ChatStubTransport()
        net.respond = { _, _ in
            (200, #"{"attachmentDataRef":{"resourceName":"r/1","attachmentUploadToken":"t1"}}"#, [:])
        }
        let ref = try await client(net).upload(space: "spaces/AB", filename: "a.png", contentType: "image/png",
                                               data: Data([9]))
        XCTAssertEqual(ref, GChatAttachmentRef(resourceName: "r/1", attachmentUploadToken: "t1"))
        let request = try XCTUnwrap(net.requests.first)
        XCTAssertEqual(request.url?.host, "chat.googleapis.com")
        XCTAssertEqual(request.url?.scheme, "https")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access-not-real")

        net.respond = { _, _ in (200, #"{"attachmentDataRef":{}}"#, [:]) }
        do {
            _ = try await client(net).upload(space: "spaces/AB", filename: "a", contentType: "text/plain", data: Data())
            XCTFail("an answer without a resource name")
        } catch {
            XCTAssertEqual(error as? ChatError, .badResponse)
        }
        let readOnly = client(net, grant: ChatScope.read.joined(separator: " "))
        let before = net.requests.count
        do {
            _ = try await readOnly.upload(space: "spaces/AB", filename: "a", contentType: "text/plain", data: Data())
            XCTFail("expected notGranted")
        } catch {
            XCTAssertEqual(error as? ChatError, .notGranted)
        }
        XCTAssertEqual(net.requests.count, before, "nothing sent without chat.messages.create")
    }

    func testCreateCarriesTheUploadsAndTextIsOptional() throws {
        let refs = [GChatAttachmentRef(resourceName: "r/1", attachmentUploadToken: "t1"),
                    GChatAttachmentRef(resourceName: "r/2")]
        let parts = try ChatClient.createParts(space: "spaces/AB", text: "", thread: nil, messageId: "client-1",
                                               attachments: refs)
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: parts.body) as? [String: Any])
        XCTAssertNil(body["text"], "no empty text")
        XCTAssertEqual(body["attachment"] as? [[String: [String: String]]],
                       [["attachmentDataRef": ["resourceName": "r/1", "attachmentUploadToken": "t1"]],
                        ["attachmentDataRef": ["resourceName": "r/2"]]])
        XCTAssertEqual(parts.query["requestId"], "client-1")
        XCTAssertThrowsError(try ChatClient.createParts(space: "spaces/AB", text: "", thread: nil,
                                                        messageId: "client-1"), "nothing to send")
        XCTAssertThrowsError(try ChatClient.createParts(space: "spaces/AB", text: "x", thread: nil, messageId: "client-1",
                                                        attachments: [GChatAttachmentRef(resourceName: nil)]))
    }

    func testFailuresSayWhatWentWrongOnTheChip() {
        XCTAssertEqual(ChatUpload.failure(ChatError.tooLarge), ChatUpload.tooLarge)
        XCTAssertEqual(ChatUpload.failure(ChatError.http(413, reason: nil)), ChatUpload.tooLarge)
        XCTAssertEqual(ChatUpload.failure(ChatError.http(400, reason: "badRequest")),
                       "Google Chat doesn't accept this file")
        XCTAssertEqual(ChatUpload.failure(ChatError.rateLimited(retryAfter: 3)),
                       "Google Chat asked to slow down. Try again shortly")
        XCTAssertEqual(ChatUpload.failure(ChatError.notGranted), "Reconnect Google Chat in Settings to send files")
        XCTAssertEqual(ChatUpload.failure(ChatError.http(503, reason: nil)), "Upload failed. Try again")
        XCTAssertEqual(ChatUpload.failure(URLError(.notConnectedToInternet)), "Upload failed. Try again")
    }

    // MARK: - Panel (demo transport)

    func testSendUploadsThenPostsOnceAndRetryReusesTheRequestId() async throws {
        let net = UploadNet()
        net.failMessages = true
        let shell = ChatShell(demo: true, demoTransport: net.transport)
        try await paste(into: shell)
        let chip = try XCTUnwrap(shell.uploads[ada]?.first)
        XCTAssertEqual(chip.name, "image.png")
        XCTAssertNotNil(shell.images[ChatShell.uploadKey(chip.id)], "an image chip shows its thumbnail")

        await shell.send(ada)
        XCTAssertNil(shell.uploads[ada], "the chips went with the message")
        let failed = try XCTUnwrap(shell.messages[ada]?.last)
        XCTAssertEqual(failed.state, .failed)
        XCTAssertEqual(failed.text, "")
        XCTAssertEqual(failed.attachments.map(\.kind), [.image], "the message shows its image at once")
        XCTAssertNotNil(shell.images[ChatShell.imageKey(failed, failed.attachments[0])])

        net.failMessages = false
        await shell.retry(ada, messageId: failed.id)
        let sent = try XCTUnwrap(shell.messages[ada]?.last)
        XCTAssertEqual(sent.state, .sent)
        XCTAssertEqual(sent.attachments, failed.attachments)
        XCTAssertNotNil(shell.images[ChatShell.imageKey(sent, sent.attachments[0])], "no download for one's own")
        XCTAssertEqual(ChatDemo.media(sent.attachments[0].ref), Self.png, "the demo keeps the upload in memory")

        let uploads = net.requests.filter { $0.url?.path.hasPrefix("/upload/") == true }
        let creates = net.requests.filter { $0.url?.path.hasSuffix("/messages") == true }
        XCTAssertEqual(uploads.count, 1, "a retry does not upload again")
        XCTAssertEqual(creates.compactMap { ChatStubTransport.query($0, "requestId") }, [failed.id, failed.id])
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: try XCTUnwrap(creates.last?.httpBody))
                                     as? [String: Any])
        XCTAssertEqual((body["attachment"] as? [[String: Any]])?.count, 1)
        XCTAssertEqual(shell.space(ada)?.preview, "You: image.png")
    }

    func testAFailedUploadKeepsTheTextAndTheChipAndPostsNothing() async throws {
        let net = UploadNet()
        net.uploadStatus = 400
        let shell = ChatShell(demo: true, demoTransport: net.transport)
        let before = shell.messages[ada]?.count
        shell.drafts[ada] = "Here it is"
        try await paste(into: shell)
        await shell.send(ada)
        XCTAssertEqual(shell.drafts[ada], "Here it is", "the text is never lost")
        XCTAssertEqual(shell.uploads[ada]?.first?.state, .failed("Google Chat doesn't accept this file"))
        XCTAssertEqual(shell.messages[ada]?.count, before, "nothing posted")
        XCTAssertFalse(net.requests.contains { $0.url?.path.hasSuffix("/messages") == true })

        // Send again uploads the failed file again.
        net.uploadStatus = 200
        await shell.send(ada)
        XCTAssertNil(shell.drafts[ada])
        let sent = try XCTUnwrap(shell.messages[ada]?.last)
        XCTAssertEqual(sent.text, "Here it is")
        XCTAssertEqual(sent.attachments.count, 1)
        XCTAssertEqual(net.requests.filter { $0.url?.path.hasPrefix("/upload/") == true }.count, 2)
    }

    func testRemovingAChipCancelsItsUpload() async throws {
        let net = UploadNet()
        net.uploadDelay = .seconds(30)
        let shell = ChatShell(demo: true, demoTransport: net.transport)
        try await paste(into: shell)
        let chip = try XCTUnwrap(shell.uploads[ada]?.first)
        let started = Date()
        let send = Task { await shell.send(ada) }
        while net.requests.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(shell.uploads[ada]?.first?.state, .uploading(0))
        XCTAssertTrue(shell.uploadingSend.contains(ada))
        shell.removeUpload(chip.id, in: ada)
        await send.value
        XCTAssertLessThan(Date().timeIntervalSince(started), 10, "the upload stopped")
        XCTAssertTrue(net.cancelled, "the request was cancelled")
        XCTAssertNil(shell.uploads[ada])
        XCTAssertFalse(shell.uploadingSend.contains(ada))
        XCTAssertFalse(net.requests.contains { $0.url?.path.hasSuffix("/messages") == true }, "nothing to post")
    }

    func testTextOnThePasteboardPastesAsText() {
        let shell = ChatShell(demo: true)
        let board = pasteboard(png: Self.png)
        board.setString("caption", forType: .string)
        XCTAssertFalse(shell.attach(pasteboard: board, to: ada))
        XCTAssertNil(shell.uploads[ada])
    }

    /// Chips keep a private copy, not the bytes; the copy goes with the
    /// chip (remove, send, account forgotten) and at launch.
    func testCopiesGoWithTheChip() async throws {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("notes-\(UUID()).txt")
        try Data("hello".utf8).write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }
        let read = try XCTUnwrap(ChatUpload.read(source))
        let copy = try XCTUnwrap(read.file)
        XCTAssertTrue(copy.path.hasPrefix(ChatUpload.directory.path + "/"))
        XCTAssertEqual(try Data(contentsOf: copy), Data("hello".utf8))
        XCTAssertEqual(read.contentType, "text/plain")
        read.discard()
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.deletingLastPathComponent().path))

        let shell = ChatShell(demo: true, demoTransport: UploadNet().transport)
        // Remove.
        try await paste(into: shell)
        var chip = try XCTUnwrap(shell.uploads[ada]?.first)
        var file = try XCTUnwrap(chip.file)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        shell.removeUpload(chip.id, in: ada)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertNil(shell.images[ChatShell.uploadKey(chip.id)])
        // Sent.
        try await paste(into: shell)
        chip = try XCTUnwrap(shell.uploads[ada]?.first)
        file = try XCTUnwrap(chip.file)
        await shell.send(ada)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "Google has it: the copy goes")
        XCTAssertNil(shell.images[ChatShell.uploadKey(chip.id)])
        let sent = try XCTUnwrap(shell.messages[ada]?.last)
        XCTAssertFalse(shell.images.keys.contains { $0.hasPrefix("client-") }, "no thumbnail under the client id")
        XCTAssertNotNil(shell.images[ChatShell.imageKey(sent, sent.attachments[0])])
        // Forgotten.
        try await paste(into: shell)
        file = try XCTUnwrap(shell.uploads[ada]?.first?.file)
        shell.forget(accountId: ChatDemo.account)
        XCTAssertNil(shell.uploads[ada])
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        // Launch.
        _ = ChatUpload.store(Data([1]), name: "x.bin", contentType: "application/octet-stream")
        ChatUpload.sweep()
        XCTAssertFalse(FileManager.default.fileExists(atPath: ChatUpload.directory.path))
    }

    /// Google refusing the account drops the files, never the typed text
    /// or the unsent messages; a message whose files went is not posted
    /// without them.
    func testRefusalDropsFilesButKeepsDraftsAndUnsentMessages() async throws {
        let net = UploadNet()
        net.failMessages = true
        let shell = ChatShell(demo: true, demoTransport: net.transport)
        try await paste(into: shell)
        shell.drafts[ada] = "With a photo"
        await shell.send(ada)
        let unsent = try XCTUnwrap(shell.messages[ada]?.last)
        XCTAssertEqual(unsent.state, .failed)
        XCTAssertNotNil(shell.outboxRefs[unsent.id])

        shell.drafts[ada] = "Still typing"
        try await paste(into: shell)
        let chip = try XCTUnwrap(shell.uploads[ada]?.first)
        let copy = try XCTUnwrap(chip.file)

        shell.dropFiles(accountId: ChatDemo.account)
        XCTAssertEqual(shell.drafts[ada], "Still typing", "the typed text stays")
        let kept = try XCTUnwrap(shell.uploads[ada]?.first)
        XCTAssertEqual(kept.name, chip.name, "the chip stays, without its file")
        XCTAssertNil(kept.file)
        XCTAssertEqual(kept.state, .failed("Reconnect Google Chat in Settings, then attach it again"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path), "the copy is deleted")
        XCTAssertNil(shell.images[ChatShell.uploadKey(chip.id)])
        XCTAssertEqual(shell.messages[ada]?.last?.id, unsent.id, "the unsent message stays")
        XCTAssertNil(shell.outboxRefs[unsent.id])
        XCTAssertNil(shell.images[ChatShell.imageKey(unsent, unsent.attachments[0])])

        net.failMessages = false
        let creates = net.requests.filter { $0.url?.path.hasSuffix("/messages") == true }.count
        await shell.retry(ada, messageId: unsent.id)
        XCTAssertEqual(shell.messages[ada]?.last?.state, .failed, "not posted without its files")
        XCTAssertEqual(net.requests.filter { $0.url?.path.hasSuffix("/messages") == true }.count, creates)
        await shell.send(ada)
        XCTAssertEqual(shell.drafts[ada], "Still typing", "a chip without its file holds Send")
    }

    func testProgressIsReportedInStepsOf2Percent() {
        let delegate = ChatUploadDelegate { _ in }
        XCTAssertFalse(delegate.shouldReport(0.01))
        XCTAssertTrue(delegate.shouldReport(0.02))
        XCTAssertFalse(delegate.shouldReport(0.03))
        XCTAssertTrue(delegate.shouldReport(0.5))
        XCTAssertFalse(delegate.shouldReport(0.4), "never backwards")
        XCTAssertTrue(delegate.shouldReport(1))
        XCTAssertFalse(delegate.shouldReport(1))
    }

    // MARK: - Helpers

    /// ⌘V of the test image: the chip appears once stored off the main actor.
    private func paste(into shell: ChatShell) async throws {
        let before = shell.uploads[ada]?.count ?? 0
        XCTAssertTrue(shell.attach(pasteboard: pasteboard(png: Self.png), to: ada))
        let deadline = Date().addingTimeInterval(5)
        while (shell.uploads[ada]?.count ?? 0) == before, Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(shell.uploads[ada]?.count, before + 1, "the chip appeared")
    }

    private static let png: Data = {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8,
                                   samplesPerPixel: 3, hasAlpha: false, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        return rep.representation(using: .png, properties: [:])!
    }()

    private func pasteboard(png: Data) -> NSPasteboard {
        let board = NSPasteboard(name: .init("chat-upload-test-\(UUID().uuidString)"))
        board.clearContents()
        board.setData(png, forType: .png)
        addTeardownBlock { board.releaseGlobally() }
        return board
    }

    private func client(_ net: ChatStubTransport,
                        grant: String = ChatScope.consent.joined(separator: " ")) -> ChatClient {
        let tokens = ChatTokenSource(accountId: ChatConnectTests.account, enabled: true,
                                     readRefreshToken: ChatStubKeychain().reader,
                                     refresh: { _ in ChatConnectTests.tokenResponse() })
        return ChatClient(grant: ChatGrant(grantedScopeField: grant), tokens: tokens, transport: net.transport)
    }
}

/// The demo's transport, recording requests; uploads can fail with a
/// status or wait (and see their cancellation), messages can fail.
final class UploadNet: Sendable {
    private struct State {
        var requests: [URLRequest] = []
        var failMessages = false
        var uploadStatus = 200
        var uploadDelay: Duration = .zero
        var cancelled = false
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    var requests: [URLRequest] { state.withLock { $0.requests } }
    var cancelled: Bool { state.withLock { $0.cancelled } }
    var failMessages: Bool {
        get { state.withLock { $0.failMessages } }
        set { state.withLock { $0.failMessages = newValue } }
    }
    var uploadStatus: Int {
        get { state.withLock { $0.uploadStatus } }
        set { state.withLock { $0.uploadStatus = newValue } }
    }
    var uploadDelay: Duration {
        get { state.withLock { $0.uploadDelay } }
        set { state.withLock { $0.uploadDelay = newValue } }
    }

    var transport: ChatTransport {
        ChatTransport(data: { [self] request in
            let fail = state.withLock { $0.requests.append(request); return $0.failMessages }
            if fail, request.url?.path.hasSuffix("/messages") == true { throw URLError(.notConnectedToInternet) }
            return try await ChatDemo.transport.data(request)
        }, upload: { [self] request, progress in
            let (status, delay) = state.withLock {
                $0.requests.append(request)
                return ($0.uploadStatus, $0.uploadDelay)
            }
            do {
                try await Task.sleep(for: delay)
            } catch {
                state.withLock { $0.cancelled = true }
                throw error
            }
            progress(1)
            guard status == 200 else {
                return (Data(), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                                headerFields: nil)!)
            }
            return try await ChatDemo.transport.data(request)
        })
    }
}
