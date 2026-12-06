import Foundation
import ImageIO

// MARK: - Rules

/// What the app's own remote-image fetcher accepts. The web view is never
/// asked to fetch what this refuses: such an image stays an `https:` URL in
/// the document and loads live, exactly as before the cache.
enum RemoteImageFetchPolicy {
    /// One image, enforced while the body streams and on `Content-Length`.
    static let maxImageBytes = 2 * 1_024 * 1_024
    /// All cached images of one message together. Base64-inlined (4/3) with
    /// its body, a message's cached images still fit the in-memory body cap
    /// (`CIDInlineCachePolicy.maximumBytes`, 4 MiB).
    static let maxMessageBytes = 5 * 512 * 1_024
    /// Distinct image URLs fetched for one message; the rest load live.
    static let maxImagesPerMessage = 40
    /// Redirects followed, each to https on the default port and re-checked.
    static let maxRedirects = 3
    /// Requests in flight for one message.
    static let concurrency = 4
    /// Requests in flight for the whole app.
    static let globalConcurrency = 6
    /// Longest wait for the DNS check before the image is left to WebKit.
    static let resolveDeadline: TimeInterval = 5
    static let requestTimeout: TimeInterval = 15
    static let resourceTimeout: TimeInterval = 30
    /// Largest side and pixel count accepted (decoding stays WebKit's).
    static let maxDimension = 16_384
    static let maxPixels = 50_000_000

    /// Sent with every request, whatever the image: no per-user detail.
    static let acceptHeader = "image/webp,image/png,image/jpeg,image/gif;q=0.9"
    /// WebKit's own frozen User-Agent shape, so the sender learns nothing the
    /// web view did not already send.
    static let userAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko)"

    /// Raster types stored, by ImageIO type identifier → stored MIME type.
    /// SVG is never fetched or stored (it stays live under the allowed CSP).
    static let acceptedTypes: [String: String] = [
        "public.jpeg": "image/jpeg",
        "public.png": "image/png",
        "com.compuserve.gif": "image/gif",
        "org.webmproject.webp": "image/webp",
    ]

    /// Response `Content-Type`s let through to the ImageIO check.
    static func acceptsResponseMIME(_ raw: String?) -> Bool {
        let mime = (raw ?? "").split(separator: ";").first
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
        if mime.isEmpty || mime == "application/octet-stream" || mime == "binary/octet-stream" {
            return true
        }
        return mime.hasPrefix("image/") && !mime.contains("svg")
    }

    /// https, a host name or public literal address, the default port, no
    /// user info. Names are checked again after DNS (`RemoteImageHostPolicy`).
    static func isAllowedRequestURL(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.port == nil || components.port == 443,
              components.user == nil, components.password == nil
        else { return false }
        return !RemoteImageHostPolicy.isRefusedHost(host)
    }

    /// `accept`: images by default; Chat link previews ask for HTML.
    static func request(for url: URL, accept: String = acceptHeader) -> URLRequest {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData,
                             timeoutInterval: requestTimeout)
        req.httpMethod = "GET"
        req.httpShouldHandleCookies = false
        req.setValue(accept, forHTTPHeaderField: "Accept")
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("en", forHTTPHeaderField: "Accept-Language")
        return req
    }

    /// The raster type the leading bytes declare (JPEG `FF D8 FF`, the PNG
    /// signature, `GIF87a`/`GIF89a`, `RIFF….WEBP`), as an ImageIO type
    /// identifier; nil for anything else, which never reaches ImageIO.
    static func magicType(_ data: Data) -> String? {
        let b = [UInt8](data.prefix(12))
        if b.count >= 3, b[0] == 0xFF, b[1] == 0xD8, b[2] == 0xFF { return "public.jpeg" }
        if b.count >= 8, b[0..<8].elementsEqual([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) {
            return "public.png"
        }
        if b.count >= 6, b[0..<6].elementsEqual(Array("GIF87a".utf8))
            || b[0..<6].elementsEqual(Array("GIF89a".utf8)) {
            return "com.compuserve.gif"
        }
        if b.count >= 12, b[0..<4].elementsEqual(Array("RIFF".utf8)),
           b[8..<12].elementsEqual(Array("WEBP".utf8)) {
            return "org.webmproject.webp"
        }
        return nil
    }

    /// The stored MIME type of `data`, or nil unless its leading bytes are
    /// one of the four accepted raster formats (`magicType`, checked before
    /// any ImageIO call) and ImageIO reads it as that same type with sane
    /// dimensions. Reads the header only (no pixel decode). Call off the
    /// main thread.
    static func sniffedMIME(_ data: Data) -> String? {
        guard let declared = magicType(data) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceShouldCache: false,
                                        kCGImageSourceTypeIdentifierHint: declared as CFString]
        let opts = options as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, opts),
              let type = CGImageSourceGetType(source) as String?,
              type == declared,
              let mime = acceptedTypes[type],
              CGImageSourceGetCount(source) >= 1,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, opts) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= maxDimension, height <= maxDimension,
              width * height <= maxPixels
        else { return nil }
        return mime
    }
}

