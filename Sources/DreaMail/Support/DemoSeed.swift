import Foundation
import GRDB

/// Fills the database with realistic but entirely fictional mail
/// so the app can be screenshotted for the README without touching a real
/// Gmail account. Everything here is fake — names, addresses, and bodies are
/// invented — so nothing private can leak into a screenshot.
///
/// Activated by launching Debug with `DREAMAIL_DEMO=1` (see `make demo`) or by
/// choosing “Try demo inbox” during first-run setup. The persisted path is
/// allowed only while there are no real accounts, and exiting removes the
/// fictional mailbox again.
enum DemoSeed {
    private static let defaultsKey = "demoModeEnabled"

    /// Two deliberately different notions of "demo" live here:
    /// - `isActive` (env var OR this persisted flag) drives the fictional
    ///   inbox itself, including onboarding's "Try demo inbox" in a real,
    ///   signed build — where adding a real account must stay possible.
    /// - The account-add / fixture-key guards key ONLY off the env var
    ///   (`AppDatabase.usesFixtureDatabaseKey`), so an ad-hoc `make run`
    ///   process can never touch real OAuth data while a signed build's
    ///   demo inbox can still be replaced by a real account.
    static var isActive: Bool {
        ProcessInfo.processInfo.environment["DREAMAIL_DEMO"] == "1"
            || UserDefaults.standard.bool(forKey: defaultsKey)
    }

    static let account = "you@example.com"
    /// A second, empty account for UI tests of the multi-account rail
    /// (`DREAMAIL_UI_TEST=1` with `DREAMAIL_DEMO_SECOND_ACCOUNT=1`).
    static let secondAccount = "zoe@example.com"

    static func owns(_ id: String) -> Bool { id == account || id == secondAccount }

    /// What the demo account's Gmail returns for its signature: imported at
    /// launch by the same code as a real account's (no network).
    /// With `DREAMAIL_UI_TEST=1`, `DREAMAIL_DEMO_SIGNATURE=long` adds lines
    /// past the compose block's height limit, as a full postal signature.
    static func gmailSignatures(environment: [String: String]) -> [String: String] {
        var html = "<div dir=\"ltr\">Alex Rivera<br><b>Example Studio</b><br>"
            + "<a href=\"https://example.com\">example.com</a>"
        html += extraSignatureLines(environment: environment).map { "<br>\($0)" }.joined()
        return [account: html + "</div>"]
    }

    /// The same signature as Gmail writes it in a text part it makes from
    /// the HTML (a draft saved in Gmail web).
    static func gmailSignatureText(environment: [String: String]) -> String {
        (["Alex Rivera", "*Example Studio*", "example.com <https://example.com>"]
            + extraSignatureLines(environment: environment)).joined(separator: "\n")
    }

    private static func extraSignatureLines(environment: [String: String]) -> [String] {
        guard environment["DREAMAIL_UI_TEST"] == "1", environment["DREAMAIL_DEMO_SIGNATURE"] == "long" else {
            return []
        }
        return (1...14).map { "Example line \($0)" }
    }
    static let vipSenders: Set<String> = ["dana@brightloop.io", "priya@example.edu"]

    // MARK: - Older pages (DEC-124)

