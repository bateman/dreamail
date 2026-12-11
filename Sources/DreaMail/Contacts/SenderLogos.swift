import AppKit
import dnssd
import Foundation
import GRDB
import Observation

// Sender logos (BIMI, DEC-207), as Gmail: a brand's logo as the avatar of a
// message whose DMARC passed for the From domain under an enforcing policy
// (Google's own Authentication-Results, `MessageParser.bimiDomain`). The
// `default._bimi.<domain>` TXT record must name an https SVG logo and a
// certificate (`a=`, Gmail's VMC/CMC rule; present, not validated here).
// The SVG must be SVG Tiny PS with nothing that runs or loads, at most
// 32 KB; it is drawn once into a 64 px PNG kept in the encrypted database,
// per domain. Off in the demo, in Spam, with remote images on "Ask each
// time" and with the setting off. Nothing here is logged.

/// The setting (Settings → Appearance → Remote images).
enum SenderLogoSettings {
    static let defaultsKey = "showSenderLogos"
    /// Gmail shows them.
    static let defaultValue = true

    /// Whether logos may be looked up: the setting on and remote images not
    /// on "Ask each time" (a user who asks before every remote image does
    /// not expect the app to contact senders' servers on its own).
    static func enabled(setting: Bool, remoteImages: RemoteImagePolicy) -> Bool {
        setting && remoteImages != .ask
    }
}

// MARK: - Record

/// A `default._bimi.<domain>` lookup.
enum BIMIRecord: Equatable {
    /// An https logo with a certificate named next to it.
    case logo(URL)
    /// A BIMI record that gives no usable logo (declined, no `a=`, http,
    /// several records): no logo, and no fallback to the parent domain.
    case declined
    /// No BIMI record at that name.
    case absent

    /// From the TXT records at one name, each record's strings joined.
    static func parse(_ records: [String]) -> BIMIRecord {
        let bimi = records.compactMap(tags).filter { $0.first?.key == "v" && $0.first?.value == "BIMI1" }
        guard !bimi.isEmpty else { return .absent }
        // Several records at one name: none applies (the BIMI draft).
        guard bimi.count == 1 else { return .declined }
        let values = Dictionary(bimi[0].map { ($0.key, $0.value) }, uniquingKeysWith: { first, _ in first })
        guard let logo = httpsURL(values["l"]), httpsURL(values["a"]) != nil else { return .declined }
        return .logo(logo)
    }

    /// `k=v` pairs in order, keys lowercased; nil when a pair has no `=`.
    private static func tags(_ record: String) -> [(key: String, value: String)]? {
        var out: [(key: String, value: String)] = []
        for part in record.split(separator: ";") {
            let pair = part.trimmingCharacters(in: .whitespaces)
            if pair.isEmpty { continue }
            guard let eq = pair.firstIndex(of: "=") else { return nil }
            out.append((pair[..<eq].trimmingCharacters(in: .whitespaces).lowercased(),
                        pair[pair.index(after: eq)...].trimmingCharacters(in: .whitespaces)))
        }
        return out
    }

    /// One https URL (no list, no other scheme).
    private static func httpsURL(_ raw: String?) -> URL? {
        guard let raw, !raw.isEmpty, !raw.contains(","), let url = URL(string: raw),
              url.scheme?.lowercased() == "https", url.host?.isEmpty == false else { return nil }
        return url
    }

    /// The names to ask, in order: the domain, then (only when it has no
    /// record) its parent, as the BIMI draft's organizational domain.
    /// shortcut: the parent is the last two labels, not the Public Suffix
    /// List (`brand.co.uk` mail from `news.brand.co.uk` finds no fallback);
    /// upgrade if senders on such suffixes lose logos they publish.
    static func names(for domain: String) -> [String] {
        let labels = domain.lowercased().split(separator: ".")
        var names = ["default._bimi." + domain.lowercased()]
        if labels.count > 2 { names.append("default._bimi." + labels.suffix(2).joined(separator: ".")) }
        return names
    }
}

// MARK: - DNS

