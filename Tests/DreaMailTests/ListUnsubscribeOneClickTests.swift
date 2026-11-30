import XCTest

/// RFC 8058 one-click request and the fallback when the list refuses it,
/// through the real URLSession with a stub `URLProtocol`: no real network.
final class ListUnsubscribeOneClickTests: XCTestCase {
    private let url = URL(string: "https://list.example.com/u/abc")!
    private let mailto = ListUnsubscribe.Mailto(
        address: "unsub@list.example.com", subject: "unsubscribe", body: "")

    override func setUp() {
        super.setUp()
        UnsubscribeStubProtocol.state.reset([:])
    }

    private func perform(_ target: URL) async throws {
        let config = ListUnsubscribe.sessionConfiguration()
        config.protocolClasses = [UnsubscribeStubProtocol.self]
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 5
        let session = ListUnsubscribe.makeSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        try await ListUnsubscribe.performOneClick(target, session: session)
    }

    private func performError(_ target: URL) async -> Error? {
        do {
            try await perform(target)
            return nil
        } catch {
            return error
        }
    }

    private func offer(mailto: ListUnsubscribe.Mailto?) -> ListUnsubscribe.Offer {
        .init(httpURLs: [url], mailto: mailto, allowsOneClick: true)
    }

    // MARK: Request

    func testSuccessSendsPlainOneClickPostWithoutCookiesOrCredentials() async throws {
        UnsubscribeStubProtocol.state.reset([url.absoluteString: .init(status: 200)])
        let cookie = HTTPCookie(properties: [
            .domain: "list.example.com", .path: "/", .name: "track", .value: "1",
            .secure: "TRUE",
        ])!
        HTTPCookieStorage.shared.setCookie(cookie)
        defer { HTTPCookieStorage.shared.deleteCookie(cookie) }

        try await perform(url)

        let seen = UnsubscribeStubProtocol.state.requests
        XCTAssertEqual(seen.count, 1)
        let request = try XCTUnwrap(seen.first)
        XCTAssertEqual(request.method, "POST")
        XCTAssertEqual(request.url, url)
        XCTAssertEqual(request.body, "List-Unsubscribe=One-Click")
        XCTAssertEqual(request.headers["Content-Type"], "application/x-www-form-urlencoded")
        XCTAssertEqual(request.headers["User-Agent"], ListUnsubscribe.userAgent)
        XCTAssertNil(request.headers["Cookie"])
        XCTAssertNil(request.headers["Authorization"])
    }

    func testUserAgentIsPlainAppName() throws {
        XCTAssertEqual(ListUnsubscribe.userAgent, "DreaMail")
        let req = try XCTUnwrap(ListUnsubscribe.oneClickRequest(url: url))
        XCTAssertEqual(req.value(forHTTPHeaderField: "User-Agent"), "DreaMail")
        XCTAssertFalse(req.httpShouldHandleCookies)
    }

    func testTemporaryRedirectRepostsToTheNewHTTPSURL() async throws {
        let moved = URL(string: "https://list.example.com/v2/u/abc")!
        UnsubscribeStubProtocol.state.reset([
            url.absoluteString: .init(status: 307, redirectTo: moved),
            moved.absoluteString: .init(status: 200),
        ])
        try await perform(url)
        let second = try XCTUnwrap(UnsubscribeStubProtocol.state.requests.last)
        XCTAssertEqual(second.url, moved)
        XCTAssertEqual(second.method, "POST")
        XCTAssertEqual(second.body, "List-Unsubscribe=One-Click")
    }

    func testSeeOtherRedirectGetsTheResultPage() async throws {
        let done = URL(string: "https://list.example.com/done")!
        UnsubscribeStubProtocol.state.reset([
            url.absoluteString: .init(status: 303, redirectTo: done),
            done.absoluteString: .init(status: 200),
        ])
        try await perform(url)
        let second = try XCTUnwrap(UnsubscribeStubProtocol.state.requests.last)
        XCTAssertEqual(second.url, done)
        XCTAssertEqual(second.method, "GET")
        XCTAssertEqual(second.body, "")
    }

    func testRedirectPolicy() throws {
        let next = URL(string: "https://list.example.com/next")!
        for status in [301, 302, 307, 308] {
            let req = try XCTUnwrap(ListUnsubscribe.redirectRequest(to: next, status: status, hop: 1))
            XCTAssertEqual(req.httpMethod, "POST", "status \(status)")
            XCTAssertEqual(req.value(forHTTPHeaderField: "User-Agent"), ListUnsubscribe.userAgent)
        }
        let see = try XCTUnwrap(ListUnsubscribe.redirectRequest(to: next, status: 303, hop: 1))
        XCTAssertEqual(see.httpMethod, "GET")
        XCTAssertNil(see.httpBody)
        XCTAssertNil(see.value(forHTTPHeaderField: "Content-Type"))

        XCTAssertNotNil(ListUnsubscribe.redirectRequest(
            to: next, status: 302, hop: ListUnsubscribe.maxRedirects))
        XCTAssertNil(ListUnsubscribe.redirectRequest(
            to: next, status: 302, hop: ListUnsubscribe.maxRedirects + 1))
        XCTAssertNil(ListUnsubscribe.redirectRequest(
            to: URL(string: "http://list.example.com/next")!, status: 302, hop: 1))
        XCTAssertNil(ListUnsubscribe.redirectRequest(
            to: URL(string: "https://127.0.0.1/next")!, status: 307, hop: 1))
        XCTAssertNil(ListUnsubscribe.redirectRequest(
            to: URL(string: "https://user:pw@list.example.com/next")!, status: 307, hop: 1))
        XCTAssertNil(ListUnsubscribe.redirectRequest(to: nil, status: 307, hop: 1))
    }

