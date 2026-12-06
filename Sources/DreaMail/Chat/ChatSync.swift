import Foundation
import GRDB

// MARK: - Cadence

/// How often Chat is read (§9.2, DEC-119, DEC-152). Polling, not push: the
/// Workspace Events API needs a Pub/Sub server (§9.1).
enum ChatPolling {
    /// The open conversation, with the panel on screen and the app
    /// frontmost: one messages.list a tick, 20 a minute (DEC-152).
    static let openConversation: TimeInterval = 3
    /// The same in Low Power Mode, as before DEC-152.
    static let openConversationLowPower: TimeInterval = 10
    /// The list, with the panel on screen and the app frontmost.
    static let panelList: TimeInterval = 30
    /// The retention rules run this often, network or not (§9.3).
    static let purgeEvery: TimeInterval = 3600
    /// Truncated exponential backoff (§5.4): 2, 4, 8 … 64 s.
    static let maxBackoff: TimeInterval = 64
    /// A Retry-After longer than this is not taken at its word (§9.2).
    static let maxRetryAfter: TimeInterval = 900
    /// Members and the whole cached window are read again once a day (§9.3).
    static let daily: TimeInterval = 24 * 3600

    /// The list's period: 30 s with the panel on screen, then as mail
    /// (`PollCadence`: 60 s frontmost, 180 s background, 300 s Low Power).
    static func listInterval(panelShown: Bool, appActive: Bool, lowPower: Bool) -> TimeInterval {
        if lowPower { return PollCadence.lowPower }
        guard appActive else { return PollCadence.background }
        return panelShown ? panelList : PollCadence.active
    }

    /// The open conversation's period; nil while the panel is hidden or
    /// the app is not frontmost: then only the list polls (`listInterval`).
    static func openInterval(panelShown: Bool, appActive: Bool, lowPower: Bool) -> TimeInterval? {
        guard panelShown, appActive else { return nil }
        return lowPower ? openConversationLowPower : openConversation
    }

    /// `interval` ±25 % (`fraction` in −1…1, random in the app), as
    /// Calendar does: Google asks clients to vary their schedules.
    static func jittered(_ interval: TimeInterval, fraction: Double) -> TimeInterval {
        interval * (1 + 0.25 * min(max(fraction, -1), 1))
    }

    /// The pause after the `attempt`-th failure in a row (1, 2, …): 2, 4,
    /// 8 … 64 s plus up to a second of `jitter` (0…1); Google's Retry-After
    /// when longer, capped at 15 minutes.
    static func backoff(attempt: Int, retryAfter: TimeInterval?, jitter: Double) -> TimeInterval {
        let base = min(pow(2, Double(min(max(attempt, 1), 10))), maxBackoff) + min(max(jitter, 0), 1)
        guard let retryAfter, retryAfter > base else { return base }
        return min(retryAfter, maxRetryAfter)
    }

    /// "Updated 10:42" once the last poll is older than two periods, with
    /// their jitter; "Offline · as of 10:42" offline (§15). Per account in
    /// the unified view: the oldest one speaks.
    static func staleness(polled: [Date?], offline: Bool, period: TimeInterval, now: Date,
                          time: (Date) -> String) -> String? {
        let known = polled.compactMap { $0 }
        let oldest = known.count == polled.count ? known.min() : nil
        if offline { return oldest.map { "Offline · as of \(time($0))" } ?? (polled.isEmpty ? nil : "Offline") }
        guard let oldest, now.timeIntervalSince(oldest) > 2 * period * 1.25 else { return nil }
        return "Updated \(time(oldest))"
    }
}

/// What the polling needs to know of the app, read at each tick.
struct ChatPollContext: Sendable {
    /// The accounts the app has (Chat is read for the connected ones).
    var accountIds: [String]
    var panelShown: Bool
    /// The conversation open in the panel.
    var openSpace: ChatSpaceItem.Key?
    var appActive: Bool
    var lowPower: Bool
    var offline: Bool
}

extension ChatSpaceItem {
    struct Key: Equatable, Sendable {
        var accountId: String
        var space: String
    }

