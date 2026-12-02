import SwiftUI

/// Drafts of encrypted messages at the top of Drafts (DEC-097): saved on
/// this Mac only, so they are not Gmail threads. A row reopens in compose
/// with Encrypt on, or is discarded. Empty with the switch off
/// (`MailStore.visibleEncryptedDrafts`: the account picked in the sidebar).
struct EncryptedDraftsSection: View {
    @Environment(MailStore.self) var store
    /// Up to this many rows show whole; more scroll inside the section,
    /// so the conversations below keep the room.
    private let rowsShownWhole = 4
    @AppStorage("fontScale") private var fontScale = 1.0
    private var scrollHeight: CGFloat { 4.5 * 34 * fontScale }

    private var rows: some View {
        LazyVStack(spacing: 2) {
            ForEach(store.visibleEncryptedDrafts) { draft in
                EncryptedDraftRow(draft: draft)
            }
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 6)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Text(EncryptedDraft.sectionTitle)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary.opacity(0.7))
                Text("· \(store.visibleEncryptedDrafts.count)")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.tertiary)
                Spacer()
            }
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 4)
            .help(EncryptedDraft.savedExplanation)
            if store.visibleEncryptedDrafts.count <= rowsShownWhole {
                rows
            } else {
                ScrollView { rows }
                    .frame(height: scrollHeight)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("drafts.encryptedOnThisMac")
    }
}

private struct EncryptedDraftRow: View {
    @Environment(MailStore.self) var store
    let draft: EncryptedDraft
    @State private var hovering = false

    private var recipients: String {
        MessageParser.splitAddresses(draft.toHeader)
            .map { MessageParser.displayName(fromHeader: $0) }
            .joined(separator: ", ")
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.fill")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 16)
                .accessibilityLabel("Encrypted")

            Text(recipients.isEmpty ? "(no recipients)" : recipients)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .frame(width: 170, alignment: .leading)

            Text.concat(
                Text(draft.subject.isEmpty ? "(no subject)" : draft.subject)
                    .fontWeight(.medium),
                Text("  \(draft.body.replacingOccurrences(of: "\n", with: " "))")
                    .foregroundColor(.secondary))
                .font(.system(size: 13))
                .lineLimit(1)

            Spacer(minLength: 12)

            if hovering {
                HStack(spacing: 10) {
                    rowButton("pencil", help: "Edit (back to compose)") {
                        store.editEncryptedDraft(draft)
                    }
                    rowButton("trash", help: "Discard") {
                        store.deleteEncryptedDraft(draft)
                    }
                }
            } else {
                Text(draft.updatedAt, format: .relative(presentation: .named))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(hovering ? Color.primary.opacity(0.07) : .clear,
                    in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onTapGesture { store.editEncryptedDraft(draft) }
        .onHover { hovering = $0 }
        .pmPointingHandCursor()
        .contextMenu {
            Button("Edit in Compose") { store.editEncryptedDraft(draft) }
            Divider()
            Button("Discard", role: .destructive) { store.deleteEncryptedDraft(draft) }
        }
    }

    private func rowButton(_ icon: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