/// TXT records through the system resolver (dnssd), no dependency.
enum DNSText {
    static let timeout: TimeInterval = 5

    /// Each TXT record at `name` with its strings joined; [] when the name
    /// has none; nil on an error or past `timeout`.
    static func query(_ name: String) async -> [String]? {
        let box = QueryBox()
        return await withCheckedContinuation { (continuation: CheckedContinuation<[String]?, Never>) in
            box.queue.async {
                box.continuation = continuation
                var ref: DNSServiceRef?
                let flags = DNSServiceFlags(kDNSServiceFlagsReturnIntermediates | kDNSServiceFlagsTimeout)
                let context = Unmanaged.passRetained(box).toOpaque()
                let started = DNSServiceQueryRecord(
                    &ref, flags, 0, name, UInt16(kDNSServiceType_TXT), UInt16(kDNSServiceClass_IN),
                    { _, flags, _, error, _, type, _, length, data, _, context in
                        guard let context else { return }
                        let box = Unmanaged<QueryBox>.fromOpaque(context).takeUnretainedValue()
                        switch error {
                        case DNSServiceErrorType(kDNSServiceErr_NoError):
                            // A CNAME on the way (hosted BIMI records) is not the answer.
                            guard type == UInt16(kDNSServiceType_TXT), let data else { return }
                            box.records.append(DNSText.strings(Data(bytes: data, count: Int(length))))
                            if flags & DNSServiceFlags(kDNSServiceFlagsMoreComing) == 0 { box.finish(box.records) }
                        case DNSServiceErrorType(kDNSServiceErr_NoSuchRecord),
                             DNSServiceErrorType(kDNSServiceErr_NoSuchName):
                            box.finish(box.records)
                        default:
                            box.finish(nil)
                        }
                    }, context)
                guard started == DNSServiceErrorType(kDNSServiceErr_NoError), let ref else {
                    Unmanaged<QueryBox>.fromOpaque(context).release()
                    box.continuation = nil
                    continuation.resume(returning: nil)
                    return
                }
                box.ref = ref
                box.context = context
                DNSServiceSetDispatchQueue(ref, box.queue)
                box.queue.asyncAfter(deadline: .now() + timeout) { box.finish(nil) }
            }
        }
    }