/// Which hosts the fetcher refuses: names that mean this machine or the
/// local network, and literal addresses that are not public. A name is also
/// resolved before the request and refused if any address is not public
/// (`resolve`); the connection resolves again, so a DNS answer that changes
/// in between (rebinding) is not caught: that residual is the web view's
/// already.
enum RemoteImageHostPolicy {
    static func isRefusedHost(_ rawHost: String) -> Bool {
        var host = rawHost.lowercased()
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        while host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty else { return true }
        if let address = literalAddress(host) { return !isPublic(address) }
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local")
            || host.hasSuffix(".internal") || host.hasSuffix(".home.arpa") {
            return true
        }
        // A single label goes through the resolver's search domains.
        return !host.contains(".")
    }

    /// 4 or 16 bytes when `host` is a literal address in any form the system
    /// resolver accepts (`127.1`, `0x7f000001`, `2130706433`, `::1`…).
    static func literalAddress(_ host: String) -> [UInt8]? {
        if host.contains(":") {
            var addr = in6_addr()
            guard inet_pton(AF_INET6, host, &addr) == 1 else { return nil }
            return withUnsafeBytes(of: &addr) { Array($0) }
        }
        guard host.allSatisfy({ $0.isHexDigit || $0 == "." || $0 == "x" }) else { return nil }
        var addr = in_addr()
        guard inet_aton(host, &addr) == 1 else { return nil }
        return withUnsafeBytes(of: &addr) { Array($0) }
    }

    /// Public unicast only: not loopback, private, link-local, shared
    /// (CGNAT), unique-local, multicast, unspecified or reserved.
    static func isPublic(_ bytes: [UInt8]) -> Bool {
        if bytes.count == 4 { return isPublicV4(bytes) }
        guard bytes.count == 16 else { return false }
        // IPv4-mapped / -compatible / NAT64 well-known: judge the IPv4 part.
        if bytes[0..<10].allSatisfy({ $0 == 0 }), bytes[10] == 0xFF, bytes[11] == 0xFF {
            return isPublicV4(Array(bytes[12..<16]))
        }
        if bytes[0..<12].allSatisfy({ $0 == 0 }) { return false }  // ::, ::1, compat
        if bytes[0] == 0x00, bytes[1] == 0x64, bytes[2] == 0xFF, bytes[3] == 0x9B {
            return isPublicV4(Array(bytes[12..<16]))
        }
        if bytes[0] == 0xFF { return false }                       // multicast
        if bytes[0] == 0xFE, bytes[1] & 0xC0 == 0x80 { return false }  // fe80::/10
        if bytes[0] == 0xFE, bytes[1] & 0xC0 == 0xC0 { return false }  // fec0::/10
        if bytes[0] & 0xFE == 0xFC { return false }                // fc00::/7
        if bytes[0] == 0x20, bytes[1] == 0x01, bytes[2] == 0x0D, bytes[3] == 0xB8 {
            return false                                            // documentation
        }
        return true
    }

    private static func isPublicV4(_ b: [UInt8]) -> Bool {
        switch b[0] {
        case 0, 10, 127: return false
        case 100 where b[1] & 0xC0 == 64: return false             // 100.64/10
        case 169 where b[1] == 254: return false
        case 172 where b[1] & 0xF0 == 16: return false
        case 192 where b[1] == 168: return false
        case 192 where b[1] == 0 && (b[2] == 0 || b[2] == 2): return false
        case 198 where b[1] & 0xFE == 18: return false             // 198.18/15
        case 198 where b[1] == 51 && b[2] == 100: return false
        case 203 where b[1] == 0 && b[2] == 113: return false
        case 224...255: return false
        default: return true
        }
    }

