import Foundation

/// "Insert files using Google Drive" in compose (DEC-210): the picker's
/// lists, a pasted Drive address, a file's bytes for "Attachment", its
/// thumbnail, and the access check and sharing at Send. Pure parts are
/// static and tested; nothing is logged.

/// Which files the picker lists.
enum DriveFileQuery: Equatable, Sendable {
    case recent
    /// Inside one folder ("root" is My Drive): folders first.
    case folder(String)
    case sharedWithMe
    /// Full-text search over everything the user can see.
    case search(String)
}

/// The picker's type filter (the icon at the end of its search field).
enum DriveTypeFilter: String, CaseIterable, Sendable {
    case any = "Any type", documents = "Documents", spreadsheets = "Spreadsheets",
         presentations = "Presentations", pdfs = "PDFs", images = "Photos & images"

    /// The `q` clause, or nil for any type.
    var clause: String? {
        switch self {
        case .any: return nil
        case .documents: return "mimeType='application/vnd.google-apps.document'"
        case .spreadsheets: return "mimeType='application/vnd.google-apps.spreadsheet'"
        case .presentations: return "mimeType='application/vnd.google-apps.presentation'"
        case .pdfs: return "mimeType='application/pdf'"
        case .images: return "mimeType contains 'image/'"
        }
    }
}

/// A Drive sharing permission, as permissions.list returns it.
struct DrivePermission: Decodable, Equatable, Sendable {
    /// "user", "group", "domain" or "anyone".
    let type: String
    var role: String?
    var emailAddress: String?
    var domain: String?
}

private struct DrivePermissionList: Decodable {
    let permissions: [DrivePermission]
}

/// The role Gmail's dialog gives recipients.
enum DriveShareRole: String, CaseIterable, Sendable {
    case reader, commenter, writer

    var title: String {
        switch self {
        case .reader: return "Viewer"
        case .commenter: return "Commenter"
        case .writer: return "Editor"
        }
    }
}

extension DriveClient {
    static let pickerFields = fileFields + ",thumbnailLink,modifiedTime,viewedByMeTime,size"
    /// Gmail's attachment limit: a bigger file goes as a Drive link.
    static let attachmentLimit = 25_000_000

    // MARK: Queries

    static func q(_ query: DriveFileQuery, type: DriveTypeFilter = .any) -> String {
        var clauses = ["trashed=false"]
        switch query {
        case .recent: clauses.append("mimeType!='\(DriveFile.folderMimeType)'")
        case .folder(let id): clauses.append("\(quoted(id)) in parents")
        case .sharedWithMe: clauses.append("sharedWithMe=true")
        case .search(let text): clauses.append("fullText contains \(quoted(text))")
        }
        if let clause = type.clause { clauses.append(clause) }
        return clauses.joined(separator: " and ")
    }

    static func listFilesRequest(_ query: DriveFileQuery, type: DriveTypeFilter = .any) -> URLRequest {
        var items = ["q": q(query, type: type), "spaces": "drive", "fields": "files(\(pickerFields))",
                     "pageSize": "100"]
        switch query {
        case .recent: items["orderBy"] = "recency desc"
        case .folder: items["orderBy"] = "folder,name"
        case .sharedWithMe: items["orderBy"] = "sharedWithMeTime desc"
        // Search keeps Drive's relevance order (fullText cannot be sorted).
        case .search: break
        }
        // shortcut: the first 100 files, no paging; search finds the rest.
        return URLRequest(url: url(api + "/files", items))
    }

    static func downloadRequest(id: String) -> URLRequest {
        URLRequest(url: url(api + "/files/" + pathSegment(id), ["alt": "media"]))
    }

    static func permissionsRequest(fileId: String) -> URLRequest {
        URLRequest(url: url(api + "/files/" + pathSegment(fileId) + "/permissions", [
            "fields": "permissions(type,role,emailAddress,domain)", "supportsAllDrives": "true",
        ]))
    }

    /// permissions.create for one person, without Google's own e-mail:
    /// the message is the notification.
    static func shareRequest(fileId: String, email: String, role: DriveShareRole) -> URLRequest {
        var request = URLRequest(url: url(api + "/files/" + pathSegment(fileId) + "/permissions", [
            "sendNotificationEmail": "false", "supportsAllDrives": "true", "fields": "id",
        ]))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(
            withJSONObject: ["type": "user", "role": role.rawValue, "emailAddress": email],
            options: [.sortedKeys])
        return request
    }