    /// One record's character-strings (length-prefixed), joined.
    static func strings(_ rdata: Data) -> String {
        var out = Data()
        var index = rdata.startIndex
        while index < rdata.endIndex {
            let length = Int(rdata[index])
            let start = rdata.index(after: index)
            let end = min(start + length, rdata.endIndex)
            out.append(rdata[start..<end])
            index = end
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// The query's state, touched only on its own serial queue.
    private final class QueryBox: @unchecked Sendable {
        let queue = DispatchQueue(label: "bimi-dns")
        var continuation: CheckedContinuation<[String]?, Never>?
        var ref: DNSServiceRef?
        var context: UnsafeMutableRawPointer?
        var records: [String] = []

        func finish(_ value: [String]?) {
            guard let continuation else { return }
            self.continuation = nil
            if let ref { DNSServiceRefDeallocate(ref) }
            ref = nil
            if let context { Unmanaged<QueryBox>.fromOpaque(context).release() }
            context = nil
            continuation.resume(returning: value)
        }
    }
}

// MARK: - SVG

/// The logo: SVG Tiny PS, checked before anything draws it, and drawn by
/// AppKit's SVG renderer into a bitmap (never a web view).
enum SenderLogoSVG {
    /// The BIMI draft's cap on the SVG.
    static let maxBytes = 32 * 1024
    /// Drawn at 32 pt at most: 64 retina pixels.
    static let pixels = 64

    /// Elements that run, load or animate (SVG Tiny PS forbids them all).
    static let refusedElements: Set<String> = [
        "script", "foreignobject", "image", "a", "animate", "animatemotion", "animatecolor",
        "animatetransform", "set", "iframe", "video", "audio", "handler", "listener", "discard",
    ]

    /// Well-formed XML whose root is `<svg baseProfile="tiny-ps">`, at most
    /// `maxBytes`, with no DTD or entity, no refused element, no event
    /// attribute, no link or `url()` outside the document, no `@import`.
    static func isAcceptable(_ data: Data) -> Bool {
        guard !data.isEmpty, data.count <= maxBytes,
              let text = String(data: data, encoding: .utf8)?.lowercased(),
              !text.contains("<!doctype"), !text.contains("<!entity"), !loads(text)
        else { return false }
        let checker = Checker()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = checker
        // The text again once character references are decoded (`&#64;import`).
        return parser.parse() && checker.ok && checker.sawRoot && !loads(checker.text.lowercased())
    }

    /// Lowercased text that imports, links out of the document or runs.
    private static func loads(_ text: String) -> Bool {
        text.contains("@import") || text.contains("javascript:")
            || text.range(of: #"url\(\s*['"]?\s*[^#'"\s]"#, options: .regularExpression) != nil
    }

    /// A `pixels`-square PNG of an acceptable SVG; nil otherwise.
    static func png(_ data: Data, pixels: Int = pixels) -> Data? {
        guard isAcceptable(data), let image = NSImage(data: data),
              image.size.width > 0, image.size.height > 0,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels), from: .zero,
                   operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    private final class Checker: NSObject, XMLParserDelegate {
        var ok = true
        var sawRoot = false
        /// Decoded attribute values and character data, for `loads`.
        var text = ""

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String] = [:]) {
            let name = (elementName.split(separator: ":").last.map(String.init) ?? elementName).lowercased()
            if !sawRoot {
                sawRoot = true
                guard name == "svg", attributes["baseProfile"]?.lowercased() == "tiny-ps" else { return refuse(parser) }
            }
            if SenderLogoSVG.refusedElements.contains(name) { return refuse(parser) }
            for (key, value) in attributes {
                text += value + "\n"
                let attribute = key.lowercased()
                if attribute.hasPrefix("on") { return refuse(parser) }
                if attribute == "href" || attribute.hasSuffix(":href"),
                   !value.trimmingCharacters(in: .whitespaces).hasPrefix("#") { return refuse(parser) }
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            text += String(decoding: CDATABlock, as: UTF8.self)
        }

        func parser(_ parser: XMLParser, foundProcessingInstructionWithTarget target: String, data: String?) {
            refuse(parser)
        }

        private func refuse(_ parser: XMLParser) {
            ok = false
            parser.abortParsing()
        }
    }
}

// MARK: - Storage

/// One domain's logo, or the mark that it has none (v105).
struct SenderLogoRecord: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    static let databaseTableName = "senderLogo"
    var domain: String
    /// 64 px PNG; nil: no BIMI logo for this domain (negative cache).
    var imageData: Data?
    var fetchedAt: Date
}

enum SenderLogoStore {
    /// Domains kept in all: the most recently fetched stay.
    static let maxStored = 1000
    /// A logo is looked up again after a week, a domain without one after a day.
    static let logoTTL: TimeInterval = 7 * 24 * 60 * 60
    static let noLogoTTL: TimeInterval = 24 * 60 * 60

    /// v105.
    static func createTable(_ db: Database) throws {
        try db.create(table: SenderLogoRecord.databaseTableName) { t in
            t.primaryKey("domain", .text)
            t.column("fetchedAt", .datetime).notNull()
            t.column("imageData", .blob)
        }
    }

    static func isDue(_ stored: SenderLogoRecord?, now: Date) -> Bool {
        guard let stored else { return true }
        let ttl = stored.imageData == nil ? noLogoTTL : logoTTL
        return now.timeIntervalSince(stored.fetchedAt) >= ttl
    }

    /// Keeps one answer, then drops the oldest rows past `maxStored`.
    static func save(_ db: Database, _ record: SenderLogoRecord, maxStored: Int = maxStored) throws {
        try record.save(db)
        try db.execute(sql: """
            DELETE FROM senderLogo WHERE rowid NOT IN (
                SELECT rowid FROM senderLogo ORDER BY fetchedAt DESC, rowid DESC LIMIT ?)
            """, arguments: [maxStored])
    }
}

// MARK: - Fetch

enum SenderLogoFetcher {
    enum Outcome: Equatable {
        case logo(Data)
        /// No usable logo: stored as such.
        case noLogo
        /// Offline, a timeout, a server error: not stored, asked next launch.
        case transient
    }

