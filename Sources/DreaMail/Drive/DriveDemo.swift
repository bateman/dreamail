import Foundation
import os

/// A small fake Google Drive for the demo inbox and the UI tests
/// (`DREAMAIL_DEMO=1`): the real `DriveClient` over a transport that
/// answers in memory. Never the network, never the Keychain. Invented
/// folder names only.
final class DriveDemo: @unchecked Sendable {
    static let rootId = "demoRoot"
    static let shared = DriveDemo()

    private struct State {
        var items: [String: DriveFile]
        var starred: Set<String>
        /// Order of use, most recent last (Gmail's "Suggested").
        var recent: [String]
        var uploads: [String: Data] = [:]
        var next = 1
        /// Compose's picker (DEC-210): who can open each file.
        var permissions: [String: [[String: String]]] = [:]
        var sharedWithMe: Set<String> = []
    }

    private let state: OSAllocatedUnfairLock<State>

    init() {
        func folder(_ id: String, _ name: String, in parent: String?, color: String? = nil) -> DriveFile {
            DriveFile(id: id, name: name, mimeType: DriveFile.folderMimeType,
                      parents: parent.map { [$0] }, webViewLink: nil, folderColorRgb: color)
        }
        let all = [
            folder(Self.rootId, "My Drive", in: nil),
            folder("demoProjects", "Projects", in: Self.rootId, color: "#4986e7"),
            folder("demoProjects2026", "2026", in: "demoProjects"),
            folder("demoReceipts", "Receipts", in: Self.rootId),
            folder("demoTravel", "Travel", in: Self.rootId, color: "#16a765"),
            folder("demoNotes", "Shared notes", in: Self.rootId),
        ]
        let now = Date()
        func file(_ id: String, _ name: String, _ mime: String, in parent: String, daysAgo: Double,
                  size: Int? = nil) -> DriveFile {
            let stamp = ISO8601DateFormatter().string(from: now.addingTimeInterval(-daysAgo * 86_400))
            return DriveFile(id: id, name: name, mimeType: mime, parents: [parent],
                             webViewLink: "https://drive.google.com/file/d/\(id)/view",
                             modifiedTime: stamp, viewedByMeTime: stamp, size: size.map(String.init))
        }
        let files = [
            file("demoBudget", "Budget 2026", "application/vnd.google-apps.spreadsheet",
                 in: "demoProjects", daysAgo: 0),
            file("demoTripPlan", "Trip plan", "application/vnd.google-apps.document", in: "demoTravel", daysAgo: 0),
            file("demoKickoff", "Kickoff slides", "application/vnd.google-apps.presentation",
                 in: Self.rootId, daysAgo: 1),
            file("demoFloorPlan", "Floor plan.pdf", "application/pdf", in: Self.rootId, daysAgo: 3, size: 48_213),
            file("demoTeamPhoto", "Team photo.jpg", "image/jpeg", in: Self.rootId, daysAgo: 40, size: 812_400),
            file("demoReadingList", "Reading list", "application/vnd.google-apps.document",
                 in: "demoElsewhere", daysAgo: 2),
        ]
        func owner(_ email: String) -> [String: String] { ["type": "user", "role": "owner", "emailAddress": email] }
        var initial = State(
            items: Dictionary(uniqueKeysWithValues: (all + files).map { ($0.id, $0) }),
            starred: ["demoProjects", "demoTravel"],
            recent: ["demoNotes", "demoTravel", "demoReceipts", "demoProjects2026"])
        initial.permissions = Dictionary(uniqueKeysWithValues: files.map { ($0.id, [owner(DemoSeed.account)]) })
        // Anyone with the link: Send asks nothing for it.
        initial.permissions["demoTripPlan", default: []].append(["type": "anyone", "role": "reader"])
        initial.permissions["demoReadingList"] = [owner("dee@example.com")]
        initial.sharedWithMe = ["demoReadingList"]
        state = OSAllocatedUnfairLock(initialState: initial)
    }

    /// The demo's client: a fixed token, this fake behind it.
    func client(accountId: String) -> DriveClient {
        DriveClient(tokens: DriveTokenSource(accountId: accountId, read: { _ in .value("demo") },
                                             refresh: { _ in ("demo", 3600) }, forget: { _ in }),
                    transport: { [self] request in try self.answer(request) })
    }

    // MARK: Answers

