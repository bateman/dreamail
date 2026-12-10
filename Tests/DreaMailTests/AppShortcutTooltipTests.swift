import XCTest
import SwiftUI

/// Every control bound to a shortcut shows it in its tooltip, and the text
/// comes from the shortcut tables (`AppShortcut`, `KeyBindings`), never from
/// a hand-written string. The checks read the UI sources, so a new control
/// without a tooltip fails here.
@MainActor
final class AppShortcutTooltipTests: XCTestCase {
    private static var sourcesDir: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/DreaMail")
    }

    private func sourceFiles() throws -> [(name: String, text: String)] {
        let urls = FileManager.default.enumerator(at: Self.sourcesDir, includingPropertiesForKeys: nil)!
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        XCTAssertFalse(urls.isEmpty, "sources not found at \(Self.sourcesDir.path)")
        return try urls.map { ($0.lastPathComponent, try String(contentsOf: $0, encoding: .utf8)) }
    }

    private func caseName(_ s: AppShortcut) -> String {
        if case .account = s { return "account" }
        return "\(s)"
    }

    func testGlyphsUseMacOSOrderAndSymbols() {
        XCTAssertEqual(AppShortcut.settings.glyphs, "⌘,")
        XCTAssertEqual(AppShortcut.account(1).glyphs, "⌘1")
        XCTAssertEqual(AppShortcut.account(7).glyphs, "⌘7")
        XCTAssertEqual(AppShortcut.compose.glyphs, "⌘N")
        XCTAssertEqual(AppShortcut.syncAll.glyphs, "⇧⌘R")
        XCTAssertEqual(AppShortcut.commandReturn.glyphs, "⌘↩")
        XCTAssertEqual(AppShortcut.sideBySide.glyphs, "⇧⌘↩")
        XCTAssertEqual(AppShortcut.sendAndArchive.glyphs, "⌥⌘↩")
        XCTAssertEqual(AppShortcut.askAI.glyphs, "⌥⌘M")
        XCTAssertEqual(AppShortcut.readingPane.glyphs, "⌥⌘0")
        XCTAssertEqual(AppShortcut.sidebar.glyphs, "⌃⌘S")
    }

    /// No two modifier shortcuts share a chord, and Contacts is ⌥⌘P (not Print, ⌘P).
    func testNoTwoAppShortcutsShareAChord() {
        XCTAssertEqual(AppShortcut.contacts.glyphs, "⌥⌘P")
        var seen: [String: AppShortcut] = [:]
        // ⌘↩ is Send in compose and Focus outside it, by design.
        for s in AppShortcut.all where s != .focusConversation {
            let chord = s.glyphs
            XCTAssertNil(seen[chord], "\(chord) is bound twice: \(s) and \(String(describing: seen[chord]))")
            seen[chord] = s
        }
        XCTAssertNotEqual(AppShortcut.contacts.glyphs, "⌘P")
    }

    func testSingleKeyTooltipUsesTheBindingNotTheDefault() {
        let defaults = UserDefaults(suiteName: "AppShortcutTooltipTests")!
        defaults.removePersistentDomain(forName: "AppShortcutTooltipTests")
        let bindings = KeyBindings(defaults: defaults)
        XCTAssertEqual(bindings.displayKey(for: .archive), "e")
        XCTAssertEqual(bindings.rebind(.archive, to: "q"), .ok)
        XCTAssertEqual(bindings.displayKey(for: .archive), "q")
    }

    /// Every `.appShortcut(.x)` has a `.help` naming the same shortcut within
    /// the same modifier chain. The one hidden, zero-sized button is marked.
    func testEveryBoundControlHasATooltipWithItsShortcut() throws {
        let bind = try NSRegularExpression(pattern: #"\.appShortcut\(\.(\w+)"#)
        var missing: [String] = []
        var seen = 0
        // DreaMailApp.swift binds menu-bar commands: menu items have no tooltip.
        for (name, text) in try sourceFiles() where !["AppShortcuts.swift", "DreaMailApp.swift"].contains(name) {
            let lines = text.components(separatedBy: "\n")
            for (i, line) in lines.enumerated() {
                let ns = line as NSString
                guard let m = bind.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)),
                      !line.contains("hidden: no tooltip") else { continue }
                seen += 1
                let case_ = ns.substring(with: m.range(at: 1))
                let window = lines[i..<min(i + 12, lines.count)].joined(separator: "\n")
                let shown = window.contains("shortcut: .\(case_)")
                    || window.contains("AppShortcut.\(case_)")
                    || (case_ == "snippets" && window.contains("ComposeToolbarItem.snippets.help"))
                if !(window.contains(".help(") && shown) {
                    missing.append("\(name):\(i + 1) .appShortcut(.\(case_))")
                }
            }
        }
        XCTAssertGreaterThan(seen, 5, "the scan found no bound controls: pattern out of date?")
        XCTAssertEqual(missing, [], "controls bound to a shortcut without a tooltip showing it")
    }

    /// The sidebar button is ours: its tooltip names ⌃⌘S, its label follows
    /// the state, and every split view drops the system toggle.
    func testSidebarToggleButtonShowsItsShortcut() throws {
        XCTAssertEqual(AppShortcut.sidebar.glyphs, "⌃⌘S")
        let ui = try sourceFiles().first { $0.name == "ContentView.swift" }!.text
        XCTAssertTrue(ui.contains(".help(label, shortcut: .sidebar)"))
        XCTAssertTrue(ui.contains(#"sidebarHidden ? "Show Sidebar" : "Hide Sidebar""#))
        XCTAssertTrue(ui.contains(#"Image(systemName: "sidebar.left")"#))
        XCTAssertTrue(ui.contains(".frame(width: 36, height: 36)"), "44 pt wide in the toolbar, as the Calendar button")
        XCTAssertTrue(ui.contains("withAnimation { sidebarHidden.toggle() }"))
        // On the sidebar column (Apple's documented place) and on each split.
        let splits = ui.components(separatedBy: "NavigationSplitView(columnVisibility:").count - 1
        let columns = ui.components(separatedBy: "{\n                sidebarColumn\n").count - 1
        let removed = ui.components(separatedBy: ".toolbar(removing: .sidebarToggle)").count - 1
        XCTAssertEqual(splits, 3)
        XCTAssertEqual(columns, splits, "every split view must use the sidebar column")
        XCTAssertTrue(ui.contains("Sidebar()\n            .toolbar {\n                if !sidebarHidden {\n"
                                  + "                    ToolbarSpacer(.flexible)\n"
                                  + "                    ToolbarItem { sidebarToggleButton }\n"),
                      "shown, the button is the sidebar column's trailing item")
        XCTAssertTrue(ui.contains("if layoutMode == .compactDetail, sidebarHidden {\n"),
                      "hidden, a conversation in place of the list: the root toolbar shows it")
        // Hidden, the list shown: the list column's first item, declared
        // before the view glyph in the same builder.
        let column = try XCTUnwrap(ui.range(of: "private var listColumnWithSearch: some View {"))
        let rest = ui[column.upperBound...]
        let button = try XCTUnwrap(rest.range(of: "if sidebarHidden {\n"
                                              + "                    ToolbarItem(placement: .navigation) { sidebarToggleButton }"))
        let glyph = try XCTUnwrap(rest.range(of: "ListFolderGlyph()"))
        XCTAssertLessThan(button.lowerBound, glyph.lowerBound, "the button before the view glyph")
        XCTAssertTrue(ui.contains("            .toolbar(removing: .sidebarToggle)\n"
                                  + "            .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 400)"),
                      "the sidebar column drops the system toggle, the column width outermost")
        XCTAssertEqual(removed, splits + 1, "every split view must drop the system toggle")
    }

    /// Compose's split Send button shows its real shortcut; the arrow beside
    /// it says what it opens (the schedule picker).
    func testComposeSendButtonsHaveTooltips() throws {
        let ui = try sourceFiles().first { $0.name == "ComposeView.swift" }!.text
        XCTAssertTrue(ui.contains(#".help("Send", shortcut: .commandReturn)"#))
        XCTAssertTrue(ui.contains(#".help("Schedule send")"#))
    }

    /// A button drawn as an icon alone (an `Image(systemName:)` and no text)
    /// has a `.help`. The checkbox style takes its label from the caller.
    func testEveryIconOnlyButtonHasATooltip() throws {
        let allowed: Set<String> = ["Styles.swift"]
        let hasText = try NSRegularExpression(pattern: #"Text\(|\bLabel\(|Button\(""#)
        var missing: [String] = []
        var seen = 0
        for (name, text) in try sourceFiles() where !allowed.contains(name) {
            let lines = text.components(separatedBy: "\n")
            for (i, line) in lines.enumerated() {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard trimmed.hasPrefix("Button") else { continue }
                let indent = line.count - line.drop(while: { $0 == " " }).count
                var j = i + 1
                while j < lines.count {
                    let t = lines[j]
                    let s = t.trimmingCharacters(in: .whitespaces)
                    let k = t.count - t.drop(while: { $0 == " " }).count
                    if s.isEmpty || k > indent || (k == indent && (s.hasPrefix(".") || s.hasPrefix("}") || s.hasPrefix("//"))) {
                        j += 1
                    } else { break }
                }
                let block = lines[i..<j].joined(separator: "\n")
                guard block.contains("Image(systemName") else { continue }
                let range = NSRange(location: 0, length: (block as NSString).length)
                guard hasText.firstMatch(in: block, range: range) == nil else { continue }
                seen += 1
                if !block.contains(".help(") { missing.append("\(name):\(i + 1)") }
            }
        }
        XCTAssertGreaterThan(seen, 5, "the scan found no icon-only buttons: pattern out of date?")
        XCTAssertEqual(missing, [], "icon-only buttons without a tooltip")
    }

    /// Any raw SwiftUI key binding outside the allowed ones bypasses the table.
    func testNoHandWrittenKeyboardShortcutLiteralsRemain() throws {
        let raw = try NSRegularExpression(pattern: #"\.keyboardShortcut\(\s*(\"|\.return|\.escape)"#)
        var offenders: [String] = []
        for (name, text) in try sourceFiles() where name != "AppShortcuts.swift" {
            for (i, line) in text.components(separatedBy: "\n").enumerated()
            where !line.trimmingCharacters(in: .whitespaces).hasPrefix("//")
                && !line.contains("pinned by PGPReplyForwardTests")
                && raw.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) != nil {
                offenders.append("\(name):\(i + 1)")
            }
        }
        // Menu-bar commands carry their key in the menu itself.
        let allowed = Set(["DreaMailApp.swift"])
        XCTAssertEqual(offenders.filter { !allowed.contains($0.components(separatedBy: ":")[0]) }, [])
    }

    /// The one literal binding left (pinned by PGPReplyForwardTests) must not
    /// drift from the table its tooltip reads.
    func testPinnedEncryptBindingMatchesTheTable() {
        XCTAssertEqual(AppShortcut.encryptOpenPGP.key, "e")
        XCTAssertEqual(AppShortcut.encryptOpenPGP.modifiers, [.command, .option])
    }

    /// A case that no tooltip ever shows is a table entry that went stale.
    func testEveryAppShortcutIsShownSomewhere() throws {
        let all = try sourceFiles().filter { $0.name != "AppShortcuts.swift" }
            .map(\.text).joined(separator: "\n")
        for s in AppShortcut.all {
            let n = caseName(s)
            let shown = all.contains("shortcut: .\(n)") || all.contains("AppShortcut.\(n)")
            XCTAssertTrue(shown, "AppShortcut.\(n) is in no tooltip")
        }
    }

    /// Walk the single-key table: each command either has a control whose
    /// tooltip reads its key from `KeyBindings`, or is listed here as having
    /// no control. A new command lands in neither and fails.
    func testEveryKeyBindingHasAHelpAtItsCallSite() throws {
        let noControl: Set<ShortcutCommand> = [
            .toggleCheck, .open, .backToList, .archiveNext, .archivePrevious,
            .nextMessage, .previousMessage, .expandAll, .collapseAll,
        ]
        let ui = try sourceFiles().filter { !["KeyBindings.swift", "ShortcutsSettings.swift",
                                              "ShortcutsHelpView.swift", "CommandPalette.swift"].contains($0.name) }
            .map(\.text).joined(separator: "\n")
        for spec in KeyBindings.catalog where !noControl.contains(spec.command) {
            let c = "\(spec.command)"
            let pattern = #"(displayKey|key)\(for: \.\#(c)\)|command = \.\#(c)\b"#
            XCTAssertNotNil(ui.range(of: pattern, options: .regularExpression),
                            "\(c) has a key but no tooltip reads it")
        }
        for command in noControl {
            XCTAssertTrue(KeyBindings.catalog.contains { $0.command == command })
        }
    }
}
