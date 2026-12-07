import Foundation

// MARK: - Wire models (subset of People API v1)

/// One person, with only the fields asked for (`PeopleClient.fields`).
struct GPerson: Decodable, Sendable {
    /// `people/{id}` or `otherContacts/{id}`.
    let resourceName: String?
    let metadata: Metadata?
    let names: [Name]?
    let emailAddresses: [Email]?
    let photos: [Photo]?
    /// Saved contacts only: the "starred" system group marks a favourite.
    let memberships: [Membership]?

    struct Metadata: Decodable, Sendable {
        let deleted: Bool?
        /// Where the person comes from; a `PROFILE` source carries the
        /// Google account id, the id Chat names the person by (`users/{id}`).
        var sources: [Source]? = nil
        struct Source: Decodable, Sendable { let type: String?; let id: String? }
    }
    struct Name: Decodable, Sendable { let displayName: String? }
    struct Email: Decodable, Sendable { let value: String? }
    struct Photo: Decodable, Sendable {
        let url: String?
        /// Google's generated placeholder, not a picture of the person.
        let `default`: Bool?
    }
    struct Membership: Decodable, Sendable {
        let contactGroupMembership: Group?
        struct Group: Decodable, Sendable { let contactGroupResourceName: String? }
    }
}

struct GPeoplePage: Decodable, Sendable {
    /// people.connections.list.
    let connections: [GPerson]?
    /// otherContacts.list.
    let otherContacts: [GPerson]?
    let nextPageToken: String?
    /// On the last page only, when asked for.
    let nextSyncToken: String?
}

/// One person as the local cache keeps it.
struct PeopleEntry: Equatable, Sendable {
    var resourceName: String
    var name: String
    /// Lowercased, valid-looking addresses; never empty.
    var addresses: [String]
    var photoURL: String?
    var starred: Bool
    /// The Google account id of a contact with a Google profile.
    var profileId: String? = nil
}

/// What one sync of one source brought back.
struct PeopleSyncOutcome: Equatable, Sendable {
    /// True when the sync started from nothing (no token, or an expired
    /// one): every row of the source not in `upserts` goes.
    var full: Bool
    var upserts: [PeopleEntry]
    /// Resource names deleted at Google, or left with no address.
    var removed: [String]
    var nextSyncToken: String?
}

/// The People API calls of the contacts sync: request building, paging,
/// the sync-token flow and the parsing. No state; logs only a response it
/// cannot decode, by field path.
enum PeopleClient {
    static let base = "https://people.googleapis.com/v1/"
    /// The API's maximum page size.
    static let pageSize = 1000
    /// 100 pages of 1000: far past Google's 25,000 saved contacts. A source
    /// that pages further is refused rather than read forever.
    static let maxPages = 100

    typealias Send = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    /// The fields asked for. `memberships` (starred) exists for saved
    /// contacts only; other contacts allow names, emailAddresses,
    /// phoneNumbers, photos and metadata.
    static func fields(_ source: ContactSource) -> String {
        switch source {
        case .saved: return "names,emailAddresses,photos,memberships,metadata"
        case .other: return "names,emailAddresses,photos,metadata"
        }
    }

    /// One page's request. Every page of a sync carries the same
    /// parameters, as the API requires with `pageToken` and `syncToken`.
    static func request(_ source: ContactSource, syncToken: String?, pageToken: String?,
                        accessToken: String) -> URLRequest {
        var components: URLComponents
        var items: [URLQueryItem]
        switch source {
        case .saved:
            components = URLComponents(string: base + "people/me/connections")!
            items = [URLQueryItem(name: "personFields", value: fields(source))]
        case .other:
            components = URLComponents(string: base + "otherContacts")!
            items = [URLQueryItem(name: "readMask", value: fields(source))]
        }
        items += [
            URLQueryItem(name: "pageSize", value: String(pageSize)),
            URLQueryItem(name: "requestSyncToken", value: "true"),
        ]
        if let syncToken { items.append(URLQueryItem(name: "syncToken", value: syncToken)) }
        if let pageToken { items.append(URLQueryItem(name: "pageToken", value: pageToken)) }
        components.setGoogleQueryItems(items)
        var request = URLRequest(url: components.url!)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        return request
    }

