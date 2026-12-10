import XCTest

/// A new message keeps its whole bottom bar (format bar, Send) inside the
/// floating card (580 pt, clamped by a short window) with a tall rendered
/// Gmail signature, also with Cc and Bcc open, and Full screen fills the
/// host and back.
/// `DREAMAIL_DEMO_SIGNATURE=long` gives the demo account a signature past
/// the compose block's height limit.
final class ComposeFooterUITests: XCTestCase {
    private let gmailName = "you@example.com"

    /// The compose host: the window below its toolbar (ContentView's
    /// ComposeHostFrameKey). The UI-test target cannot import the app.
    private func hostHeight(_ app: XCUIApplication) -> CGFloat {
        let toolbar = app.toolbars.firstMatch
        XCTAssertTrue(toolbar.exists, "the main window has its toolbar")
        return app.windows.firstMatch.frame.maxY - toolbar.frame.maxY
    }

    /// `ComposePlacement.effectiveFloatingCardHeight`: preferred 580, less
    /// the 12 pt top gutter and 16 pt bottom padding, floor 260.
    private func floatingHeight(_ app: XCUIApplication) -> CGFloat {
        min(580, max(260, hostHeight(app) - 28))
    }

    /// `ComposePlacement.fullScreenCardHeight`: the host less the gutters.
    private func fullScreenHeight(_ app: XCUIApplication) -> CGFloat {
        max(260, hostHeight(app) - 28)
    }