    /// Every address `host` resolves to (system resolver), or nil when it
    /// does not resolve within `RemoteImageFetchPolicy.resolveDeadline`.
    /// The blocking lookup runs on a queue of its own, never on the
    /// cooperative pool; a lookup past the deadline finishes there unheard.
    static func resolveLive(_ host: String) async -> [[UInt8]]? {
        let once = ResumeOnce()
        return await withCheckedContinuation { (continuation: CheckedContinuation<[[UInt8]]?, Never>) in
            once.set(continuation)
            dnsQueue.async { once.resume(lookUp(host)) }
            dnsQueue.asyncAfter(deadline: .now() + RemoteImageFetchPolicy.resolveDeadline) {
                once.resume(nil)
            }
        }
    }

    private static let dnsQueue = DispatchQueue(label: "remote-image-dns", qos: .utility,
                                                attributes: .concurrent)

    private final class ResumeOnce: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<[[UInt8]]?, Never>?
        func set(_ c: CheckedContinuation<[[UInt8]]?, Never>) {
            lock.withLock { continuation = c }
        }
        func resume(_ value: [[UInt8]]?) {
            let c: CheckedContinuation<[[UInt8]]?, Never>? = lock.withLock {
                defer { continuation = nil }
                return continuation
            }
            c?.resume(returning: value)
        }
    }

    private static func lookUp(_ host: String) -> [[UInt8]]? {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, "443", &hints, &result) == 0, let first = result else {
            return nil
        }
        defer { freeaddrinfo(first) }
        var out: [[UInt8]] = []
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let info = cursor {
            if let sa = info.pointee.ai_addr {
                if info.pointee.ai_family == AF_INET {
                    sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { sin in
                        var addr = sin.pointee.sin_addr
                        out.append(withUnsafeBytes(of: &addr) { Array($0) })
                    }
                } else if info.pointee.ai_family == AF_INET6 {
                    sa.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { sin6 in
                        var addr = sin6.pointee.sin6_addr
                        out.append(withUnsafeBytes(of: &addr) { Array($0) })
                    }
                }
            }
            cursor = info.pointee.ai_next
        }
        return out
    }

    /// Literal checks, then (for a name) every resolved address public.
    static func hostIsReachable(_ host: String,
                                resolve: @Sendable (String) async -> [[UInt8]]?) async -> Bool {
        guard !isRefusedHost(host) else { return false }
        var bare = host.lowercased()
        if bare.hasPrefix("["), bare.hasSuffix("]") { bare = String(bare.dropFirst().dropLast()) }
        if literalAddress(bare) != nil { return true }
        guard let addresses = await resolve(bare), !addresses.isEmpty else { return false }
        return addresses.allSatisfy(isPublic)
    }
}

// MARK: - Transport

enum RemoteImageFetchError: Error, Equatable {
    case notAllowedURL
    case privateAddress
    /// DNS gave no answer (offline, slow resolver): transient.
    case unresolved
    /// 5xx, 408 or 429: the server may answer later; transient.
    case serverUnavailable
    /// Another 4xx: the server refuses this URL.
    case clientError
    case badStatus
    case redirected
    case notAnImage
    case tooLarge
}

/// Why one image of the app's own fetch failed: a reason category for the
/// diagnostics line the reading pane writes, never a URL.
enum RemoteImageFetchFailure: String, Sendable, CaseIterable {
    /// Not https on the default port, user info, or a local host name.
    case refusedURL = "refused-url"
    case privateAddress = "private-address"
    case dns
    case http4xx = "http-4xx"
    /// 5xx, 408 or 429.
    case httpUnavailable = "http-5xx"
    /// Any other status but 200.
    case httpOther = "http-other"
    /// A redirect to a URL the rules refuse (http, another port, a local host).
    case redirect = "redirect-refused"
    case notAnImage = "not-an-image"
    case tooLarge = "too-large"
    case timeout
    case tls
    case network

