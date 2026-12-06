import AppKit
import Foundation
import UniformTypeIdentifiers

/// A file attached in the compose box, as Google Chat web's chip: name,
/// size, progress, and the failure on it. Uploaded on Send (media.upload)
/// to the conversation's space. Its bytes stay on disk, in a private copy
/// (`ChatUpload.directory`) that goes with the chip; its name and bytes are
/// never logged, nor given to AI, MCP or search (DEC-121).
struct ChatUpload: Identifiable, Equatable, Sendable {
    enum State: Equatable, Sendable {
        case waiting
        case uploading(Double)
        case uploaded(GChatAttachmentRef)
        case failed(String)
    }

    let id = UUID()
    /// Display-safe file name.
    let name: String
    let contentType: String
    let size: Int
    /// The private copy; nil for a file past the limit (never copied).
    let file: URL?
    var state: State

    /// Images as the message shows them (C1's rule): a risky name is a file.
    var isImage: Bool {
        ChatAttachments.isImageType(contentType) && !MessageParser.isRiskyAttachmentFilename(name)
    }

    var ref: GChatAttachmentRef? {
        if case .uploaded(let ref) = state { return ref }
        return nil
    }

    /// The attachment the sent message shows at once.
    var attachment: ChatAttachment? {
        ref?.resourceName.map {
            ChatAttachment(kind: isImage ? .image : .file, name: name, contentType: contentType, ref: $0)
        }
    }

    static func == (a: ChatUpload, b: ChatUpload) -> Bool { a.id == b.id && a.state == b.state }

    /// Where the copies of attached files live until sent or removed; swept
    /// at launch.
    static let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ChatUploads",
                                                                                         isDirectory: true)

    /// A file of the Mac: copied now (a dropped file's access does not
    /// last; on APFS the copy is a clone), refused past 200 MB before it is
    /// copied. Nil for what cannot be read (a folder, no access). Call off
    /// the main actor.
    static func read(_ url: URL) -> ChatUpload? {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, let size = values.fileSize else { return nil }
        let name = MessageParser.safeFilename(url.lastPathComponent)
        let type = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        guard size <= ChatAttachments.maxFileBytes else {
            return ChatUpload(name: name, contentType: type, size: size, file: nil, state: .failed(tooLarge))
        }
        guard let copy = newCopy(named: name), (try? FileManager.default.copyItem(at: url, to: copy)) != nil else {
            return nil
        }
        return ChatUpload(name: name, contentType: type, size: size, file: copy, state: .waiting)
    }

    /// Pasted bytes, kept as a copy like a file.
    static func store(_ data: Data, name: String, contentType: String) -> ChatUpload? {
        guard data.count <= ChatAttachments.maxFileBytes, let copy = newCopy(named: name),
              (try? data.write(to: copy)) != nil else { return nil }
        return ChatUpload(name: name, contentType: contentType, size: data.count, file: copy, state: .waiting)
    }

    /// `directory/<uuid>/<name>`, only for the owner.
    private static func newCopy(named name: String) -> URL? {
        let folder = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])) != nil
        else { return nil }
        return folder.appendingPathComponent(name)
    }

    /// Deletes the chip's copy (its folder).
    func discard() {
        guard let file, file.path.hasPrefix(Self.directory.path + "/") else { return }
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }

    /// Copies left by a previous run.
    static func sweep() {
        try? FileManager.default.removeItem(at: directory)
    }

    static let tooLarge = "Larger than 200 MB"

    /// What the chip says when an upload failed. Never Google's body.
    static func failure(_ error: Error) -> String {
        switch error as? ChatError {
        case .tooLarge?, .http(413, _)?: return tooLarge
        case .http(400, _)?, .http(415, _)?: return "Google Chat doesn't accept this file"
        case .rateLimited?: return "Google Chat asked to slow down. Try again shortly"
        case .notGranted?: return "Reconnect Google Chat in Settings to send files"
        default: return "Upload failed. Try again"
        }
    }
}

extension ChatShell {
    /// Google Chat takes 20 images or videos per message: 20 files here.
    static let maxUploads = 20
    /// Uploads running at once for one Send.
    static let uploadsAtOnce = 3

    static func uploadKey(_ id: UUID) -> String { "upload|" + id.uuidString }

    /// Files picked, dropped or pasted: each copied off the main actor and
    /// shown as a chip as soon as it is ready. Unreadable ones (folders)
    /// are left out, with a notice.
    func attach(urls: [URL], to id: String) {
        guard !urls.isEmpty else { return }
        Task {
            var failed = 0
            for url in urls {
                let read = await Task.detached(priority: .userInitiated) {
                    ChatUpload.read(url).map { ($0, Self.thumbnail(of: $0)) }
                }.value
                if let read { attach(read, to: id) } else { failed += 1 }
            }
            if failed > 0 { showNotice(failed == 1 ? "Couldn't read the file." : "Couldn't read \(failed) files.", in: id) }
        }
    }

