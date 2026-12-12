import SwiftUI

/// Gmail's attachment strip under a message: a header line ("N
/// attachments", "Add to Drive" and download-all on its right), then
/// fixed-width tiles that wrap onto new rows. "Add to Drive" (DEC-209)
/// saves every file; each tile's hover adds one. Once saved, the header
/// reads "Added to Drive", the tile's Drive button becomes a folder that
/// opens the Move sheet, and a popover offers "Organize".
struct MessageAttachmentStrip: View {
    @Environment(MailStore.self) private var store
    let message: Message
    let attachments: [AttachmentRow]
    let iconName: (String) -> String

    /// The files waiting for the Drive permission; the alert asks for it.
    @State private var drivePrompt: [AttachmentRow]?
    /// The "Added to My Drive" popover: "header" or a tile's `driveKey`.
    @State private var popover: String?
    @State private var moving: DriveMoveTarget?

    private func key(_ attachment: AttachmentRow) -> String {
        MailStore.driveKey(attachment, message: message)
    }

    private var allSaved: Bool {
        attachments.allSatisfy { store.driveSaved[key($0)] != nil }
    }

    private var anySaving: Bool {
        attachments.contains { store.driveSaving.contains(key($0)) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(MessageAttachmentChipLayout.headerTitle(count: attachments.count))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("attachmentsHeader")
                Spacer(minLength: 0)
                addAllButton
                if attachments.count > 1 {
                    Button {
                        store.saveAllAttachments(attachments, message: message)
                    } label: {
                        Image(systemName: "arrow.down.to.line")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .frame(width: 28, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Download all")
                    .accessibilityLabel(
                        MessageAttachmentChipLayout.downloadAllLabel(count: attachments.count))
                    .accessibilityIdentifier("attachmentsDownloadAll")
                }
            }
            AttachmentTileGrid {
                ForEach(attachments, id: \.displayIdentity) { att in
                    let driveKey = key(att)
                    MessageAttachmentChip(
                        filename: att.filename,
                        sizeBytes: att.size,
                        iconName: iconName(att.mimeType),
                        drive: store.driveSaving.contains(driveKey) ? .saving
                            : store.driveSaved[driveKey] != nil ? .saved : .none,
                        drivePopover: popoverBinding(driveKey),
                        onQuickLook: { store.quickLookAttachment(att, message: message) },
                        onSave: { store.saveAttachment(att, message: message) },
                        onOpen: { store.openAttachment(att, message: message) },
                        onDrive: {
                            if let file = store.driveSaved[driveKey] {
                                moving = DriveMoveTarget(files: [file], accountId: message.accountId)
                            } else {
                                save([att], popoverOn: driveKey)
                            }
                        },
                        onOrganize: { organize([att]) })
                }
            }
        }
        .alert("Allow Google Drive access?",
               isPresented: Binding(get: { drivePrompt != nil }, set: { if !$0 { drivePrompt = nil } }),
               presenting: drivePrompt) { pending in
            Button("Continue in Browser") { grantThenSave(pending) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text(DriveAuthorization.explanation(accountId: message.accountId))
        }
        .sheet(item: $moving) { target in
            DriveMoveSheet(target: target)
        }
    }

    @ViewBuilder private var addAllButton: some View {
        if allSaved {
            Label("Added to Drive", systemImage: "checkmark")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("attachmentsAddedToDrive")
                .popover(isPresented: popoverBinding("header"), arrowEdge: .bottom) {
                    DriveAddedPopover(onOrganize: { organize(attachments) },
                                      onClose: { popover = nil })
                }
        } else {
            Button {
                save(attachments, popoverOn: "header")
            } label: {
                Label("Add to Drive", systemImage: "externaldrive.badge.plus")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(anySaving)
            .help(attachments.count == 1 ? "Add to Drive" : "Add all to Drive")
            .accessibilityIdentifier("attachmentsAddToDrive")
        }
    }

    private func popoverBinding(_ id: String) -> Binding<Bool> {
        Binding(get: { popover == id }, set: { if !$0, popover == id { popover = nil } })
    }

    private func save(_ files: [AttachmentRow], popoverOn anchor: String) {
        guard store.hasDrivePermission(accountId: message.accountId) else {
            drivePrompt = files
            return
        }
        Task { @MainActor in
            do {
                let saved = try await store.addToDrive(files, message: message)
                if !saved.isEmpty { popover = anchor }
            } catch DriveError.notGranted {
                drivePrompt = files
            } catch {
                store.lastError = MailStore.driveMessage(for: error)
            }
        }
    }

    /// The browser consent, then the save it was asked for.
    private func grantThenSave(_ files: [AttachmentRow]) {
        Task { @MainActor in
            do {
                try await store.allowDrive(accountId: message.accountId)
                save(files, popoverOn: files.count == 1 && attachments.count > 1 ? key(files[0]) : "header")
            } catch {
                store.lastError = MailStore.driveMessage(for: error)
            }
        }
    }

    private func organize(_ files: [AttachmentRow]) {
        popover = nil
        let saved = files.compactMap { store.driveSaved[key($0)] }
        guard !saved.isEmpty else { return }
        moving = DriveMoveTarget(files: saved, accountId: message.accountId)
    }
}

/// "Added to My Drive   Organize   ×", under the button that saved.
struct DriveAddedPopover: View {
    let onOrganize: () -> Void
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            Text("Added to My Drive")
                .font(.system(size: 12.5))
                .accessibilityIdentifier("driveAddedPopover")
            Button("Organize", action: onOrganize)
                .buttonStyle(.link)
                .accessibilityIdentifier("driveOrganize")
            Button(action: onClose) {
                Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Close")
            .accessibilityLabel("Close")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

enum DriveTileState { case none, saving, saved }

struct MessageAttachmentChip: View {
    let filename: String
    let sizeBytes: Int
    let iconName: String
    let drive: DriveTileState
    let drivePopover: Binding<Bool>
    let onQuickLook: () -> Void
    let onSave: () -> Void
    let onOpen: () -> Void
    let onDrive: () -> Void
    let onOrganize: () -> Void

    private enum Control: Hashable { case tile, preview, save, drive }
    @State private var hovering = false
    @FocusState private var focus: Control?

    /// Eye, download and Drive show on hover and on keyboard focus (Gmail),
    /// and while the Drive popover is up. Hidden by opacity, not removed,
    /// so Tab still reaches them.
    private var revealed: Bool { hovering || focus != nil || drivePopover.wrappedValue || drive == .saving }

    var body: some View {
        let sizeText = ByteCountFormatter.string(fromByteCount: Int64(sizeBytes),
                                                 countStyle: .file)
        // One button over the whole tile, padding included.
        Button(action: onQuickLook) {
            HStack(spacing: MessageAttachmentChipLayout.iconTextSpacing) {
                Image(systemName: iconName)
                    .font(.system(size: 22))
                    .foregroundStyle(Color.stable(for: filename))
                VStack(alignment: .leading, spacing: 1) {
                    Text(filename)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                        // Cut at the end, as Gmail does; the full name is the tooltip.
                        .truncationMode(.tail)
                    Text(sizeText)
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, MessageAttachmentChipLayout.horizontalPadding)
            .padding(.vertical, MessageAttachmentChipLayout.verticalPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($focus, equals: .tile)
        .help(filename)
        .accessibilityLabel(MessageAttachmentChipLayout.tileAccessibilityLabel(
            filename: filename, sizeText: sizeText))
        .accessibilityHint("Opens the preview")
        .accessibilityIdentifier("attachmentTile")
        // The hover buttons below are hidden by opacity, so VoiceOver
        // reaches the same actions here.
        .accessibilityAction(named: "Quick Look", onQuickLook)
        .accessibilityAction(named: "Download", onSave)
        .accessibilityAction(named: drive == .saved ? "Organize in Drive" : "Add to Drive", onDrive)
        .overlay(alignment: .trailing) {
            HStack(spacing: 0) {
                hoverButton("eye", help: "Preview", label: "Preview \(filename)",
                            id: "attachmentPreview", control: .preview, action: onQuickLook)
                hoverButton("arrow.down.circle", help: "Download",
                            label: "Download \(filename)",
                            id: "attachmentDownload", control: .save, action: onSave)
                if drive == .saving {
                    ProgressView().controlSize(.small).frame(width: 30, height: 30)
                        .accessibilityLabel("Adding \(filename) to Drive")
                } else {
                    hoverButton(drive == .saved ? "folder" : "externaldrive.badge.plus",
                                help: drive == .saved ? "Organize in Drive" : "Add to Drive",
                                label: (drive == .saved ? "Organize in Drive " : "Add to Drive ") + filename,
                                id: drive == .saved ? "attachmentDriveOrganize" : "attachmentAddToDrive",
                                control: .drive, action: onDrive)
                        .popover(isPresented: drivePopover, arrowEdge: .bottom) {
                            DriveAddedPopover(onOrganize: onOrganize,
                                              onClose: { drivePopover.wrappedValue = false })
                        }
                }
            }
            .padding(.horizontal, 2)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
            .padding(.trailing, 4)
            .opacity(revealed ? 1 : 0)
        }
        .background(Color.secondary.opacity(0.1),
                    in: RoundedRectangle(cornerRadius: MessageAttachmentChipLayout.cornerRadius))
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Quick Look", action: onQuickLook)
            Button("Open", action: onOpen)
            Button("Save As…", action: onSave)
            Button(drive == .saved ? "Organize in Drive" : "Add to Drive", action: onDrive)
        }
    }

    private func hoverButton(_ symbol: String, help: String, label: String, id: String,
                             control: Control, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15))
                .foregroundStyle(.secondary)
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($focus, equals: control)
        .help(help)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }
}
