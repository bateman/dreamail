import XCTest

/// Pins every default shortcut to Gmail's published list
/// (support.google.com/mail/answer/6594, keyboard shortcuts on). Changing a
/// default means editing this table on purpose.
@MainActor
final class GmailShortcutReferenceTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "GmailShortcutReferenceTests"

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
    }

    /// Gmail key → the rebindable command DreaMail ships on it. nil: the
    /// command has no Gmail key and ships unbound.
    private static let registryDefaults: [ShortcutCommand: String?] = [
        .next: "j",            // Older conversation
        .prev: "k",            // Newer conversation
        .open: "o",            // Open conversation (Enter is fixed)
        .backToList: "u",      // Back to threadlist
        .toggleCheck: "x",     // Select conversation
        .archive: "e",         // Archive
        .archiveNext: "]",     // Archive conversation and go next
        .archivePrevious: "[", // Archive conversation and go previous
        .trash: "#",           // Delete
        .toggleStar: "s",      // Toggle star
        .snooze: "b",          // Snooze
        .markSpam: "!",        // Report as spam
        .reply: "r",           // Reply
        .replyAll: "a",        // Reply all
        .forward: "f",         // Forward
        .label: "l",           // Open "label as" menu
        .undo: "z",            // Undo last action
        .compose: "c",         // Compose
        .mute: "m",            // Mute conversation
        .markImportant: "+",   // Mark as important (`=` is an alias)
        .markNotImportant: "-", // Mark as not important
        .moveTo: "v",          // Open "move to" menu
        .nextMessage: "n",     // Next message in an open conversation
        .previousMessage: "p", // Previous message in an open conversation
        .expandAll: ";",       // Expand entire conversation
        .collapseAll: ":",     // Collapse entire conversation
        .toggleRead: nil,      // Gmail: Shift+I / Shift+U instead
        .moveToInbox: nil,     // Gmail has no key: "Move to" (v) → Inbox
    ]

    func testEveryRegistryDefaultMatchesGmail() {
        XCTAssertEqual(Set(Self.registryDefaults.keys), Set(ShortcutCommand.allCases),
                       "every command needs a row in the reference table")
        for spec in KeyBindings.catalog {
            XCTAssertEqual(spec.defaultKey, Self.registryDefaults[spec.command] ?? nil,
                           "default for \(spec.command)")
        }
        let kb = KeyBindings(defaults: defaults)
        for (command, key) in Self.registryDefaults {
            XCTAssertEqual(kb.key(for: command), key, "effective key for \(command)")
            if let key {
                XCTAssertEqual(kb.command(for: key), command, "\(key) fires \(command)")
            }
        }
    }

    /// The old default: `u` was mark read / unread. In Gmail it is "back to
    /// threadlist", and read / unread are Shift+I / Shift+U.
    func testUIsBackToListAndReadToggleHasNoKey() {
        let kb = KeyBindings(defaults: defaults)
        XCTAssertEqual(kb.command(for: "u"), .backToList)
        XCTAssertNil(kb.key(for: .toggleRead))
        XCTAssertEqual(kb.displayKey(for: .toggleRead), KeyBindings.unboundLabel)
        // The toggle is still a command: the user can bind it.
        XCTAssertEqual(kb.rebind(.toggleRead, to: "q"), .ok)
        XCTAssertEqual(kb.command(for: "q"), .toggleRead)
    }

    func testBuiltInAliases() {
        XCTAssertEqual(KeyBindings.aliases, ["h": .snooze, "=": .markImportant])
        let kb = KeyBindings(defaults: defaults)
        // `[` / `]` are commands of their own (open conversation only), no
        // longer an alias of Archive.
        XCTAssertEqual(kb.command(for: "]"), .archiveNext)
        XCTAssertEqual(kb.command(for: "["), .archivePrevious)
    }

    func testGoToSequencesMatchGmail() {
        let table = ShortcutSequences.goTo.map { "\($0.key)=\($0.view.title)" }
        XCTAssertEqual(table, ["i=Inbox", "s=Starred", "b=Snoozed", "t=Sent",
                               "d=Drafts", "a=All Mail", "l=Labels", "p=Promotions"])
        XCTAssertEqual(ShortcutSequences.goToTarget("l"), .labels)
        XCTAssertEqual(ShortcutSequences.goToTarget("b"), .snoozed)
        XCTAssertNil(ShortcutSequences.goToTarget("k"), "g k (Tasks) has no mailbox")
        XCTAssertNil(ShortcutSequences.goToTarget("c"), "g c (Contacts) has no view")
    }

    /// `g c` / `g k` open Google's web apps; no key is both a mailbox and one.
    func testGoToContactsAndTasksOpenTheWebApps() {
        XCTAssertEqual(ShortcutSequences.goToExternal.map(\.key), ["c", "k"])
        XCTAssertEqual(ShortcutSequences.externalTarget("c"), .contacts)
        XCTAssertEqual(ShortcutSequences.externalTarget("k"), .tasks)
        XCTAssertNil(ShortcutSequences.externalTarget("i"))
        for entry in ShortcutSequences.goToExternal {
            XCTAssertNil(ShortcutSequences.goToTarget(entry.key))
        }
        XCTAssertEqual(ShortcutSequences.External.contacts.url(accountEmail: nil).absoluteString,
                       "https://contacts.google.com")
        XCTAssertEqual(ShortcutSequences.External.tasks.url(accountEmail: nil).absoluteString,
                       "https://tasks.google.com/tasks/")
        XCTAssertEqual(ShortcutSequences.External.contacts.url(accountEmail: "").absoluteString,
                       "https://contacts.google.com")
        // `+` is a valid address character and must not read as a space.
        XCTAssertEqual(ShortcutSequences.External.contacts
            .url(accountEmail: "ron+work@example.com").absoluteString,
                       "https://contacts.google.com?authuser=ron%2Bwork@example.com")
        let account = ShortcutSequences.External.contacts.url(accountEmail: "ron@example.com")
        XCTAssertEqual(account.host, "contacts.google.com")
        XCTAssertEqual(URLComponents(url: account, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "authuser" }?.value, "ron@example.com")
    }

    func testSelectSequencesMatchGmail() {
        XCTAssertEqual(ShortcutSequences.select.map(\.key), ["a", "n", "r", "u", "s", "t"])
        XCTAssertEqual(ShortcutSequences.selection("a"), .selectAll)
        XCTAssertEqual(ShortcutSequences.selection("n"), .deselectAll)
        XCTAssertEqual(ShortcutSequences.selection("r"), .read)
        XCTAssertEqual(ShortcutSequences.selection("u"), .unread)
        XCTAssertEqual(ShortcutSequences.selection("s"), .starred)
        XCTAssertEqual(ShortcutSequences.selection("t"), .unstarred)
    }

    func testSelectionsCheckByState() {
        let state: [String: (isUnread: Bool, isStarred: Bool)] = [
            "a": (true, true), "b": (false, true), "c": (true, false), "d": (false, false),
        ]
        let order = ["a", "b", "c", "d", "gone"]
        func ids(_ selection: ShortcutSequences.Selection) -> [String] {
            ShortcutSequences.checkedIds(order: order, selection: selection,
                                         state: { state[$0] })
        }
        XCTAssertEqual(ids(.selectAll), ["a", "b", "c", "d"])
        XCTAssertEqual(ids(.deselectAll), [])
        XCTAssertEqual(ids(.read), ["b", "d"])
        XCTAssertEqual(ids(.unread), ["a", "c"])
        XCTAssertEqual(ids(.starred), ["a", "b"])
        XCTAssertEqual(ids(.unstarred), ["c", "d"])
    }

    func testSequencePrefixesAreReservedInTheRegistry() {
        let prefixes = ShortcutSequences.Prefix.allCases.map(\.rawValue)
        XCTAssertEqual(Set(prefixes), ["g", "*"])
        for prefix in prefixes {
            XCTAssertTrue(KeyBindings.reservedKeys.contains(prefix))
            let kb = KeyBindings(defaults: defaults)
            guard case .rejected = kb.rebind(.archive, to: prefix) else {
                return XCTFail("\(prefix) must be rejected")
            }
            XCTAssertNil(kb.command(for: prefix))
        }
    }

    // MARK: - Shift-modified keys

    /// Shift+I / Shift+U reach the key monitor as "I" / "U". They are the
    /// fixed mark-read / mark-unread chords, consulted before the registry,
    /// so the registry's `u` (back to list) never sees Shift+U.
    func testShiftReadChordsAreCaughtBeforeTheRegistry() {
        XCTAssertEqual(GmailMarkReadKeys.chord(key: "I", shiftOnly: true), .shiftI)
        XCTAssertEqual(GmailMarkReadKeys.chord(key: "U", shiftOnly: true), .shiftU)
        XCTAssertNil(GmailMarkReadKeys.chord(key: "u", shiftOnly: false),
                     "plain u is left to the registry")
        XCTAssertTrue(GmailMarkReadKeys.desiredRead(chord: .shiftI))
        XCTAssertFalse(GmailMarkReadKeys.desiredRead(chord: .shiftU))
    }

    /// Other Shift+letter keys are lowercased by the registry, so a held
    /// Shift or Caps Lock does not orphan them (Shift+O still opens).
    func testOtherShiftLettersFallBackToTheirPlainKey() {
        let kb = KeyBindings(defaults: defaults)
        XCTAssertEqual(kb.command(for: "O"), .open)
        XCTAssertEqual(kb.command(for: "E"), .archive)
        // Symbols keep their Shift form: `#` and `!` are distinct keys.
        XCTAssertEqual(kb.command(for: "#"), .trash)
        XCTAssertNil(kb.command(for: "3"))
    }

    // MARK: - Gmail keys added with the conversation actions

    func testEqualsIsAnAliasOfMarkImportantUntilRebound() {
        let kb = KeyBindings(defaults: defaults)
        XCTAssertEqual(kb.command(for: "+"), .markImportant)
        XCTAssertEqual(kb.command(for: "="), .markImportant)
        XCTAssertEqual(kb.command(for: "-"), .markNotImportant)
        XCTAssertEqual(kb.rebind(.archive, to: "="), .ok, "a rebind to the alias key wins")
        XCTAssertEqual(kb.command(for: "="), .archive)
    }

    /// Every default (and alias) is typed on an Italian keyboard without
    /// Option: a plain key, or Shift + a key.
    func testEveryDefaultIsReachableOnAnItalianKeyboardWithoutOption() {
        // macOS "Italian" layout, Option not held.
        let plain = Set("abcdefghijklmnopqrstuvwxyz1234567890'ì\\èò+àù,.-<")
        let shifted = Set("!\"£$%&/()=?^é*ç°§;:_>|")
        let typeable = plain.union(shifted)
        var keys = KeyBindings.catalog.compactMap(\.defaultKey)
        keys += KeyBindings.aliases.keys
        // `[`, `]` and `#` need Option on Italian keyboards: known, from
        // the PR #17 defaults. Nothing new may add to the list.
        let known: Set<String> = ["[", "]", "#"]
        for key in keys where !known.contains(key) {
            XCTAssertTrue(key.allSatisfy { typeable.contains($0) },
                          "\(key) needs Option on an Italian keyboard")
        }
    }
}
