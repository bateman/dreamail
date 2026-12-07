import Foundation
import GRDB
import Security

/// Fictional Google contacts for the demo inbox (`DREAMAIL_DEMO=1`), served
/// by a fake transport behind the real `ContactsIntegration`, `PeopleClient`
/// and cache, in an in-memory database of its own: the demo never touches
/// the app's database, the Keychain or the network. `example.com` names
/// only.
enum ContactsDemo {
    static let saved: [(id: String, name: String, email: String, starred: Bool)] = [
        ("c1", "Sam Saved", "sam.saved@example.com", true),
        ("c2", "Robin Contact", "robin.contact@example.com", false),
        ("c3", "Sam Taylor", "sam@example.com", false),
        ("c4", "Dee Example", "dee@example.com", false),
    ]
    /// Who has a photo (DEC-161), by id, drawn here and served by
    /// `photoTransport`; Robin and the others show initials. Dee's Google
    /// profile is Chat's `users/demoDee`, who has no Chat photo: hers comes
    /// from Contacts.
    static let photos: [String: (CGFloat, CGFloat, CGFloat)] = [
        "c1": (0.20, 0.60, 0.30), "c3": (0.80, 0.45, 0.10), "c4": (0.55, 0.35, 0.20), "o1": (0.30, 0.45, 0.80),
    ]
    static let profiles = ["c4": "demoDee"]
    static let photoHost = "https://lh3.googleusercontent.com/demo-contact-"

    /// The demo's photo host, in memory: never the network.
    static let photoTransport = AccountPhotoTransport { request, _ in
        guard let url = request.url, url.absoluteString.hasPrefix(photoHost),
              let color = photos[String(url.absoluteString.dropFirst(photoHost.count))],
              let png = ChatDemo.portrait(color) else {
            return (Data(), HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!)
        }
        return (png, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                     headerFields: ["Content-Type": "image/png"])!)
    }
    static let other: [(id: String, name: String, email: String)] = [
        ("o1", "Olive Other", "olive.other@example.com"),
        ("o2", "", "noreply.other@example.com"),
    ]

    @MainActor static let integration: ContactsIntegration = makeIntegration()

    @MainActor static func makeIntegration() -> ContactsIntegration {
        // Should the in-memory database fail, the demo has no contacts: the
        // app's (demo) database has no connected account, so nothing syncs.
        let queue = try? demoDatabase()
        return ContactsIntegration(dependencies: .init(
            database: {
                if let queue { return queue }
                return AppDatabase.shared.dbPool
            },
            steps: .init(authorize: { _, _ in throw ContactsError.notGranted },
                         signedInEmail: { _ in throw ContactsError.notGranted },
                         saveRefreshToken: { _, _ in throw ContactsError.notGranted }),
            send: { try reply($0) },
            readRefreshToken: { _ in .value("demo") },
            refresh: { _ in ("demo", 3_600) },
            deleteRefreshToken: { _ in errSecSuccess },
            photoTransport: photoTransport))
    }

    /// The schema in memory, with the demo account connected.
    private static func demoDatabase() throws -> DatabaseQueue {
        let queue = try DatabaseQueue()
        try AppDatabase.migrator.migrate(queue)
        try queue.write { db in
            try Account(id: DemoSeed.account, displayName: DemoSeed.account, historyId: nil,
                        lastSyncAt: nil, senderName: "").insert(db)
            try ContactsStore.connect(db, accountId: DemoSeed.account,
                                      grant: ContactsGrant(scopes: Set(ContactsScope.consent)))
        }
        return queue
    }

    /// One page per source, with a sync token; anything else is a 404.
    /// `DREAMAIL_DEMO_CONTACTS_ERROR=1` answers as a project without the
    /// People API, for the failure's UI test and screenshots.
    static func reply(_ request: URLRequest) throws -> (Data, URLResponse) {
        guard let url = request.url else { throw ContactsError.badResponse }
        if ProcessInfo.processInfo.environment["DREAMAIL_DEMO_CONTACTS_ERROR"] == "1" {
            let body = Data(#"{"error":{"code":403,"status":"PERMISSION_DENIED","details":[{"reason":"SERVICE_DISABLED"}]}}"#.utf8)
            return (body, HTTPURLResponse(url: url, statusCode: 403, httpVersion: nil, headerFields: nil)!)
        }
        let people: [[String: Any]]
        let key: String
        if url.path.hasSuffix("/people/me/connections") {
            key = "connections"
            people = saved.map { person(id: $0.id, resource: "people/\($0.id)", name: $0.name, email: $0.email,
                                        starred: $0.starred) }
        } else if url.path.hasSuffix("/otherContacts") {
            key = "otherContacts"
            people = other.map { person(id: $0.id, resource: "otherContacts/\($0.id)", name: $0.name,
                                        email: $0.email, starred: false) }
        } else {
            return (Data(), HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!)
        }
        let body = try JSONSerialization.data(withJSONObject: [key: people, "nextSyncToken": "demo"])
        return (body, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }

    private static func person(id: String, resource: String, name: String, email: String,
                               starred: Bool) -> [String: Any] {
        var person: [String: Any] = ["resourceName": resource, "emailAddresses": [["value": email]]]
        if photos[id] != nil { person["photos"] = [["url": photoHost + id]] }
        if let profile = profiles[id] { person["metadata"] = ["sources": [["type": "PROFILE", "id": profile]]] }
        if !name.isEmpty { person["names"] = [["displayName": name]] }
        if starred {
            person["memberships"] = [["contactGroupMembership": ["contactGroupResourceName": "contactGroups/starred"]]]
        }
        return person
    }
}
