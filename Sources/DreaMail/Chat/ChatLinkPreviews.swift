import Foundation

/// A web page's preview under a Chat message (PR C3, DEC-147), as Google
/// Chat web shows it: the site, the title, a short description and an
/// image. Display-safe text; the image re-encoded as a small thumbnail.
struct ChatLinkPreview: Equatable, Sendable {
    /// `og:site_name`; the card shows it only beside the link's own host.
    var siteName: String?
    var title: String
    var summary: String?
    /// JPEG or PNG, at most `ChatLinkPreviews.thumbnailSide` pixels.
    var image: Data?
}

/// Web link previews (DEC-147). The Mac fetches the linked page itself
/// (Google Chat does it on Google's servers), through the remote-image
/// rules: https on port 443 only, public hosts after DNS and on every
/// redirect, at most 3 redirects, a time-out, no cookies, no credentials,
/// WebKit's frozen User-Agent. Only the page's head is read (64 KB at
/// most); its Open Graph and Twitter tags and `<title>` give the card. The
/// image goes through the remote-image fetcher (2 MB, raster types only)
/// and is downscaled. Nothing is logged, and nothing reaches AI, MCP or
/// search.
enum ChatLinkPreviews {
    /// The setting (Settings → Appearance → Google Chat); on unless turned
    /// off, as in Google Chat.
    static let enabledKey = "chatLinkPreviews"
    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    /// The head of the page read (and scanned) at most; a longer page is
    /// cut, whatever length it declares.
    static let maxPageBytes = 64 * 1_024
    /// A stored preview (or "no preview") is used this long, then fetched
    /// again; the hourly purge deletes older ones.
    static let lifetime: TimeInterval = 7 * 24 * 3600
    /// Stored previews in all; the oldest go first past it.
    static let budgetBytes = 20 * 1_024 * 1_024
    static let thumbnailSide = 160
    static let acceptHeader = "text/html,application/xhtml+xml;q=0.9"
    static let titleLimit = 200
    static let summaryLimit = 300
    static let siteLimit = 100

    // MARK: Which link

    /// The link a message's card is for: its first https link that is not
    /// already a Google chip (C2), normalized; nil for none. One card per
    /// message, as Google Chat web.
    static func link(in blocks: [ChatMarkup.Block], richLinks: [ChatRichLink]) -> String? {
        let chips = Set(richLinks.compactMap { normalized($0.uri) })
        return ChatMarkup.linkURLs(blocks).lazy.compactMap(normalized).first { !chips.contains($0) }
    }

    /// The cache key: https, a host the rules accept, lowercase scheme and
    /// host, no default port, no fragment; nil for anything else.
    static func normalized(_ raw: String) -> String? {
        guard var components = URLComponents(string: raw.trimmingCharacters(in: .whitespaces)) else { return nil }
        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        if components.port == 443 { components.port = nil }
        components.fragment = nil
        guard let url = components.url, RemoteImageFetchPolicy.isAllowedRequestURL(url) else { return nil }
        return url.absoluteString
    }

    // MARK: Fetch

    /// The preview of `url`; nil when the page has none (no title, not
    /// HTML, refused by the rules or the server). Throws a failure that may
    /// pass (offline, DNS, 5xx, time-out): nothing is stored for it.
    static func fetch(_ url: String, transport: RemoteImageTransport) async throws -> ChatLinkPreview? {
        let page: Page
        do {
            let (data, http) = try await RemoteImageFetcher.download(
                url, accept: acceptHeader, maxBytes: maxPageBytes, truncating: true, transport: transport)
            let mime = (http.mimeType ?? "").lowercased()
            guard mime == "text/html" || mime == "application/xhtml+xml",
                  let base = http.url ?? URL(string: url),
                  let parsed = parse(data, pageURL: base, charset: http.textEncodingName) else {
                try Task.checkCancellation()
                return nil
            }
            page = parsed
        } catch {
            if RemoteImageFetcher.isRefusal(error) { return nil }
            throw error
        }
        var image: Data?
        if let imageURL = page.imageURL {
            do {
                let fetched = try await RemoteImageFetcher.fetch(imageURL, transport: transport)
                image = await Task.detached(priority: .utility) {
                    ChatAttachments.thumbnail(fetched.data, side: thumbnailSide)?.data
                }.value
            } catch {
                // Only a refusal means "no image"; anything else may pass,
                // and an image-less card must not be kept for a week.
                guard RemoteImageFetcher.isRefusal(error) else { throw error }
            }
        }
        try Task.checkCancellation()
        return ChatLinkPreview(siteName: page.siteName, title: page.title, summary: page.summary, image: image)
    }

    /// The link's own host, as the card shows it (never the page's say):
    /// ASCII, without `www.`.
    static func host(of url: String) -> String {
        guard let raw = URLComponents(string: url)?.host, var host = ChatLinkRule.asciiHost(raw) else { return "" }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host
    }