    // MARK: Fallback

    func testMethodNotAllowedFallsBackToMailtoThenBrowser() async throws {
        UnsubscribeStubProtocol.state.reset([url.absoluteString: .init(status: 405)])
        let outcome = await performError(url)
        let error = try XCTUnwrap(outcome)
        XCTAssertEqual(error as? ListUnsubscribe.PerformError, .httpStatus(405))
        XCTAssertEqual(
            ListUnsubscribe.fallback(afterOneClickTo: url, offer: offer(mailto: mailto), error: error),
            .mailto(mailto))
        XCTAssertEqual(
            ListUnsubscribe.fallback(afterOneClickTo: url, offer: offer(mailto: nil), error: error),
            .open(url))
    }

    func testNetworkErrorFallsBackTheSameWay() async throws {
        // No reply registered: the stub fails the load like an unreachable host.
        let outcome = await performError(url)
        let error = try XCTUnwrap(outcome)
        XCTAssertNotNil(error as? URLError)
        XCTAssertEqual(
            ListUnsubscribe.fallback(afterOneClickTo: url, offer: offer(mailto: mailto), error: error),
            .mailto(mailto))
        XCTAssertEqual(
            ListUnsubscribe.fallback(afterOneClickTo: url, offer: offer(mailto: nil), error: error),
            .open(url))
        XCTAssertEqual(
            ListUnsubscribe.fallback(afterOneClickTo: url, offer: offer(mailto: nil),
                                     error: URLError(.secureConnectionFailed)),
            .open(url))
    }

    func testSuccessNeedsNoFallback() async {
        UnsubscribeStubProtocol.state.reset([url.absoluteString: .init(status: 204)])
        let error = await performError(url)
        XCTAssertNil(error)
    }

    func testUnsafeURLIsAnErrorWithNoRouteLeft() async throws {
        let unsafe = URL(string: "https://127.0.0.1/u")!
        let outcome = await performError(unsafe)
        let error = try XCTUnwrap(outcome)
        XCTAssertEqual(error as? ListUnsubscribe.PerformError, .unsafeURL)
        XCTAssertEqual(UnsubscribeStubProtocol.state.requests.count, 0)
        XCTAssertNil(ListUnsubscribe.fallback(
            afterOneClickTo: unsafe, offer: offer(mailto: mailto), error: error))
        XCTAssertNil(ListUnsubscribe.fallback(
            afterOneClickTo: unsafe, offer: offer(mailto: nil),
            error: ListUnsubscribe.PerformError.httpStatus(405)))
        XCTAssertNil(ListUnsubscribe.fallback(
            afterOneClickTo: url, offer: offer(mailto: mailto), error: URLError(.cancelled)))
    }

    func testFallbackCopy() {
        XCTAssertEqual(
            ListUnsubscribe.fallbackNotice(for: .open(url)),
            "The list didn't accept the one-click request; opened its unsubscribe page in your browser.")
        XCTAssertEqual(
            ListUnsubscribe.fallbackNotice(for: .mailto(mailto)),
            "The list didn't accept the one-click request; sent an unsubscribe email to unsub@list.example.com instead.")
        XCTAssertTrue(
            ListUnsubscribe.confirmationDetail(for: .oneClick(url), fallbackMailto: mailto)
                .contains("unsub@list.example.com"))
        XCTAssertFalse(
            ListUnsubscribe.confirmationDetail(for: .oneClick(url)).contains("@"))
    }
}

/// Stub for the one-click tests: replies by URL, can redirect (the session
/// then decides whether to follow), and records method, headers and body.
final class UnsubscribeStubProtocol: URLProtocol {
    struct Reply {
        var status: Int
        var redirectTo: URL? = nil
    }

    struct Seen {
        var url: URL?
        var method: String
        var headers: [String: String]
        var body: String
    }

    final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var replies: [String: Reply] = [:]
        private var seen: [Seen] = []
        func reset(_ replies: [String: Reply]) {
            lock.lock()
            defer { lock.unlock() }
            self.replies = replies
            seen = []
        }
        func take(_ request: Seen) -> Reply? {
            lock.lock()
            defer { lock.unlock() }
            seen.append(request)
            return replies[request.url?.absoluteString ?? ""]
        }
        var requests: [Seen] {
            lock.lock()
            defer { lock.unlock() }
            return seen
        }
    }

    static let state = State()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let seen = Seen(url: request.url, method: request.httpMethod ?? "GET",
                        headers: request.allHTTPHeaderFields ?? [:],
                        body: Self.body(of: request))
        guard let url = request.url, let reply = Self.state.take(seen) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: reply.status,
                                       httpVersion: "HTTP/1.1", headerFields: [:])!
        if let target = reply.redirectTo {
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target),
                                redirectResponse: response)
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    /// URLSession hands a protocol the body as a stream, not `httpBody`.
    private static func body(of request: URLRequest) -> String {
        if let data = request.httpBody { return String(decoding: data, as: UTF8.self) }
        guard let stream = request.httpBodyStream else { return "" }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            guard n > 0 else { break }
            data.append(buffer, count: n)
        }
        return String(decoding: data, as: UTF8.self)
    }
}
