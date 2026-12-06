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
    /// The read-write read state: marking read (`updateSpaceReadState`);
    /// it also allows reading, so a grant with it counts unread.
    static let readState = prefix + "chat.users.readstate"
    /// spaces.messages.list: "View messages and reactions in Chat."
    /// Restricted, as `gmail.modify`.
    static let messagesReadOnly = prefix + "chat.messages.readonly"
    /// spaces.members.list: "View members in Chat conversations."
    /// Sensitive. A DM has no name of its own on a personal account
    /// (§6.4): it takes its other member's.
    static let membershipsReadOnly = prefix + "chat.memberships.readonly"
    /// spaces.messages.create: sending only. Sensitive (DEC-141).
    static let messagesCreate = prefix + "chat.messages.create"
    /// spaces.messages.patch and .delete with user authentication: Google
    /// names no narrower scope. Restricted. Only the user's own messages
    /// are edited or deleted here (DEC-154).
    static let messages = prefix + "chat.messages"
    /// spaces.messages.reactions.*: reading, adding and removing
    /// reactions. Sensitive. Asked now for the reactions PR,
    /// so the owner consents once (DEC-141).
    static let messagesReactions = prefix + "chat.messages.reactions"

    /// What PR 1 asked for: list and count only. A grant with no more
    /// than this must be given again (`ChatGrant.canReadMessages`).
    static let connect = [spacesReadOnly, readStateReadOnly]

    /// What the read-only Chat (PR 3) asks for: the conversations, their
    /// messages, the members that name a DM, and the read state, read and
    /// marked.
    static let read = [spacesReadOnly, messagesReadOnly, membershipsReadOnly, readState]

    /// What the consent asks for since sending (DEC-141): reading, plus
    /// sending and reactions, and since DEC-154 editing and deleting the
    /// user's own messages. A grant from before lacks some of them and
    /// keeps reading; Settings asks to reconnect (installed apps cannot
    /// extend a grant).
    static let consent = read + [messagesCreate, messagesReactions, messages]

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

    /// getSpaceReadState. Without it unread is guessed from the
    /// conversation's last activity.
    var canReadReadState: Bool {
        !scopes.isDisjoint(with: [ChatScope.readStateReadOnly, ChatScope.readState])
    }

    /// spaces.messages.list. Without it there is no Chat to show (§7): a
    /// grant from PR 1 (`ChatScope.connect`) must be given again.
    var canReadMessages: Bool { scopes.contains(ChatScope.messagesReadOnly) }

    /// spaces.members.list: names of DMs and unnamed group chats.
    var canReadMembers: Bool { scopes.contains(ChatScope.membershipsReadOnly) }

    /// updateSpaceReadState. Without it a conversation is marked read on
    /// this Mac only (§7).
    var canMarkRead: Bool { scopes.contains(ChatScope.readState) }

    /// spaces.messages.create.
    var canSend: Bool { scopes.contains(ChatScope.messagesCreate) }

    /// spaces.messages.patch and .delete, of the user's own messages.
    var canEditOwn: Bool { scopes.contains(ChatScope.messages) }

    /// spaces.messages.reactions create and delete.
    var canReact: Bool { scopes.contains(ChatScope.messagesReactions) }

    /// spaces.messages.reactions.list: who reacted. Either scope covers it.
    var canReadReactions: Bool { canReact || canReadMessages }

    /// Granted before sending, reactions or editing (or unticked): reading
    /// works, a new consent gives the rest.
    var lacksWriteScopes: Bool {
        !scopes.isSuperset(of: [ChatScope.messagesCreate, ChatScope.messagesReactions, ChatScope.messages])
    }
}

/// Who the Chat consent was given by: the address, checked against the
/// account, and Google's account id. Chat names people `users/{id}` with
/// the same id (`users/123` is `people/123`, §5.2), so the id tells the
/// user's own messages and DM membership apart.
struct ChatSignedInUser: Equatable, Sendable {
    var email: String
    var id: String?

    /// `users/{id}`, or nil without an id of digits only.
    var chatUserName: String? {
        guard let id, !id.isEmpty, id.count <= 64, id.allSatisfy(\.isASCII), id.allSatisfy(\.isNumber)
        else { return nil }
        return "users/" + id
    }
}

/// A Chat consent that was accepted: what it grants, and whose it is.
struct ChatConnection: Equatable, Sendable {
    var grant: ChatGrant
    /// `users/{id}` of the account, when Google named it.
    var userName: String?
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
        var signedInUser: @Sendable (_ accessToken: String) async throws -> ChatSignedInUser
        var saveRefreshToken: @Sendable (_ token: String, _ accountId: String) throws -> Void
    }

    /// Asks Google for Chat access for one personal account, on an explicit
    /// user action only. Refuses with the switch off, or for an account
    /// that is not personal, before anything runs. The token is kept only
    /// when it belongs to `accountId` and allows listing conversations and
    /// reading their messages (§7: without them there is no Chat).
    static func request(accountId: String,
                        enabled: Bool = ChatFeatures.isEnabled,
                        steps: Steps) async throws -> ChatConnection {
        guard enabled else { throw ChatError.switchedOff }
        guard ChatFeatures.isOffered(accountId: accountId) else { throw ChatError.notOffered }
        let tokens = try await steps.authorize(ChatScope.consent + [ChatScope.identity], accountId)
        let user = try await steps.signedInUser(tokens.accessToken)
        guard user.email.caseInsensitiveCompare(accountId) == .orderedSame else {
            throw ChatError.wrongAccount
        }
        let grant = ChatGrant(grantedScopeField: tokens.grantedScopes)
        guard grant.canListSpaces, grant.canReadMessages else { throw ChatError.notGranted }
        try steps.saveRefreshToken(tokens.refreshToken, accountId)
        return ChatConnection(grant: grant, userName: user.chatUserName)
    }

    /// The user in a userinfo response, only from a 200 that names an
    /// address.
    static func user(fromUserInfo data: Data, response: URLResponse) throws -> ChatSignedInUser {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw status == 401 ? ChatError.notGranted
                                : ChatError.http(status, reason: CalendarError.reason(in: data))
        }
        guard let info = try? GoogleUserInfo.decode(data), let email = info.email, !email.isEmpty else {
            throw ChatError.badResponse
        }
        return ChatSignedInUser(email: email, id: info.id)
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
        signedInUser: { access in
            var req = URLRequest(url: URL(string: "https://www.googleapis.com/oauth2/v2/userinfo")!)
            req.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await GoogleHTTP.session.data(for: req)
            return try ChatAuthorization.user(fromUserInfo: data, response: response)
        },
        saveRefreshToken: { token, accountId in
            try Keychain.set(token, forKey: ChatAuthorization.keychainKey(accountId: accountId))
        })
}
