import Foundation

// MARK: - Errors

enum DriveError: LocalizedError, Equatable {
    /// No Drive permission saved, Google withdrew it, or the token lacks
    /// the scope: the UI asks for the permission (never a silent failure).
    case notGranted
    /// The browser consented for another Google account.
    case wrongAccount
    /// Google did not say which account consented (network, 5xx).
    case accountUnchecked
    /// The app's Google Cloud project has the Drive API switched off.
    case apiNotEnabled
    /// The user's Drive storage is full.
    case storageFull
    /// The user cannot change this file or folder.
    case noFileAccess
    /// Any other HTTP failure: the status and Google's reason token, never
    /// the body (it can repeat file names).
    case http(Int, reason: String?)
    case badResponse

    var errorDescription: String? {
        switch self {
        case .notGranted:
            return "DreaMail isn’t allowed to use Google Drive for this account."
        case .wrongAccount:
            return "Google recorded the permission for a different Google account, not this one. "
                + "Try again and choose this account in the browser."
        case .accountUnchecked:
            return "Google didn’t confirm which account gave the permission. Try again."
        case .apiNotEnabled:
            return "Google Drive API is not enabled for this app’s Google Cloud project."
        case .storageFull:
            return "Your Google Drive storage is full."
        case .noFileAccess:
            return "You don’t have permission to change this item in Google Drive."
        case .http(let code, let reason):
            return "Google Drive error \(code)" + (reason.map { " (\($0))" } ?? "")
        case .badResponse:
            return "Google Drive sent a response DreaMail could not read."
        }
    }

    /// Maps a non-2xx response. Pure, for the hostless tests.
    static func classify(status: Int, body: Data) -> DriveError {
        let reason = CalendarError.reason(in: body)
        switch (status, reason) {
        case (401, _): return .notGranted
        case (403, let r?) where ["insufficientPermissions", "ACCESS_TOKEN_SCOPE_INSUFFICIENT"].contains(r):
            return .notGranted
        case (403, let r?) where CalendarError.apiNotEnabledReasons.contains(r): return .apiNotEnabled
        case (403, "storageQuotaExceeded"?): return .storageFull
        case (403, "insufficientFilePermissions"?), (404, _): return .noFileAccess
        default: return .http(status, reason: reason)
        }
    }
}

// MARK: - Wire model

/// The subset of a Drive `File` resource DreaMail reads.
struct DriveFile: Decodable, Equatable, Hashable, Sendable, Identifiable {
    let id: String
    let name: String
    var mimeType: String?
    var parents: [String]?
    var webViewLink: String?
    /// A folder's colour, `#rrggbb`, when the user set one.
    var folderColorRgb: String?
    /// The compose picker's fields (`DriveClient.pickerFields`).
    var thumbnailLink: String?
    var modifiedTime: String?
    var viewedByMeTime: String?
    /// Bytes, as a decimal string; none for Google's own types.
    var size: String?

    static let folderMimeType = "application/vnd.google-apps.folder"
    var isFolder: Bool { mimeType == Self.folderMimeType }

    /// Docs, Sheets, Slides and the like: no bytes of their own, so
    /// they go into a message as a Drive link only (Gmail).
    var isGoogleType: Bool { mimeType?.hasPrefix("application/vnd.google-apps.") == true }

    var byteCount: Int? { size.flatMap { Int($0) } }
}

struct DriveFileList: Decodable {
    let files: [DriveFile]
}

/// Which folders the Move sheet lists.
enum DriveFolderQuery: Equatable, Sendable {
    /// Gmail's "Suggested": the folders used most recently.
    case suggested
    case starred
    /// The folders directly inside one folder ("root" is My Drive).
    case children(of: String)
    /// Folders whose name contains the text, anywhere.
    case named(String)
}

// MARK: - Client

/// Follows a redirect only to https on the same host: URLSession would
/// otherwise carry the `Authorization` header to the new host. A refused
/// redirect returns the 3xx answer, which the client treats as a failure.
final class DriveRedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {
    static let shared = DriveRedirectGuard()

    static func allows(_ url: URL?, from original: URL?) -> Bool {
        url?.scheme == "https" && url?.host != nil && url?.host == original?.host && url?.user == nil
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(Self.allows(request.url, from: task.originalRequest?.url) ? request : nil)
    }
}

