import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// How picked Drive files go into the message (Gmail's "Insert as").
enum DriveInsertMode: String, CaseIterable { case link = "Drive link", attachment = "Attachment" }

/// Thumbnails of the picker's cards: fetched with the account's token,
/// kept in memory only (purged under memory pressure).
private let driveThumbnails = NSCache<NSString, NSImage>()

/// Gmail's "Insert files using Google Drive" (DEC-210): a search field
/// ("Search in Drive or paste URL") with a type filter, tabs Recent / My
/// Drive / Shared with me / Upload, a grid (default) or list of files,
/// multi-select, and "Insert as: Drive link | Attachment" with Insert.
struct DriveInsertSheet: View {
    @Environment(MailStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let accountId: String
    let onInsert: ([DriveFile], DriveInsertMode) -> Void
    /// Upload: local files to put in My Drive, then insert as links.
    let onUpload: ([URL]) -> Void

    private enum Tab: String, CaseIterable { case recent = "Recent", myDrive = "My Drive",
                                             shared = "Shared with me", upload = "Upload" }

    @State private var tab: Tab = .recent
    @State private var grid = true
    @State private var search = ""
    @State private var type: DriveTypeFilter = .any
    @State private var files: [DriveFile] = []
    @State private var loading = false
    @State private var failure: String?
    /// My Drive: the folders opened.
    @State private var trail: [DriveFile] = []
    @State private var selected: [DriveFile] = []
    @State private var mode: DriveInsertMode = .link
    @State private var importing = false

    private var client: DriveClient { store.driveClient(accountId: accountId) }

    var body: some View {
        VStack(spacing: 0) {
            header.padding(16)
            tabRow.padding(.horizontal, 16)
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer.padding(16)
        }
        .frame(width: 760, height: 560)
        .task(id: listKey) { await load() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data],
                      allowsMultipleSelection: true) { result in
            if case .success(let urls) = result, !urls.isEmpty {
                onUpload(urls)
                dismiss()
            }
        }
    }