    func answer(_ request: URLRequest) throws -> (Data, URLResponse) {
        guard let url = request.url,
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw DriveError.badResponse }
        let query = Dictionary((comps.queryItems ?? []).map { ($0.name, $0.value ?? "") }) { a, _ in a }
        let path = comps.path
        let method = request.httpMethod ?? "GET"
        return state.withLock { state in
            if path == "/drive/v3/files", method == "GET" {
                return reply(url, ["files": list(query["q"] ?? "", &state).map(json)])
            }
            if path.hasPrefix("/drive/v3/files/") {
                let parts = path.dropFirst("/drive/v3/files/".count).split(separator: "/").map(String.init)
                var id = parts.first ?? ""
                if id == "root" { id = Self.rootId }
                guard var file = state.items[id] else { return reply(url, [:], status: 404) }
                if parts.count == 2, parts[1] == "permissions" {
                    if method == "POST",
                       let body = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()))
                        as? [String: String] {
                        state.permissions[id, default: []].append(body)
                        return reply(url, ["id": "demoPermission\(state.next)"])
                    }
                    return reply(url, ["permissions": state.permissions[id] ?? []])
                }
                if query["alt"] == "media" {
                    return (Data("Demo file \(file.name)\n".utf8),
                            HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                if method == "PATCH", let add = query["addParents"] {
                    let remove = Set((query["removeParents"] ?? "").split(separator: ",").map(String.init))
                    file.parents = (file.parents ?? []).filter { !remove.contains($0) } + [add]
                    state.items[id] = file
                    state.recent.removeAll { $0 == add }
                    state.recent.append(add)
                }
                return reply(url, json(file))
            }
            if path == "/upload/drive/v3/files", method == "POST" {
                let body = request.httpBody ?? Data()
                if query["uploadType"] == "resumable" {
                    let upload = "demoUpload\(state.next)"
                    state.next += 1
                    state.uploads[upload] = body
                    return reply(url, [:], headers: [
                        "Location": "https://www.googleapis.com/upload/drive/v3/files?uploadType=resumable&upload_id=\(upload)"])
                }
                return reply(url, json(create(metadata: Self.metadata(inMultipart: body), &state)))
            }
            if path == "/upload/drive/v3/files", method == "PUT",
               let upload = query["upload_id"], let meta = state.uploads.removeValue(forKey: upload) {
                return reply(url, json(create(metadata: meta, &state)))
            }
            return reply(url, [:], status: 400)
        }
    }

    private func list(_ q: String, _ state: inout State) -> [DriveFile] {
        guard q.hasPrefix("mimeType='\(DriveFile.folderMimeType)'") else { return listFiles(q, state) }
        let folders = state.items.values.filter { $0.isFolder && $0.id != Self.rootId }
        if q.contains("starred=true") {
            return folders.filter { state.starred.contains($0.id) }.sorted { $0.name < $1.name }
        }
        if let parent = Self.literal("%@ in parents", in: q) {
            return folders.filter { $0.parents?.contains(parent == "root" ? Self.rootId : parent) == true }
                .sorted { $0.name < $1.name }
        }
        if let text = Self.literal("name contains %@", in: q) {
            return folders.filter { $0.name.localizedCaseInsensitiveContains(text) }.sorted { $0.name < $1.name }
        }
        return state.recent.reversed().compactMap { state.items[$0] }
    }

    /// The compose picker's lists (`DriveClient.q(_:type:)`).
    private func listFiles(_ q: String, _ state: State) -> [DriveFile] {
        var items = state.items.values.filter { $0.id != Self.rootId }
        if q.contains("sharedWithMe=true") {
            items = items.filter { state.sharedWithMe.contains($0.id) }
        } else if let parent = Self.literal("%@ in parents", in: q) {
            items = items.filter { $0.parents?.contains(parent == "root" ? Self.rootId : parent) == true }
        } else if let text = Self.literal("fullText contains %@", in: q) {
            items = items.filter { $0.name.localizedCaseInsensitiveContains(text) }
        } else {
            items = items.filter { !$0.isFolder }
        }
        if let mime = Self.literal("mimeType=%@", in: q) { items = items.filter { $0.mimeType == mime } }
        if let prefix = Self.literal("mimeType contains %@", in: q) {
            items = items.filter { $0.mimeType?.hasPrefix(prefix) == true }
        }
        return items.sorted {
            if $0.isFolder != $1.isFolder { return $0.isFolder }
            if $0.modifiedTime != $1.modifiedTime { return ($0.modifiedTime ?? "") > ($1.modifiedTime ?? "") }
            return $0.name < $1.name
        }
    }

    private func create(metadata: Data, _ state: inout State) -> DriveFile {
        let object = (try? JSONSerialization.jsonObject(with: metadata)) as? [String: Any] ?? [:]
        let id = "demoFile\(state.next)"
        state.next += 1
        let parent = (object["parents"] as? [String])?.first ?? Self.rootId
        let file = DriveFile(id: id, name: object["name"] as? String ?? "Untitled",
                             mimeType: "application/octet-stream", parents: [parent],
                             webViewLink: "https://drive.google.com/file/d/\(id)/view",
                             modifiedTime: ISO8601DateFormatter().string(from: Date()))
        state.items[id] = file
        state.permissions[id] = [["type": "user", "role": "owner", "emailAddress": DemoSeed.account]]
        return file
    }

    // MARK: Parsing

    /// The JSON part of a multipart upload: the first part's body.
    static func metadata(inMultipart body: Data) -> Data {
        let text = String(decoding: body, as: UTF8.self)
        guard let start = text.range(of: "\r\n\r\n"),
              let end = text.range(of: "\r\n--", range: start.upperBound..<text.endIndex) else { return Data() }
        return Data(text[start.upperBound..<end.lowerBound].utf8)
    }

    /// The `'…'` literal of a Drive `q` around `marker` (`%@` where the
    /// literal goes), unescaped.
    static func literal(_ marker: String, in q: String) -> String? {
        let pattern = NSRegularExpression.escapedPattern(for: marker)
            .replacingOccurrences(of: "%@", with: #"'((?:[^'\\]|\\.)*)'"#)
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: q, range: NSRange(q.startIndex..., in: q)),
              let range = Range(match.range(at: 1), in: q) else { return nil }
        return q[range].replacingOccurrences(of: #"\\(.)"#, with: "$1", options: .regularExpression)
    }

    private func json(_ file: DriveFile) -> [String: Any] {
        var object: [String: Any] = ["id": file.id, "name": file.name]
        object["mimeType"] = file.mimeType
        object["parents"] = file.parents
        object["webViewLink"] = file.webViewLink
        object["folderColorRgb"] = file.folderColorRgb
        object["modifiedTime"] = file.modifiedTime
        object["viewedByMeTime"] = file.viewedByMeTime
        object["size"] = file.size
        return object
    }

    private func reply(_ url: URL, _ object: [String: Any], status: Int = 200,
                       headers: [String: String] = [:]) -> (Data, URLResponse) {
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
        return (data, HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!)
    }
}
