import GRDB
import UserNotifications
import XCTest

/// "Mail notifications" per account, as Gmail's Desktop notifications
/// (DEC-122), and the two causes of missing notifications this change fixes:
/// no delegate to show what is posted while DreaMail is frontmost, and a
/// macOS refusal nobody could see.
final class MailNotificationModeTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 10_000)
    private let nineAM = Date(timeIntervalSince1970: 1_000)
    private let tenAM = Date(timeIntervalSince1970: 2_000)

    private func candidate(_ id: String, inbound: Date = Date(timeIntervalSince1970: 1_000),
                           labelIds: String = "INBOX UNREAD") -> NewMailNotifications.Candidate {
        .init(id: id, fromEmail: "alice@example.com", allFromEmails: "alice@example.com",
              lastInboundDate: inbound, isUnread: true, inInbox: true, inTrash: false,
              inSpam: false, inPromotions: false, inSocial: false, snoozeUntil: nil,
              labelIds: labelIds)
    }

    private func seeded() -> NewMailNotifications {
        var state = NewMailNotifications()
        state.seed([])
        return state
    }

    private func fresh(_ state: inout NewMailNotifications,
                       _ current: [NewMailNotifications.Candidate],
                       modes: [String: MailNotificationMode]) -> [String] {
        state.fresh(current: current, now: now, demoMode: false, modes: modes) { _ in false }
    }

    // MARK: - Policy, one case per setting

    func testAllNewMailNotifiesWhateverTheLabels() {
        XCTAssertTrue(MailNotificationMode.all.allows(labelIds: "INBOX UNREAD"))
        XCTAssertTrue(MailNotificationMode.all.allows(labelIds: "INBOX IMPORTANT"))
        var state = seeded()
        XCTAssertEqual(fresh(&state, [candidate("a@x.com:t1")], modes: [:]), ["a@x.com:t1"],
                       "no entry is the default, all new mail")
    }

    func testImportantOnlyNotifiesMailGmailMarksImportant() {
        XCTAssertTrue(MailNotificationMode.important.allows(labelIds: "INBOX IMPORTANT UNREAD"))
        var state = seeded()
        let mail = [candidate("a@x.com:t1", labelIds: "INBOX IMPORTANT UNREAD")]
        XCTAssertEqual(fresh(&state, mail, modes: ["a@x.com": .important]), ["a@x.com:t1"])
    }

    func testImportantOnlyIsSilentWithoutTheImportantLabel() {
        XCTAssertFalse(MailNotificationMode.important.allows(labelIds: "INBOX UNREAD"))
        // A label id that only contains the word is not Gmail's label.
        XCTAssertFalse(MailNotificationMode.important.allows(labelIds: "Label_IMPORTANT_2"))
        var state = seeded()
        XCTAssertEqual(fresh(&state, [candidate("a@x.com:t1")],
                             modes: ["a@x.com": .important]), [])
    }

    func testOffIsSilentAndOnlyForItsAccount() {
        XCTAssertFalse(MailNotificationMode.off.allows(labelIds: "INBOX IMPORTANT"))
        var state = seeded()
        let mail = [candidate("a@x.com:t1", labelIds: "INBOX IMPORTANT"),
                    candidate("b@x.com:t2")]
        XCTAssertEqual(fresh(&state, mail, modes: ["a@x.com": .off]), ["b@x.com:t2"])
    }

    /// Mail that arrived while an account was off is recorded: turning
    /// notifications back on does not announce it, a later reply does.
    func testTurningNotificationsBackOnDoesNotReplayOldMail() {
        var state = seeded()
        XCTAssertEqual(fresh(&state, [candidate("a@x.com:t1", inbound: nineAM)],
                             modes: ["a@x.com": .off]), [])
        XCTAssertEqual(fresh(&state, [candidate("a@x.com:t1", inbound: nineAM)], modes: [:]), [])
        XCTAssertEqual(fresh(&state, [candidate("a@x.com:t1", inbound: tenAM)], modes: [:]),
                       ["a@x.com:t1"])
    }

    func testAnUnknownStoredValueIsTheDefault() {
        XCTAssertEqual(MailNotificationMode(stored: "important"), .important)
        XCTAssertEqual(MailNotificationMode(stored: "someday"), .all)
    }

    // MARK: - Storage (migration v83)

    private func migratedDatabase() throws -> DatabaseQueue {
        let suite = "MailNotificationModeTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let q = try DatabaseQueue()
        try AppDatabase.migrator(defaults: defaults).migrate(q, upTo: "v82")
        try q.write { db in
            try db.execute(sql: """
                INSERT INTO account (id, displayName, senderName)
                VALUES ('w@x.com', 'Work', ''), ('h@x.com', 'Home', '')
                """)
        }
        try AppDatabase.migrator(defaults: defaults).migrate(q)
        return q
    }

    private func set(_ q: DatabaseQueue, _ id: String, _ mode: MailNotificationMode) throws -> [String] {
        try q.write { db -> [String] in
            var withdrawn: [String] = []
            try MailNotificationMode.set(db, accountId: id, mode: mode) { withdrawn.append($0) }
            return withdrawn
        }
    }

    private func modes(_ q: DatabaseQueue) throws -> [String: MailNotificationMode] {
        try q.read { db in
            Dictionary(uniqueKeysWithValues: try Account.fetchAll(db)
                .map { ($0.id, MailNotificationMode(stored: $0.mailNotifications)) })
        }
    }

    func testExistingAccountsKeepAllNewMail() throws {
        let q = try migratedDatabase()
        XCTAssertEqual(try modes(q), ["w@x.com": .all, "h@x.com": .all])
    }

    /// "Off" withdraws the account's delivered notifications, as turning
    /// sender and subject off does; "Important mail only" does not.
    func testOffWithdrawsTheAccountsDeliveredNotifications() throws {
        let q = try migratedDatabase()
        XCTAssertEqual(try set(q, "w@x.com", .important), [])
        XCTAssertEqual(try set(q, "h@x.com", .off), ["h@x.com"])
        XCTAssertEqual(try modes(q), ["w@x.com": .important, "h@x.com": .off])
        XCTAssertEqual(try set(q, "h@x.com", .all), [])
        XCTAssertEqual(try modes(q), ["w@x.com": .important, "h@x.com": .all])
    }

    /// "Off" withdraws only new-mail notifications: the account's
    /// reminders and scheduled sends stay, as do other accounts'.
    func testOffWithdrawsOnlyTheAccountsMailNotifications() {
        let salt = "s"
        let mail = NotificationContent.identifier(kind: .mail, accounts: ["h@x.com"], key: "k", salt: salt)
        let reminder = NotificationContent.identifier(kind: .reminder, accounts: ["h@x.com"], key: "k", salt: salt)
        let other = NotificationContent.identifier(kind: .mail, accounts: ["w@x.com"], key: "k", salt: salt)
        func withdrawn(_ id: String) -> Bool {
            NotificationContent.belongs(id, toAccount: "h@x.com", kinds: [.mail], salt: salt)
        }
        XCTAssertTrue(withdrawn(mail))
        XCTAssertFalse(withdrawn(reminder))
        XCTAssertFalse(withdrawn(other))
        XCTAssertTrue(withdrawn("mail.legacy"))
        XCTAssertFalse(withdrawn("reminder.legacy"))
        // Without kinds, removal of the account still takes every kind.
        XCTAssertTrue(NotificationContent.belongs(reminder, toAccount: "h@x.com", salt: salt))
    }

    // MARK: - Regression: posted while frontmost, nothing appeared

    private final class FakeDelegateHolder: NotificationDelegateHolding {
        weak var delegate: (any UNUserNotificationCenterDelegate)?
    }

    /// The defect: no delegate was ever set on the notification center, and
    /// macOS then drops what an app posts while it is frontmost. Launch now
    /// installs one, and it asks for a banner and a place in Notification
    /// Center, as in the background.
    @MainActor
    func testLaunchInstallsAPresenterThatShowsBannersWhileFrontmost() {
        let center = FakeDelegateHolder()
        XCTAssertNil(center.delegate)
        Notifier.installPresenter(on: center)
        XCTAssertTrue(center.delegate === Notifier.presenter)
        XCTAssertTrue(NotificationPresenter.foregroundOptions.contains(.banner))
        XCTAssertTrue(NotificationPresenter.foregroundOptions.contains(.list))
    }

    // MARK: - Authorization status, read from a fake center

    private struct FakeSettings: NotificationSettingsReading {
        var status: UNAuthorizationStatus
        var alert: UNNotificationSetting
        func authorizationAndAlertSetting() async -> (UNAuthorizationStatus, UNNotificationSetting) {
            (status, alert)
        }
    }

    func testAuthorizationIsReadFromTheCenter() async {
        let cases: [(UNAuthorizationStatus, UNNotificationSetting, NotificationAuthorization)] = [
            (.notDetermined, .notSupported, .notDetermined),
            (.denied, .disabled, .denied),
            (.authorized, .enabled, .allowed(alerts: true)),
            (.authorized, .disabled, .allowed(alerts: false)),
            (.provisional, .enabled, .allowed(alerts: true)),
        ]
        for (status, alert, expected) in cases {
            let read = await Notifier.authorization(from: FakeSettings(status: status, alert: alert))
            XCTAssertEqual(read, expected, "\(status.rawValue)/\(alert.rawValue)")
        }
        XCTAssertEqual(NotificationAuthorization.denied.label, "not allowed in System Settings")
    }

    // MARK: - The diagnostic line says no more than a time and a code

    func testLastPostSummary() {
        let at = Date(timeIntervalSince1970: 0)
        let time: (Date) -> String = { _ in "10:42" }
        XCTAssertEqual(MailNotificationPost.summary(nil, formatted: time),
                       "none since DreaMail started")
        XCTAssertEqual(MailNotificationPost.summary(.init(at: at, errorCode: nil), formatted: time),
                       "10:42")
        XCTAssertEqual(MailNotificationPost.summary(.init(at: at, errorCode: 1), formatted: time),
                       "10:42, refused by macOS (code 1)")
    }
}
