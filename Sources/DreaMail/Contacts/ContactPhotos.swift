import AppKit
import Foundation
import GRDB
import Observation

// Contacts' Google photos (DEC-161): the photo URL the People API gives
// each contact, fetched only when the person is on screen (Contacts panel,
// mail conversation, Chat), through the account photo's fetcher
// (allowlisted Google hosts, no token, no cookies, size limits), and kept
// downscaled in the encrypted database. A row cascades with its contact,
// so a disconnect, a full sync and the account's removal delete it.
// Nothing here is logged or read by the search index, Ask AI or MCP.

/// One contact's photo (v99).
struct ContactPhotoRecord: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    static let databaseTableName = "contactPhoto"
    var accountId: String
    var resourceName: String
    /// The contact's photo URL this attempt fetched.
    var url: String
    /// PNG; nil before the first attempt that worked.
    var imageData: Data?
    /// Last attempt that finished.
    var fetchedAt: Date
    var lastAttemptFailed = false
}

/// A cached contact with an allowlisted photo URL, and its stored photo.
struct ContactPhotoSource: Equatable, Sendable {
    var accountId: String
    var resourceName: String
    var source: ContactSource
    var addresses: [String]
    var profileId: String?
    var url: String
    var stored: ContactPhotoRecord?

    var key: String { accountId + "|" + resourceName }

    /// Never fetched, a new URL, or the 24 h refresh (an hour after a
    /// failure with none stored), as the account photo.
    func isDue(now: Date) -> Bool {
        guard let stored, stored.url == url else { return true }
        return AccountPhotoPolicy.isDue(fetchedAt: stored.fetchedAt, failed: stored.lastAttemptFailed,
                                        hasImage: stored.imageData != nil, now: now)
    }
}

enum ContactPhotoStore {
    /// Photos kept in all: the most recently fetched stay.
    static let maxStored = 1000

    /// v99: `contact.profileId` and the photo table.
    static func migrate(_ db: Database) throws {
        try db.alter(table: ContactRecord.databaseTableName) { t in
            t.add(column: "profileId", .text)
        }
        try db.create(table: ContactPhotoRecord.databaseTableName) { t in
            t.column("accountId", .text).notNull()
            t.column("resourceName", .text).notNull()
            t.column("url", .text).notNull()
            t.column("fetchedAt", .datetime).notNull()
            t.column("lastAttemptFailed", .boolean).notNull().defaults(to: false)
            // Last: the small columns stay in the row's own page.
            t.column("imageData", .blob)
            t.primaryKey(["accountId", "resourceName"])
            t.foreignKey(["accountId", "resourceName"], references: ContactRecord.databaseTableName,
                         onDelete: .cascade)
        }
    }

    /// Every contact with an allowlisted photo URL, with its stored photo.
    static func sources(_ db: Database) throws -> [ContactPhotoSource] {
        var stored: [String: ContactPhotoRecord] = [:]
        for row in try ContactPhotoRecord.fetchAll(db) { stored[row.accountId + "|" + row.resourceName] = row }
        return try ContactRecord.filter(Column("photoURL") != nil).fetchAll(db).compactMap { row in
            guard let url = row.photoURL, AccountPhotoPolicy.validatedURL(url) != nil else { return nil }
            return ContactPhotoSource(accountId: row.accountId, resourceName: row.resourceName, source: row.source,
                                      addresses: row.addresses.split(separator: "\n").map(String.init),
                                      profileId: row.profileId, url: url,
                                      stored: stored[row.accountId + "|" + row.resourceName])
        }
    }

    /// One attempt's result, kept only while the contact still has `url`
    /// (nil otherwise: removed, disconnected, a new photo meanwhile). A
    /// failure keeps the photo already stored. Then the oldest go past
    /// `maxStored`.
    @discardableResult
    static func save(_ db: Database, accountId: String, resourceName: String, url: String,
                     image: Data?, at: Date, maxStored: Int = maxStored) throws -> ContactPhotoRecord? {
        guard try ContactRecord.filter(Column("accountId") == accountId && Column("resourceName") == resourceName
                                       && Column("photoURL") == url).fetchCount(db) > 0 else { return nil }
        let previous = try ContactPhotoRecord.fetchOne(db, key: ["accountId": accountId, "resourceName": resourceName])
        let record = ContactPhotoRecord(accountId: accountId, resourceName: resourceName, url: url,
                                        imageData: image ?? previous?.imageData, fetchedAt: at,
                                        lastAttemptFailed: image == nil)
        try record.save(db)
        try db.execute(sql: """
            DELETE FROM contactPhoto WHERE rowid NOT IN (
                SELECT rowid FROM contactPhoto ORDER BY fetchedAt DESC, rowid DESC LIMIT ?)
            """, arguments: [maxStored])
        return record
    }
}

/// The photos on screen: looked up by address (mail, Contacts panel) or by
/// Chat user, fetched lazily for the people asked for, a few at a time.
@MainActor
@Observable
final class ContactPhotos {
    /// Fetches running at once.
    static let maxConcurrent = 4
    /// Waiting fetches; past it the oldest request is dropped (scrolled
    /// away), and asked again when shown again.
    static let maxQueued = 100
    /// Drawn at 32 pt at most (Chat): 64 retina pixels.
    static let pixels = 64

