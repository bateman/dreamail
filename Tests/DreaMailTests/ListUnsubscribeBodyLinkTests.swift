import XCTest

/// Gmail's fallback: bulk mail with no usable `List-Unsubscribe` gets the
/// one unsubscribe link of its HTML body, opened in the browser.
final class ListUnsubscribeBodyLinkTests: XCTestCase {

    private let footer = #"<p>Thanks for reading.</p><a href="https://news.example.net/unsubscribe/abc?u=1&amp;l=2">Unsubscribe</a>"#

    // MARK: - offer(from:)

    func testHeaderWinsOverBody() {
        var msg = bulkMessage(html: footer)
        msg.listUnsubscribe = "<https://list.example.com/u>"
        XCTAssertEqual(
            ListUnsubscribe.offer(from: msg)?.preferredAction,
            .open(URL(string: "https://list.example.com/u")!))
    }

    func testNoHeaderBulkOneLinkOffersBodyLink() {
        let action = ListUnsubscribe.offer(from: bulkMessage(html: footer))?.preferredAction
        XCTAssertEqual(
            action,
            .bodyLink(URL(string: "https://news.example.net/unsubscribe/abc?u=1&l=2")!))
    }

    func testPrecedenceListAndCategoryCountAsBulk() {
        var list = bulkMessage(html: footer)
        list.precedence = " List "
        XCTAssertNotNil(ListUnsubscribe.offer(from: list))

        var category = bulkMessage(html: footer)
        category.precedence = ""
        category.labelIds = "INBOX CATEGORY_UPDATES UNREAD"
        XCTAssertNotNil(ListUnsubscribe.offer(from: category))
    }

    func testNotBulkGetsNothing() {
        var msg = bulkMessage(html: footer)
        msg.precedence = ""
        msg.labelIds = "INBOX CATEGORY_PERSONAL"
        XCTAssertNil(ListUnsubscribe.offer(from: msg))
    }

    func testHeadersNotRecordedGetsNothing() {
        var msg = bulkMessage(html: footer)
        msg.listUnsubscribe = nil
        XCTAssertNil(ListUnsubscribe.offer(from: msg))
    }

    func testNoBodyGetsNothing() {
        XCTAssertNil(ListUnsubscribe.offer(from: bulkMessage(html: nil)))
    }

    // MARK: - bodyLink(inHTML:)

