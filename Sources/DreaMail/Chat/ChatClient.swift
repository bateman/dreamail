import Foundation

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

    /// With `enabled` false every call throws `ChatError.switchedOff`
    /// before `base` sees the request.
    static func gated(enabled: Bool, _ base: ChatTransport) -> ChatTransport {
        ChatTransport { request in
            guard enabled else { throw ChatError.switchedOff }
            return try await base.data(request)
        }
    }

    /// Google's shared ephemeral session: no disk cache, no cookies.
    /// Private: the only way to it is `live`, behind the switch.
    private static let session = ChatTransport { try await GoogleHTTP.session.data(for: $0) }

    /// What the app uses: the session behind the build's switch.
    static let live = gated(enabled: ChatFeatures.isEnabled, session)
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

/// One space, with only the fields asked for (`ChatClient.spaceFields`):
/// no names and no content.
struct GChatSpace: Decodable, Equatable, Sendable {
    /// `spaces/{space}`.
    let name: String
    /// "SPACE" | "GROUP_CHAT" | "DIRECT_MESSAGE".
    let spaceType: String?
    /// A DM with a Chat app: not a conversation of the list (DEC-118).
    let singleUserBotDm: Bool?
    /// RFC 3339; the Unix epoch for a DM without messages.
    let lastActiveTime: String?
}

struct GChatSpacePage: Decodable, Sendable {
    let spaces: [GChatSpace]?
    let nextPageToken: String?
}

struct GChatSpaceReadState: Decodable, Sendable {
    /// Absent when the user never read the space.
    let lastReadTime: String?
}

// MARK: - Counts

/// What Settings shows once connected: counts only, nothing stored.
struct ChatCounts: Equatable, Sendable {
    var conversations: Int
    /// Nil without a read-state scope.
    var unread: Int?
    /// Only the most recent spaces were read (`ChatClient.maxReadStates`):
    /// `unread` is a lower bound, shown as "M+".
    var unreadIsPartial = false

    /// Spaces that will be listed (not DMs with apps).
    static func listed(_ spaces: [GChatSpace]) -> [GChatSpace] {
        spaces.filter { $0.singleUserBotDm != true }
    }

    /// Spaces whose read state is worth asking for: with any activity and
    /// a name that is safe in a path.
    /// Most recent first.
    static func active(_ spaces: [GChatSpace]) -> [GChatSpace] {
        listed(spaces)
            .compactMap { space -> (GChatSpace, Date)? in
                guard ChatClient.isSpaceName(space.name),
                      let time = space.lastActiveTime.flatMap(ChatClient.parseTime),
                      time.timeIntervalSince1970 > 0 else { return nil }
                return (space, time)
            }
            .sorted { $0.1 > $1.1 }
            .map(\.0)
    }

    /// A space is unread when it was active after the user last read it
    /// (or was never read). Own messages count too: PR 1 reads no message,
    /// so this is an upper bound (§12 refines it).
    static func isUnread(lastActive: String?, lastRead: String?) -> Bool {
        guard let active = lastActive.flatMap(ChatClient.parseTime),
              active.timeIntervalSince1970 > 0 else { return false }
        guard let read = lastRead.flatMap(ChatClient.parseTime) else { return true }
        return active > read
    }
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
    /// Read-state requests in flight at once (§12).
    static let maxReadStateInFlight = 4
    /// Read states asked for in one count: the most recent spaces only, so
    /// a count stays far below the project's 3,000 a minute (§5.4).
    static let maxReadStates = 200
    /// Only what the counts need: no display names.
    static let spaceFields = "spaces(name,spaceType,singleUserBotDm,lastActiveTime),nextPageToken"

    private let grant: ChatGrant
    private let transport: ChatTransport
    private let tokens: ChatTokenSource

    init(grant: ChatGrant, tokens: ChatTokenSource, transport: ChatTransport = .live) {
        self.grant = grant
        self.tokens = tokens
        self.transport = transport
    }

    /// Every space the user is a member of, following `nextPageToken`.
    func spaces() async throws -> [GChatSpace] {
        guard grant.canListSpaces else { throw ChatError.notGranted }
        var all: [GChatSpace] = []
        var pageToken: String?
        for _ in 0..<Self.maxPages {
            var query = ["pageSize": String(Self.pageSize), "fields": Self.spaceFields]
            query["pageToken"] = pageToken
            let page: GChatSpacePage = try await get("/spaces", query: query)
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
        let state: GChatSpaceReadState = try await get("/users/me/\(space)/spaceReadState",
                                                       query: ["fields": "lastReadTime"])
        return state.lastReadTime
    }

    /// Lists the spaces and, when the grant allows it, reads each active
    /// space's read state, a few at a time. A space gone meanwhile (404)
    /// is not unread; any other failure fails the count.
    /// `isCurrent` is asked before each read-state request: once it says
    /// no (the account was disconnected or removed), nothing more is sent.
    func counts(isCurrent: @escaping @Sendable () async -> Bool = { true }) async throws -> ChatCounts {
        let spaces = try await spaces()
        let listed = ChatCounts.listed(spaces)
        guard grant.canReadReadState else { return ChatCounts(conversations: listed.count, unread: nil) }
        let recent = ChatCounts.active(spaces)
        let active = Array(recent.prefix(Self.maxReadStates))
        var unread = 0
        try await withThrowingTaskGroup(of: Bool.self) { group in
            for (index, space) in active.enumerated() {
                if index >= Self.maxReadStateInFlight, try await group.next() == true { unread += 1 }
                guard await isCurrent() else { throw CancellationError() }
                group.addTask {
                    do {
                        let read = try await self.readState(space: space.name)
                        return ChatCounts.isUnread(lastActive: space.lastActiveTime, lastRead: read)
                    } catch ChatError.http(404, _) {
                        return false
                    }
                }
            }
            for try await isUnread in group where isUnread { unread += 1 }
        }
        return ChatCounts(conversations: listed.count, unread: unread,
                          unreadIsPartial: recent.count > active.count)
    }

    // MARK: Requests

    private func get<T: Decodable>(_ path: String, query: [String: String]) async throws -> T {
        var refreshedAfter401 = false
        while true {
            var request = URLRequest(url: try Self.url(path: path, query: query))
            request.setValue("Bearer \(try await tokens.token())", forHTTPHeaderField: "Authorization")
            let (data, response) = try await transport.data(request)
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            if (200..<300).contains(status) {
                do {
                    return try JSONDecoder().decode(T.self, from: data)
                } catch {
                    throw ChatError.badResponse
                }
            }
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
