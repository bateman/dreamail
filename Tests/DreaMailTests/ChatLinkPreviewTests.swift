import GRDB
import XCTest

/// Web link previews in Chat (C3, DEC-147): which link, the Open Graph
/// parser, the fetch under the remote-image rules, the cache with its
/// expiry and purges, and the setting.
@MainActor
final class ChatLinkPreviewTests: XCTestCase {
    typealias Harness = ChatConnectTests.Harness
    nonisolated static let account = ChatConnectTests.account
    nonisolated static let clock = ChatConnectTests.clock
    nonisolated static let page = "https://news.example.com/story"
    nonisolated static let pageURL = URL(string: page)!

    override func setUp() {
        super.setUp()
        RemoteStubProtocol.state.reset([:])
        UserDefaults.standard.removeObject(forKey: ChatLinkPreviews.enabledKey)
    }

    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: ChatLinkPreviews.enabledKey)
        super.tearDown()
    }

    nonisolated private static func html(_ head: String, body: String = "<p>text</p>") -> Data {
        Data("<!doctype html><html><head>\(head)</head><body>\(body)</body></html>".utf8)
    }

    // MARK: - Which link

    private func link(_ text: String, chips: [String] = []) -> String? {
        ChatLinkPreviews.link(in: ChatMarkup.parse(text, syntax: .chat),
                              richLinks: chips.map { ChatRichLink(kind: .drive, uri: $0) })
    }

    func testTheCardIsForTheFirstHTTPSLinkThatIsNoChip() {
        XCTAssertEqual(link("see https://A.example.com/x#top and https://b.example.com"), "https://a.example.com/x")
        XCTAssertEqual(link("<https://c.example.com/p|the page> then https://d.example.com"),
                       "https://c.example.com/p", "a text link counts")
        XCTAssertEqual(link("http://plain.example.com and https://e.example.com"), "https://e.example.com",
                       "http is never fetched")
        XCTAssertEqual(link("https://docs.google.com/d/1 https://f.example.com",
                            chips: ["https://docs.google.com/d/1"]), "https://f.example.com",
                       "a Google chip has no card")
        XCTAssertNil(link("no link here"))
        XCTAssertNil(link("`https://code.example.com`"), "not in code")
        for refused in ["https://127.0.0.1/x", "https://router.local/x", "https://example.com:8443/x",
                        "https://user:pw@example.com/x", "https://intranet/x"] {
            XCTAssertNil(ChatLinkPreviews.normalized(refused), refused)
        }
        XCTAssertEqual(ChatLinkPreviews.normalized("HTTPS://Example.COM:443/A?b=1#c"), "https://example.com/A?b=1")
    }

    // MARK: - Parser

    func testOpenGraphTagsWithEntitiesAndARelativeImage() throws {
        let page = try XCTUnwrap(ChatLinkPreviews.parse(Self.html("""
            <title>Fallback</title>
            <meta property="og:title" content="Rain &amp; sun: the &#8220;week&#x201D;">
            <meta content='Example News' property='og:site_name'>
            <meta name="description" content="Plain description">
            <meta property="og:description"
                  content="A   long
                  description">
            <meta property="og:image" content="/img/cover.jpg?w=1&amp;h=2">
            """), pageURL: Self.pageURL))
        XCTAssertEqual(page.title, "Rain & sun: the \u{201C}week\u{201D}")
        XCTAssertEqual(page.siteName, "Example News")
        XCTAssertEqual(page.summary, "A long description", "white space collapsed; og: before description")
        XCTAssertEqual(page.imageURL, "https://news.example.com/img/cover.jpg?w=1&h=2")
    }

    func testFallbacksTwitterTagsTitleAndHost() throws {
        let twitter = try XCTUnwrap(ChatLinkPreviews.parse(Self.html("""
            <META NAME="twitter:title" CONTENT="Tweet title"><meta name=twitter:image content=//cdn.example.net/a.png>
            """), pageURL: URL(string: "https://www.blog.example.com/p")!))
        XCTAssertEqual(twitter.title, "Tweet title")
        XCTAssertNil(twitter.siteName, "no og:site_name: the card shows the host alone")
        XCTAssertEqual(ChatLinkPreviews.host(of: "https://www.blog.example.com/p"), "blog.example.com")
        XCTAssertEqual(twitter.imageURL, "https://cdn.example.net/a.png", "protocol-relative resolved")
        XCTAssertNil(twitter.summary)
        let plain = try XCTUnwrap(ChatLinkPreviews.parse(Self.html("<title>\n  Just a  title\n</title>"),
                                                         pageURL: Self.pageURL))
        XCTAssertEqual(plain.title, "Just a title")
        XCTAssertNil(plain.imageURL)
    }

    func testMalformedOrEmptyPagesGiveNoPreview() {
        for raw in ["", "not html at all", "<html><head><meta property=\"og:title\"></head></html>",
                    "<title></title>", "<meta property=\"og:title\" content=\"   \">",
                    "<head><title>unclosed", "\u{FF}\u{FE}<<<>>>"] {
            XCTAssertNil(ChatLinkPreviews.parse(Data(raw.utf8), pageURL: Self.pageURL), raw)
        }
        XCTAssertNil(ChatLinkPreviews.parse(Data([0xC3, 0x28, 0xFF, 0x00]), pageURL: Self.pageURL),
                     "invalid UTF-8")
        // Tags after </head> (a page's body) are not the page's.
        XCTAssertNil(ChatLinkPreviews.parse(Self.html("", body: "<meta property=\"og:title\" content=\"x\">"),
                                            pageURL: Self.pageURL))
    }

    func testUnsafeImagesAndTextAreCleaned() throws {
        let page = try XCTUnwrap(ChatLinkPreviews.parse(Self.html("""
            <meta property="og:title" content="Safe\u{202E}txt.exe\u{200B} title">
            <meta property="og:image" content="http://news.example.com/a.png">
            <meta property="twitter:image" content="https://192.168.1.1/a.png">
            """), pageURL: Self.pageURL))
        XCTAssertFalse(page.title.unicodeScalars.contains { $0.value == 0x202E || $0.value == 0x200B }, page.title)
        XCTAssertNil(page.imageURL, "http and private images are dropped")
        let long = String(repeating: "word ", count: 500)
        let bounded = try XCTUnwrap(ChatLinkPreviews.parse(Self.html("<title>\(long)</title>"), pageURL: Self.pageURL))
        XCTAssertLessThanOrEqual(bounded.title.unicodeScalars.count, ChatLinkPreviews.titleLimit + 1)
    }

    func testHugePagesAreReadOnlyUpToTheCap() throws {
        let filler = String(repeating: "<!-- padding padding padding -->", count: 40_000)  // ~1.3 MB
        let late = Self.html(filler + "<title>Too late</title>")
        XCTAssertGreaterThan(late.count, ChatLinkPreviews.maxPageBytes * 2)
        XCTAssertNil(ChatLinkPreviews.parse(late, pageURL: Self.pageURL), "a head past the cap is not read")
        let early = Self.html("<title>Early</title>", body: filler)
        let started = Date()
        XCTAssertEqual(ChatLinkPreviews.parse(early, pageURL: Self.pageURL)?.title, "Early")
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }

    /// Tags left open (`<meta <meta …`, `<title <title …`) must not make the
    /// scan quadratic: 512 KB of them parse in well under a second.
    func testUnclosedTagsDoNotBlowUpTheScan() {
        for opener in ["<meta ", "<title ", "<meta charset=x <meta "] {
            let page = Data(String(repeating: opener, count: 512 * 1_024 / opener.count).utf8)
            let started = Date()
            XCTAssertNil(ChatLinkPreviews.parse(page, pageURL: Self.pageURL))
            XCTAssertLessThan(Date().timeIntervalSince(started), 1, opener)
        }
    }

    func testCharsetFromTheServerOrTheMetaTagElseUTF8() throws {
        let latin = try XCTUnwrap("<title>Perché</title>".data(using: .isoLatin1))
        XCTAssertEqual(ChatLinkPreviews.parse(latin, pageURL: Self.pageURL, charset: "iso-8859-1")?.title, "Perché")
        let tagged = try XCTUnwrap("<meta charset=\"ISO-8859-1\"><title>Perché</title>".data(using: .isoLatin1))
        XCTAssertEqual(ChatLinkPreviews.parse(tagged, pageURL: Self.pageURL)?.title, "Perché")
        XCTAssertEqual(ChatLinkPreviews.parse(Data("<title>Perché</title>".utf8), pageURL: Self.pageURL)?.title,
                       "Perché")
        XCTAssertEqual(ChatLinkPreviews.parse(Data("<title>Perché</title>".utf8), pageURL: Self.pageURL,
                                              charset: "no-such-charset")?.title, "Perché")
    }

    // MARK: - Fetch (real URLSession, stub protocol)

    private func streaming(timeout: TimeInterval = 5) -> (RemoteImageTransport, URLSession) {
        let config = RemoteImageSession.configuration(requestTimeout: timeout, resourceTimeout: timeout)
        config.protocolClasses = [RemoteStubProtocol.self]
        let session = RemoteImageSession.makeSession(configuration: config)
        return (.streaming(session: session, resolve: RemoteImageFetchTests.publicResolver), session)
    }

    func testFetchReadsThePageAndItsImageWithoutCookies() async throws {
        let image = "https://news.example.com/cover.png"
        RemoteStubProtocol.state.reset([
            Self.page: .init(status: 200, headers: ["Content-Type": "text/html; charset=utf-8"],
                             body: Self.html("<meta property=\"og:title\" content=\"Story\"><meta property=\"og:image\" content=\"/cover.png\">")),
            image: .init(status: 200, headers: ["Content-Type": "image/png"],
                         body: RemoteImageFetchTests.image(width: 400, height: 300)),
        ])
        let (transport, session) = streaming()
        defer { session.finishTasksAndInvalidate() }
        let preview = try await ChatLinkPreviews.fetch(Self.page, transport: transport)
        XCTAssertEqual(preview?.title, "Story")
        XCTAssertNil(preview?.siteName ?? nil)
        let thumb = try XCTUnwrap(preview?.image)
        let size = try XCTUnwrap(NSImage(data: thumb)?.representations.first)
        XCTAssertLessThanOrEqual(max(size.pixelsWide, size.pixelsHigh), ChatLinkPreviews.thumbnailSide, "downscaled")
        let seen = RemoteStubProtocol.state.requests
        XCTAssertEqual(seen.map { $0.url?.absoluteString }, [Self.page, image])
        XCTAssertEqual(seen.first?.value(forHTTPHeaderField: "Accept"), ChatLinkPreviews.acceptHeader)
        XCTAssertEqual(seen.last?.value(forHTTPHeaderField: "Accept"), RemoteImageFetchPolicy.acceptHeader)
        for request in seen {
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertNil(request.value(forHTTPHeaderField: "Referer"))
            XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), RemoteImageFetchPolicy.userAgent)
        }
    }

    func testARedirectKeepsTheHTMLAcceptAndIsCheckedAgain() async throws {
        let hop = "https://www.news.example.com/story"
        RemoteStubProtocol.state.reset([
            Self.page: .init(status: 301, headers: ["Location": hop], body: Data(), redirectTo: URL(string: hop)),
            hop: .init(status: 200, headers: ["Content-Type": "text/html"], body: Self.html("<title>Moved</title>")),
        ])
        let (transport, session) = streaming()
        defer { session.finishTasksAndInvalidate() }
        let preview = try await ChatLinkPreviews.fetch(Self.page, transport: transport)
        XCTAssertEqual(preview?.title, "Moved")
        XCTAssertEqual(RemoteStubProtocol.state.requests.map { $0.value(forHTTPHeaderField: "Accept") },
                       [ChatLinkPreviews.acceptHeader, ChatLinkPreviews.acceptHeader])
    }

    func testPrivateAddressesAreNeverContacted() async throws {
        let (transport, session) = streaming(timeout: 1)
        defer { session.finishTasksAndInvalidate() }
        // A name that resolves to a private address, or a literal one: no
        // request, and no preview (remembered as such).
        for refused in ["https://lan.example.com/x", "https://10.0.0.1/x"] {
            let preview = try await ChatLinkPreviews.fetch(refused, transport: transport)
            XCTAssertNil(preview, refused)
        }
        XCTAssertTrue(RemoteStubProtocol.state.requests.isEmpty)
        // A redirect to a private host, http or another port is not followed.
        for target in ["https://lan.example.com/x", "https://127.0.0.1/x", "http://news.example.com/x",
                       "https://news.example.com:8443/x"] {
            RemoteStubProtocol.state.reset([
                Self.page: .init(status: 302, headers: ["Location": target], body: Data(),
                                 redirectTo: URL(string: target)),
                target: .init(status: 200, headers: ["Content-Type": "text/html"], body: Self.html("<title>In</title>")),
            ])
            let preview = try? await ChatLinkPreviews.fetch(Self.page, transport: transport)
            XCTAssertNil(preview ?? nil, target)
            XCTAssertEqual(RemoteStubProtocol.state.requests.map { $0.url?.absoluteString }, [Self.page],
                           "no request to \(target)")
        }
    }

    func testABigStreamedPageIsCutAndNonHTMLHasNoPreview() async throws {
        let big = Self.html("<title>Big</title>", body: String(repeating: "x", count: 2 * 1_024 * 1_024))
        RemoteStubProtocol.state.reset([
            Self.page: .init(status: 200, headers: ["Content-Type": "text/html"], body: big, chunked: true),
            "https://news.example.com/file.pdf": .init(status: 200, headers: ["Content-Type": "application/pdf"],
                                                       body: Self.html("<title>Not a page</title>")),
        ])
        let (transport, session) = streaming()
        defer { session.finishTasksAndInvalidate() }
        let cut = try await ChatLinkPreviews.fetch(Self.page, transport: transport)
        XCTAssertEqual(cut?.title, "Big")
        let pdf = try await ChatLinkPreviews.fetch("https://news.example.com/file.pdf", transport: transport)
        XCTAssertNil(pdf)
        // A page that declares its length beyond the cap is cut too.
        RemoteStubProtocol.state.reset([
            Self.page: .init(status: 200, headers: ["Content-Type": "text/html", "Content-Length": "\(big.count)"],
                             body: big),
        ])
        let declared = try await ChatLinkPreviews.fetch(Self.page, transport: transport)
        XCTAssertEqual(declared?.title, "Big")
    }

    // MARK: - Cache

    /// A transport that serves one page (with a title unless `titled` is
    /// false) and counts its requests.
    private final class FakeWeb: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var titled = true
        /// Set: the page names an image, answered with this status.
        var imageStatus: Int?
        var requests: Int { lock.withLock { count } }
        var transport: RemoteImageTransport {
            RemoteImageTransport(fetch: { [self] request, _, _ in
                let (titled, imageStatus) = lock.withLock { () -> (Bool, Int?) in
                    count += 1
                    return (self.titled, self.imageStatus)
                }
                if request.url?.path == "/i.png" {
                    return (Data(), HTTPURLResponse(url: request.url!, statusCode: imageStatus ?? 404,
                                                    httpVersion: nil, headerFields: ["Content-Type": "image/png"])!)
                }
                let image = imageStatus == nil ? "" : "<meta property=\"og:image\" content=\"/i.png\">"
                let body = ChatLinkPreviewTests.html((titled ? "<title>Cached</title>" : "") + image)
                return (body, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                              headerFields: ["Content-Type": "text/html"])!)
            }, resolve: { _ in [[93, 184, 216, 34]] })
        }
    }

    private final class LinkClock {
        var now: Date
        init(_ now: Date) { self.now = now }
    }

    private func integration(_ h: Harness, web: FakeWeb, clock: LinkClock) -> ChatIntegration {
        var deps = h.chat.deps
        deps.linkTransport = web.transport
        let chat = ChatIntegration(dependencies: deps, now: { clock.now })
        chat.load(accountId: Self.account)
        return chat
    }

    func testPreviewsAreCachedUntilTheyExpireNoPreviewToo() async throws {
        let h = try Harness()
        try h.connectedAccount()
        let web = FakeWeb()
        let clock = LinkClock(Self.clock)
        let chat = integration(h, web: web, clock: clock)
        let first = await chat.linkPreview(accountId: Self.account, url: Self.page)
        XCTAssertEqual(first?.title, "Cached")
        let again = await chat.linkPreview(accountId: Self.account, url: Self.page)
        XCTAssertEqual(again, first)
        XCTAssertEqual(web.requests, 1, "the cache answered")
        // A page without a preview is remembered too.
        let other = "https://news.example.com/none"
        web.titled = false
        let none = await chat.linkPreview(accountId: Self.account, url: other)
        XCTAssertNil(none)
        let noneAgain = await chat.linkPreview(accountId: Self.account, url: other)
        XCTAssertNil(noneAgain)
        XCTAssertEqual(web.requests, 2)
        XCTAssertEqual(try h.count("googleChatLinkPreview"), 2)
        // Past the lifetime: fetched again.
        clock.now = Self.clock.addingTimeInterval(ChatLinkPreviews.lifetime + 60)
        web.titled = true
        let fresh = await chat.linkPreview(accountId: Self.account, url: other)
        XCTAssertEqual(fresh?.title, "Cached")
        XCTAssertEqual(web.requests, 3)
        // An unnormalized URL is refused before any request.
        let odd = await chat.linkPreview(accountId: Self.account, url: "https://NEWS.example.com/story#x")
        XCTAssertNil(odd)
        XCTAssertEqual(web.requests, 3)
    }

    /// An image that fails for a reason that may pass (503) saves nothing:
    /// no image-less card for a week. A refused one (404) is "no image".
    func testAnImageFailureThatMayPassStoresNothing() async throws {
        let h = try Harness()
        try h.connectedAccount()
        let web = FakeWeb()
        web.imageStatus = 503
        let chat = integration(h, web: web, clock: LinkClock(Self.clock))
        let failed = await chat.linkPreview(accountId: Self.account, url: Self.page)
        XCTAssertNil(failed)
        XCTAssertEqual(web.requests, 2, "the page and its image")
        XCTAssertEqual(try h.count("googleChatLinkPreview"), 0)
        web.imageStatus = 404
        let refused = await chat.linkPreview(accountId: Self.account, url: Self.page)
        XCTAssertEqual(refused?.title, "Cached")
        XCTAssertNil(refused?.image)
        XCTAssertEqual(try h.count("googleChatLinkPreview"), 1)
    }

    func testSettingOffMeansNoRequestAndNoCard() async throws {
        UserDefaults.standard.set(false, forKey: ChatLinkPreviews.enabledKey)
        let h = try Harness()
        try h.connectedAccount()
        let web = FakeWeb()
        let chat = integration(h, web: web, clock: LinkClock(Self.clock))
        let preview = await chat.linkPreview(accountId: Self.account, url: Self.page)
        XCTAssertNil(preview)
        XCTAssertEqual(web.requests, 0)
        XCTAssertEqual(try h.count("googleChatLinkPreview"), 0)
        // The demo's shell neither.
        let shell = ChatShell(demo: true)
        await shell.loadLinkPreview(ChatDemo.linkPage, in: ChatDemo.account + "|spaces/demoGarden")
        XCTAssertTrue(shell.linkPreviews.isEmpty)
    }

    func testChatOffMeansNoRequest() async throws {
        let h = try Harness(enabled: false)
        let web = FakeWeb()
        let chat = integration(h, web: web, clock: LinkClock(Self.clock))
        let preview = await chat.linkPreview(accountId: Self.account, url: Self.page)
        XCTAssertNil(preview)
        XCTAssertEqual(web.requests, 0)
    }

    private func store(_ h: Harness, _ url: String, at: Date, bytes: Int = 4, budget: Int = ChatLinkPreviews.budgetBytes) throws {
        try h.db.write { db in
            try ChatStore.saveLinkPreview(db, accountId: Self.account, url: url,
                                          preview: ChatLinkPreview(siteName: "s", title: "t", summary: nil,
                                                                   image: Data(count: bytes)),
                                          at: at, budget: budget)
        }
    }

    /// A cached message linking to `urls`.
    private func seedLinks(_ h: Harness, _ urls: [String]) throws {
        try h.seedSpace()
        try h.db.write { db in
            try db.execute(sql: "UPDATE googleChatMessage SET text = ?",
                           arguments: ["see " + urls.joined(separator: " and ")])
        }
    }

    func testEveryPurgeOfTheChatCacheTakesThePreviews() throws {
        let h = try Harness()
        try h.connectedAccount()
        let old = "https://news.example.com/old"
        // The message spells the link differently from its normalized key.
        try seedLinks(h, ["https://NEWS.example.com/story#top", old])
        try store(h, Self.page, at: Self.clock)
        try store(h, old, at: Self.clock.addingTimeInterval(-ChatLinkPreviews.lifetime - 60))
        try store(h, "https://news.example.com/unlinked", at: Self.clock)
        try h.db.write { try ChatStore.purge($0, now: Self.clock) }
        XCTAssertEqual(try h.db.read { try String.fetchAll($0, sql: "SELECT url FROM googleChatLinkPreview") },
                       [Self.page], "the hourly purge drops expired ones and those no message links to")
        // Deleted means gone: the message goes, its preview with it.
        try h.db.write { db in
            try db.execute(sql: "DELETE FROM googleChatMessage")
            try ChatStore.purge(db, now: Self.clock)
        }
        XCTAssertEqual(try h.count("googleChatLinkPreview"), 0)
        for purge: (Database) throws -> Void in [
            { try ChatStore.purgeAtLaunch($0, enabled: false, now: Self.clock) },   // Chat off
            { try ChatStore.forget($0, accountId: Self.account) },                  // disconnect
            { try ChatStore.wipe($0, accountId: Self.account) },                    // Google refused
            { _ = try Account.deleteOne($0, key: Self.account) },                   // account removed
        ] {
            let again = try Harness()
            try again.connectedAccount()
            try store(again, Self.page, at: Self.clock)
            try again.db.write { try purge($0) }
            XCTAssertEqual(try again.count("googleChatLinkPreview"), 0)
        }
        // Not stored for an account that is not connected.
        let none = try Harness()
        try store(none, Self.page, at: Self.clock)
        XCTAssertEqual(try none.count("googleChatLinkPreview"), 0)
    }

    func testTheBudgetDropsTheOldestFirst() throws {
        let h = try Harness()
        try h.connectedAccount()
        let budget = 200
        try store(h, "https://a.example.com/", at: Self.clock, bytes: 100, budget: budget)
        try store(h, "https://b.example.com/", at: Self.clock.addingTimeInterval(1), bytes: 100, budget: budget)
        XCTAssertEqual(try h.db.read { try String.fetchAll($0, sql: "SELECT url FROM googleChatLinkPreview") },
                       ["https://b.example.com/"])
    }

    // MARK: - Demo

    func testTheDemoLinkHasACardFromItsFakeSite() async throws {
        let shell = ChatShell(demo: true)
        let id = ChatDemo.account + "|spaces/demoGarden"
        let message = try XCTUnwrap(shell.messages[id]?.first { $0.id == "g3" })
        let url = try XCTUnwrap(ChatLinkPreviews.link(in: ChatMarkup.parse(message.text, syntax: .chat),
                                                      richLinks: message.richLinks))
        XCTAssertEqual(url, ChatDemo.linkPage)
        await shell.loadLinkPreview(url, in: id)
        let shown = try XCTUnwrap(shell.linkPreviews[ChatShell.linkPreviewKey(accountId: ChatDemo.account, url: url)])
        XCTAssertEqual(shown.preview.title, "Lake Loop & Ridge Trail")
        XCTAssertEqual(shown.preview.siteName, "Example Trails")
        XCTAssertNotNil(shown.image, "the relative og:image was fetched from the fake")
        // Another demo link: the fake answers 404, no card.
        await shell.loadLinkPreview("https://travel.example.com/trip_2027/tickets", in: id)
        XCTAssertEqual(shell.linkPreviews.count, 1)
    }

    func testLinkPreviewCodeHasNoLogging() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Sources/DreaMail/Chat/ChatLinkPreviews.swift"),
                                encoding: .utf8)
        for forbidden in ["NSLog", "os_log", "Logger(", "print(", "DiagnosticLog", "PerfMetrics"] {
            XCTAssertFalse(source.contains(forbidden), forbidden)
        }
    }
}
