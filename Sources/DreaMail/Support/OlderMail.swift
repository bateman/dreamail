import Foundation

/// Older mail loaded from Gmail while scrolling (DEC-124).
///
/// The sync window (`SyncEngine.syncWindowDays`) is what is downloaded in
/// advance. When a server-backed list reaches its last cached row, the next
/// older page of conversations comes from Gmail (`threads.list` with the
/// view's labels, then `threads.get` for those not cached), is stored like
/// synced mail and appended. It stays on the Mac: history sync keeps it in
/// step, the routine window prune does not run on it, and only a change of
/// the window, removing the account or a delete on Gmail removes it.
///
/// Pure parts only, so hostless tests pin them.
enum OlderMail {
    /// Conversations per Gmail page (`threads.list` maxResults).
    static let pageSize = 50

    /// Conversations downloaded at once and stored per write; the list
    /// shows each chunk as it lands instead of waiting for the whole page.
    static let chunkSize = 10

    /// The first chunk is small, so the first rows show in seconds.
    static let firstChunkSize = 3

    /// Chunk boundaries for `count` conversations.
    static func chunks(_ count: Int) -> [Range<Int>] {
        var out: [Range<Int>] = []
        var start = 0
        while start < count {
            let size = out.isEmpty ? firstChunkSize : chunkSize
            out.append(start..<min(start + size, count))
            start += size
        }
        return out
    }

    /// What Gmail is asked for one view. `accountId` nil: every account.
    struct Spec: Equatable, Sendable {
        var query: String?
        var labelIds: [String]
        var accountId: String?
    }

    /// The Gmail listing behind a view, or nil when the view has nothing
    /// more on Gmail than in the cache:
    /// - Starred: all starred mail is synced whatever its age.
    /// - Spam and Trash: Gmail empties both after 30 days, inside the window.
    /// - Snoozed, Reminders, Scheduled, Outbox: local to this Mac.
    /// - Saved views: local filters, not a Gmail listing.
    static func spec(for view: MailboxView) -> Spec? {
        switch view {
        case .inbox: return Spec(query: nil, labelIds: ["INBOX"], accountId: nil)
        case .account(let a): return Spec(query: nil, labelIds: ["INBOX"], accountId: a)
        case .promotions:
            return Spec(query: nil, labelIds: ["INBOX", "CATEGORY_PROMOTIONS"], accountId: nil)
        case .social:
            return Spec(query: nil, labelIds: ["INBOX", "CATEGORY_SOCIAL"], accountId: nil)
        case .important: return Spec(query: nil, labelIds: ["IMPORTANT"], accountId: nil)
        case .sent: return Spec(query: nil, labelIds: ["SENT"], accountId: nil)
        case .drafts: return Spec(query: nil, labelIds: ["DRAFT"], accountId: nil)
        case .allMail: return Spec(query: nil, labelIds: [], accountId: nil)
        case .labels: return Spec(query: "has:userlabels", labelIds: [], accountId: nil)
        case .label(let a, let labelId, _):
            return Spec(query: nil, labelIds: [labelId], accountId: a)
        case .starred, .spam, .trash, .snoozed, .reminders, .scheduled, .outbox, .saved:
            return nil
        }
    }

    /// Pages in a row that may hold nothing to download (already cached)
    /// before one scroll stops asking. Listing a page costs 5 quota units.
    static let maxSkippedPages = 20

    /// Where Gmail's listing starts: the oldest row shown, but never before
    /// the window's start. Old starred mail (always kept) and mail loaded on
    /// an earlier scroll can sit far below the window; starting under them
    /// would skip everything between. Nil: from the newest (no window).
    static func bound(oldestShown: Date?, windowDays: Int, now: Date) -> Date? {
        let windowStart = windowDays > 0
            ? now.addingTimeInterval(-Double(windowDays) * 86_400) : nil
        guard let windowStart else { return oldestShown }
        guard let oldestShown else { return windowStart }
        return max(oldestShown, windowStart)
    }

    /// The `q` of the first page: the view's query plus `before:` one second
    /// past `bound` (Gmail reads epoch seconds). The second of
    /// slack keeps a conversation sharing that second; it is cached, so it
    /// is skipped, never downloaded twice. Later pages follow Gmail's page
    /// token, so the bound is fixed for the whole scroll.
    static func query(_ spec: Spec, before oldestShown: Date?) -> String? {
        var parts: [String] = []
        if let q = spec.query { parts.append(q) }
        if let oldestShown {
            parts.append("before:\(Int(oldestShown.timeIntervalSince1970.rounded(.down)) + 1)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// Gmail thread ids of a page still to download: listed order, each
    /// once, none already cached.
    static func threadsToFetch(listed: [String], cached: Set<String>) -> [String] {
        var seen = cached
        return listed.filter { seen.insert($0).inserted }
    }

    /// Accounts whose next page is asked for: the view's own account or the
    /// list's scope, minus those Gmail has no more for, those keeping
    /// everything (window 0: nothing older to fetch) and those keeping
    /// nothing on this Mac (`SyncEngine.windowNothing`).
    static func targets(spec: Spec, activeAccount: String?, accounts: [String],
                        exhausted: Set<String>, windowDays: (String) -> Int) -> [String] {
        let scope = spec.accountId.map { [$0] } ?? activeAccount.map { [$0] } ?? accounts
        return scope.filter { !exhausted.contains($0) && windowDays($0) > 0 }
    }

    /// The account to page next in a list of several: the one whose oldest
    /// row shown is newest (an account with no row shown first). Its end is
    /// the list's end, so a page of another account never lands above rows
    /// already scrolled past.
    static func nextAccount(_ candidates: [String], oldestShown: [String: Date]) -> String? {
        candidates.max { a, b in
            (oldestShown[a] ?? .distantFuture) < (oldestShown[b] ?? .distantFuture)
        }
    }

    /// Footer state of one list.
    enum Phase: Equatable {
        /// More may be on Gmail: the footer loads it when it appears.
        case idle
        case loading
        /// The last try had no network. No automatic retry: the footer
        /// reads "Offline" until a sync succeeds.
        case offline
        /// Gmail has nothing older for this list: no footer.
        case exhausted
    }

    /// The footer after a fetch. No network: `.offline`, and nothing asks
    /// again until a sync succeeds (`MailStore.isOffline` going false puts
    /// it back to `.idle`), so a dead network cannot start a retry loop.
    /// Any other failure: `.idle`, the error is shown and the footer's
    /// button tries again.
    static func phase(after failure: Error?, allDone: Bool) -> Phase {
        if let failure { return OfflinePolicy.shouldDefer(failure) ? .offline : .idle }
        return allDone ? .exhausted : .idle
    }

    /// Per-list state, reset whenever the list identity changes.
    struct Paging: Equatable {
        /// Identity of the list this state belongs to: a chunk stored for
        /// a list the user has since left must not touch the new one.
        let id = UUID()
        var phase: Phase = .idle
        /// Gmail's next page token per account.
        var tokens: [String: String] = [:]
        var exhausted: Set<String> = []
        /// Oldest row shown when the first page was asked for: the paging
        /// bound stays fixed for the whole scroll; page tokens carry it.
        var before: Date?
        var started = false

        /// Records one account's page: its next token, or no more pages.
        mutating func record(account: String, nextPageToken: String?) {
            if let nextPageToken {
                tokens[account] = nextPageToken
            } else {
                tokens[account] = nil
                exhausted.insert(account)
            }
        }
    }
}
