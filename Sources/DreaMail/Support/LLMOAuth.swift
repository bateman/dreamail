import CryptoKit
import Foundation

/// Sign in with OpenRouter: the PKCE flow OpenRouter documents for apps
/// ("let your users bring their own OpenRouter API key to your app",
/// openrouter.ai/docs/use-cases/oauth-pkce). No client id: the code
/// exchanges for an ordinary user-owned API key. Pure URL/JSON math; the
/// loopback listener and browser hand-off live in `LLMOAuthFlow`.
///
/// Claude, ChatGPT and Grok sign-ins were removed (DEC-162): they borrowed
/// the Claude Code, Codex CLI and Grok CLI client ids.
enum LLMOAuth {
    static let authorizeEndpoint = "https://openrouter.ai/auth"
    static let keyEndpoint = "https://openrouter.ai/api/v1/auth/keys"

    /// OpenRouter accepts a localhost callback on any port. The unique path
    /// is the CSRF stand-in: the flow has no OAuth `state`.
    static func redirectURI(port: UInt16, path: String) -> String {
        "http://localhost:\(port)\(path)"
    }

    struct PKCE {
        let verifier: String
        var challenge: String {
            let digest = SHA256.hash(data: Data(verifier.utf8))
            return Data(digest).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }

        static func generate() -> PKCE {
            var bytes = [UInt8](repeating: 0, count: 32)
            // If the system CSPRNG refuses, fall back to the standard library
            // generator. A weaker verifier still protects the flow; a constant
            // all-zero verifier (the old discarded-status behaviour) does not.
            if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
                var generator = SystemRandomNumberGenerator()
                bytes = (0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
            }
            let verifier = Data(bytes).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
            return PKCE(verifier: verifier)
        }
    }

    static func authorizeURL(redirectURI: String, challenge: String) -> URL {
        var components = URLComponents(string: authorizeEndpoint)!
        components.queryItems = [
            URLQueryItem(name: "callback_url", value: redirectURI),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
        ]
        return components.url!
    }

    static func keyRequestBody(code: String, verifier: String) -> [String: String] {
        ["code": code, "code_verifier": verifier, "code_challenge_method": "S256"]
    }

    /// The exchange answers `{ "key": "sk-or-..." }`.
    static func parseKey(from data: Data) throws -> String {
        struct Response: Decodable { let key: String? }
        guard let key = try JSONDecoder().decode(Response.self, from: data).key,
              !key.isEmpty else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: [], debugDescription: "key response has no key"))
        }
        return key
    }
}

/// How an OpenRouter sign-in made before DEC-162 is stored
/// (`LLMProviderStore.oauthKeychainKey`): the minted key as `accessToken`.
struct LLMOAuthTokens: Codable, Equatable, Sendable {
    var accessToken: String
    var refreshToken: String?
    var expiresAt: Date
}