    var key: Key { Key(accountId: accountId, space: name) }
}

// MARK: - Sync

/// The polling of §9 (`ChatSync` in the plan), through `ChatIntegration`,
/// the Chat folder's only door: the same token sources, pause and
/// generation counter as connecting.
///
/// - Each list poll reads `spaces.list` (all pages), then, for spaces whose
///   last activity moved, still unread here, or all of them on the first
///   poll after launch: the read state, the members of a DM or group chat
///   (once a day), and the newest messages (the whole cached window once a
///   day). App DMs are kept, never read further (DEC-118).
/// - Every write is made only if the account's generation is unchanged
///   since the poll started, and only while its `googleChatAccount` row
///   exists (`ChatStore` checks): a poll in flight when the user
///   disconnects or removes the account writes nothing back.
/// - A listing cut by an error deletes nothing; a space that answers 404
///   goes with its messages.
/// - Purges run at start and hourly, whatever the network or the grant.
extension ChatIntegration {

    /// Starts the polling loop once. `context` is asked at each tick.
    func startSync(context: @escaping @MainActor () -> ChatPollContext) {
        guard deps.enabled, syncTask == nil else { return }
        syncTask = Task { [weak self] in await self?.runSync(context: context) }
    }

    /// Stops the loop: the task to await before the database closes.
    func stopSync() -> Task<Void, Never>? {
        let task = syncTask
        task?.cancel()
        syncTask = nil
        return task
    }

    /// Opening Chat, the app becoming active, waking the Mac: the next
    /// tick polls the list (§9.2).
    func pollNow() { pollRequested = true }