    /// UI tests only (`DREAMAIL_UI_TEST=1` with `DREAMAIL_DEMO_OLDER=1`): the
    /// demo inbox has older conversations "on Gmail", past the window, served
    /// a page at a time as the list scrolls to its end.
    static var servesOlderPages: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["DREAMAIL_UI_TEST"] == "1" && env["DREAMAIL_DEMO_OLDER"] == "1"
    }

    /// Pages the fictional Gmail holds past the window.
    static let olderPageCount = 2

    /// Stores the page `pageToken` names ("1", "2", …; nil is the first) of
    /// fictional inbox conversations dated 120 days ago and older, like
    /// `SyncEngine.fetchOlderPage`, and returns the next token.
    static func olderPage(_ db: DatabasePool, pageToken: String?,
                          onChunk: (@Sendable (Set<String>) -> Void)?) async throws
        -> SyncEngine.OlderPage {
        let page = pageToken.flatMap(Int.init) ?? 0
        guard page < olderPageCount else {
            return SyncEngine.OlderPage(nextPageToken: nil, storedThreads: 0)
        }
        let messages = olderMessages(page: page)
        let keys = try await db.write { database -> Set<String> in
            _ = try SyncEngine.upsertPending(
                database, items: messages.map { .init(message: $0, attachments: []) })
            let keys = Set(messages.map(\.threadId))
            try SyncEngine.deriveThreads(database, for: keys, accountId: account)
            return keys
        }
        onChunk?(keys)
        let next = page + 1 < olderPageCount ? String(page + 1) : nil
        return SyncEngine.OlderPage(nextPageToken: next, storedThreads: keys.count)
    }

    /// One fictional older page: `OlderMail.pageSize` inbox conversations,
    /// one a day, from 120 days ago back.
    static func olderMessages(page: Int) -> [Message] {
        (0..<OlderMail.pageSize).map { i in
            let n = page * OlderMail.pageSize + i
            let t = "older\(n)"
            return Message(
                id: "\(account):m_\(t)", accountId: account, gmailId: "m_\(t)",
                threadId: "\(account):\(t)",
                fromHeader: "Archive Example <archive@example.com>",
                toHeader: "Alex Rivera <\(account)>", ccHeader: "",
                subject: "Older example \(n + 1)",
                date: Date().addingTimeInterval(-Double(120 + n) * 86_400),
                snippet: "An older conversation loaded from Gmail.",
                bodyText: "An older conversation loaded from Gmail.", bodyHTML: nil,
                messageIdHeader: "<\(t)@example.com>", referencesHeader: "",
                labelIds: "INBOX", isUnread: false, hasAttachment: false)
        }
    }

    static func canActivate(accountIDs: [String]) -> Bool {
        accountIDs.allSatisfy(owns)
    }

    @discardableResult
    static func activate(_ db: DatabasePool) -> Bool {
        guard let existing = accountIDs(in: db), canActivate(accountIDs: existing),
              seed(db) else { return false }
        UserDefaults.standard.set(true, forKey: defaultsKey)
        return true
    }

    /// Removes only rows owned by the fictional account. This remains safe if
    /// an older build accidentally allowed a real account to coexist with it.
    @discardableResult
    static func deactivate(_ db: DatabasePool) -> Bool {
        guard clearDemoData(db) else { return false }
        UserDefaults.standard.removeObject(forKey: defaultsKey)
        return true
    }

    /// Wipes demo-owned mail tables and inserts a fresh inbox. Idempotent:
    /// every demo launch reseeds from scratch, so screenshots are deterministic.
    /// If a transactional reseed fails, an existing fixture is still safe to
    /// show offline because rollback restores it in full.
    @discardableResult
    static func seedIfRequested(_ db: DatabasePool) -> Bool {
        guard isActive else { return false }
        // A read failure is not an empty database. Abort instead of treating
        // uncertainty as permission to modify persistent mail state.
        guard let existing = accountIDs(in: db) else { return false }
        guard canActivate(accountIDs: existing) else {
            NSLog("DreaMail: demo seed skipped — a real account is signed in")
            // Recover state left by an older mixed-account build. Cleanup is
            // demo-account-scoped, so the real mailbox remains untouched.
            if !existing.contains(account) || clearDemoData(db) {
                UserDefaults.standard.removeObject(forKey: defaultsKey)
            }
            return false
        }
        if seed(db) { return true }
        if existing.contains(account), existing.allSatisfy(owns) {
            NSLog("DreaMail: using the previous demo fixture after reseed failure")
            return true
        }
        return false
    }

    private static func accountIDs(in db: DatabasePool) -> [String]? {
        do {
            return try db.read { try String.fetchAll($0, sql: "SELECT id FROM account") }
        } catch {
            NSLog("DreaMail: demo account check failed — %@", DiagnosticLog.describe(error))
            return nil
        }
    }

    /// Clear + insert is one transaction: a failed fixture insert rolls the
    /// cleanup back instead of leaving a half-created demo mailbox.
    private static func seed(_ db: DatabasePool) -> Bool {
        do {
            try db.write { database in
                try clearDemoData(in: database)

                let acct = Account(id: account, displayName: "Personal",
                                   historyId: nil, lastSyncAt: Date(), senderName: "Alex Rivera")
                try acct.insert(database)
                let env = ProcessInfo.processInfo.environment
                if env["DREAMAIL_UI_TEST"] == "1", env["DREAMAIL_DEMO_SECOND_ACCOUNT"] == "1" {
                    try Account(id: secondAccount, displayName: "Zoe",
                                historyId: nil, lastSyncAt: Date(),
                                senderName: "Zoe Example").insert(database)
                }
                // A signature made in the app; the account's Gmail one
                // arrives through `gmailSignatures`, as for a real account.
                try SignatureStore.insert(database, accountId: account, name: "Short",
                                          body: "Alex · Example Studio")

                for label in labels(environment: ProcessInfo.processInfo.environment) {
                    let row = LabelRow(id: "\(account):\(label.id)", accountId: account,
                                       gmailLabelId: label.id, name: label.name, type: "user",
                                       color: nil, sortOrder: label.order,
                                       gmailBackgroundColor: label.color)
                    try row.insert(database)
                }

                var touched = Set<String>()
                var pending: [SyncEngine.PendingUpsert] = []
                // Perf/repro harness: DREAMAIL_DEMO_AMPLIFY=N replicates the
                // demo mailbox N times to mimic a large inbox (list perf,
                // layout-loop hunts) without any real account.
                var seedMessages = messages()
                if let amp = ProcessInfo.processInfo
                    .environment["DREAMAIL_DEMO_AMPLIFY"].flatMap(Int.init), amp > 1 {
                    var extra: [Message] = []
                    for i in 1..<amp {
                        for var m in seedMessages {
                            m.id += "-x\(i)"
                            m.gmailId += "-x\(i)"
                            m.threadId += "-x\(i)"
                            m.date = m.date.addingTimeInterval(-Double(i) * 7200)
                            m.messageIdHeader = "<x\(i)-\(m.messageIdHeader.dropFirst())"
                            m.reactionTo = m.reactionTo.map { "<x\(i)-\($0.dropFirst())" }
                            extra.append(m)
                        }
                    }
                    seedMessages += extra
                }
                for msg in seedMessages {
                    pending.append(.init(message: msg, attachments: attachments(for: msg)))
                    touched.insert(msg.threadId)
                }
                // Same body-split path as live sync (v24 message_body).
                _ = try SyncEngine.upsertPending(database, items: pending)
                try SyncEngine.deriveThreads(database, for: touched, accountId: account)

                for (threadId, category) in aiCategories {
                    let row = ThreadAICategory(threadId: threadId, category: category)
                    try row.insert(database)
                }
            }
            return true
        } catch {
            NSLog("DreaMail: demo seed failed — %@", DiagnosticLog.describe(error))
            return false
        }
    }

    private static func clearDemoData(_ db: DatabasePool) -> Bool {
        do {
            try db.write { try clearDemoData(in: $0) }
            return true
        } catch {
            NSLog("DreaMail: demo cleanup failed — %@", DiagnosticLog.describe(error))
            return false
        }
    }

    private static func clearDemoData(in database: GRDB.Database) throws {
        // account cascades through messages, bodies, attachments, threads,
        // thread labels, and labels. The remaining tables are not account-FK'd.
        try database.execute(sql: "DELETE FROM threadAI WHERE threadId LIKE ?",
                             arguments: ["\(account):%"])
        try database.execute(sql: "DELETE FROM scheduledSend WHERE accountId = ?",
                             arguments: [account])
        try database.execute(sql: "DELETE FROM savedView WHERE accountId IN (?, ?)",
                             arguments: [account, secondAccount])
        try database.execute(sql: "DELETE FROM account WHERE id IN (?, ?)",
                             arguments: [account, secondAccount])
    }

    // MARK: - Fixture data

    struct DemoLabel { let id, name, color: String; let order: Int }

    /// The labels the demo seeds. `DREAMAIL_DEMO_LABELS=small` (UI tests
    /// only) keeps just the ones the UI tests and the demo threads use, with
    /// their ids, names and order: every accessibility snapshot of a ~70-row
    /// sidebar is slow, and rows below the fold need scrolling. Without it
    /// (`make run`, `make demo`, the label picker's and the sidebar label
    /// tree's UI tests) the full list. `tiny` is `small` without three labels.
    static func labels(environment: [String: String]) -> [DemoLabel] {
        switch environment["DREAMAIL_DEMO_LABELS"] {
        case "small": return userLabels.filter { smallLabelIds.contains($0.id) }
        case "tiny": return userLabels.filter { tinyLabelIds.contains($0.id) }
        default: return userLabels
        }
    }

    /// The labels the demo threads carry, plus the nested Clients/… and
    /// Vendors/… trees the sidebar tests open, and Travel, Family and
    /// Friends. (Without those three, the `tiny` list, SidebarLabelTreeUITests'
    /// click on Vendors' triangle failed in CI in November 2026: the test's
    /// fault, the row sits at the bottom edge of the sidebar and the test
    /// now scrolls it into view.)
    static let smallLabelIds: Set<String> = [
        "Label_work", "Label_research", "Label_personal", "Label_investment",
        "Label_travel", "Label_family", "Label_friends",
        "Label_clients", "Label_clients_acme", "Label_clients_northwind", "Label_clients_brightloop",
        "Label_vendors", "Label_vendors_aws", "Label_vendors_stripe",
    ]

    /// `DREAMAIL_DEMO_LABELS=tiny` (UI tests only): `small` without Travel,
    /// Family and Friends, 11 labels, the list of a user with few labels.
    /// SidebarLabelTreeUITests covers Vendors' disclosure triangle on it.
    static let tinyLabelIds: Set<String> =
        smallLabelIds.subtracting(["Label_travel", "Label_family", "Label_friends"])

    /// Deliberately long list with near-duplicate clusters so the "l" picker's
    /// type-to-filter (and scroll-past-the-fold) can be exercised in demo mode.
    /// Order is the organizer / picker order: early rows sit above the fold;
    /// clusters further down force typing or ↓ to reach.
    private static let userLabels: [DemoLabel] = {
        // (id suffix, display name, color) — order is array index.
        let rows: [(String, String, String)] = [
            // Top of the list (visible without scrolling).
            ("work", "Work", "#6E56CF"),
            ("research", "Research", "#30A46C"),
            ("personal", "Personal", "#E5484D"),
            ("starred_keep", "Starred / keep", "#F5D90A"),
            ("follow_up", "Follow up", "#E5484D"),
            ("waiting", "Waiting on", "#AB4ABA"),
            ("travel", "Travel", "#12A594"),
            ("family", "Family", "#E93D82"),
            ("friends", "Friends", "#D6409F"),
            // Investment cluster — typing "inv" must surface several of these.
            ("investment", "Investment Updates", "#0091FF"),
            ("investor", "investor updates", "#F76B15"),
            ("investors", "Investors", "#3E63DD"),
            ("invest_lp", "Investment / LP notes", "#0090FF"),
            ("invest_thesis", "Investment thesis", "#5B5BD6"),
            ("inv_committee", "Investment Committee", "#6E56CF"),
            ("invoices", "Invoices", "#30A46C"),
            ("invite", "Invites", "#F76B15"),
            // Receipt / finance cluster further down.
            ("receipts", "Receipts", "#978365"),
            ("receipts_tax", "Receipts — tax", "#AD7F58"),
            ("receipts_2025", "Receipts 2025", "#A18072"),
            ("receipts_2026", "Receipts 2026", "#A18072"),
            ("expenses", "Expenses", "#FFB224"),
            ("expense_reports", "Expense reports", "#F76808"),
            ("reimbursements", "Reimbursements", "#E5484D"),
            // Project / product cluster (mid list).
            ("project_alpha", "Project Alpha", "#3E63DD"),
            ("project_beta", "Project Beta", "#0090FF"),
            ("project_gamma", "Project Gamma", "#12A594"),
            ("product", "Product", "#6E56CF"),
            ("product_feedback", "Product feedback", "#5B5BD6"),
            ("product_roadmap", "Product roadmap", "#7C66DC"),
            ("design", "Design", "#E93D82"),
            ("design_review", "Design review", "#D6409F"),
            ("eng", "Engineering", "#30A46C"),
            ("eng_oncall", "Engineering / on-call", "#3D9A50"),
            ("eng_hiring", "Engineering hiring", "#46A758"),
            // Hiring / people (similar wording).
            ("hiring", "Hiring", "#E5484D"),
            ("hiring_eng", "Hiring — eng", "#E5484D"),
            ("hiring_design", "Hiring — design", "#E93D82"),
            ("candidates", "Candidates", "#AB4ABA"),
            ("candidates_pass", "Candidates / pass", "#8E4EC6"),
            ("intros", "Intros", "#0091FF"),
            ("intros_lp", "Intros — LPs", "#3E63DD"),
            ("intros_founders", "Intros — founders", "#12A594"),
            // News / newsletters.
            ("news", "News", "#978365"),
            ("newsletters", "Newsletters", "#A18072"),
            ("news_ai", "News — AI", "#5B5BD6"),
            ("news_climate", "News — climate", "#30A46C"),
            // Nested-style Gmail names further down the list.
            ("clients", "Clients", "#0090FF"),
            ("clients_acme", "Clients/Acme", "#3E63DD"),
            ("clients_northwind", "Clients/Northwind", "#12A594"),
            ("clients_brightloop", "Clients/Brightloop", "#6E56CF"),
            ("vendors", "Vendors", "#F76B15"),
            ("vendors_aws", "Vendors/AWS", "#FFB224"),
            ("vendors_stripe", "Vendors/Stripe", "#E93D82"),
            // Legal / admin tail of the list (must scroll or type to reach).
            ("legal", "Legal", "#8B8D98"),
            ("legal_contracts", "Legal — contracts", "#6C6E79"),
            ("legal_nda", "Legal — NDAs", "#6C6E79"),
            ("admin", "Admin", "#978365"),
            ("admin_hr", "Admin / HR", "#A18072"),
            ("admin_it", "Admin / IT", "#AD7F58"),
            ("archive_2024", "Archive 2024", "#8B8D98"),
            ("archive_2025", "Archive 2025", "#8B8D98"),
            ("zzz_misc", "zzz misc", "#6C6E79"),
            ("zzz_triage", "zzz triage later", "#6C6E79"),
            ("university", "University", "#3E63DD"),
            ("university_alumni", "University alumni", "#0090FF"),
            ("board", "Board", "#E5484D"),
            ("board_pack", "Board pack", "#E93D82"),
            ("board_minutes", "Board minutes", "#D6409F"),
        ]
        return rows.enumerated().map { i, row in
            DemoLabel(id: "Label_\(row.0)", name: row.1, color: row.2, order: i)
        }
    }()

    private static func date(_ hoursAgo: Double) -> Date {
        AppClock.now.addingTimeInterval(-hoursAgo * 3600)
    }

    private static let aiCategories: [String: String] = [
        "\(account):t1": "Reply needed",
        "\(account):t2": "Reply needed",
        "\(account):t3": "FYI",
        "\(account):t4": "Receipt",
        "\(account):t5": "Newsletter",
        "\(account):t6": "FYI",
        "\(account):t7": "Reply needed",
        "\(account):t8": "Newsletter",
        "\(account):t9": "Receipt",
        "\(account):t10": "Other",
    ]

    private static func messages() -> [Message] {
        var out: [Message] = []
        func add(_ t: String, from: String, subject: String, snippet: String,
                 body: String, hoursAgo: Double, unread: Bool, starred: Bool = false,
                 attachment: Bool = false, extraLabels: [String] = [],
                 listUnsubscribe: String? = nil,
                 listUnsubscribePost: String? = nil,
                 to: String? = nil, cc: String = "", bcc: String = "", deliveredTo: String? = nil,
                 html: String? = nil, sent: Bool = false, trashed: Bool = false,
                 draft: Bool = false, dmarcPass: String? = nil) {
            // The user's own reply is in Sent, not the Inbox; a deleted
            // message is in the Trash only; a draft in Drafts only.
            var labels = (draft ? ["DRAFT"] : trashed ? ["TRASH"] : sent ? ["SENT"] : ["INBOX"]) + extraLabels
            if starred { labels.append("STARRED") }
            if unread { labels.append("UNREAD") }
            out.append(Message(
                id: "\(account):m_\(t)_\(out.count)",
                accountId: account,
                gmailId: "m_\(t)_\(out.count)",
                threadId: "\(account):\(t)",
                fromHeader: from,
                toHeader: to ?? "Alex Rivera <\(account)>",
                ccHeader: cc,
                bccHeader: bcc,
                subject: subject,
                date: date(hoursAgo),
                snippet: snippet,
                bodyText: body,
                bodyHTML: html,
                messageIdHeader: "<\(t)-\(out.count)@example.com>",
                referencesHeader: "",
                labelIds: labels.joined(separator: " "),
                isUnread: unread,
                hasAttachment: attachment,
                // A DMARC pass for `dmarcPass` (DEC-161: contact photos).
                senderAuth: dmarcPass == nil ? nil : true,
                senderAuthDomain: dmarcPass,
                listUnsubscribe: listUnsubscribe,
                listUnsubscribePost: listUnsubscribePost,
                deliveredTo: deliveredTo))
        }

        add("t1", from: "Dana Okafor <dana@brightloop.io>",
            subject: "Re: Design review Monday",
            snippet: "Thanks for sending the mockups over — the team loved the new inbox layout. A couple of questions before Monday…",
            body: "Thanks for sending the mockups over — the team loved the new inbox layout.\n\nA couple of questions before Monday:\n1. Are the keyboard shortcuts final, or still open for feedback?\n2. Can you share the dark-mode variant of the compose window?\n\nHappy to hop on a call if that's easier.\n\nBest,\nDana",
            hoursAgo: 1.5, unread: true, starred: true, extraLabels: ["Label_work", "IMPORTANT"])

        add("t2", from: "Priya Raman <priya@example.edu>",
            subject: "Draft ready for your review",
            snippet: "I've pushed the revised figures to the shared folder. Figure 3 now uses the corrected normalization — take a look when you get a chance.",
            body: "Hi Alex,\n\nI've pushed the revised figures to the shared folder. Figure 3 now uses the corrected normalization.\n\nCan you review before I send it to the co-authors Thursday?\n\nThanks,\nPriya",
            hoursAgo: 3, unread: true, extraLabels: ["Label_research"])

        add("t3", from: "GitHub <notifications@github.com>",
            subject: "[dreamail] CI passed on main",
            snippet: "All checks have passed for the latest push to main. 142 tests, 0 failures.",
            body: "All checks have passed for the latest push to main.\n\n142 tests, 0 failures.\n\nView the run on GitHub.",
            hoursAgo: 5, unread: false, html: ciReportHTML)

        add("t4", from: "Stripe <receipts@stripe.com>",
            subject: "Your receipt from Anthropic",
            snippet: "Receipt #2049-8831. Amount paid $20.00. Thanks for your business.",
            body: "Receipt #2049-8831\n\nAmount paid: $20.00\nDate: today\n\nThanks for your business.",
            hoursAgo: 8, unread: false, attachment: true)

        add("t5", from: "Stratechery <newsletter@stratechery.com>",
            subject: "The State of Local AI",
            snippet: "Running models on-device has quietly gone from a curiosity to a genuine product strategy. This week: what changed…",
            body: "Running models on-device has quietly gone from a curiosity to a genuine product strategy.\n\nThis week we look at what changed and who benefits.",
            hoursAgo: 11, unread: true,
            listUnsubscribe: "<https://stratechery.example/unsubscribe/demo>, <mailto:unsub@stratechery.example>",
            listUnsubscribePost: "List-Unsubscribe=One-Click")

        add("t6", from: "Calendar <calendar@example.com>",
            subject: "Reminder: Board sync at 2pm",
            snippet: "This is a reminder that Board sync starts in one hour. Video link is attached to the event.",
            body: "Reminder: Board sync starts in one hour.\n\nThe video link is on the calendar event.",
            hoursAgo: 20, unread: false)

        add("t7", from: "Marcus Bell <marcus@brightloop.io>",
            subject: "Intro: you <> Sarah at Northwind",
            snippet: "Alex, meet Sarah — she's leading platform at Northwind and has been thinking hard about exactly the problem you're solving.",
            body: "Alex, meet Sarah — she's leading platform at Northwind.\n\nSarah, Alex has been building a native mail client worth a look.\n\nI'll get out of the way!\n\nMarcus",
            hoursAgo: 26, unread: true, starred: true,
            // Copied to Sarah: the open message offers Reply all.
            cc: "Sarah Chen <sarah@northwind.example>")

        add("t8", from: "Hacker Newsletter <hn@hackernewsletter.com>",
            subject: "Hacker Newsletter #742",
            snippet: "The best of the week from Hacker News, hand-curated. Featured: a deep dive on SQLite internals.",
            body: "The best of the week from Hacker News.\n\nFeatured this week: a deep dive on SQLite internals.",
            hoursAgo: 30, unread: false,
            listUnsubscribe: "<mailto:leave-hn@hackernewsletter.example?subject=unsubscribe>")

        add("t9", from: "Apple <no_reply@email.apple.com>",
            subject: "Your invoice from the App Store",
            snippet: "Invoice for your recent purchase. Total: $2.99.",
            body: "Your invoice from the App Store.\n\nTotal: $2.99.",
            hoursAgo: 44, unread: false, attachment: true, extraLabels: ["Label_investment"])

        add("t10", from: "Jordan Lee <jordan@example.com>",
            subject: "Dinner Saturday?",
            snippet: "A few of us are getting together Saturday around 7. Would love for you to come — let me know!",
            body: "Hey! A few of us are getting together Saturday around 7.\n\nWould love for you to come — let me know!\n\nJordan",
            hoursAgo: 52, unread: false, extraLabels: ["Label_personal"],
            // Bcc'd group invite: To names nobody, so the reading pane shows
            // which address (a forwarding domain) the message reached.
            to: "undisclosed-recipients:;",
            deliveredTo: "\(account), alex@rivera.example")

        // The earlier messages of t2, so the demo has a conversation with
        // several messages (the reading pane's collapsed rows). Added last so
        // the ids of the messages above stay as they were.
        add("t2", from: "Priya Raman <priya@example.edu>",
            subject: "Draft ready for your review",
            snippet: "Here is the first full draft of the paper. The related work section is still thin, and Figure 3 needs a second look.",
            body: "Hi Alex,\n\nHere is the first full draft of the paper. The related work section is still thin, and Figure 3 needs a second look.\n\nPriya",
            hoursAgo: 30, unread: false, extraLabels: ["Label_research"])
        add("t2", from: "Alex Rivera <\(account)>",
            subject: "Re: Draft ready for your review",
            snippet: "Thanks, Priya. I read it on the train: the argument holds up. Figure 3 looks off to me, the scales do not match the text.",
            body: "Thanks, Priya. I read it on the train: the argument holds up.\n\nFigure 3 looks off to me, the scales do not match the text.\n\nAlex",
            hoursAgo: 27, unread: false, extraLabels: ["Label_research"],
            // Blind-copied: the Bcc-only recipient still shows in To suggestions.
            to: "Priya Raman <priya@example.edu>", bcc: "Quinn Hart <quinn@example.com>", sent: true)
        add("t2", from: "Priya Raman <priya@example.edu>",
            subject: "Re: Draft ready for your review",
            snippet: "Good catch, the normalization was wrong. I am rerunning the analysis now and will send the revised figures tonight.",
            body: "Good catch, the normalization was wrong.\n\nI am rerunning the analysis now and will send the revised figures tonight.\n\nPriya",
            hoursAgo: 6, unread: false, extraLabels: ["Label_research"])

        // A live conversation with one deleted message between two live
        // ones: the reading pane's "1 deleted message in this
        // conversation" line (DEC-081). The oldest in the Inbox, so the
        // rows above keep their places.
        add("t11", from: "Sam Taylor <sam@example.com>",
            subject: "Garden plot rota",
            snippet: "Here is the watering rota for the next four weeks. Swap with anyone you like, just tell the group.",
            body: "Hi all,\n\nHere is the watering rota for the next four weeks. Swap with anyone you like, just tell the group.\n\nSam",
            hoursAgo: 72, unread: false, dmarcPass: "example.com")
        add("t11", from: "Sam Taylor <sam@example.com>",
            subject: "Re: Garden plot rota",
            snippet: "Small change: the tap by the shed is off until Friday, please use the one by the gate.",
            body: "Small change: the tap by the shed is off until Friday, please use the one by the gate.\n\nSam",
            hoursAgo: 68, unread: false, trashed: true)
        add("t11", from: "Sam Taylor <sam@example.com>",
            subject: "Re: Garden plot rota",
            snippet: "Thanks everyone, the rota is settled. See you at the plot on Saturday morning.",
            body: "Thanks everyone, the rota is settled.\n\nSee you at the plot on Saturday morning.\n\nSam",
            hoursAgo: 64, unread: false, dmarcPass: "example.com")

        // A draft saved in Gmail web: Gmail wrote its text part from the
        // HTML (`*bold*`, a link as `label <url>`), and its HTML carries the
        // account's Gmail signature. Opened again it shows that signature
        // once, rendered (UI test of the reopened draft).
        let environment = ProcessInfo.processInfo.environment
        let signature = gmailSignatures(environment: environment)[account] ?? ""
        add("t12", from: "Alex Rivera <\(account)>",
            subject: "Notes for Monday",
            snippet: "Agenda: the inbox layout, then the dark mode compose window.",
            body: "Agenda: the inbox layout, then the dark mode compose window.\n\n-- \n"
                + gmailSignatureText(environment: environment) + "\n",
            hoursAgo: 2, unread: false,
            to: "Dana Okafor <dana@brightloop.io>",
            html: "<div dir=\"ltr\">Agenda: the inbox layout, then the dark mode compose window.<br><br>"
                + "<span class=\"gmail_signature_prefix\">-- </span><br>"
                + "<div dir=\"ltr\" class=\"gmail_signature\" data-smartmail=\"gmail_signature\">"
                + signature + "</div></div>",
            draft: true)

        // Many attachments with long names: the reading pane's wrapping tile
        // strip. The oldest in the Inbox and read, so the rows above keep
        // their places and the unread counts stay as they were.
        add("t13", from: "Riley Moreno <riley@example.com>",
            subject: "Documents for the quarterly review",
            snippet: "All the documents for the review are attached: the deck, the budget, the signed amendment and the scans.",
            body: "Hi Alex,\n\nAll the documents for the review are attached: the deck, the budget, the signed amendment and the scans.\n\nRiley",
            hoursAgo: 90, unread: false, attachment: true)

        // An HTML message whose web address and e-mail address are plain
        // text, without `<a>`: the reading pane links them, as Gmail does
        // (`HTMLAutolink`). Older than t13 and read, so the rows above keep
        // their places and the unread counts stay as they were.
        add("t14", from: "Editorial Office <editorial@journal.example>",
            subject: "Invitation to review a manuscript",
            snippet: "You are invited to review a manuscript. Accept or decline this invitation online.",
            body: "Dear Alex,\n\nYou are invited to review a manuscript.\n\n"
                + "Accept or decline this invitation: \(reviewInvitationURL)\n\n"
                + "Contact \(reviewContactAddress) if you need assistance.\n\nEditorial Office",
            hoursAgo: 100, unread: false, html: reviewInvitationHTML)

        // Emoji reactions to the t7 introduction (DEC-133): Sarah and the
        // user with 🎉, Sarah with 👍 too. Shown under Marcus's message,
        // never as messages; the row takes the newest one's date and
        // snippet, as a reply (DEC-165), and still counts one message.
        // Added last so the ids above stay as they were.
        if let intro = out.first(where: { $0.threadId == "\(account):t7" }) {
            let reactions: [(from: String, emoji: String, hoursAgo: Double, sent: Bool)] = [
                ("Sarah Chen <sarah@northwind.example>", "🎉", 25.5, false),
                ("Alex Rivera <\(account)>", "🎉", 25, true),
                ("Sarah Chen <sarah@northwind.example>", "👍", 24.5, false),
            ]
            for reaction in reactions {
                let name = MessageParser.displayName(fromHeader: reaction.from)
                add("t7", from: reaction.from, subject: "Re: \(intro.subject)",
                    snippet: "\(reaction.emoji) \(name) reacted to your message",
                    body: EmailReaction.fallbackText(emoji: reaction.emoji, senderName: name),
                    hoursAgo: reaction.hoursAgo, unread: false,
                    to: "Marcus Bell <marcus@brightloop.io>",
                    cc: reaction.sent ? "Sarah Chen <sarah@northwind.example>"
                        : "Alex Rivera <\(account)>",
                    sent: reaction.sent)
                out[out.count - 1].reactionEmoji = reaction.emoji
                out[out.count - 1].reactionTo = intro.messageIdHeader
            }
        }

        // An invitation and its update (DEC-156): the first card can no
        // longer be answered, the second can. The oldest in the Inbox and
        // read, so the rows above keep their places and counts.
        for update in [false, true] {
            add("t15", from: "Sam Ortiz <sam@example.org>",
                subject: update ? "Updated invitation: Design sync" : "Invitation: Design sync",
                snippet: update ? "This event has been changed: it now starts one hour later."
                    : "You have been invited to Design sync.",
                body: update ? "Design sync now starts one hour later.\n\nSam"
                    : "Let's go through the new inbox layout together.\n\nSam",
                hoursAgo: update ? 108 : 110, unread: false, attachment: true)
        }

        // A message the user sent, then Riley's reaction to it (DEC-165): the
        // reaction brings the conversation to the Inbox, as a reply does.
        // The oldest in the Inbox and read, so the rows above keep their
        // places and the unread counts stay as they were.
        add("t16", from: "Alex Rivera <\(account)>", subject: "Offsite venue booked",
            snippet: "The venue is booked for the 14th: the lake house, with room for all twelve of us.",
            body: "Hi Riley,\n\nThe venue is booked for the 14th: the lake house, with room for all twelve of us.\n\nAlex",
            hoursAgo: 130, unread: false, to: "Riley Moreno <riley@example.com>", sent: true)
        let booked = out[out.count - 1]
        add("t16", from: "Riley Moreno <riley@example.com>", subject: "Re: Offsite venue booked",
            snippet: "🎉 Riley Moreno reacted via Gmail",
            body: EmailReaction.fallbackText(emoji: "🎉", senderName: "Riley Moreno"),
            hoursAgo: 120, unread: false)
        out[out.count - 1].reactionEmoji = "🎉"
        out[out.count - 1].reactionTo = booked.messageIdHeader

        // A signature logo shown through `cid:` plus one real file: Gmail
        // lists one attachment, the PDF. The oldest and read, so the rows
        // above keep their places and the unread counts stay as they were.
        add("t17", from: "Morgan Hale <morgan@example.com>",
            subject: "Signed contract and our new logo",
            snippet: "The signed contract is attached. Morgan Hale, Studio Hale.",
            body: "Hi Alex,\n\nThe signed contract is attached.\n\nMorgan Hale\nStudio Hale",
            hoursAgo: 140, unread: false, attachment: true,
            html: "<div dir=\"ltr\">Hi Alex,<br><br>The signed contract is attached.<br><br>"
                + "Morgan Hale<br>Studio Hale<br><img src=\"cid:\(signatureLogoCID)\" "
                + "width=\"64\" height=\"64\" alt=\"Studio Hale logo\"></div>")

        return out
    }

    /// The ICS of demo t15's invitation (`sequence` 0) or its update (1,
    /// one hour later): a Google-style REQUEST from the sender.
    static func designSyncICS(sequence: Int) -> Data {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let day = cal.startOfDay(for: AppClock.now.addingTimeInterval(3 * 86_400))
        let start = day.addingTimeInterval(Double(9 + sequence) * 3600)
        let lines = [
            "BEGIN:VCALENDAR", "PRODID:-//Google Inc//Google Calendar 70.9054//EN",
            "VERSION:2.0", "METHOD:REQUEST", "BEGIN:VEVENT",
            "DTSTART:\(CalendarInvite.formatUTC(start))",
            "DTEND:\(CalendarInvite.formatUTC(start.addingTimeInterval(3600)))",
            "ORGANIZER;CN=Sam Ortiz:mailto:sam@example.org",
            "UID:design-sync@example.org",
            "ATTENDEE;PARTSTAT=NEEDS-ACTION;RSVP=TRUE;CN=Alex Rivera:mailto:\(account)",
            "SEQUENCE:\(sequence)", "STATUS:CONFIRMED", "SUMMARY:Design sync",
            "LOCATION:Room 2", "END:VEVENT", "END:VCALENDAR",
        ]
        return Data((lines.joined(separator: "\r\n") + "\r\n").utf8)
    }

    /// Content-ID of demo t17's signature logo, and its 64x64 blue PNG.
    static let signatureLogoCID = "logo@studiohale.example"
    private static let signatureLogoPNG = Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAAAeklEQVR4nO3PUQkAIBTAwJfDmpY2hiH8OITBAtxm7fN1wwUNaEEDWtCAFjSgBQ1oQQNa0IAWNKAFDWhBA1rQgBY0oAUNaEEDWtCAFjSgBQ1oQQNa0IAWNKAFDWhBA1rQgBY0oAUNaEEDWtCAFjSgBQ1oQQNa0IAWPHYBRaJRWnEx4jEAAAAASUVORK5CYII=")

    /// The bytes behind a demo attachment: t15's invitations and t17's logo.
    static func attachmentData(_ attachment: AttachmentRow) -> Data? {
        switch attachment.gmailAttachmentId {
        case "demo-logo": return signatureLogoPNG
        case "demo-invite-0": return designSyncICS(sequence: 0)
        case "demo-invite-1": return designSyncICS(sequence: 1)
        default: return nil
        }
    }

    /// The bare web address of demo t14 (a link only once the reading pane
    /// makes one).
    static let reviewInvitationURL =
        "https://reviews.example.com/review-invitation/6f1c2a9e-0b7d-4c3e-9a51-2d8f7e4b1c00"
    static let reviewContactAddress = "editor@journal.example.com"

    /// Demo t14's HTML: a publisher's template with no `<a>` around its
    /// addresses. Self-contained, no remote resources.
    static let reviewInvitationHTML = """
        <html><body style="font-family:Helvetica,Arial,sans-serif">
        <table width="100%" cellpadding="0" cellspacing="0" style="max-width:640px">
        <tr><td style="padding:16px 0"><p>Dear Alex,</p>
        <p>You are invited to review a manuscript submitted to the journal.</p>
        <p>Accept or decline this invitation: \(reviewInvitationURL)</p>
        <p>Contact \(reviewContactAddress) if you need assistance.</p>
        <p>Editorial Office</p></td></tr>
        </table></body></html>
        """

    /// Attachment rows of the demo thread t13 (file names long enough to
    /// truncate, short ones, and enough of them to wrap). No bytes behind
    /// them: the demo never downloads.
    static let manyAttachmentFiles: [(name: String, mime: String, size: Int)] = [
        ("PEOPLEWAREAI_Quarterly_Business_Review_Final_Version.pdf", "application/pdf", 2_457_600),
        ("Q3 board deck - draft v7 (reviewed by finance and legal).pptx",
         "application/vnd.openxmlformats-officedocument.presentationml.presentation", 8_912_345),
        ("photo.png", "image/png", 184_320),
        ("Budget 2027 - regional breakdown by cost centre and quarter.xlsx",
         "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", 412_000),
        ("notes.txt", "text/plain", 1_024),
        ("contract_amendment_signed_scan_final_FINAL_v2.pdf", "application/pdf", 3_145_728),
        ("a-very-long-name-without-any-spaces-that-goes-on-and-on-and-on-and-on.zip",
         "application/zip", 52_428_800),
        ("logo.png", "image/png", 22_016),
    ]

    private static func attachments(for message: Message) -> [AttachmentRow] {
        if message.threadId == "\(account):t15" {
            let sequence = message.subject.hasPrefix("Updated") ? 1 : 0
            return [AttachmentRow(id: nil, messageId: message.id,
                                  gmailAttachmentId: "demo-invite-\(sequence)",
                                  filename: "invite.ics", mimeType: "text/calendar",
                                  size: designSyncICS(sequence: sequence).count)]
        }
        if message.threadId == "\(account):t17" {
            return [AttachmentRow(id: nil, messageId: message.id, gmailAttachmentId: "demo-logo",
                                  filename: "logo.png", mimeType: "image/png", size: 1_000,
                                  contentId: signatureLogoCID),
                    AttachmentRow(id: nil, messageId: message.id, gmailAttachmentId: "demo-contract",
                                  filename: "Contract-signed.pdf", mimeType: "application/pdf",
                                  size: 245_760)]
        }
        guard message.threadId.hasPrefix("\(account):t13") else { return [] }
        return manyAttachmentFiles.enumerated().map { index, file in
            AttachmentRow(id: nil, messageId: message.id,
                          gmailAttachmentId: "demo-att-\(index)",
                          filename: file.name, mimeType: file.mime, size: file.size)
        }
    }

    /// The demo inbox's one HTML message: a CI report taller than any
    /// window, so the reading pane's HTML path (WebKit load, height report)
    /// is exercised. Self-contained: inline styles only, no images or other
    /// remote resources.
    static let ciReportHTML: String = {
        let suites = [
            "Parsing", "Threading", "Search", "Sync engine", "Compose",
            "Attachments", "Calendar invites", "Snooze", "Labels",
            "Keyboard shortcuts", "Reading pane", "Drafts", "Outbox",
            "Settings", "Accessibility", "Dark mode", "Database", "Launch",
        ]
        var rows = ""
        for (i, suite) in suites.enumerated() {
            rows += """
            <tr><td style="padding:12px 0;border-bottom:1px solid #ddd">
            <h3 style="margin:0 0 6px 0;font-size:16px">&#10003; \(suite)</h3>
            <p style="margin:0;line-height:1.5">\(6 + i % 5) tests passed in \
            \(1 + i % 3).\(i % 10) s. No new warnings since the previous run \
            on main.</p>
            </td></tr>
            """
        }
        return """
        <html><body style="font-family:-apple-system,Helvetica,sans-serif">
        <table width="100%" cellpadding="0" cellspacing="0" style="max-width:640px">
        <tr><td><h1 style="font-size:22px;margin:0 0 4px 0">All checks have passed</h1>
        <p style="margin:0 0 16px 0;color:#666">142 tests, 0 failures on the \
        latest push to main.</p></td></tr>
        \(rows)
        </table></body></html>
        """
    }()
}