    /// nil for a cancellation (not a failure).
    init?(_ error: Error) {
        if let refusal = error as? RemoteImageFetchError {
            switch refusal {
            case .notAllowedURL: self = .refusedURL
            case .privateAddress: self = .privateAddress
            case .unresolved: self = .dns
            case .serverUnavailable: self = .httpUnavailable
            case .clientError: self = .http4xx
            case .badStatus: self = .httpOther
            case .redirected: self = .redirect
            case .notAnImage: self = .notAnImage
            case .tooLarge: self = .tooLarge
            }
            return
        }
        if error is CancellationError { return nil }
        guard let url = error as? URLError else {
            self = .network
            return
        }
        switch url.code {
        case .cancelled: return nil
        case .timedOut: self = .timeout
        case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
             .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid,
             .clientCertificateRejected, .clientCertificateRequired:
            self = .tls
        default: self = .network
        }
    }
}

/// The network under `RemoteImageFetcher`; tests drive the real streaming
/// transport through a stub `URLProtocol`, or replace it outright.
struct RemoteImageTransport: Sendable {
    /// Fetch at most `maxBytes + 1` bytes of the body; a declared larger
    /// body is not read. Redirects are the transport's to police.
    var fetch: @Sendable (_ request: URLRequest, _ maxBytes: Int) async throws -> (Data, URLResponse)
    /// DNS for the private-address check.
    var resolve: @Sendable (String) async -> [[UInt8]]?

    static let live = streaming(session: RemoteImageSession.session,
                                resolve: { host in await RemoteImageHostPolicy.resolveLive(host) })

    static func streaming(session: URLSession,
                          resolve: @escaping @Sendable (String) async -> [[UInt8]]?)
        -> RemoteImageTransport {
        RemoteImageTransport(fetch: { request, maxBytes in
            let guardian = RemoteImageRedirectGuard(resolve: resolve)
            let (bytes, response) = try await session.bytes(for: request, delegate: guardian)
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                bytes.task.cancel()
                return (Data(), response)
            }
            if response.expectedContentLength > Int64(maxBytes) {
                bytes.task.cancel()
                return (Data(), response)
            }
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                if data.count > maxBytes {
                    bytes.task.cancel()
                    break
                }
            }
            return (data, response)
        }, resolve: resolve)
    }
}

/// Ephemeral: no cache, no cookies, no credentials, no proxy-auth prompts.
enum RemoteImageSession {
    static let session = makeSession(configuration: configuration())

    static func makeSession(configuration: URLSessionConfiguration) -> URLSession {
        URLSession(configuration: configuration, delegate: RemoteImageSessionDelegate(),
                   delegateQueue: nil)
    }

    static func configuration(
        requestTimeout: TimeInterval = RemoteImageFetchPolicy.requestTimeout,
        resourceTimeout: TimeInterval = RemoteImageFetchPolicy.resourceTimeout
    ) -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = requestTimeout
        config.timeoutIntervalForResource = resourceTimeout
        config.httpMaximumConnectionsPerHost = RemoteImageFetchPolicy.concurrency
        return config
    }
}

/// Session delegate: refuses every redirect and every credential challenge
/// (the per-task guard decides redirects; this is the fallback).
final class RemoteImageSessionDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition,
                                                  URLCredential?) -> Void) {
        RemoteImageRedirectGuard.answer(challenge, completionHandler)
    }
}

