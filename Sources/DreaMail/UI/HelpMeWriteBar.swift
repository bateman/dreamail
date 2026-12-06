import SwiftUI

/// Gmail's "Help me write" prompt bar at the bottom of compose: a field and
/// Create; once a version exists, Refine and the Undo / Redo arrows that step
/// between versions. ComposeView owns the state and the requests.
struct HelpMeWriteBar: View {
    @Binding var prompt: String
    var focused: FocusState<Bool>.Binding
    /// Undo / Redo shown: a version exists.
    let hasVersion: Bool
    /// Refine offered: a version exists and the body has text.
    let canRefine: Bool
    let canUndo: Bool
    let canRedo: Bool
    let working: Bool
    let create: () -> Void
    let refine: (LLMPrompts.InlineEdit?) -> Void
    let undo: () -> Void
    let redo: () -> Void
    let stop: () -> Void
    let close: () -> Void

    private var hasPrompt: Bool {
        !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func submit() {
        guard !working else { return }
        if !canRefine { create() } else if hasPrompt { refine(nil) }
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles").foregroundStyle(.accentForeground)
                .accessibilityHidden(true)
            TextField(canRefine ? "Refine: say what to change" : "Help me write", text: $prompt)
                .textFieldStyle(.plain)
                .focused(focused)
                .onSubmit(submit)
                .disabled(working)
                .accessibilityIdentifier("compose.helpMeWrite.prompt")
            if working {
                ProgressView().controlSize(.mini)
                Button("Stop", action: stop)
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("compose.helpMeWrite.stop")
            } else if canRefine {
                if hasPrompt {
                    Button("Refine") { refine(nil) }
                        .buttonStyle(.plain)
                        .foregroundStyle(.accentText)
                        .accessibilityIdentifier("compose.helpMeWrite.apply")
                }
                Menu("Refine") {
                    ForEach(LLMPrompts.InlineEdit.allCases, id: \.self) { edit in
                        Button(edit.title) { refine(edit) }
                    }
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .fixedSize()
                .help("Refine the draft")
                .accessibilityIdentifier("compose.helpMeWrite.refine")
            } else {
                Button("Create", action: create)
                    .buttonStyle(.plain)
                    .foregroundStyle(.accentText)
                    .accessibilityIdentifier("compose.helpMeWrite.create")
            }
            if hasVersion {
                Button(action: undo) { Image(systemName: "arrow.left") }
                    .buttonStyle(.plain)
                    .pmHitTarget()
                    .disabled(working || !canUndo)
                    .help("Undo: previous version")
                    .accessibilityLabel("Undo")
                    .accessibilityIdentifier("compose.helpMeWrite.undo")
                Button(action: redo) { Image(systemName: "arrow.right") }
                    .buttonStyle(.plain)
                    .pmHitTarget()
                    .disabled(working || !canRedo)
                    .help("Redo: next version")
                    .accessibilityLabel("Redo")
                    .accessibilityIdentifier("compose.helpMeWrite.redo")
            }
            Button(action: close) { Image(systemName: "xmark") }
                .buttonStyle(.plain)
                .pmHitTarget()
                .help("Close Help me write")
                .accessibilityLabel("Close Help me write")
        }
        .font(.system(size: 12))
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(.accentFill.opacity(0.06), in: RoundedRectangle(cornerRadius: PMRadius.md))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("compose.helpMeWrite")
    }
}

/// Gmail's Polish chip: offered in drafts of 12 words or more, with ⌥H.
struct PolishChip: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Polish", systemImage: "wand.and.sparkles")
                .font(.system(size: 11.5, weight: .medium))
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
                .background(.accentFill.opacity(0.08), in: Capsule())
        }
        .buttonStyle(.plain)
        .appShortcut(.polish)
        .help("Polish the draft with AI", shortcut: .polish)
        .accessibilityIdentifier("compose.polish")
    }
}
