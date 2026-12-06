import Foundation
import os

// MARK: - Errors

enum ChatError: LocalizedError, Equatable {
    /// The build has no Chat integration (`ChatFeatures`).
    case switchedOff
    /// Not a personal Google account: Chat is not offered (DEC-116).
    case notOffered
    /// No Chat grant, or not the scope a call needs (unticked, withdrawn,
    /// revoked or expired).
    case notGranted
    /// The Chat consent was given for another Google account.
    case wrongAccount
    /// Quota or rate limit (429, or 403 with a rate-limit reason).
    case rateLimited(retryAfter: TimeInterval?)
    case keychainUnavailable(OSStatus)
    /// Any other HTTP failure: the status and Google's reason token, never
    /// the body (it can repeat names of people and spaces).
    case http(Int, reason: String?)
    case badResponse
    /// An attachment past the size this Mac downloads.
    case tooLarge

    var errorDescription: String? {
        switch self {
        case .switchedOff: return ChatFeatures.disabledMessage
        case .notOffered: return "Google Chat is available only for personal Gmail accounts."
        case .notGranted: return "Google Chat is not connected for this account."
        case .wrongAccount:
            return "Chat access was given for a different Google account. Try again and pick the same account."
        case .rateLimited: return "Google Chat asked DreaMail to slow down. Try again shortly."
        case .keychainUnavailable(let status):
            return "DreaMail couldn't read the saved Chat sign-in (Keychain error \(status))."
        case .http(403, let reason?) where CalendarError.apiNotEnabledReasons.contains(reason):
            return "Google Chat API is not enabled for this app's Google Cloud project."
        case .http(403, let reason):
            return "Google Chat isn't available for this account" + (reason.map { " (\($0))." } ?? ".")
        case .http(let code, let reason):
            return "Google Chat error \(code)" + (reason.map { " (\($0))" } ?? "")
        case .badResponse: return "Google Chat sent a response DreaMail could not read."
        case .tooLarge: return "This attachment is too large to open in DreaMail. Open it in Google Chat."
        }
    }

    /// Google refused the account or the app (a 403 that is neither a rate
    /// limit nor a missing scope): nothing is retried (§7). The Chat API
    /// switched off in the Cloud project is not a refusal: the owner can
    /// turn it on and count again.
    var isRefusal: Bool {
        if case .http(403, let reason) = self {
            return !(reason.map(CalendarError.apiNotEnabledReasons.contains) ?? false)
        }
        return false
    }

    /// Maps a non-2xx response. Pure, for the hostless tests. Reuses the
    /// Calendar client's body readers: only Google's reason token comes out.
    static func classify(status: Int, body: Data, retryAfterHeader: String?) -> ChatError {
        let reason = CalendarError.reason(in: body)
        switch status {
        case 429:
            return .rateLimited(retryAfter: CalendarError.retryAfter(retryAfterHeader))
        case 403:
            if let reason, reason.lowercased().contains("ratelimitexceeded")
                || ["quotaExceeded", "RESOURCE_EXHAUSTED", "RATE_LIMIT_EXCEEDED"].contains(reason) {
                return .rateLimited(retryAfter: CalendarError.retryAfter(retryAfterHeader))
            }
            if let reason, ["insufficientPermissions", "ACCESS_TOKEN_SCOPE_INSUFFICIENT"].contains(reason) {
                return .notGranted
            }
            return .http(403, reason: reason)
        default:
            return .http(status, reason: reason)
        }
    }
}

// MARK: - Transport

/// The one network path to the Chat API.
struct ChatTransport: Sendable {
    var data: @Sendable (URLRequest) async throws -> (Data, URLResponse)
    /// An upload (its body in `httpBody`) that reports the share sent,
    /// 0...1. Nil: through `data`, with no progress.
    var upload: (@Sendable (URLRequest, @escaping @Sendable (Double) -> Void) async throws -> (Data, URLResponse))?
        = nil

    /// The upload path when there is one, else `data`.
    func send(_ request: URLRequest, progress: @escaping @Sendable (Double) -> Void) async throws
        -> (Data, URLResponse) {
        if let upload { return try await upload(request, progress) }
        return try await data(request)
    }

    /// With `enabled` false every call throws `ChatError.switchedOff`
    /// before `base` sees the request.
    static func gated(enabled: Bool, _ base: ChatTransport) -> ChatTransport {
        ChatTransport(data: { request in
            guard enabled else { throw ChatError.switchedOff }
            return try await base.data(request)
        }, upload: { request, progress in
            guard enabled else { throw ChatError.switchedOff }
            return try await base.send(request, progress: progress)
        })
    }

