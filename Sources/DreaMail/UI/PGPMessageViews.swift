import AppKit
import SwiftUI

/// The OpenPGP indicator in an open message's header, Gmail S/MIME style: a
/// small symbol and a few words; a click shows who signed, the fingerprint
/// and the state of each signature. Shown only for a message the engine
/// checked (`PGPCenter`), so nothing here appears with the switch off.
struct PGPIndicatorButton: View {
    let reading: PGPCenter.Reading
    /// The account the message belongs to: "Import key…" opens its keys.
    let accountId: String
    /// The user asks to decrypt an encrypted part of a larger message.
    let onDecryptPart: () -> Void
    /// The symbol's point size: the message header scales it with the text.
    var symbolSize: CGFloat = 12
    /// False on a collapsed row: a plain symbol, with no popover.
    var opensDetails = true
    @State private var showingDetails = false

    var body: some View {
        if let summary = PGPDisplay.summary(reading.indicator) {
            if opensDetails {
                button(summary)
            } else {
                // A collapsed row: the symbol only, nothing to open from the
                // keyboard or VoiceOver.
                Image(systemName: summary.symbol)
                    .font(.system(size: symbolSize))
                    .foregroundStyle(Self.color(reading.indicator.tone))
                    .help(summary.title)
                    .accessibilityLabel(summary.title)
                    .accessibilityIdentifier("messagePGPIndicator")
            }
        }
    }

    private func button(_ summary: (title: String, symbol: String)) -> some View {
        Button {
            showingDetails.toggle()
        } label: {
            Label(summary.title, systemImage: summary.symbol)
                .labelStyle(.iconOnly)
                .font(.system(size: symbolSize))
                .foregroundStyle(Self.color(reading.indicator.tone))
        }
        .buttonStyle(.plain)
        .help(summary.title)
        .accessibilityLabel(summary.title)
        .accessibilityIdentifier("messagePGPIndicator")
        .popover(isPresented: $showingDetails, arrowEdge: .bottom) {
            PGPDetailsView(reading: reading, title: summary.title, symbol: summary.symbol,
                           accountId: accountId,
                           onDecryptPart: {
                               showingDetails = false
                               onDecryptPart()
                           })
        }
    }

    static func color(_ tone: PGPIndicator.Tone) -> Color {
        switch tone {
        case .positive: return .green
        case .none, .neutral: return .secondary
        case .warning: return .orange
        case .error: return .red
        }
    }
}