    /// `pinsOptions`: the "⋮" toggles kept to Gmail's defaults (off) for
    /// this run, whatever an earlier run left; false lets a test flip them.
    private func launchDemo(pinsOptions: Bool = true, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchEnvironment["DREAMAIL_DEMO_LABELS"] = "small"
        app.launchEnvironment["DREAMAIL_DEMO_SIGNATURE"] = "long"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES",
                                "-accentColor", "",
                                "-NSQuitAlwaysKeepsWindows", "NO",
                                "-readingPaneHidden", "NO",
                                "-threadOpenStyle", "readingPane"] + extra
        if pinsOptions {
            app.launchArguments += ["-composePlainText", "NO", "-composeDefaultFullScreen", "NO"]
        }
        app.terminate()
        app.launch()
        addTeardownBlock { app.terminate() }
        XCTAssertTrue(app.windows.firstMatch.appears(timeout: 10))
        app.activate()
        return app
    }

    /// A conversation open first: the new message is the floating card
    /// over it.
    private func openNewMessage(_ app: XCUIApplication) -> XCUIElement {
        let thread = app.descendants(matching: .any)
            .matching(identifier: "threadRow.you@example.com:t1").firstMatch
        XCTAssertTrue(thread.appears(timeout: 10))
        thread.click()
        XCTAssertTrue(app.staticTexts.matching(identifier: "threadSubject").firstMatch
            .appears(timeout: 5), "the conversation is open")
        app.typeKey("c", modifierFlags: [])
        let card = app.descendants(matching: .any).matching(identifier: "composeCard").firstMatch
        XCTAssertTrue(card.appears(timeout: 5), "a new message opens the floating card")
        let expected = floatingHeight(app)
        XCTAssertTrue(UITestWait.until(5) { abs(card.frame.height - expected) <= 1 },
                      "the floating card is \(expected) pt high, not \(card.frame.height)")
        return card
    }

    /// Picks the Gmail signature once it has arrived (the launch refresh
    /// runs in the background) and waits for its block to measure itself.
    private func chooseGmailSignature(_ app: XCUIApplication) {
        let button = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == 'compose.signature' OR label == 'Insert signature'")).firstMatch
        XCTAssertTrue(button.appears(timeout: 5))
        var chosen = false
        let deadline = Date().addingTimeInterval(15)
        repeat {
            button.click()
            if app.menuItems[gmailName].appears(timeout: 2) {
                app.menuItems[gmailName].click()
                chosen = true
            } else {
                app.typeKey(XCUIKeyboardKey.escape, modifierFlags: [])
            }
        } while !chosen && Date() < deadline
        XCTAssertTrue(chosen, "the Gmail signature should be in the menu")
        let block = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == 'compose.richSignature' OR label == 'Signature'")).firstMatch
        XCTAssertTrue(block.appears(timeout: 5), "the rendered signature is shown")
        XCTAssertTrue(UITestWait.until(10) { block.frame.height > 41 },
                      "the signature block grows to its content: \(block.frame)")
    }

    /// Send and the format bar lie inside the card, and Send can be clicked.
    private func assertFooterInside(_ card: XCUIElement, _ when: String) {
        let send = card.buttons.matching(NSPredicate(format: "label == 'Send'")).firstMatch
        let bold = card.descendants(matching: .any).matching(identifier: "composeFormat.bold").firstMatch
        func inside(_ element: XCUIElement) -> Bool {
            element.exists && element.frame.minY >= card.frame.minY - 1
                && element.frame.maxY <= card.frame.maxY + 1
        }
        XCTAssertTrue(UITestWait.until(5) { inside(send) && inside(bold) },
                      "\(when): the footer must stay inside the card: send \(send.frame), "
                      + "bold \(bold.frame), card \(card.frame)")
        XCTAssertTrue(send.isHittable, "\(when): Send can be clicked")
    }

    func testTallSignatureKeepsFooterAndFullScreenToggles() {
        let app = launchDemo()
        let card = openNewMessage(app)
        chooseGmailSignature(app)
        assertFooterInside(card, "floating")

        // Gmail's header on a new message: Minimize, Full screen, Close.
        XCTAssertTrue(card.buttons.matching(NSPredicate(format: "label == 'Minimize'"))
            .firstMatch.exists, "the header has Minimize")
        XCTAssertTrue(card.buttons.matching(NSPredicate(
            format: "label == 'Close' OR label == 'Save draft and close'")).firstMatch.exists,
                      "the header has Close")
        let fullScreen = card.descendants(matching: .any)
            .matching(identifier: "compose.fullScreen").firstMatch
        XCTAssertTrue(fullScreen.appears(timeout: 5), "the header has Full screen")

        // Full screen fills the host's height. In the default 640 pt window
        // the 580 pt card is already clamped to that height, so it only
        // grows where the host has room past the floating card.
        let floating = card.frame
        let full = fullScreenHeight(app)
        fullScreen.click()
        XCTAssertTrue(UITestWait.until(5) { abs(card.frame.height - full) <= 1 },
                      "full screen is \(full) pt high (floating \(floating)): \(card.frame)")
        assertFooterInside(card, "full screen")

        fullScreen.click()
        XCTAssertTrue(UITestWait.until(5) {
            abs(card.frame.height - floating.height) <= 1 && abs(card.frame.width - floating.width) <= 1
        }, "leaving full screen gives the floating card back (\(floating)): \(card.frame)")
        assertFooterInside(card, "back to floating")
    }

    /// A draft opened again from Drafts (draft-only: the reading pane stays
    /// empty) is the same floating card, and its Gmail signature
    /// (`DemoSeed` t12, saved in Gmail web) is shown once, rendered, with
    /// no copy of it as text in the editor.
    func testAReopenedDraftIsTheFloatingCardWithItsSignatureOnce() {
        let app = launchDemo()
        let card = app.descendants(matching: .any).matching(identifier: "composeCard").firstMatch
        let signature = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == 'compose.richSignature' OR label == 'Signature'"))
        // The Gmail signature arrives in the background at launch: a new
        // message shows it rendered once it is there; then it closes.
        let thread = app.descendants(matching: .any)
            .matching(identifier: "threadRow.you@example.com:t1").firstMatch
        XCTAssertTrue(thread.appears(timeout: 10))
        app.typeKey("c", modifierFlags: [])
        XCTAssertTrue(card.appears(timeout: 5))
        XCTAssertTrue(signature.firstMatch.appears(timeout: 15), "the Gmail signature has arrived")
        app.typeKey(XCUIKeyboardKey.escape, modifierFlags: [])
        XCTAssertTrue(UITestWait.until(5) { !card.exists }, "the untouched message closes")

        // Go → Drafts: the sidebar starts collapsed in UI tests.
        let go = app.menuBars.menuBarItems["Go"]
        XCTAssertTrue(go.appears(timeout: 5))
        go.click()
        let drafts = app.menuItems["Drafts"]
        XCTAssertTrue(drafts.appears(timeout: 5))
        drafts.click()
        let row = app.descendants(matching: .any)
            .matching(identifier: "threadRow.you@example.com:t12").firstMatch
        XCTAssertTrue(row.appears(timeout: 10), "the demo draft is in Drafts")
        row.click()
        XCTAssertTrue(card.appears(timeout: 5), "the draft opens in the floating card")
        let expected = floatingHeight(app)
        XCTAssertTrue(UITestWait.until(5) { abs(card.frame.height - expected) <= 1 },
                      "a reopened draft is \(expected) pt high, not \(card.frame.height)")
        XCTAssertTrue(signature.firstMatch.appears(timeout: 5), "its signature is shown rendered")
        XCTAssertEqual(signature.count, 1, "the signature once")
        // The body editor (by identifier where exposed, as in
        // SignatureMenuUITests): the text view holding the draft's text.
        func bodyText() -> String {
            let byId = app.textViews.matching(identifier: "compose.body").firstMatch
            if byId.exists { return byId.value as? String ?? "" }
            return card.textViews.allElementsBoundByIndex
                .compactMap { $0.value as? String }.first { $0.contains("Agenda") } ?? ""
        }
        XCTAssertTrue(UITestWait.until(5) { bodyText().contains("Agenda") },
                      "the draft's text is in the editor")
        let text = bodyText()
        XCTAssertFalse(text.contains("-- "), "no signature as text in the editor: \(text)")
        XCTAssertFalse(text.contains("*Example Studio*"), "no Markdown markers: \(text)")
        assertFooterInside(card, "reopened draft")
    }

    /// A reply with the Gmail signature: the quote pill is there, the body
    /// editor keeps room above the signature (screenshot in the result bundle).
    func testReplyWithSignatureLeavesRoomForTheBody() {
        let app = launchDemo()
        let thread = app.descendants(matching: .any)
            .matching(identifier: "threadRow.you@example.com:t1").firstMatch
        XCTAssertTrue(thread.appears(timeout: 10))
        // The Gmail signature arrives in the background at launch: wait for
        // it on a new message first, since Esc in the menu loop below would
        // close an untouched reply.
        let newCard = app.descendants(matching: .any).matching(identifier: "composeCard").firstMatch
        app.typeKey("c", modifierFlags: [])
        XCTAssertTrue(newCard.appears(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == 'compose.richSignature' OR label == 'Signature'"))
            .firstMatch.appears(timeout: 15), "the Gmail signature has arrived")
        app.typeKey(XCUIKeyboardKey.escape, modifierFlags: [])
        XCTAssertTrue(UITestWait.until(5) { !newCard.exists }, "the untouched message closes")
        thread.click()
        XCTAssertTrue(app.staticTexts.matching(identifier: "threadSubject").firstMatch
            .appears(timeout: 5), "the conversation is open")
        app.typeKey("r", modifierFlags: [])
        // Inline in the reading pane, as Gmail; the floating card where there is none.
        let card = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier IN {'composeCard', 'composeInline'}")).firstMatch
        XCTAssertTrue(card.appears(timeout: 5), "a reply opens the compose view")
        chooseGmailSignature(app)
        let pill = card.buttons.matching(NSPredicate(format: "label == 'Show quoted text'")).firstMatch
        XCTAssertTrue(pill.appears(timeout: 5), "the quote is behind the pill")
        // The body's scroll view carries the identifier.
        let editor = app.descendants(matching: .any).matching(identifier: "compose.body").firstMatch
        XCTAssertTrue(editor.exists)
        XCTAssertGreaterThanOrEqual(editor.frame.height, 60, "the body shows several lines: \(editor.frame)")
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.name = "reply-with-signature"
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testCcBccAndTallSignatureKeepFooter() {
        let app = launchDemo()
        let card = openNewMessage(app)
        chooseGmailSignature(app)
        let cc = card.buttons.matching(NSPredicate(format: "label == 'Cc'")).firstMatch
        XCTAssertTrue(cc.appears(timeout: 5))
        cc.click()
        // Either button opens both fields, and both buttons go.
        let bcc = card.buttons.matching(NSPredicate(format: "label == 'Bcc'")).firstMatch
        XCTAssertTrue(UITestWait.until(5) { !cc.exists && !bcc.exists }, "Cc and Bcc are open")
        assertFooterInside(card, "Cc and Bcc open")
    }

    // MARK: Gmail's footer: order, Schedule send, More options, Send + archive

    private func element(_ id: String, in root: XCUIElement) -> XCUIElement {
        root.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    /// Send at the far left, a tool, "⋮", Discard at the far right.
    func testFooterOrderIsGmails() {
        let app = launchDemo()
        let card = openNewMessage(app)
        let send = element("compose.send", in: card)
        let schedule = element("compose.scheduleSend", in: card)
        let bold = element("composeFormat.bold", in: card)
        let more = element("compose.moreTools", in: card)
        let discard = element("compose.discard", in: card)
        for (name, item) in [("Send", send), ("Schedule send", schedule), ("Bold", bold),
                             ("More options", more), ("Discard", discard)] {
            XCTAssertTrue(item.appears(timeout: 5), "\(name) is in the footer")
        }
        XCTAssertLessThanOrEqual(send.frame.maxX, schedule.frame.minX + 1, "▾ is right of Send")
        XCTAssertLessThan(schedule.frame.maxX, bold.frame.minX, "the tools follow Send")
        XCTAssertLessThan(bold.frame.maxX, more.frame.minX, "⋮ follows the tools")
        XCTAssertLessThan(more.frame.maxX, discard.frame.minX, "Discard is last")
        XCTAssertLessThanOrEqual(send.frame.minX - card.frame.minX, 40, "Send at the far left: \(send.frame)")
        XCTAssertLessThanOrEqual(card.frame.maxX - discard.frame.maxX, 40,
                                 "Discard at the far right: \(discard.frame) in \(card.frame)")
        XCTAssertFalse(element("compose.sendAndArchive", in: card).exists,
                       "no Send + archive on a new message")
    }

    /// ▾ opens a menu: the zone, three presets with their date, Pick date &
    /// time, which opens Gmail's dialog; a past time is refused there.
    func testScheduleSendMenuAndPickDateAndTime() {
        let app = launchDemo()
        let card = openNewMessage(app)
        // Send and its ▾ wait for a recipient.
        let to = app.textFields.matching(identifier: "addressField.To").firstMatch
        XCTAssertTrue(to.appears(timeout: 5))
        to.click()
        to.typeText("ann@example.net")
        let caret = element("compose.scheduleSend", in: card)
        XCTAssertTrue(caret.appears(timeout: 5))
        XCTAssertTrue(UITestWait.until(5) { caret.isEnabled }, "▾ is on once there is a recipient")
        caret.click()
        let zone = TimeZone.current.localizedName(
            for: TimeZone.current.isDaylightSavingTime(for: Date()) ? .daylightSaving : .standard,
            locale: .current) ?? ""
        XCTAssertTrue(app.menuItems["Schedule send"].appears(timeout: 5), "the menu's header")
        // The app may name the zone in English while the test runs in the Mac's language.
        let english = TimeZone.current.localizedName(
            for: TimeZone.current.isDaylightSavingTime(for: Date()) ? .daylightSaving : .standard,
            locale: Locale(identifier: "en_US")) ?? ""
        XCTAssertTrue(app.menuItems[zone].exists || app.menuItems[english].exists,
                      "the time zone \(zone) / \(english)")
        let morning = app.menuItems.matching(NSPredicate(
            format: "title BEGINSWITH 'Tomorrow morning' OR label BEGINSWITH 'Tomorrow morning'")).firstMatch
        XCTAssertTrue(morning.exists, "Tomorrow morning")
        XCTAssertTrue(app.menuItems.matching(NSPredicate(
            format: "title BEGINSWITH 'Tomorrow afternoon' OR label BEGINSWITH 'Tomorrow afternoon'"))
            .firstMatch.exists, "Tomorrow afternoon")
        let pick = app.menuItems["Pick date & time"]
        XCTAssertTrue(pick.exists)
        pick.click()

        let confirm = element("scheduleSend.confirm", in: app)
        XCTAssertTrue(confirm.appears(timeout: 5), "Pick date & time opens its dialog")
        XCTAssertTrue(confirm.isEnabled, "now, to the minute, can be scheduled")
        // Days before today cannot be picked (when the grid shows yesterday).
        let calendar = Calendar.current
        let yesterday = calendar.date(byAdding: .day, value: -1, to: Date())!
        let parts = calendar.dateComponents([.year, .month, .day], from: yesterday)
        let key = String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
        let past = element("calendarPickerDay.\(key)", in: app)
        if past.exists { XCTAssertFalse(past.isEnabled, "yesterday is not selectable") }

        // A time earlier today is refused, as Gmail does.
        let time = element("scheduleSend.time", in: app)
        XCTAssertTrue(time.exists)
        time.click()
        time.typeKey("a", modifierFlags: .command)
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        let earlier = Date().addingTimeInterval(-3 * 3600)
        // Before 3 AM "three hours ago" is yesterday: use the date field instead.
        if calendar.isDateInToday(earlier) {
            time.typeText(formatter.string(from: earlier))
        } else {
            time.typeText(formatter.string(from: Date()))
            let date = element("scheduleSend.date", in: app)
            date.click()
            date.typeKey("a", modifierFlags: .command)
            let day = DateFormatter()
            day.dateStyle = .medium
            day.timeStyle = .none
            date.typeText(day.string(from: yesterday))
        }
        XCTAssertTrue(element("scheduleSend.problem", in: app).appears(timeout: 5),
                      "a past time says why")
        XCTAssertFalse(confirm.isEnabled, "a past time cannot be scheduled")
        app.buttons["Cancel"].click()
        XCTAssertTrue(UITestWait.until(5) { !confirm.exists }, "Cancel closes the dialog")
        XCTAssertTrue(card.exists, "the message is still open")
    }

    /// "⋮" holds Gmail's options; Plain text mode strips the formatting
    /// after Gmail's warning and hides the format tools; Default to full
    /// screen fills the host. Both go back off at the end.
    func testMoreOptionsMenu() {
        let app = launchDemo(pinsOptions: false)
        let card = openNewMessage(app)
        let more = element("compose.moreTools", in: card)
        XCTAssertTrue(more.appears(timeout: 5))
        more.click()
        for title in ["Default to full screen", "Plain text mode", "Print", "Spell check",
                      "Label", "Templates"] {
            XCTAssertTrue(app.menuItems[title].appears(timeout: 3), "⋮ has \(title)")
        }
        // This build has Calendar off: Help me schedule needs it (DEC-188).
        XCTAssertFalse(app.menuItems["Help me schedule"].exists, "no Help me schedule without Calendar")
        // Default to full screen: on fills the host, off gives the card back.
        let floating = card.frame
        app.menuItems["Default to full screen"].click()
        let full = fullScreenHeight(app)
        XCTAssertTrue(UITestWait.until(5) { abs(card.frame.height - full) <= 1 },
                      "full screen is \(full) pt high: \(card.frame)")
        more.click()
        app.menuItems["Default to full screen"].click()
        XCTAssertTrue(UITestWait.until(5) { abs(card.frame.height - floating.height) <= 1 },
                      "off again: \(card.frame)")

        // Plain text mode on a formatted body: Gmail's warning, then plain.
        // The text view itself, at its first line: the rest of the body
        // area may be the rendered signature.
        let byId = app.textViews.matching(identifier: "compose.body").firstMatch
        let editor = byId.exists ? byId : card.textViews.firstMatch
        XCTAssertTrue(editor.exists)
        editor.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.05)).click()
        app.typeText("**Agenda** for _today_")
        func text() -> String {
            let byId = app.textViews.matching(identifier: "compose.body").firstMatch
            if byId.exists { return byId.value as? String ?? "" }
            return card.textViews.allElementsBoundByIndex
                .compactMap { $0.value as? String }.first { $0.contains("Agenda") } ?? ""
        }
        XCTAssertTrue(UITestWait.until(5) { text().contains("**Agenda**") }, "typed in the body: \(text())")
        more.click()
        app.menuItems["Plain text mode"].click()
        let ok = app.buttons["OK"]
        XCTAssertTrue(ok.appears(timeout: 5), "converting asks first, as Gmail")
        ok.click()
        let bold = element("composeFormat.bold", in: card)
        XCTAssertTrue(UITestWait.until(5) { !bold.exists }, "no format tools in plain text mode")
        XCTAssertTrue(UITestWait.until(5) { text().contains("Agenda for today") },
                      "the formatting is gone: \(text())")
        XCTAssertFalse(text().contains("**"), "no markers left: \(text())")

        // Off: the tools come back (and the next runs start formatted).
        more.click()
        app.menuItems["Plain text mode"].click()
        XCTAssertTrue(bold.appears(timeout: 5), "the format tools come back")
    }

    /// Send + archive: hidden by default, as Gmail; with the setting on it
    /// leads a reply's footer, never a new message's.
    func testSendAndArchiveFollowsTheSetting() {
        func reply(_ app: XCUIApplication) -> XCUIElement {
            let thread = app.descendants(matching: .any)
                .matching(identifier: "threadRow.you@example.com:t1").firstMatch
            XCTAssertTrue(thread.appears(timeout: 10))
            thread.click()
            XCTAssertTrue(app.staticTexts.matching(identifier: "threadSubject").firstMatch
                .appears(timeout: 5), "the conversation is open")
            app.typeKey("r", modifierFlags: [])
            let card = app.descendants(matching: .any).matching(
                NSPredicate(format: "identifier IN {'composeCard', 'composeInline'}")).firstMatch
            XCTAssertTrue(card.appears(timeout: 5), "a reply opens the compose view")
            return card
        }

        var app = launchDemo(extra: ["-showSendAndArchive", "NO"])
        var card = reply(app)
        XCTAssertTrue(element("compose.send", in: card).appears(timeout: 5))
        XCTAssertFalse(element("compose.sendAndArchive", in: card).exists, "hidden by default")
        app.terminate()

        app = launchDemo(extra: ["-showSendAndArchive", "YES"])
        card = reply(app)
        let both = element("compose.sendAndArchive", in: card)
        let send = element("compose.send", in: card)
        XCTAssertTrue(both.appears(timeout: 5), "shown in a reply with the setting on")
        XCTAssertLessThan(both.frame.maxX, send.frame.minX, "Send + archive comes before Send")
        // Text and glyphs are pinned by AppShortcutTooltipTests; here the tag shows.
        XCTAssertTrue(helpTagAppears(over: both, in: app, record: "Send and archive"),
                      "no help tag on hover")
    }

    /// Settings → General has Gmail's "Send and Archive" choice.
    func testSendAndArchiveSettingIsInGeneral() {
        let app = launchDemo(extra: ["-showSendAndArchive", "NO"])
        app.typeKey(",", modifierFlags: .command)
        let settings = app.windows.matching(NSPredicate(format: "title CONTAINS 'Settings'")).firstMatch
        XCTAssertTrue(settings.appears(timeout: 5))
        let pane = element("settings.pane.general", in: settings)
        XCTAssertTrue(pane.appears(timeout: 5))
        pane.click()
        let choice = element("settings.sendAndArchive", in: settings)
        XCTAssertTrue(choice.appears(timeout: 5), "General has Send and Archive")
        XCTAssertTrue(choice.radioButtons["Show “Send & Archive” button in reply"].exists)
        XCTAssertTrue(choice.radioButtons["Hide “Send & Archive” button in reply"].exists)
    }
}