    /// Google's shared ephemeral session: no disk cache, no cookies.
    /// Private: the only way to it is `live`, behind the switch.
    /// Every request carries the account's token: a redirect off Google
    /// Chat's host is refused (`ChatRedirectGuard`), never followed.
    private static let session = ChatTransport(data: {
        try await GoogleHTTP.session.data(for: $0, delegate: ChatRedirectGuard.shared)
    }, upload: { request, progress in
        var bare = request
        bare.httpBody = nil
        return try await GoogleHTTP.session.upload(for: bare, from: request.httpBody ?? Data(),
                                                   delegate: ChatUploadDelegate(progress))
    })

    /// What the app uses: the session behind the build's switch.
    static let live = gated(enabled: ChatFeatures.isEnabled, session)
}

/// Follows a redirect only to https on `chat.googleapis.com`: URLSession
/// would otherwise carry the `Authorization` header to the new host. A
/// refused redirect returns the 3xx answer, which the client treats as a
/// failure.
final class ChatRedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {
    static let shared = ChatRedirectGuard()

    static func allows(_ url: URL?) -> Bool {
        url?.scheme == "https" && url?.host == ChatClient.host && url?.port == nil && url?.user == nil
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(Self.allows(request.url) ? request : nil)
    }
}

/// `ChatRedirectGuard`'s rule, and an upload's progress in steps of 2 %
/// at least (each report reaches the main actor).
final class ChatUploadDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    private let progress: @Sendable (Double) -> Void
    private let reported = OSAllocatedUnfairLock(initialState: 0.0)

    init(_ progress: @escaping @Sendable (Double) -> Void) { self.progress = progress }

    /// Whether `share` is worth reporting, and if so remembered.
    func shouldReport(_ share: Double) -> Bool {
        reported.withLock {
            guard share - $0 >= 0.02 || (share >= 1 && $0 < 1) else { return false }
            $0 = share
            return true
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(ChatRedirectGuard.allows(request.url) ? request : nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard totalBytesExpectedToSend > 0 else { return }
        let share = min(1, Double(totalBytesSent) / Double(totalBytesExpectedToSend))
        if shouldReport(share) { progress(share) }
    }
}

// MARK: - Access tokens

/// The Chat access token of one account, from its own refresh token
/// (`ChatAuthorization.keychainKey`). Each refresh also says which scopes
/// the token grants: that is the account's grant, never assumed.
actor ChatTokenSource {
    typealias ReadRefreshToken = @Sendable (String) -> KeychainReadResult
    typealias Refresh = @Sendable (String) async throws -> TokenResponse

    private let accountId: String
    private let enabled: Bool
    private let readRefreshToken: ReadRefreshToken
    private let refresh: Refresh
    private var cache = AccessTokenCache()
    private let now: @Sendable () -> Date
    /// The grant the last accepted refresh named.
    private(set) var grant: ChatGrant?

    init(accountId: String,
         enabled: Bool = ChatFeatures.isEnabled,
         readRefreshToken: @escaping ReadRefreshToken = { Keychain.read($0) },
         refresh: @escaping Refresh = { try await OAuthService.refreshTokenResponse(refreshToken: $0) },
         now: @escaping @Sendable () -> Date = { Date() }) {
        self.accountId = accountId
        self.enabled = enabled
        self.readRefreshToken = readRefreshToken
        self.refresh = refresh
        self.now = now
    }

    /// Refuses with the switch off before the Keychain is read.
    func token() async throws -> String {
        guard enabled else { throw ChatError.switchedOff }
        if let token = cache.token(now: now()) { return token }
        let generation = cache.generation
        let stored: String
        switch readRefreshToken(ChatAuthorization.keychainKey(accountId: accountId)) {
        case .value(let value): stored = value
        case .notFound: throw ChatError.notGranted
        case .unavailable(let status): throw ChatError.keychainUnavailable(status)
        }
        let result: TokenResponse
        do {
            result = try await refresh(stored)
        } catch OAuthError.invalidGrant {
            // Revoked in the Google account, or the 7-day Testing expiry:
            // Chat is no longer connected; mail is not affected.
            throw ChatError.notGranted
        }
        if cache.store(result.access_token, expiresIn: result.expires_in, now: now(),
                       generation: generation) {
            grant = result.scope.map { ChatGrant(grantedScopeField: $0) }
            return result.access_token
        }
        return try await token()
    }

    /// The account's grant, refreshing the token when none is known yet
    /// (after a relaunch nothing is stored but the refresh token).
    func currentGrant() async throws -> ChatGrant {
        if grant == nil {
            cache.expire()
            _ = try await token()
        }
        guard let grant, grant.canListSpaces else { throw ChatError.notGranted }
        return grant
    }

    /// The server rejected the token (401).
    func expire() { cache.expire() }

    /// The grant changed (connected again, withdrawn, account removed).
    func invalidate() {
        cache.invalidate()
        grant = nil
    }
}

// MARK: - Wire models (subset of Chat API v1)

/// One space, with only the fields asked for (`ChatClient.spaceFields`).
struct GChatSpace: Decodable, Equatable, Sendable {
    /// `spaces/{space}`.
    let name: String
    /// "SPACE" | "GROUP_CHAT" | "DIRECT_MESSAGE".
    let spaceType: String?
    /// A DM with a Chat app: not a conversation of the list (DEC-118).
    let singleUserBotDm: Bool?
    /// RFC 3339; the Unix epoch for a DM without messages.
    let lastActiveTime: String?
    /// Empty for DMs, often for group chats: their members name them.
    var displayName: String? = nil
    /// "HISTORY_OFF": messages are kept for 24 hours.
    var spaceHistoryState: String? = nil
    var membershipCount: Count? = nil

    struct Count: Decodable, Equatable, Sendable {
        let joinedDirectHumanUserCount: Int?
    }
}

struct GChatSpacePage: Decodable, Sendable {
    let spaces: [GChatSpace]?
    let nextPageToken: String?
}

struct GChatSpaceReadState: Decodable, Sendable {
    /// Absent when the user never read the space.
    let lastReadTime: String?
}

/// A person or an app, as a message or a membership names them.
struct GChatUser: Decodable, Equatable, Sendable {
    /// `users/{id}`.
    let name: String?
    /// Often empty with user authentication (§5.2).
    let displayName: String?
    /// "HUMAN" | "BOT".
    let type: String?
    /// With user authentication, only in a message's `sender`, annotations
    /// and memberships, for people who share a space or have prior affinity.
    var avatarUrl: String? = nil
}

struct GChatMembership: Decodable, Sendable {
    let member: GChatUser?
}

struct GChatMembershipPage: Decodable, Sendable {
    let memberships: [GChatMembership]?
    var nextPageToken: String? = nil
}

/// One message: what the conversation shows, nothing else is stored
/// (§9.3).
struct GChatMessage: Decodable, Sendable {
    /// `spaces/{space}/messages/{message}`.
    let name: String
    let sender: GChatUser?
    let createTime: String?
    let lastUpdateTime: String?
    let text: String?
    let threadReply: Bool?
    /// `spaces/{space}/threads/{thread}`: where a reply goes.
    var thread: Thread? = nil
    let annotations: [Annotation]?
    let attachment: [Attachment]?
    let cardsV2: [Card]?
    /// GIFs from Google Chat's picker: the URL that hosts each.
    var attachedGifs: [Gif]? = nil
    /// Present when the message was deleted (`showDeleted`).
    let deletionMetadata: Deletion?
    /// Each emoji's count; never who reacted, nor whether the user did.
    var emojiReactionSummaries: [ReactionSummary]? = nil

    struct Thread: Decodable, Sendable {
        let name: String?
    }
    struct Annotation: Decodable, Sendable {
        let type: String?
        let userMention: Mention?
        /// UTF-16 code units into `text`; 0 for Workspace chips.
        let startIndex: Int?
        let length: Int?
        let richLinkMetadata: RichLink?
    }
    struct RichLink: Decodable, Sendable {
        let uri: String?
        /// `DRIVE_FILE`, `CHAT_SPACE`, `GMAIL_MESSAGE`, `MEET_SPACE`, `CALENDAR_EVENT`.
        let richLinkType: String?
    }
    struct Mention: Decodable, Sendable {
        let user: GChatUser?
    }
    /// spaces.messages.attachments: `attachmentDataRef` (uploaded content,
    /// read with media.download) and `driveDataRef` exclude each other.
    /// `thumbnailUri` and `downloadUri` are for people in a browser and are
    /// never fetched (Google: apps "shouldn't use this URL").
    struct Attachment: Decodable, Sendable {
        let contentName: String?
        var contentType: String? = nil
        /// `UPLOADED_CONTENT` or `DRIVE_FILE`.
        var source: String? = nil
        var attachmentDataRef: DataRef? = nil
        var driveDataRef: DriveRef? = nil
    }
    struct DataRef: Decodable, Sendable {
        let resourceName: String?
    }
    struct DriveRef: Decodable, Sendable {
        let driveFileId: String?
    }
    struct Gif: Decodable, Sendable {
        let uri: String?
    }
    /// Only its presence is used.
    struct Card: Decodable, Sendable {}
    struct Deletion: Decodable, Sendable {}
    struct ReactionSummary: Decodable, Sendable {
        let emoji: GChatEmoji?
        let reactionCount: Int?
    }
}

/// A Unicode emoji; custom emoji (Workspace only) have no `unicode`.
struct GChatEmoji: Decodable, Sendable {
    let unicode: String?
}

/// One person's reaction to a message.
struct GChatReaction: Decodable, Sendable {
    /// `spaces/{space}/messages/{message}/reactions/{reaction}`.
    let name: String?
    let user: GChatUser?
    let emoji: GChatEmoji?
}

struct GChatReactionPage: Decodable, Sendable {
    let reactions: [GChatReaction]?
    let nextPageToken: String?
}

/// An uploaded file (media.upload's `attachmentDataRef`), given back as is
/// in the message that carries it.
struct GChatAttachmentRef: Codable, Equatable, Sendable {
    let resourceName: String?
    var attachmentUploadToken: String? = nil
}

struct GChatUploadResponse: Decodable, Sendable {
    let attachmentDataRef: GChatAttachmentRef?
}

/// What a DELETE returns.
private struct GChatEmpty: Decodable {}

struct GChatMessagePage: Decodable, Sendable {
    let messages: [GChatMessage]?
}

// MARK: - Client

/// Thin client over the Chat API v1 for one account. Every call checks the
/// grant first and fails with `notGranted` before any request.
actor ChatClient {
    static let base = "https://chat.googleapis.com/v1"
    /// spaces.list's maximum page size.
    static let pageSize = 1000
    /// A pathological server cannot keep a listing paging forever.
    static let maxPages = 50
    /// Read states asked for in one poll: the most recent spaces only, so
    /// a first poll stays far below the project's 3,000 a minute (§5.4).
    static let maxReadStates = 200
    /// The newest messages a poll reads again (§9.3), and the whole cached
    /// window a conversation's opening and the daily reconciliation read.
    static let pollWindow = 50
    static let cacheWindow = 200
    /// Members per page; the first names a DM or a group chat, more serve
    /// the @mention list of a big space, up to `maxMemberPages` (1,000).
    static let memberPage = 100
    static let maxMemberPages = 10
    /// Only what the list shows and the cache keeps (§9.3).
    static let spaceFields = "spaces(name,spaceType,singleUserBotDm,lastActiveTime,displayName,"
        + "spaceHistoryState,membershipCount),nextPageToken"

    private let grant: ChatGrant
    private let transport: ChatTransport
    private let tokens: ChatTokenSource

    init(grant: ChatGrant, tokens: ChatTokenSource, transport: ChatTransport = .live) {
        self.grant = grant
        self.tokens = tokens
        self.transport = transport
    }

    /// Every space the user is a member of, following `nextPageToken`. A
    /// listing cut by an error throws: nothing is taken as gone (§9.3).
    func spaces() async throws -> [GChatSpace] {
        guard grant.canListSpaces else { throw ChatError.notGranted }
        var all: [GChatSpace] = []
        var pageToken: String?
        for _ in 0..<Self.maxPages {
            var query = ["pageSize": String(Self.pageSize), "fields": Self.spaceFields]
            query["pageToken"] = pageToken
            let page: GChatSpacePage = try await send("GET", "/spaces", query: query)
            all += page.spaces ?? []
            guard let next = page.nextPageToken, !next.isEmpty else { return all }
            pageToken = next
        }
        throw ChatError.badResponse
    }

    /// The user's `lastReadTime` in one space; nil when never read.
    func readState(space: String) async throws -> String? {
        guard grant.canReadReadState else { throw ChatError.notGranted }
        guard Self.isSpaceName(space) else { throw ChatError.badResponse }
        let state: GChatSpaceReadState = try await send("GET", "/users/me/\(space)/spaceReadState",
                                                        query: ["fields": "lastReadTime"])
        return state.lastReadTime
    }

    /// The newest `pageSize` messages of a space, newest first, deleted
    /// ones included (they carry `deletionMetadata` and no text), so the
    /// cache drops what was deleted on Google.
    func messages(space: String, pageSize: Int) async throws -> [GChatMessage] {
        guard grant.canReadMessages else { throw ChatError.notGranted }
        guard Self.isSpaceName(space) else { throw ChatError.badResponse }
        let page: GChatMessagePage = try await send(
            "GET", "/\(space)/messages",
            query: ["pageSize": String(pageSize), "orderBy": "createTime desc", "showDeleted": "true"])
        return Array((page.messages ?? []).prefix(pageSize))
    }

    /// A space's members, following `nextPageToken` up to `maxMemberPages`.
    func members(space: String) async throws -> [GChatUser] {
        guard grant.canReadMembers else { throw ChatError.notGranted }
        guard Self.isSpaceName(space) else { throw ChatError.badResponse }
        var all: [GChatUser] = []
        var pageToken: String?
        for _ in 0..<Self.maxMemberPages {
            var query = ["pageSize": String(Self.memberPage)]
            query["pageToken"] = pageToken
            let page: GChatMembershipPage = try await send("GET", "/\(space)/members", query: query)
            all += (page.memberships ?? []).prefix(Self.memberPage).compactMap(\.member)
            guard let next = page.nextPageToken, !next.isEmpty else { break }
            pageToken = next
        }
        return all
    }

    /// Marks the space read up to `time` (RFC 3339). Google moves a time
    /// past the newest message back to it (§5.1).
    func markRead(space: String, at time: String) async throws {
        guard grant.canMarkRead else { throw ChatError.notGranted }
        guard Self.isSpaceName(space) else { throw ChatError.badResponse }
        let body = try JSONSerialization.data(withJSONObject: ["lastReadTime": time])
        let _: GChatSpaceReadState = try await send("PATCH", "/users/me/\(space)/spaceReadState",
                                                    query: ["updateMask": "lastReadTime"], body: body)
    }

    /// Sends `text` to a space (spaces.messages.create), as a reply in
    /// `thread` when given. `messageId` is also the `requestId`: a retry of
    /// a message Google already has returns it, not a second one.
    func create(space: String, text: String, thread: String?, messageId: String,
                attachments: [GChatAttachmentRef] = []) async throws -> GChatMessage {
        guard grant.canSend else { throw ChatError.notGranted }
        let parts = try Self.createParts(space: space, text: text, thread: thread, messageId: messageId,
                                         attachments: attachments)
        return try await send("POST", parts.path, query: parts.query, body: parts.body)
    }

    /// The create request's path, query and body. Pure, for the tests and
    /// the demo. Refuses names that are not Google's before they go into a
    /// path or a body. Google takes `messageReplyOption` in named spaces
    /// only: elsewhere the caller passes no thread. With attachments
    /// (uploaded to the same space) the text may be empty: it is left out.
    static func createParts(space: String, text: String, thread: String?, messageId: String,
                            attachments: [GChatAttachmentRef] = []) throws
        -> (path: String, query: [String: String], body: Data) {
        guard isSpaceName(space), isClientMessageId(messageId),
              !text.isEmpty || !attachments.isEmpty else { throw ChatError.badResponse }
        var query = ["messageId": messageId, "requestId": messageId]
        var message: [String: Any] = text.isEmpty ? [:] : ["text": text]
        if !attachments.isEmpty {
            message["attachment"] = try attachments.map { ref -> [String: Any] in
                guard let name = ref.resourceName, !name.isEmpty else { throw ChatError.badResponse }
                var data = ["resourceName": name]
                data["attachmentUploadToken"] = ref.attachmentUploadToken
                return ["attachmentDataRef": data]
            }
        }
        if let thread {
            guard isThreadName(thread, in: space) else { throw ChatError.badResponse }
            message["thread"] = ["name": thread]
            query["messageReplyOption"] = "REPLY_MESSAGE_FALLBACK_TO_NEW_THREAD"
        }
        return ("/\(space)/messages", query, try JSONSerialization.data(withJSONObject: message))
    }

    /// Google's rule for `messageId`: `client-`, then lowercase letters,
    /// digits and `-`, 63 characters at most.
    static func isClientMessageId(_ id: String) -> Bool {
        id.hasPrefix("client-") && id.count <= 63
            && id.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }
    }

    /// `{space}/threads/{id}`, the id made of a space id's characters.
    static func isThreadName(_ name: String, in space: String) -> Bool {
        let prefix = space + "/threads/"
        guard name.hasPrefix(prefix) else { return false }
        return isSpaceName("spaces/" + name.dropFirst(prefix.count))
    }

    // MARK: Edit and delete (DEC-154)

    /// Replaces the text of one of the user's messages
    /// (spaces.messages.patch, `updateMask=text`): its attachments stay.
    func updateText(message: String, text: String) async throws -> GChatMessage {
        guard grant.canEditOwn else { throw ChatError.notGranted }
        let parts = try Self.updateTextParts(message: message, text: text)
        return try await send("PATCH", parts.path, query: parts.query, body: parts.body)
    }

    /// The patch request's path, query and body. Pure, for the tests and
    /// the demo: only a message name that is Google's, and a text within
    /// Google's 32,000 bytes.
    static func updateTextParts(message: String, text: String) throws
        -> (path: String, query: [String: String], body: Data) {
        guard isMessageName(message), !text.isEmpty, text.utf8.count <= 32_000 else { throw ChatError.badResponse }
        return ("/" + message, ["updateMask": "text"], try JSONSerialization.data(withJSONObject: ["text": text]))
    }

    /// Deletes one of the user's messages (spaces.messages.delete). Never
    /// `force`: that would also delete the thread's replies, others'
    /// included; Google refuses a message with replies instead.
    func deleteMessage(_ message: String) async throws {
        guard grant.canEditOwn else { throw ChatError.notGranted }
        let _: GChatEmpty = try await send("DELETE", try Self.deletePath(message: message), query: [:])
    }

    static func deletePath(message: String) throws -> String {
        guard isMessageName(message) else { throw ChatError.badResponse }
        return "/" + message
    }

    // MARK: Reactions

    /// The first page (200) of a message's reactions, `filter` as Google's
    /// list takes it; whether more pages follow.
    func reactions(message: String, filter: String? = nil) async throws -> (reactions: [GChatReaction], more: Bool) {
        guard grant.canReadReactions else { throw ChatError.notGranted }
        var query = ["pageSize": String(Self.reactionPage)]
        query["filter"] = filter
        let page: GChatReactionPage = try await send("GET", try Self.reactionsPath(message: message), query: query)
        return (Array((page.reactions ?? []).prefix(Self.reactionPage)), !(page.nextPageToken ?? "").isEmpty)
    }

    /// Adds the user's `emoji` to a message (reactions.create).
    func addReaction(message: String, emoji: String) async throws -> GChatReaction {
        guard grant.canReact else { throw ChatError.notGranted }
        return try await send("POST", try Self.reactionsPath(message: message), query: [:],
                              body: try Self.reactionBody(emoji: emoji))
    }

    /// Deletes one reaction by its name (reactions.delete).
    func deleteReaction(_ name: String) async throws {
        guard grant.canReact else { throw ChatError.notGranted }
        guard Self.isReactionName(name) else { throw ChatError.badResponse }
        let _: GChatEmpty = try await send("DELETE", "/" + name, query: [:])
    }

    static let reactionPage = 200

    /// `/{message}/reactions`, for a message name that is Google's.
    static func reactionsPath(message: String) throws -> String {
        guard isMessageName(message) else { throw ChatError.badResponse }
        return "/\(message)/reactions"
    }

    /// reactions.create's body: a Reaction with only its emoji.
    static func reactionBody(emoji: String) throws -> Data {
        guard ChatReactions.isEmoji(emoji) else { throw ChatError.badResponse }
        return try JSONSerialization.data(withJSONObject: ["emoji": ["unicode": emoji]])
    }

    /// The list filter for one user's reactions with one emoji. The emoji
    /// goes between quotes: one with `"` or `\` never gets here.
    static func reactionFilter(emoji: String, user: String) throws -> String {
        guard ChatReactions.isEmoji(emoji), isUserName(user) else { throw ChatError.badResponse }
        return "emoji.unicode = \"\(emoji)\" AND user.name = \"\(user)\""
    }

    /// `spaces/{id}/messages/{id}`: ids of letters, digits, `-`, `_` and
    /// `.` (a message in a thread), never `.` or `..` alone.
    static func isMessageName(_ name: String) -> Bool {
        let parts = name.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 4 && parts[0] == "spaces" && parts[2] == "messages"
            && isSpaceName("spaces/" + parts[1]) && isResourceId(parts[3])
    }

    /// `{message}/reactions/{id}`.
    static func isReactionName(_ name: String) -> Bool {
        let parts = name.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 6 && parts[4] == "reactions" && isResourceId(parts[5])
            && isMessageName(parts[0...3].joined(separator: "/"))
    }

    /// `users/` and digits, as Google names people.
    static func isUserName(_ name: String) -> Bool {
        let id = name.dropFirst("users/".count)
        return name.hasPrefix("users/") && (1...64).contains(id.count) && id.allSatisfy(\.isASCII)
            && id.allSatisfy(\.isNumber)
    }

    private static func isResourceId(_ id: Substring) -> Bool {
        (1...128).contains(id.count) && id != "." && id != ".."
            && id.unicodeScalars.allSatisfy { $0.isASCII
                && (CharacterSet.alphanumerics.contains($0) || "-_.".unicodeScalars.contains($0)) }
    }

    // MARK: Media

    /// The bytes of an uploaded attachment (media.download), at most
    /// `maxBytes`: more is `tooLarge`.
    func media(resourceName: String, maxBytes: Int) async throws -> Data {
        guard grant.canReadMessages else { throw ChatError.notGranted }
        let request = try Self.mediaRequest(resourceName: resourceName, maxBytes: maxBytes)
        let (data, response) = try await sendRaw(request)
        return try Self.mediaBody(data, response: response, maxBytes: maxBytes)
    }

    /// `GET /v1/media/{resourceName}?alt=media` for the first `maxBytes + 1`
    /// bytes only (`Range`): a larger file is never read whole. Without the
    /// token (`sendRaw` adds it). Refuses a name that is not an opaque path
    /// of ASCII letters, digits and `-_.~=+/` without empty, `.` or `..`
    /// segments.
    static func mediaRequest(resourceName: String, maxBytes: Int) throws -> URLRequest {
        let segments = resourceName.split(separator: "/", omittingEmptySubsequences: false)
        guard maxBytes > 0, (1...2048).contains(resourceName.count),
              segments.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              resourceName.unicodeScalars.allSatisfy({ $0.isASCII
                  && (CharacterSet.alphanumerics.contains($0) || "-_.~=+/".unicodeScalars.contains($0)) })
        else { throw ChatError.badResponse }
        var allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        allowed.insert(charactersIn: "-_.~/")
        guard let encoded = resourceName.addingPercentEncoding(withAllowedCharacters: allowed) else {
            throw ChatError.badResponse
        }
        var request = URLRequest(url: try url(path: "/media/" + encoded, query: ["alt": "media"]))
        request.httpMethod = "GET"
        request.setValue("bytes=0-\(maxBytes)", forHTTPHeaderField: "Range")
        return request
    }

    /// A media answer's body: 200 or 206, never past `maxBytes`.
    static func mediaBody(_ data: Data, response: URLResponse, maxBytes: Int) throws -> Data {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 || status == 206 else { throw ChatError.badResponse }
        guard data.count <= maxBytes else { throw ChatError.tooLarge }
        return data
    }

    // MARK: Upload

    /// Uploads a file to a space (media.upload) for a message there; its
    /// reference for `create`. Needs `chat.messages.create`.
    func upload(space: String, filename: String, contentType: String, data: Data,
                progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> GChatAttachmentRef {
        guard grant.canSend else { throw ChatError.notGranted }
        let request = try Self.uploadRequest(space: space, filename: filename, contentType: contentType, data: data)
        let (body, _) = try await sendRaw(request, progress: progress)
        return try Self.uploadedRef(body)
    }

    /// The reference in media.upload's answer.
    static func uploadedRef(_ body: Data) throws -> GChatAttachmentRef {
        guard let ref = (try? JSONDecoder().decode(GChatUploadResponse.self, from: body))?.attachmentDataRef,
              let name = ref.resourceName, !name.isEmpty else { throw ChatError.badResponse }
        return ref
    }

    /// `POST /upload/v1/{space}/attachments:upload?uploadType=multipart`:
    /// a `multipart/related` body of the JSON metadata (the file name) and
    /// the bytes. Pure, for the tests and the demo; without the token
    /// (`sendRaw` adds it). Refuses a bad space name, and a file past
    /// Google Chat's 200 MB, before anything is sent.
    static func uploadRequest(space: String, filename: String, contentType: String, data: Data,
                              boundary: String = "dreamail-" + UUID().uuidString) throws -> URLRequest {
        guard isSpaceName(space) else { throw ChatError.badResponse }
        guard data.count <= ChatAttachments.maxFileBytes else { throw ChatError.tooLarge }
        // The type goes into a part header: only a plain `type/subtype`.
        let type = isMIMEType(contentType) ? contentType : "application/octet-stream"
        let name = MessageParser.safeFilename(filename)
        let metadata = try JSONSerialization.data(withJSONObject: ["filename": name])
        var body = Data("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".utf8)
        body += metadata
        body += Data("\r\n--\(boundary)\r\nContent-Type: \(type)\r\n\r\n".utf8)
        body += data
        body += Data("\r\n--\(boundary)--\r\n".utf8)
        guard var comps = URLComponents(string: "https://\(host)/upload/v1") else { throw ChatError.badResponse }
        comps.percentEncodedPath += "/\(space)/attachments:upload"
        comps.queryItems = [URLQueryItem(name: "uploadType", value: "multipart")]
        guard let url = comps.url else { throw ChatError.badResponse }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("multipart/related; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        return request
    }

    /// `type/subtype` of token characters, as a MIME type is written.
    static func isMIMEType(_ type: String) -> Bool {
        let parts = type.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 2 && type.count <= 127 && parts.allSatisfy { part in
            !part.isEmpty && part.unicodeScalars.allSatisfy { $0.isASCII
                && (CharacterSet.alphanumerics.contains($0) || "!#$&^_.+-".unicodeScalars.contains($0)) }
        }
    }

    // MARK: Requests

    static let host = "chat.googleapis.com"

    private func send<T: Decodable>(_ method: String, _ path: String, query: [String: String],
                                    body: Data? = nil) async throws -> T {
        var request = URLRequest(url: try Self.url(path: path, query: query))
        request.httpMethod = method
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, _) = try await sendRaw(request)
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw ChatError.badResponse
        }
    }

    /// `base` with the account's token, sent again once after a 401. The
    /// token goes only to Google Chat's own host, over https.
    private func sendRaw(_ base: URLRequest,
                         progress: (@Sendable (Double) -> Void)? = nil) async throws -> (Data, URLResponse) {
        guard base.url?.scheme == "https", base.url?.host == Self.host else { throw ChatError.badResponse }
        var refreshedAfter401 = false
        while true {
            var request = base
            request.setValue("Bearer \(try await tokens.token())", forHTTPHeaderField: "Authorization")
            let (data, response) = if let progress {
                try await transport.send(request, progress: progress)
            } else {
                try await transport.data(request)
            }
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            if (200..<300).contains(status) { return (data, response) }
            if status == 401, !refreshedAfter401 {
                await tokens.expire()
                refreshedAfter401 = true
                continue
            }
            if status == 401 { throw ChatError.notGranted }
            throw ChatError.classify(status: status, body: data,
                                     retryAfterHeader: http?.value(forHTTPHeaderField: "Retry-After"))
        }
    }

    // MARK: Encoding

    /// A space name from Google before it goes into a path: `spaces/` and
    /// an id of letters, digits, `-` and `_` only.
    static func isSpaceName(_ name: String) -> Bool {
        guard name.hasPrefix("spaces/") else { return false }
        let id = name.dropFirst("spaces/".count)
        return (1...128).contains(id.count)
            && id.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_") }
    }

    static func url(path: String, query: [String: String]) throws -> URL {
        guard var comps = URLComponents(string: base) else { throw ChatError.badResponse }
        comps.percentEncodedPath += path
        if !query.isEmpty {
            comps.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
            // `+` is a space for Google's form decoding; page tokens can
            // contain one.
            comps.percentEncodedQuery = comps.percentEncodedQuery?
                .replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = comps.url else { throw ChatError.badResponse }
        return url
    }

    /// RFC 3339 in UTC with milliseconds, as `lastReadTime` is sent. The
    /// milliseconds are rounded, not cut: a stored time read back as
    /// x.12299999 s must stay x.123.
    static func formatTime(_ date: Date) -> String {
        let ms = Int64((date.timeIntervalSince1970 * 1000).rounded())
        let seconds = ms >= 0 ? ms / 1000 : (ms - 999) / 1000
        let whole = wholeFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(seconds)))
        return String(whole.dropLast()) + String(format: ".%03dZ", Int(ms - seconds * 1000))
    }

    /// RFC 3339 as the Chat API writes it, with up to nanoseconds: the
    /// fraction is cut to milliseconds, which the formatter reads.
    static func parseTime(_ s: String) -> Date? {
        var text = s
        if let dot = text.firstIndex(of: ".") {
            let digits = text[text.index(after: dot)...].prefix { $0.isNumber }
            let end = text.index(dot, offsetBy: 1 + digits.count)
            text.replaceSubrange(text.index(after: dot)..<end, with: String(digits.prefix(3)).padding(toLength: 3, withPad: "0", startingAt: 0))
        }
        return (text.contains(".") ? fractionalFormatter : wholeFormatter).date(from: text)
    }

    // ISO8601DateFormatter is thread-safe once configured.
    private static let wholeFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
    private static let fractionalFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}
