import AppKit
import Foundation
import UniformTypeIdentifiers

/// A file attached in the compose box, as Google Chat web's chip: name,
/// size, progress, and the failure on it. Uploaded on Send (media.upload)
/// to the conversation's space. In memory only; its name and bytes are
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
    /// The bytes; nil for a file past the limit (never read).
    let data: Data?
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

    /// A file of the Mac: read now (a dropped file's access does not last),
    /// refused past 200 MB before it is read. Nil for what cannot be read
    /// (a folder, no access). Call off the main actor.
    static func read(_ url: URL) -> ChatUpload? {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, let size = values.fileSize else { return nil }
        let name = MessageParser.safeFilename(url.lastPathComponent)
        let type = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        guard size <= ChatAttachments.maxFileBytes else {
            return ChatUpload(name: name, contentType: type, size: size, data: nil, state: .failed(tooLarge))
        }
        // shortcut: the whole file in memory (200 MB at most, 3 uploads at
        // once); stream it from disk if large uploads become common.
        guard let data = try? Data(contentsOf: url) else { return nil }
        return ChatUpload(name: name, contentType: type, size: data.count, data: data, state: .waiting)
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

    /// Files picked, dropped or pasted: read off the main actor, then
    /// chips. Unreadable ones (folders) are left out, with a notice.
    func attach(urls: [URL], to id: String) {
        guard !urls.isEmpty else { return }
        Task {
            let read = await Task.detached(priority: .userInitiated) {
                urls.map { url in ChatUpload.read(url).map { ($0, Self.thumbnail(of: $0)) } }
            }.value
            attach(read.compactMap { $0 }, to: id)
            let failed = read.count(where: { $0 == nil })
            if failed > 0 { showNotice(failed == 1 ? "Couldn't read the file." : "Couldn't read \(failed) files.", in: id) }
        }
    }

    /// An image or files on the pasteboard (⌘V in the compose box): false
    /// when there are none, and the paste goes on as text.
    func attach(pasteboard: NSPasteboard, to id: String) -> Bool {
        let urls = ComposeAttachmentDrop.fileURLs(from: pasteboard)
        if !urls.isEmpty {
            attach(urls: urls, to: id)
            return true
        }
        // Text copied with an image (a web page) pastes as text.
        guard pasteboard.string(forType: .string) == nil,
              let png = pasteboard.data(forType: .png)
                ?? pasteboard.data(forType: .tiff).flatMap({ NSBitmapImageRep(data: $0)?
                    .representation(using: .png, properties: [:]) }),
              png.count <= ChatAttachments.maxFileBytes else { return false }
        let upload = ChatUpload(name: "image.png", contentType: "image/png", size: png.count, data: png,
                                state: .waiting)
        attach([(upload, Self.thumbnail(of: upload))], to: id)
        return true
    }

    private func attach(_ files: [(ChatUpload, Data?)], to id: String) {
        let room = Self.maxUploads - (uploads[id] ?? []).count
        for (file, thumbnail) in files.prefix(max(0, room)) {
            uploads[id, default: []].append(file)
            if let thumbnail, let image = NSImage(data: thumbnail) { images[Self.uploadKey(file.id)] = image }
        }
        if files.count > room { showNotice("A message takes up to \(Self.maxUploads) files.", in: id) }
    }

    nonisolated private static func thumbnail(of upload: ChatUpload) -> Data? {
        guard upload.isImage, let data = upload.data else { return nil }
        return ChatAttachments.thumbnail(data)?.data
    }

    /// Removes a chip; its upload, if running, is cancelled.
    func removeUpload(_ uploadId: UUID, in id: String) {
        uploadTasks.removeValue(forKey: uploadId)?.cancel()
        uploads[id]?.removeAll { $0.id == uploadId }
        if uploads[id]?.isEmpty == true { uploads[id] = nil }
        images[Self.uploadKey(uploadId)] = nil
    }

    /// Uploads every chip not yet uploaded, `uploadsAtOnce` at a time. A
    /// file past the limit is not sent and stays failed.
    func uploadAll(_ id: String) async {
        guard let space = space(id) else { return }
        let pending = (uploads[id] ?? []).filter { $0.ref == nil && $0.data != nil }.map(\.id)
        await withTaskGroup(of: Void.self) { group in
            for (index, uploadId) in pending.enumerated() {
                if index >= Self.uploadsAtOnce { await group.next() }
                group.addTask { await self.upload(uploadId, in: id, space: space) }
            }
        }
    }

    private func upload(_ uploadId: UUID, in id: String, space: ChatSpaceItem) async {
        guard let file = uploads[id]?.first(where: { $0.id == uploadId }), let data = file.data else { return }
        setUpload(uploadId, in: id, .uploading(0))
        let progress: @Sendable (Double) -> Void = { [weak self] share in
            Task { @MainActor in self?.progressed(uploadId, in: id, share) }
        }
        let integration = integration, transport = transport
        let task = Task { () -> Result<GChatAttachmentRef, Error> in
            do {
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

    /// Progress in steps of 2 %, and only while uploading: a late report
    /// never undoes the end.
    private func progressed(_ uploadId: UUID, in id: String, _ share: Double) {
        guard let file = uploads[id]?.first(where: { $0.id == uploadId }),
              case .uploading(let old) = file.state, share - old >= 0.02 || (share >= 1 && old < 1) else { return }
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
