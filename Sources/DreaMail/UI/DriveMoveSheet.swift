import AppKit
import SwiftUI

/// What the Move sheet moves: files just added to Drive, of one account.
struct DriveMoveTarget: Identifiable {
    let id = UUID()
    let files: [DriveFile]
    let accountId: String
}

/// Gmail's "Move “file”" sheet (Organize, DEC-209): the current location
/// with a link to it in Drive, tabs Suggested / Starred / All locations and
/// a search, a folder list, and Cancel / Move. Move stays off until a
/// folder is chosen; the footer then shows its path.
struct DriveMoveSheet: View {
    @Environment(MailStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let target: DriveMoveTarget

    private enum Tab: String, CaseIterable { case suggested = "Suggested", starred = "Starred", all = "All locations" }

    @State private var tab: Tab = .suggested
    @State private var searching = false
    @State private var search = ""
    @State private var folders: [DriveFile] = []
    @State private var loading = false
    @State private var failure: String?
    /// A failed Move, said in the footer: the list stays.
    @State private var moveError: String?
    /// All locations: the folders opened, My Drive first. Empty is the top.
    @State private var trail: [DriveFile] = []
    @State private var selected: DriveFile?
    @State private var selectedPath: [String]?
    @State private var current: DriveFile?
    @State private var moving = false

    private var client: DriveClient { store.driveClient(accountId: target.accountId) }

    private var title: String {
        target.files.count == 1 ? "Move “\(target.files[0].name)”" : "Move \(target.files.count) items"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title3.weight(.semibold)).lineLimit(1).truncationMode(.middle)
            currentLocation
            tabRow
            Divider()
            list.frame(minHeight: 260)
            Divider()
            footer
        }
        .padding(20)
        .frame(width: 480)
        .task(id: listKey) { await load() }
        .task { await loadCurrent() }
    }

    // MARK: Parts

    private var currentLocation: some View {
        HStack(spacing: 8) {
            Text("Current location:").font(.system(size: 12)).foregroundStyle(.secondary)
            if let current {
                HStack(spacing: 6) {
                    Image(systemName: "externaldrive").font(.system(size: 11))
                    Text(current.name).font(.system(size: 12)).lineLimit(1)
                }
                .padding(.horizontal, 10).padding(.vertical, 4)
                .overlay(Capsule().stroke(Color.secondary.opacity(0.4)))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(current.name)
                .accessibilityIdentifier("driveCurrentLocation")
                Button {
                    if let url = DriveClient.webFolderURL(id: current.id, accountId: target.accountId) {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    Image(systemName: "arrow.up.forward.square")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Open in Drive")
                .accessibilityLabel("Open \(current.name) in Drive")
            } else {
                ProgressView().controlSize(.small)
            }
        }
    }

    private var tabRow: some View {
        HStack(spacing: 4) {
            if searching {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search in all locations", text: $search)
                    .textFieldStyle(.plain)
                    .accessibilityIdentifier("driveMoveSearch")
                Button {
                    searching = false
                    search = ""
                } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .help("Close search")
                    .accessibilityLabel("Close search")
            } else {
                ForEach(Tab.allCases, id: \.self) { item in
                    Button {
                        tab = item
                        trail = []
                    } label: {
                        Text(item.rawValue)
                            .font(.system(size: 12.5, weight: tab == item ? .semibold : .regular))
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(tab == item ? Color.accentColor.opacity(0.15) : .clear, in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("driveMoveTab.\(item.rawValue)")
                    .accessibilityAddTraits(tab == item ? .isSelected : [])
                }
                Spacer(minLength: 0)
                Button { searching = true } label: { Image(systemName: "magnifyingglass") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .help("Search")
                    .accessibilityLabel("Search folders")
            }
        }
        .frame(height: 26)
    }

    @ViewBuilder private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            if tab == .all, !searching, let open = trail.last {
                Button {
                    trail.removeLast()
                } label: {
                    Label(open.name, systemImage: "arrow.left").font(.system(size: 12.5, weight: .medium))
                }
                .buttonStyle(.plain)
                .padding(.vertical, 6)
                .accessibilityIdentifier("driveMoveBack")
            }
            if loading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let failure {
                Text(failure).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if rows.isEmpty {
                Text("No folders").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(rows) { folder in row(folder) }
                    }
                }
            }
        }
    }

    private func row(_ folder: DriveFile) -> some View {
        let isSelected = selected?.id == folder.id
        let browsable = tab == .all && !searching
        return HStack(spacing: 4) {
            HStack(spacing: 10) {
                Image(systemName: folder.id == "root" ? "externaldrive.fill" : "folder.fill")
                    .foregroundStyle(folderColor(folder))
                Text(folder.name).lineLimit(1)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { if browsable { open(folder) } }
            .onTapGesture { choose(folder) }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { choose(folder) }
            .accessibilityIdentifier("driveMoveFolder.\(folder.name)")
            if browsable {
                Button { open(folder) } label: {
                    Image(systemName: "chevron.right").frame(width: 24, height: 20).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .help("Open")
                .accessibilityLabel("Open \(folder.name)")
                .accessibilityIdentifier("driveMoveOpen.\(folder.name)")
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 7)
        .background(isSelected ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 6))
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Image(systemName: "externaldrive").foregroundStyle(.secondary)
            Text(moveError ?? selectedPath.map { $0.joined(separator: " › ") }
                 ?? (selected == nil ? "Select a location to show the folder path" : "…"))
                .font(.system(size: 12)).foregroundStyle(moveError == nil ? Color.secondary : Color.red)
                .lineLimit(1).truncationMode(.head)
                .accessibilityIdentifier("driveMovePath")
            Spacer(minLength: 8)
            Button("Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("Move") { move() }
                .keyboardShortcut(.defaultAction)
                .disabled(selected == nil || moving)
                .accessibilityIdentifier("driveMoveConfirm")
        }
    }

    // MARK: Data

    /// All locations at the top lists My Drive itself.
    private var rows: [DriveFile] {
        if tab == .all, !searching, trail.isEmpty {
            return [DriveFile(id: "root", name: "My Drive", mimeType: DriveFile.folderMimeType)]
        }
        return folders
    }

    private var listKey: String {
        searching ? "search:" + search : "\(tab.rawValue):\(trail.last?.id ?? "")"
    }

    private var query: DriveFolderQuery? {
        if searching {
            let text = search.trimmingCharacters(in: .whitespaces)
            return text.isEmpty ? nil : .named(text)
        }
        switch tab {
        case .suggested: return .suggested
        case .starred: return .starred
        case .all: return trail.last.map { .children(of: $0.id) }
        }
    }

    private func load() async {
        failure = nil
        folders = []
        guard let query else { return }
        if searching { try? await Task.sleep(for: .milliseconds(250)) }
        guard !Task.isCancelled else { return }
        loading = true
        defer { loading = false }
        do {
            let result = try await client.listFolders(query)
            if !Task.isCancelled { folders = result }
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled { failure = MailStore.driveMessage(for: error) }
        }
    }

    private func loadCurrent() async {
        guard let parent = target.files.first?.parents?.first else { return }
        // Unreadable: the row says My Drive rather than spin.
        current = (try? await client.file(id: parent))
            ?? DriveFile(id: parent, name: "My Drive", mimeType: DriveFile.folderMimeType)
    }

    private func open(_ folder: DriveFile) {
        trail.append(folder)
    }

    private func choose(_ folder: DriveFile) {
        moveError = nil
        selected = folder
        selectedPath = nil
        // Browsing: the path is the trail. Elsewhere Drive is asked.
        if tab == .all, !searching {
            selectedPath = (trail + [folder]).map(\.name)
            return
        }
        Task { @MainActor in
            let path = try? await client.path(of: folder)
            if selected?.id == folder.id { selectedPath = path ?? [folder.name] }
        }
    }

    private func move() {
        guard var folder = selected else { return }
        moving = true
        Task { @MainActor in
            do {
                // "root" is My Drive's alias: its real id is what a parent holds.
                if folder.id == "root" { folder = try await client.file(id: "root") }
                try await store.moveDriveFiles(target.files, to: folder, accountId: target.accountId)
                dismiss()
            } catch {
                moving = false
                moveError = MailStore.driveMessage(for: error)
            }
        }
    }

    private func folderColor(_ folder: DriveFile) -> Color {
        guard let rgb = LabelRGB(hexString: folder.folderColorRgb) else { return Color.primary.opacity(0.7) }
        return Color(red: rgb.r, green: rgb.g, blue: rgb.b)
    }
}