    func testTwoDifferentLinksGiveNone() {
        let html = #"""
            <a href="https://news.example.net/unsubscribe/a">Unsubscribe</a>
            <a href="https://news.example.net/unsubscribe/b">unsubscribe</a>
            """#
        XCTAssertNil(ListUnsubscribe.bodyLink(inHTML: html))
    }

    func testSameLinkTwiceAfterNormalisationIsOne() {
        let html = #"""
            <a href="https://NEWS.example.net/unsubscribe/a#top">Unsubscribe</a>
            <a class="x" href='https://news.example.net/unsubscribe/a'> <span>UNSUBSCRIBE</span> </a>
            """#
        XCTAssertEqual(
            ListUnsubscribe.bodyLink(inHTML: html),
            URL(string: "https://news.example.net/unsubscribe/a"))
    }

    func testUnsafeLinksGiveNone() {
        let hrefs = [
            "http://news.example.net/unsubscribe",
            "javascript:alert(1)",
            "data:text/html,unsubscribe",
            "mailto:leave@news.example.net",
            "https://192.0.2.10/unsubscribe",
            "https://[2001:db8::1]/unsubscribe",
            "https://3221225994/unsubscribe",
            "https://user:pass@news.example.net/unsubscribe",
            "https://user@news.example.net/unsubscribe",
            "https://localhost/unsubscribe",
            "https://%D0%B0pple.example/unsubscribe",
            "https://news.example.net/" + String(repeating: "a", count: 2100),
            "/unsubscribe",
        ]
        for href in hrefs {
            let html = "<a href=\"\(href)\">Unsubscribe</a>"
            XCTAssertNil(ListUnsubscribe.bodyLink(inHTML: html), href)
        }
    }

    func testOtherLinkTextIsIgnored() {
        let html = #"""
            <a href="https://news.example.net/read">Read online</a>
            <a href="https://news.example.net/unsubscribe/a">here</a>
            <a href="https://news.example.net/prefs">Manage preferences</a>
            """#
        XCTAssertNil(ListUnsubscribe.bodyLink(inHTML: html))
    }

    func testItalianPhrases() {
        for text in ["Annulla iscrizione", "Disiscriviti", "cancella l&#39;iscrizione"] {
            let html = "<a href=\"https://news.example.net/u/1\">\(text)</a>"
            XCTAssertEqual(
                ListUnsubscribe.bodyLink(inHTML: html),
                URL(string: "https://news.example.net/u/1"), text)
        }
    }

    func testLinkOnAnotherDomainIsAllowedAndNamedInConfirmation() {
        // Sender is news@example.com; the link goes to an ESP's domain.
        let html = #"<a href="https://esp.example.org/unsubscribe?id=9">Click here to unsubscribe.</a>"#
        let msg = bulkMessage(html: html)
        guard let action = ListUnsubscribe.offer(from: msg)?.preferredAction else {
            return XCTFail("expected a body link")
        }
        XCTAssertEqual(action, .bodyLink(URL(string: "https://esp.example.org/unsubscribe?id=9")!))
        let detail = ListUnsubscribe.confirmationDetail(for: action)
        XCTAssertTrue(detail.contains("esp.example.org"), detail)
        XCTAssertTrue(detail.contains("no unsubscribe header"), detail)
    }

    func testOnlyTheTailOfAHugeBodyIsScanned() {
        let filler = String(repeating: "<p>lorem ipsum</p>", count: 30_000)
        let early = #"<a href="https://news.example.net/unsubscribe/early">Unsubscribe</a>"#
        XCTAssertNil(ListUnsubscribe.bodyLink(inHTML: early + filler))
        XCTAssertEqual(
            ListUnsubscribe.bodyLink(inHTML: filler + footer),
            URL(string: "https://news.example.net/unsubscribe/abc?u=1&l=2"))
    }

    func testCraftedBodiesStayCheap() {
        let start = Date()
        for html in [
            String(repeating: "<a href=\"https://x.example\">", count: 20_000),
            String(repeating: "<a ", count: 87_000),
            String(repeating: "<a>", count: 87_000),
        ] {
            XCTAssertNil(ListUnsubscribe.bodyLink(inHTML: html))
        }
        // Linear scan: a backtracking regex took seconds on these.
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.0)
    }

    func testAnchorScanSkipsOtherTagsAndOddClosers() {
        let html = #"<abbr>Unsubscribe</abbr><area href="https://a.example/u">"#
            + #"<A HREF="https://news.example.net/u">Unsubscribe</A >"#
        XCTAssertEqual(
            ListUnsubscribe.anchors(in: html).map(\.inner), ["Unsubscribe"])
        XCTAssertEqual(
            ListUnsubscribe.bodyLink(inHTML: html), URL(string: "https://news.example.net/u"))
    }

    // MARK: - Header refresh

    func testNeedsHeaderRefresh() {
        var msg = bulkMessage(html: nil)
        msg.listUnsubscribe = nil
        XCTAssertTrue(ListUnsubscribe.needsHeaderRefresh(msg))

        // Old personal mail without a body link: no fetch.
        msg.listUnsubscribe = ""
        msg.precedence = nil
        msg.labelIds = "INBOX"
        XCTAssertFalse(ListUnsubscribe.needsHeaderRefresh(msg))

        msg.id = "a:refresh"
        msg.bodyHTML = footer
        XCTAssertTrue(ListUnsubscribe.needsHeaderRefresh(msg))

        msg.labelIds = "INBOX CATEGORY_PROMOTIONS"
        XCTAssertFalse(ListUnsubscribe.needsHeaderRefresh(msg))

        msg.labelIds = "INBOX"
        msg.precedence = ""
        XCTAssertFalse(ListUnsubscribe.needsHeaderRefresh(msg))

        msg.precedence = nil
        msg.listUnsubscribe = "<https://list.example.com/u>"
        XCTAssertFalse(ListUnsubscribe.needsHeaderRefresh(msg))
    }

    private func bulkMessage(html: String?) -> Message {
        var msg = Message(
            id: "a:m1", accountId: "a", gmailId: "m1", threadId: "a:t1",
            fromHeader: "News <news@example.com>", toHeader: "a",
            ccHeader: "", subject: "weekly", date: Date(), snippet: "",
            bodyText: "", bodyHTML: html, messageIdHeader: "",
            referencesHeader: "", labelIds: "INBOX", isUnread: false,
            hasAttachment: false)
        msg.listUnsubscribe = ""
        msg.listUnsubscribePost = ""
        msg.precedence = "bulk"
        return msg
    }
}
