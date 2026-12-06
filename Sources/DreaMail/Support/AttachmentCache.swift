import CryptoKit
import Foundation
import GRDB
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// The private copies of attachments the user opened or previewed
/// (`MailStore.attachmentTempURL`), laid out as
/// `<root>/<account>/<gmail message id>/<attachment row id>/<file name>`.
///
/// Removal of an account deletes its folder (F-04). The tree sits in a
/// directory other processes of the same user can write to, so the walk
/// never follows a symbolic link: a link planted anywhere in the tree is
/// unlinked, and whatever it points at is left alone. The walk holds every
/// directory open with `O_NOFOLLOW` and removes entries relative to that
/// handle, so swapping a directory for a link mid-walk cannot redirect it
/// outside the cache either.
enum AttachmentCache {
    static let folderName = "DreaMailAttachments"

    static var defaultRoot: URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent(folderName, isDirectory: true)
    }

    /// Folder name for an account. Unchanged from earlier builds so a copy
    /// cached by one of them is found and removed too.
    static func accountFolderName(_ accountId: String) -> String {
        MessageParser.safeFilename(accountId)
    }

    static func messageDirectory(root: URL = defaultRoot, accountId: String,
                                 gmailMessageId: String, attachmentRowId: Int64?) -> URL {
        root.appendingPathComponent(accountFolderName(accountId), isDirectory: true)
            .appendingPathComponent(MessageParser.safeFilename(gmailMessageId), isDirectory: true)
            .appendingPathComponent(String(attachmentRowId ?? 0), isDirectory: true)
    }

    /// Google Chat's copies of an account: `<root>/<account>/chat/…`. Never
    /// a Gmail message id (those are hex), so `removeMessages` at launch
    /// deletes it as it deletes the copies of messages that are gone.
    static let chatFolderName = "chat"

    /// The folder of one Chat attachment's copy, named by a digest of its
    /// message and reference (no server text in a path).
    static func chatDirectory(root: URL = defaultRoot, accountId: String, message: String, ref: String) -> URL {
        root.appendingPathComponent(accountFolderName(accountId), isDirectory: true)
            .appendingPathComponent(chatFolderName, isDirectory: true)
            .appendingPathComponent(chatDigest(message: message, ref: ref), isDirectory: true)
    }

    private static func chatDigest(message: String, ref: String) -> String {
        SHA256.hash(data: Data((message + "|" + ref).utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// Deletes the copies of one Chat message's attachments (the message
    /// was deleted: "deleted means gone").
    @discardableResult
    static func removeChat(accountId: String, message: String, refs: [String], root: URL = defaultRoot) -> Bool {
        withAccountFolder(accountId, root: root) { accountFD in
            let chatFD = openat(accountFD, chatFolderName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard chatFD >= 0 else { return errno == ENOENT }
            defer { close(chatFD) }
            return refs.map { removeEntry(named: chatDigest(message: message, ref: $0), in: chatFD) }
                .allSatisfy { $0 }
        }
    }

    /// Deletes the account's Chat copies (Chat disconnected or removed).
    @discardableResult
    static func removeChat(accountId: String, root: URL = defaultRoot) -> Bool {
        withAccountFolder(accountId, root: root) { removeEntry(named: chatFolderName, in: $0) }
    }

    /// The private copy `filename` in `dir`, downloaded once: an existing
    /// regular file is reused. Owner-only, quarantined, and refused when a
    /// link anywhere from `root` down would send it (or its removal)
    /// outside the cache (F-04). `mayStore` is asked after the download: an
    /// account removed meanwhile must not get its folder back.
    @MainActor
    static func copy(named filename: String, in dir: URL, root: URL = defaultRoot,
                     mayStore: () -> Bool, download: () async throws -> Data) async throws -> URL {
        let url = dir.appendingPathComponent(MessageParser.safeFilename(filename))
        let fm = FileManager.default
        if fm.fileExists(atPath: dir.path), !isContained(dir, in: root) {
            throw CocoaError(.fileWriteUnknown)
        }
        if fm.fileExists(atPath: url.path) {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            if values.isRegularFile == true, values.isSymbolicLink != true {
                // Re-assert owner-only: copies cached by an older build may
                // still be 0644 inside a 0755 tree.
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                markQuarantined(url)
                return url
            }
            try fm.removeItem(at: url)
        }
        let data = try await download()
        guard mayStore() else { throw CancellationError() }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        guard isContained(dir, in: root) else { throw CocoaError(.fileWriteUnknown) }
        // createDirectory's attributes only apply to directories it creates;
        // tighten any tree an older build left at 0755.
        var ancestor = dir
        for _ in 0..<3 {
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: ancestor.path)
            ancestor.deleteLastPathComponent()
        }
        // Off the main actor: a Chat file can be 200 MB.
        try await Task.detached(priority: .userInitiated) { try data.write(to: url, options: .atomic) }.value
        // Owner-only before the file leaves our hands. A same-user process
        // could still swap bytes between this validation and LaunchServices'
        // open (inherent temp-file race); user-only perms plus the quarantine
        // tag re-applied on every open bound what that buys an attacker.
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        let written = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard written.isRegularFile == true, written.isSymbolicLink != true else {
            try? fm.removeItem(at: url)
            throw CocoaError(.fileWriteUnknown)
        }
        markQuarantined(url)
        return url
    }

    /// Tags a written-out attachment with `com.apple.quarantine`. The flags
    /// deliberately omit the "user approved" bit, so an attachment still
    /// triggers Gatekeeper's "downloaded from the Internet" first-open warning
    /// and any handling app's own web-content checks. Best-effort.
    static func markQuarantined(_ url: URL) {
        let stamp = String(format: "%08x", UInt32(truncatingIfNeeded: Int(Date().timeIntervalSince1970)))
        let value = "0001;\(stamp);DreaMail;\(UUID().uuidString)"
        value.withCString { cstr in
            _ = setxattr(url.path, "com.apple.quarantine", cstr, strlen(cstr), 0, 0)
        }
    }

    /// True when every component from `root` down to `directory` is a real
    /// directory, not a symbolic link. `directory` must lie under `root`.
    /// Writing is refused otherwise: a planted link would send the file, and
    /// later its removal, outside the cache.
    static func isContained(_ directory: URL, in root: URL) -> Bool {
        let rootParts = root.standardizedFileURL.pathComponents
        let parts = directory.standardizedFileURL.pathComponents
        guard parts.count >= rootParts.count,
              Array(parts.prefix(rootParts.count)) == rootParts,
              !parts.contains("..") else { return false }
        var current = root.standardizedFileURL
        guard isRealDirectory(current.path) else { return false }
        for part in parts.dropFirst(rootParts.count) {
            current.appendPathComponent(part, isDirectory: true)
            guard isRealDirectory(current.path) else { return false }
        }
        return true
    }

    /// Deletes everything cached for `accountId`. Returns false when the
    /// cache root itself is a link or not a directory; nothing is touched
    /// then, because the files behind it are not ours to delete.
    @discardableResult
    static func removeAccount(_ accountId: String, root: URL = defaultRoot) -> Bool {
        let rootFD = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard rootFD >= 0 else { return errno == ENOENT }
        defer { close(rootFD) }
        return removeEntry(named: accountFolderName(accountId), in: rootFD)
    }

    /// Deletes the copies of one message's attachments, after the message
    /// left the cache. Same walk as `removeAccount`: never follows a link.
    @discardableResult
    static func removeMessage(accountId: String, gmailMessageId: String,
                              root: URL = defaultRoot) -> Bool {
        withAccountFolder(accountId, root: root) { accountFD in
            removeEntry(named: MessageParser.safeFilename(gmailMessageId), in: accountFD)
        }
    }

    /// For each of `accounts`, the folder names of its messages that may
    /// have copies: those still in the cache with an attachment. Read in the
    /// launch sweep, so `removeMessages(ofAccount:keeping:)` can delete the
    /// copies of messages that are gone.
    static func cachedMessageFolders(_ db: Database, accounts: [String]) throws -> [String: Set<String>] {
        var result: [String: Set<String>] = [:]
        for account in accounts {
            let ids = try String.fetchAll(db, sql: """
                SELECT gmailId FROM message WHERE accountId = ? AND hasAttachment = 1
                """, arguments: [account])
            result[account] = Set(ids.map(MessageParser.safeFilename))
        }
        return result
    }

    /// Deletes the copies of every message of `accountId` whose folder is
    /// not in `keep`. A copy of a message that is still there but had no
    /// attachment flag is downloaded again when opened. Never follows a link.
    @discardableResult
    static func removeMessages(ofAccount accountId: String, keeping keep: Set<String>,
                               root: URL = defaultRoot) -> Bool {
        withAccountFolder(accountId, root: root) { accountFD in
            var ok = true
            for name in entries(of: accountFD) where !keep.contains(name) {
                if !removeEntry(named: name, in: accountFD) { ok = false }
            }
            return ok
        }
    }

    /// Runs `body` on the account's folder, opened through the root's own
    /// handle with `O_NOFOLLOW` at each step, as `removeAccount` does: a link
    /// in place of the root or the account folder is never followed. True
    /// when there is nothing to do (no root, no folder); false when either is
    /// a link or not a directory.
    private static func withAccountFolder(_ accountId: String, root: URL,
                                          _ body: (Int32) -> Bool) -> Bool {
        let rootFD = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard rootFD >= 0 else { return errno == ENOENT }
        defer { close(rootFD) }
        let accountFD = openat(rootFD, accountFolderName(accountId),
                               O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard accountFD >= 0 else { return errno == ENOENT }
        defer { close(accountFD) }
        return body(accountFD)
    }

    /// Whether a downloaded copy may still be written. A download that
    /// finishes after its account was removed must not recreate the
    /// account's folder.
    static func mayStore(accountId: String, liveAccounts: [String]) -> Bool {
        liveAccounts.contains(accountId)
    }

    /// Deletes every account folder under `root` that belongs to none of
    /// `liveAccounts`: what a removal interrupted by a quit, or a delete
    /// that failed, left behind. Never follows a link; a linked root is left
    /// alone. Returns false when anything could not be removed.
    @discardableResult
    static func removeOrphans(liveAccounts: [String], root: URL = defaultRoot) -> Bool {
        let rootFD = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard rootFD >= 0 else { return errno == ENOENT }
        defer { close(rootFD) }
        let live = Set(liveAccounts.map(accountFolderName))
        var ok = true
        for name in entries(of: rootFD) where !live.contains(name) {
            if !removeEntry(named: name, in: rootFD) { ok = false }
        }
        return ok
    }

    // MARK: - Walk

    private static func isRealDirectory(_ path: String) -> Bool {
        var info = stat()
        guard lstat(path, &info) == 0 else { return false }
        return (info.st_mode & S_IFMT) == S_IFDIR
    }

    /// Removes `name` inside the directory `parentFD`. A link or file is
    /// unlinked; a directory is emptied through its own `O_NOFOLLOW` handle
    /// and then removed.
    private static func removeEntry(named name: String, in parentFD: Int32) -> Bool {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else { return false }
        var info = stat()
        guard fstatat(parentFD, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            return errno == ENOENT
        }
        guard (info.st_mode & S_IFMT) == S_IFDIR else {
            return unlinkat(parentFD, name, 0) == 0 || errno == ENOENT
        }
        let fd = openat(parentFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        // Swapped for a link (or a file) since the stat: unlink what is
        // there now, without following it.
        guard fd >= 0 else {
            return unlinkat(parentFD, name, 0) == 0 || errno == ENOENT
        }
        var ok = true
        for child in entries(of: fd) where !removeEntry(named: child, in: fd) {
            ok = false
        }
        close(fd)
        return unlinkat(parentFD, name, AT_REMOVEDIR) == 0 && ok
    }

    /// Entry names of the directory `fd`, read through a duplicate so the
    /// caller's handle stays open for the removals.
    private static func entries(of fd: Int32) -> [String] {
        let copy = dup(fd)
        guard copy >= 0 else { return [] }
        guard let dir = fdopendir(copy) else {
            close(copy)
            return []
        }
        defer { closedir(dir) }
        var names: [String] = []
        while let entry = readdir(dir) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) {
                    String(cString: $0)
                }
            }
            if name != ".", name != ".." { names.append(name) }
        }
        return names
    }
}
