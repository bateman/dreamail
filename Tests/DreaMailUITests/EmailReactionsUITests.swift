import XCTest

/// Gmail's emoji reactions (DEC-133), on the demo inbox: t7's message has
/// three reaction messages (Sarah 🎉 and 👍, the user 🎉). They are not
/// shown as messages: their emoji sit under Marcus's message, grouped
/// with a count. "Add reaction" sits between the star and Reply and opens
/// the picker: the quick reactions and a round "+" for Gmail's full emoji
/// picker, in the app. The header's icons show Gmail's round background on hover.
/// Demo t10 reached the user in Bcc: no reaction there. Demo t16: a
/// reaction to the user's own message brings it to the Inbox (DEC-165).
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
            ("A reaction brings the user's sent message to the Inbox", stepReactionBringsToInbox),
            ("Add reaction sits between the star and Reply", stepButtonBetweenStarAndReply),
            ("Reactions show under the message, not as messages", stepReactionsUnderTheMessage),
            ("Hover shows Gmail's round background and the tooltip", stepHoverShowsTheCircle),
            ("The picker offers the quick reactions and a round +", stepPickerOpens),
            ("The + opens Gmail's emoji grid and sends the emoji picked", stepPlusOpensTheEmojiGrid),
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

    /// Demo t16: the user's message (Sent only) and Riley's 🎉. As in Gmail
    /// the reaction brings the conversation to the Inbox (DEC-165), the
    /// oldest row there; opened, it is one message with the chip.
    private func stepReactionBringsToInbox(_ app: XCUIApplication) {
        XCTAssertTrue(element(app, "threadRow.you@example.com:t1").appears(timeout: 10))
        let row = element(app, "threadRow.you@example.com:t16")
        guard let overList = app.threadListPoint() else {
            XCTFail("no thread row on screen"); return
        }
        var tries = 0
        while !(row.exists && row.isHittable), tries < 20 {
            overList.scroll(byDeltaX: 0, deltaY: -300)
            tries += 1
        }
        XCTAssertTrue(row.exists && row.isHittable, "t16 is in the Inbox")
        screenshot(app, "t16 in the Inbox after Riley's reaction")
        row.click()
        XCTAssertTrue(element(app, "messageReactions").appears(timeout: 5), "the reaction is a chip")
        XCTAssertEqual(frames("messageRowFrame", in: app).count, 1, "not a message card")
        let top = element(app, "threadRow.you@example.com:t1")
        while !(top.exists && top.isHittable), tries < 40 {
            overList.scroll(byDeltaX: 0, deltaY: 300)
            tries += 1
        }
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
        let more = element(app, "reactionPicker.more")
        XCTAssertTrue(more.exists, "the system's picker is one click away")
        XCTAssertEqual(more.label, "More emoji")
        XCTAssertFalse(app.textFields.matching(identifier: "reactionPicker.field").firstMatch.exists,
                       "no text field, as in Gmail")
        let lastQuick = quick.allElementsBoundByIndex.last?.frame ?? .zero
        XCTAssertGreaterThan(more.frame.minX, lastQuick.maxX, "the + comes after the quick reactions")
        XCTAssertEqual(more.frame.midY, lastQuick.midY, accuracy: 2, "on their line")
        screenshot(app, "t7 reaction picker")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(quick.firstMatch.waitForNonExistence(timeout: 5), "Esc closes the picker")
    }

    /// Gmail web: a round grey background under the icon while the pointer
    /// is over it, and the "Add reaction" tooltip.
    private func stepHoverShowsTheCircle(_ app: XCUIApplication) {
        open(app, "t7")
        let button = element(app, "messageHeaderReaction")
        XCTAssertTrue(button.appears(timeout: 5))
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)).hover()
        let idle = button.screenshot().pngRepresentation
        button.hover()
        let tag = app.descendants(matching: .helpTag).firstMatch
        XCTAssertTrue(tag.appears(timeout: 5), "the tooltip shows")
        print("EmailReactions: hover tooltip \(tag.label) \(String(describing: tag.value))")
        XCTAssertTrue(changes(button, from: idle), "the hover background is drawn under the icon")
        screenshot(app, "t7 Add reaction hovered")
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)).hover()
        _ = tag.waitForNonExistence(timeout: 10)  // the tooltip goes with the pointer
        let reply = element(app, "messageHeaderReply")
        let replyIdle = reply.screenshot().pngRepresentation
        reply.hover()
        XCTAssertTrue(changes(reply, from: replyIdle), "the header's other buttons share the hover")
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)).hover()
    }

    /// Whether `element` looks different from `idle` within a few seconds.
    private func changes(_ element: XCUIElement, from idle: Data) -> Bool {
        let deadline = Date().addingTimeInterval(3)
        repeat {
            if element.screenshot().pngRepresentation != idle { return true }
            Thread.sleep(forTimeInterval: 0.1)
        } while Date() < deadline
        return false
    }

    /// Gmail's "+" opens Gmail's own emoji picker, in the page: every emoji
    /// under Gmail's category headings, with a search field. A click sends
    /// it; the demo inbox sends nothing and says so, which proves the
    /// emoji reached Add reaction.
    private func stepPlusOpensTheEmojiGrid(_ app: XCUIApplication) {
        open(app, "t7")
        element(app, "messageHeaderReaction").click()
        let more = element(app, "reactionPicker.more")
        XCTAssertTrue(more.appears(timeout: 5))
        more.click()
        let grid = element(app, "reactionPicker.grid")
        XCTAssertTrue(grid.appears(timeout: 5), "the + opens the emoji grid")
        let headings = app.descendants(matching: .any).matching(identifier: "reactionPicker.heading")
        XCTAssertTrue(headings.firstMatch.appears(timeout: 5))
        XCTAssertEqual(headings.firstMatch.label, "Smileys & People", "Gmail's first category")
        XCTAssertGreaterThan(app.descendants(matching: .any)
            .matching(identifier: "reactionPicker.emoji").count, 9, "a grid of emoji")
        // The right-hand column stays clear of the vertical scroll bar.
        let emoji = app.descendants(matching: .any).matching(identifier: "reactionPicker.emoji")
        let rightmost = (0..<9).map { emoji.element(boundBy: $0).frame.maxX }.max() ?? 0
        XCTAssertLessThanOrEqual(rightmost, grid.frame.maxX - 12, "no emoji under the scroll bar")
        screenshot(app, "t7 emoji grid")
        let search = element(app, "reactionPicker.search")
        XCTAssertTrue(search.exists, "a search field at the top")
        // Typed with no click first: the search takes the keys at once.
        app.typeText("face with open mouth")
        XCTAssertEqual(search.value as? String, "face with open mouth", "the keys reach the search")
        let found = app.descendants(matching: .any).matching(identifier: "reactionPicker.emoji")
            .matching(NSPredicate(format: "label == %@", "face with open mouth")).firstMatch
        XCTAssertTrue(found.appears(timeout: 5), "search by name finds 😮")
        screenshot(app, "t7 emoji grid search")
        found.click()
        XCTAssertTrue(grid.waitForNonExistence(timeout: 5), "picking closes the picker")
        let notice = app.staticTexts["Sending is disabled in the demo inbox"]
        XCTAssertTrue(notice.appears(timeout: 5), "the emoji goes to Add reaction")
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
