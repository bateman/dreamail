import AppKit
import XCTest

/// The Google Chat panel (DEC-118, as changed by the owner on 3 December
/// 2026). Needs a build with `DREAMAIL_CHAT=YES`: it runs only in CI's Chat
/// UI job (`make ui-test UI_CHAT=1`), never in the default shards, which
/// build with the switch off (.github/scripts/ui-shards.py leaves this
/// folder out).
///
/// - The rail button sits directly above the gear, with the demo's badge.
/// - The panel opens and closes (button, ⌥⌘J, Esc) as a card: the mail
///   columns and their dividers do not move, and stay usable.
/// - A conversation opens in the panel, with Back to the list; Send in the
///   demo echoes the message. The compose field (history placeholder,
///   Return, Shift+Return) and the hover bar's Reply.
/// - Reactions: chips with counts that toggle the user's own, the hover
///   bar's quick reactions and its "+" emoji grid.
/// - Full screen and back.
/// - Images in a grid of thumbnails that open Quick Look; file and Drive
///   cards with name and type.
/// - Sender photos beside the first message of a group and in DM rows;
///   initials without one.
/// - A web link's preview card (title, site, image), and none with the
///   setting off.
/// - Formatting (⌘B, the "A" format bar) and the @mention list (DEC-150).
/// - Schedule send from the menu beside Send: the Scheduled row, Send now
///   and Cancel (DEC-153).
/// - Edit and Delete in the ⋮ menu of your own messages only (DEC-154);
///   an icon on every item of the panel's menus.
///
/// Demo inbox; the three-pane threshold is lowered for the 1,024 pt CI screen.
final class ChatPanelUITests: XCTestCase {
    private func launch(_ extraArguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchEnvironment["DREAMAIL_THREE_PANE_MIN_WIDTH"] = "900"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES",
                                "-NSQuitAlwaysKeepsWindows", "NO",
                                "-threadOpenStyle", "readingPane",
                                "-readingPaneHidden", "NO",
                                "-sidebarHidden", "NO"] + extraArguments
        app.terminate()
        app.launch()
        addTeardownBlock { app.terminate() }
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))
        app.activate()
        return app
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    /// On macOS a static text's string is its value; a combined element's
    /// is its label.
    private func text(_ element: XCUIElement) -> String {
        let value = element.value as? String ?? ""
        return value.isEmpty ? element.label : value
    }

    /// A message of the open conversation whose reading contains `fragment`.
    private func showing(_ app: XCUIApplication, _ fragment: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "chatPanel.message.", fragment)).firstMatch
    }

    private func chatButton(_ app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(identifier: "accountRail.chat").firstMatch
    }

    private func panel(_ app: XCUIApplication) -> XCUIElement { element(app, "chatPanel") }

    private func dividers(_ app: XCUIApplication) -> [XCUIElement] {
        app.windows.firstMatch.splitters.allElementsBoundByIndex
            .filter { $0.exists && $0.frame.width < 20 }
            .sorted { $0.frame.minX < $1.frame.minX }
    }

    private func waitGone(_ element: XCUIElement, timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while element.exists, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return !element.exists
    }

    /// Kept in the result bundle even when the test passes: the CI's Chat
    /// job uploads it, as a preview of each panel state.
    private func attachScreenshot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func openPanel(_ app: XCUIApplication) {
        let button = chatButton(app)
        XCTAssertTrue(button.waitForExistence(timeout: 10), "the Chat button is in the rail")
        button.click()
        XCTAssertTrue(panel(app).waitForExistence(timeout: 5), "the Chat panel opened")
    }

    func testButtonSitsAboveTheGearWithTheBadge() {
        let app = launch()
        let chat = chatButton(app)
        let gear = app.buttons.matching(identifier: "accountRail.settings").firstMatch
        XCTAssertTrue(chat.waitForExistence(timeout: 10))
        XCTAssertTrue(gear.exists)
        XCTAssertLessThanOrEqual(chat.frame.maxY, gear.frame.minY + 1, "above the gear")
        XCTAssertLessThan(gear.frame.minY - chat.frame.maxY, 20, "directly above it")
        XCTAssertEqual(chat.frame.midX, gear.frame.midX, accuracy: 2)
        // Ada's DM and the mention in Garden club (the demo's one account).
        XCTAssertEqual(chat.value as? String, "2 unread conversations")
    }

    func testPanelOpensAndClosesWithoutMovingTheMailColumns() {
        let app = launch()
        let list = element(app, "composeButton")
        XCTAssertTrue(list.waitForExistence(timeout: 10), "the sidebar is open")
        let before = dividers(app).map(\.frame)
        XCTAssertEqual(before.count, 2, "three panes")
        openPanel(app)
        XCTAssertEqual(dividers(app).map(\.frame), before, "opening the panel moved the mail columns")
        XCTAssertTrue(element(app, "chatPanel.list").waitForExistence(timeout: 5))
        attachScreenshot(app, "chat-panel-list")
        // ⌥⌘J closes and opens it.
        app.typeKey("j", modifierFlags: [.command, .option])
        XCTAssertTrue(waitGone(panel(app)), "⌥⌘J closed the panel")
        XCTAssertEqual(dividers(app).map(\.frame), before)
        app.typeKey("j", modifierFlags: [.command, .option])
        XCTAssertTrue(panel(app).waitForExistence(timeout: 5), "⌥⌘J opened the panel")
        // A conversation, Back to the list, another one, then Close.
        element(app, "chatPanel.row.spaces/demoTrip").click()
        element(app, "chatPanel.back").click()
        XCTAssertTrue(element(app, "chatPanel.list").waitForExistence(timeout: 5))
        element(app, "chatPanel.row.spaces/demoBo").click()
        XCTAssertTrue(element(app, "chatPanel.conversation").waitForExistence(timeout: 5))
        element(app, "chatPanel.close").click()
        XCTAssertTrue(waitGone(panel(app)), "Close closed the panel")
        // The mail list is still usable with the panel open.
        openPanel(app)
        let sent = app.descendants(matching: .any).matching(identifier: "sidebar.sent").firstMatch
        XCTAssertTrue(sent.waitForExistence(timeout: 5))
        sent.click()
        XCTAssertTrue(panel(app).exists, "the panel stays while mail is used")
    }

    func testConversationSendAndBack() {
        let app = launch()
        openPanel(app)
        let ada = element(app, "chatPanel.row.spaces/demoAda")
        XCTAssertTrue(ada.waitForExistence(timeout: 5))
        ada.click()
        XCTAssertTrue(element(app, "chatPanel.conversation").waitForExistence(timeout: 5))
        XCTAssertEqual(text(element(app, "chatPanel.title")), "Ada Example")
        XCTAssertTrue(showing(app, "(docs.example.com)").waitForExistence(timeout: 5),
                      "the link shows its real host")
        let box = element(app, "chatPanel.compose")
        box.click()
        box.typeText("Hello from the demo\r")
        XCTAssertTrue(showing(app, "Hello from the demo").waitForExistence(timeout: 5),
                      "the sent message appears")
        attachScreenshot(app, "chat-panel-conversation")
        // Esc while typing leaves the box; the panel stays. A second Esc,
        // with the focus still in the panel, closes it.
        box.click()
        app.typeKey(XCUIKeyboardKey.escape, modifierFlags: [])
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        XCTAssertTrue(panel(app).exists, "Esc in the compose box did not close the panel")
        element(app, "chatPanel.back").click()
        XCTAssertTrue(element(app, "chatPanel.list").waitForExistence(timeout: 5))
        element(app, "chatPanel.row.spaces/demoBo").click()
        let bo = element(app, "chatPanel.compose")
        XCTAssertTrue(bo.waitForExistence(timeout: 5))
        bo.click()
        app.typeKey(XCUIKeyboardKey.escape, modifierFlags: [])
        app.typeKey(XCUIKeyboardKey.escape, modifierFlags: [])
        XCTAssertTrue(waitGone(panel(app)), "the second Esc closed the panel")
    }

    /// Google Chat's compose field: the history placeholder, the emoji
    /// button, the send arrow off while empty; Shift+Return adds a line,
    /// Return sends.
    func testComposeFieldReturnAndShiftReturn() {
        let app = launch()
        openPanel(app)
        element(app, "chatPanel.row.spaces/demoBo").click()
        let box = element(app, "chatPanel.compose")
        XCTAssertTrue(box.waitForExistence(timeout: 5))
        XCTAssertEqual(box.placeholderValue, "History is off", "Bo's DM has history off")
        XCTAssertTrue(element(app, "chatPanel.emoji").exists)
        let send = element(app, "chatPanel.send")
        XCTAssertFalse(send.isEnabled, "the send arrow is off while the field is empty")
        attachScreenshot(app, "chat-compose-empty")
        box.click()
        box.typeText("First line")
        XCTAssertTrue(send.isEnabled)
        app.typeKey(XCUIKeyboardKey.return, modifierFlags: .shift)
        box.typeText("Second line")
        XCTAssertEqual(box.value as? String, "First line\nSecond line", "Shift+Return added a line, sent nothing")
        XCTAssertFalse(showing(app, "First line").exists)
        attachScreenshot(app, "chat-compose-two-lines")
        app.typeKey(XCUIKeyboardKey.return, modifierFlags: [])
        XCTAssertTrue(showing(app, "Second line").waitForExistence(timeout: 5), "Return sent the message")
        XCTAssertEqual(box.value as? String ?? "", "", "the field emptied")
        attachScreenshot(app, "chat-compose-sent")

        element(app, "chatPanel.back").click()
        element(app, "chatPanel.row.spaces/demoAda").click()
        let ada = element(app, "chatPanel.compose")
        XCTAssertTrue(ada.waitForExistence(timeout: 5))
        XCTAssertEqual(ada.placeholderValue, "History is on")
    }

    /// Gmail's Chat bar: the field first, then Formatting, Emoji and Upload inside
    /// it, and outside it the split Send (schedule caret, then arrow), on one line; the header carries the member count
    /// and "Open in Google Chat", with no row of its own.
    func testComposerBarOrderAndHeader() {
        let app = launch()
        openPanel(app)
        element(app, "chatPanel.row.spaces/demoBooks").click()
        XCTAssertTrue(element(app, "chatPanel.compose").waitForExistence(timeout: 5))
        let ids = ["chatPanel.compose", "chatPanel.formatToggle", "chatPanel.emoji", "chatPanel.add",
                   "chatPanel.sendOptions", "chatPanel.send"]
        let frames = ids.map { element(app, $0).frame }
        for (left, right) in zip(frames, frames.dropFirst()) {
            XCTAssertLessThan(left.midX, right.midX, "the bar's order: \(ids)")
        }
        let lines = frames.dropFirst().map(\.midY)
        XCTAssertLessThan(lines.max()! - lines.min()!, 3, "icons share one line")
        let header = ["chatPanel.title", "chatPanel.info", "chatPanel.openInChat", "chatPanel.minimize",
                      "chatPanel.fullScreen", "chatPanel.close"].map { element(app, $0).frame.midX }
        XCTAssertEqual(header, header.sorted(),
                       "header order: title, info, open in Chat, minimize, expand, close")
        attachScreenshot(app, "chat-composer-bar")
        element(app, "chatPanel.info").click()
        let popover = element(app, "chatPanel.infoPopover")
        XCTAssertTrue(popover.waitForExistence(timeout: 5), "the (i) opens the conversation info")
        XCTAssertTrue(app.staticTexts["8 members"].exists, "the member count")
        XCTAssertTrue(app.staticTexts["History is on"].exists, "the history setting")
        attachScreenshot(app, "chat-info-popover")
        app.typeKey(XCUIKeyboardKey.escape, modifierFlags: [])

        // The whole pill is the click area, not only the glyph: click near
        // its top or bottom edge.
        let box = element(app, "chatPanel.compose")
        box.click()
        box.typeText("Edge")
        element(app, "chatPanel.sendOptions").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).click()
        XCTAssertTrue(element(app, "chatPanel.scheduleSend").waitForExistence(timeout: 5),
                      "a click at the caret pill's top edge opens the menu")
        app.typeKey(XCUIKeyboardKey.escape, modifierFlags: [])
        element(app, "chatPanel.send").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.88)).click()
        XCTAssertTrue(showing(app, "Edge").waitForExistence(timeout: 5),
                      "a click at the send pill's bottom edge sends")
    }

    /// The hover bar's Reply quotes the message into the field; in a named
    /// space it also answers in the message's thread.
    func testHoverReplyQuotesTheMessage() {
        let app = launch()
        openPanel(app)
        element(app, "chatPanel.row.spaces/demoBooks").click()
        let vote = showing(app, "Vote for the next title")
        XCTAssertTrue(vote.waitForExistence(timeout: 5))
        vote.hover()
        let reply = element(app, "chatPanel.reply")
        XCTAssertTrue(reply.waitForExistence(timeout: 5), "the hover bar shows Reply")
        XCTAssertTrue(element(app, "chatPanel.more").exists, "and ⋮")
        XCTAssertTrue(element(app, "chatPanel.addReaction").exists, "and Add reaction")
        attachScreenshot(app, "chat-hover-bar")
        reply.click()
        let box = element(app, "chatPanel.compose")
        XCTAssertEqual(box.value as? String, "> Vote for the next title\n", "the message is quoted")
        XCTAssertTrue(element(app, "chatPanel.replyThread").waitForExistence(timeout: 5),
                      "a reply in the thread of a named space")
        attachScreenshot(app, "chat-reply-quoted")
        box.typeText("Agreed\r")
        let sent = showing(app, "Agreed")
        XCTAssertTrue(sent.waitForExistence(timeout: 5), "the reply was sent")
        XCTAssertTrue(sent.label.contains("Vote for the next title"), "with the quote: \(sent.label)")
        XCTAssertFalse(element(app, "chatPanel.replyThread").exists, "the next message is a new one")
    }

    /// ⋮ on a message: Copy text for anyone's, Edit and Delete for your own
    /// only (DEC-154). Opens the menu of `message`.
    private func openMenu(_ app: XCUIApplication, of message: XCUIElement) {
        let more = element(app, "chatPanel.more")
        // After a menu closes, a synthesized hover can start no hover: the
        // pointer leaves for the panel's title and comes back.
        var shown = false
        for _ in 0..<3 where !shown {
            element(app, "chatPanel.title").hover()
            message.hover()
            shown = more.waitForExistence(timeout: 3)
        }
        XCTAssertTrue(shown, "the hover bar shows ⋮")
        more.click()
        XCTAssertTrue(element(app, "chatPanel.copyText").waitForExistence(timeout: 5), "the menu opened")
    }

    /// Your own message, as Google Chat web (DEC-154): ⋮ → Edit opens its
    /// text in place, Save shows the new text and "Edited"; Esc cancels;
    /// ↑ in the empty box edits the last one; ⋮ → Delete asks first, then
    /// the row goes. Someone else's message offers neither.
    func testEditAndDeleteYourOwnMessageOnly() {
        let app = launch()
        openPanel(app)
        element(app, "chatPanel.row.spaces/demoBo").click()
        let others = showing(app, "Meeting at")
        XCTAssertTrue(others.waitForExistence(timeout: 5))
        openMenu(app, of: others)
        XCTAssertFalse(element(app, "chatPanel.edit").exists, "no Edit on Bo's message")
        XCTAssertFalse(element(app, "chatPanel.delete").exists, "no Delete on Bo's message")
        attachScreenshot(app, "chat-menu-others-message")
        app.typeKey(XCUIKeyboardKey.escape, modifierFlags: [])

        let own = showing(app, "See you tomorrow")
        XCTAssertTrue(own.waitForExistence(timeout: 5))
        openMenu(app, of: own)
        XCTAssertTrue(element(app, "chatPanel.delete").exists, "Delete on your own")
        attachScreenshot(app, "chat-menu-own-message")
        element(app, "chatPanel.edit").click()
        let field = element(app, "chatPanel.editField")
        XCTAssertTrue(field.waitForExistence(timeout: 5), "the text opens in place")
        XCTAssertEqual(field.value as? String, "See you tomorrow")
        XCTAssertTrue(element(app, "chatPanel.editSave").exists && element(app, "chatPanel.editCancel").exists)
        XCTAssertTrue(UITestWait.until(5) { (field.value(forKey: "hasKeyboardFocus") as? Bool) == true },
                      "the field takes the focus")
        app.typeKey("a", modifierFlags: .command)
        field.typeText("See you on *Friday*")
        attachScreenshot(app, "chat-edit-in-place")
        element(app, "chatPanel.editSave").click()
        XCTAssertTrue(waitGone(field), "Save closed the field")
        let edited = showing(app, "See you on Friday")
        XCTAssertTrue(edited.waitForExistence(timeout: 5), "the new text shows")
        XCTAssertTrue(edited.label.contains("Edited"), "marked Edited: \(edited.label)")
        XCTAssertFalse(showing(app, "See you tomorrow").exists)
        attachScreenshot(app, "chat-edited")

        // Esc cancels; ↑ in the empty compose box edits the last own message.
        let box = element(app, "chatPanel.compose")
        box.click()
        app.typeKey(XCUIKeyboardKey.upArrow, modifierFlags: [])
        XCTAssertTrue(field.waitForExistence(timeout: 5), "↑ opened the last own message")
        XCTAssertEqual(field.value as? String, "See you on *Friday*")
        XCTAssertTrue(UITestWait.until(5) { (field.value(forKey: "hasKeyboardFocus") as? Bool) == true },
                      "the field takes the focus")
        field.typeText(" maybe")
        app.typeKey(XCUIKeyboardKey.escape, modifierFlags: [])
        XCTAssertTrue(waitGone(field), "Esc closed the field")
        XCTAssertFalse(showing(app, "maybe").exists, "and saved nothing")
        XCTAssertTrue(panel(app).exists, "Esc in the field kept the panel")
        XCTAssertTrue(UITestWait.until(5) { (box.value(forKey: "hasKeyboardFocus") as? Bool) == true },
                      "and went back to the compose box")

        // A synthesized hover right after keys starts no hover here (seen
        // only under XCUITest); a click first, as a user's pointer moves.
        box.click()
        openMenu(app, of: showing(app, "See you on Friday"))
        element(app, "chatPanel.delete").click()
        let inSheet = app.sheets.buttons["Delete"].firstMatch, inDialog = app.dialogs.buttons["Delete"].firstMatch
        XCTAssertTrue(UITestWait.until(5) { inSheet.exists || inDialog.exists }, "Delete asks first")
        let confirm = inSheet.exists ? inSheet : inDialog
        XCTAssertTrue(showing(app, "See you on Friday").exists, "nothing deleted before the answer")
        attachScreenshot(app, "chat-delete-confirm")
        confirm.click()
        XCTAssertTrue(waitGone(showing(app, "See you on Friday")), "the row went")
        XCTAssertTrue(showing(app, "Meeting at").exists, "Bo's message stays")
        attachScreenshot(app, "chat-deleted")
    }

    // MARK: - Menu icons

    /// Each run of ink across `item`, in points from its left edge. A
    /// column has ink when its middle rows are not one flat colour (a
    /// glyph or a letter; a highlight or a plain background is flat);
    /// marks closer than `gap` are one run, as the letters of a word.
    private func inkRuns(_ item: XCUIElement, gap: CGFloat = 2.5) -> [ClosedRange<CGFloat>] {
        guard let cg = item.screenshot().image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              cg.width > 0, cg.height > 3 else { return [] }
        let w = cg.width, h = cg.height
        let scale = CGFloat(w) / max(item.frame.width, 1)
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return [] }
        let rows = (h / 4)..<(h - h / 4)
        let inked: [Bool] = (0..<w).map { x in
            var low = 255, high = 0
            for y in rows {
                let i = (y * w + x) * 4
                let luminance = (Int(pixels[i]) * 3 + Int(pixels[i + 1]) * 6 + Int(pixels[i + 2])) / 10
                low = min(low, luminance)
                high = max(high, luminance)
            }
            return high - low > 70
        }
        let maxGap = max(Int(gap * scale), 1)
        var runs: [ClosedRange<CGFloat>] = []
        var x = 0
        while x < w {
            guard inked[x] else { x += 1; continue }
            var end = x
            var probe = x + 1
            while probe < w, probe - end <= maxGap {
                if inked[probe] { end = probe }
                probe += 1
            }
            runs.append(CGFloat(x) / scale...CGFloat(end + 1) / scale)
            x = probe
        }
        // A mark on the item's left edge is the menu's border, not a glyph:
        // the first item's frame takes in the menu's rounded top corner, and
        // on some runners that edge was inked at x = 0, so "Open" read as
        // that edge, then its icon as the title (main, run 47454361930:
        // marks at 0, 17, 36; the other items at 17, 36).
        return runs.filter { $0.lowerBound >= 2 }
    }

    /// The menu row named `name` that is on screen (a closed menu's items
    /// have an empty frame).
    private func menuRow(_ app: XCUIApplication, _ name: String) -> XCUIElement {
        let all = app.menuItems.matching(NSPredicate(format: "label == %@ OR title == %@", name, name))
        return all.allElementsBoundByIndex.first { !$0.frame.isEmpty } ?? all.firstMatch
    }

    /// Every row of an open menu shows an icon, then its title, the titles
    /// in one column (as ToolbarMoreMenuUITests).
    private func assertIcons(_ app: XCUIApplication, _ names: [String], file: StaticString = #filePath,
                             line: UInt = #line) {
        var titleStarts: [String: CGFloat] = [:]
        for name in names {
            let item = menuRow(app, name)
            XCTAssertTrue(UITestWait.until(5) { item.exists && !item.frame.isEmpty }, "\(name) is in the menu",
                          file: file, line: line)
            let runs = inkRuns(item).filter { $0.lowerBound >= 4 }
            XCTAssertGreaterThanOrEqual(runs.count, 2, "\(name): an icon, then the title; marks at \(runs)",
                                        file: file, line: line)
            guard runs.count >= 2 else { continue }
            XCTAssertLessThanOrEqual(runs[0].upperBound - runs[0].lowerBound, 24,
                                     "\(name): the first mark is a glyph; marks at \(runs)", file: file, line: line)
            titleStarts[name] = runs[1].lowerBound
        }
        if let low = titleStarts.values.min(), let high = titleStarts.values.max() {
            XCTAssertLessThanOrEqual(high - low, 2, "every title starts after the icon column: \(titleStarts)",
                                     file: file, line: line)
        }
    }

    private func keepScreen(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// The list's context menu and a message's ⋮ menu show an icon on every
    /// item, as Gmail and Google Chat web; Delete is the destructive one.
    func testChatMenusHaveIcons() {
        let app = launch()
        openPanel(app)
        let ada = element(app, "chatPanel.row.spaces/demoAda")
        XCTAssertTrue(ada.waitForExistence(timeout: 5))
        ada.rightClick()
        XCTAssertTrue(UITestWait.until(5) { !self.menuRow(app, "Mark as read").frame.isEmpty }, "the context menu")
        keepScreen("chat-list-menu-icons")
        assertIcons(app, ["Mark as read"])
        app.typeKey(XCUIKeyboardKey.escape, modifierFlags: [])

        ada.click()
        let own = showing(app, "Could you send the")
        XCTAssertTrue(own.waitForExistence(timeout: 5))
        openMenu(app, of: own)
        keepScreen("chat-message-menu-icons")
        assertIcons(app, ["Copy text", "Edit", "Delete"])
        app.typeKey(XCUIKeyboardKey.escape, modifierFlags: [])
    }

    /// The demo's last sent text as Google got it (a UI-test-only element).
    private func sentText(_ app: XCUIApplication) -> String {
        let probe = element(app, "chatPanel.demoSent")
        XCTAssertTrue(probe.waitForExistence(timeout: 5), "the demo sent a message")
        return text(probe)
    }

    /// Formatting as Google Chat web: ⌘B wraps the selected word in Chat's
    /// markup, the "A" button shows and hides the format bar, whose buttons
    /// style the selection; the markup is what is sent.
    func testFormattingShortcutAndFormatBar() {
        let app = launch()
        openPanel(app)
        element(app, "chatPanel.row.spaces/demoAda").click()
        let box = element(app, "chatPanel.compose")
        XCTAssertTrue(box.waitForExistence(timeout: 5))
        box.click()
        box.typeText("make it bold")
        app.typeKey(XCUIKeyboardKey.leftArrow, modifierFlags: [.shift, .option])
        app.typeKey("b", modifierFlags: .command)
        XCTAssertEqual(box.value as? String, "make it *bold*", "⌘B wrapped the selected word")
        attachScreenshot(app, "chat-format-bold-shortcut")

        let toggle = element(app, "chatPanel.formatToggle")
        XCTAssertFalse(element(app, "chatPanel.formatBar").exists, "the bar starts hidden, as Chat web")
        toggle.click()
        XCTAssertTrue(element(app, "chatPanel.formatBar").waitForExistence(timeout: 5), "the A button shows the bar")
        for style in ["bold", "italic", "strike", "code", "codeBlock", "bullet", "link"] {
            XCTAssertTrue(element(app, "chatPanel.format.\(style)").exists, style)
        }
        XCTAssertFalse(element(app, "chatPanel.format.underline").exists, "the API cannot send underline")
        element(app, "chatPanel.format.italic").click()
        XCTAssertEqual(box.value as? String, "make it *_bold_*", "the bar styled the still selected word")
        attachScreenshot(app, "chat-format-bar")
        app.typeKey(XCUIKeyboardKey.rightArrow, modifierFlags: .command)
        app.typeKey(XCUIKeyboardKey.return, modifierFlags: [])
        XCTAssertTrue(showing(app, "make it bold").waitForExistence(timeout: 5), "sent and shown styled")
        XCTAssertEqual(sentText(app), "make it *_bold_*")
        attachScreenshot(app, "chat-format-sent")
        toggle.click()
        XCTAssertTrue(waitGone(element(app, "chatPanel.formatBar")), "the A button hides the bar")
    }

    /// @mentions as Google Chat web: "@" opens the space's members (and
    /// "@all" in a named space), typing filters, Tab or a click picks, Esc
    /// closes the list without leaving the field; a pick goes out as
    /// `<users/…>`.
    func testMentionListPicksAndSendsUserTags() {
        let app = launch()
        openPanel(app)
        element(app, "chatPanel.row.spaces/demoGarden").click()
        let box = element(app, "chatPanel.compose")
        XCTAssertTrue(box.waitForExistence(timeout: 5))
        box.click()
        box.typeText("@")
        let list = element(app, "chatPanel.mentions")
        XCTAssertTrue(list.waitForExistence(timeout: 5), "@ opened the list")
        XCTAssertTrue(element(app, "chatPanel.mention.users/all").exists, "@all in a named space")
        XCTAssertTrue(element(app, "chatPanel.mention.users/demoDee").exists)
        attachScreenshot(app, "chat-mention-list")
        app.typeKey(XCUIKeyboardKey.escape, modifierFlags: [])
        XCTAssertTrue(waitGone(list), "Esc closed the list")
        XCTAssertTrue(panel(app).exists, "and nothing else")
        box.typeText("de")
        XCTAssertTrue(list.waitForExistence(timeout: 5), "typing opens it again")
        XCTAssertFalse(element(app, "chatPanel.mention.users/demoAda").exists, "filtered")
        app.typeKey(XCUIKeyboardKey.tab, modifierFlags: [])
        XCTAssertEqual(box.value as? String, "@Dee Example ", "Tab picked Dee")
        XCTAssertTrue(waitGone(list))
        box.typeText("and @")
        let all = element(app, "chatPanel.mention.users/all")
        XCTAssertTrue(all.waitForExistence(timeout: 5))
        all.click()
        XCTAssertEqual(box.value as? String, "@Dee Example and @all ")
        attachScreenshot(app, "chat-mention-picked")
        box.typeText("seeds?\r")
        XCTAssertTrue(showing(app, "@Dee Example and @all seeds?").waitForExistence(timeout: 5),
                      "shown with the names")
        XCTAssertEqual(sentText(app), "<users/demoDee> and <users/all> seeds?")
        attachScreenshot(app, "chat-mention-sent")
    }

    /// Schedule send as Google Chat web: the menu beside Send, a preset
    /// time; the message waits in a "Scheduled" row (when, Edit, Send now,
    /// Cancel) that says this Mac sends it. Send now posts it; Cancel drops
    /// one.
    func testScheduleSendFromTheSendMenu() {
        let app = launch()
        openPanel(app)
        element(app, "chatPanel.row.spaces/demoBo").click()
        let box = element(app, "chatPanel.compose")
        XCTAssertTrue(box.waitForExistence(timeout: 5))
        let options = element(app, "chatPanel.sendOptions")
        XCTAssertTrue(options.exists, "the menu beside Send")
        XCTAssertFalse(options.isEnabled, "off while the field is empty")

        func schedule(_ message: String) {
            box.click()
            box.typeText(message)
            options.click()
            let item = app.menuItems["Schedule send"]
            XCTAssertTrue(item.waitForExistence(timeout: 5))
            item.click()
            let preset = app.sheets.firstMatch.buttons.matching(
                NSPredicate(format: "label BEGINSWITH %@", "Tomorrow morning")).firstMatch
            XCTAssertTrue(preset.waitForExistence(timeout: 5), "the presets of mail's Schedule send")
            attachScreenshot(app, "chat-schedule-picker")
            preset.click()
        }

        schedule("See you at the market")
        let row = element(app, "chatPanel.scheduled.row")
        XCTAssertTrue(row.waitForExistence(timeout: 5), "the Scheduled row")
        XCTAssertTrue(row.label.contains("See you at the market"), row.label)
        XCTAssertTrue(row.label.contains("Sends tomorrow at"), row.label)
        XCTAssertEqual(box.value as? String ?? "", "", "the field cleared")
        XCTAssertTrue(element(app, "chatPanel.scheduled").label.contains("DreaMail must be open")
                      || app.staticTexts["Sends from this Mac; DreaMail must be open"].exists,
                      "it says who sends it")
        XCTAssertFalse(showing(app, "See you at the market").exists, "not sent yet")
        attachScreenshot(app, "chat-scheduled-row")

        element(app, "chatPanel.scheduled.sendNow").click()
        XCTAssertTrue(showing(app, "See you at the market").waitForExistence(timeout: 5), "Send now posted it")
        XCTAssertTrue(waitGone(row), "and the row went")
        XCTAssertEqual(sentText(app), "See you at the market")
        attachScreenshot(app, "chat-scheduled-sent-now")

        schedule("Never mind")
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        element(app, "chatPanel.scheduled.cancel").click()
        XCTAssertTrue(waitGone(row), "Cancel dropped it")
        XCTAssertFalse(showing(app, "Never mind").exists, "never sent")
        attachScreenshot(app, "chat-scheduled-cancelled")
    }

    /// Reactions under a message as chips with their counts, the user's own
    /// marked; a click on a chip adds or takes off the user's.
    func testReactionChipsToggle() {
        let app = launch()
        openPanel(app)
        element(app, "chatPanel.row.spaces/demoBooks").click()
        let thumbs = element(app, "chatPanel.reaction.👍")
        XCTAssertTrue(thumbs.waitForExistence(timeout: 5), "the demo's reactions show")
        XCTAssertTrue(thumbs.label.hasPrefix("👍 3, your reaction"), thumbs.label)
        XCTAssertTrue(thumbs.label.contains("You, Eli, Fay"), "who reacted: \(thumbs.label)")
        let party = element(app, "chatPanel.reaction.🎉")
        XCTAssertTrue(party.label.hasPrefix("🎉 1:"), party.label)
        attachScreenshot(app, "chat-reaction-chips")
        thumbs.click()
        XCTAssertTrue(thumbs.label.hasPrefix("👍 2:"), "the user's own taken off: \(thumbs.label)")
        party.click()
        XCTAssertTrue(party.label.hasPrefix("🎉 2, your reaction"), "the user's added: \(party.label)")
        attachScreenshot(app, "chat-reaction-chips-toggled")
    }

    /// A Drive rich link shows as a chip with the Drive icon and the link;
    /// a bare URL in the text is a link that shows its host.
    func testRichLinkChipAndBareLink() {
        let app = launch()
        openPanel(app)
        element(app, "chatPanel.row.spaces/demoAda").click()
        let chip = element(app, "chatPanel.richLink.drive")
        XCTAssertTrue(chip.waitForExistence(timeout: 5), "the Drive chip shows")
        XCTAssertTrue(chip.label.hasPrefix("Drive file, "), chip.label)
        XCTAssertTrue(chip.label.contains("docs.google.com"), "the link: \(chip.label)")
        XCTAssertTrue(panel(app).frame.contains(chip.frame), "inside the card")
        attachScreenshot(app, "chat-rich-link-chip")
        element(app, "chatPanel.back").click()
        element(app, "chatPanel.row.spaces/demoTrip").click()
        let bare = showing(app, "travel.example.com")
        XCTAssertTrue(bare.waitForExistence(timeout: 5), "the message with a bare URL shows")
        XCTAssertTrue(bare.label.contains("https://travel.example.com/trip_2027/tickets"), bare.label)
        // The row is one accessibility element (its links are not separate
        // elements): the unit tests check the link itself.
        XCTAssertFalse(bare.label.contains("<"), "no raw markup: \(bare.label)")
        attachScreenshot(app, "chat-bare-link")
    }

    /// Two images show as a grid of two thumbnails, loaded from the demo's
    /// media.download; a file and a Drive file show as cards with name and
    /// type; a click on a thumbnail opens the full image in Quick Look.
    func testImagesGridFileCardsAndViewer() {
        let app = launch()
        openPanel(app)
        element(app, "chatPanel.row.spaces/demoCy").click()
        XCTAssertTrue(element(app, "chatPanel.images").waitForExistence(timeout: 5), "the image grid shows")
        let tiles = app.buttons.matching(identifier: "chatPanel.image")
        XCTAssertEqual(tiles.count, 2, "two thumbnails")
        let first = tiles.element(boundBy: 0), second = tiles.element(boundBy: 1)
        for tile in [first, second] {
            let shown = NSPredicate(format: "value == %@", "Shown")
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: shown, object: tile)],
                                          timeout: 10), .completed, "the thumbnail loaded: \(tile.label)")
        }
        let card = panel(app).frame, a = first.frame, b = second.frame
        XCTAssertTrue(card.contains(a) && card.contains(b), "inside the card: \(card) \(a) \(b)")
        XCTAssertEqual(a.minY, b.minY, accuracy: 1, "side by side")
        XCTAssertEqual(a.width, b.width, accuracy: 1)
        XCTAssertLessThanOrEqual(a.maxX, b.minX + 1, "\(a) \(b)")
        XCTAssertEqual(first.label, "Image, lake.png")

        let file = element(app, "chatPanel.file")
        XCTAssertTrue(file.waitForExistence(timeout: 5), "the file card shows")
        XCTAssertTrue(file.label.hasPrefix("tickets.pdf, "), file.label)
        XCTAssertTrue(file.label.contains("PDF"), "its type: \(file.label)")
        let drive = element(app, "chatPanel.driveFile")
        XCTAssertTrue(drive.exists, "the Drive card shows")
        XCTAssertEqual(drive.label, "Trip plan, Google Docs")
        attachScreenshot(app, "chat-images-and-files")

        first.click()
        // The system panel names itself, not the file.
        let viewer = app.windows.matching(NSPredicate(format: "title == %@", "Quick Look")).firstMatch
        XCTAssertTrue(viewer.waitForExistence(timeout: 10), "Quick Look shows the image")
        let shot = XCTAttachment(screenshot: viewer.screenshot())
        shot.name = "chat-image-viewer"
        shot.lifetime = .keepAlways
        add(shot)
        app.typeKey(XCUIKeyboardKey.escape, modifierFlags: [])
        XCTAssertTrue(waitGone(viewer), "Esc closes the viewer")
    }

    /// Sending files as Google Chat web: "+" offers "Upload from computer"
    /// (the system file picker); a pasted image becomes a chip with its name
    /// and size that can be removed; Send uploads it (in memory in the
    /// demo) and the conversation shows the image.
    func testAttachPasteAndSendAnImage() {
        let app = launch()
        openPanel(app)
        element(app, "chatPanel.row.spaces/demoBo").click()
        let box = element(app, "chatPanel.compose")
        XCTAssertTrue(box.waitForExistence(timeout: 5))
        let add = element(app, "chatPanel.add")
        XCTAssertTrue(add.exists, "the + button")
        add.click()
        let item = app.menuItems["Upload from computer"]
        XCTAssertTrue(item.waitForExistence(timeout: 5))
        attachScreenshot(app, "chat-upload-menu")
        item.click()
        let deadline = Date().addingTimeInterval(10)
        var picker: XCUIElement?
        while picker == nil, Date() < deadline {
            picker = [app.sheets.firstMatch, app.dialogs.firstMatch].first { $0.exists }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        XCTAssertNotNil(picker, "the file picker opened")
        app.typeKey(XCUIKeyboardKey.escape, modifierFlags: [])
        if let picker { XCTAssertTrue(waitGone(picker), "Esc closes the picker") }

        // ⌘V of an image in the field: a chip, not text.
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setData(Self.png(), forType: .png)
        box.click()
        app.typeKey("v", modifierFlags: .command)
        let chip = element(app, "chatPanel.upload")
        XCTAssertTrue(chip.waitForExistence(timeout: 5), "the pasted image is a chip")
        XCTAssertTrue(chip.label.hasPrefix("image.png, "), chip.label)
        XCTAssertEqual(box.value as? String ?? "", "", "nothing pasted as text")
        element(app, "chatPanel.upload.remove").click()
        XCTAssertTrue(waitGone(chip), "remove takes the chip off")
        box.click()
        app.typeKey("v", modifierFlags: .command)
        XCTAssertTrue(chip.waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, "chatPanel.send").isEnabled, "a file alone can be sent")
        attachScreenshot(app, "chat-upload-chip")

        box.click()
        box.typeText("Photo from the trip\r")
        XCTAssertTrue(waitGone(chip, timeout: 10), "the chip went with the message")
        XCTAssertTrue(showing(app, "Photo from the trip").waitForExistence(timeout: 5), "the message appears")
        let image = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@",
                                                     "chatPanel.image", "Image, image.png")).firstMatch
        XCTAssertTrue(image.waitForExistence(timeout: 5), "the sent image shows")
        let shown = NSPredicate(format: "value == %@", "Shown")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: shown, object: image)],
                                      timeout: 10), .completed, "its thumbnail shows")
        attachScreenshot(app, "chat-upload-sent")
    }

    /// A small two-colour PNG, drawn here.
    private static func png() -> Data {
        let image = NSImage(size: NSSize(width: 64, height: 48), flipped: false) { rect in
            NSColor.systemTeal.setFill()
            rect.fill()
            NSColor.systemOrange.setFill()
            NSRect(x: 0, y: 0, width: rect.width, height: rect.height / 3).fill()
            return true
        }
        let rep = NSBitmapImageRep(data: image.tiffRepresentation!)!
        return rep.representation(using: .png, properties: [:])!
    }

    /// Sender photos (C4): the round photo beside a group's first message
    /// only, initials for a sender without one, and the photo in DM rows.
    func testSenderPhotosAtGroupStartsAndInDMRows() {
        let app = launch()
        openPanel(app)
        let adaRow = element(app, "chatPanel.row.spaces/demoAda")
        XCTAssertTrue(adaRow.waitForExistence(timeout: 5))
        // At 1x the 32 pt disc is ~800 px, about half of it the photo's pink
        // background (~400 px; ~1,600 at 2x): 150 passes with a wide margin.
        XCTAssertGreaterThan(photoPixels(adaRow), 150, "Ada's DM row shows her photo")
        XCTAssertEqual(photoPixels(element(app, "chatPanel.row.spaces/demoBo")), 0, "Bo has none: initials")
        attachScreenshot(app, "chat-sender-photos-list")

        adaRow.click()
        let first = showing(app, "report draft")
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        let avatars = app.descendants(matching: .any).matching(identifier: "chatPanel.avatar")
        // a1 (you), then Ada's a2; her a3, a5 and a4 follow within 5 minutes.
        XCTAssertEqual(avatars.allElementsBoundByIndex.map(\.label), ["Photo of You", "Photo of Ada"])
        let ada = avatars.element(boundBy: 1).frame
        XCTAssertEqual(ada.width, 32, accuracy: 1)
        XCTAssertEqual(ada.minY, first.frame.minY, accuracy: 3, "level with the name line")
        XCTAssertLessThanOrEqual(ada.maxX, first.frame.minX, "at the start of the message")
        let later = showing(app, "numbers are in this sheet")
        XCTAssertEqual(later.frame.minX, first.frame.minX, accuracy: 1, "later messages keep the column")
        attachScreenshot(app, "chat-sender-photos-group")

        element(app, "chatPanel.back").click()
        element(app, "chatPanel.row.spaces/demoBo").click()
        XCTAssertTrue(showing(app, "Meeting at").waitForExistence(timeout: 5))
        XCTAssertEqual(avatars.allElementsBoundByIndex.map(\.label), ["Bo", "Photo of You"],
                       "Bo without a photo shows his initial")
        attachScreenshot(app, "chat-sender-photos-initials")
    }

    /// Web link previews (C3): the demo's link shows a card with the page's
    /// title, site and image, served by the demo's fake site (no network);
    /// with the setting off, the same message has no card.
    func testLinkPreviewCardAndNoneWithTheSettingOff() {
        let app = launch()
        openPanel(app)
        element(app, "chatPanel.row.spaces/demoGarden").click()
        let card = element(app, "chatPanel.linkPreview")
        XCTAssertTrue(card.waitForExistence(timeout: 10), "the preview card shows")
        XCTAssertTrue(card.label.hasPrefix("Lake Loop & Ridge Trail, trails.example.org · Example Trails"), card.label)
        XCTAssertTrue(card.label.contains("8 km walk"), "its description: \(card.label)")
        let withImage = NSPredicate(format: "value == %@", "With image")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: withImage, object: card)],
                                      timeout: 10), .completed, "the card has its image")
        XCTAssertTrue(panel(app).frame.contains(card.frame), "inside the panel: \(card.frame)")
        // Between its message and the next one (a message's accessibility
        // frame spans its whole row, card included).
        let message = showing(app, "trails.example.org"), next = showing(app, "bring the seeds")
        XCTAssertGreaterThan(card.frame.minY, message.frame.minY, "below its message's start")
        XCTAssertLessThanOrEqual(card.frame.maxY, next.frame.minY + 1, "above the next message")
        // The image's green sky (`ChatDemo.linkImageSky`), by hue.
        XCTAssertGreaterThan(greenPixels(card), 100, "the image is drawn")
        attachScreenshot(app, "chat-link-preview")
        app.terminate()

        let off = launch(["-chatLinkPreviews", "NO"])
        openPanel(off)
        element(off, "chatPanel.row.spaces/demoGarden").click()
        XCTAssertTrue(showing(off, "trails.example.org").waitForExistence(timeout: 5), "the message shows")
        XCTAssertFalse(element(off, "chatPanel.linkPreview").waitForExistence(timeout: 3), "no card when off")
        attachScreenshot(off, "chat-link-preview-off")
    }

    private func greenPixels(_ element: XCUIElement) -> Int {
        guard let rep = NSBitmapImageRep(data: element.screenshot().pngRepresentation) else { return -1 }
        var count = 0
        for x in 0..<rep.pixelsWide {
            for y in 0..<rep.pixelsHigh {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if (0.22...0.40).contains(c.hueComponent), c.saturationComponent > 0.35,
                   c.brightnessComponent > 0.5 { count += 1 }
            }
        }
        return count
    }

    /// Pixels of the pink of Ada's demo photo (`ChatDemo.photoColor`) in the
    /// element's left 60 points, where a row's avatar sits. By hue: the
    /// screenshot's color management shifts the exact components, and the
    /// initial discs are other system colors (Bo's is purple).
    private func photoPixels(_ element: XCUIElement) -> Int {
        guard let rep = NSBitmapImageRep(data: element.screenshot().pngRepresentation) else { return -1 }
        let scale = CGFloat(rep.pixelsWide) / max(element.frame.width, 1)
        var count = 0
        for x in 0..<min(Int(60 * scale), rep.pixelsWide) {
            for y in 0..<rep.pixelsHigh {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if (0.86...0.94).contains(c.hueComponent), c.saturationComponent > 0.35,
                   c.brightnessComponent > 0.6 { count += 1 }
            }
        }
        return count
    }

    /// DEC-161: a sender without a Chat photo shows their Google contact's,
    /// matched by Google profile (Dee is `ContactsDemo`'s c4).
    func testSenderWithoutChatPhotoShowsTheContactPhoto() {
        let app = launch()
        openPanel(app)
        element(app, "chatPanel.row.spaces/demoGarden").click()
        let avatars = app.descendants(matching: .any).matching(identifier: "chatPanel.avatar")
        XCTAssertTrue(UITestWait.until { avatars.allElementsBoundByIndex.map(\.label).contains("Photo of Dee") },
                      "Dee's contact photo: \(avatars.allElementsBoundByIndex.map(\.label))")
        attachScreenshot(app, "chat-contact-photo")
    }

    /// Many reactions wrap onto more lines inside the card, never clipped.
    func testManyReactionChipsWrapInsideTheCard() {
        let app = launch()
        openPanel(app)
        element(app, "chatPanel.row.spaces/demoTrip").click()
        let last = element(app, "chatPanel.reaction.😀")
        XCTAssertTrue(last.waitForExistence(timeout: 5))
        let card = panel(app).frame
        let chips = element(app, "chatPanel.reactions")
            .descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "chatPanel.reaction."))
            .allElementsBoundByIndex
        XCTAssertEqual(chips.count, 13)
        for chip in chips {
            XCTAssertTrue(card.contains(chip.frame), "\(chip.identifier) \(chip.frame) inside \(card)")
        }
        XCTAssertGreaterThan(Set(chips.map { $0.frame.minY.rounded() }).count, 1, "more than one line")
        attachScreenshot(app, "chat-reaction-chips-wrapped")
    }

    /// The hover bar's quick reactions add one under the message; clicking
    /// it again takes it off. Its "+" opens the emoji grid with search.
    func testHoverBarQuickReactionsAndPicker() {
        let app = launch()
        openPanel(app)
        element(app, "chatPanel.row.spaces/demoBo").click()
        let meeting = showing(app, "Meeting at")
        XCTAssertTrue(meeting.waitForExistence(timeout: 5))
        meeting.hover()
        let quick = app.descendants(matching: .any).matching(identifier: "chatPanel.quickReaction")
        XCTAssertTrue(quick.firstMatch.waitForExistence(timeout: 5), "the hover bar shows quick reactions")
        XCTAssertEqual(quick.count, 3)
        XCTAssertEqual(quick.firstMatch.label, "React with 👍", "Google Chat's defaults before any use")
        XCTAssertTrue(element(app, "chatPanel.addReaction").exists)
        attachScreenshot(app, "chat-hover-quick-reactions")
        quick.firstMatch.click()
        let chip = element(app, "chatPanel.reaction.👍")
        XCTAssertTrue(chip.waitForExistence(timeout: 5), "the reaction shows under the message")
        XCTAssertTrue(chip.label.hasPrefix("👍 1, your reaction"), chip.label)
        meeting.hover()
        quick.firstMatch.click()
        XCTAssertTrue(waitGone(chip), "clicking the user's own reaction took it off")

        meeting.hover()
        element(app, "chatPanel.addReaction").click()
        let grid = element(app, "reactionPicker.grid")
        XCTAssertTrue(grid.waitForExistence(timeout: 5), "the + opens the emoji grid")
        app.typeText("face with open mouth")
        let found = app.descendants(matching: .any).matching(identifier: "reactionPicker.emoji")
            .matching(NSPredicate(format: "label == %@", "face with open mouth")).firstMatch
        XCTAssertTrue(found.waitForExistence(timeout: 5), "the search finds 😮")
        attachScreenshot(app, "chat-reaction-picker-search")
        found.click()
        XCTAssertTrue(waitGone(grid), "picking closes the picker")
        let wow = element(app, "chatPanel.reaction.😮")
        XCTAssertTrue(wow.waitForExistence(timeout: 5), "the picked emoji shows under the message")
        XCTAssertTrue(wow.label.hasPrefix("😮 1, your reaction"), wow.label)
        attachScreenshot(app, "chat-reaction-picked")
    }

    func testFullScreenAndBack() {
        let app = launch()
        openPanel(app)
        let card = panel(app).frame
        let window = app.windows.firstMatch.frame
        element(app, "chatPanel.fullScreen").click()
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        let full = panel(app).frame
        XCTAssertGreaterThan(full.width, card.width + 300, "full screen widened the panel")
        XCTAssertGreaterThan(full.height, card.height, "full screen made it taller")
        XCTAssertLessThanOrEqual(full.maxX, window.maxX)
        // Side by side when it fits: the list stays beside a conversation.
        element(app, "chatPanel.row.spaces/demoAda").click()
        XCTAssertTrue(element(app, "chatPanel.conversation").waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, "chatPanel.list").exists, "list and conversation side by side")
        attachScreenshot(app, "chat-panel-full-screen")
        element(app, "chatPanel.fullScreen").click()
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        XCTAssertEqual(panel(app).frame.width, card.width, accuracy: 1, "back to the card")
        // Esc with the focus in the panel's list (not typing) closes it.
        element(app, "chatPanel.fullScreen").click()
        let bo = element(app, "chatPanel.row.spaces/demoBo")
        XCTAssertTrue(bo.waitForExistence(timeout: 5))
        bo.click()
        app.typeKey(XCUIKeyboardKey.escape, modifierFlags: [])
        XCTAssertTrue(waitGone(panel(app)), "Esc closed the panel")
    }

    /// Gmail Chat's minimize: "–" leaves the conversation's bar (name and
    /// badge); a click on it brings the card back as it was, the half-typed
    /// draft included. Close stays apart.
    func testMinimizeKeepsTheConversationAndTheDraft() {
        let app = launch()
        openPanel(app)
        element(app, "chatPanel.row.spaces/demoBo").click()
        let box = element(app, "chatPanel.compose")
        XCTAssertTrue(box.waitForExistence(timeout: 5))
        box.click()
        box.typeText("half typed")
        attachScreenshot(app, "chat-minimize-1-open")
        element(app, "chatPanel.minimize").click()
        let bar = element(app, "chatPanel.bar")
        XCTAssertTrue(bar.waitForExistence(timeout: 5), "minimized to its bar")
        XCTAssertTrue(waitGone(panel(app)), "the card is gone")
        XCTAssertTrue(bar.label.contains("Bo Example"), "the bar names the conversation: \(bar.label)")
        attachScreenshot(app, "chat-minimize-2-bar")
        bar.click()
        XCTAssertTrue(panel(app).waitForExistence(timeout: 5), "a click on the bar restores it")
        XCTAssertEqual(text(element(app, "chatPanel.title")), "Bo Example")
        XCTAssertEqual(element(app, "chatPanel.compose").value as? String, "half typed", "the draft stayed")
        attachScreenshot(app, "chat-minimize-3-restored")
        element(app, "chatPanel.minimize").click()
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        chatButton(app).click()
        XCTAssertTrue(panel(app).waitForExistence(timeout: 5), "the rail button restores a minimized card")
        element(app, "chatPanel.close").click()
        XCTAssertTrue(waitGone(panel(app)))
        XCTAssertFalse(bar.exists, "Close leaves no bar")
    }

    /// Gmail Chat: ":)" then a space becomes 🙂; one ⌘Z gives ":) " back.
    /// Not inside a word.
    func testEmoticonBecomesEmojiAndUndoRestoresIt() {
        let app = launch()
        openPanel(app)
        element(app, "chatPanel.row.spaces/demoBo").click()
        let box = element(app, "chatPanel.compose")
        XCTAssertTrue(box.waitForExistence(timeout: 5))
        box.click()
        box.typeText("ok :)")
        attachScreenshot(app, "chat-emoticon-1-typed")
        box.typeText(" ")
        let converted = NSPredicate(format: "value == %@", "ok 🙂 ")
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: converted, evaluatedWith: box)], timeout: 3), .completed,
                       "the emoticon became its emoji: \(box.value as? String ?? "")")
        attachScreenshot(app, "chat-emoticon-2-emoji")
        app.typeKey("z", modifierFlags: .command)
        XCTAssertEqual(box.value as? String, "ok :) ", "one ⌘Z gives the typed text back")
        box.typeText("a:b ")
        XCTAssertEqual(box.value as? String, "ok :) a:b ", "nothing inside a word")
    }

    /// The compose box's emoji button opens the reactions' picker (search
    /// and categories), and the pick goes in at the caret.
    func testComposerEmojiButtonOpensTheReactionPicker() {
        let app = launch()
        openPanel(app)
        element(app, "chatPanel.row.spaces/demoBo").click()
        let box = element(app, "chatPanel.compose")
        XCTAssertTrue(box.waitForExistence(timeout: 5))
        box.click()
        box.typeText("ab")
        app.typeKey(XCUIKeyboardKey.leftArrow, modifierFlags: [])
        element(app, "chatPanel.emoji").click()
        XCTAssertTrue(element(app, "reactionPicker.search").waitForExistence(timeout: 5), "the compact picker opened")
        XCTAssertTrue(element(app, "reactionPicker.grid").exists)
        attachScreenshot(app, "chat-composer-emoji-picker")
        element(app, "reactionPicker.emoji").click()
        XCTAssertTrue(waitGone(element(app, "reactionPicker.search")), "a pick closes the picker")
        box.typeText("c")
        let value = box.value as? String ?? ""
        XCTAssertTrue(value.hasPrefix("a") && value.hasSuffix("cb") && value.count == 4,
                      "the emoji went in at the caret, the focus stayed in the field: \(value)")
    }

    /// With a compose card open the Chat panel sits left of it; in a narrow
    /// window it is only its title bar, and a click on the bar opens it
    /// again (the compose card minimizes), with its conversation kept.
    func testChatSitsLeftOfComposeAndCollapsesWhenNarrow() {
        let app = launch()
        let window = app.windows.firstMatch
        XCTAssertTrue(element(app, "composeButton").waitForExistence(timeout: 10))
        // Narrow the window so the two cards cannot both fit.
        let edge = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
            .withOffset(CGVector(dx: -1, dy: 0))
        edge.drag(to: edge.withOffset(CGVector(dx: -400, dy: 0)))
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        openPanel(app)
        element(app, "chatPanel.row.spaces/demoAda").click()
        XCTAssertTrue(element(app, "chatPanel.conversation").waitForExistence(timeout: 5))
        element(app, "composeButton").click()
        let composeEdge = element(app, "compose.fullScreen")
        XCTAssertTrue(composeEdge.waitForExistence(timeout: 5), "the compose card opened")
        let bar = element(app, "chatPanel.bar")
        XCTAssertTrue(bar.waitForExistence(timeout: 5), "in a narrow window Chat is only its bar")
        XCTAssertFalse(panel(app).exists)
        // The compose card's left edge: 620 pt wide, 16 pt from the window's edge.
        let composeLeft = window.frame.maxX - 16 - 620
        XCTAssertLessThanOrEqual(bar.frame.maxX, composeLeft + 1, "Chat sits left of compose, never over it")
        attachScreenshot(app, "chat-panel-collapsed-beside-compose")
        bar.click()
        XCTAssertTrue(panel(app).waitForExistence(timeout: 5), "a click on the bar opens Chat again")
        XCTAssertEqual(text(element(app, "chatPanel.title")), "Ada Example", "the conversation stayed open")
        XCTAssertFalse(composeEdge.exists, "the compose card minimized to make room")
    }

    /// The divider rules (C-100) hold with the panel open: each divider
    /// still moves only its neighbours.
    func testDividersStillMoveWithThePanelOpen() {
        let app = launch()
        XCTAssertTrue(element(app, "composeButton").waitForExistence(timeout: 10))
        openPanel(app)
        var found = dividers(app)
        guard found.count == 2 else { return XCTFail("expected two dividers, found \(found.count)") }
        let window = app.windows.firstMatch
        let paneBefore = window.frame.maxX - found[1].frame.maxX
        let firstBefore = found[0].frame.minX
        let start = found[0].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
        start.drag(to: start.withOffset(CGVector(dx: -30, dy: 0)))
        found = dividers(app)
        XCTAssertEqual(found.count, 2)
        guard found.count == 2 else { return }
        XCTAssertNotEqual(found[0].frame.minX, firstBefore, accuracy: 5, "the 1|2 divider did not move (\(app.dividerInputLag))")
        XCTAssertEqual(window.frame.maxX - found[1].frame.maxX, paneBefore, accuracy: 1,
                       "dragging 1|2 moved the reading pane")
        XCTAssertTrue(panel(app).exists)
    }
}
