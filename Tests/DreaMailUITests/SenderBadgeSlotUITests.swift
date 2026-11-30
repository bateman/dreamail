import XCTest

/// The OpenPGP badge sits right after the sender's name, in the name row, as
/// Gmail's verified-sender check, in a fixed square: the date, the header
/// controls and the row's height are the same with and without it, collapsed
/// and open. OpenPGP is off in the UI-test build, so the slot is measured
/// with its UI-test stand-in (`DREAMAIL_UI_TEST_SENDER_BADGE=1`), which takes
/// the same place as every badge (signed, can't verify, warning, error). It
/// measures the slot, not the real badge; C-107 checks that by hand.
/// Demo t2 has four messages: three collapsed rows, then the newest open.
final class SenderBadgeSlotUITests: XCTestCase {
    private struct Header: Equatable {
        var senders: [CGRect] = []
        var badges: [CGRect] = []
        var dates: [CGRect] = []
        var controls: [CGRect] = []
        var rows: [CGRect] = []
        var addresses: [CGRect] = []
    }

    private static let controlIds = ["messageHeaderStar", "messageHeaderReply",
                                     "messageHeaderReplyAll", "messageHeaderMore"]

    private func launch(badge: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchEnvironment["DREAMAIL_DEMO_LABELS"] = "small"
        if badge { app.launchEnvironment["DREAMAIL_UI_TEST_SENDER_BADGE"] = "1" }
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES",
                                "-accentColor", "",
                                "-NSQuitAlwaysKeepsWindows", "NO",
                                "-readingPaneHidden", "NO",
                                "-threadOpenStyle", "readingPane",
                                "-fontScale", "1.0"]
        app.terminate()
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.appears(timeout: 10))
        app.activate()
        return app
    }

    /// Frames of `identifier`, top to bottom, from one snapshot.
    private func frames(_ identifier: String, in root: XCUIElementSnapshot) -> [CGRect] {
        var out: [CGRect] = []
        func walk(_ node: XCUIElementSnapshot) {
            if node.identifier == identifier, !node.frame.isEmpty { out.append(node.frame) }
            node.children.forEach(walk)
        }
        walk(root)
        return out.sorted { $0.minY < $1.minY }
    }

    private func header(_ app: XCUIApplication) -> Header {
        guard let root = try? app.snapshot() else { return Header() }
        return Header(senders: frames("messageSender", in: root),
                      badges: frames("messageSenderBadge", in: root),
                      dates: frames("messageHeaderDate", in: root),
                      controls: Self.controlIds.flatMap { frames($0, in: root) },
                      rows: frames("messageRowFrame", in: root),
                      addresses: frames("messageSenderAddress", in: root))
    }

    /// The header of demo t2 once two reads 0.3 s apart agree.
    private func openedHeader(badge: Bool) -> Header {
        let app = launch(badge: badge)
        defer { app.terminate() }
        let back = app.buttons.matching(identifier: "compactBackButton").firstMatch
        if back.exists { back.click() }
        let row = app.descendants(matching: .any)
            .matching(identifier: "threadRow.you@example.com:t2").firstMatch
        XCTAssertTrue(row.appears(timeout: 10))
        row.click()
        var last = header(app)
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            let now = header(app)
            if now == last, now.rows.count == 4, now.senders.count == 4,
               now.controls.count == Self.controlIds.count,
               !badge || now.badges.count == 4 {
                return now
            }
            last = now
        }
        XCTFail("the header did not settle: \(last)")
        return last
    }

    func testTheBadgeFollowsTheNameAndMovesNothingElse() {
        let plain = openedHeader(badge: false)
        let badged = openedHeader(badge: true)
        print("SenderBadgeSlot: senders \(badged.senders), badges \(badged.badges), dates \(badged.dates)")
        XCTAssertEqual(plain.badges, [], "no badge, no slot")
        guard badged.badges.count == 4, badged.senders.count == 4,
              plain.dates.count == badged.dates.count else { return }

        // In the name row of every message, collapsed (three) and open (the
        // newest): on the name's line, just to its right.
        for (name, badge) in zip(badged.senders, badged.badges) {
            XCTAssertGreaterThan(badge.midY, name.minY, "on the name's line: \(name) \(badge)")
            XCTAssertLessThan(badge.midY, name.maxY, "on the name's line: \(name) \(badge)")
            XCTAssertGreaterThanOrEqual(badge.minX, name.maxX - 0.5, "after the name: \(name) \(badge)")
            XCTAssertLessThanOrEqual(badge.minX, name.maxX + 8, "right after the name: \(name) \(badge)")
            XCTAssertEqual(badge.width, 16, accuracy: 0.5, "a fixed square")
            XCTAssertEqual(badge.height, 16, accuracy: 0.5, "a fixed square")
        }
        // The badge vouches for the address, not the name: with a badge the
        // From address shows on every collapsed row (the open row's menu
        // label carries it too; C-107 checks it by eye).
        XCTAssertEqual(plain.addresses, [], "no badge, no forced address")
        XCTAssertGreaterThanOrEqual(badged.addresses.count, 3, "\(badged.addresses)")
        for (date, badge) in zip(badged.dates, badged.badges) {
            XCTAssertLessThanOrEqual(badge.maxX, date.minX, "before the date: \(badge) \(date)")
        }

        // Nothing else moves: the name, the date, the controls, the rows.
        let pairs: [(String, [CGRect], [CGRect])] = [
            ("names start", plain.senders, badged.senders),
            ("dates", plain.dates, badged.dates),
            ("controls", plain.controls, badged.controls),
            ("rows", plain.rows, badged.rows),
        ]
        for (what, before, after) in pairs {
            XCTAssertEqual(before.count, after.count, what)
            for (a, b) in zip(before, after) {
                XCTAssertEqual(a.minX, b.minX, accuracy: 0.5, "\(what): \(a) vs \(b)")
                XCTAssertEqual(a.minY, b.minY, accuracy: 0.5, "\(what): \(a) vs \(b)")
                if what != "names start" {
                    XCTAssertEqual(a.width, b.width, accuracy: 0.5, "\(what): \(a) vs \(b)")
                    XCTAssertEqual(a.height, b.height, accuracy: 0.5, "\(what): \(a) vs \(b)")
                }
            }
        }
    }
}
