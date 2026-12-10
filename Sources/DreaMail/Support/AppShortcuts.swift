import SwiftUI

/// Single source of truth for the app's modifier shortcuts (the single keys
/// live in `KeyBindings`). A control binds its key with `.appShortcut(_:)` and
/// shows it with `.help(_:shortcut:)`, so a tooltip never carries a
/// hand-written glyph string. `AppShortcutTooltipTests` fails when a control
/// binds one without a tooltip, or a case is never shown.
enum AppShortcut: Equatable {
    case settings
    /// ⌘1…⌘9: the unified inbox is 1, the accounts follow.
    case account(Int)
    case compose
    case syncAll
    /// ⌘↩: Send in compose, Save in the snippet / signature editors.
    case commandReturn
    case focusConversation
    /// ⌥⌘↩: Send + archive in a reply (the button's shortcut; Gmail has none).
    case sendAndArchive
    case sideBySide
    case copyLink
    case snippets
    case readingPane
    case askAI
    case calendar
    case chat
    case contacts
    /// ⌃⌘S: View ▸ Hide / Show Sidebar, as in Mail and Finder.
    case sidebar
    case signOpenPGP
    case encryptOpenPGP
    /// ⌥H: Polish the draft (Help me write), as Gmail.
    case polish

    /// One of each, for tests that walk the table.
    static let all: [AppShortcut] = [
        .settings, .account(1), .compose, .syncAll, .commandReturn,
        .focusConversation, .sendAndArchive, .sideBySide, .copyLink, .snippets, .readingPane,
        .askAI, .calendar, .chat, .contacts, .sidebar, .signOpenPGP, .encryptOpenPGP, .polish,
    ]

    var key: KeyEquivalent {
        switch self {
        case .settings: return ","
        case .account(let n): return KeyEquivalent(Character(String(n % 10)))
        case .compose: return "n"
        case .syncAll: return "r"
        case .commandReturn, .focusConversation, .sendAndArchive, .sideBySide: return .return
        case .copyLink: return "l"
        case .snippets: return "/"
        case .readingPane: return "0"
        case .askAI: return "m"
        case .calendar: return "k"
        case .chat: return "j"
        case .contacts: return "p"
        case .sidebar: return "s"
        case .signOpenPGP: return "s"
        case .encryptOpenPGP: return "e"
        case .polish: return "h"
        }
    }

    var modifiers: EventModifiers {
        switch self {
        case .sideBySide: return [.command, .shift]
        case .syncAll: return [.command, .shift]
        case .sidebar: return [.control, .command]
        case .polish: return .option
        case .sendAndArchive, .readingPane, .askAI, .calendar, .chat, .contacts, .signOpenPGP, .encryptOpenPGP:
            return [.command, .option]
        default: return .command
        }
    }

    /// macOS order and glyphs: ⌃⌥⇧⌘ then the key, as in menus.
    var glyphs: String {
        var out = ""
        if modifiers.contains(.control) { out += "⌃" }
        if modifiers.contains(.option) { out += "⌥" }
        if modifiers.contains(.shift) { out += "⇧" }
        if modifiers.contains(.command) { out += "⌘" }
        return out + (key == .return ? "↩" : String(key.character).uppercased())
    }
}

extension AppShortcut {
    /// The side panels, as titled in the View menu (fixed titles: macOS
    /// remaps a shortcut by the menu item's title) and listed in Settings
    /// and the "?" help. Only those this build has.
    static var panels: [(title: String, shortcut: AppShortcut)] {
        var rows: [(title: String, shortcut: AppShortcut)] = []
        if CalendarFeatures.isEnabled { rows.append(("Calendar", .calendar)) }
        if ChatFeatures.isEnabled { rows.append(("Chat", .chat)) }
        if AIFeatures.isEnabled { rows.append(("Ask AI", .askAI)) }
        rows.append(("Contacts", .contacts))
        return rows
    }

    static let panelsHint = "Change these in System Settings → Keyboard → Keyboard Shortcuts → App Shortcuts (Application: DreaMail, menu item name)."
}

extension View {
    /// Binds the shortcut's key. Pair it with `.help(_:shortcut:)`.
    func appShortcut(_ shortcut: AppShortcut) -> some View {
        keyboardShortcut(shortcut.key, modifiers: shortcut.modifiers)
    }

    /// Tooltip "Text (⌘N)": the glyphs come from `AppShortcut`.
    func help(_ text: String, shortcut: AppShortcut) -> some View {
        help("\(text) (\(shortcut.glyphs))")
    }
}