    private func runSync(context: @MainActor () -> ChatPollContext) async {
        var nextList = Date.distantPast
        var nextOpen = Date.distantPast
        var nextPurge = Date.distantPast
        // The Keychain is read once per account; connecting and
        // disconnecting keep `connected` up to date after that.
        var loaded = Set<String>()
        while !Task.isCancelled {
            let ctx = context()
            for id in ctx.accountIds where !loaded.contains(id) {
                load(accountId: id)
                loaded.insert(id)
                // No token, but a cache: a disconnect cut short (quit, a
                // failed write). Nothing may stay (DEC-019).
                if !connected.contains(id) {
                    try? await deps.database().write { try ChatStore.forget($0, accountId: id) }
                }
            }
            if now() >= nextPurge {
                await purge()
                nextPurge = now().addingTimeInterval(ChatPolling.purgeEvery)
            }
            if pollRequested {
                pollRequested = false
                nextList = .distantPast
            }
            if !ctx.offline {
                if now() >= nextList {
                    for id in ctx.accountIds where connected.contains(id) {
                        guard !Task.isCancelled else { return }
                        await refresh(accountId: id)
                    }
                    let period = ChatPolling.listInterval(panelShown: ctx.panelShown, appActive: ctx.appActive,
                                                          lowPower: ctx.lowPower)
                    nextList = now().addingTimeInterval(ChatPolling.jittered(period,
                                                                             fraction: .random(in: -1...1)))
                    nextOpen = now().addingTimeInterval(ctx.lowPower ? ChatPolling.openConversationLowPower
                                                                     : ChatPolling.openConversation)
                } else if let open = ctx.openSpace,
                          let period = ChatPolling.openInterval(panelShown: ctx.panelShown, appActive: ctx.appActive,
                                                                lowPower: ctx.lowPower),
                          now() >= nextOpen {
                    await refreshOpen(open)
                    let after = context()
                    if after.openSpace == open, after.panelShown, after.appActive {
                        await markRead(open)
                    }
                    nextOpen = now().addingTimeInterval(period)
                }
            }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
    }

    /// The retention rules (§9.3), then the views read the cache again.
    func purge() async {
        guard deps.enabled else { return }
        let at = now()
        try? await deps.database().write { try ChatStore.purge($0, now: at) }
        await reload()
        // Photos of people the purge removed leave memory too.
        await loadAvatars()
    }

    /// One list poll of one account.
    func refresh(accountId: String) async {
        guard status(for: accountId) == .connected, !isPaused(accountId),
              !refreshing.contains(accountId) else { return }
        let started = generation[accountId, default: 0]
        refreshing.insert(accountId)
        defer { if isCurrent(accountId, started) { refreshing.remove(accountId) } }
        let tokens = tokenSource(accountId)
        let db = deps.database()
        do {
            let grant = try await tokens.currentGrant()
            guard isCurrent(accountId, started) else { return }
            noteGrant(grant, accountId: accountId)
            let account = try await db.read { try ChatStore.account($0, accountId: accountId) }
            guard isCurrent(accountId, started) else { return }
            // The PR 1 consent, or a token from before the cache: a new
            // consent is needed to read the conversations (§6.2).
            guard grant.canReadMessages, let account else {
                needingUpgrade.insert(accountId)
                return
            }
            let client = ChatClient(grant: grant, tokens: tokens, transport: deps.transport)
            let listed = try await client.spaces()
            guard isCurrent(accountId, started) else { return }
            let moved = try await db.write { try ChatStore.saveSpaces($0, accountId: accountId, spaces: listed) }
            await reload()
            let (rows, cached) = try await db.read { db in
                try (ChatSpaceRecord.filter(Column("accountId") == accountId).fetchAll(db),
                     Set(String.fetchAll(db, sql: """
                         SELECT DISTINCT spaceName FROM googleChatMessage WHERE accountId = ?
                         """, arguments: [accountId])))
            }
            let firstPoll = !swept.contains(accountId)
            let unreadHere = Set(spaces.filter { $0.accountId == accountId && $0.unread }.map(\.name))
            let at = now()
            let work = rows
                .filter { !$0.botDm && !ChatSpaceOrder.isNeverUsed($0.lastActive) }
                .sorted { ($0.lastActive ?? .distantPast) > ($1.lastActive ?? .distantPast) }
                .prefix(ChatClient.maxReadStates)
            for row in work {
                let reconcile = cached.contains(row.name) && Self.isDue(row.reconciledAt, at: at)
                let readMessages = moved.contains(row.name) || reconcile
                guard firstPoll || readMessages || unreadHere.contains(row.name) else { continue }
                guard isCurrent(accountId, started), !Task.isCancelled else { return }
                try await refreshSpace(client, grant: grant, accountId: accountId, row: row,
                                       pageSize: readMessages
                                           ? (reconcile ? ChatClient.cacheWindow : ChatClient.pollWindow) : nil,
                                       userName: account.userName, started: started)
            }
            guard isCurrent(accountId, started) else { return }
            try await db.write { try ChatStore.markPolled($0, accountId: accountId, at: at) }
            swept.insert(accountId)
            noteSuccess(accountId)
            await refreshAvatars(accountId: accountId, started: started)
        } catch {
            if isCurrent(accountId, started) { await noteFailure(error, accountId: accountId) }
        }
        if isCurrent(accountId, started) { await reload() }
    }

    /// The open conversation between list polls: its newest messages, one
    /// messages.list (new ones, edits, reactions and deletions of the last
    /// 50). Not its read state: the panel marks it read, the list poll
    /// reads it.
    func refreshOpen(_ key: ChatSpaceItem.Key) async {
        let accountId = key.accountId
        guard status(for: accountId) == .connected, !isPaused(accountId) else { return }
        await read(key, pageSize: ChatClient.pollWindow, readState: false)
    }

    /// Opening a conversation: its cached messages at once, then the whole
    /// cached window read again (§9.3: edits and deletions of the last 200).
    func open(_ key: ChatSpaceItem.Key) async {
        openKey = (key.accountId, key.space)
        await reload()
        guard status(for: key.accountId) == .connected, !isPaused(key.accountId) else { return }
        await read(key, pageSize: ChatClient.cacheWindow)
    }

    func close() {
        openKey = nil
        messages = [:]
        members = [:]
    }

    private func read(_ key: ChatSpaceItem.Key, pageSize: Int, readState: Bool = true) async {
        let accountId = key.accountId
        let started = generation[accountId, default: 0]
        let tokens = tokenSource(accountId)
        let db = deps.database()
        do {
            let grant = try await tokens.currentGrant()
            guard grant.canReadMessages, isCurrent(accountId, started) else { return }
            let found = try await db.read { db in
                try (ChatStore.account(db, accountId: accountId),
                     ChatSpaceRecord.fetchOne(db, key: ["accountId": accountId, "name": key.space]))
            }
            guard let account = found.0, let row = found.1, isCurrent(accountId, started) else { return }
            let client = ChatClient(grant: grant, tokens: tokens, transport: deps.transport)
            try await refreshSpace(client, grant: grant, accountId: accountId, row: row, pageSize: pageSize,
                                   readState: readState, userName: account.userName, started: started)
        } catch {
            if isCurrent(accountId, started) { await noteFailure(error, accountId: accountId) }
        }
        if isCurrent(accountId, started) { await reload() }
    }

    /// One space: read state, members (DMs and group chats, and a
    /// conversation being opened, for @mentions; daily), and
    /// with `pageSize` its newest messages. A 404: the space is gone.
    private func refreshSpace(_ client: ChatClient, grant: ChatGrant, accountId: String, row: ChatSpaceRecord,
                              pageSize: Int?, readState: Bool = true, userName: String?,
                              started: Int) async throws {
        let db = deps.database()
        let space = row.name
        do {
            if readState, grant.canReadReadState {
                let read = try await client.readState(space: space).flatMap(ChatClient.parseTime)
                guard isCurrent(accountId, started) else { return }
                try await db.write {
                    try ChatStore.saveReadState($0, accountId: accountId, space: space, lastRead: read)
                }
            }
            let naming = row.kind != "SPACE" && row.displayName.isEmpty
            // On opening (the whole window), not each 10 s refresh: a refusal is asked again only then.
            let opened = pageSize == ChatClient.cacheWindow
                && openKey.map { $0.accountId == accountId && $0.space == space } ?? false
            if naming || opened, grant.canReadMembers, Self.isDue(row.membersAt, at: now()) {
                // Only for @mentions: a refusal never keeps the messages from loading.
                let read = naming ? try await client.members(space: space) : try? await client.members(space: space)
                guard isCurrent(accountId, started) else { return }
                if let members = read {
                    let at = now()
                    try await db.write {
                        try ChatStore.saveMembers($0, accountId: accountId, space: space, members: members, at: at)
                    }
                }
            }
            if let pageSize {
                let change = changes[accountId, default: 0]
                let list = try await client.messages(space: space, pageSize: pageSize)
                // An edit or delete meanwhile: this list may show the old text or the deleted row.
                guard isCurrent(accountId, started), changes[accountId, default: 0] == change else { return }
                let at = now()
                try await db.write {
                    try ChatStore.saveMessages($0, accountId: accountId, space: space, messages: list,
                                               pageSize: pageSize, userName: userName, at: at)
                }
            }
        } catch ChatError.http(let code, _) where code == 404 {
            // Left or deleted: it goes with its messages.
            guard isCurrent(accountId, started) else { return }
            try await db.write { try ChatStore.deleteSpace($0, accountId: accountId, space: space) }
        } catch let error as ChatError where error.isRefusal {
            // That space only (Google refuses it, not the account: the
            // listing just worked). Its cache stays; the others go on.
        }
    }

    /// Photos fetched per list poll at most.
    static let maxAvatarFetches = 10

    /// People's photos due a refresh (new, or 24 h old; an hour after a
    /// failure with none stored), one at a time, through the account
    /// photo's fetcher: allowlisted hosts only, no token, no cookies. The
    /// first failure ends the round (the host is likely unreachable).
    func refreshAvatars(accountId: String, started: Int) async {
        let db = deps.database()
        let at = now()
        guard let due = try? await db.read({ try ChatStore.dueAvatars($0, accountId: accountId, now: at) })
        else { return }
        var stored = false
        for row in due.prefix(Self.maxAvatarFetches) {
            guard !Task.isCancelled, isCurrent(accountId, started) else { return }
            // Stored only once allowlisted; checked again before any request.
            guard let url = AccountPhotoPolicy.validatedURL(row.url) else { continue }
            let image = try? await AccountPhotoFetcher.fetch(url, transport: deps.avatarTransport,
                                                            maxPixelSize: ChatStore.avatarPixels)
            guard !Task.isCancelled, isCurrent(accountId, started) else { return }
            let stamp = now()
            try? await db.write {
                try ChatStore.saveAvatar($0, accountId: accountId, userName: row.userName, url: row.url,
                                         image: image, at: stamp)
            }
            guard image != nil else { break }
            stored = true
        }
        if stored { await loadAvatars() }
    }

    static func isDue(_ last: Date?, at: Date) -> Bool {
        guard let last else { return true }
        return at.timeIntervalSince(last) >= ChatPolling.daily
    }

    // MARK: Read state

    /// Marks a conversation read (§12): here at once, then on Google up to
    /// its newest message. Without `chat.users.readstate` only here (§7).
    /// When Google refuses, the conversation is unread again here and the
    /// panel says why.
    func markRead(_ key: ChatSpaceItem.Key) async {
        let accountId = key.accountId
        guard status(for: accountId) == .connected || status(for: accountId) == .needsConsent,
              spaces.first(where: { $0.key == key })?.unread == true else { return }
        let started = generation[accountId, default: 0]
        let db = deps.database()
        // The read time before, once it was changed here.
        var restore: Date?? = nil
        var written: Date?
        do {
            let found = try await db.read { db in
                try (ChatStore.newestMessage(db, accountId: accountId, space: key.space),
                     ChatSpaceRecord.fetchOne(db, key: ["accountId": accountId, "name": key.space]))
            }
            guard let row = found.1, let newest = found.0 ?? row.lastActive,
                  isCurrent(accountId, started) else { return }
            try await db.write {
                try ChatStore.saveReadState($0, accountId: accountId, space: key.space, lastRead: newest)
            }
            restore = .some(row.lastRead)
            written = newest
            await reload()
            guard status(for: accountId) == .connected, !isPaused(accountId) else { return }
            let tokens = tokenSource(accountId)
            let grant = try await tokens.currentGrant()
            guard grant.canMarkRead, isCurrent(accountId, started) else { return }
            // A millisecond past it: the stored time is cut to milliseconds,
            // and Google moves a later time back to the newest message.
            try await ChatClient(grant: grant, tokens: tokens, transport: deps.transport)
                .markRead(space: key.space, at: ChatClient.formatTime(newest.addingTimeInterval(0.001)))
        } catch {
            guard isCurrent(accountId, started), !(error is CancellationError),
                  (error as? URLError)?.code != .cancelled else { return }
            // Google kept it unread: so does the cache, until the next poll,
            // unless a poll has saved Google's own read time meanwhile.
            if case .some(let previous) = restore, let mine = written {
                try? await db.write {
                    try ChatStore.restoreReadState($0, accountId: accountId, space: key.space,
                                                   lastRead: previous, ifStill: mine)
                }
            }
            failures[accountId] = Self.markReadMessage(error)
            await noteFailureQuietly(error, accountId: accountId)
            await reload()
        }
    }

    static func markReadMessage(_ error: Error) -> String {
        "Couldn't mark the conversation as read in Google Chat. " + message(for: error)
    }

    // MARK: Sending

    /// Sends a message (§10.5) and puts Google's copy in the cache; the
    /// created message's name. Throws what failed: the panel keeps the
    /// message as not sent. While the account is paused (a 429 or failures
    /// in a row) nothing is sent: the backoff holds for writes too.
    func send(_ key: ChatSpaceItem.Key, text: String, thread: String?, messageId: String,
              attachments: [GChatAttachmentRef] = []) async throws -> String {
        let accountId = key.accountId
        let started = generation[accountId, default: 0]
        let sent = try await withClient(key, allowed: \.canSend) {
            try await $0.create(space: key.space, text: text, thread: thread, messageId: messageId,
                                attachments: attachments)
        }
        guard isCurrent(accountId, started) else { return sent.name }
        // Sent: a cache write that fails only delays it to the next poll.
        try? await deps.database().write { db in
            try ChatStore.saveSent(db, accountId: accountId, space: key.space, message: sent,
                                   userName: ChatStore.account(db, accountId: accountId)?.userName)
        }
        await reload()
        return sent.name
    }

    /// Uploads a file for a message in the space (media.upload), with the
    /// send scope and the same backoff as sending.
    func upload(_ key: ChatSpaceItem.Key, filename: String, contentType: String, data: Data,
                progress: @escaping @Sendable (Double) -> Void) async throws -> GChatAttachmentRef {
        try await withClient(key, allowed: \.canSend) {
            try await $0.upload(space: key.space, filename: filename, contentType: contentType, data: data,
                                progress: progress)
        }
    }

    // MARK: Edit and delete (DEC-154)

    /// Edits the text of one of the user's own cached messages, never
    /// anyone else's (checked against the cache before any request), and
    /// keeps Google's new text. Throws what failed: the panel puts the
    /// original back. The backoff holds as for sending.
    func editMessage(_ key: ChatSpaceItem.Key, message: String, text: String) async throws {
        try await requireOwn(key, message)
        let accountId = key.accountId
        let started = generation[accountId, default: 0]
        changes[accountId, default: 0] += 1
        defer { changes[accountId, default: 0] += 1 }
        let edited = try await withClient(key, allowed: \.canEditOwn) {
            try await $0.updateText(message: message, text: text)
        }
        guard isCurrent(accountId, started) else { return }
        let at = edited.lastUpdateTime.flatMap(ChatClient.parseTime) ?? now()
        let saved = edited.text ?? text
        let mentions = ChatStore.mentions(edited, text: saved)
        try? await deps.database().write {
            try ChatStore.saveEdited($0, accountId: accountId, name: message, text: saved, mentions: mentions, at: at)
        }
        await reload()
    }

    /// Deletes one of the user's own cached messages on Google, then here:
    /// its row, images, link previews no other message links to, and the
    /// copies of its files. A 404 is already gone: it goes here too.
    func deleteMessage(_ key: ChatSpaceItem.Key, message: String) async throws {
        let row = try await requireOwn(key, message)
        let accountId = key.accountId
        let started = generation[accountId, default: 0]
        changes[accountId, default: 0] += 1
        defer { changes[accountId, default: 0] += 1 }
        deletedMessages.insert(message)
        do {
            try await withClient(key, allowed: \.canEditOwn) { try await $0.deleteMessage(message) }
        } catch ChatError.http(404, _) {
        } catch {
            deletedMessages.remove(message)
            throw error
        }
        guard isCurrent(accountId, started) else { return }
        try? await deps.database().write { try ChatStore.deleteMessage($0, accountId: accountId, name: message) }
        let refs = (row.attachments ?? []).map(\.ref)
        _ = await Task.detached(priority: .utility) {
            AttachmentCache.removeChat(accountId: accountId, message: message, refs: refs)
        }.value
        await reload()
    }

    /// The cached row of `message` when it is the user's own in `key`'s
    /// space; else nothing is sent.
    @discardableResult
    private func requireOwn(_ key: ChatSpaceItem.Key, _ message: String) async throws -> ChatMessageRecord {
        let accountId = key.accountId
        guard message.hasPrefix(key.space + "/messages/"),
              let row = try await deps.database().read({
                  try ChatStore.ownMessage($0, accountId: accountId, name: message)
              }) else { throw ChatError.badResponse }
        return row
    }

    // MARK: Reactions

    /// Adds the user's `emoji` to a message, or takes it off: its name
    /// comes from reactions.list filtered on the emoji and the user. Throws
    /// what failed; the panel rolls its change back (DEC-142).
    func react(_ key: ChatSpaceItem.Key, message: String, emoji: String, add: Bool) async throws {
        guard message.hasPrefix(key.space + "/messages/") else { throw ChatError.badResponse }
        if add {
            _ = try await withClient(key, allowed: \.canReact) {
                try await $0.addReaction(message: message, emoji: emoji)
            }
            return
        }
        let accountId = key.accountId
        guard let me = try await deps.database().read({ try ChatStore.account($0, accountId: accountId)?.userName })
        else { throw ChatError.badResponse }
        let filter = try ChatClient.reactionFilter(emoji: emoji, user: me)
        try await withClient(key, allowed: \.canReact) { client in
            // One normally; a page of them at most.
            // Only what the filter asked for, whatever the server answers.
            for reaction in try await client.reactions(message: message, filter: filter).reactions
            where reaction.user?.name == me && reaction.emoji?.unicode == emoji {
                if let name = reaction.name, name.hasPrefix(message + "/reactions/") {
                    try await client.deleteReaction(name)
                }
            }
        }
    }

    /// Who reacted to a message (reactions.list's first page), named from
    /// the cache, with the user's own reactions; read on demand only.
    func reactions(_ key: ChatSpaceItem.Key, message: String,
                   summary: [ChatReaction]) async throws -> (reactions: [ChatReaction], names: [String: [String]]) {
        guard message.hasPrefix(key.space + "/messages/") else { throw ChatError.badResponse }
        let page = try await withClient(key, allowed: \.canReadReactions) { try await $0.reactions(message: message) }
        let users = Array(Set(page.reactions.compactMap { $0.user?.name }))
        let accountId = key.accountId
        let known = try await deps.database().read { db in
            (try ChatStore.account(db, accountId: accountId)?.userName,
             try ChatStore.displayNames(db, accountId: accountId, users: users))
        }
        return ChatReactions.fromList(page.reactions, more: page.more, summary: summary, me: known.0, names: known.1)
    }

    // MARK: Attachments (DEC-144)

    /// Downloads in flight at once: Google allows 15 reads a second per
    /// space, shared with message reads, and a 429 pauses the account.
    static let maxMediaReads = 3
    /// Downloads start at least this far apart: with the polling's reads
    /// they stay well under Google's 15 a second per space.
    static let mediaSpacing: TimeInterval = 0.15

    /// An image of a cached message: from the cache, else downloaded once
    /// (media.download, or the GIF's host under the remote-image rules),
    /// checked, downscaled and kept. One that can never be shown (too
    /// large, not an image, refused by the rules) is remembered as such and
    /// not downloaded again. Nil on any failure: the tile stays empty.
    func image(_ key: ChatSpaceItem.Key, message: String, attachment: ChatAttachment) async -> Data? {
        let accountId = key.accountId
        guard attachment.isImage, message.hasPrefix(key.space + "/messages/"),
              status(for: accountId) == .connected else { return nil }
        if let row = try? await deps.database().read({
            try ChatStore.image($0, accountId: accountId, message: message, ref: attachment.ref)
        }) {
            return row.data.isEmpty ? nil : row.data
        }
        // The real clock: the injected one stands still in the tests.
        while mediaReads >= Self.maxMediaReads || Date().timeIntervalSince(lastMediaStart) < Self.mediaSpacing,
              !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        guard !Task.isCancelled else { return nil }
        mediaReads += 1
        lastMediaStart = Date()
        defer { mediaReads -= 1 }
        let started = generation[accountId, default: 0]
        // Nil with `refused` false: a failure that may pass (offline, 429).
        var kept: (data: Data, mimeType: String)?
        var refused = false
        if attachment.kind == .gif {
            // Already checked and capped (2 MB) by the fetcher: kept as
            // served, so it still moves.
            do {
                let gif = try await RemoteImageFetcher.fetch(attachment.ref, transport: deps.gifTransport)
                kept = (gif.data, gif.mimeType)
            } catch {
                refused = RemoteImageFetcher.isRefusal(error)
            }
        } else {
            do {
                let data = try await withClient(key, allowed: \.canReadMessages) {
                    try await $0.media(resourceName: attachment.ref, maxBytes: ChatAttachments.maxImageBytes)
                }
                kept = await Task.detached(priority: .utility) { ChatAttachments.thumbnail(data) }.value
                refused = kept == nil
            } catch {
                refused = (error as? ChatError) == .tooLarge
            }
        }
        guard isCurrent(accountId, started), kept != nil || refused else { return nil }
        let at = now()
        let mark = kept ?? (Data(), ChatStore.refusedImage)
        try? await deps.database().write { db in
            try ChatStore.saveImage(db, accountId: accountId, message: message, ref: attachment.ref,
                                    mimeType: mark.1, data: mark.0, at: at)
        }
        return kept?.data
    }

    /// The private copy of an uploaded file or image (a GIF: the bytes
    /// shown), downloaded once into the attachment cache, to open or to
    /// show in Quick Look.
    func file(_ key: ChatSpaceItem.Key, message: String, attachment: ChatAttachment) async throws -> URL {
        let accountId = key.accountId
        guard attachment.kind != .drive, message.hasPrefix(key.space + "/messages/") else {
            throw ChatError.badResponse
        }
        let started = generation[accountId, default: 0]
        let dir = AttachmentCache.chatDirectory(accountId: accountId, message: message, ref: attachment.ref)
        // An image's copy is named by its checked type, never the sender's
        // name: Quick Look must read it as an image.
        let name: String
        switch attachment.kind {
        case .gif: name = "image.gif"
        case .image:
            guard let typed = ChatAttachments.imageCopyName(attachment) else { throw ChatError.badResponse }
            name = typed
        default: name = attachment.name
        }
        let url = try await AttachmentCache.copy(
            named: name, in: dir,
            mayStore: {
                self.isCurrent(accountId, started) && self.status(for: accountId) == .connected
                    && !self.deletedMessages.contains(message)
            },
            download: {
                if attachment.kind == .gif {
                    guard let data = await self.image(key, message: message, attachment: attachment) else {
                        throw ChatError.badResponse
                    }
                    return data
                }
                let data = try await self.withClient(key, allowed: \.canReadMessages) {
                    try await $0.media(resourceName: attachment.ref, maxBytes: ChatAttachments.maxFileBytes)
                }
                return attachment.kind == .image ? try ChatAttachments.checkedImage(data, for: attachment) : data
            })
        // Deleted while the copy was written: it goes too.
        guard !deletedMessages.contains(message) else {
            _ = await Task.detached(priority: .utility) {
                AttachmentCache.removeChat(accountId: accountId, message: message, refs: [attachment.ref])
            }.value
            throw CancellationError()
        }
        return url
    }

    /// One write or on-demand read for a connected account, with a grant
    /// that `allowed`. While the account is paused (a 429 or failures in a
    /// row) nothing is sent: the backoff holds for these too. A grant
    /// without the scope is no lost grant: reading goes on.
    private func withClient<T: Sendable>(_ key: ChatSpaceItem.Key, allowed: (ChatGrant) -> Bool,
                                         _ call: (ChatClient) async throws -> T) async throws -> T {
        let accountId = key.accountId
        guard status(for: accountId) == .connected else { throw ChatError.notGranted }
        guard !isPaused(accountId) else { throw ChatError.rateLimited(retryAfter: nil) }
        let started = generation[accountId, default: 0]
        let tokens = tokenSource(accountId)
        let grant: ChatGrant
        do {
            grant = try await tokens.currentGrant()
        } catch {
            if isCurrent(accountId, started) { await noteFailureQuietly(error, accountId: accountId) }
            throw error
        }
        guard allowed(grant) else { throw ChatError.notGranted }
        do {
            return try await call(ChatClient(grant: grant, tokens: tokens, transport: deps.transport))
        } catch {
            if isCurrent(accountId, started) { await noteFailureQuietly(error, accountId: accountId) }
            throw error
        }
    }

    /// A rate limit or a lost grant during a mark-read, a send or a
    /// reaction counts as for a poll; other failures keep their own message.
    private func noteFailureQuietly(_ error: Error, accountId: String) async {
        switch error as? ChatError {
        case .notGranted?, .rateLimited?: await noteFailure(error, accountId: accountId)
        default: break
        }
    }
}
