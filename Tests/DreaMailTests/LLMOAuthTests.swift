import XCTest

final class LLMOAuthTests: XCTestCase {
    func testPKCEGeneratesURLSafeVerifierAndS256Challenge() {
        let pkce = LLMOAuth.PKCE.generate()
        XCTAssertGreaterThanOrEqual(pkce.verifier.count, 43)
        XCTAssertFalse(pkce.challenge.contains("="))
        XCTAssertFalse(pkce.challenge.contains("+"))
        XCTAssertFalse(pkce.challenge.contains("/"))
        // Deterministic check against a known vector (RFC 7636 appendix B).
        let known = LLMOAuth.PKCE(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
        XCTAssertEqual(known.challenge, "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    /// OpenRouter's documented PKCE flow: no client id, no state, any
    /// localhost port, JSON key exchange.
    func testOpenRouterFlowMath() {
        XCTAssertEqual(LLMOAuth.authorizeEndpoint, "https://openrouter.ai/auth")
        XCTAssertEqual(LLMOAuth.keyEndpoint, "https://openrouter.ai/api/v1/auth/keys")

        let path = "/callback/\(UUID().uuidString)"
        let redirect = LLMOAuth.redirectURI(port: 51423, path: path)
        XCTAssertEqual(redirect, "http://localhost:51423\(path)")

        let url = LLMOAuth.authorizeURL(redirectURI: redirect, challenge: "ch4")
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        XCTAssertEqual(components.host, "openrouter.ai")
        let query = Dictionary(uniqueKeysWithValues: components.queryItems!.map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(query, ["callback_url": redirect, "code_challenge": "ch4",
                               "code_challenge_method": "S256"])

        XCTAssertEqual(LLMOAuth.keyRequestBody(code: "c0", verifier: "v1"),
                       ["code": "c0", "code_verifier": "v1", "code_challenge_method": "S256"])
    }

    func testParseKeyReadsTheMintedKey() throws {
        XCTAssertEqual(try LLMOAuth.parseKey(from: Data(#"{"key":"sk-or-v1-abc"}"#.utf8)),
                       "sk-or-v1-abc")
        XCTAssertThrowsError(try LLMOAuth.parseKey(from: Data(#"{}"#.utf8)))
        XCTAssertThrowsError(try LLMOAuth.parseKey(from: Data(#"{"key":""}"#.utf8)))
    }

    /// An OpenRouter sign-in stored before DEC-162 must still decode.
    func testStoredSignInStillDecodes() throws {
        let tokens = LLMOAuthTokens(accessToken: "sk-or-v1-abc", refreshToken: nil,
                                    expiresAt: .distantFuture)
        let data = try JSONEncoder().encode(tokens)
        XCTAssertEqual(try JSONDecoder().decode(LLMOAuthTokens.self, from: data), tokens)
    }
}
