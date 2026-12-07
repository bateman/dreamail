import XCTest

final class LLMTokensTests: XCTestCase {
    func testCompactCount() {
        XCTAssertEqual(LLMTokens.compactCount(999), "999")
        XCTAssertEqual(LLMTokens.compactCount(1200), "1.2k")
        XCTAssertEqual(LLMTokens.compactCount(2_000_000), "2.0M")
        XCTAssertEqual(LLMTokens.compactCount(1_500_000), "1.5M")
    }

    /// Tokens only, for every provider: no dollar estimate.
    func testLabelShowsTokensWithoutDollars() {
        let label = LLMTokens.label(LLMUsage(promptTokens: 1200, completionTokens: 300))
        XCTAssertEqual(label, "1.2k in · 300 out")
        XCTAssertNil(LLMTokens.label(nil))
    }
}