    /// The page's text: the charset the server names, else a
    /// `<meta charset>` in the first KB, else UTF-8 (lenient).
    static func decode(_ data: Data, charset: String?) -> String {
        var name = charset
        if name == nil {
            let start = String(decoding: data.prefix(1_024), as: UTF8.self) as NSString
            name = charsetTag.firstMatch(in: start as String, range: NSRange(location: 0, length: start.length))
                .map { start.substring(with: $0.range(at: 1)) }
        }
        if let name {
            let cf = CFStringConvertIANACharSetNameToEncoding(name as CFString)
            if cf != kCFStringEncodingInvalidId {
                let encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
                if encoding != .utf8, let text = String(data: data, encoding: encoding) { return text }
            }
        }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: Parse

    struct Page: Equatable {
        /// `og:site_name`, shown only beside the link's real host.
        var siteName: String?
        var title: String
        var summary: String?
        /// Absolute, and allowed by the remote-image rules.
        var imageURL: String?
    }

    // `[^<>]*`, never `[^>]*`: a tag left open stops at the next `<`, so a
    // page of `<meta <meta …` stays linear (DEC-147).
    private static let metaTag = try! NSRegularExpression(pattern: "<meta\\b[^<>]*>", options: [.caseInsensitive])
    private static let attribute = try! NSRegularExpression(
        pattern: "([A-Za-z_:][-A-Za-z0-9_:.]*)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s\"'=<>`]+))")
    private static let titleTag = try! NSRegularExpression(
        pattern: "<title\\b[^<>]*>([^<]*)</title", options: [.caseInsensitive])
    private static let charsetTag = try! NSRegularExpression(
        pattern: "<meta\\b[^<>]*charset\\s*=\\s*[\"']?([A-Za-z0-9._:-]{1,40})", options: [.caseInsensitive])

    /// The card's fields from the page's head (before `</head>`, within
    /// `maxPageBytes`): `og:`/`twitter:` title, site name, description and
    /// image, else `<title>` and `description`. A relative image is
    /// resolved against `pageURL` (the page's final address). Nil without
    /// a title, or once the task is cancelled.
    static func parse(_ data: Data, pageURL: URL, charset: String? = nil) -> Page? {
        var html = decode(data.prefix(maxPageBytes), charset: charset)
        if let end = html.range(of: "</head", options: .caseInsensitive) { html = String(html[..<end.lowerBound]) }
        let ns = html as NSString
        var meta: [String: String] = [:]
        var cancelled = false
        metaTag.enumerateMatches(in: html, range: NSRange(location: 0, length: ns.length)) { match, _, stop in
            if Task.isCancelled {
                cancelled = true
                stop.pointee = true
            }
            guard let match, !cancelled else { return }
            let tag = ns.substring(with: match.range) as NSString
            var attrs: [String: String] = [:]
            for a in attribute.matches(in: tag as String, range: NSRange(location: 0, length: tag.length)) {
                let name = tag.substring(with: a.range(at: 1)).lowercased()
                guard attrs[name] == nil else { continue }
                attrs[name] = (2...4).map { a.range(at: $0) }.first { $0.location != NSNotFound }
                    .map { tag.substring(with: $0) } ?? ""
            }
            // The first of each wins, as the Open Graph parsers do.
            if let key = (attrs["property"] ?? attrs["name"])?.lowercased(), let content = attrs["content"],
               meta[key] == nil {
                meta[key] = content
            }
        }
        guard !cancelled else { return nil }
        func first(_ keys: String..., limit: Int) -> String? {
            keys.lazy.compactMap { meta[$0].map { clean($0, limit: limit) } }.first { !$0.isEmpty }
        }
        let tagTitle = titleTag.firstMatch(in: html, range: NSRange(location: 0, length: ns.length))
            .map { clean(ns.substring(with: $0.range(at: 1)), limit: titleLimit) }
        guard let title = first("og:title", "twitter:title", limit: titleLimit)
                ?? tagTitle.flatMap({ $0.isEmpty ? nil : $0 }) else { return nil }
        let site = first("og:site_name", limit: siteLimit)
        let summary = first("og:description", "twitter:description", "description", limit: summaryLimit)
        let image = ["og:image", "og:image:secure_url", "og:image:url", "twitter:image", "twitter:image:src"]
            .lazy.compactMap { meta[$0] }
            .compactMap { raw -> String? in
                let trimmed = raw.decodingHTMLEntities().trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, let url = URL(string: trimmed, relativeTo: pageURL)?.absoluteURL,
                      RemoteImageFetchPolicy.isAllowedRequestURL(url) else { return nil }
                return url.absoluteString
            }.first
        return Page(siteName: site, title: title, summary: summary, imageURL: image)
    }

    /// Entities decoded, white space collapsed, display-safe, bounded.
    private static func clean(_ raw: String, limit: Int) -> String {
        ChatText.line(raw.decodingHTMLEntities().split(whereSeparator: \.isWhitespace).joined(separator: " "),
                      limit: limit)
    }
}

// MARK: - Fetching for the panel

extension ChatIntegration {
    /// The preview of `url` for a connected account: from the cache while
    /// fresh, else fetched once and kept, "no preview" too. Nil with the
    /// setting off (before any read or request), while the same URL is
    /// already being fetched, and on a failure that may pass.
    func linkPreview(accountId: String, url: String) async -> ChatLinkPreview? {
        guard ChatLinkPreviews.isEnabled, status(for: accountId) == .connected,
              ChatLinkPreviews.normalized(url) == url else { return nil }
        let at = now()
        if let row = try? await deps.database().read({
            try ChatStore.linkPreview($0, accountId: accountId, url: url, now: at)
        }) {
            return row.preview
        }
        let key = accountId + "|" + url
        guard !linkPreviewsLoading.contains(key) else { return nil }
        linkPreviewsLoading.insert(key)
        defer { linkPreviewsLoading.remove(key) }
        let started = generation[accountId, default: 0]
        let preview: ChatLinkPreview?
        do {
            preview = try await ChatLinkPreviews.fetch(url, transport: deps.linkTransport)
        } catch {
            return nil
        }
        guard isCurrent(accountId, started), ChatLinkPreviews.isEnabled else { return nil }
        try? await deps.database().write { db in
            try ChatStore.saveLinkPreview(db, accountId: accountId, url: url, preview: preview, at: at)
        }
        return preview
    }
}
