import Foundation
import GRDB
import SwiftUI

/// Gmail's importance markers and personal level indicators in the list and
/// the reading pane. Sources: support.google.com/mail/answer/186543 and
/// /answer/14582217.
enum ImportanceMarkers {
    static let markersKey = "showImportanceMarkers"
    static let indicatorsKey = "showPersonalLevelIndicators"
    /// Gmail's defaults: markers on, indicators off.
    static let markersDefault = true
    static let indicatorsDefault = false

    // Gmail web's tooltips (observed in Gmail web; the help pages give none).
    static func help(important: Bool) -> String {
        important ? "Click to teach Gmail this conversation is not important"
                  : "Click to teach Gmail this conversation is important"
    }
    static func accessibilityLabel(important: Bool) -> String {
        important ? "Mark as not important" : "Mark as important"
    }
    static func accessibilityValue(important: Bool) -> String {
        important ? "Important" : "Not important"
    }
    /// One marker carries both (DEC-196): "Important. Sent only to me".
    static func accessibilityValue(important: Bool, level: PersonalLevel) -> String {
        [accessibilityValue(important: important), level.help].compactMap { $0 }.joined(separator: ". ")
    }
    static func help(important: Bool, level: PersonalLevel) -> String {
        [level.help, help(important: important)].compactMap { $0 }.joined(separator: ". ")
    }
}

/// Gmail's personal level indicators: » sent only to you, › sent to you and
/// others, nothing for a mailing list or when you are not a To/Cc recipient.
enum PersonalLevel: Int {
    case none = 0, group = 1, onlyYou = 2

    var glyph: String? {
        switch self {
        case .none: return nil
        case .group: return "›"
        case .onlyYou: return "»"
        }
    }

    var help: String? {
        switch self {
        case .none: return nil
        case .group: return "Sent to me and others"
        case .onlyYou: return "Sent only to me"
        }
    }

    /// `listUnsubscribe` stands in for List-Id, which the store does not
    /// keep (shortcut: a list without List-Unsubscribe reads as a group
    /// mail; add List-Id to the message table if that matters).
    /// `own`: the user's addresses, lowercased: the account address and its
    /// send-as aliases (`OwnAddresses`), as Gmail counts them (DEC-196).
    static func of(to: String, cc: String, listUnsubscribe: String?, own: Set<String>) -> PersonalLevel {
        if let u = listUnsubscribe, !u.isEmpty { return .none }
        let all = Set((MessageParser.splitAddresses(to) + MessageParser.splitAddresses(cc))
            .map { MessageParser.emailAddress($0).lowercased() }
            .filter { !$0.isEmpty })
        guard !all.isDisjoint(with: own) else { return .none }
        return all.isSubset(of: own) ? .onlyYou : .group
    }

    /// Recomputes the stored threads' levels from their newest inbound
    /// message (one cursor pass), for one account or all. Used by the v100
    /// backfill and when an account's addresses change.
    static func store(_ db: Database, accountId: String?, own: (String) -> Set<String>) throws {
        var lastThread = ""
        let rows = try Row.fetchCursor(db, sql: """
            SELECT threadId, accountId, toHeader, ccHeader, fromHeader, labelIds, listUnsubscribe
            FROM message \(accountId == nil ? "" : "WHERE accountId = ?") ORDER BY threadId, date DESC
            """, arguments: StatementArguments(accountId.map { [$0] } ?? []))
        var ownByAccount: [String: Set<String>] = [:]
        while let r = try rows.next() {
            let threadId: String = r["threadId"]
            guard threadId != lastThread else { continue }
            let account: String = r["accountId"]
            let labels = Set((r["labelIds"] as String).split(whereSeparator: \.isWhitespace).map(String.init))
            // shortcut: an individually trashed message is skipped as in derive; a thread
            // trashed whole (derive keeps its messages) keeps its level until it is derived again.
            if labels.contains("TRASH") { continue }
            let from = MessageParser.emailAddress(r["fromHeader"] as String).lowercased()
            // Same rule as `SyncEngine.isOwnOutbound`.
            if labels.contains("DRAFT") || (labels.contains("SENT") && !labels.contains("INBOX"))
                || (from == account.lowercased() && !labels.contains("INBOX")) { continue }
            lastThread = threadId
            let mine = ownByAccount[account] ?? own(account)
            ownByAccount[account] = mine
            let level = of(to: r["toHeader"], cc: r["ccHeader"],
                           listUnsubscribe: r["listUnsubscribe"], own: mine).rawValue
            try db.execute(sql: "UPDATE thread SET personalLevel = ? WHERE id = ? AND personalLevel != ?",
                           arguments: [level, threadId, level])
        }
    }
}