/// Per-request delegate: follows at most `maxRedirects` redirects, each
/// only when the new URL passes the same rules (https, default port, no
/// user info, a public host after DNS). The new request is rebuilt from
/// scratch, so no header of the old one (or a Referer) carries over.
final class RemoteImageRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let resolve: @Sendable (String) async -> [[UInt8]]?
    private let lock = NSLock()
    private var hops = 0

    init(resolve: @escaping @Sendable (String) async -> [[UInt8]]?) {
        self.resolve = resolve
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        lock.lock()
        hops += 1
        let count = hops
        lock.unlock()
        guard count <= RemoteImageFetchPolicy.maxRedirects, let url = request.url,
              RemoteImageFetchPolicy.isAllowedRequestURL(url), let host = url.host else {
            completionHandler(nil)
            return
        }
        let resolve = resolve
        let handler = UncheckedHandler(completionHandler)
        // The first request's Accept (an image's, or a link preview's HTML).
        let accept = task.originalRequest?.value(forHTTPHeaderField: "Accept") ?? RemoteImageFetchPolicy.acceptHeader
        Task.detached {
            let ok = await RemoteImageHostPolicy.hostIsReachable(host, resolve: resolve)
            handler.call(ok ? RemoteImageFetchPolicy.request(for: url, accept: accept) : nil)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition,
                                                  URLCredential?) -> Void) {
        Self.answer(challenge, completionHandler)
    }

    /// Server trust is checked by the system as usual; anything asking for a
    /// credential (HTTP auth, client certificates) is refused.
    static func answer(_ challenge: URLAuthenticationChallenge,
                       _ completionHandler: (URLSession.AuthChallengeDisposition,
                                             URLCredential?) -> Void) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            completionHandler(.performDefaultHandling, nil)
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }

    private final class UncheckedHandler: @unchecked Sendable {
        let body: (URLRequest?) -> Void
        init(_ body: @escaping (URLRequest?) -> Void) { self.body = body }
        func call(_ request: URLRequest?) { body(request) }
    }
}

// MARK: - Fetcher

/// One image fetched and checked.
struct FetchedRemoteImage: Equatable, Sendable {
    var url: String
    /// Sniffed by ImageIO, never the server's label.
    var mimeType: String
    var data: Data
}

enum RemoteImageFetcher {
    /// Downloads one image and checks it. Never logs. Call off the main
    /// actor (the ImageIO header read happens here).
    static func fetch(_ urlString: String,
                      transport: RemoteImageTransport) async throws -> FetchedRemoteImage {
        let (data, http) = try await download(urlString, accept: RemoteImageFetchPolicy.acceptHeader,
                                              maxBytes: RemoteImageFetchPolicy.maxImageBytes, transport: transport)
        guard RemoteImageFetchPolicy.acceptsResponseMIME(http.mimeType),
              let mime = RemoteImageFetchPolicy.sniffedMIME(data) else {
            throw RemoteImageFetchError.notAnImage
        }
        return FetchedRemoteImage(url: urlString, mimeType: mime, data: data)
    }

    /// One GET under the rules (https, default port, a public host after
    /// DNS, the redirect guard, the app-wide gate): the body, at most
    /// `maxBytes`, of a 200 from an allowed URL, or the error. A longer
    /// body is refused, or with `truncating` cut to its first `maxBytes`.
    /// Shared with Chat's link previews (DEC-147). Never logs.
    static func download(_ urlString: String, accept: String, maxBytes: Int, truncating: Bool = false,
                         transport: RemoteImageTransport) async throws -> (Data, HTTPURLResponse) {
        guard let url = URL(string: urlString),
              RemoteImageFetchPolicy.isAllowedRequestURL(url),
              let host = url.host else {
            throw RemoteImageFetchError.notAllowedURL
        }
        guard !RemoteImageHostPolicy.isRefusedHost(host) else {
            throw RemoteImageFetchError.notAllowedURL
        }
        var bare = host.lowercased()
        if bare.hasPrefix("["), bare.hasSuffix("]") { bare = String(bare.dropFirst().dropLast()) }
        if RemoteImageHostPolicy.literalAddress(bare) == nil {
            guard let addresses = await transport.resolve(bare), !addresses.isEmpty else {
                throw RemoteImageFetchError.unresolved
            }
            guard addresses.allSatisfy(RemoteImageHostPolicy.isPublic) else {
                throw RemoteImageFetchError.privateAddress
            }
        }
        await RemoteImageFetchGate.shared.acquire()
        defer { Task { await RemoteImageFetchGate.shared.release() } }
        try Task.checkCancellation()
        let (data, response) = try await transport.fetch(
            RemoteImageFetchPolicy.request(for: url, accept: accept), maxBytes)
        guard let http = response as? HTTPURLResponse else { throw RemoteImageFetchError.badStatus }
        if (300..<400).contains(http.statusCode) { throw RemoteImageFetchError.redirected }
        if http.statusCode >= 500 || http.statusCode == 408 || http.statusCode == 429 {
            throw RemoteImageFetchError.serverUnavailable
        }
        if (400..<500).contains(http.statusCode) { throw RemoteImageFetchError.clientError }
        guard http.statusCode == 200 else { throw RemoteImageFetchError.badStatus }
        // Where the bytes came from must pass the rules too (a redirect the
        // guard let through was re-checked; this is belt and braces).
        if let answered = http.url {
            guard RemoteImageFetchPolicy.isAllowedRequestURL(answered) else {
                throw RemoteImageFetchError.redirected
            }
        }
        // shortcut: a declared larger body is never read (the transport's
        // rule), so a page announcing more than `maxBytes` has no preview;
        // read its head too if common pages turn out to.
        if http.expectedContentLength > Int64(maxBytes) { throw RemoteImageFetchError.tooLarge }
        if data.count > maxBytes {
            guard truncating else { throw RemoteImageFetchError.tooLarge }
            return (Data(data.prefix(maxBytes)), http)
        }
        return (data, http)
    }