private struct PGPDetailsView: View {
    let reading: PGPCenter.Reading
    let title: String
    let symbol: String
    let accountId: String
    let onDecryptPart: () -> Void
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: symbol)
                .font(.headline)
                .foregroundStyle(PGPIndicatorButton.color(reading.indicator.tone))
            ForEach(Array(reading.signatures.enumerated()), id: \.offset) { _, line in
                VStack(alignment: .leading, spacing: 3) {
                    Text("Signature: \(line.status.rawValue)").font(.system(size: 12, weight: .semibold))
                    ForEach(line.userIDs, id: \.self) { userID in
                        Text(PGPDisplay.safeUserID(userID)).font(.system(size: 12))
                    }
                    if !line.userIDs.isEmpty {
                        Text("User IDs are stated by the key; nobody has verified them.")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    if !line.keyIdentifier.isEmpty {
                        Text(PGPDisplay.grouped(line.keyIdentifier))
                            .font(.system(size: 11).monospaced())
                            .textSelection(.enabled)
                    }
                    if let note = PGPDisplay.note(for: line.status) {
                        Text(note).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            }
            if reading.signatures.contains(where: { $0.status == .unknownKey }) {
                // The import screen asks for the file and shows the key
                // before anything is stored; this only takes the user there.
                Button("Import key…") {
                    PGPKeySettings.open(accountId: accountId)
                    openSettings()
                }
                .accessibilityIdentifier("messagePGPImportKey")
            }
            if reading.indicator.showsSignedMark {
                Text("The signature covers the message body, not its subject or other headers.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if reading.indicator.render.decryptedContent == .onRequest {
                Text("Decrypted text is shown apart from the rest of the message, which anyone could have written.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Button("Decrypt the encrypted part", action: onDecryptPart)
                    .accessibilityIdentifier("messagePGPDecryptPart")
            }
        }
        .frame(width: 340, alignment: .leading)
        .padding(14)
    }
}

/// A message that may be OpenPGP but could not be checked just now (no raw
/// message, unreadable keys): neutral, and remote content stays blocked.
struct PGPUncheckableIndicator: View {
    var symbolSize: CGFloat = 12

    var body: some View {
        let text = PGPBodyNotice.cannotCheckNow.text
        Image(systemName: "questionmark.circle")
            .font(.system(size: symbolSize))
            .foregroundStyle(.secondary)
            .help(text)
            .accessibilityLabel(text)
            .accessibilityIdentifier("messagePGPUncheckable")
    }
}

/// What replaces the body of an OpenPGP message: the decrypted or signed
/// content (its HTML part through the same renderer as any mail, else its
/// text), or a notice. A locked key asks for its passphrase here; it is
/// kept in memory for this session only.
struct PGPBodyReplacement: View {
    @Environment(MailStore.self) private var store
    let display: PGPBodyDisplay
    let accountId: String
    let fontScale: Double
    /// The web view's identity for an HTML body (`HTMLBodyView.contentID`).
    var contentID: String = ""
    /// The card's decision: always false for anything encrypted
    /// (`PGPRenderPolicy.blocksRemoteContent`, EFAIL).
    var allowRemoteImages = false
    /// The card's "Show plain text".
    var showPlainText = false
    @State private var passphrase = ""
    @State private var htmlHeight: CGFloat = 40

    var body: some View {
        switch display {
        case .original:
            EmptyView()
        case .html(let html, let text):
            if showPlainText {
                plainText(text)
            } else {
                // Same renderer, CSP, script and link rules as any HTML mail;
                // only the engine's output reaches it.
                HTMLBodyView(contentID: contentID, html: html,
                             allowRemoteImages: allowRemoteImages, fontScale: fontScale,
                             height: $htmlHeight)
                    .frame(height: htmlHeight)
                    .frame(maxWidth: .infinity, alignment: .top)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("messageBody")
            }
        case .text(let text):
            plainText(text)
        case .notice(let notice):
            VStack(alignment: .leading, spacing: 8) {
                Label(notice.text, systemImage: "lock")
                    .font(.system(size: 13 * fontScale))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("messagePGPNotice")
                if let detail = notice.detail {
                    Text(detail)
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                if notice == .passphraseRequired {
                    HStack {
                        SecureField("Passphrase", text: $passphrase)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 260)
                            .onSubmit(unlock)
                            .accessibilityIdentifier("messagePGPPassphrase")
                        Button("Decrypt", action: unlock)
                            .disabled(passphrase.isEmpty)
                    }
                    if store.openPGP.wrongPassphrase.contains(accountId) {
                        Text("That passphrase didn’t unlock your key.")
                            .font(.system(size: 11)).foregroundStyle(.red)
                    }
                    Text("Kept in memory only, until DreaMail quits, the screen locks or the Mac sleeps; never saved.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.5)))
        }
    }

    /// Plain on purpose: decrypted or signed text is not scanned for links,
    /// so nothing in it becomes something to click (or a request that could
    /// carry it out). Links are clickable only in the HTML part, as the
    /// sender marked them up, under the app's link handling.
    private func plainText(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 14.5 * fontScale))
            .lineSpacing(4)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("messageBody")
    }

    private func unlock() {
        guard !passphrase.isEmpty else { return }
        store.openPGP.unlock(accountId: accountId, passphrase: passphrase)
        passphrase = ""
    }
}

/// An encrypted part of a larger message, decrypted on request: shown apart,
/// as plain text, under a heading that says so.
struct PGPEncryptedPartView: View {
    let text: String
    let fontScale: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Decrypted part", systemImage: "lock.open")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(text)
                .font(.system(size: 14.5 * fontScale))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary))
        .accessibilityIdentifier("messagePGPDecryptedPart")
    }
}

/// The attachments inside a decrypted message: name, size and a Save button,
/// nothing else. No preview, Quick Look, thumbnail or "Open": the bytes are
/// decrypted again and written only when the user picks a file in the save
/// panel (`PGPCenter.saveAttachment`). The icon is generic, never drawn
/// from the content.
struct PGPDecryptedAttachmentsView: View {
    @Environment(MailStore.self) private var store
    let listing: PGPAttachmentListing
    let message: Message
    let fontScale: Double
    @State private var saving: Set<Int> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Attachments in the encrypted message", systemImage: "lock")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
            // Wraps onto new rows, so no chip runs off the pane.
            AttachmentTileGrid {
                ForEach(listing.shown) { attachment in
                    chip(attachment)
                }
            }
            if listing.notShown > 0 {
                Text("\(listing.notShown) more not shown")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("messagePGPAttachments")
    }

    private func chip(_ attachment: PGPDecryptedAttachment) -> some View {
        let size = ByteCountFormatter.string(fromByteCount: Int64(attachment.size), countStyle: .file)
        return Button {
            save(attachment)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "doc")
                    .font(.system(size: 18 * fontScale))
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(attachment.filename)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                        // Cut at the end, as Gmail does.
                        .truncationMode(.tail)
                    Text(size).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: saving.contains(attachment.index) ? "hourglass" : "arrow.down.circle")
                    .font(.system(size: 16))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .disabled(saving.contains(attachment.index))
        .help("Save As… (you choose where)")
        .accessibilityLabel("Save \(attachment.filename), \(size)")
        .accessibilityIdentifier("messagePGPAttachment")
    }

    /// The save panel first; only a file chosen there is written. Not shown
    /// in the Finder afterwards, unlike other saved attachments: the Finder
    /// would draw a thumbnail of the decrypted file.
    @MainActor
    private func save(_ attachment: PGPDecryptedAttachment) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = attachment.filename
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        let center = store.openPGP
        let client = store.client(for: message.accountId)
        let message = message
        saving.insert(attachment.index)
        Task { @MainActor in
            defer { saving.remove(attachment.index) }
            do {
                try await center.saveAttachment(attachment, of: message, to: destination,
                                                fetchRaw: { try await client.getRawMessage(id: $0) })
            } catch {
                store.lastError = (error as? LocalizedError)?.errorDescription
                    ?? PGPAttachmentError.unavailable.errorDescription
            }
        }
    }
}