    /// The file id in a pasted Drive or Docs address, or nil. Only Google's
    /// own hosts; the id is letters, digits, `-` and `_`.
    static func fileId(fromURL text: String) -> String? {
        guard let comps = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              comps.scheme == "https", let host = comps.host?.lowercased(),
              ["drive.google.com", "docs.google.com"].contains(host) else { return nil }
        let parts = comps.path.split(separator: "/").map(String.init)
        var id: String?
        if let d = parts.firstIndex(of: "d"), d + 1 < parts.count { id = parts[d + 1] }
        if id == nil, let f = parts.firstIndex(of: "folders"), f + 1 < parts.count { id = parts[f + 1] }
        if id == nil { id = comps.queryItems?.first { $0.name == "id" }?.value }
        guard let id, !id.isEmpty, id.count <= 200,
              id.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) && $0.isASCII
                  || $0 == "-" || $0 == "_" }) else { return nil }
        return id
    }

    /// A thumbnail address the token may go to: https on a Google host.
    static func thumbnailURL(_ link: String?) -> URL? {
        guard let link, let url = URL(string: link), url.scheme == "https",
              let host = url.host?.lowercased() else { return nil }
        return host == "drive.google.com" || host.hasSuffix(".googleusercontent.com") ? url : nil
    }

    // MARK: Body links

    /// The Drive files a message body links to, inserted or pasted, once
    /// each in order. Send checks their sharing (Gmail does).
    static func fileIds(inBody body: String) -> [String] {
        let pattern = #"https://(?:drive|docs)\.google\.com/[^\s<>()\[\]"]+"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        var seen = Set<String>()
        return regex.matches(in: body, range: NSRange(body.startIndex..., in: body)).compactMap {
            Range($0.range, in: body).flatMap { fileId(fromURL: String(body[$0])) }
        }.filter { seen.insert($0).inserted }
    }

    /// The body with a link to each file at the caret, one per line (the
    /// markdown link the composer sends as an `<a>`), and the caret after them.
    static func insertingLinks(_ files: [DriveFile], into body: String,
                               atUTF16 caret: Int) -> (body: String, caret: Int) {
        let ns = body as NSString
        let at = max(0, min(caret, ns.length))
        var text = at > 0 && ns.character(at: at - 1) != 0x0A ? "\n" : ""
        for file in files {
            guard let link = file.webViewLink,
                  let markdown = ComposeLinks.applyLink(in: "", selection: "".startIndex..<"".endIndex,
                                                        text: file.name.replacingOccurrences(of: "[", with: ""),
                                                        url: link) else { continue }
            text += markdown + "\n"
        }
        return (ns.replacingCharacters(in: NSRange(location: at, length: 0), with: text),
                at + (text as NSString).length)
    }

    // MARK: Access

    /// The recipients a file's permissions do not reach: anyone-with-link
    /// reaches all, a domain permission its domain, a user or group
    /// permission its address. Group members cannot be seen, so a group's
    /// member counts as without access (Gmail asks too).
    static func recipientsWithoutAccess(_ recipients: [String], permissions: [DrivePermission]) -> [String] {
        if permissions.contains(where: { $0.type == "anyone" }) { return [] }
        let addresses = Set(permissions.compactMap { $0.emailAddress?.lowercased() })
        let domains = Set(permissions.filter { $0.type == "domain" }.compactMap { $0.domain?.lowercased() })
        return recipients.filter { recipient in
            let address = recipient.lowercased()
            let domain = address.split(separator: "@").last.map(String.init) ?? ""
            return !addresses.contains(address) && !domains.contains(domain)
        }
    }

    // MARK: Calls

    func listFiles(_ query: DriveFileQuery, type: DriveTypeFilter = .any) async throws -> [DriveFile] {
        try decode(DriveFileList.self, try await send(Self.listFilesRequest(query, type: type))).files
    }

    func pickerFile(id: String) async throws -> DriveFile {
        let request = URLRequest(url: Self.url(Self.api + "/files/" + Self.pathSegment(id),
                                               ["fields": Self.pickerFields, "supportsAllDrives": "true"]))
        return try decode(DriveFile.self, try await send(request))
    }

    func download(id: String) async throws -> Data {
        try await send(Self.downloadRequest(id: id))
    }

    /// A thumbnail's bytes, or nil when its address is not Google's or it
    /// fails (the card shows the type icon instead).
    func thumbnail(_ link: String?) async -> Data? {
        guard let url = Self.thumbnailURL(link), let data = try? await send(URLRequest(url: url)),
              data.count <= 2_000_000 else { return nil }
        return data
    }

    func permissions(fileId: String) async throws -> [DrivePermission] {
        try decode(DrivePermissionList.self, try await send(Self.permissionsRequest(fileId: fileId))).permissions
    }

    func share(fileId: String, email: String, role: DriveShareRole) async throws {
        _ = try await send(Self.shareRequest(fileId: fileId, email: email, role: role))
    }
}

/// The Recent tab's day groups: "Today", "Yesterday", then coarser ones.
enum DriveRecency {
    static func group(_ date: Date?, now: Date, calendar: Calendar = .current) -> String {
        guard let date else { return "Older" }
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) { return "Yesterday" }
        if calendar.isDate(date, equalTo: now, toGranularity: .weekOfYear) { return "Earlier this week" }
        if calendar.isDate(date, equalTo: now, toGranularity: .month) { return "Earlier this month" }
        if calendar.isDate(date, equalTo: now, toGranularity: .year) { return "Earlier this year" }
        return "Older"
    }

    /// Drive's RFC 3339 times.
    static func date(_ text: String?) -> Date? {
        guard let text else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: text) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: text)
    }

    /// Files in order, split into consecutive groups.
    static func sections(_ files: [DriveFile], now: Date,
                         calendar: Calendar = .current) -> [(title: String, files: [DriveFile])] {
        var out: [(title: String, files: [DriveFile])] = []
        for file in files {
            let title = group(date(file.viewedByMeTime ?? file.modifiedTime), now: now, calendar: calendar)
            if out.last?.title == title { out[out.count - 1].files.append(file) } else { out.append((title, [file])) }
        }
        return out
    }
}
