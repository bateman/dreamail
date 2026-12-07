import XCTest

final class LLMErrorBodyTests: XCTestCase {
    func testAnthropicShapeYieldsMessage() {
        let body = Data(#"{"type":"error","error":{"type":"invalid_request_error","message":"thinking.type: disabled is not supported"}}"#.utf8)
        XCTAssertEqual(LLMErrorBody.message(from: body), "thinking.type: disabled is not supported")
    }

    func testOllamaStringErrorYieldsMessage() {
        let body = Data(#"{"error":"model 'x' not found"}"#.utf8)
        XCTAssertEqual(LLMErrorBody.message(from: body), "model 'x' not found")
    }

    func testPlainTextFallsBackAndHTMLIsDropped() {
        XCTAssertEqual(LLMErrorBody.message(from: Data("  Bad Request\n".utf8)), "Bad Request")
        XCTAssertNil(LLMErrorBody.message(from: Data("<html><body>nope</body></html>".utf8)))
        XCTAssertNil(LLMErrorBody.message(from: Data()))
    }

    func testLongMessagesAreCapped() {
        let long = String(repeating: "a", count: 1_000)
        let body = Data(#"{"error":{"message":"\#(long)"}}"#.utf8)
        let message = LLMErrorBody.message(from: body)!
        XCTAssertEqual(message.count, LLMErrorBody.maxMessageChars + 1)
        XCTAssertTrue(message.hasSuffix("…"))
    }

    func testClientErrorDescriptionIncludesDetail() {
        XCTAssertEqual(LLMClientError.http(400, "bad field").errorDescription,
                       "The model provider returned HTTP 400: bad field")
        XCTAssertEqual(LLMClientError.http(500).errorDescription,
                       "The model provider returned HTTP 500.")
    }

    /// DEC-162: a 429 whose message is just "Error" names the cause.
    func testRateLimitAndRejectedKeyBodiesSayWhatHappened() {
        let anthropic = Data(#"{"type":"error","error":{"type":"rate_limit_error","message":"Error"}}"#.utf8)
        XCTAssertEqual(LLMErrorBody.message(from: anthropic),
                       "Rate limit reached. Wait a minute and try again, or check the plan's limits with the provider.")
        let openAI = Data(#"{"error":{"message":"Rate limit reached for gpt-5 on tokens per min.","type":"tokens","code":"rate_limit_exceeded"}}"#.utf8)
        XCTAssertEqual(LLMErrorBody.message(from: openAI),
                       "Rate limit reached. Wait a minute and try again, or check the plan's limits with the provider. Rate limit reached for gpt-5 on tokens per min.")
        let rejected = Data(#"{"type":"error","error":{"type":"authentication_error","message":""}}"#.utf8)
        XCTAssertEqual(LLMErrorBody.message(from: rejected),
                       "The provider rejected the API key. Paste a new one in Settings → AI.")
        let quota = Data(#"{"error":{"message":"Error","type":"insufficient_quota","code":"insufficient_quota"}}"#.utf8)
        XCTAssertEqual(LLMErrorBody.message(from: quota),
                       "The account has no credit or quota left. Check billing with the provider.")
        XCTAssertEqual(
            LLMClientError.http(429, LLMErrorBody.message(from: anthropic)).errorDescription,
            "The model provider returned HTTP 429: Rate limit reached. Wait a minute and try again, or check the plan's limits with the provider.")
    }

    func testErrorLineEndsWithAFullStopBeforeTheNextSentence() {
        XCTAssertEqual(LLMTaskRunner.withFullStop("The model provider returned HTTP 429: Error")
                       + " Your text is unchanged.",
                       "The model provider returned HTTP 429: Error. Your text is unchanged.")
        XCTAssertEqual(LLMTaskRunner.withFullStop("Done."), "Done.")
        XCTAssertEqual(LLMTaskRunner.withFullStop("Really?"), "Really?")
        XCTAssertEqual(LLMTaskRunner.withFullStop(""), "")
    }
}
