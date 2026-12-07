import XCTest

/// The compose window shows the signature on the surface behind it, in the
/// body's colours (`HTMLBodyDarkMode`); what goes out is not touched.
final class SignaturePreviewTests: XCTestCase {
    private let signature = "<span style=\"color:#000\">Alex Rivera</span><br><a href=\"https://example.com\">example.com</a>"

    func testTheDocumentHasNoWhitePageAndFollowsTheAppearance() {
        let doc = SignaturePreviewDocument.html(signature)
        XCTAssertFalse(doc.contains("padding:6px 8px;background:#fff"))
        XCTAssertFalse(doc.contains("html{margin:0;padding:0;background:#fff}"))
        XCTAssertFalse(doc.contains("content=\"light\""), "no light-only colour scheme")
        XCTAssertTrue(doc.contains("background:transparent"))
        XCTAssertTrue(doc.contains(HTMLBodyDarkMode.injectedCSS(fontScale: 1)), "the reading pane's dark rule")
        XCTAssertTrue(doc.contains("@media (prefers-color-scheme: dark)"))
        XCTAssertTrue(doc.contains(signature), "the signature HTML is embedded as it is")
    }

    func testTheOutgoingBlockIsTheSameBytes() {
        // Golden: the display rule adds nothing to the HTML that is sent.
        let block = ComposeSignature.htmlBlock(innerHTML: signature)
        XCTAssertEqual(block, "<div class=\"gmail_signature\" data-smartmail=\"gmail_signature\">-- <br>"
            + signature + "</div>")
        XCTAssertFalse(block.contains(HTMLBodyDarkMode.fgOnDarkClass))
        XCTAssertFalse(block.contains("prefers-color-scheme"))
        // Building the display document leaves the source string alone.
        _ = SignaturePreviewDocument.html(block)
        XCTAssertEqual(block, ComposeSignature.htmlBlock(innerHTML: signature))
    }
}
