import SwiftUI

/// Settings pane: rebind the Gmail-style single-key shortcuts. Click a
/// key capsule, press the new key; conflicts are refused with a warning.
struct ShortcutsSettings: View {
    @Environment(\.mailAccent) private var accent
    @ObservedObject var bindings: KeyBindings
    @State private var listening: ShortcutCommand?
    @State private var warning: String?
    @State private var monitor: Any?

    var body: some View {
        PaneScaffold(title: "Keyboard shortcuts",
                     subtitle: "Click a key to change it, then press the new key. Press ? in the app to see every shortcut.") {
            Form {
                ForEach(KeyBindings.Category.allCases, id: \.self) { category in
                    Section(category.rawValue) {
                        ForEach(KeyBindings.catalog.filter { $0.category == category }) { spec in
                            row(spec)
                        }
                    }
                }
                Section {
                    ForEach(AppShortcut.panels, id: \.title) { panel in
                        LabeledContent(panel.title) {
                            Text(panel.shortcut.glyphs)
                                .font(.system(size: 12, weight: .medium, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("Panels")
                } footer: {
                    Text(AppShortcut.panelsHint).font(.caption).foregroundStyle(.secondary)
                }
                Section {
                    HStack {
                        Button("Reset to defaults") {
                            bindings.resetToDefaults()
                            warning = nil
                        }
                        Spacer()
                        if let warning {
                            Label(warning, systemImage: "exclamationmark.triangle")
                                .font(.system(size: 12))
                                .foregroundStyle(.orange)
                        }
                    }
                } footer: {
                    Text("Single character keys only — g, *, ? and / are reserved, Return, arrow and function keys can't be used, and ⌘ shortcuts can't be changed yet.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
        }
        .onDisappear { stopListening() }
    }

    private func row(_ spec: ShortcutSpec) -> some View {
        LabeledContent(spec.title) {
            Button {
                if listening == spec.command { stopListening() } else { startListening(spec.command) }
            } label: {
                Text(listening == spec.command ? "Press a key…" : bindings.displayKey(for: spec.command))
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .frame(minWidth: 44)
                    .padding(.vertical, 3).padding(.horizontal, 8)
                    .background(listening == spec.command
                                    ? accent.fillOrSystem.opacity(0.18)
                                    : Color.primary.opacity(0.06),
                                in: RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.plain)
            .help(unboundHelp(spec))
        }
    }

    /// Why a command shows "—": it ships without a key, or the user gave its
    /// default key to another command (that override wins).
    private func unboundHelp(_ spec: ShortcutSpec) -> String {
        guard bindings.key(for: spec.command) == nil else { return "" }
        if let holder = bindings.defaultKeyHolder(for: spec.command),
           let key = spec.defaultKey {
            return "Not set: its default “\(key)” is assigned to \(KeyBindings.title(for: holder)). Click to choose a key."
        }
        return "Not set. Click to choose a key."
    }

    private func startListening(_ command: ShortcutCommand) {
        stopListening()
        warning = nil
        listening = command
        bindings.capturing = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            defer { stopListening() }
            if event.keyCode == 53 { return nil }  // esc cancels
            let mods = event.modifierFlags.intersection([.command, .option, .control])
            guard mods.isEmpty,
                  let chars = event.charactersIgnoringModifiers, !chars.isEmpty
            else {
                warning = "Only single keys without ⌘/⌥/⌃ can be used."
                return nil
            }
            switch bindings.rebind(command, to: chars) {
            case .ok:
                warning = nil
            case .conflict(let other):
                warning = "“\(chars)” is already used by \(KeyBindings.title(for: other))."
            case .rejected(let message):
                warning = message
            }
            return nil
        }
    }

    private func stopListening() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        listening = nil
        bindings.capturing = false
    }
}
