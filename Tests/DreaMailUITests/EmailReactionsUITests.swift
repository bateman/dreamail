import XCTest

/// Gmail's emoji reactions (DEC-133), on the demo inbox: t7's message has
/// three reaction messages (Sarah 🎉 and 👍, the user 🎉). They are not
/// shown as messages: their emoji sit under Marcus's message, grouped
/// with a count. "Add reaction" sits between the star and Reply and opens
/// the picker. Demo t10 reached the user in Bcc: no reaction there.
final class EmailReactionsUITests: XCTestCase {
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchEnvironment["DREAMAIL_DEMO_LABELS"] = "small"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES",
                                "-accentColor", "",
                                "-NSQuitAlwaysKeepsWindows", "NO",
                                "-readingPaneHidden", "NO",
                                "-threadOpenStyle", "readingPane",
                                "-fontScale", "1.0"]
        app.terminate()
        app.launch()
        addTeardownBlock { app.terminate() }
        XCTAssertTrue(app.windows.firstMatch.appears(timeout: 10))
        app.activate()
        return app
    }

    private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func frames(_ identifier: String, in app: XCUIApplication) -> [CGRect] {
        guard let root = try? app.snapshot() else { return [] }
        var out: [CGRect] = []
        func walk(_ node: XCUIElementSnapshot) {
            if node.identifier == identifier, !node.frame.isEmpty { out.append(node.frame) }
            node.children.forEach(walk)
        }
        walk(root)
        return out.sorted { $0.minY < $1.minY }
    }

    private func open(_ app: XCUIApplication, _ thread: String) {
        let back = app.buttons.matching(identifier: "compactBackButton").firstMatch
        if back.exists { back.click() }
        let row = element(app, "threadRow.you@example.com:\(thread)")
        XCTAssertTrue(row.appears(timeout: 10), thread)
        row.click()
        XCTAssertTrue(element(app, "threadSubject").appears(timeout: 5))
    }

    private func screenshot(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testEmailReactions() {
        let app = launch()
        let steps: [(String, (XCUIApplication) -> Void)] = [
            ("Add reaction sits between the star and Reply", stepButtonBetweenStarAndReply),
            ("Reactions show under the message, not as messages", stepReactionsUnderTheMessage),
            ("The picker offers the quick reactions and more", stepPickerOpens),
            ("No reaction where the user is in Bcc", stepBccHasNoReaction),
        ]
        for (name, step) in steps {
            XCTContext.runActivity(named: name) { _ in step(app) }
        }
    }

    private func stepButtonBetweenStarAndReply(_ app: XCUIApplication) {
        open(app, "t7")
        let ids = ["messageHeaderStar", "messageHeaderReaction", "messageHeaderReply"]
        for id in ids {
            XCTAssertTrue(element(app, id).appears(timeout: 5), "\(id) is in the header")
        }
        let star = element(app, "messageHeaderStar").frame
        let reaction = element(app, "messageHeaderReaction").frame
        let reply = element(app, "messageHeaderReply").frame
        print("EmailReactions: star \(star), reaction \(reaction), reply \(reply)")
        XCTAssertGreaterThanOrEqual(reaction.minX, star.maxX, "after the star")
        XCTAssertLessThanOrEqual(reaction.maxX, reply.minX, "before Reply")
        XCTAssertEqual(reaction.midY, star.midY, accuracy: 3, "on the star's line")
        XCTAssertEqual(reaction.width, reply.width, accuracy: 2, "the size of its neighbours")
        XCTAssertEqual(reaction.minX - star.maxX, reply.minX - reaction.maxX, accuracy: 2,
                       "the same spacing on both sides")
        XCTAssertTrue(element(app, "messageHeaderReaction").isEnabled)
        screenshot(app, "t7 header with Add reaction")
    }

    private func stepReactionsUnderTheMessage(_ app: XCUIApplication) {
        open(app, "t7")
        let chips = element(app, "messageReactions")
        XCTAssertTrue(chips.appears(timeout: 5), "the reactions are shown")
        XCTAssertEqual(frames("messageRowFrame", in: app).count, 1,
                       "the three reaction messages are not messages of the conversation")
        let labels = app.descendants(matching: .any).matching(identifier: "messageReaction")
            .allElementsBoundByIndex.map(\.label)
        XCTAssertEqual(labels, ["🎉 2: You, Sarah Chen", "👍 1: Sarah Chen"],
                       "grouped by emoji, with the count and who reacted")
        let date = element(app, "messageHeaderDate").frame
        XCTAssertGreaterThan(chips.frame.minY, date.maxY, "under the message's header")
        let row = frames("messageRowFrame", in: app).first ?? .zero
        XCTAssertTrue(row.contains(CGPoint(x: chips.frame.midX, y: chips.frame.midY)),
                      "inside the message's own row")
        screenshot(app, "t7 reactions under the message")
    }

    private func stepPickerOpens(_ app: XCUIApplication) {
        open(app, "t7")
        let button = element(app, "messageHeaderReaction")
        XCTAssertTrue(button.appears(timeout: 5))
        button.click()
        let quick = app.descendants(matching: .any).matching(identifier: "reactionPicker.quick")
        XCTAssertTrue(quick.firstMatch.appears(timeout: 5), "the picker opens")
        XCTAssertEqual(quick.allElementsBoundByIndex.map(\.label), ["👍", "❤️", "🎉", "😂", "😮", "🙏"])
        XCTAssertTrue(element(app, "reactionPicker.more").exists, "the system's picker is one click away")
        screenshot(app, "t7 reaction picker")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(quick.firstMatch.waitForNonExistence(timeout: 5), "Esc closes the picker")
    }

    private func stepBccHasNoReaction(_ app: XCUIApplication) {
        open(app, "t10")
        let button = element(app, "messageHeaderReaction")
        XCTAssertTrue(button.appears(timeout: 5), "the button is there")
        XCTAssertFalse(button.isEnabled, "but disabled: the user is in Bcc")
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).hover()
        button.hover()
        let tag = app.descendants(matching: .helpTag).firstMatch
        XCTAssertTrue(tag.appears(timeout: 5), "the tooltip says why")
        screenshot(app, "t10 reaction disabled, tooltip")
        XCTAssertFalse(element(app, "messageReactions").exists)
    }
}
