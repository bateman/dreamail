import Foundation
import GRDB

extension MailStore {
    /// Settings → Diagnostics: the report built from the current state and
    /// the redacted log (`DiagnosticsReport`). Read only; sends nothing.
    /// `chat`: the Chat build switch, passed in because only a few files may
    /// name Chat code (DEC-121, `ChatConnectTests`).
    func diagnosticsReport(chat: Bool, now: Date = Date()) async -> String {
        let pool = db
        let queuedEdits: [String: Int] = (try? await pool.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT accountId, COUNT(*) AS n FROM pendingThreadOp GROUP BY accountId
                """)
            return Dictionary(uniqueKeysWithValues: rows.map { ($0["accountId"] as String, $0["n"] as Int) })
        }) ?? [:]
        let logLines = await Task.detached { DiagnosticLog.readLines() }.value
        let info = Bundle.main.infoDictionary
        let rows = self.accounts.map { account in
            let id = account.id
            let scheduled = scheduledSends.filter { $0.accountId == id }
            let due = scheduled.filter { $0.sendAt <= now }
            return DiagnosticsReport.Account(
                id: id,
                lastSuccess: lastSyncByAccount[id],
                failed: syncHealth.failedAccounts.contains(id),
                needsReauth: accountsNeedingReauth.contains(id),
                lastError: lastSyncError[id],
                undownloaded: syncHealth.undownloaded[id] ?? 0,
                outboxDrafts: localDrafts.filter { $0.accountId == id }.count,
                queuedEdits: queuedEdits[id] ?? 0,
                dueSends: due.map { $0.id.flatMap { scheduledSendHolds[$0]?.hold } },
                laterSends: scheduled.count - due.count)
        }
        var appleSilicon = false
        #if arch(arm64)
        appleSilicon = true
        #endif
        return DiagnosticsReport.build(.init(
            version: info?["CFBundleShortVersionString"] as? String ?? "?",
            build: info?["CFBundleVersion"] as? String ?? "?",
            commit: (info?["DreaMailCommit"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "?",
            macOS: ProcessInfo.processInfo.operatingSystemVersionString,
            appleSilicon: appleSilicon,
            ai: AIFeatures.isEnabled,
            aiProviderKinds: AIFeatures.isEnabled ? LLMProviderStore.load().map(\.kind.rawValue) : [],
            calendar: CalendarFeatures.isEnabled,
            chat: chat,
            pgp: openPGP.enabled,
            mcp: mcpRunning,
            offline: isOffline,
            accounts: rows,
            logLines: logLines,
            now: now))
    }
}
