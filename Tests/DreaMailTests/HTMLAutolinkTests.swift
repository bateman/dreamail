import AppKit
import WebKit
import XCTest

/// Bare URLs and addresses in an HTML body become links, as in Gmail
/// (`HTMLAutolink`, detection by `PlainTextLinks`).
@MainActor
final class HTMLAutolinkTests: XCTestCase {

    // MARK: Detection shared with the plain-text body

    private func linkedText(_ text: String) -> [String] {
        let ns = text as NSString
        return PlainTextLinks.links(in: text).map { ns.substring(with: $0.range) }
    }

    private func urls(_ text: String) -> [String] {
        PlainTextLinks.links(in: text).map(\.url.absoluteString)
    }

    func testInvitationTextLinksURLAndAddress() {
        let text = "Accept or decline this invitation: "
            + "https://reviews.example.com/review-invitation/6f1c2a9e-0b7d-4c3e-9a51-2d8f7e4b1c00. "
            + "Contact editor@example.com if you need assistance."
        XCTAssertEqual(urls(text), [
            "https://reviews.example.com/review-invitation/6f1c2a9e-0b7d-4c3e-9a51-2d8f7e4b1c00",
            "mailto:editor@example.com",
        ])
    }

    func testBareWWWHostOpensOverHTTP() {
        XCTAssertEqual(urls("See www.example.com/a?b=1#c, then go."),
                       ["http://www.example.com/a?b=1#c"])
        XCTAssertEqual(linkedText("(www.example.org/wiki/A_(b))."), ["www.example.org/wiki/A_(b)"])
        XCTAssertEqual(urls("WWW.Example.COM"), ["http://WWW.Example.COM"])
        // Not a host, or part of a longer token.
        XCTAssertEqual(urls("www. and www.x and www.readme.md and x.www.example.com"), [])
        XCTAssertEqual(urls("a@www.example.com"), ["mailto:a@www.example.com"])
        // User info before the host: an address, never a web link to the
        // host after the `@`.
        XCTAssertEqual(urls("www.bank.com@other.com/login"), ["mailto:www.bank.com@other.com"])
        XCTAssertEqual(urls("www.example.com/u@x"), ["http://www.example.com/u@x"])
        // Inside a full URL: one link only.
        XCTAssertEqual(urls("https://www.example.com/x"), ["https://www.example.com/x"])
    }

    func testTrailingPunctuationAndBrackets() {
        XCTAssertEqual(linkedText("go to https://a.com/x?q=1&r=2#frag]."), ["https://a.com/x?q=1&r=2#frag"])
        XCTAssertEqual(linkedText("“https://a.com/x” and «https://b.com/y»"), ["https://a.com/x", "https://b.com/y"])
        XCTAssertEqual(linkedText("'https://a.com/x', \"https://b.com/y\"."),
                       ["https://a.com/x", "https://b.com/y"])
        XCTAssertEqual(linkedText("(https://a.com/f_(x))"), ["https://a.com/f_(x)"])
    }

    func testOnlyAllowedSchemes() {
        XCTAssertEqual(urls("javascript:alert(document.cookie) data:text/html,<b> file:///etc/hosts"), [])
        XCTAssertEqual(urls("JaVaScRiPt://www.example.com/%0Aalert(1)"), [])
    }

    // MARK: Reply to the script

    func testReplyIsRangesAndHrefsPerText() {
        let reply = HTMLAutolink.reply(for: ["no link", "mail a@b.com or https://c.com.", 42, "www.example.com"])
        XCTAssertEqual(reply.count, 4)
        XCTAssertTrue(reply[0].isEmpty)
        XCTAssertEqual(reply[1].count, 2)
        XCTAssertEqual(reply[1][0][0] as? Int, 5)
        XCTAssertEqual(reply[1][0][1] as? Int, 7)
        XCTAssertEqual(reply[1][0][2] as? String, "mailto:a@b.com")
        XCTAssertEqual(reply[1][1][2] as? String, "https://c.com")
        XCTAssertTrue(reply[2].isEmpty, "a non-string gets no links")
        XCTAssertEqual(reply[3].first?[2] as? String, "http://www.example.com")
        XCTAssertTrue(HTMLAutolink.reply(for: "not an array").isEmpty)
        XCTAssertTrue(HTMLAutolink.reply(for: ["d": 1]).isEmpty)
    }

    func testRangesAreUTF16Offsets() {
        let reply = HTMLAutolink.reply(for: ["👋🏽 é https://a.com"])
        // JavaScript string indices are UTF-16 units, as NSRange.
        XCTAssertEqual(reply[0].first?[0] as? Int, ("👋🏽 é " as NSString).length)
    }