/// Each Gmail account's own addresses for the personal level: the primary
/// and the accepted "Send mail as" aliases, as Gmail counts them (DEC-196).
/// Stored so derive, inside its write, can read them (v102).
enum OwnAddresses {
    static func createTable(_ db: Database) throws {
        try db.create(table: "ownAddress") { t in
            t.column("accountId", .text).notNull()
                .references("account", column: "id", onDelete: .cascade)
            t.column("email", .text).notNull()
            t.primaryKey(["accountId", "email"])
        }
    }

    /// The account address plus its stored aliases, lowercased.
    static func of(_ db: Database, accountId: String) throws -> Set<String> {
        let stored = try String.fetchAll(
            db, sql: "SELECT email FROM ownAddress WHERE accountId = ?", arguments: [accountId])
        return Set(stored).union([accountId.lowercased()])
    }

    /// Stores the account's addresses; when they changed, recomputes its
    /// stored levels, so mail already synced to an alias gets its indicator.
    @discardableResult
    static func replace(_ db: Database, accountId: String, with emails: [String]) throws -> Bool {
        let next = Set(emails.map { $0.lowercased() }.filter { !$0.isEmpty })
        let stored = Set(try String.fetchAll(
            db, sql: "SELECT email FROM ownAddress WHERE accountId = ?", arguments: [accountId]))
        guard next != stored else { return false }
        try db.execute(sql: "DELETE FROM ownAddress WHERE accountId = ?", arguments: [accountId])
        for email in next {
            try db.execute(sql: "INSERT INTO ownAddress (accountId, email) VALUES (?, ?)",
                           arguments: [accountId, email])
        }
        let own = next.union([accountId.lowercased()])
        try PersonalLevel.store(db, accountId: accountId) { _ in own }
        return true
    }
}


/// Material's `label_important` (the shape Gmail web uses): a label whose
/// right edge points. Filled when important; outline otherwise. With a
/// personal level it takes Gmail's chevron shapes instead (DEC-196): one
/// chevron sent to you and others, two sent only to you.
struct ImportanceMarkerShape: View {
    let filled: Bool
    let color: Color
    var level: PersonalLevel = .none

    private struct Outline: Shape {
        let level: PersonalLevel

        func path(in r: CGRect) -> Path {
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: r.minX + x * r.width, y: r.minY + y * r.height)
            }
            var path = Path()
            // A chevron of label_important's depth (0.22), its V notch as deep as its point.
            func chevron(_ x: CGFloat) {
                path.move(to: p(x, 0.22))
                path.addLine(to: p(x + 0.22, 0.22))
                path.addLine(to: p(x + 0.44, 0.50))
                path.addLine(to: p(x + 0.22, 0.78))
                path.addLine(to: p(x, 0.78))
                path.addLine(to: p(x + 0.22, 0.50))
                path.closeSubpath()
            }
            switch level {
            case .group: chevron(0.26)
            case .onlyYou: chevron(0.08); chevron(0.48)
            case .none:
                path.move(to: p(0.14, 0.22))
                path.addLine(to: p(0.70, 0.22))
                path.addLine(to: p(0.92, 0.50))
                path.addLine(to: p(0.70, 0.78))
                path.addLine(to: p(0.14, 0.78))
                path.addLine(to: p(0.32, 0.50))  // the V notch of Gmail's label_important
                path.closeSubpath()
            }
            return path
        }
    }

    var body: some View {
        Group {
            if filled {
                Outline(level: level).fill(color)
                    .overlay(Outline(level: level).stroke(color, style: StrokeStyle(lineWidth: 1.6, lineJoin: .round)))
            } else {
                Outline(level: level).stroke(color, style: StrokeStyle(lineWidth: 1.4, lineJoin: .round))
            }
        }
        .accessibilityHidden(true)
    }
}
