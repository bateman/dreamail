import Foundation
import GRDB

/// Per-account sync: initial backfill via messages.list, then cheap
/// incremental catch-up via history.list keyed on the stored historyId.
actor SyncEngine {
    private let client: GmailClient
    private let accountId: String
    private let db: any DatabaseWriter
    /// Serializes passes. A caller that arrives mid-pass waits for one
    /// shared follow-up pass, so its own change is never answered by a pass
    /// that started before it.
    private let passes = CoalescingRunner<ThreadContentChange>()

    /// Sentinel for "keep no mail on this Mac" (0 already means "everything").
    static let windowNothing = -1

    /// Configurable per-account sync window (Settings → Accounts).
    /// Falls back to the old global key so existing installs keep their
    /// setting. 0 = everything, `windowNothing` = keep no mail locally.
    static func syncWindowDays(for accountId: String) -> Int {
        let defaults = UserDefaults.standard
        if let v = defaults.object(forKey: "syncWindowDays.\(accountId)") as? Int { return v }
        return defaults.object(forKey: "syncWindowDays") as? Int ?? 90
    }

    private var syncWindowDays: Int { Self.syncWindowDays(for: accountId) }

    private var windowQuery: String? {
        syncWindowDays == 0 ? nil : "newer_than:\(syncWindowDays)d"
    }

    /// Most messages one pass downloads for the window. Not the size of the
    /// window: a larger window is finished over later passes (see
    /// `WindowBackfill`).
    private var windowLimit: Int {
        syncWindowDays == 0 ? 50_000 : max(3000, syncWindowDays * 60)
    }

    /// Cap for the id-only label listings of the history-expired reconcile.
    /// Higher than `windowLimit` on purpose: a listing cut off there cannot
    /// remove a label or a stale row, and ids cost one list call per 500.
    static let reconcileListLimit = 200_000

    init(accountId: String) {
        self.init(accountId: accountId, client: GmailClient.shared(accountEmail: accountId),
                  db: AppDatabase.shared.dbPool)
    }

    /// Tests pass a stub-backed client and an in-memory database.
    init(accountId: String, client: GmailClient, db: any DatabaseWriter) {
        self.accountId = accountId
        self.client = client
        self.db = db
    }

    // MARK: - Reading-pane cache invalidation

    /// Thread ids whose *message* rows this engine rewrote since the last
    /// drain. Sync is the only writer of message rows — every other mutation
    /// (trash, archive, star, mark-read, labels) rewrites the thread row and
    /// leaves cached reading-pane bodies valid — so this is the complete set
    /// the payload cache needs to invalidate.
    private var touchedThreadIds = Set<String>()

    /// Rows were pruned or every thread re-derived. The touched set cannot
    /// describe *removals*, so the whole cache is suspect.
    private var contentFullyRebuilt = false

    /// The running pass's mark in `LocalThreadEdits`: edits made after it
    /// are applied when a backfill re-derives their threads.
    private var passEditMark: UInt64?

    /// The running pass's batch callback: thread keys whose rows a backfill
    /// page just committed, so the list can show them before the pass ends.
    private var onBatch: (@Sendable (Set<String>) -> Void)?

    /// What changed since the last drain. Clears the accumulator. Callers use
    /// this directly to collect partial work after `syncNow` throws.
    func drainContentChange() -> ThreadContentChange {
        defer {
            touchedThreadIds.removeAll(keepingCapacity: true)
            contentFullyRebuilt = false
        }
        if contentFullyRebuilt { return .everything }
        return touchedThreadIds.isEmpty ? .none : .threads(touchedThreadIds)
    }

    /// Returns which threads' reading-pane content this pass changed, so the
    /// caller can invalidate exactly those cached payloads.
    ///
    /// A call made while a pass is running waits for the next pass (shared by
    /// every caller that arrives meanwhile) instead of joining the running
    /// one, whose result may predate the caller's change.
    ///
    /// `batch` receives, during the pass, the thread keys each backfill page
    /// committed (messages and thread rows both written). It does not drain
    /// the change this returns, which still names every thread of the pass.
    func syncNow(progress: (@Sendable (String) -> Void)? = nil,
                 batch: (@Sendable (Set<String>) -> Void)? = nil) async throws
        -> ThreadContentChange {
        try await passes.run { [weak self] in
            guard let self else { return .none }
            return try await self.runPass(progress: progress, batch: batch)
        }
    }

    private func runPass(progress: (@Sendable (String) -> Void)?,
                         batch: (@Sendable (Set<String>) -> Void)?) async throws
        -> ThreadContentChange {
        let mark = LocalThreadEdits.shared.beginPass()
        passEditMark = mark
        onBatch = batch
        defer {
            passEditMark = nil
            onBatch = nil
            LocalThreadEdits.shared.endPass(mark)
        }
        return try await performSyncNow(progress: progress)
    }

    /// Cancels the running pass and any queued follow-up, and returns once
    /// both have ended. Used before the account's rows are deleted.
    func cancelSync() async {
        await passes.cancelAll()
    }

    private func performSyncNow(progress: (@Sendable (String) -> Void)? = nil) async throws
        -> ThreadContentChange {
        let account = try await db.read { [accountId] db in
            try Account.fetchOne(db, key: accountId)
        }
        guard let account else { return .none }

        try await syncLabels()

        let windowKey = "backfill.window.\(accountId)"

        // "Nothing": remove all locally stored mail for this account and
        // skip message sync entirely. Gmail is never touched.
        if syncWindowDays == Self.windowNothing {
            if UserDefaults.standard.integer(forKey: windowKey) != Self.windowNothing {
                progress?("Removing local mail…")
                try await pruneLocalMail(keepingDays: nil)
                UserDefaults.standard.set(Self.windowNothing, forKey: windowKey)
                UserDefaults.standard.removeObject(
                    forKey: WindowBackfill.listedKey(accountId: accountId))
                UserDefaults.standard.set(false, forKey: "backfill.starred.\(accountId)")
            }
            // No first sync runs while nothing is kept: a later window
            // starts a fresh one.
            UserDefaults.standard.removeObject(forKey: Self.firstSyncHistoryKey(accountId: accountId))
            try await db.write { [accountId] db in
                try db.execute(
                    sql: "UPDATE account SET historyId = NULL, lastSyncAt = ? WHERE id = ?",
                    arguments: [Date(), accountId])
            }
            return drainContentChange()
        }

        // A full backfill lists the window itself; one capped window
        // listing a pass is enough.
        var windowListedThisPass = false
        if let historyId = account.historyId {
            do {
                let latest = try await incrementalSync(since: historyId, progress: progress)
                try await commitHistoryId(latest)
            } catch GmailError.historyExpired {
                windowListedThisPass = true
                let latest = try await fullBackfill(
                    reconcileCached: true, progress: progress)
                try await commitHistoryId(latest)
            }
        } else {
            windowListedThisPass = true
            let latest = try await fullBackfill(progress: progress)
            try await commitHistoryId(latest)
            UserDefaults.standard.removeObject(
                forKey: Self.firstSyncHistoryKey(accountId: accountId))
        }
        // After the history read: a conversation trashed here and already
        // sent to Gmail has its messages marked TRASH by now.
        try await repairRevivedTrashThreadsOnce()
        await retryMissingMessages()

        // When the configured window changed: backfill anything newly inside
        // it, and remove local copies of mail that fell outside it (starred
        // mail is kept; Gmail is never touched). Always pull ALL starred mail
        // regardless of age (once).
        //
        // Also runs while an earlier listing of this window stopped at the
        // per-pass cap: cached ids are skipped, so each pass continues the
        // download until the listing reaches its last page.
        let listedWindow = UserDefaults.standard.object(
            forKey: WindowBackfill.listedKey(accountId: accountId)) as? Int
        if !windowListedThisPass,
           WindowBackfill.needsListing(
               storedWindow: UserDefaults.standard.integer(forKey: windowKey),
               listedWindow: listedWindow, days: syncWindowDays) {
            // fetchAll derives each page's threads as it commits them.
            let batch = try await fetchAll(
                query: windowQuery, limit: windowLimit, countsCachedIds: false,
                progress: progress)
            if WindowBackfill.prunesLocalMail(
                storedWindow: UserDefaults.standard.integer(forKey: windowKey),
                days: syncWindowDays) {
                progress?("Removing local mail outside the window…")
                try await pruneLocalMail(keepingDays: syncWindowDays)
            }
            UserDefaults.standard.set(syncWindowDays, forKey: windowKey)
            recordWindowListing(complete: batch.listingComplete, progress: progress)
        }
        let starKey = "backfill.starred.\(accountId)"
        if !UserDefaults.standard.bool(forKey: starKey) {
            try await fetchAll(query: "is:starred", limit: 3000, progress: progress)
            UserDefaults.standard.set(true, forKey: starKey)
        }

        // One-shot repair: older caches can hold a full body with hasAttachment=0
        // and zero attachment rows (metadata-wipe era, incomplete backfill, etc.).
        // Gmail's has:attachment list is the source of truth for which locals need
        // a full re-parse; filterMissingGmailIds never revisits existing ids.
        // Flag is only set when every page completed without retry exhaustion so
        // a rate-limited pass does not permanently strand unrepaired rows.
        let attachKey = Self.attachmentRepairDefaultsKey(accountId: accountId)
        if !UserDefaults.standard.bool(forKey: attachKey) {
            progress?("Repairing missing attachments…")
            let report = try await repairMissingAttachments(
                limit: windowLimit, progress: progress)
            try await deriveThreads(for: report.touchedKeys)
            if report.completedCleanly {
                UserDefaults.standard.set(true, forKey: attachKey)
            }
        }

        // One-shot: messages with an attached message (a PEC
        // `postacert.eml`, a forward as attachment) parsed before it was
        // shown inline and listed as an .eml file are read again.
        let embeddedKey = Self.embeddedMessageRepairDefaultsKey(accountId: accountId)
        if !UserDefaults.standard.bool(forKey: embeddedKey) {
            let report = try await refetchListedLocals(
                search: "filename:eml", limit: windowLimit, progress: progress,
                label: "Updated attached messages on",
                needsRefetch: Self.filterGmailIdsNeedingEmbeddedRepair)
            try await deriveThreads(for: report.touchedKeys)
            if report.completedCleanly {
                UserDefaults.standard.set(true, forKey: embeddedKey)
            }
        }

        // One-shot (v79): messages synced before PGP/MIME structural parts
        // stopped being attachments are read again, so `signature.asc` and
        // `encrypted.asc` leave the chips, the count and the paperclip.
        let pgpKey = Self.pgpStructureRepairDefaultsKey(accountId: accountId)
        if PGPFeatures.isEnabled, !UserDefaults.standard.bool(forKey: pgpKey) {
            let report = try await repairPGPStructuralAttachments(progress: progress)
            try await deriveThreads(for: report.touchedKeys)
            if report.completedCleanly {
                UserDefaults.standard.set(true, forKey: pgpKey)
            }
        }

        try await commitAccountState(lastSyncAt: Date())
        return drainContentChange()
    }

    /// UserDefaults key for the one-shot PGP/MIME structural-part repair.
    static func pgpStructureRepairDefaultsKey(accountId: String) -> String {
        "backfill.pgpStructure.\(accountId)"
    }

    /// Local messages of the account parsed before v79 (`isPGPMIME` not
    /// recorded) that carry an attachment row which may be a PGP/MIME
    /// structural part: `application/pgp-signature`,
    /// `application/pgp-encrypted`, or an `.asc` octet stream. A false hit
    /// (an OpenPGP file attached normally) is only read again and keeps
    /// its row.
    static func gmailIdsNeedingPGPStructureRepair(_ db: Database, accountId: String) throws -> [String] {
        try String.fetchAll(db, sql: """
            SELECT DISTINCT m.gmailId FROM message m
            JOIN attachment a ON a.messageId = m.id
            WHERE m.accountId = ? AND m.isPGPMIME IS NULL
              AND (lower(a.mimeType) IN ('application/pgp-signature', 'application/pgp-encrypted')
                   OR (lower(a.mimeType) = 'application/octet-stream'
                       AND lower(a.filename) LIKE '%.asc'))
            """, arguments: [accountId])
    }

    /// Messages the structure repair reads in one sync pass; the rest wait
    /// for the next.
    static let pgpStructureRepairPerPass = 500

    /// This pass's share of `ids`, and whether it is the last one.
    static func pgpStructureRepairPass(_ ids: [String],
                                       limit: Int = pgpStructureRepairPerPass) -> (fetch: [String], isLast: Bool) {
        (Array(ids.prefix(limit)), ids.count <= limit)
    }

    /// Reads the messages `gmailIdsNeedingPGPStructureRepair` names again in
    /// full, at most `pgpStructureRepairPerPass` a pass, and stores them as
    /// a fresh sync would. Complete only when nothing is left and no fetch
    /// ran out of retries (it stops at the first that does).
    private func repairPGPStructuralAttachments(
        progress: (@Sendable (String) -> Void)?
    ) async throws -> AttachmentRepairReport {
        let ids = try await db.read { [accountId] db in
            try Self.gmailIdsNeedingPGPStructureRepair(db, accountId: accountId)
        }
        let pass = Self.pgpStructureRepairPass(ids)
        var touchedKeys = Set<String>()
        var completedCleanly = pass.isLast
        var writeBuffer: [PendingUpsert] = []
        if !pass.fetch.isEmpty { progress?("Repairing OpenPGP messages…") }
        for chunk in Self.sqlChunks(pass.fetch) {
            let report = try await client.getMessages(ids: Array(chunk), format: "full")
            let parsed = await MessageParser.parseConcurrently(report.messages, accountId: accountId)
            for (message, attachments) in parsed {
                writeBuffer.append(PendingUpsert(message: message, attachments: attachments))
                if writeBuffer.count >= Self.writeChunkSize {
                    try await flushUpserts(&writeBuffer, into: &touchedKeys)
                }
            }
            if report.hasRetryExhausted {
                completedCleanly = false
                break
            }
        }
        try await flushUpserts(&writeBuffer, into: &touchedKeys)
        return AttachmentRepairReport(touchedKeys: touchedKeys, completedCleanly: completedCleanly)
    }

    /// Records whether the window listing reached its last page. A listing
    /// cut off at the per-pass cap leaves the marker unset, so the next pass
    /// lists the window again and downloads the remainder.
    private func recordWindowListing(complete: Bool,
                                     progress: (@Sendable (String) -> Void)?) {
        let key = WindowBackfill.listedKey(accountId: accountId)
        switch WindowBackfill.outcome(listingComplete: complete) {
        case .complete:
            UserDefaults.standard.set(syncWindowDays, forKey: key)
        case .continueNextPass:
            UserDefaults.standard.removeObject(forKey: key)
            progress?("More mail will download on the next sync…")
        }
    }

    /// UserDefaults key for the one-shot has:attachment repair pass.
    static func attachmentRepairDefaultsKey(accountId: String) -> String {
        "backfill.attachments.\(accountId)"
    }

    /// True when this account has already completed the attachment repair pass.
    static func attachmentRepairCompleted(accountId: String,
                                          defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: attachmentRepairDefaultsKey(accountId: accountId))
    }

    /// Pure policy for whether the reading pane should re-fetch a message that
    /// has a body but no attachment rows. Unit-tested.
    ///
    /// - Cached `hasAttachment == true` with an empty chip list is always
    ///   worth repairing (wiped attachment table / denorm drift).
    /// - After the one-shot sync repair finishes for the account, skip opens
    ///   where `hasAttachment` is false — those are almost certainly clean
    ///   attachment-free mail, and re-fetching every one would thrash the API.
    /// - Before that pass, allow open-time recovery so stale rows (Criocore /
    ///   Let's chat) heal as soon as the user opens them.
    static func shouldRecoverAttachments(
        hasAttachmentFlag: Bool,
        localAttachmentCount: Int,
        accountRepairCompleted: Bool
    ) -> Bool {
        guard localAttachmentCount == 0 else { return false }
        if hasAttachmentFlag { return true }
        return !accountRepairCompleted
    }

    /// Recomputes every thread row for this account from its messages.
    /// Used after schema upgrades that add derived thread columns.
    func rebuildAllThreadMetadata() async throws {
        try await rebuildThreads()
    }

    // MARK: - Labels

    /// The label list only, read again from Gmail: what the label menu
    /// does after an edit that may have half landed, without a mail sync.
    func refreshLabels() async throws {
        try await syncLabels()
    }

    private func syncLabels() async throws {
        let listed = try await client.labels()
        // A user label the list shows without a color is read in full, at
        // most once per `colorRecheck` each: the list is not documented to
        // carry `color`, and storing "none" for a label that has one would
        // leave it uncolored until the next change. Costs one `labels.get`
        // per uncolored user label, per launch and then per interval.
        let now = Date()
        let notReadInFull = try await db.read { [accountId] db in
            try String.fetchSet(db, sql: """
                SELECT gmailLabelId FROM label WHERE accountId = ? AND gmailColorReadInFull = 0
                """, arguments: [accountId])
        }
        let due = Self.fullReadsDue(listed, checkedAt: colorCheckedAt,
                                    notReadInFull: notReadInFull, now: now)
        var completed = listed
        var readInFull: Set<String> = []
        if !due.isEmpty {
            let client = self.client
            let result = try await Self.completingColors(listed, ids: due) { id in
                try await client.label(id)
            }
            completed = result.labels
            readInFull = result.checked
            for id in result.checked { colorCheckedAt[id] = now }
        }
        let labels = completed
        let fullReads = readInFull
        try await db.write { [accountId] db in
            try Self.applyLabels(db, accountId: accountId, labels: labels, readInFull: fullReads)
        }
    }

    /// How long a label read in full without a color is trusted.
    static let colorRecheck: TimeInterval = 6 * 3600

    /// The listed user labels to read in full this pass: those the list
    /// shows without a background, or with the neutral #eeeeee / #222222
    /// pair and no preset (`GmailLabelColorPreset.wantsFullRead`), once per
    /// `colorRecheck`; sooner when the stored row is not from a full read
    /// (`notReadInFull`, e.g. after a color write stored a PATCH answer).
    static func fullReadsDue(_ listed: [GLabel], checkedAt: [String: Date],
                             notReadInFull: Set<String>, now: Date) -> Set<String> {
        Set(listed.filter {
            $0.type == "user" && GmailLabelColorPreset.wantsFullRead($0)
                && (notReadInFull.contains($0.id)
                    || now.timeIntervalSince(checkedAt[$0.id] ?? .distantPast) >= colorRecheck)
        }.map(\.id))
    }
    private var colorCheckedAt: [String: Date] = [:]

    /// `labels` with the color (and a missing visibility) of the labels in
    /// `ids` taken from `fetch`, at most `maxInFlight` calls at a time. A
    /// call that fails leaves its label as listed and is not reported as
    /// checked, so the next pass tries again; cancellation is rethrown.
    static func completingColors(_ labels: [GLabel], ids: Set<String>,
                                 maxInFlight: Int = 6,
                                 fetch: @escaping @Sendable (String) async throws -> GLabel)
        async throws -> (labels: [GLabel], checked: Set<String>) {
        var full: [String: GLabel] = [:]
        let order = labels.map(\.id).filter(ids.contains)
        var index = 0
        while index < order.count {
            let chunk = Array(order[index..<min(index + maxInFlight, order.count)])
            index += chunk.count
            try await withThrowingTaskGroup(of: (String, GLabel?).self) { group in
                for id in chunk {
                    group.addTask {
                        do { return (id, try await fetch(id)) }
                        catch is CancellationError { throw CancellationError() }
                        catch { return (id, nil) }
                    }
                }
                for try await (id, label) in group { if let label { full[id] = label } }
            }
        }
        let merged = labels.map { l -> GLabel in
            guard let got = full[l.id] else { return l }
            return GLabel(id: l.id, name: l.name, type: l.type, color: got.color,
                          labelListVisibility: l.labelListVisibility ?? got.labelListVisibility,
                          messageListVisibility: l.messageListVisibility ?? got.messageListVisibility,
                          colorPreset: got.colorPreset ?? l.colorPreset)
        }
        return (merged, Set(full.keys))
    }

    /// Makes this account's label rows match Gmail's label list: inserts
    /// new labels, updates changed ones, and deletes rows whose label Gmail
    /// no longer lists (deleted in Gmail). Other accounts are not touched.
    ///
    /// An empty list deletes nothing: every mailbox has system labels, so
    /// an empty answer is a bad response, not "all labels deleted".
    /// Exercised directly by the test suite.
    ///
    /// A Gmail color the app has just written (`PendingLabelColorEdits`)
    /// is kept over an older answer, so it does not bounce back; so is the
    /// preset stored with it.
    ///
    /// The preset (`gmailColorPreset`, `gmailColorReadInFull`): a label in
    /// `readInFull` (read with `labels.get` this pass) takes the full
    /// read's. Any other keeps the stored one while the list sends neither
    /// a preset nor a color other than the neutral pair; otherwise it takes
    /// the list's.
    static func applyLabels(_ db: Database, accountId: String, labels: [GLabel],
                            readInFull: Set<String> = [],
                            pendingColors: PendingLabelColorEdits = .shared,
                            defaults: UserDefaults = .standard,
                            now: Date = Date()) throws {
        for l in labels {
            let id = "\(accountId):\(l.id)"
            let fetched = GmailLabelColorEdit.colors(of: l)
            let held = pendingColors.held(id, fetched: fetched, now: now)
            let gmailColors = held ?? fetched
            // A local color pick and order are local customizations — a
            // resync must never wipe them. Gmail's own colors are mirrored
            // as they are now, so a color changed in Gmail shows here too.
            let existing = try LabelRow.fetchOne(db, key: id)
            let preset: String?
            let presetReadInFull: Bool
            let listSaysNothing = GmailLabelColorPreset.shortName(l.colorPreset) == nil
                && (fetched.background == nil || GmailLabelColorPreset.isNeutralFallback(fetched))
            if let existing, held != nil || (!readInFull.contains(l.id) && listSaysNothing) {
                preset = existing.gmailColorPreset
                presetReadInFull = existing.gmailColorReadInFull
            } else {
                preset = l.colorPreset
                presetReadInFull = readInFull.contains(l.id)
            }
            let row = LabelRow(id: id, accountId: accountId,
                               gmailLabelId: l.id, name: l.name, type: l.type ?? "user",
                               color: existing?.color,
                               sortOrder: existing?.sortOrder ?? LabelRow.unsorted,
                               gmailBackgroundColor: gmailColors.background,
                               gmailTextColor: gmailColors.text,
                               listVisibility: l.labelListVisibility,
                               messageListVisibility: l.messageListVisibility,
                               gmailColorPreset: preset,
                               gmailColorReadInFull: presetReadInFull)
            // Runs every pass, and labels almost never change between
            // passes — write only rows that differ from the stored one.
            if row != existing { try row.save(db) }
        }
        guard !labels.isEmpty else { return }
        // Compared in memory, not with `NOT IN (…)`: the fetched list can
        // exceed what one statement binds.
        let fetched = Set(labels.map(\.id))
        let stored = try LabelRow.filter(Column("accountId") == accountId).fetchAll(db)
        let goneRows = stored.filter { !fetched.contains($0.gmailLabelId) }
        for chunk in sqlChunks(goneRows.map(\.id)) {
            try db.execute(
                sql: "DELETE FROM label WHERE accountId = ? AND id IN (\(placeholders(chunk.count)))",
                arguments: StatementArguments([accountId] + Array(chunk)))
        }
        // "Deleted means gone": what this Mac keeps per label goes with it.
        LabelRemoval.forgetDefaults(goneRows, defaults)
    }

    // MARK: - Backfill

    private func fullBackfill(reconcileCached: Bool = false,
                              progress: (@Sendable (String) -> Void)?) async throws -> String {
        // Read before listing: history from this id onward replays anything
        // that changes while the backfill runs. A first sync keeps the id of
        // its first attempt until it completes: a run cut short (quit,
        // offline, quota) resumes without re-reading stored messages. The
        // resumed attempt first replays history from the kept id onto what
        // is stored (edits made meanwhile, here or on another device), so a
        // later page cannot re-derive a thread from labels that are out of
        // date; then it keeps the id the replay reached.
        let startKey = Self.firstSyncHistoryKey(accountId: accountId)
        var startHistory: String
        switch Self.backfillStart(
            kept: UserDefaults.standard.string(forKey: startKey), reconcile: reconcileCached) {
        case .fresh:
            startHistory = try await client.profile().historyId
            if !reconcileCached { UserDefaults.standard.set(startHistory, forKey: startKey) }
        case .replay(let kept):
            startHistory = kept
            do {
                // Slices advance the kept id, never `account.historyId`:
                // that one marks the first sync complete.
                startHistory = try await incrementalSync(since: kept, progress: progress) {
                    UserDefaults.standard.set($0, forKey: startKey)
                }
                UserDefaults.standard.set(startHistory, forKey: startKey)
            } catch GmailError.historyExpired {
                // As before: the expired id is committed at the end and the
                // next pass takes the reconcile path.
            }
        }
        var inboxFetched = 0
        if !reconcileCached {
            // First sync, or one an earlier run cut short. A run stopped
            // between a write and its page's derive left messages without a
            // thread row; the listing below skips them as cached, so nothing
            // else would ever derive them.
            try await deriveThreadsMissingRows()
            // The Inbox first, newest first and with a small first page, so
            // the list has conversations to show within seconds. The window
            // listing below skips what this stored.
            inboxFetched = try await fetchAll(
                query: Self.inboxFirstQuery(windowQuery: windowQuery),
                limit: Self.inboxFirstLimit, firstPageSize: Self.firstPageSize,
                progress: progress).downloadedGmailIds.count
        }
        // Gmail lists newest first, and each page is derived and surfaced as
        // soon as it is stored (`fetchAll`).
        let batch = try await fetchAll(
            query: windowQuery, limit: windowLimit, countsCachedIds: false,
            collectListedIds: reconcileCached, firstPageSize: Self.firstPageSize,
            progressBase: inboxFetched, progress: progress)
        UserDefaults.standard.set(syncWindowDays, forKey: "backfill.window.\(accountId)")
        recordWindowListing(complete: batch.listingComplete, progress: progress)
        if reconcileCached {
            let plan = try await removeStaleCachedMessages(
                listedGmailIds: batch.listedGmailIds,
                listingComplete: batch.listingComplete,
                downloaded: batch.downloadedGmailIds)
            // History expired, the snapshot is downloaded and rows Gmail no
            // longer lists are gone. Commit the new history id NOW, before
            // the label refresh below. Rationale: history from
            // `profile.historyId` onward still delivers every later change,
            // so the next pass is incremental. If this commit waited for the
            // refresh and the refresh hit the quota, the id would stay
            // expired and every pass would restart the full reconcile and
            // lose its work — an infinite loop. Stale labels on a few cached
            // rows (until they next change) are the lesser evil.
            try await commitHistoryId(startHistory)
            await refreshCachedLabels(
                plan, skipping: batch.downloadedGmailIds, progress: progress)
        }
        return startHistory
    }

    enum BackfillStart: Equatable {
        /// Read the current history id from the profile.
        case fresh
        /// A first sync cut short: replay history from the kept id first.
        case replay(String)
    }

    /// How a full backfill starts. The history-expired reconcile always
    /// starts fresh; a first sync resumes from its kept id. Pure — tested.
    static func backfillStart(kept: String?, reconcile: Bool) -> BackfillStart {
        guard !reconcile, let kept, !kept.isEmpty else { return .fresh }
        return .replay(kept)
    }

    /// UserDefaults key of the history id a first sync started from, kept
    /// until the pass that completes it commits that id.
    static func firstSyncHistoryKey(accountId: String) -> String {
        "backfill.startHistory.\(accountId)"
    }

    /// First `messages.list` page of a backfill listing: small, so the
    /// first conversations appear after a few seconds, not after a whole
    /// 500-message page.
    static let firstPageSize = 50

    /// Most messages the Inbox-first listing of a first sync downloads
    /// before the whole window is listed.
    static let inboxFirstLimit = 1_000

    /// The Inbox inside the sync window ("Everything": the whole Inbox).
    static func inboxFirstQuery(windowQuery: String?) -> String {
        ["in:inbox", windowQuery].compactMap { $0 }.joined(separator: " ")
    }

    /// The page size a listing asks for: the cap's, or less on the first
    /// page when `firstPageSize` is set. At least 1.
    static func listPageSize(cap: Int, firstPageSize: Int?) -> Int {
        max(1, min(cap, firstPageSize ?? cap))
    }

    /// Rows derived before mail arriving in a trashed conversation brought
    /// it back (`trashDraftFlags`) stay hidden until a message of theirs
    /// changes: re-derive them once.
    private func repairRevivedTrashThreadsOnce() async throws {
        let key = Self.revivedTrashRepairKey(accountId: accountId)
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        let keys = try await db.read { [accountId] db in
            try Self.trashedThreadKeysWithLiveMail(db, accountId: accountId)
        }
        try await deriveThreads(for: keys)
        UserDefaults.standard.set(true, forKey: key)
    }

    /// Records ids a catch-up could not download (see `MissingMessages`).
    private func noteMissedMessages(notFound: [String], skipped: [String]) {
        guard !notFound.isEmpty || !skipped.isEmpty else { return }
        var missing = MissingMessages.load(accountId: accountId)
        let now = Date()
        missing.noteMissed(notFound, notFound: true, now: now)
        missing.noteMissed(skipped, notFound: false, now: now)
        missing.save(accountId: accountId)
    }

    /// Gmail reported these deleted: no retry, no count.
    private func forgetMissedMessages(_ ids: Set<String>) {
        var missing = MissingMessages.load(accountId: accountId)
        guard !missing.isEmpty else { return }
        missing.forget(ids)
        missing.save(accountId: accountId)
    }

    /// Retries the due ids of `MissingMessages`. Never fails the pass: an
    /// error leaves the ids for a later one.
    private func retryMissingMessages() async {
        let missing = MissingMessages.load(accountId: accountId)
        let client = self.client
        do {
            let result = try await Self.retryMissingMessages(
                missing, accountId: accountId, db: db, now: Date()) { ids in
                    try await client.getMessages(ids: ids, format: "full")
                }
            touchedThreadIds.formUnion(result.touched)
            result.missing.save(accountId: accountId)
        } catch {
            // Offline, quota, cancelled: the ids wait for a later pass.
        }
    }

    /// The retry itself, with the download passed in (tests use a fake):
    /// stores what comes back, re-derives its threads from Gmail's state
    /// (as a history catch-up does) and returns the updated list and the
    /// threads it touched.
    static func retryMissingMessages(
        _ missing: MissingMessages, accountId: String, db: some DatabaseWriter, now: Date,
        fetch: @Sendable ([String]) async throws -> MessageFetchReport
    ) async throws -> (missing: MissingMessages, touched: Set<String>) {
        var missing = missing
        let due = missing.due(now: now)
        guard !due.isEmpty else {
            missing.expire(now: now)
            return (missing, [])
        }
        let localIds = due.map { "\(accountId):\($0)" }
        let stored = try await db.read { db in
            try Self.existingMessageIds(db, localIds: localIds)
        }
        let alreadyStored = due.filter { stored.contains("\(accountId):\($0)") }
        let toFetch = due.filter { !stored.contains("\(accountId):\($0)") }
        var report = MessageFetchReport()
        var touched = Set<String>()
        if !toFetch.isEmpty {
            report = try await fetch(toFetch)
            let parsed = await MessageParser.parseConcurrently(
                report.messages, accountId: accountId)
            let items = parsed.map {
                PendingUpsert(message: $0.0, attachments: $0.1, headersOnly: false)
            }
            if !items.isEmpty {
                touched = try await db.write { db in
                    let keys = try Self.upsertPending(db, items: items)
                    try Self.deriveThreads(db, for: keys, accountId: accountId)
                    return keys
                }
            }
        }
        missing.resolve(stored: alreadyStored + report.messages.map(\.id),
                        notFound: report.notFoundIds,
                        failed: report.skippedIds + report.retryExhaustedIds, now: now)
        return (missing, touched)
    }

    /// UserDefaults key of that one-time repair (removed with the account).
    static func revivedTrashRepairKey(accountId: String) -> String {
        "repair.revivedTrashThreads.v1.\(accountId)"
    }

    /// Threads stored as trashed that hold a message outside the trash,
    /// and only where the old rule fired: the thread also has a trashed
    /// non-draft message. A trash made here and not yet confirmed by Gmail
    /// leaves no TRASH on any message row, so it is never selected; one
    /// with a queued offline edit is left alone too. Pure SQL — tested.
    static func trashedThreadKeysWithLiveMail(_ db: Database, accountId: String) throws -> Set<String> {
        Set(try String.fetchAll(db, sql: """
            SELECT DISTINCT thread.id FROM thread
            JOIN message ON message.threadId = thread.id
            WHERE thread.accountId = ? AND thread.inTrash = 1
              AND (' ' || message.labelIds || ' ') NOT LIKE '% TRASH %'
              AND EXISTS (
                  SELECT 1 FROM message AS trashed
                  WHERE trashed.threadId = thread.id
                    AND (' ' || trashed.labelIds || ' ') LIKE '% TRASH %'
                    AND (' ' || trashed.labelIds || ' ') NOT LIKE '% DRAFT %')
              AND thread.gmailThreadId NOT IN (
                  SELECT gmailThreadId FROM pendingThreadOp WHERE accountId = ?)
            """, arguments: [accountId, accountId]))
    }

    /// Thread keys of this account's messages that have no thread row.
    static func threadKeysMissingRow(_ db: Database, accountId: String) throws -> Set<String> {
        Set(try String.fetchAll(db, sql: """
            SELECT DISTINCT threadId FROM message
            WHERE accountId = ? AND threadId NOT IN (SELECT id FROM thread WHERE accountId = ?)
            """, arguments: [accountId, accountId]))
    }

    private func deriveThreadsMissingRows() async throws {
        let keys = try await db.read { [accountId] db in
            try Self.threadKeysMissingRow(db, accountId: accountId)
        }
        guard !keys.isEmpty else { return }
        try await deriveThreads(for: keys)
        onBatch?(keys)
    }

    /// Cached rows the history-expired reconcile must re-read by id.
    /// Most metadata gets one expired-history reconcile spends on labels.
    static let maxReconcileLabelRefresh = 2_000

    private struct ReconcilePlan: Sendable {
        /// Every cached row inside the window.
        var rows: [SystemLabelReconcile.Row]
        /// Gmail ids whose labels need a metadata refresh, most useful first.
        var metadataIds: [String]
    }

    /// History expiration makes the mailbox snapshot authoritative again. In
    /// addition to downloading missing rows, re-list system-label views so an
    /// already-cached message can lose INBOX/UNREAD/STARRED/TRASH/SPAM labels.
    ///
    /// A cached row missing from the listings is deleted only when every
    /// listing ran to its last page. A listing cut off by its cap says
    /// nothing about the rows past the cap, so those rows are re-read by id
    /// instead (a 404 then deletes them).
    ///
    /// Deletes the stale rows, corrects the system labels the listings prove
    /// (see `SystemLabelReconcile`) and settles the affected threads right
    /// away, then returns the rows whose labels still need a refresh.
    /// `downloaded` rows were fetched in full by this pass and are left alone.
    private func removeStaleCachedMessages(listedGmailIds initialIds: Set<String>,
                                           listingComplete initialComplete: Bool,
                                           downloaded: Set<String>) async throws
        -> ReconcilePlan {
        var listed = initialIds
        var listingComplete = initialComplete
        var byLabel: [String: SystemLabelReconcile.Listing] = [:]
        for label in ["INBOX", "UNREAD", "STARRED", "TRASH", "SPAM"] {
            let query = label == "STARRED" ? nil : windowQuery
            let page = try await listAllGmailIds(
                query: query, labelIds: [label], limit: Self.reconcileListLimit,
                includeSpamTrash: label == "TRASH" || label == "SPAM")
            listed.formUnion(page.ids)
            listingComplete = listingComplete && page.complete
            byLabel[label] = SystemLabelReconcile.Listing(ids: page.ids, complete: page.complete)
        }
        let membership = SystemLabelReconcile.Membership(
            window: initialIds,
            inbox: byLabel["INBOX"] ?? .empty, unread: byLabel["UNREAD"] ?? .empty,
            starred: byLabel["STARRED"] ?? .empty, trash: byLabel["TRASH"] ?? .empty,
            spam: byLabel["SPAM"] ?? .empty)

        let days = syncWindowDays
        let windowCutoff = days == 0 ? nil : Date().addingTimeInterval(-Double(days) * 86_400)
        let rows = try await db.read { [accountId, windowCutoff] db -> [SystemLabelReconcile.Row] in
            let predicate = windowCutoff == nil
                ? ""
                : "AND (date >= ? OR (' ' || labelIds || ' ') LIKE '% STARRED %')"
            var args: [Any] = [accountId]
            if let windowCutoff { args.append(windowCutoff) }
            return try Row.fetchAll(db, sql: """
                SELECT id, gmailId, threadId, labelIds, date FROM message
                WHERE accountId = ? \(predicate)
                """, arguments: StatementArguments(args) ?? StatementArguments()).map { row in
                    SystemLabelReconcile.Row(
                        id: row["id"], gmailId: row["gmailId"], threadId: row["threadId"],
                        labelIds: row["labelIds"], date: row["date"])
                }
        }
        let stale = listingComplete ? rows.filter { !listed.contains($0.gmailId) } : []
        let kept = listingComplete ? rows.filter { listed.contains($0.gmailId) } : rows

        if !stale.isEmpty {
            let staleKeys = Set(stale.map { $0.threadId })
            try await deleteMessages(localIds: stale.map { $0.id })
            try await settleThreads(staleKeys)
        }

        // No API cost: the listings above already say which cached rows
        // hold INBOX / UNREAD / STARRED / TRASH / SPAM. Chunked so the
        // writer is released between runs.
        let changes = SystemLabelReconcile.changes(
            rows: kept.filter { !downloaded.contains($0.gmailId) },
            membership: membership, windowCutoff: windowCutoff)
        var changedKeys = Set<String>()
        for chunk in Self.sqlChunks(changes) {
            let slice = Array(chunk)
            changedKeys.formUnion(try await db.write { [accountId] db in
                try SystemLabelReconcile.apply(db, accountId: accountId, changes: slice)
            })
        }
        try await settleThreads(changedKeys)

        return ReconcilePlan(
            rows: rows,
            metadataIds: SystemLabelReconcile.refreshOrder(rows: kept, membership: membership))
    }

    /// Best-effort label refresh for cached rows after a history-expired
    /// reconcile. The history id is already committed, so this never throws:
    /// whatever lands is written, a rate-limited remainder is logged and left
    /// for later history to correct, and a failed request is logged too.
    private func refreshCachedLabels(_ plan: ReconcilePlan, skipping downloaded: Set<String>,
                                     progress: (@Sendable (String) -> Void)?) async {
        // Rows fetchAll just downloaded in full already carry fresh labels.
        // Capped: at 5 units a get, 50k cached rows would hold the sync
        // runner (and every send waiting on it) for ~20 minutes. Labels past
        // the cap stay as cached until history next touches them.
        let ids = Array(plan.metadataIds.lazy.filter { !downloaded.contains($0) }
            .prefix(Self.maxReconcileLabelRefresh))
        guard !ids.isEmpty else { return }
        do {
            let report = try await client.getMessages(ids: ids, format: "metadata")
            var touchedKeys = Set<String>()
            // Parsed off this actor, in parallel, results in input order.
            let pending = await MessageParser.parseConcurrently(
                report.messages, accountId: accountId
            ).map { parsed, _ in
                PendingUpsert(message: parsed, attachments: [], headersOnly: true)
            }
            if !pending.isEmpty {
                let keys = try await db.write { db in
                    try Self.upsertPending(db, items: pending)
                }
                touchedKeys.formUnion(keys)
            }
            let missing = Set(report.notFoundIds)
            if !missing.isEmpty {
                let missingRows = plan.rows.filter { missing.contains($0.gmailId) }
                touchedKeys.formUnion(missingRows.map { $0.threadId })
                try await deleteMessages(localIds: missingRows.map { $0.id })
            }
            try await settleThreads(touchedKeys)
            if report.hasRetryExhausted {
                PerfMetrics.measure(
                    .syncReconcilePartial,
                    meta: "labels pending=\(report.retryExhaustedIds.count) of=\(ids.count)") { () }
                progress?("Some labels will refresh later…")
            }
        } catch {
            PerfMetrics.measure(
                .syncReconcilePartial,
                meta: "labels failed=\(ids.count) \(DiagnosticLog.describe(error))") { () }
        }
    }

    /// Re-derives `keys` and drops any of them left without messages.
    private func settleThreads(_ keys: Set<String>) async throws {
        guard !keys.isEmpty else { return }
        try await deriveThreads(for: keys)
        try await removeOrphanedThreads(for: keys)
    }

    private func listAllGmailIds(query: String?, labelIds: [String], limit: Int,
                                 includeSpamTrash: Bool = false) async throws
        -> (ids: Set<String>, complete: Bool) {
        var result = Set<String>()
        var pageToken: String?
        var tokens = PageTokens()
        var listed = 0
        repeat {
            // Ids only — no per-page downloads — so the largest page Gmail
            // allows: a fifth of the list calls for a reconcile listing.
            let page = try await client.listMessages(
                query: query, labelIds: labelIds, pageToken: pageToken,
                maxResults: GmailClient.maxListPageSize,
                includeSpamTrash: includeSpamTrash)
            let ids = (page.messages ?? []).map(\.id)
            result.formUnion(ids)
            listed += ids.count
            pageToken = try tokens.next(page.nextPageToken)
        } while pageToken != nil && listed < limit
        return (result, pageToken == nil)
    }

    /// Deletes message rows by local id in bounded statements (SQLite caps
    /// the number of bound variables per statement). Only for mail gone from
    /// Gmail (not listed any more, 404): a muted conversation left with no
    /// message loses its mute record too ("deleted means gone").
    private func deleteMessages(localIds: [String]) async throws {
        guard !localIds.isEmpty else { return }
        try await db.write { [accountId] db in
            let keys = try Self.deleteMessages(db, localIds: localIds)
            try MutedThreads.forgetEmptied(db, accountId: accountId, threadKeys: keys)
        }
    }

    // MARK: - Bounded SQL

    /// Most `?` placeholders one statement binds. SQLite rejects a statement
    /// past its variable limit (32766), and a large Gmail-side delete or a
    /// full reconcile can name far more ids than that.
    static let sqlBindChunkSize = 500

    /// `messages.list` page size for a loop that stops once `listed`
    /// reaches `limit`: Gmail's maximum, but never more than what is left,
    /// so a bigger page cannot overshoot the cap. At least 1.
    static func listPageSize(listed: Int, limit: Int) -> Int {
        max(1, min(GmailClient.maxListPageSize, limit - listed))
    }

    /// Splits `items` into runs of at most `sqlBindChunkSize`.
    static func sqlChunks<T>(_ items: [T]) -> [ArraySlice<T>] {
        stride(from: 0, to: items.count, by: sqlBindChunkSize).map {
            items[$0..<min($0 + sqlBindChunkSize, items.count)]
        }
    }

    private static func placeholders(_ count: Int) -> String {
        Array(repeating: "?", count: count).joined(separator: ",")
    }

    /// Local message ids from `localIds` that exist. Chunked.
    static func existingMessageIds(_ db: Database, localIds: [String]) throws -> Set<String> {
        var found = Set<String>()
        for chunk in sqlChunks(localIds) {
            found.formUnion(try String.fetchAll(
                db,
                sql: "SELECT id FROM message WHERE id IN (\(placeholders(chunk.count)))",
                arguments: StatementArguments(Array(chunk))))
        }
        return found
    }

    /// Deletes message rows by local id in chunks and returns the distinct
    /// thread keys the deleted rows belonged to.
    @discardableResult
    static func deleteMessages(_ db: Database, localIds: [String]) throws -> Set<String> {
        try SearchIndexDeletes.deleting(db, messages: localIds.count) {
            var keys = Set<String>()
            for chunk in sqlChunks(localIds) {
                let ids = Array(chunk)
                let marks = placeholders(ids.count)
                keys.formUnion(try String.fetchAll(
                    db,
                    sql: "SELECT DISTINCT threadId FROM message WHERE id IN (\(marks))",
                    arguments: StatementArguments(ids)))
                try db.execute(sql: "DELETE FROM message WHERE id IN (\(marks))",
                               arguments: StatementArguments(ids))
            }
            return keys
        }
    }

    /// Deletes this account's thread rows named in `keys` that no longer
    /// have any message. Chunked.
    static func removeOrphanedThreads(_ db: Database, accountId: String,
                                      keys: Set<String>) throws {
        for chunk in sqlChunks(Array(keys)) {
            try db.execute(sql: """
                DELETE FROM thread
                WHERE accountId = ? AND id IN (\(placeholders(chunk.count)))
                  AND NOT EXISTS (
                      SELECT 1 FROM message
                      WHERE message.threadId = thread.id
                  )
                """, arguments: StatementArguments([accountId] + Array(chunk)))
        }
    }

    // MARK: - Local removal

    /// Deletes locally stored mail for this account without touching Gmail.
    /// `keepingDays` keeps mail newer than that many days (starred mail is
    /// always kept); nil removes everything. Attachments cascade; thread rows
    /// are rebuilt from what remains.
    func pruneLocalMail(keepingDays: Int?) async throws {
        let cutoff = keepingDays.map { Date().addingTimeInterval(-Double($0) * 86_400) }
        try await db.write { [accountId] db in
            try Self.pruneMessages(db, accountId: accountId, olderThan: cutoff)
        }
        try await rebuildThreads()
    }

    /// Deletes this account's messages older than `cutoff` (starred kept),
    /// or all of them when cutoff is nil. Pure SQL — exercised directly by
    /// the test suite.
    static func pruneMessages(_ db: Database, accountId: String, olderThan cutoff: Date?) throws {
        let filter: String
        let arguments: StatementArguments
        if let cutoff {
            filter = "accountId = ? AND date < ? AND labelIds NOT LIKE '%STARRED%'"
            arguments = [accountId, cutoff]
        } else {
            filter = "accountId = ?"
            arguments = [accountId]
        }
        let count = try Int.fetchOne(
            db, sql: "SELECT count(*) FROM message WHERE \(filter)", arguments: arguments) ?? 0
        try SearchIndexDeletes.deleting(db, messages: count) {
            try db.execute(sql: "DELETE FROM message WHERE \(filter)", arguments: arguments)
        }
    }

    /// Result of removing one local message row (discard / history delete).
    enum LocalMessageDeleteOutcome: Equatable {
        case missing
        case threadDeleted
        case threadRederived
    }

    /// Drop one message by local id, then either delete an empty thread or
    /// re-derive denorm flags. Hostless-testable; used by Discard before the
    /// remote drafts.delete so the card never sticks on a listDrafts miss.
    static func deleteLocalMessage(
        _ db: Database, messageId: String, threadId: String, accountId: String
    ) throws -> LocalMessageDeleteOutcome {
        guard try Message.fetchOne(db, key: messageId) != nil else { return .missing }
        _ = try Message.deleteOne(db, key: messageId)
        let remaining = try Message
            .filter(Column("threadId") == threadId)
            .fetchCount(db)
        if remaining == 0 {
            _ = try MailThread.deleteOne(db, key: threadId)
            try ThreadLabels.rewrite(db, threadId: threadId, labelIds: "")
            return .threadDeleted
        }
        try deriveThreads(db, for: [threadId], accountId: accountId)
        return .threadRederived
    }

    /// Autosave swap: write the draft Gmail just created, then drop the one
    /// it replaces, in the caller's transaction. Writing first keeps a
    /// draft-only thread alive (re-derived, not deleted), so the Drafts row
    /// and the open conversation hold steady while compose saves. Before
    /// this, each autosave deleted the old row and wrote nothing until the
    /// close-path sync, so the Drafts row vanished mid-edit.
    ///
    /// `new` must be a full parse of the server message: a later sync treats
    /// an existing row as cached and does not re-fetch its body or headers.
    /// Returns every thread id touched (old and new differ when the From
    /// mailbox changed or Gmail moved the draft to a new thread).
    @discardableResult
    static func replaceLocalDraft(_ db: Database, replacing old: Message?,
                                  with new: PendingUpsert) throws -> Set<String> {
        var touched = try upsertPending(db, items: [new])
        try deriveThreads(db, for: [new.message.threadId], accountId: new.message.accountId)
        if let old, old.id != new.message.id {
            _ = try deleteLocalMessage(db, messageId: old.id, threadId: old.threadId,
                                       accountId: old.accountId)
            touched.insert(old.threadId)
        }
        return touched
    }

    /// Outcome of a server-side search: cache invalidation keys plus the
    /// Gmail-ranked local thread ids (even for messages already cached).
    struct ServerSearchResult: Sendable {
        var change: ThreadContentChange
        /// `accountId:gmailThreadId` in Gmail list order, unique, capped at limit.
        var threadIds: [String]
    }

    /// Lists messages matching a query and downloads only the ones missing
    /// from the local cache.
    /// Server-side search: downloads messages matching a Gmail query that
    /// aren't already cached (so a search can reach mail outside the local sync
    /// window), then rebuilds the affected threads. Gmail's `q` syntax matches
    /// the app's search operators (from:/to:/subject:/is:/before:/after:…).
    ///
    /// `threadIds` preserves Gmail rank so callers (UI reload, MCP) can surface
    /// matches even when free-text FTS would miss body-only hits after download.
    func searchServer(query: String, limit: Int = 50) async throws
        -> ServerSearchResult {
        let batch = try await fetchAll(query: query, limit: limit, progress: nil)
        return ServerSearchResult(
            change: drainContentChange(),
            threadIds: batch.matchedThreadIds)
    }

    /// One page of older conversations from Gmail (DEC-124).
    struct OlderPage: Sendable {
        /// Gmail's token for the next page; nil when Gmail has no more.
        var nextPageToken: String?
        /// Conversations downloaded and stored by this page.
        var storedThreads: Int
    }

    /// Lists one page of conversations for a view (`threads.list`, at most
    /// `OlderMail.pageSize`) and downloads the ones not cached, whole, with
    /// `threads.get`. They are stored and derived like synced mail, chunk by
    /// chunk; `onChunk` hears each chunk's thread keys as it commits.
    ///
    /// Nothing is listed for an account that keeps no mail on this Mac. A
    /// conversation Gmail no longer has (404) is skipped; any other failure
    /// throws after what landed is stored, so the caller can show "Offline"
    /// and retry later from the same page token.
    func fetchOlderPage(query: String?, labelIds: [String], pageToken: String?,
                        onChunk: (@Sendable (Set<String>) -> Void)? = nil) async throws
        -> OlderPage {
        let window = syncWindowDays
        guard window != Self.windowNothing else {
            return OlderPage(nextPageToken: nil, storedThreads: 0)
        }
        let list = try await client.listThreads(
            query: query, labelIds: labelIds, pageToken: pageToken,
            maxResults: OlderMail.pageSize)
        let listed = (list.threads ?? []).map(\.id)
        let cached = try await db.read { [accountId] db in
            try Self.cachedGmailThreadIds(db, accountId: accountId, gmailThreadIds: listed)
        }
        let toFetch = OlderMail.threadsToFetch(listed: listed, cached: cached)
        var stored = 0
        for range in OlderMail.chunks(toFetch.count) {
            let ids = Array(toFetch[range])
            // One chunk at once; the client's quota pacing spaces the calls.
            let gmail = client
            let results = await withTaskGroup(of: Result<GThread, Error>.self) { group in
                for id in ids {
                    group.addTask {
                        do { return .success(try await gmail.getThread(id: id)) }
                        catch { return .failure(error) }
                    }
                }
                var out: [Result<GThread, Error>] = []
                for await result in group { out.append(result) }
                return out
            }
            var threads: [GThread] = []
            var failure: Error?
            for result in results {
                switch result {
                case .success(let thread): threads.append(thread)
                // Gone from Gmail since the listing: nothing to show.
                case .failure(GmailError.http(404, _)): continue
                case .failure(let error): failure = failure ?? error
                }
            }
            let messages = threads.flatMap { $0.messages ?? [] }
            var items: [PendingUpsert] = []
            for range in Self.parseSliceRanges(count: messages.count) {
                let parsed = await MessageParser.parseConcurrently(
                    Array(messages[range]), accountId: accountId)
                items += parsed.map { PendingUpsert(message: $0.0, attachments: $0.1) }
            }
            // The window changed while this page downloaded (to "Nothing",
            // or narrower): its prune may already have run, so nothing more
            // of this page is stored and the list stops asking.
            guard syncWindowDays == window else {
                return OlderPage(nextPageToken: nil, storedThreads: stored)
            }
            var keys = Set<String>()
            try await flushUpserts(&items, into: &keys, derivingThreads: true)
            stored += threads.count
            if !keys.isEmpty { onChunk?(keys) }
            if let failure { throw failure }
        }
        return OlderPage(nextPageToken: list.nextPageToken, storedThreads: stored)
    }

    /// Gmail thread ids among `gmailThreadIds` this account already caches.
    static func cachedGmailThreadIds(_ db: Database, accountId: String,
                                     gmailThreadIds: [String]) throws -> Set<String> {
        var out = Set<String>()
        for chunk in sqlChunks(gmailThreadIds) {
            let keys = chunk.map { "\(accountId):\($0)" }
            let found = try String.fetchAll(db, sql: """
                SELECT gmailThreadId FROM thread WHERE id IN (\(placeholders(keys.count)))
                """, arguments: StatementArguments(keys))
            out.formUnion(found)
        }
        return out
    }

    /// Downloads messages matching `query` that aren't already cached.
    /// Returns touched thread keys (for re-derivation) and ordered local
    /// thread ids Gmail listed (for search result surfaces).
    ///
    /// Network: bounded concurrent `getMessage` (8). Writes: buffered and
    /// committed in chunks of `writeChunkSize` (one SQLCipher transaction per
    /// chunk). A failure mid-chunk rolls back that chunk only; earlier chunks
    /// stay committed. Progress reports download totals periodically per page.
    ///
    /// Existence: per list page, PK lookup for that page's ids only — never
    /// loads all account gmailIds into a Set (memory stays O(page), not O(mailbox)).
    private struct FetchAllBatch: Sendable {
        var touchedKeys: Set<String>
        var matchedThreadIds: [String]
        /// Every listed id; empty unless the caller asked for them.
        var listedGmailIds: Set<String>
        /// The listing reached its last page (not cut off by `limit`).
        var listingComplete: Bool
        /// Gmail ids downloaded in full by this call (fresh labels).
        var downloadedGmailIds: Set<String>
    }

    /// `countsCachedIds`: false makes `limit` a cap on downloads only — the
    /// listing walks past ids that are already cached, so a repeat call
    /// continues where an earlier capped call stopped (window backfill).
    /// `collectListedIds`: keep every listed id for the reconcile. Off by
    /// default so an ordinary pass does not hold a whole window of ids.
    /// `firstPageSize`: a smaller first `messages.list` page, so the first
    /// conversations are stored (and shown) before a whole 500-message page
    /// is downloaded.
    ///
    /// Each write chunk commits its messages and re-derives their threads in
    /// one transaction, and each page is reported to the pass's batch
    /// callback before the next page is listed: a first sync shows mail as
    /// it lands, and a run cut short leaves no message with a missing or
    /// stale thread row.
    @discardableResult
    private func fetchAll(query: String?, limit: Int, countsCachedIds: Bool = true,
                          collectListedIds: Bool = false, firstPageSize: Int? = nil,
                          progressBase: Int = 0,
                          progress: (@Sendable (String) -> Void)?) async throws -> FetchAllBatch {
        try await PerfMetrics.measureAsync(.syncFetchAll, meta: "limit=\(limit)") {
            var cap = WindowBackfill.ListingCap(limit: limit, countsCachedIds: countsCachedIds)
            var touchedKeys = Set<String>()
            var writeBuffer: [PendingUpsert] = []
            writeBuffer.reserveCapacity(Self.writeChunkSize)
            var pageToken: String?
            var tokens = PageTokens()
            var fetched = 0
            var retryExhausted = 0
            var listedGmailIds = Set<String>()
            var reachedLastPage = false
            var matchedGmailThreadIds: [String] = []
            var seenGmailThreads = Set<String>()
            var downloadedGmailIds = Set<String>()
            var pageKeys = Set<String>()
            var isFirstPage = true
            repeat {
                // Larger pages mean fewer list calls; capped at what is left
                // of `limit` so a page never lists (and so downloads) past it.
                let pageSize = Self.listPageSize(
                    cap: cap.pageSize, firstPageSize: isFirstPage ? firstPageSize : nil)
                isFirstPage = false
                let page = try await client.listMessages(
                    query: query, pageToken: pageToken, maxResults: pageSize)
                let refs = page.messages ?? []
                let listedIds = refs.map(\.id)
                if collectListedIds { listedGmailIds.formUnion(listedIds) }
                // Preserve Gmail rank across pages; cap at `limit` unique threads.
                Self.appendUniqueGmailThreadIds(
                    into: &matchedGmailThreadIds,
                    seen: &seenGmailThreads,
                    from: refs.map { ($0.id, $0.threadId) },
                    limit: limit)
                // Per-page missing check (PK IN …) — avoids O(mailbox) Set at start.
                let missingIds = try await db.read { [accountId] db in
                    try Self.filterMissingGmailIds(db, accountId: accountId, listed: listedIds)
                }
                let missingSet = Set(missingIds)
                let missingGmailIds = listedIds.filter { missingSet.contains($0) }
                cap.record(listed: listedIds.count, missing: missingGmailIds.count)
                // Batch HTTP when enabled; retry-exhausted ids retry next window pass.
                let report = try await client.getMessages(ids: missingGmailIds)
                noteMissedMessages(notFound: report.notFoundIds, skipped: report.skippedIds)
                // Parse off this actor, in parallel, one slice at a time; the
                // loop then only buffers and flushes, in fetch order. Slicing
                // bounds how many parsed bodies (HTML plus inlined CID images)
                // are alive at once — a whole 500-message page would be.
                for range in Self.parseSliceRanges(count: report.messages.count) {
                    let slice = Array(report.messages[range])
                    let parsedSlice = await MessageParser.parseConcurrently(
                        slice, accountId: accountId)
                    for (msg, (message, attachments)) in zip(slice, parsedSlice) {
                        downloadedGmailIds.insert(msg.id)
                        writeBuffer.append(PendingUpsert(message: message, attachments: attachments))
                        if writeBuffer.count >= Self.writeChunkSize {
                            try await flushUpserts(
                                &writeBuffer, into: &pageKeys, derivingThreads: true)
                        }
                    }
                }
                // The page's last messages. Each chunk derived its threads in
                // its own transaction; the list hears once per page.
                try await flushUpserts(&writeBuffer, into: &pageKeys, derivingThreads: true)
                if !pageKeys.isEmpty {
                    touchedKeys.formUnion(pageKeys)
                    onBatch?(pageKeys)
                    pageKeys.removeAll(keepingCapacity: true)
                }
                fetched += report.messages.count
                retryExhausted += report.retryExhaustedIds.count
                // Every message of the page is committed and derived by now.
                if fetched > 0 { progress?("Fetched \(progressBase + fetched) messages…") }
                if report.hasRetryExhausted {
                    // A rate-limited batch reports the remaining ids instead
                    // of fanning them out as singles. Do not list later pages:
                    // advancing through them would strand this page forever.
                    pageToken = nil
                } else {
                    pageToken = try tokens.next(page.nextPageToken)
                    reachedLastPage = page.nextPageToken == nil
                }
            } while pageToken != nil && !cap.reached
            if retryExhausted > 0 {
                // What landed is already derived chunk by chunk; the next
                // pass retries the rest.
                throw GmailError.partialFetch(failedCount: retryExhausted)
            }
            let localThreadIds = Self.localThreadIds(
                accountId: accountId, gmailThreadIds: matchedGmailThreadIds)
            return FetchAllBatch(
                touchedKeys: touchedKeys, matchedThreadIds: localThreadIds,
                listedGmailIds: listedGmailIds, listingComplete: reachedLastPage,
                downloadedGmailIds: downloadedGmailIds)
        }
    }

    /// Map bare Gmail thread ids to local `accountId:gmailThreadId` keys.
    /// Extracted for unit tests.
    static func localThreadIds(accountId: String, gmailThreadIds: [String]) -> [String] {
        gmailThreadIds.map { "\(accountId):\($0)" }
    }

    /// Append ordered unique Gmail thread ids from list refs into `out`,
    /// respecting an existing cross-page `seen` set and a hard `limit`.
    /// Used by `fetchAll` (production) and covered by unit tests.
    static func appendUniqueGmailThreadIds(
        into out: inout [String],
        seen: inout Set<String>,
        from refs: [(id: String, threadId: String)],
        limit: Int
    ) {
        guard limit > 0 else { return }
        for ref in refs {
            if out.count >= limit { return }
            if seen.insert(ref.threadId).inserted {
                out.append(ref.threadId)
            }
        }
    }

    /// Ordered unique Gmail thread ids from list refs, capped at `limit`.
    static func orderedUniqueGmailThreadIds(
        from refs: [(id: String, threadId: String)], limit: Int
    ) -> [String] {
        var out: [String] = []
        var seen = Set<String>()
        out.reserveCapacity(min(max(limit, 0), refs.count))
        appendUniqueGmailThreadIds(into: &out, seen: &seen, from: refs, limit: limit)
        return out
    }

    /// Returns gmailIds from `listed` that are not already stored for
    /// `accountId`. Uses primary-key lookups (`id = accountId:gmailId`) so
    /// work is O(|listed|), not O(all messages in the account).
    ///
    /// Dedupes `listed` while preserving first-seen order. Empty input → [].
    /// Extracted for unit tests (seed known ids; assert only missing returned).
    static func filterMissingGmailIds(_ db: Database, accountId: String,
                                      listed: [String]) throws -> [String] {
        guard !listed.isEmpty else { return [] }
        var seen = Set<String>()
        let unique = listed.filter { seen.insert($0).inserted }
        let existingLocal = try existingMessageIds(
            db, localIds: unique.map { "\(accountId):\($0)" })
        return unique.filter { !existingLocal.contains("\(accountId):\($0)") }
    }

    /// gmailIds from `listed` that exist locally for `accountId` with
    /// `hasAttachment = 0`. Those rows need a full re-fetch when Gmail says
    /// they have attachments. Dedupes preserving first-seen order.
    static func filterGmailIdsNeedingAttachmentRepair(
        _ db: Database, accountId: String, listed: [String]
    ) throws -> [String] {
        guard !listed.isEmpty else { return [] }
        var seen = Set<String>()
        let unique = listed.filter { seen.insert($0).inserted }
        var needsRepair = Set<String>()
        for chunk in sqlChunks(unique.map { "\(accountId):\($0)" }) {
            needsRepair.formUnion(try String.fetchAll(
                db,
                sql: """
                    SELECT id FROM message
                    WHERE id IN (\(placeholders(chunk.count))) AND hasAttachment = 0
                      AND isPGPMIME IS NOT 1
                      AND NOT EXISTS (SELECT 1 FROM attachment WHERE messageId = message.id)
                    """,
                arguments: StatementArguments(Array(chunk))))
        }
        return unique.filter { needsRepair.contains("\(accountId):\($0)") }
    }

    /// Outcome of one-shot attachment repair: which threads changed, and
    /// whether every listed page finished without retry exhaustion / truncation.
    struct AttachmentRepairReport: Sendable {
        var touchedKeys: Set<String>
        /// True only when both sweeps finished (`pageToken == nil`) and no
        /// getMessages ids were retry-exhausted — safe to set the completed flag.
        var completedCleanly: Bool
    }

    /// Re-downloads Gmail `has:attachment` messages that are cached locally
    /// without attachment rows / hasAttachment.
    ///
    /// Two sweeps: (1) in-window `has:attachment`, (2) all-time starred
    /// `has:attachment` so starred mail kept outside the window is not stranded
    /// after the completed flag is set.
    private func repairMissingAttachments(
        limit: Int,
        progress: (@Sendable (String) -> Void)?
    ) async throws -> AttachmentRepairReport {
        try await refetchListedLocals(
            search: "has:attachment", limit: limit, progress: progress,
            label: "Repaired attachments on",
            needsRefetch: Self.filterGmailIdsNeedingAttachmentRepair)
    }

    /// UserDefaults key for the one-shot attached-message repair.
    static func embeddedMessageRepairDefaultsKey(accountId: String) -> String {
        "backfill.embeddedMessages.\(accountId)"
    }

    /// gmailIds from `listed`, first-seen order, stored for `accountId`
    /// with a body that shows no attached message: parsed before attached
    /// messages (`message/rfc822`) were shown inline and listed as .eml
    /// files. Rows read again drop out, so an unfinished pass does not
    /// download them again.
    static func filterGmailIdsNeedingEmbeddedRepair(
        _ db: Database, accountId: String, listed: [String]
    ) throws -> [String] {
        var seen = Set<String>()
        let unique = listed.filter { seen.insert($0).inserted }
        var needsRepair = Set<String>()
        for chunk in sqlChunks(unique.map { "\(accountId):\($0)" }) {
            needsRepair.formUnion(try String.fetchAll(
                db,
                sql: """
                    SELECT m.id FROM message m
                    LEFT JOIN message_body b ON b.messageId = m.id
                    WHERE m.id IN (\(placeholders(chunk.count)))
                      AND (b.bodyHTML IS NULL OR instr(b.bodyHTML, ?) = 0)
                    """,
                arguments: StatementArguments(Array(chunk) + [EmbeddedMessage.blockMarker])))
        }
        return unique.filter { needsRepair.contains("\(accountId):\($0)") }
    }

    /// Lists Gmail's `search` in the window (and starred, all time) and reads
    /// again in full the listed messages `needsRefetch` keeps.
    private func refetchListedLocals(
        search: String,
        limit: Int,
        progress: (@Sendable (String) -> Void)?,
        label: String,
        needsRefetch: @escaping @Sendable (Database, String, [String]) throws -> [String]
    ) async throws -> AttachmentRepairReport {
        var touchedKeys = Set<String>()
        var writeBuffer: [PendingUpsert] = []
        writeBuffer.reserveCapacity(Self.writeChunkSize)
        var repaired = 0
        var exhausted = 0
        var completedCleanly = true

        // Windowed corpus + starred-all-time (starred mail is retained outside
        // the prune window and must not be skipped by the one-shot flag).
        let queries: [String] = {
            var qs: [String] = []
            if let window = windowQuery {
                qs.append("\(search) \(window)")
            } else {
                qs.append(search)
            }
            qs.append("\(search) is:starred")
            return qs
        }()

        for query in queries {
            var pageToken: String?
            var tokens = PageTokens()
            var listed = 0
            repeat {
                // Most listed ids already have their attachments, so this
                // loop is mostly paging; capped at what is left of `limit`.
                let page = try await client.listMessages(
                    query: query, pageToken: pageToken,
                    maxResults: Self.listPageSize(listed: listed, limit: limit))
                let listedIds = (page.messages ?? []).map(\.id)
                listed += listedIds.count
                let needRepair = try await db.read { [accountId] db in
                    try needsRefetch(db, accountId, listedIds)
                }
                if !needRepair.isEmpty {
                    let report = try await client.getMessages(
                        ids: needRepair, format: "full")
                    exhausted += report.retryExhaustedIds.count
                    for range in Self.parseSliceRanges(count: report.messages.count) {
                        let slice = Array(report.messages[range])
                        let parsedSlice = await MessageParser.parseConcurrently(
                            slice, accountId: accountId)
                        for (message, attachments) in parsedSlice {
                            writeBuffer.append(PendingUpsert(
                                message: message, attachments: attachments,
                                headersOnly: false))
                            if writeBuffer.count >= Self.writeChunkSize {
                                try await flushUpserts(&writeBuffer, into: &touchedKeys)
                            }
                        }
                    }
                    repaired += report.messages.count
                    progress?("\(label) \(repaired) messages…")
                }
                pageToken = try tokens.next(page.nextPageToken)
                if listed >= limit && pageToken != nil {
                    // Hit the listed-id cap with more pages remaining — do not
                    // claim the pass finished cleanly.
                    completedCleanly = false
                    break
                }
            } while pageToken != nil
        }
        try await flushUpserts(&writeBuffer, into: &touchedKeys)
        if exhausted > 0 { completedCleanly = false }
        return AttachmentRepairReport(
            touchedKeys: touchedKeys, completedCleanly: completedCleanly)
    }

    // MARK: - Incremental

    /// Changed messages per committed slice. Small enough that one slice
    /// fits well inside Gmail's per-second budget even at 5 units a message.
    static let historySliceMessages = 100

    /// `commitSlice` records the id reached after each slice but the last;
    /// by default `account.historyId`.
    private func incrementalSync(
        since historyId: String, progress: (@Sendable (String) -> Void)?,
        commitSlice: ((String) async throws -> Void)? = nil
    ) async throws -> String {
        var pageToken: String?
        var tokens = PageTokens()
        var latest = historyId
        var items: [GHistoryList.Item] = []
        repeat {
            let page = try await client.history(since: historyId, pageToken: pageToken)
            items += page.history ?? []
            // DEC-158: an unusable id is not adopted; the pass goes on.
            if let h = page.historyId, Self.acceptsHistoryId(h, over: latest) { latest = h }
            pageToken = try tokens.next(page.nextPageToken)
        } while pageToken != nil
        // A rejected page id must not take the checkpoint back past the
        // slices committed below: the last record read is a valid id too.
        if let last = items.last?.id, Self.acceptsHistoryId(last, over: latest) { latest = last }

        // Commit after every slice: a rate limit later in the run then costs
        // one slice, not the whole range, and the next pass resumes from
        // the last committed record instead of replaying everything.
        let records = items.enumerated().map { index, item in
            HistorySlicer.Record(
                id: item.id,
                addedIds: (item.messagesAdded ?? []).map(\.message.id),
                labelChangedIds: ((item.labelsAdded ?? []) + (item.labelsRemoved ?? [])).map(\.message.id),
                deletedIds: (item.messagesDeleted ?? []).map(\.message.id),
                index: index)
        }
        let slices = HistorySlicer.slices(records, maxMessages: Self.historySliceMessages)
        for (n, slice) in slices.enumerated() {
            let sliceItems = slice.records.map { items[$0.index] }
            let failed = try await applyHistory(records: sliceItems, progress: progress)
            if failed > 0 {
                // What did land is flushed; the history id stays at the
                // previous slice so this one replays next pass.
                PerfMetrics.measure(.syncHistoryPartial, meta: "failed=\(failed) slice=\(n + 1)/\(slices.count)") { () }
                progress?("Sync incomplete (\(failed) messages pending retry)…")
                throw GmailError.partialFetch(failedCount: failed)
            }
            if n + 1 < slices.count {
                if let commitSlice {
                    try await commitSlice(slice.lastRecordId)
                } else {
                    try await commitHistoryId(slice.lastRecordId)
                }
            }
        }
        return latest
    }

    /// A history id Gmail sent may replace `saved` only if it is a number
    /// and not lower: ids are decimal strings, compared as numbers. Pure — tested.
    static func acceptsHistoryId(_ received: String, over saved: String) -> Bool {
        guard let new = UInt64(received) else { return false }
        guard let old = UInt64(saved) else { return true }
        return new >= old
    }

    /// Durable progress marker for a partially completed catch-up.
    private func commitHistoryId(_ id: String) async throws {
        try await db.write { [accountId] db in
            try db.execute(sql: "UPDATE account SET historyId = ? WHERE id = ?",
                           arguments: [id, accountId])
        }
    }

    private func commitAccountState(historyId: String? = nil,
                                    lastSyncAt: Date? = nil) async throws {
        try await db.write { [accountId] db in
            if let historyId {
                try db.execute(sql: "UPDATE account SET historyId = ? WHERE id = ?",
                               arguments: [historyId, accountId])
            }
            if let lastSyncAt {
                try db.execute(sql: "UPDATE account SET lastSyncAt = ? WHERE id = ?",
                               arguments: [lastSyncAt, accountId])
            }
        }
    }

    /// Applies one slice of history records: full fetches for added or
    /// uncached messages, in-place label patches for cached ones, deletes.
    /// Returns how many fetches were still failing after retries (those ids
    /// are not in the store; the caller must not advance past them).
    private func applyHistory(records: [GHistoryList.Item],
                              progress: (@Sendable (String) -> Void)?) async throws -> Int {
        // messagesAdded (and label changes for unknown local messages) need a
        // full getMessage; label-only changes on cached messages apply locally.
        var fullFetch = Set<String>()
        var deleted = Set<String>()
        // Ordered per-message label ops so add/remove sequences apply correctly.
        var labelOps: [String: [(add: [String], remove: [String])]] = [:]
        for item in records {
            for m in item.messagesAdded ?? [] { fullFetch.insert(m.message.id) }
            for m in item.labelsAdded ?? [] {
                let id = m.message.id
                if fullFetch.contains(id) { continue }
                labelOps[id, default: []].append((add: m.labelIds ?? [], remove: []))
            }
            for m in item.labelsRemoved ?? [] {
                let id = m.message.id
                if fullFetch.contains(id) { continue }
                labelOps[id, default: []].append((add: [], remove: m.labelIds ?? []))
            }
            for m in item.messagesDeleted ?? [] { deleted.insert(m.message.id) }
        }

        fullFetch.subtract(deleted)
        for id in deleted { labelOps.removeValue(forKey: id) }
        for id in fullFetch { labelOps.removeValue(forKey: id) }

        // Collect the distinct thread keys affected by this batch so each
        // thread is re-derived exactly once, after all message upserts/
        // deletes for the batch are applied (rather than once per message).
        var touchedKeys = Set<String>()

        if !deleted.isEmpty {
            let ids = deleted.map { "\(accountId):\($0)" }
            let keys = try await db.write { [accountId] db in
                let keys = try Self.deleteMessages(db, localIds: ids)
                // Deleted on Gmail: an emptied muted conversation's record goes.
                try MutedThreads.forgetEmptied(db, accountId: accountId, threadKeys: keys)
                return keys
            }
            touchedKeys.formUnion(keys)
            forgetMissedMessages(deleted)
        }

        // Label-only history: patch labelIds/isUnread in place when the
        // message is already cached; otherwise promote to a full fetch.
        // One write transaction for the whole batch (bulk mark-read etc.).
        var labelOnlyCount = 0
        if !labelOps.isEmpty {
            let opsSnapshot = labelOps
            let account = accountId
            let (patchedKeys, missing) = try await db.write { db -> (Set<String>, [String]) in
                var keys = Set<String>()
                var missing: [String] = []
                for (gmailId, ops) in opsSnapshot {
                    let key = "\(account):\(gmailId)"
                    guard let msg = try Message.fetchOne(db, key: key) else {
                        missing.append(gmailId)
                        continue
                    }
                    var labelIds = msg.labelIds
                    for op in ops {
                        labelIds = Self.applyLabelDelta(labelIds: labelIds,
                                                        add: op.add, remove: op.remove)
                    }
                    let isUnread = labelIds.split(separator: " ").contains("UNREAD")
                    try db.execute(
                        sql: "UPDATE message SET labelIds = ?, isUnread = ? WHERE id = ?",
                        arguments: [labelIds, isUnread, msg.id])
                    keys.insert(msg.threadId)
                }
                return (keys, missing)
            }
            touchedKeys.formUnion(patchedKeys)
            labelOnlyCount = opsSnapshot.count - missing.count
            for id in missing { fullFetch.insert(id) }
        }

        // Batch or concurrent getMessages; buffer writes into chunks so
        // SQLCipher transaction overhead does not dominate.
        // Per-id 404s are skipped inside getMessagesConcurrent (not whole-batch).
        // HistoryFetchFormat picks full vs metadata when a local row already exists.
        // Failure mid-chunk rolls back that chunk only (earlier chunks stick).
        var writeBuffer: [PendingUpsert] = []
        writeBuffer.reserveCapacity(Self.writeChunkSize)
        let fullIds = Array(fullFetch)
        if !fullIds.isEmpty {
            let account = accountId
            // One read for local existence (same shape as filterMissingGmailIds).
            let existingLocal = try await db.read { db -> Set<String> in
                try Self.existingMessageIds(
                    db, localIds: fullIds.map { "\(account):\($0)" })
            }
            var needFull: [String] = []
            var needMeta: [String] = []
            needFull.reserveCapacity(fullIds.count)
            for gmailId in fullIds {
                let localExists = existingLocal.contains("\(account):\(gmailId)")
                // messagesAdded / never-cached → full; already-cached edge cases →
                // metadata only (must not wipe body — see upsertPending.headersOnly).
                switch HistoryFetchFormat.decide(
                    isMessagesAdded: !localExists,
                    localExists: localExists,
                    historyHasLabelIds: false,
                    needBody: !localExists
                ) {
                case .full:
                    needFull.append(gmailId)
                case .metadata:
                    needMeta.append(gmailId)
                case .skip:
                    break
                }
            }
            var retryExhausted = 0
            if !needFull.isEmpty {
                let report = try await client.getMessages(ids: needFull, format: "full")
                retryExhausted += report.retryExhaustedIds.count
                // History moves past these: keep them for later passes
                // (`MissingMessages`) instead of losing them for good.
                noteMissedMessages(notFound: report.notFoundIds, skipped: report.skippedIds)
                for range in Self.parseSliceRanges(count: report.messages.count) {
                    let slice = Array(report.messages[range])
                    let parsedSlice = await MessageParser.parseConcurrently(
                        slice, accountId: accountId)
                    for (message, attachments) in parsedSlice {
                        writeBuffer.append(PendingUpsert(
                            message: message, attachments: attachments, headersOnly: false))
                        if writeBuffer.count >= Self.writeChunkSize {
                            try await flushUpserts(&writeBuffer, into: &touchedKeys)
                        }
                    }
                }
                if report.hasRetryExhausted {
                    // A quota penalty on full bodies means the metadata pass
                    // would only spend more units and still cannot complete
                    // this slice. Leave all metadata ids pending for replay.
                    retryExhausted += needMeta.count
                    needMeta.removeAll(keepingCapacity: true)
                }
            }
            if !needMeta.isEmpty {
                let report = try await client.getMessages(ids: needMeta, format: "metadata")
                retryExhausted += report.retryExhaustedIds.count
                let parsedPage = await MessageParser.parseConcurrently(
                    report.messages, accountId: accountId)
                for (message, _) in parsedPage {
                    // headersOnly: patch labels/headers only — never touch message_body
                    // or attachments (metadata has empty payload).
                    writeBuffer.append(PendingUpsert(
                        message: message, attachments: [], headersOnly: true))
                    if writeBuffer.count >= Self.writeChunkSize {
                        try await flushUpserts(&writeBuffer, into: &touchedKeys)
                    }
                }
            }
            // Apply what we have, then refuse to advance history past misses
            // so the next sync re-reads the same history range.
            try await flushUpserts(&writeBuffer, into: &touchedKeys)
            if !touchedKeys.isEmpty {
                try await deriveThreads(for: touchedKeys, applyingLocalEdits: false)
                progress?("Updated \(fullFetch.count + labelOnlyCount) messages")
            }
            if !deleted.isEmpty {
                try await removeOrphanedThreads(for: touchedKeys)
            }
            return retryExhausted
        }
        try await flushUpserts(&writeBuffer, into: &touchedKeys)

        // Recompute thread rows for anything affected, exactly once each.
        // History is Gmail's own record, newer than any backfill download:
        // no local edit is laid over it.
        if !touchedKeys.isEmpty {
            try await deriveThreads(for: touchedKeys, applyingLocalEdits: false)
            progress?("Updated \(fullFetch.count + labelOnlyCount) messages")
        }
        // A thread can lose all its messages (e.g. every message deleted);
        // drop those rows rather than leaving a stale thread behind.
        if !deleted.isEmpty {
            try await removeOrphanedThreads(for: touchedKeys)
        }
        return 0
    }

    /// Merges label add/remove deltas into a space-separated labelIds string.
    /// Removes first, then adds. History events are applied in the order they
    /// were recorded (add-ops and remove-ops as separate sequential steps).
    /// Pure — unit-tested.
    static func applyLabelDelta(labelIds: String, add: [String], remove: [String]) -> String {
        var labels = Set(labelIds.split(separator: " ").map(String.init).filter { !$0.isEmpty })
        for r in remove where !r.isEmpty { labels.remove(r) }
        for a in add where !a.isEmpty { labels.insert(a) }
        return labels.sorted().joined(separator: " ")
    }

    /// A message as Gmail holds it once `change` lands: a thread edit
    /// applies to every message of the thread. Trash mirrors the local
    /// trash (`ThreadUndo.apply`). Pure — unit-tested.
    static func applyingLocalEdit(_ change: RemoteThreadChange, to message: Message) -> Message {
        let add: [String]
        let remove: [String]
        switch change {
        case .modify(let a, let r):
            add = a
            remove = r
        case .trash:
            add = ["TRASH"]
            remove = ["INBOX"]
        case .modifyMessages(let ids, let a, let r):
            // Only the named messages change.
            guard ids.contains(message.gmailId) else { return message }
            add = a
            remove = r
        case .sequence(let steps):
            return steps.reduce(message) { applyingLocalEdit($1, to: $0) }
        }
        var edited = message
        edited.labelIds = applyLabelDelta(labelIds: message.labelIds, add: add, remove: remove)
        if add.contains("UNREAD") || remove.contains("UNREAD") {
            edited.isUnread = labelIdsContain(edited.labelIds, "UNREAD")
        }
        return edited
    }

    /// `edits` in order, each to the messages that existed when it was
    /// made (dated at or before it): a message that arrived later is new
    /// mail, untouched by an earlier archive or mark-read. Pure — unit-tested.
    static func applyingLocalEdits(_ edits: [LocalThreadEdits.Edit],
                                   to messages: [Message]) -> [Message] {
        // shortcut: Gmail's internalDate against this Mac's clock, no margin.
        // A skewed clock can misplace a message received within seconds of
        // the edit; a margin would hide real replies arriving just after it.
        edits.reduce(messages) { current, edit in
            current.map { $0.date <= edit.at ? applyingLocalEdit(edit.change, to: $0) : $0 }
        }
    }

    // MARK: - Bounded concurrency

    /// Runs `fetch` over `ids` with at most `concurrency` tasks in flight.
    /// Each non-nil result is handed to `onValue` serially as it arrives
    /// (never from a concurrent child). Nil from `fetch` means "skip"
    /// (failed download). Empty `ids` is a no-op. Extracted so tests can
    /// inject a fetcher and assert peak concurrency + full coverage.
    static func withBoundedConcurrency<ID: Sendable, Value: Sendable>(
        ids: [ID],
        concurrency: Int = 8,
        fetch: @Sendable @escaping (ID) async -> Value?,
        onValue: (Value) async throws -> Void
    ) async rethrows {
        guard !ids.isEmpty else { return }
        let limit = max(1, concurrency)
        try await withThrowingTaskGroup(of: Value?.self) { group in
            var pending = 0
            var iterator = ids.makeIterator()
            func addNext() {
                if let id = iterator.next() {
                    group.addTask { await fetch(id) }
                    pending += 1
                }
            }
            for _ in 0..<min(limit, ids.count) { addNext() }
            while pending > 0 {
                let value = try await group.next()!
                pending -= 1
                if let value {
                    try await onValue(value)
                }
                addNext()
            }
        }
    }

    // MARK: - Local writes

    /// Messages per write transaction on backfill / full-fetch paths.
    /// Tuned to amortize SQLCipher commit cost without holding huge buffers.
    static let writeChunkSize = 32

    /// Full-body parse slice. Parallel parse holds every parsed message of
    /// its input at once; 128 keeps several cores busy while bounding peak
    /// memory to a fraction of a 500-message list page.
    static let parseSliceSize = 128

    /// Index ranges, not copies: only the slice being parsed is copied.
    static func parseSliceRanges(count: Int) -> [Range<Int>] {
        stride(from: 0, to: count, by: parseSliceSize).map {
            $0..<min($0 + parseSliceSize, count)
        }
    }

    /// Parsed message + attachment rows ready for a batched local write.
    struct PendingUpsert {
        let message: Message
        let attachments: [AttachmentRow]
        /// When true (metadata-format history refresh), update the message row
        /// only — leave `message_body` and attachment rows untouched so a
        /// payload-less get cannot wipe already-cached bodies.
        var headersOnly: Bool = false
    }

    /// Writes a batch of messages (and attachments) in the caller's open
    /// transaction. Does NOT derive thread rows — callers batch that via
    /// `deriveThreads(for:)` once all messages in the sync pass are upserted.
    ///
    /// **Failure behavior:** if any row fails, the whole chunk rolls back with
    /// the transaction (earlier committed chunks are unaffected). Safe for
    /// retry of the failed chunk.
    ///
    /// Returns the set of thread keys touched. Empty `items` is a no-op.
    @discardableResult
    static func upsertPending(_ db: Database, items: [PendingUpsert]) throws -> Set<String> {
        var keys = Set<String>()
        for item in items {
            var msg = item.message
            let existing = try Message.fetchOne(db, key: msg.id)
            if item.headersOnly {
                // Preserve body + attachments; keep hasAttachment if metadata
                // reported none (empty payload always looks attachment-free).
                if let existing {
                    if !msg.hasAttachment { msg.hasAttachment = existing.hasAttachment }
                    // A metadata payload that omitted headers must not wipe a
                    // recorded List-Unsubscribe. Empty incoming + recorded
                    // existing → keep. A real parse with no header stores "".
                    if (msg.listUnsubscribe ?? "").isEmpty,
                       let kept = existing.listUnsubscribe, !kept.isEmpty {
                        msg.listUnsubscribe = existing.listUnsubscribe
                        msg.listUnsubscribePost = existing.listUnsubscribePost
                    }
                    // Same rule for Reply-To.
                    if (msg.replyToHeader ?? "").isEmpty,
                       let kept = existing.replyToHeader, !kept.isEmpty {
                        msg.replyToHeader = kept
                    }
                    if (msg.deliveredTo ?? "").isEmpty,
                       let kept = existing.deliveredTo, !kept.isEmpty {
                        msg.deliveredTo = kept
                    }
                    if (msg.precedence ?? "").isEmpty,
                       let kept = existing.precedence, !kept.isEmpty {
                        msg.precedence = kept
                    }
                    // A metadata read cannot see the structure: what a full
                    // read found stands, ciphertext snippet not restored.
                    if existing.isEncrypted == true {
                        msg.isEncrypted = true
                        msg.snippet = existing.snippet
                    }
                    // Same for the PGP/MIME structure: a metadata payload has
                    // no parts, so what the full read recorded stands.
                    msg.isPGPMIME = existing.isPGPMIME
                    // Nor the reaction part.
                    msg.reactionEmoji = existing.reactionEmoji
                    msg.reactionTo = existing.reactionTo
                }
                msg.bodyText = ""
                msg.bodyHTML = nil
                try writeMessageRow(db, msg, existing: existing)
                keys.insert(msg.threadId)
                continue
            }
            // Split body into message_body (v24); keep on-row columns empty so
            // header projections stay cheap under SQLCipher.
            let bodyText = msg.bodyText
            let bodyHTML = msg.bodyHTML
            msg.bodyText = ""
            msg.bodyHTML = nil
            try writeMessageRow(db, msg, existing: existing)
            try MessageBody(messageId: msg.id, bodyText: bodyText, bodyHTML: bodyHTML).save(db)
            // Cached inline images of the old content cascade with the
            // attachment rows replaced here (`InlineImageCache`).
            try AttachmentRow.filter(Column("messageId") == item.message.id).deleteAll(db)
            for att in item.attachments {
                try att.insert(db)
            }
            keys.insert(item.message.threadId)
        }
        return keys
    }

    /// `upsertPending`, then the touched threads re-derived, in the caller's
    /// one transaction: a stored message never waits for its thread row.
    /// `localEdits` names, for the touched keys, the edits to lay over them
    /// (`LocalThreadEdits`). Pure over a `Database` — unit-tested.
    @discardableResult
    static func upsertDerivingThreads(
        _ db: Database, items: [PendingUpsert], accountId: String,
        localEdits: (Set<String>) -> [String: [LocalThreadEdits.Edit]] = { _ in [:] }
    ) throws -> Set<String> {
        let keys = try upsertPending(db, items: items)
        try deriveThreads(db, for: keys, accountId: accountId, localEdits: localEdits(keys))
        return keys
    }

    /// Insert, or update only the columns that changed.
    ///
    /// A full-row `save` names every column in its UPDATE, so the v40 FTS
    /// trigger (`AFTER UPDATE OF subject, fromHeader, toHeader, ccHeader`)
    /// fired — deleting and re-inserting the message's FTS entry — even for
    /// a label-only change or an identical replay. `updateChanges` writes
    /// only the differing columns (nothing at all when the row is equal), so
    /// the trigger fires only when an indexed header really changed.
    private static func writeMessageRow(_ db: Database, _ msg: Message,
                                        existing: Message?) throws {
        if let existing {
            try msg.updateChanges(db, from: existing)
        } else {
            try msg.insert(db)
        }
    }

    /// Commits `items` in one write transaction and unions thread keys into
    /// `touchedKeys`, then clears the buffer.
    ///
    /// `derivingThreads`: also re-derive the touched threads in the same
    /// transaction (backfill). A pass stopped anywhere then never leaves a
    /// stored message whose thread row is missing or out of date — the next
    /// listing skips stored ids, so nothing else would fix it.
    private func flushUpserts(_ items: inout [PendingUpsert],
                              into touchedKeys: inout Set<String>,
                              derivingThreads: Bool = false) async throws {
        guard !items.isEmpty else { return }
        let batch = items  // copy: escaping write closure cannot capture inout
        let mark = derivingThreads ? passEditMark : nil
        let keys = try await PerfMetrics.measureAsync(.syncFlush, meta: "n=\(batch.count)") {
            try await db.write { [accountId] db in
                guard derivingThreads else { return try Self.upsertPending(db, items: batch) }
                return try Self.upsertDerivingThreads(db, items: batch, accountId: accountId) {
                    keys in mark.map {
                        LocalThreadEdits.shared.changes(since: $0, threadIds: keys)
                    } ?? [:]
                }
            }
        }
        MemoryRelief.shared.notePeak()
        // Derived here: recorded like `deriveThreads(for:)` records.
        if derivingThreads { touchedThreadIds.formUnion(keys) }
        touchedKeys.formUnion(keys)
        items.removeAll(keepingCapacity: true)
    }

    /// Re-derives exactly the threads named by `keys` — once each — in a
    /// single write transaction. This is the batched replacement for calling
    /// per-message thread derivation once per touched message: however many
    /// messages in the sync batch belong to a given thread, that thread's
    /// row is fetched-and-saved exactly once. Static and takes an explicit
    /// `derivationCount` callback (invoked once per key) so tests can verify
    /// the collapse directly against an isolated in-memory database, the
    /// same pattern used by `pruneMessages`.
    ///
    /// Large key sets (a full backfill, a window change, a rebuild) commit
    /// in chunks of `deriveChunkSize` threads so the writer is released
    /// between chunks and user actions (mark read, archive) are not queued
    /// behind one multi-second transaction. Splitting adds no new failure
    /// state: the message rows these keys cover were already committed by
    /// earlier `flushUpserts` transactions, so a crash between two derive
    /// chunks leaves the same "messages written, thread not yet derived"
    /// state a crash between flush and derive always could. historyId is
    /// committed only after this returns, as before.
    ///
    /// `applyingLocalEdits`: lay the user's edits made since this pass began
    /// over the downloaded messages (`LocalThreadEdits`), so a backfill page
    /// cannot undo an archive, star or read made while the pass runs.
    private func deriveThreads(for keys: Set<String>,
                               applyingLocalEdits: Bool = true) async throws {
        guard !keys.isEmpty else { return }
        let mark = applyingLocalEdits ? passEditMark : nil
        for chunk in Self.deriveChunks(keys) {
            let chunkKeys = Set(chunk)
            try await db.write { [accountId] db in
                // Read inside the write: an edit recorded up to here is
                // either applied now or already in the thread row.
                let edits = mark.map {
                    LocalThreadEdits.shared.changes(since: $0, threadIds: chunkKeys)
                } ?? [:]
                try Self.deriveThreads(db, for: chunkKeys, accountId: accountId,
                                       localEdits: edits)
            }
            // Single choke point for message-row writes: everything that
            // rewrites messages re-derives their threads here, so recording
            // the keys once covers backfill, history catch-up, window changes
            // and search. Per chunk, so a later chunk's failure still reports
            // the threads that did change.
            touchedThreadIds.formUnion(chunkKeys)
        }
    }

    /// Threads re-derived per write transaction in `deriveThreads(for:)`.
    static let deriveChunkSize = 500

    /// Splits thread keys into runs of at most `deriveChunkSize`. Sorted so
    /// the chunking is deterministic (Set order is not).
    static func deriveChunks(_ keys: Set<String>) -> [ArraySlice<String>] {
        let sorted = keys.sorted()
        return stride(from: 0, to: sorted.count, by: deriveChunkSize).map {
            sorted[$0..<min($0 + deriveChunkSize, sorted.count)]
        }
    }

    static func deriveThreads(_ db: Database, for keys: Set<String>, accountId: String,
                             localEdits: [String: [LocalThreadEdits.Edit]] = [:],
                             derivationCount: (() -> Void)? = nil) throws {
        guard !keys.isEmpty else { return }
        // Once per call: the account's addresses for the personal level.
        let own = try OwnAddresses.of(db, accountId: accountId)
        for chunk in deriveChunks(keys) {
            // Snapshot metadata on the caller's connection/transaction. Fetching
            // it once per bounded chunk avoids two extra SELECTs per thread.
            let ids = Array(chunk)
            let existingThreads = try MailThread.filter(ids.contains(Column("id"))).fetchAll(db)
            let existingById = Dictionary(uniqueKeysWithValues: existingThreads.map { ($0.id, $0) })
            let labels = try ThreadLabel.filter(ids.contains(Column("threadId")))
                .order(Column("labelId")).fetchAll(db)
            let labelsByThread = Dictionary(grouping: labels, by: \.threadId)
            let mutes = try MutedThread
                .filter(Column("accountId") == accountId)
                .filter(ids.map { String($0.split(separator: ":").last ?? "") }
                    .contains(Column("gmailThreadId")))
                .fetchAll(db)
            let muteByThread = Dictionary(uniqueKeysWithValues: mutes.map { ($0.gmailThreadId, $0) })

            for threadKey in chunk {
                let gmailThreadId = String(threadKey.split(separator: ":").last ?? "")
                var messages = try Message
                    .filter(Column("threadId") == threadKey)
                    .order(Column("date").desc)
                    .fetchAll(db)
                if let threadEdits = localEdits[threadKey] {
                    // In memory only: message rows keep Gmail's last known
                    // labels, the source a refused edit reverts from.
                    messages = applyingLocalEdits(threadEdits, to: messages)
                }
                let existing = existingById[threadKey]
                // Muted on this Mac (`MutedThreads`): later mail skips the
                // Inbox, as in Gmail. The record, not the row, says muted: a
                // row deleted by a prune comes back muted.
                let mute = muteByThread[gmailThreadId]
                let verdict = mute.map {
                    MutedThreads.verdict($0, accountId: accountId, messages: messages)
                }
                if let mute, let verdict { try MutedThreads.settle(db, mute, verdict: verdict) }
                messages = MutedThreads.applying(verdict?.filed ?? [], to: messages)
                derivationCount?()
                guard var thread = deriveThread(
                    threadKey: threadKey, gmailThreadId: gmailThreadId,
                    accountId: accountId, messages: messages, existing: existing,
                    ownAddresses: own) else { continue }
                thread.mutedAt = verdict?.unmute == false ? mute?.mutedAt : nil
                // Most touched threads come out identical (a label-only change on
                // an old message, a replayed history record). Skipping the no-op
                // UPDATE saves a page rewrite (and its SQLCipher encrypt + HMAC)
                // plus the index updates on every thread column.
                if thread != existing {
                    try thread.save(db)
                }
                // Still reconciled when the row is unchanged: it is a read-only
                // no-op when the junction already matches, and this pass is what
                // heals a junction that drifted from labelIds.
                try ThreadLabels.rewrite(
                    db, threadId: thread.id, labelIds: thread.labelIds,
                    existingLabelIds: labelsByThread[thread.id]?.map(\.labelId) ?? [])
            }
        }
    }

    /// Derives a thread row from its messages (sorted newest first).
    /// Pure — exercised directly by the test suite.
    static func deriveThread(threadKey: String, gmailThreadId: String, accountId: String,
                             messages every: [Message], existing: MailThread?,
                             ownAddresses: Set<String>? = nil) -> MailThread? {
        guard !every.isEmpty else { return nil }
        // Discarded drafts are DRAFT+TRASH on individual messages. A naive
        // union would pin inTrash and hide the live conversation from Inbox
        // (Anna / Fund Expense case). Same for inDrafts — only live drafts.
        let trashDraft = trashDraftFlags(messages: every)
        // A live conversation is shown and counted without its trashed
        // messages (`TrashedMessages`); only the label union keeps them.
        let messages = TrashedMessages.shown(every, threadInTrash: trashDraft.inTrash)
        // A reaction counts like a reply for the conversation's place, read
        // state, date and snippet, as in Gmail (DEC-165), but is not one of
        // its messages (DEC-133): subject, participants and count skip it.
        let shown = EmailReaction.split(messages).shown
        guard !shown.isEmpty, let newest = messages.first else { return nil }
        let unionLabels = Set(every.flatMap { $0.labelIds.split(separator: " ").map(String.init) })
        let allLabels = Set(messages.flatMap { $0.labelIds.split(separator: " ").map(String.init) })
        // Primary vs Promotions/Social tabs: newest INBOX-bearing message wins.
        // Union of all historical labels would pin a personal reply under
        // Promotions forever when an older archived invite still carries
        // CATEGORY_PROMOTIONS (Gmail Primary surfaces the conversation).
        let tabs = tabCategoryFlags(messages: messages)

        // Participants in chronological order, deduped, own account as "me".
        var seen = Set<String>()
        var participants: [String] = []
        for m in shown.reversed() {
            let sender = MessageParser.emailAddress(m.fromHeader)
            let name = sender == accountId ? "me" : MessageParser.displayName(fromHeader: m.fromHeader)
            let short = name.split(separator: " ").first.map(String.init) ?? name
            if seen.insert(short).inserted { participants.append(short) }
        }

        return MailThread(
            id: threadKey,
            accountId: accountId,
            gmailThreadId: gmailThreadId,
            subject: shown.last?.subject.isEmpty == false ? shown.last!.subject : shown[0].subject,
            snippet: newest.snippet,
            fromDisplay: MessageParser.displayName(fromHeader: newest.fromHeader),
            // Newest any message — Sent/Drafts/search/row timestamps need this.
            lastDate: newest.date,
            isUnread: messages.contains { $0.isUnread },
            isStarred: allLabels.contains("STARRED"),
            inInbox: allLabels.contains("INBOX"),
            inTrash: trashDraft.inTrash,
            // Full union still powers search / label chips; tab denorm is separate.
            labelIds: unionLabels.sorted().joined(separator: " "),
            // Local snooze; Gmail-style wake on new *inbound* activity only.
            snoozeUntil: preservedSnoozeUntil(
                existing: existing, messages: messages, accountId: accountId),
            participants: participants.joined(separator: " .. "),
            messageCount: shown.count,
            hasAttachment: shown.contains { $0.hasAttachment },
            reminderAt: existing?.reminderAt,
            reminderSetAt: existing?.reminderSetAt,
            inSent: allLabels.contains("SENT"),
            inDrafts: trashDraft.inDrafts,
            inPromotions: tabs.promotions,
            inSocial: tabs.social,
            inSpam: allLabels.contains("SPAM"),
            fromEmail: MessageParser.emailAddress(newest.fromHeader).lowercased(),
            allFromEmails: ThreadLabels.allFromEmails(from: messages),
            // Inbox-only sort / remind-if-no-reply. Nil when pure outbound so
            // own follow-ups never look like "they replied."
            lastInboundDate: lastInboundDate(messages: messages, accountId: accountId),
            mutedAt: existing?.mutedAt,
            isEncrypted: messages.contains { $0.isEncrypted == true },
            personalLevel: messages.first { !isOwnOutbound($0, accountEmail: accountId.lowercased()) }
                .map { PersonalLevel.of(to: $0.toHeader, cc: $0.ccHeader,
                                        listUnsubscribe: $0.listUnsubscribe,
                                        own: ownAddresses ?? [accountId.lowercased()]).rawValue } ?? 0
        )
    }

    /// Thread-level trash / drafts denorm from per-message labels.
    ///
    /// Gmail keeps discarded drafts as `DRAFT TRASH` on those messages while
    /// the conversation stays in Inbox. A historical union of TRASH would hide
    /// the thread from Inbox / All Mail / badges (`inInbox && !inTrash`).
    ///
    /// - **inTrash**: every message is trashed (also discarded-compose-only
    ///   threads that never left drafts). As in Gmail, any message outside
    ///   the trash keeps the conversation live: mail arriving in a trashed
    ///   conversation brings it back to the Inbox, and a draft left outside
    ///   the trash stays in Drafts. Its trashed messages stay trashed and are
    ///   left out of the live conversation (`TrashedMessages`).
    /// - **inDrafts**: any live draft (`DRAFT` without `TRASH`).
    /// Pure — unit-tested. Also used by migration v30.
    static func trashDraftFlags(messages: [Message]) -> (inTrash: Bool, inDrafts: Bool) {
        trashDraftFlags(labelIdStrings: messages.map(\.labelIds))
    }

    /// Same rule as `trashDraftFlags(messages:)`, taking space-separated
    /// `labelIds` strings. Used by migration v30 so it never decodes the live
    /// `Message` record against a frozen schema.
    static func trashDraftFlags(labelIdStrings: [String]) -> (inTrash: Bool, inDrafts: Bool) {
        guard !labelIdStrings.isEmpty else { return (false, false) }
        var anyLiveDraft = false
        var allTrashed = true
        for s in labelIdStrings {
            let labs = Set(s.split(whereSeparator: \.isWhitespace).map(String.init))
            let hasTrash = labs.contains("TRASH")
            if labs.contains("DRAFT") && !hasTrash { anyLiveDraft = true }
            if !hasTrash { allTrashed = false }
        }
        return (inTrash: allTrashed, inDrafts: anyLiveDraft)
    }

    /// Local `snoozeUntil` across re-derives, with Gmail-style wake-on-reply.
    ///
    /// DreaMail snooze is client-side (API has no snooze field). Clears when:
    /// - **Inbound advances** (`lastInboundDate`) — reply while sleeping.
    /// - **Ghost heal**: pre-fix rows kept `snoozeUntil` after a reply
    ///   re-added INBOX (`inInbox == true` while still "sleeping"). DreaMail
    ///   snooze always strips INBOX, so that combo means already woken.
    /// - **Trash / spam on Gmail**: the wake sweep would otherwise put INBOX
    ///   back on a conversation the user threw away.
    /// - **INBOX back on Gmail**: Gmail had confirmed the snooze's archive
    ///   (`existing.labelIds` without INBOX) and now reports INBOX again —
    ///   moved to Inbox in Gmail Web, on the phone or on another Mac. Before
    ///   that confirmation INBOX is just the not-yet-synced snooze, so keep.
    /// Does not clear on draft saves, pure SENT, or prune→backfill count churn.
    /// Pure — unit-tested.
    static func preservedSnoozeUntil(
        existing: MailThread?, messages: [Message], accountId: String
    ) -> Date? {
        guard let existing, let until = existing.snoozeUntil else { return nil }
        // Pre-fix ghost: reply restored INBOX but left snoozeUntil set.
        if existing.inInbox { return nil }
        if trashDraftFlags(messages: messages).inTrash { return nil }
        if messages.contains(where: { labelIdsContain($0.labelIds, "SPAM") }) { return nil }
        if !labelIdsContain(existing.labelIds, "INBOX"),
           messages.contains(where: { labelIdsContain($0.labelIds, "INBOX") }) {
            return nil
        }
        let inbound = lastInboundDate(messages: messages, accountId: accountId)
        guard let inbound else { return until }  // still pure outbound
        if let prior = existing.lastInboundDate {
            // Strictly newer inbound → wake (reply arrived while sleeping).
            if inbound > prior { return nil }
            return until
        }
        // Was pure outbound when snoozed; first inbound wakes.
        return nil
    }

    /// Tab placement for the Promotions / Social rows (and an Inbox hide of them).
    ///
    /// Uses the **newest message that currently has INBOX**. Gmail keeps
    /// `CATEGORY_PROMOTIONS` on old no-reply invites after a human reply
    /// re-adds INBOX only on the new messages; Primary should follow the live
    /// inbox-bearing classification, not the historical union.
    ///
    /// When nothing has INBOX (fully archived / trash-only / spam-only), falls
    /// back to the newest message so All Mail and category chips stay coherent.
    /// `messages` must be newest-first (same order as `deriveThread`).
    /// Pure — unit-tested.
    static func tabCategoryFlags(messages: [Message]) -> (promotions: Bool, social: Bool) {
        tabCategoryFlags(labelIdStrings: messages.map(\.labelIds))
    }

    /// Same rule as `tabCategoryFlags(messages:)`, taking space-separated
    /// `labelIds` strings newest-first. Used by migration v27 so it never
    /// decodes the live `Message` record against a frozen schema.
    /// Pure — unit-tested.
    static func tabCategoryFlags(labelIdStrings: [String]) -> (promotions: Bool, social: Bool) {
        guard !labelIdStrings.isEmpty else { return (false, false) }
        let source = labelIdStrings.first(where: { labelIdsContain($0, "INBOX") })
            ?? labelIdStrings[0]
        return (
            promotions: labelIdsContain(source, "CATEGORY_PROMOTIONS"),
            social: labelIdsContain(source, "CATEGORY_SOCIAL")
        )
    }

    /// Token match on a space-separated `labelIds` string (not substring).
    static func labelIdsContain(_ labelIds: String, _ label: String) -> Bool {
        labelIds.split(whereSeparator: \.isWhitespace).contains { $0 == label }
    }

    /// Newest non-outbound message date, or nil when the thread is pure
    /// outbound (new compose / sent-only). Messages newest-first.
    static func lastInboundDate(messages: [Message], accountId: String) -> Date? {
        let account = accountId.lowercased()
        for m in messages {
            if isOwnOutbound(m, accountEmail: account) { continue }
            return m.date
        }
        return nil
    }

    /// True when this message should not move inbox position or cancel a
    /// "remind if no reply" timer. Pure outbound only — SENT+INBOX (self
    /// echo / reply-all including you) still counts as activity.
    static func isOwnOutbound(_ m: Message, accountEmail: String) -> Bool {
        let labs = Set(m.labelIds.split(whereSeparator: \.isWhitespace).map(String.init))
        if labs.contains("DRAFT") { return true }
        // Gmail marks your sends SENT and usually omits INBOX on the sent row.
        if labs.contains("SENT") && !labs.contains("INBOX") { return true }
        // From the mailbox primary without INBOX (some clients omit SENT).
        // Send-as aliases rely on the SENT label above — MailStore's identity
        // list is not available inside pure derive.
        let from = MessageParser.emailAddress(m.fromHeader).lowercased()
        if from == accountEmail && !labs.contains("INBOX") { return true }
        return false
    }

    /// Re-derives the cached threads holding an emoji reaction, once, so
    /// those derived before DEC-165 take the reaction's place and state.
    /// Not those with a queued edit: their message rows predate it.
    func rederiveReactionThreads() async throws {
        let keys = try await db.read { [accountId] db in
            Set(try String.fetchAll(db, sql: """
                SELECT DISTINCT threadId FROM message WHERE accountId = ? AND reactionEmoji IS NOT NULL
                AND threadId NOT IN (SELECT ? || ':' || gmailThreadId FROM pendingThreadOp WHERE accountId = ?)
                """, arguments: [accountId, accountId, accountId]))
        }
        try await deriveThreads(for: keys)
    }

    /// Once: a message whose only files are images its body shows through
    /// `cid:` is not an attachment (Gmail), so its flag, and its thread's,
    /// drop without a re-fetch. Rows and bodies are already stored.
    func clearInlineOnlyAttachmentFlags() async throws {
        // Read first, off the write lock; one short write after.
        let found: (ids: [String], keys: Set<String>) = try await db.read { [accountId] db in
            let candidates = try Row.fetchAll(db, sql: """
                SELECT m.id, m.threadId FROM message m
                WHERE m.accountId = ? AND m.hasAttachment = 1 AND m.labelIds NOT LIKE '%DRAFT%'
                AND EXISTS (SELECT 1 FROM attachment a WHERE a.messageId = m.id
                            AND a.contentId IS NOT NULL AND a.mimeType LIKE 'image/%')
                """, arguments: [accountId])
            var ids: [String] = [], keys = Set<String>()
            for row in candidates {
                let id: String = row["id"]
                // A bad row is skipped, never a reason to stop for good.
                guard let rows = try? AttachmentRow.filter(Column("messageId") == id).fetchAll(db),
                      let html = (try? MessageBody.fetchOne(db, key: id))?.bodyHTML,
                      CIDImageInliner.listed(rows, html: html).isEmpty else { continue }
                ids.append(id)
                keys.insert(row["threadId"])
            }
            return (ids, keys)
        }
        guard !found.ids.isEmpty else { return }
        try await db.write { db in
            for chunk in Self.sqlChunks(found.ids) {
                try db.execute(sql: """
                    UPDATE message SET hasAttachment = 0
                    WHERE id IN (\(Self.placeholders(chunk.count))) AND hasAttachment = 1
                    """, arguments: StatementArguments(Array(chunk)))
            }
        }
        // Not the threads with a queued edit: their rows predate it.
        let pending = try await db.read { [accountId] db in
            Set(try String.fetchAll(db, sql: """
                SELECT ? || ':' || gmailThreadId FROM pendingThreadOp WHERE accountId = ?
                """, arguments: [accountId, accountId]))
        }
        try await deriveThreads(for: found.keys.subtracting(pending))
    }

    /// Recomputes every thread row for this account from scratch (used by
    /// schema-upgrade rebuilds and after a local prune, where the affected
    /// set is effectively "everything").
    private func rebuildThreads() async throws {
        let keys = try await db.read { [accountId] db in
            Set(try String.fetchAll(db, sql: """
                SELECT DISTINCT threadId FROM message WHERE accountId = ?
                """, arguments: [accountId]))
        }
        try await removeOrphanedThreads()
        try await deriveThreads(for: keys)
        // The surviving keys say nothing about the threads that were just
        // pruned away, so their cached payloads can only be dropped wholesale.
        contentFullyRebuilt = true
    }

    /// Deletes thread rows whose messages are all gone.
    private func removeOrphanedThreads(for keys: Set<String>? = nil) async throws {
        try await db.write { [accountId] db in
            if let keys {
                try Self.removeOrphanedThreads(db, accountId: accountId, keys: keys)
            } else {
                try db.execute(sql: """
                    DELETE FROM thread WHERE accountId = ?
                    AND id NOT IN (SELECT DISTINCT threadId FROM message WHERE accountId = ?)
                    """, arguments: [accountId, accountId])
            }
        }
    }
}