    func testBudgetsCoverTheWholeDocument() {
        let big = String(repeating: "x", count: PlainTextLinks.maxScanLength - 10)
        let found = HTMLAutolink.links(inTexts: ["https://a.com", big, "https://late.com"])
        XCTAssertEqual(found.map(\.count), [1, 0, 0], "texts past the scan budget get no links")

        let many = Array(repeating: "https://a.com https://b.com", count: PlainTextLinks.maxLinks)
        let total = HTMLAutolink.links(inTexts: many).reduce(0) { $0 + $1.count }
        XCTAssertEqual(total, PlainTextLinks.maxLinks)

        let nodes = Array(repeating: "https://a.com", count: HTMLAutolink.maxNodes + 10)
        XCTAssertEqual(HTMLAutolink.reply(for: nodes).count, HTMLAutolink.maxNodes)
    }

    func testHugeTextStaysFast() {
        // Long runs that almost match: no catastrophic backtracking.
        let hostile = String(repeating: "www.a", count: 20_000)
            + String(repeating: "a.", count: 20_000) + "@"
            + String(repeating: "(", count: 20_000)
        let start = Date()
        // Each on its own, so both are scanned (one budget per text).
        _ = PlainTextLinks.links(in: hostile)
        _ = PlainTextLinks.links(in: String(repeating: "https://a.com/(", count: 5_000) + ")")
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }

    // MARK: In WebKit, with the reading pane's configuration

    private func wait(seconds: TimeInterval = 10, until condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition(), Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    private func evaluate(_ webView: WKWebView, _ js: String) async -> Any? {
        await withCheckedContinuation { (done: CheckedContinuation<Any?, Never>) in
            webView.evaluateJavaScript(js) { result, _ in done.resume(returning: result) }
        }
    }

    /// The links of `html` once rendered, as `[text, href]`, in document order.
    private func renderedLinks(_ html: String) async throws -> [[String]] {
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 700, height: 900),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 640, height: 400),
                                configuration: HTMLWebViewPool.makeConfiguration())
        window.contentView?.addSubview(webView)
        defer { webView.removeFromSuperview() }
        let document = HTMLBodyDocument.assemble(
            html: html, cspMeta: HTMLBodyCSP.metaTag(allowRemoteImages: false),
            styleCSS: HTMLBodyDarkMode.injectedCSS(fontScale: 1))
        webView.loadHTMLString(document, baseURL: nil)
        try await wait { !webView.isLoading }
        let js = "JSON.stringify(Array.from(document.querySelectorAll('a'))"
            + ".map(function(a){return [a.textContent, a.getAttribute('href')];}))"
        var links: [[String]] = []
        // The links arrive with the host's reply, after the load.
        let deadline = Date().addingTimeInterval(5)
        repeat {
            try await Task.sleep(nanoseconds: 50_000_000)
            if let json = await evaluate(webView, js) as? String,
               let data = json.data(using: .utf8),
               let parsed = try? JSONSerialization.jsonObject(with: data) as? [[String]] {
                links = parsed
            }
        } while links.count < 2 && Date() < deadline
        return links
    }

    func testBareURLsInTextBecomeLinks() async throws {
        let links = try await renderedLinks("""
            <p>Accept or decline this invitation: \
            https://reviews.example.com/review-invitation/6f1c2a9e?a=1&amp;b=2.</p>
            <p>Contact <b>editor@example.com</b> if you need assistance, or see www.example.com.</p>
            <pre>Log: https://ci.example.com/run/7</pre>
            """)
        XCTAssertEqual(links, [
            ["https://reviews.example.com/review-invitation/6f1c2a9e?a=1&b=2",
             "https://reviews.example.com/review-invitation/6f1c2a9e?a=1&b=2"],
            ["editor@example.com", "mailto:editor@example.com"],
            ["www.example.com", "http://www.example.com"],
            ["https://ci.example.com/run/7", "https://ci.example.com/run/7"],
        ])
    }

    func testLinksCodeScriptsAndAttributesAreLeftAlone() async throws {
        let links = try await renderedLinks("""
            <p><a href="https://real.example.com/">see https://shown.example.com/ here</a></p>
            <p><code>https://code.example.com/</code> <textarea>https://area.example.com/</textarea></p>
            <style>/* https://style.example.com/ */</style>
            <p title="https://title.example.com/" data-x="a@b.com">javascript:alert(1)</p>
            <p>tail https://tail.example.com/</p>
            """)
        XCTAssertEqual(links, [
            ["see https://shown.example.com/ here", "https://real.example.com/"],
            ["https://tail.example.com/", "https://tail.example.com/"],
        ])
    }
}