    // MARK: Parts

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "externaldrive.fill").font(.system(size: 20)).foregroundStyle(.secondary)
            Text("Insert files using Google Drive").font(.title3.weight(.semibold))
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search in Drive or paste URL", text: $search)
                    .textFieldStyle(.plain)
                    .accessibilityIdentifier("driveInsertSearch")
                Menu {
                    Picker("Type", selection: $type) {
                        ForEach(DriveTypeFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Image(systemName: "line.3.horizontal.decrease")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Search options")
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(Color.secondary.opacity(0.12), in: Capsule())
            Button { dismiss() } label: { Image(systemName: "xmark").font(.system(size: 13, weight: .semibold)) }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .keyboardShortcut(.cancelAction)
                .help("Close")
                .accessibilityLabel("Close")
        }
    }

    private var tabRow: some View {
        HStack(spacing: 18) {
            ForEach(Tab.allCases, id: \.self) { item in
                Button {
                    tab = item
                    trail = []
                    search = ""
                } label: {
                    VStack(spacing: 6) {
                        Text(item.rawValue)
                            .font(.system(size: 13, weight: tab == item ? .semibold : .regular))
                            .foregroundStyle(tab == item ? Color.accentColor : .primary)
                        Rectangle().fill(tab == item ? Color.accentColor : .clear).frame(height: 3)
                    }
                    .fixedSize()
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("driveInsertTab.\(item.rawValue)")
                .accessibilityAddTraits(tab == item ? .isSelected : [])
            }
            Spacer()
            if tab != .upload {
                Picker("View", selection: $grid) {
                    Image(systemName: "list.bullet").tag(false).accessibilityLabel("List")
                    Image(systemName: "square.grid.2x2").tag(true).accessibilityLabel("Grid")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .padding(.bottom, 6)
            }
        }
    }

    @ViewBuilder private var content: some View {
        if tab == .upload, search.isEmpty {
            VStack(spacing: 14) {
                Image(systemName: "icloud.and.arrow.up").font(.system(size: 40)).foregroundStyle(.secondary)
                Text("Upload files to My Drive and insert them as links").foregroundStyle(.secondary)
                Button("Browse") { importing = true }
                    .accessibilityIdentifier("driveInsertBrowse")
            }
        } else if loading {
            ProgressView()
        } else if let failure {
            Text(failure).foregroundStyle(.secondary)
        } else if files.isEmpty {
            Text("No files").foregroundStyle(.secondary)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if tab == .myDrive, search.isEmpty, let open = trail.last {
                        Button { trail.removeLast() } label: {
                            Label(open.name, systemImage: "arrow.left").font(.system(size: 13, weight: .medium))
                        }
                        .buttonStyle(.plain)
                    }
                    ForEach(sections, id: \.title) { section in
                        if !section.title.isEmpty {
                            Text(section.title).font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.secondary).padding(.top, 6)
                        }
                        if grid {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 12)], spacing: 12) {
                                ForEach(section.files) { card($0) }
                            }
                        } else {
                            ForEach(section.files) { listRow($0) }
                        }
                    }
                }
                .padding(16)
            }
        }
    }

    private func card(_ file: DriveFile) -> some View {
        let isSelected = selected.contains { $0.id == file.id }
        return VStack(alignment: .leading, spacing: 0) {
            DriveThumbnail(file: file, client: client)
                .frame(height: 110).frame(maxWidth: .infinity)
                .background(Color.secondary.opacity(0.08))
                .clipped()
            HStack(spacing: 6) {
                DriveTypeIcon(file: file, size: 13)
                Text(file.name).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
            }
            .padding(8)
        }
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8)
            .stroke(isSelected ? Color.accentColor : Color.secondary.opacity(0.25), lineWidth: isSelected ? 2 : 1))
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .onTapGesture { tap(file) }
        .help(file.name)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(file.name)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { tap(file) }
        .accessibilityIdentifier("driveInsertFile.\(file.name)")
    }

    private func listRow(_ file: DriveFile) -> some View {
        let isSelected = selected.contains { $0.id == file.id }
        return HStack(spacing: 10) {
            DriveTypeIcon(file: file, size: 15)
            Text(file.name).lineLimit(1)
            Spacer()
            if let date = DriveRecency.date(file.modifiedTime) {
                Text(date, style: .date).font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(isSelected ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onTapGesture { tap(file) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(file.name)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { tap(file) }
        .accessibilityIdentifier("driveInsertFile.\(file.name)")
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Text("Insert as:").foregroundStyle(.secondary)
            // As in Gmail, a Doc or a big file greys out only "Attachment":
            // "Drive link" stays active and selected.
            Picker("Insert as", selection: Binding(get: { attachable ? mode : .link }, set: { mode = $0 })) {
                ForEach(DriveInsertMode.allCases, id: \.self) {
                    Text($0.rawValue).tag($0).selectionDisabled($0 == .attachment && !attachable)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .help(attachable ? "" : "Google Docs, Sheets, Slides and files over 25 MB go in as a Drive link")
            .accessibilityIdentifier("driveInsertMode")
            Spacer()
            if !selected.isEmpty {
                Text(selected.count == 1 ? "1 selected" : "\(selected.count) selected").foregroundStyle(.secondary)
            }
            Button("Insert") {
                onInsert(selected, attachable ? mode : .link)
                dismiss()
            }
            .keyboardShortcut(.defaultAction)
            .disabled(selected.isEmpty)
            .accessibilityIdentifier("driveInsertConfirm")
        }
    }

    // MARK: Data

    /// "Attachment" only when every picked file has bytes of its own and
    /// fits Gmail's limit (Gmail offers a link only otherwise).
    private var attachable: Bool {
        !selected.isEmpty && selected.allSatisfy {
            !$0.isGoogleType && !$0.isFolder && ($0.byteCount ?? 0) <= DriveClient.attachmentLimit
        }
    }

    private var sections: [(title: String, files: [DriveFile])] {
        tab == .recent && search.isEmpty ? DriveRecency.sections(files, now: Date()) : [("", files)]
    }

    private var listKey: String {
        "\(tab.rawValue)|\(trail.last?.id ?? "")|\(type.rawValue)|\(search)"
    }

    private func load() async {
        failure = nil
        files = []
        let text = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { try? await Task.sleep(for: .milliseconds(300)) }
        guard !Task.isCancelled, tab != .upload || !text.isEmpty else { return }
        loading = true
        defer { if !Task.isCancelled { loading = false } }
        do {
            let result: [DriveFile]
            if let id = DriveClient.fileId(fromURL: text) {
                result = [try await client.pickerFile(id: id)]
            } else if !text.isEmpty {
                result = try await client.listFiles(.search(text), type: type)
            } else {
                switch tab {
                case .recent: result = try await client.listFiles(.recent, type: type)
                case .myDrive: result = try await client.listFiles(.folder(trail.last?.id ?? "root"), type: type)
                case .shared: result = try await client.listFiles(.sharedWithMe, type: type)
                case .upload: result = []
                }
            }
            if !Task.isCancelled { files = result }
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled { failure = MailStore.driveMessage(for: error) }
        }
    }

    /// A folder opens (My Drive); a file toggles its selection.
    private func tap(_ file: DriveFile) {
        if file.isFolder {
            tab = .myDrive
            search = ""
            trail.append(file)
            return
        }
        if let index = selected.firstIndex(where: { $0.id == file.id }) {
            selected.remove(at: index)
        } else {
            selected.append(file)
        }
    }
}

/// A file's type icon in Drive's colours.
struct DriveTypeIcon: View {
    let file: DriveFile
    var size: CGFloat = 14

    var body: some View {
        let (symbol, color) = Self.style(file.mimeType ?? "")
        Image(systemName: symbol).font(.system(size: size)).foregroundStyle(color)
    }

    static func style(_ mime: String) -> (String, Color) {
        switch mime {
        case DriveFile.folderMimeType: return ("folder.fill", .gray)
        case "application/vnd.google-apps.document": return ("doc.text.fill", .blue)
        case "application/vnd.google-apps.spreadsheet": return ("tablecells.fill", .green)
        case "application/vnd.google-apps.presentation": return ("play.rectangle.fill", .orange)
        case "application/pdf": return ("doc.richtext.fill", .red)
        default:
            if mime.hasPrefix("image/") { return ("photo.fill", .red) }
            if mime.hasPrefix("video/") { return ("film.fill", .red) }
            return ("doc.fill", .gray)
        }
    }
}

/// A card's preview: Drive's thumbnail, loaded when the card shows, or a
/// large type icon.
private struct DriveThumbnail: View {
    let file: DriveFile
    let client: DriveClient
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                DriveTypeIcon(file: file, size: 34)
            }
        }
        .task(id: file.id) {
            guard file.thumbnailLink != nil else { return }
            if let cached = driveThumbnails.object(forKey: file.id as NSString) {
                image = cached
                return
            }
            guard let data = await client.thumbnail(file.thumbnailLink), let loaded = NSImage(data: data) else { return }
            driveThumbnails.setObject(loaded, forKey: file.id as NSString)
            image = loaded
        }
    }
}
