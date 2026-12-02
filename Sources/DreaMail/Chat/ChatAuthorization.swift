import Foundation

/// Google Chat OAuth scopes (`docs/chat-analysis.md` §6.1, DEC-117).
enum ChatScope {
    static let prefix = "https://www.googleapis.com/auth/"
    /// Every Chat scope starts with this; nothing else is kept in a grant.
    static let chatPrefix = prefix + "chat."
    /// spaces.list: "View chat and spaces in Chat." Sensitive.
    static let spacesReadOnly = prefix + "chat.spaces.readonly"
    /// getSpaceReadState: "View last read time for Chat conversations."
    /// Sensitive.
    static let readStateReadOnly = prefix + "chat.users.readstate.readonly"
    /// The read-write read state DEC-117 asks for once marking read exists
    /// (PR 3); it also allows reading, so a grant with it counts unread.
    static let readState = prefix + "chat.users.readstate"

    /// What the connect-and-count step (PR 1) asks for: the narrowest scopes
    /// that list the conversations and read their read state. The later
    /// PRs widen it to DEC-117's list, with a new consent (installed apps
    /// cannot extend a grant).
    static let connect = [spacesReadOnly, readStateReadOnly]

    /// Asked for with the Chat scopes so the grant can be checked against
    /// the account it is for. Non-sensitive; already part of the Gmail
    /// sign-in.
    static let identity = prefix + "userinfo.email"
}

/// What one account's Chat grant allows. Google lets the user untick
/// scopes on the consent screen, so the grant is what the token response
/// says, not what was asked for. Only Chat scopes are kept.
struct ChatGrant: Equatable, Sendable {
    let scopes: Set<String>

    init(scopes: Set<String>) {
        self.scopes = scopes.filter { $0.hasPrefix(ChatScope.chatPrefix) }
    }

    /// The token response's space-separated `scope` field.
    init(grantedScopeField field: String?) {
        self.init(scopes: Set((field ?? "").split(whereSeparator: \.isWhitespace).map(String.init)))
    }

    /// spaces.list. Without it there is no Chat at all.
    var canListSpaces: Bool { scopes.contains(ChatScope.spacesReadOnly) }

    /// getSpaceReadState. Without it the conversations are counted, but
    /// not the unread ones.
    var canReadReadState: Bool {
        !scopes.isDisjoint(with: [ChatScope.readStateReadOnly, ChatScope.readState])
    }
}

/// The separate Chat sign-in, as the Calendar one: a second consent
/// with only the Chat scopes and its own refresh token. The Gmail sign-in
/// and its token never change.
enum ChatAuthorization {
    /// The Chat refresh token's Keychain key, next to the Gmail and
    /// Calendar ones.
    static func keychainKey(accountId: String) -> String {
        "chatRefreshToken.\(accountId)"
    }

    struct Tokens: Sendable {
        var refreshToken: String
        var accessToken: String
        /// The token response's `scope` field.
        var grantedScopes: String?
    }

    /// The steps the request takes, injected so tests run without Google,
    /// a browser or the Keychain.
    struct Steps: Sendable {
        var authorize: @Sendable (_ scopes: [String], _ loginHint: String) async throws -> Tokens
        var signedInEmail: @Sendable (_ accessToken: String) async throws -> String
        var saveRefreshToken: @Sendable (_ token: String, _ accountId: String) throws -> Void
    }

    /// Asks Google for Chat access for one personal account, on an explicit
    /// user action only. Refuses with the switch off, or for an account
    /// that is not personal, before anything runs. The token is kept only
    /// when it belongs to `accountId` and allows listing conversations.
    static func request(accountId: String,
                        enabled: Bool = ChatFeatures.isEnabled,
                        steps: Steps) async throws -> ChatGrant {
        guard enabled else { throw ChatError.switchedOff }
        guard ChatFeatures.isOffered(accountId: accountId) else { throw ChatError.notOffered }
        let tokens = try await steps.authorize(ChatScope.connect + [ChatScope.identity], accountId)
        let email = try await steps.signedInEmail(tokens.accessToken)
        guard email.caseInsensitiveCompare(accountId) == .orderedSame else {
            throw ChatError.wrongAccount
        }
        let grant = ChatGrant(grantedScopeField: tokens.grantedScopes)
        guard grant.canListSpaces else { throw ChatError.notGranted }
        try steps.saveRefreshToken(tokens.refreshToken, accountId)
        return grant
    }

    /// The address in a userinfo response, only from a 200 that names one.
    static func email(fromUserInfo data: Data, response: URLResponse) throws -> String {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw status == 401 ? ChatError.notGranted
                                : ChatError.http(status, reason: CalendarError.reason(in: data))
        }
        guard let email = (try? GoogleUserInfo.decode(data))?.email, !email.isEmpty else {
            throw ChatError.badResponse
        }
        return email
    }
}

extension ChatAuthorization.Steps {
    /// The app's steps: the loopback OAuth flow, the userinfo lookup and
    /// the Keychain.
    static let live = ChatAuthorization.Steps(
        authorize: { scopes, hint in
            let token = try await OAuthService().authorize(scopes: scopes, loginHint: hint)
            guard let refresh = token.refresh_token else {
                throw OAuthError.tokenExchangeFailed("no refresh_token returned")
            }
            return .init(refreshToken: refresh, accessToken: token.access_token,
                         grantedScopes: token.scope)
        },
        signedInEmail: { access in
            var req = URLRequest(url: URL(string: "https://www.googleapis.com/oauth2/v2/userinfo")!)
            req.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await GoogleHTTP.session.data(for: req)
            return try ChatAuthorization.email(fromUserInfo: data, response: response)
        },
        saveRefreshToken: { token, accountId in
            try Keychain.set(token, forKey: ChatAuthorization.keychainKey(accountId: accountId))
        })
}
