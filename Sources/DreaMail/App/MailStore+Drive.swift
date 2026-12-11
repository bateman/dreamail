import Foundation

/// "Add to Drive" for received attachments (DEC-209), as Gmail on the web.
/// The Drive permission is its own consent (`DriveAuthorization`); the demo
/// inbox works against `DriveDemo`, never the network. Nothing is logged.
extension MailStore {
    func driveClient(accountId: String) -> DriveClient {
        demoMode ? DriveDemo.shared.client(accountId: accountId)
                 : DriveClient(tokens: driveTokens(accountId: accountId))
    }

    /// One token source per account for the session, so its cached access
    /// token serves every call.
    private func driveTokens(accountId: String) -> DriveTokenSource {
        if let tokens = driveTokenSources[accountId] { return tokens }
        let tokens = DriveTokenSource(accountId: accountId)
        driveTokenSources[accountId] = tokens
        return tokens
    }

    func hasDrivePermission(accountId: String) -> Bool {
        demoMode || DriveAuthorization.isGranted(accountId: accountId)
    }

    /// The browser consent for this account only, on an explicit action.
    func allowDrive(accountId: String) async throws {
        guard !demoMode else { return }
        try await DriveAuthorization.request(accountId: accountId, steps: .drive)
        driveTokenSources[accountId] = nil
    }

    static func driveKey(_ attachment: AttachmentRow, message: Message) -> String {
        message.accountId + "|" + message.id + "|" + attachment.displayIdentity
    }

    /// Account removal: its cached Drive token and saved state leave memory
    /// (the Keychain token goes with the purge).
    func forgetDrive(accountId: String) {
        driveTokenSources[accountId] = nil
        driveSaved = driveSaved.filter { !$0.key.hasPrefix(accountId + "|") }
    }

    /// Uploads each attachment not yet saved into My Drive, one at a time.
    /// Throws `DriveError.notGranted` before any download when the account
    /// has no Drive permission: the caller asks for it.
    @discardableResult
    func addToDrive(_ attachments: [AttachmentRow], message: Message) async throws -> [DriveFile] {
        guard hasDrivePermission(accountId: message.accountId) else { throw DriveError.notGranted }
        let client = driveClient(accountId: message.accountId)
        var saved: [DriveFile] = []
        for attachment in attachments {
            let key = Self.driveKey(attachment, message: message)
            if let file = driveSaved[key] { saved.append(file); continue }
            guard driveSaving.insert(key).inserted else { continue }
            defer { driveSaving.remove(key) }
            // The demo's files have no bytes: the fake Drive keeps the name only.
            let data = demoMode ? (DemoSeed.attachmentData(attachment) ?? Data())
                                : try await downloadAttachment(attachment, message: message)
            let file = try await client.upload(name: attachment.filename, mimeType: attachment.mimeType,
                                               data: data)
            driveSaved[key] = file
            saved.append(file)
        }
        return saved
    }

    /// Moves saved files into `folder` and updates their saved state.
    func moveDriveFiles(_ files: [DriveFile], to folder: DriveFile, accountId: String) async throws {
        let client = driveClient(accountId: accountId)
        for file in files {
            let moved = try await client.move(file, to: folder.id)
            for (key, value) in driveSaved where value.id == file.id { driveSaved[key] = moved }
        }
        showNotice(files.count == 1 ? "Moved to “\(folder.name)”"
                                    : "\(files.count) files moved to “\(folder.name)”")
    }

    /// A Drive failure as one sentence for the banner.
    static func driveMessage(for error: Error) -> String {
        if TransientNetworkError.isTransient(error) {
            return "Google Drive can’t be reached. Check your connection."
        }
        return (error as? LocalizedError)?.errorDescription ?? "Google Drive failed."
    }
}