    private(set) var images: [String: NSImage] = [:]
    @ObservationIgnored private var sources: [String: ContactPhotoSource] = [:]
    @ObservationIgnored private var byEmail: [String: String] = [:]
    @ObservationIgnored private var byProfile: [String: String] = [:]
    @ObservationIgnored private(set) var queue: [String] = []
    @ObservationIgnored private(set) var inFlight: Set<String> = []

    @ObservationIgnored let database: @MainActor () -> any DatabaseWriter
    @ObservationIgnored let transport: AccountPhotoTransport
    @ObservationIgnored let now: @MainActor () -> Date

    init(database: @escaping @MainActor () -> any DatabaseWriter, transport: AccountPhotoTransport,
         now: @escaping @MainActor () -> Date) {
        self.database = database
        self.transport = transport
        self.now = now
    }

    /// The photo of the contact with this address; nil: initials. Asks for
    /// a fetch when due.
    func photo(email: String?) -> NSImage? {
        guard let email, let key = byEmail[Self.normalized(email)] else { return nil }
        return shown(key)
    }

    /// The photo of Chat's `users/{id}`: the contact whose Google profile
    /// has that id (the Chat API gives no address).
    func photo(chatUser: String?) -> NSImage? {
        guard let user = chatUser, user.hasPrefix("users/"),
              let key = byProfile[String(user.dropFirst("users/".count))] else { return nil }
        return shown(key)
    }

    /// Lowercased and trimmed; a Gmail address without dots and `+tag`, on
    /// `gmail.com` (Gmail delivers all of them to the same inbox).
    nonisolated static func normalized(_ email: String) -> String {
        let lower = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let at = lower.lastIndex(of: "@") else { return lower }
        let domain = lower[lower.index(after: at)...]
        guard domain == "gmail.com" || domain == "googlemail.com" else { return lower }
        let local = lower[..<at].prefix { $0 != "+" }.filter { $0 != "." }
        return local + "@gmail.com"
    }

    /// The cache's contacts with a photo (`ContactsIntegration.reload`).
    /// Saved contacts win an address or id two contacts share.
    func load(_ list: [ContactPhotoSource]) {
        var sources: [String: ContactPhotoSource] = [:]
        var byEmail: [String: String] = [:]
        var byProfile: [String: String] = [:]
        for source in list.sorted(by: { ($0.source == .saved ? 0 : 1) < ($1.source == .saved ? 0 : 1) }) {
            sources[source.key] = source
            for address in source.addresses where byEmail[Self.normalized(address)] == nil {
                byEmail[Self.normalized(address)] = source.key
            }
            if let id = source.profileId, byProfile[id] == nil { byProfile[id] = source.key }
        }
        self.sources = sources
        self.byEmail = byEmail
        self.byProfile = byProfile
        queue.removeAll { sources[$0] == nil }
        var kept = images.filter { sources[$0.key]?.stored?.imageData != nil }
        for source in list where kept[source.key] == nil {
            if let data = source.stored?.imageData, let image = NSImage(data: data) { kept[source.key] = image }
        }
        if Set(kept.keys) != Set(images.keys) { images = kept }
    }

    private func shown(_ key: String) -> NSImage? {
        request(key)
        return images[key]
    }

    /// Queues a due photo; read from view bodies, so the fetch starts in a
    /// task of its own and nothing observed changes here.
    private func request(_ key: String) {
        guard let source = sources[key], !inFlight.contains(key), !queue.contains(key),
              source.isDue(now: now()) else { return }
        if queue.count >= Self.maxQueued { queue.removeFirst() }
        queue.append(key)
        Task { self.pump() }
    }

    /// Starts waiting fetches, the most recently asked first.
    private func pump() {
        while inFlight.count < Self.maxConcurrent, let key = queue.popLast() {
            // Stored only once allowlisted; checked again before any request.
            guard let source = sources[key], let url = AccountPhotoPolicy.validatedURL(source.url) else { continue }
            inFlight.insert(key)
            let transport = transport
            Task {
                let image = try? await AccountPhotoFetcher.fetch(url, transport: transport,
                                                                maxPixelSize: Self.pixels)
                await finish(source, image: image)
            }
        }
    }

    private func finish(_ source: ContactPhotoSource, image: Data?) async {
        defer {
            inFlight.remove(source.key)
            pump()
        }
        let at = now()
        let record = try? await database().write {
            try ContactPhotoStore.save($0, accountId: source.accountId, resourceName: source.resourceName,
                                       url: source.url, image: image, at: at)
        }
        // Gone or changed meanwhile (disconnect, removal, a new photo).
        guard let current = sources[source.key], current.url == source.url else { return }
        // Not saved: no new attempt before the failure retry, all the same.
        sources[source.key]?.stored = record ?? ContactPhotoRecord(
            accountId: source.accountId, resourceName: source.resourceName, url: source.url,
            imageData: current.stored?.imageData, fetchedAt: at, lastAttemptFailed: true)
        if image != nil, let data = record?.imageData, let shown = NSImage(data: data) {
            images[source.key] = shown
        }
    }
}