    /// One source, from `syncToken` (incremental) or from nothing (full).
    /// An expired token, or any other 400 on the incremental call, falls
    /// back to a full sync, once.
    static func sync(_ source: ContactSource, syncToken: String?,
                     accessToken: @Sendable () async throws -> String,
                     send: Send) async throws -> PeopleSyncOutcome {
        if let syncToken {
            do {
                return try await pages(source, syncToken: syncToken, accessToken: accessToken, send: send)
            } catch ContactsError.expiredSyncToken {
            } catch ContactsError.http(400, _) {}
        }
        return try await pages(source, syncToken: nil, accessToken: accessToken, send: send)
    }

    private static func pages(_ source: ContactSource, syncToken: String?,
                              accessToken: @Sendable () async throws -> String,
                              send: Send) async throws -> PeopleSyncOutcome {
        var outcome = PeopleSyncOutcome(full: syncToken == nil, upserts: [], removed: [], nextSyncToken: nil)
        var pageToken: String?
        for _ in 0..<maxPages {
            try Task.checkCancellation()
            let request = request(source, syncToken: syncToken, pageToken: pageToken,
                                  accessToken: try await accessToken())
            let (data, response) = try await send(request)
            let page = try decode(data, response: response)
            for person in (source == .saved ? page.connections : page.otherContacts) ?? [] {
                switch entry(person, source: source) {
                case .keep(let entry): outcome.upserts.append(entry)
                case .remove(let name): outcome.removed.append(name)
                case .skip: break
                }
            }
            guard let next = page.nextPageToken, !next.isEmpty else {
                outcome.nextSyncToken = page.nextSyncToken
                return outcome
            }
            pageToken = next
        }
        throw ContactsError.badResponse
    }

    static func decode(_ data: Data, response: URLResponse) throws -> GPeoplePage {
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        guard status == 200 else {
            throw ContactsError.classify(status: status, body: data,
                                         retryAfterHeader: http?.value(forHTTPHeaderField: "Retry-After"))
        }
        do {
            return try JSONDecoder().decode(GPeoplePage.self, from: data)
        } catch {
            // The failing case and field path only (`DiagnosticLog.describe`).
            DiagnosticLog.contactsSyncFailure(account: nil, source: "decode", error: error)
            throw ContactsError.badResponse
        }
    }

    enum Parsed: Equatable {
        case keep(PeopleEntry)
        /// Deleted at Google, or no usable address left.
        case remove(String)
        /// No resource name of this source: never stored.
        case skip
    }

    /// A person as the cache keeps it. Pure.
    static func entry(_ person: GPerson, source: ContactSource) -> Parsed {
        let prefix = source == .saved ? "people/" : "otherContacts/"
        guard let resourceName = person.resourceName, resourceName.hasPrefix(prefix),
              resourceName.count <= 200 else { return .skip }
        if person.metadata?.deleted == true { return .remove(resourceName) }
        var addresses: [String] = []
        for value in (person.emailAddresses ?? []).compactMap(\.value) {
            let address = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard address.count <= 320, address.contains("@"),
                  !address.contains(where: { $0.isWhitespace || $0.isNewline || $0 == "," || $0 == "<" }),
                  !addresses.contains(address) else { continue }
            addresses.append(address)
            if addresses.count == 20 { break }
        }
        guard !addresses.isEmpty else { return .remove(resourceName) }
        let rawName = (person.names ?? []).lazy.compactMap(\.displayName).first ?? ""
        let name = String(rawName.filter { !$0.isNewline && !($0.unicodeScalars.first?.properties.generalCategory == .control) }
            .prefix(200)).trimmingCharacters(in: .whitespaces)
        let photo = (person.photos ?? []).first { $0.default != true }?.url
            .flatMap { $0.hasPrefix("https://") && $0.count <= 2048 ? $0 : nil }
        let starred = (person.memberships ?? []).contains {
            $0.contactGroupMembership?.contactGroupResourceName == "contactGroups/starred"
        }
        let profileId = (person.metadata?.sources ?? []).first { $0.type == "PROFILE" }?.id
            .flatMap { $0.count <= 64 && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) } ? $0 : nil }
        return .keep(PeopleEntry(resourceName: resourceName,
                                 name: ContactMiner.isUsableDisplayName(name, email: addresses[0]) ? name : "",
                                 addresses: addresses, photoURL: photo, starred: starred, profileId: profileId))
    }
}
