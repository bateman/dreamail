import SwiftUI

/// Gmail-style "?" cheat sheet: every shortcut, grouped, with any custom
/// bindings reflected live. Dismiss with Esc, ?, or the Done button.
struct ShortcutsHelpView: View {
    @ObservedObject var bindings: KeyBindings
    @Environment(\.dismiss) private var dismiss

    /// Fixed (non-rebindable) shortcuts, shown for reference. The sequences
    /// come from the same tables `MailStore.handleKey` runs.
    private static let fixed: [(section: String, rows: [(key: String, title: String)])] = [
        ("Go to (press g, then…)",
         ShortcutSequences.goTo.map { (key: "g \($0.key)", title: $0.title) }
            + ShortcutSequences.goToExternal.map { (key: "g \($0.key)", title: $0.title) }),
        ("Select (press *, then…)",
         ShortcutSequences.select.map { (key: "* \($0.key)", title: $0.title) }),
        ("Formatting (in compose)",
         ComposeFormatKeys.gmailReference.filter(\.supported)
            .map { (key: $0.keys, title: $0.title) }),
        ("Panels (View menu)",
         AppShortcut.panels.map { (key: $0.shortcut.glyphs, title: $0.title) }
            + [(key: "", title: AppShortcut.panelsHint)]),
        ("Other", [
            ("↑ / ↓", "Browse conversations"),
            ("⇧↑ / ⇧↓", "Select a range of conversations (also ⇧J / ⇧K)"),
            ("⌘↑ / ⌘↓", "First / last conversation (also Home / End)"),
            ("Space / ⇧Space", "Page the conversation down / up (Space opens it when closed)"),
            ("← / →", "Hide / show sidebar"),
            (AppShortcut.sidebar.glyphs, "Hide / show sidebar (View menu)"),
            ("Return", "Open conversation"),
            ("⇧I", "Mark as read"),
            ("⇧U", "Mark as unread"),
            ("⇧N", "Refresh (sync all accounts)"),
            ("⌘↩", "Focus conversation full-app (Send while composing)"),
            (AppShortcut.sendAndArchive.glyphs, "Send and archive (reply, when shown in Settings → General)"),
            ("⇧⌘↩", "Compose side by side with the conversation"),
            ("Shift-click checkbox", "Select a range"),
            ("⌘A", "Select all (multi-select)"),
            ("⌘L", "Copy Gmail link to conversation"),
            ("/", "Search"),
            ("Esc", "Drop field focus → clear checks → exit focus → clear search → close pane"),
            ("⌘K", "Command palette (Insert link while composing)"),
            ("/ (in compose)", "Snippet picker (typed in body)"),
            ("⌘/", "Snippets panel (in compose)"),
            ("⌘⇧V", "Paste without formatting"),
            ("⌃F", "Filter menu"),
            ("⌘⇧R", "Sync all"),
            ("⌘+ / ⌘− / ⌘0", "Text size"),
            ("⌘,", "Settings"),
            ("?", "This help"),
        ]),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Keyboard shortcuts").font(.title3.weight(.semibold))
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 10)
            Divider().padding(.horizontal, 20)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(KeyBindings.Category.allCases, id: \.self) { category in
                        section(category.rawValue,
                                rows: KeyBindings.catalog.filter { $0.category == category }
                                    .map { (bindings.displayKey(for: $0.command), $0.title) })
                    }
                    ForEach(Self.fixed, id: \.section) { group in
                        section(group.section, rows: group.rows)
                    }
                }
                .padding(20)
            }
        }
        .frame(width: 440, height: 520)
    }

    private func section(_ title: String, rows: [(key: String, title: String)]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
            ForEach(rows, id: \.title) { row in
                HStack {
                    if !row.key.isEmpty {
                        Text(row.key)
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .padding(.vertical, 2).padding(.horizontal, 6)
                            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
                            .frame(minWidth: 90, alignment: .leading)
                    }
                    Text(row.title).font(.system(size: 13))
                        .foregroundStyle(row.key.isEmpty ? .secondary : .primary)
                    Spacer()
                }
            }
        }
    }
}
