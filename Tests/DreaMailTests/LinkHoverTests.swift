import XCTest
@testable import DreaMail

final class LinkHoverTests: XCTestCase {
    func testAnEmptyUrlIsNoLink() {
        XCTAssertNil(LinkHoverLabel.parse(""))
    }

    func testAHttpsLinkShowsHostAndRest() {
        let label = LinkHoverLabel.parse("https://www.example.com/a/b?x=1#top")
        XCTAssertEqual(label?.prefix, "")
        XCTAssertEqual(label?.host, "www.example.com")
        XCTAssertEqual(label?.rest, "/a/b?x=1#top")
    }

    func testPlainHttpKeepsItsSchemeAndPort() {
        let label = LinkHoverLabel.parse("http://Example.com:8080/x")
        XCTAssertEqual(label?.prefix, "http://")
        XCTAssertEqual(label?.host, "example.com")
        XCTAssertEqual(label?.rest, ":8080/x")
    }

    func testUserInfoTrickShowsTheRealHost() {
        let label = LinkHoverLabel.parse("https://yourbank.com@evil.test/login")
        XCTAssertEqual(label?.host, "evil.test")
        XCTAssertEqual(label?.rest, "/login")
        XCTAssertFalse(label?.rest.contains("yourbank") ?? true)
    }

    func testMixedScriptHostIsPunycode() {
        // Cyrillic "а" then Latin "pple".
        XCTAssertEqual(LinkHoverLabel.displayHost("\u{0430}pple.com"), "xn--pple-43d.com")
        // Already punycode (what WebKit reports) stays as is.
        XCTAssertEqual(LinkHoverLabel.parse("https://xn--pple-43d.com/")?.host, "xn--pple-43d.com")
    }

    func testSingleScriptIdnStaysReadable() {
        XCTAssertEqual(LinkHoverLabel.displayHost("m\u{00FC}nchen.de"), "m\u{00FC}nchen.de")
        XCTAssertEqual(LinkHoverLabel.displayHost("\u{043F}\u{0440}\u{0438}\u{043C}\u{0435}\u{0440}.\u{0440}\u{0444}"),
                       "\u{043F}\u{0440}\u{0438}\u{043C}\u{0435}\u{0440}.\u{0440}\u{0444}")
    }

    func testMailtoShowsTheAddress() {
        let label = LinkHoverLabel.parse("mailto:jane.doe@example.com?subject=Hi")
        XCTAssertEqual(label?.host, "jane.doe@example.com")
        XCTAssertEqual(label?.rest, "")
    }

    func testALongPathIsTruncatedInTheMiddle() {
        let path = "/" + String(repeating: "a", count: 300) + "END"
        let label = LinkHoverLabel.parse("https://example.com" + path)
        XCTAssertEqual(label?.host, "example.com")
        XCTAssertEqual(label?.rest.count, LinkHoverLabel.maxRest)
        XCTAssertTrue(label?.rest.contains("…") ?? false)
        XCTAssertTrue(label?.rest.hasSuffix("END") ?? false)
        XCTAssertTrue(label?.rest.hasPrefix("/aaa") ?? false)
    }

    func testALongHostKeepsItsEnd() {
        let host = "paypal.com." + String(repeating: "x", count: 100) + ".example-evil.com"
        let label = LinkHoverLabel.parse("https://\(host)/p")
        XCTAssertEqual(label?.host.count, LinkHoverLabel.maxHost + 1)
        XCTAssertTrue(label?.host.hasPrefix("…") ?? false)
        XCTAssertTrue(label?.host.hasSuffix(".example-evil.com") ?? false)
    }

    func testOtherSchemesAreShownAsWrittenWithNoHost() {
        for raw in ["javascript:alert(1)", "data:text/html,<b>x</b>", "file:///etc/hosts"] {
            let label = LinkHoverLabel.parse(raw)
            XCTAssertEqual(label?.host, "", raw)
            XCTAssertEqual(label?.prefix, "", raw)
            XCTAssertEqual(label?.rest, raw, raw)
        }
    }

    func testControlAndBidiCharactersAreDropped() {
        let label = LinkHoverLabel.parse("https://example.com/a\u{202E}b\u{0007}c")
        XCTAssertEqual(label?.rest, "/abc")
    }
}