    /// What `fetchAll` learned.
    struct Batch: Sendable {
        var images: [String: FetchedRemoteImage] = [:]
        /// URLs the rules refused or the server answered with something
        /// unusable: not asked again this run. Transient failures (offline,
        /// timeout, DNS, cancellation) and URLs never started are absent.
        var refused: Set<String> = []
        /// URLs whose request was started.
        var attempted: Set<String> = []
        /// Some URLs were never started because `byteBudget` was reached.
        var stoppedByBudget = false
        /// Failed requests by reason (cancellations excluded).
        var failures: [RemoteImageFetchFailure: Int] = [:]
    }

    /// Fetches `urls` with at most `RemoteImageFetchPolicy.concurrency` in
    /// flight, stopping before starting new requests once `byteBudget` bytes
    /// arrived or the task is cancelled.
    static func fetchAll(_ urls: [String], byteBudget: Int = RemoteImageFetchPolicy.maxMessageBytes,
                         transport: RemoteImageTransport) async -> Batch {
        await withTaskGroup(of: (String, Result<FetchedRemoteImage, Error>).self,
                            returning: Batch.self) { group in
            var batch = Batch()
            var received = 0
            var next = 0
            while next < urls.count, next < RemoteImageFetchPolicy.concurrency {
                let url = urls[next]
                next += 1
                batch.attempted.insert(url)
                group.addTask { await attempt(url, transport: transport) }
            }
            while let item = await group.next() {
                switch item.1 {
                case .success(let image):
                    batch.images[item.0] = image
                    received += image.data.count
                case .failure(let error):
                    if isRefusal(error) { batch.refused.insert(item.0) }
                    if let failure = RemoteImageFetchFailure(error) {
                        batch.failures[failure, default: 0] += 1
                    }
                }
                if next < urls.count, received < byteBudget, !Task.isCancelled {
                    let url = urls[next]
                    next += 1
                    batch.attempted.insert(url)
                    group.addTask { await attempt(url, transport: transport) }
                }
            }
            batch.stoppedByBudget = next < urls.count && received >= byteBudget
            return batch
        }
    }

    private static func attempt(_ url: String, transport: RemoteImageTransport)
        async -> (String, Result<FetchedRemoteImage, Error>) {
        do {
            return (url, .success(try await fetch(url, transport: transport)))
        } catch {
            return (url, .failure(error))
        }
    }

    /// A refusal is a rule or a server answer, never the network failing.
    static func isRefusal(_ error: Error) -> Bool {
        if let refusal = error as? RemoteImageFetchError {
            return refusal != .unresolved && refusal != .serverUnavailable
        }
        return false
    }
}

/// App-wide limit on remote-image requests in flight.
actor RemoteImageFetchGate {
    static let shared = RemoteImageFetchGate(limit: RemoteImageFetchPolicy.globalConcurrency)

    private let limit: Int
    private var inFlight = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private(set) var peak = 0

    init(limit: Int) { self.limit = limit }

    func acquire() async {
        if inFlight < limit {
            inFlight += 1
            peak = max(peak, inFlight)
            return
        }
        await withCheckedContinuation { waiters.append($0) }
        peak = max(peak, inFlight)
    }

    func release() {
        if waiters.isEmpty {
            inFlight = max(0, inFlight - 1)
        } else {
            waiters.removeFirst().resume()
        }
    }
}