    /// The domain's logo as a PNG. `lookUp` gives TXT records (nil on a
    /// failure); the logo goes through the remote images' rules (https,
    /// public host, redirect guard) with BIMI's 32 KB cap.
    static func fetch(domain: String, lookUp: @Sendable (String) async -> [String]?,
                      transport: RemoteImageTransport) async -> Outcome {
        var logo: URL?
        for name in BIMIRecord.names(for: domain) {
            guard let records = await lookUp(name) else { return .transient }
            switch BIMIRecord.parse(records) {
            case .logo(let url): logo = url
            case .declined: return .noLogo
            case .absent: continue
            }
            break
        }
        guard let logo else { return .noLogo }
        let data: Data
        do {
            (data, _) = try await RemoteImageFetcher.download(
                logo.absoluteString, accept: "image/svg+xml", maxBytes: SenderLogoSVG.maxBytes, transport: transport)
        } catch {
            return RemoteImageFetcher.isRefusal(error) ? .noLogo : .transient
        }
        guard let png = SenderLogoSVG.png(data) else { return .noLogo }
        return .logo(png)
    }
}

// MARK: - Messages cached before v105

extension MessageAvatar {
    /// Stores the BIMI domain read again from Gmail's headers for a message
    /// whose pass was recorded without it; "" when it does not qualify.
    /// Nothing else changes, and a value already stored stays.
    static func storeSenderBimiDomain(_ db: Database, messageId: String, from g: GMessage) throws -> String? {
        let domain = MessageParser.bimiDomain(g) ?? ""
        try db.execute(sql: """
            UPDATE message SET senderBimiDomain = ?
            WHERE id = ? AND senderAuth = 1 AND senderBimiDomain IS NULL
            """, arguments: [domain, messageId])
        return db.changesCount > 0 ? domain : nil
    }
}

// MARK: - On screen

/// The logos on screen, by domain: read from the database, else fetched
/// once per launch for each domain shown.
@MainActor
@Observable
final class SenderLogos {
    private(set) var images: [String: NSImage] = [:]
    @ObservationIgnored private(set) var started: Set<String> = []

    @ObservationIgnored let database: @MainActor () -> any DatabaseWriter
    @ObservationIgnored let fetch: @Sendable (String) async -> SenderLogoFetcher.Outcome
    @ObservationIgnored let now: @MainActor () -> Date

    init(database: @escaping @MainActor () -> any DatabaseWriter,
         fetch: @escaping @Sendable (String) async -> SenderLogoFetcher.Outcome = { domain in
             await SenderLogoFetcher.fetch(domain: domain, lookUp: { await DNSText.query($0) },
                                           transport: .live)
         },
         now: @escaping @MainActor () -> Date = { Date() }) {
        self.database = database
        self.fetch = fetch
        self.now = now
    }

    /// The logo of `domain` (lowercased); nil while unknown or when it has
    /// none. Read from view bodies: the work starts in a task of its own.
    func logo(domain: String) -> NSImage? {
        let key = domain.lowercased()
        if started.insert(key).inserted { Task { await self.load(key) } }
        return images[key]
    }

    func load(_ domain: String) async {
        let stored = try? await database().read { try SenderLogoRecord.fetchOne($0, key: domain) }
        if let data = stored?.imageData, let image = NSImage(data: data) { images[domain] = image }
        guard SenderLogoStore.isDue(stored, now: now()) else { return }
        let outcome = await fetch(domain)
        let png: Data?
        switch outcome {
        case .transient: return
        case .noLogo: png = nil
        case .logo(let data): png = data
        }
        let record = SenderLogoRecord(domain: domain, imageData: png, fetchedAt: now())
        try? await database().write { try SenderLogoStore.save($0, record) }
        images[domain] = png.flatMap(NSImage.init(data:))
    }
}