/// Drive API v3 over the shared ephemeral Google session (no new
/// dependency). The request builders are static and pure so the hostless
/// tests check them without a network; `send` adds the token and maps
/// errors. Nothing is logged: file names stay on screen.
struct DriveClient: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    static let api = "https://www.googleapis.com/drive/v3"
    static let upload = "https://www.googleapis.com/upload/drive/v3/files"
    /// Up to this size a file goes in one multipart request; above it, a
    /// resumable session (Google's advice: 5 MB).
    static let multipartLimit = 5 * 1024 * 1024
    static let fileFields = "id,name,mimeType,parents,webViewLink,folderColorRgb"

    let tokens: DriveTokenSource
    var transport: Transport = { try await GoogleHTTP.session.data(for: $0, delegate: DriveRedirectGuard.shared) }

    // MARK: Query building

    /// A string literal for a Drive `q`: backslashes and single quotes
    /// escaped, in quotes. Every user or server string goes through it.
    static func quoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'") + "'"
    }

    static func q(_ query: DriveFolderQuery) -> String {
        let folders = "mimeType='\(DriveFile.folderMimeType)' and trashed=false"
        switch query {
        case .suggested: return folders
        case .starred: return folders + " and starred=true"
        case .children(let parent): return folders + " and \(quoted(parent)) in parents"
        case .named(let text): return folders + " and name contains \(quoted(text))"
        }
    }

    static func orderBy(_ query: DriveFolderQuery) -> String {
        if case .suggested = query { return "recency desc" }
        return "folder,name"
    }

    /// A Drive id as one path segment: anything but letters, digits, `-`
    /// and `_` is encoded, so an id can never add a path or a query.
    static func pathSegment(_ id: String) -> String {
        id.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn:
            "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")) ?? ""
    }

    static func url(_ base: String, _ items: [String: String]) -> URL {
        var comps = URLComponents(string: base)!
        comps.setGoogleQueryItems(items.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) })
        return comps.url!
    }

    /// A MIME type safe for a header line: `type/subtype` of token
    /// characters only, else `application/octet-stream`. The sender of the
    /// mail chose it, so it must not inject a header or a part; Google's own
    /// types (which would ask Drive to convert) are refused too.
    static func safeContentType(_ raw: String) -> String {
        let fallback = "application/octet-stream"
        let token = CharacterSet(charactersIn:
            "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789!#$&^_.+-")
        let parts = raw.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, raw.count <= 127,
              parts.allSatisfy({ !$0.isEmpty && $0.unicodeScalars.allSatisfy(token.contains) }),
              !raw.lowercased().hasPrefix("application/vnd.google-apps")
        else { return fallback }
        return raw
    }

    /// A folder in Drive on the web, for the right account.
    static func webFolderURL(id: String, accountId: String) -> URL? {
        URL(string: "https://drive.google.com/drive/folders/\(pathSegment(id))?authuser="
            + GmailWebLinks.encodeAuthUser(accountId))
    }

    // MARK: Request building

    static func listFoldersRequest(_ query: DriveFolderQuery) -> URLRequest {
        // shortcut: one page of up to 1000 folders, no paging; search narrows a bigger Drive.
        URLRequest(url: url(api + "/files", [
            "q": q(query), "orderBy": orderBy(query), "spaces": "drive",
            "pageSize": query == .suggested ? "20" : "1000",
            "fields": "files(\(fileFields))",
        ]))
    }

    static func getRequest(id: String) -> URLRequest {
        URLRequest(url: url(api + "/files/" + pathSegment(id), ["fields": fileFields]))
    }

    /// files.update: one parent added, the old ones removed.
    static func moveRequest(fileId: String, to folderId: String, from parents: [String]) -> URLRequest {
        var request = URLRequest(url: url(api + "/files/" + pathSegment(fileId), [
            "addParents": folderId, "removeParents": parents.joined(separator: ","),
            "fields": fileFields,
        ]))
        request.httpMethod = "PATCH"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("{}".utf8)
        return request
    }

    static func metadata(name: String, parent: String?) -> Data {
        var object: [String: Any] = ["name": name]
        if let parent { object["parents"] = [parent] }
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
    }

    /// One request carrying the metadata and the bytes (≤ `multipartLimit`).
    static func multipartRequest(name: String, mimeType: String, data: Data, parent: String?,
                                 boundary: String = "dreamail-" + UUID().uuidString) -> URLRequest {
        var request = URLRequest(url: url(upload, ["uploadType": "multipart", "fields": fileFields]))
        request.httpMethod = "POST"
        request.setValue("multipart/related; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var body = Data("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".utf8)
        body += metadata(name: name, parent: parent)
        body += Data("\r\n--\(boundary)\r\nContent-Type: \(safeContentType(mimeType))\r\n\r\n".utf8)
        body += data
        body += Data("\r\n--\(boundary)--\r\n".utf8)
        request.httpBody = body
        return request
    }

    /// Opens a resumable session; its `Location` is where the bytes go.
    static func resumableStartRequest(name: String, mimeType: String, size: Int, parent: String?) -> URLRequest {
        var request = URLRequest(url: url(upload, ["uploadType": "resumable", "fields": fileFields]))
        request.httpMethod = "POST"
        request.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.setValue(safeContentType(mimeType), forHTTPHeaderField: "X-Upload-Content-Type")
        request.setValue(String(size), forHTTPHeaderField: "X-Upload-Content-Length")
        request.httpBody = metadata(name: name, parent: parent)
        return request
    }

    /// The session address Google answered, only on Google's upload host:
    /// the bytes and the token go nowhere else.
    static func sessionURL(_ location: String?) -> URL? {
        guard let location, let url = URL(string: location), url.scheme == "https",
              url.host == "www.googleapis.com", url.path.hasPrefix("/upload/drive/") else { return nil }
        return url
    }

    // MARK: Calls

    func listFolders(_ query: DriveFolderQuery) async throws -> [DriveFile] {
        try decode(DriveFileList.self, try await send(Self.listFoldersRequest(query))).files
    }

    func file(id: String) async throws -> DriveFile {
        try decode(DriveFile.self, try await send(Self.getRequest(id: id)))
    }

    /// Uploads into My Drive (or `parent`).
    func upload(name: String, mimeType: String, data: Data, parent: String? = nil) async throws -> DriveFile {
        if data.count <= Self.multipartLimit {
            return try decode(DriveFile.self, try await send(
                Self.multipartRequest(name: name, mimeType: mimeType, data: data, parent: parent)))
        }
        let start = Self.resumableStartRequest(name: name, mimeType: mimeType, size: data.count, parent: parent)
        let (_, response) = try await sendForResponse(start)
        guard let session = Self.sessionURL(response.value(forHTTPHeaderField: "Location")) else {
            throw DriveError.badResponse
        }
        // shortcut: the bytes go in one PUT; a broken connection starts the upload over.
        var put = URLRequest(url: session)
        put.httpMethod = "PUT"
        put.setValue(Self.safeContentType(mimeType), forHTTPHeaderField: "Content-Type")
        put.httpBody = data
        return try decode(DriveFile.self, try await send(put))
    }

    /// Moves a file out of its current folders into `folderId`.
    func move(_ file: DriveFile, to folderId: String) async throws -> DriveFile {
        var parents = file.parents
        if parents == nil { parents = try await self.file(id: file.id).parents }
        // Already there: nothing to remove, so the file never loses its folder.
        if parents?.contains(folderId) == true { return file }
        return try decode(DriveFile.self, try await send(
            Self.moveRequest(fileId: file.id, to: folderId, from: parents ?? [])))
    }

    /// "My Drive › A › B" for a folder: its parents walked up to the top
    /// (at most 20 levels; a folder shared with the user stops where it
    /// can no longer see a parent).
    func path(of folder: DriveFile) async throws -> [String] {
        var names = [folder.name]
        var next = folder.parents?.first
        for _ in 0..<20 {
            guard let id = next, let parent = try? await file(id: id) else { break }
            names.insert(parent.name, at: 0)
            next = parent.parents?.first
        }
        return names
    }

    // MARK: Sending

    func send(_ request: URLRequest) async throws -> Data {
        try await sendForResponse(request).0
    }

    private func sendForResponse(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var retried = false
        while true {
            var authorized = request
            authorized.setValue("Bearer \(try await tokens.token())", forHTTPHeaderField: "Authorization")
            let (data, response) = try await transport(authorized)
            guard let http = response as? HTTPURLResponse else { throw DriveError.badResponse }
            if (200..<300).contains(http.statusCode) { return (data, http) }
            if http.statusCode == 401, !retried {
                await tokens.expire()
                retried = true
                continue
            }
            throw DriveError.classify(status: http.statusCode, body: data)
        }
    }

    func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) } catch { throw DriveError.badResponse }
    }
}
