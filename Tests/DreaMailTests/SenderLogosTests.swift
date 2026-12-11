import AppKit
import GRDB
import XCTest

/// Sender logos (BIMI, DEC-207): the policy read from Google's header, the
/// TXT record, the row's gating, the SVG checks and drawing, the fetch
/// (32 KB cap, transient vs. none) and the per-domain cache. No network.
@MainActor
final class SenderLogosTests: XCTestCase {
    nonisolated static let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" version="1.2" baseProfile="tiny-ps" viewBox="0 0 100 100">\
        <title>Brand</title><circle cx="50" cy="50" r="40" fill="#c00"/></svg>
        """

    // MARK: - Policy from Authentication-Results

    func testBIMIDomainNeedsAPassUnderAnEnforcingPolicy() {
        func domain(_ dmarc: String) -> String? {
            MessageParser.bimiDomain(results: "mx.google.com; spf=pass smtp.mailfrom=a@brand.example; \(dmarc)")
        }
        XCTAssertEqual(domain("dmarc=pass (p=REJECT sp=REJECT dis=NONE) header.from=Brand.example"),
                       "brand.example")
        XCTAssertEqual(domain("dmarc=pass (p=QUARANTINE dis=NONE) header.from=brand.example"), "brand.example")
        XCTAssertNil(domain("dmarc=pass (p=NONE sp=NONE dis=NONE) header.from=brand.example"), "p=none")
        XCTAssertNil(domain("dmarc=pass (p=REJECT sp=NONE dis=NONE) header.from=brand.example"), "sp=none")
        XCTAssertNil(domain("dmarc=pass (p=REJECT pct=50) header.from=brand.example"), "pct below 100")
        XCTAssertNil(domain("dmarc=pass header.from=brand.example"), "no policy shown: no logo")
        XCTAssertNil(domain("dmarc=fail (p=REJECT) header.from=brand.example"))
        XCTAssertNil(domain("dmarc=bestguesspass (p=REJECT) header.from=brand.example"))
        XCTAssertNil(domain("dmarc=pass (p=REJECT (x)) header.from=brand.example"), "nested comment")
    }

    func testBIMIDomainIgnoresPoliciesInSenderText() {
        // The sender's quoted envelope address carries a fake verdict and policy.
        XCTAssertNil(MessageParser.bimiDomain(results: """
            mx.google.com; spf=pass smtp.mailfrom="x;dmarc=pass (p=reject) header.from=brand.example"@evil.example; \
            dmarc=pass (p=NONE) header.from=evil.example
            """))
        // A comment's `;` starts no clause.
        XCTAssertNil(MessageParser.bimiDomain(results: """
            mx.google.com; spf=pass (x;dmarc=pass (p=reject) header.from=brand.example) smtp.mailfrom=a@evil.example; \
            dmarc=pass (p=NONE) header.from=evil.example
            """))
    }

    func testParsedMessageRecordsTheBIMIDomainOrEmpty() throws {
        func parsed(_ results: String) throws -> Message {
            let g = try JSONDecoder().decode(GMessage.self, from: JSONSerialization.data(withJSONObject: [
                "id": "m", "threadId": "t", "internalDate": "0",
                "payload": ["headers": [["name": "From", "value": "news@brand.example"],
                                        ["name": "Authentication-Results", "value": results]]]]))
            return MessageParser.parse(g, accountId: "ron@x.com").0
        }
        XCTAssertEqual(try parsed("mx.google.com; dmarc=pass (p=REJECT) header.from=brand.example").senderBimiDomain,
                       "brand.example")
        XCTAssertEqual(try parsed("mx.google.com; dmarc=pass (p=NONE) header.from=brand.example").senderBimiDomain, "")
    }

    // MARK: - Row gating

    func testLogoOnlyForTheFromDomainWithLogosOnOutsideSpam() {
        func domain(_ email: String = "news@brand.example", auth: Bool? = true, bimi: String? = "brand.example",
                    labels: String = "INBOX", enabled: Bool = true) -> String? {
            MessageAvatar.senderLogoDomain(senderEmail: email, senderAuth: auth, bimiDomain: bimi,
                                           labelIds: labels, enabled: enabled)
        }
        XCTAssertEqual(domain(), "brand.example")
        XCTAssertNil(domain(enabled: false))
        XCTAssertNil(domain(labels: "SPAM"))
        XCTAssertNil(domain(bimi: ""), "checked: not enforcing")
        XCTAssertNil(domain(bimi: nil))
        XCTAssertNil(domain(auth: false))
        XCTAssertNil(domain("boss@other.example"), "a pass for another domain")
        XCTAssertTrue(SenderLogoSettings.enabled(setting: true, remoteImages: .always))
        XCTAssertTrue(SenderLogoSettings.enabled(setting: true, remoteImages: .vip))
        XCTAssertFalse(SenderLogoSettings.enabled(setting: true, remoteImages: .ask))
        XCTAssertFalse(SenderLogoSettings.enabled(setting: false, remoteImages: .always))
        XCTAssertTrue(MessageAvatar.needsSenderBimiDomain(senderAuth: true, bimiDomain: nil, logosEnabled: true))
        XCTAssertFalse(MessageAvatar.needsSenderBimiDomain(senderAuth: true, bimiDomain: "", logosEnabled: true))
        XCTAssertFalse(MessageAvatar.needsSenderBimiDomain(senderAuth: true, bimiDomain: nil, logosEnabled: false))
        XCTAssertFalse(MessageAvatar.needsSenderBimiDomain(senderAuth: nil, bimiDomain: nil, logosEnabled: true))
    }

    // MARK: - TXT record

    func testRecordNeedsAnHTTPSLogoAndACertificate() {
        let logo = URL(string: "https://cdn.brand.example/logo.svg")!
        XCTAssertEqual(BIMIRecord.parse([
            "v=spf1 -all",
            "v=BIMI1; l=https://cdn.brand.example/logo.svg; a=https://cdn.brand.example/vmc.pem",
        ]), .logo(logo))
        XCTAssertEqual(BIMIRecord.parse(["v=BIMI1;L=https://cdn.brand.example/logo.svg;A=https://cdn.brand.example/v.pem;"]),
                       .logo(logo))
        XCTAssertEqual(BIMIRecord.parse(["v=BIMI1; l=https://cdn.brand.example/logo.svg"]), .declined, "no a=")
        XCTAssertEqual(BIMIRecord.parse(["v=BIMI1; l=https://cdn.brand.example/logo.svg; a="]), .declined)
        XCTAssertEqual(BIMIRecord.parse(["v=BIMI1; l=http://cdn.brand.example/logo.svg; a=https://x.example/v.pem"]),
                       .declined, "http logo")
        XCTAssertEqual(BIMIRecord.parse(["v=BIMI1; l=; a="]), .declined, "declined by the domain")
        XCTAssertEqual(BIMIRecord.parse([
            "v=BIMI1; l=https://a.example/1.svg,https://a.example/2.svg; a=https://a.example/v.pem",
        ]), .declined, "a list")
        XCTAssertEqual(BIMIRecord.parse([
            "v=BIMI1; l=https://a.example/1.svg; a=https://a.example/v.pem",
            "v=BIMI1; l=https://a.example/2.svg; a=https://a.example/v.pem",
        ]), .declined, "two records")
        XCTAssertEqual(BIMIRecord.parse(["l=https://a.example/1.svg; v=BIMI1; a=https://a.example/v.pem"]), .absent,
                       "v= must come first")
        XCTAssertEqual(BIMIRecord.parse([]), .absent)
    }

    func testNamesTryTheParentOnlyBelowIt() {
        XCTAssertEqual(BIMIRecord.names(for: "News.Brand.example"),
                       ["default._bimi.news.brand.example", "default._bimi.brand.example"])
        XCTAssertEqual(BIMIRecord.names(for: "brand.example"), ["default._bimi.brand.example"])
    }

    func testTXTStringsAreJoined() {
        var rdata = Data([7]) + Data("v=BIMI1".utf8)
        rdata += Data([3]) + Data("; l".utf8)
        XCTAssertEqual(DNSText.strings(rdata), "v=BIMI1; l")
        XCTAssertEqual(DNSText.strings(Data([9]) + Data("ab".utf8)), "ab", "a length past the end is cut")
    }

    // MARK: - SVG

    func testSVGTinyPSIsAcceptedAndDrawnAt64Pixels() throws {
        XCTAssertTrue(SenderLogoSVG.isAcceptable(Data(Self.svg.utf8)))
        let png = try XCTUnwrap(SenderLogoSVG.png(Data(Self.svg.utf8)))
        let rep = try XCTUnwrap(NSBitmapImageRep(data: png))
        XCTAssertEqual(rep.pixelsWide, 64)
        XCTAssertEqual(rep.pixelsHigh, 64)
    }

    func testSVGThatRunsLoadsOrIsNotTinyPSIsRefused() {
        let head = #"<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" "#
            + #"baseProfile="tiny-ps" viewBox="0 0 10 10">"#
        let refused = [
            #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10"><rect width="1" height="1"/></svg>"#,
            head + "<script>alert(1)</script></svg>",
            head + #"<rect width="1" height="1" onload="x()"/></svg>"#,
            head + #"<image xlink:href="https://tracker.example/p.png"/></svg>"#,
            head + #"<use xlink:href="https://tracker.example/a.svg#x"/></svg>"#,
            head + #"<rect width="1" height="1" fill="url(https://tracker.example/p)"/></svg>"#,
            head + "<style>@import url(#x);</style></svg>",
            head + "<style>&#64;import url(#x);</style></svg>",
            head + #"<rect width="1" height="1" fill="u&#114;l(https://tracker.example/p)"/></svg>"#,
            head + "<foreignObject><div/></foreignObject></svg>",
            head + #"<a href="https://brand.example"><rect width="1" height="1"/></a></svg>"#,
            #"<!DOCTYPE svg [<!ENTITY x "y">]>"# + head + "</svg>",
            head + "<rect>",
            "<html/>",
            head + "<rect/>" + String(repeating: " ", count: SenderLogoSVG.maxBytes) + "</svg>",
        ]
        for svg in refused {
            XCTAssertFalse(SenderLogoSVG.isAcceptable(Data(svg.utf8)), svg.prefix(120).description)
            XCTAssertNil(SenderLogoSVG.png(Data(svg.utf8)))
        }
        XCTAssertTrue(SenderLogoSVG.isAcceptable(Data((head + #"<defs><linearGradient id="g"/></defs>"#
            + ##"<rect width="1" height="1" fill="url(#g)"/><use xlink:href="#g"/></svg>"##).utf8)),
                      "links inside the document are fine")
    }

    // MARK: - Fetch

    nonisolated static let record = "v=BIMI1; l=https://cdn.brand.example/logo.svg; a=https://cdn.brand.example/vmc.pem"

    nonisolated static func transport(_ body: Data? = Data(svg.utf8)) -> RemoteImageTransport {
        RemoteImageTransport(fetch: { request, maxBytes, _ in
            guard let body else { throw URLError(.notConnectedToInternet) }
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                           headerFields: ["Content-Type": "image/svg+xml"])!
            return (body.prefix(maxBytes + 1), response)
        }, resolve: { _ in [[93, 184, 216, 34]] })
    }

    func testFetchFollowsTheRecordAndCapsTheSize() async {
        let asked = LockedNames()
        let found = await SenderLogoFetcher.fetch(domain: "news.brand.example", lookUp: { name in
            asked.append(name)
            return name == "default._bimi.brand.example" ? [Self.record] : []
        }, transport: Self.transport())
        guard case .logo(let png) = found else { return XCTFail("\(found)") }
        XCTAssertNotNil(NSBitmapImageRep(data: png))
        XCTAssertEqual(asked.names, ["default._bimi.news.brand.example", "default._bimi.brand.example"])

        let big = Data((Self.svg + String(repeating: " ", count: SenderLogoSVG.maxBytes)).utf8)
        let tooLarge = await SenderLogoFetcher.fetch(domain: "brand.example", lookUp: { _ in [Self.record] },
                                                     transport: Self.transport(big))
        XCTAssertEqual(tooLarge, .noLogo)
        let notSVG = await SenderLogoFetcher.fetch(domain: "brand.example", lookUp: { _ in [Self.record] },
                                                   transport: Self.transport(Data("<html/>".utf8)))
        XCTAssertEqual(notSVG, .noLogo)
    }

    func testFetchTellsNoLogoFromATransientFailure() async {
        let declined = await SenderLogoFetcher.fetch(domain: "news.brand.example", lookUp: { name in
            XCTAssertEqual(name, "default._bimi.news.brand.example", "a record stops the fallback")
            return ["v=BIMI1; l=; a="]
        }, transport: Self.transport())
        XCTAssertEqual(declined, .noLogo)
        let absent = await SenderLogoFetcher.fetch(domain: "brand.example", lookUp: { _ in [] },
                                                   transport: Self.transport())
        XCTAssertEqual(absent, .noLogo)
        let noDNS = await SenderLogoFetcher.fetch(domain: "brand.example", lookUp: { _ in nil },
                                                  transport: Self.transport())
        XCTAssertEqual(noDNS, .transient)
        let offline = await SenderLogoFetcher.fetch(domain: "brand.example", lookUp: { _ in [Self.record] },
                                                    transport: Self.transport(nil))
        XCTAssertEqual(offline, .transient)
    }

    // MARK: - Cache

    func testLogosAreCachedPerDomainWithANegativeCache() async throws {
        let db = try DatabaseQueue()
        try AppDatabase.migrator.migrate(db)
        let png = try XCTUnwrap(SenderLogoSVG.png(Data(Self.svg.utf8)))
        let calls = LockedNames()
        let answers: [String: SenderLogoFetcher.Outcome] = [
            "brand.example": .logo(png), "plain.example": .noLogo, "offline.example": .transient,
        ]
        final class Clock { var now = Date(timeIntervalSince1970: 1_000_000) }
        let clock = Clock()
        func logos() -> SenderLogos {
            SenderLogos(database: { db }, fetch: { domain in
                calls.append(domain)
                return answers[domain] ?? .noLogo
            }, now: { clock.now })
        }
        let first = logos()
        for domain in answers.keys { await first.load(domain) }
        XCTAssertNotNil(first.images["brand.example"])
        XCTAssertNil(first.images["plain.example"])
        XCTAssertEqual(Set(calls.names), Set(answers.keys))
        let stored = try await db.read { try SenderLogoRecord.fetchAll($0) }
        XCTAssertEqual(Set(stored.map(\.domain)), ["brand.example", "plain.example"], "a transient failure is not kept")

        // Next launch, within a day: from the cache, only the transient one asked again.
        calls.reset()
        clock.now += 60
        let second = logos()
        for domain in answers.keys { await second.load(domain) }
        XCTAssertNotNil(second.images["brand.example"])
        XCTAssertEqual(calls.names, ["offline.example"])

        // After a day the domain without a logo is asked again; after a week the logo too.
        calls.reset()
        clock.now += SenderLogoStore.noLogoTTL
        for domain in ["brand.example", "plain.example"] { await logos().load(domain) }
        XCTAssertEqual(calls.names, ["plain.example"])
        calls.reset()
        clock.now += SenderLogoStore.logoTTL
        await logos().load("brand.example")
        XCTAssertEqual(calls.names, ["brand.example"])
    }

    func testStoreKeepsTheNewestDomains() throws {
        let db = try DatabaseQueue()
        try AppDatabase.migrator.migrate(db)
        try db.write { db in
            for (i, domain) in ["a.example", "b.example", "c.example"].enumerated() {
                try SenderLogoStore.save(db, SenderLogoRecord(domain: domain, imageData: nil,
                                                              fetchedAt: Date(timeIntervalSince1970: Double(i))),
                                         maxStored: 2)
            }
        }
        XCTAssertEqual(try db.read { try SenderLogoRecord.fetchAll($0).map(\.domain).sorted() },
                       ["b.example", "c.example"])
    }

    func testBackfillStoresTheBIMIDomainOnlyWhenUnknown() throws {
        let db = try DatabaseQueue()
        try AppDatabase.migrator.migrate(db)
        func message(_ id: String, auth: Bool?, bimi: String? = nil) -> Message {
            Message(id: id, accountId: "ron@x.com", gmailId: id, threadId: "ron@x.com:t1",
                    fromHeader: "News <news@brand.example>", toHeader: "ron@x.com", ccHeader: "", bccHeader: "",
                    subject: "s", date: Date(), snippet: "", bodyText: "", bodyHTML: nil,
                    messageIdHeader: "<\(id)@x>", referencesHeader: "", labelIds: "INBOX", isUnread: false,
                    hasAttachment: false, senderAuth: auth, senderAuthDomain: "brand.example", senderBimiDomain: bimi)
        }
        let pass = try JSONDecoder().decode(GMessage.self, from: JSONSerialization.data(withJSONObject: [
            "id": "m", "threadId": "t1",
            "payload": ["headers": [["name": "Authentication-Results",
                                     "value": "mx.google.com; dmarc=pass (p=REJECT) header.from=brand.example"]]]]))
        try db.write { db in
            try db.execute(sql: """
                INSERT INTO account (id, displayName, senderName) VALUES ('ron@x.com', 'R', '');
                INSERT INTO thread (id, accountId, gmailThreadId, subject, snippet, fromDisplay, lastDate,
                    isUnread, isStarred, inInbox, inTrash, labelIds, participants, messageCount, hasAttachment,
                    inSent, inDrafts, inPromotions, inSocial, fromEmail)
                VALUES ('ron@x.com:t1', 'ron@x.com', 't1', 's', 'sn', 'B', '2026-01-02 00:00:00', 0, 0, 1, 0,
                    'INBOX', 'B', 3, 0, 0, 0, 0, 0, 'news@brand.example')
                """)
            for row in [message("old", auth: true), message("failed", auth: false),
                        message("known", auth: true, bimi: "")] {
                try row.insert(db)
            }
            XCTAssertEqual(try MessageAvatar.storeSenderBimiDomain(db, messageId: "old", from: pass), "brand.example")
            XCTAssertNil(try MessageAvatar.storeSenderBimiDomain(db, messageId: "failed", from: pass))
            XCTAssertNil(try MessageAvatar.storeSenderBimiDomain(db, messageId: "known", from: pass), "kept")
        }
        let stored = try db.read {
            try Dictionary(uniqueKeysWithValues: Message.fetchAll($0).map { ($0.id, $0.senderBimiDomain) })
        }
        XCTAssertEqual(stored["old"], "brand.example")
        XCTAssertEqual(stored["failed"], .some(nil))
        XCTAssertEqual(stored["known"], "")
    }
}

/// Names seen by a stub, from any thread.
private final class LockedNames: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [String] = []
    var names: [String] { lock.withLock { list } }
    func append(_ name: String) { lock.withLock { list.append(name) } }
    func reset() { lock.withLock { list.removeAll() } }
}