    /// An image or files on the pasteboard (⌘V in the compose box): false
    /// when there are none, and the paste goes on as text. The image is
    /// converted and stored off the main actor.
    func attach(pasteboard: NSPasteboard, to id: String) -> Bool {
        let urls = ComposeAttachmentDrop.fileURLs(from: pasteboard)
        if !urls.isEmpty {
            attach(urls: urls, to: id)
            return true
        }
        // Text copied with an image (a web page) pastes as text.
        guard pasteboard.string(forType: .string) == nil else { return false }
        let png = pasteboard.data(forType: .png)
        guard let raw = png ?? pasteboard.data(forType: .tiff) else { return false }
        Task {
            let read = await Task.detached(priority: .userInitiated) { () -> (ChatUpload, Data?)? in
                guard let data = png ?? NSBitmapImageRep(data: raw)?.representation(using: .png, properties: [:]),
                      let upload = ChatUpload.store(data, name: "image.png", contentType: "image/png") else { return nil }
                return (upload, Self.thumbnail(of: upload))
            }.value
            if let read { attach(read, to: id) } else { showNotice("Couldn't paste the image.", in: id) }
        }
        return true
    }

    private func attach(_ read: (ChatUpload, Data?), to id: String) {
        let (file, thumbnail) = read
        guard (uploads[id] ?? []).count < Self.maxUploads else {
            file.discard()
            showNotice("A message takes up to \(Self.maxUploads) files.", in: id)
            return
        }
        uploads[id, default: []].append(file)
        if let thumbnail, let image = NSImage(data: thumbnail) { images[Self.uploadKey(file.id)] = image }
    }

    nonisolated private static func thumbnail(of upload: ChatUpload) -> Data? {
        guard upload.isImage, let file = upload.file,
              let data = try? Data(contentsOf: file, options: .alwaysMapped) else { return nil }
        return ChatAttachments.thumbnail(data)?.data
    }

    /// Removes a chip; its upload, if running, is cancelled, and its copy
    /// deleted.
    func removeUpload(_ uploadId: UUID, in id: String) {
        uploadTasks.removeValue(forKey: uploadId)?.cancel()
        uploads[id]?.first { $0.id == uploadId }?.discard()
        uploads[id]?.removeAll { $0.id == uploadId }
        if uploads[id]?.isEmpty == true { uploads[id] = nil }
        images[Self.uploadKey(uploadId)] = nil
    }

    /// Uploads every chip not yet uploaded, `uploadsAtOnce` at a time. A
    /// file past the limit is not sent and stays failed.
    func uploadAll(_ id: String) async {
        guard let space = space(id) else { return }
        let pending = (uploads[id] ?? []).filter { $0.ref == nil && $0.file != nil }.map(\.id)
        await withTaskGroup(of: Void.self) { group in
            for (index, uploadId) in pending.enumerated() {
                if index >= Self.uploadsAtOnce { await group.next() }
                group.addTask { await self.upload(uploadId, in: id, space: space) }
            }
        }
    }

    private func upload(_ uploadId: UUID, in id: String, space: ChatSpaceItem) async {
        guard let file = uploads[id]?.first(where: { $0.id == uploadId }), let copy = file.file else { return }
        setUpload(uploadId, in: id, .uploading(0))
        let progress: @Sendable (Double) -> Void = { [weak self] share in
            Task { @MainActor in self?.progressed(uploadId, in: id, share) }
        }
        let integration = integration, transport = transport
        let task = Task { () -> Result<GChatAttachmentRef, Error> in
            do {
                // shortcut: mapped, not read, but the multipart body is
                // built in memory for the upload (200 MB at most, 3 at
                // once); stream it from a file if large uploads matter.
                let data = try Data(contentsOf: copy, options: .alwaysMapped)
                if let integration {
                    return .success(try await integration.upload(space.key, filename: file.name,
                                                                 contentType: file.contentType, data: data,
                                                                 progress: progress))
                }
                guard let transport else { throw ChatError.notGranted }
                return .success(try await Self.demoUpload(space: space.name, file: file, data: data,
                                                          progress: progress, transport: transport))
            } catch {
                return .failure(error)
            }
        }
        uploadTasks[uploadId] = task
        let result = await task.value
        // Removed meanwhile: nothing to show.
        guard uploadTasks.removeValue(forKey: uploadId) != nil else { return }
        switch result {
        case .success(let ref): setUpload(uploadId, in: id, .uploaded(ref))
        case .failure(let error): setUpload(uploadId, in: id, .failed(ChatUpload.failure(error)))
        }
    }

    private func setUpload(_ uploadId: UUID, in id: String, _ state: ChatUpload.State) {
        guard let index = uploads[id]?.firstIndex(where: { $0.id == uploadId }) else { return }
        uploads[id]?[index].state = state
    }

    /// Only while uploading: a late report never undoes the end.
    private func progressed(_ uploadId: UUID, in id: String, _ share: Double) {
        guard let file = uploads[id]?.first(where: { $0.id == uploadId }),
              case .uploading(let old) = file.state, share > old else { return }
        setUpload(uploadId, in: id, .uploading(share))
    }

    /// media.upload through the demo's transport, with no token.
    nonisolated static func demoUpload(space: String, file: ChatUpload, data: Data,
                                       progress: @escaping @Sendable (Double) -> Void,
                                       transport: ChatTransport) async throws -> GChatAttachmentRef {
        let request = try ChatClient.uploadRequest(space: space, filename: file.name, contentType: file.contentType,
                                                   data: data)
        let (body, response) = try await transport.send(request, progress: progress)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw ChatError.classify(status: status, body: body, retryAfterHeader: nil)
        }
        return try ChatClient.uploadedRef(body)
    }
}
