import XCTest

/// Settings → OpenPGP keys: a key's row says each thing once. The title
/// lists every user ID; "For …" names only the sending addresses the title
/// does not show; the "nobody has verified them" note is for others' keys.
final class PGPKeyRowTests: XCTestCase {

    private let own = PGPKeySummary(key: PGPKeyReference(fingerprint: "CCCC 0000 TEST ONLY 0000 CCCC"),
                                    userIDs: ["Test User <test.user@example.org>"],
                                    hasSecretKey: true, created: nil, expires: nil, validity: .valid)

    func testForHidesTheAddressTheTitleShows() {
        let identities = ["test.user@example.org": own.key]
        XCTAssertEqual(PGPDisplay.forAddresses(own, identities: identities), [])
    }

    func testForComparesNormalizedAddresses() {
        let key = PGPKeySummary(key: own.key, userIDs: ["Test User <Test.User@Example.ORG>"],
                                hasSecretKey: true, created: nil, expires: nil, validity: .valid)
        XCTAssertEqual(PGPDisplay.forAddresses(key, identities: ["test.user@example.org": own.key]), [])
    }

    func testForShowsAnAliasAndOnlyThoseThatDiffer() {
        let identities = ["test.user@example.org": own.key,
                          "alias@example.net": own.key,
                          "another@example.com": own.key,
                          "someone.else@example.org": PGPKeyReference(fingerprint: "DDDD")]
        XCTAssertEqual(PGPDisplay.forAddresses(own, identities: identities),
                       ["alias@example.net", "another@example.com"])
    }

    func testForWithoutUserIDsShowsEveryAddress() {
        let bare = PGPKeySummary(key: own.key, userIDs: [], hasSecretKey: true,
                                 created: nil, expires: nil, validity: .valid)
        XCTAssertEqual(PGPDisplay.forAddresses(bare, identities: ["test.user@example.org": own.key]),
                       ["test.user@example.org"])
    }

    func testUnverifiedNoteOnlyForKeysWithoutTheSecretHalf() {
        XCTAssertFalse(PGPDisplay.showsUnverifiedNote(own))
        XCTAssertTrue(PGPDisplay.showsUnverifiedNote(FakeOpenPGPEngine.alice))
    }
}
