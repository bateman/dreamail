import XCTest

/// Settings → OpenPGP keys: a key's row says each thing once. The title
/// lists every user ID; "For …" names only the sending addresses the title
/// does not show; the "nobody has verified them" note is for keys that may
/// carry someone else's user IDs.
final class PGPKeyRowTests: XCTestCase {

    private let own = PGPKeySummary(key: PGPKeyReference(fingerprint: "CCCC 0000 TEST ONLY 0000 CCCC"),
                                    userIDs: ["Test User <test.user@example.org>"],
                                    hasSecretKey: true, created: nil, expires: nil, validity: .valid)

    private func withUserIDs(_ userIDs: [String]) -> PGPKeySummary {
        PGPKeySummary(key: own.key, userIDs: userIDs, hasSecretKey: true,
                      created: nil, expires: nil, validity: .valid)
    }

    func testForHidesTheAddressTheTitleShows() {
        XCTAssertEqual(PGPDisplay.forAddresses(own, identities: ["test.user@example.org": own.key]), [])
    }

    func testForFoldsASCIICase() {
        let key = withUserIDs(["Test User <Test.User@Example.ORG>"])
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
        XCTAssertEqual(PGPDisplay.forAddresses(withUserIDs([]), identities: ["test.user@example.org": own.key]),
                       ["test.user@example.org"])
    }

    /// Only the mailbox's address counts, not an address in the name part.
    func testForIgnoresAnAddressInTheName() {
        let identities = ["a@x.example": own.key, "b@y.example": own.key]
        for userID in ["a@x.example <b@y.example>", "\"a@x.example\" <b@y.example>"] {
            XCTAssertEqual(PGPDisplay.forAddresses(withUserIDs([userID]), identities: identities),
                           ["a@x.example"], userID)
        }
    }

    /// Unicode folding would map the Kelvin sign to "k" and hide the line.
    func testForIsNotHiddenByALookalike() {
        let key = withUserIDs(["Test <\u{212A}ate@example.org>"])
        XCTAssertEqual(PGPDisplay.forAddresses(key, identities: ["kate@example.org": own.key]),
                       ["kate@example.org"])
    }

    func testUnverifiedNote() {
        let bound = ["test.user@example.org": own.key]
        XCTAssertFalse(PGPDisplay.showsUnverifiedNote(own, identities: bound), "generated here")
        XCTAssertTrue(PGPDisplay.showsUnverifiedNote(own, identities: [:]), "secret key imported, no address")
        XCTAssertTrue(PGPDisplay.showsUnverifiedNote(FakeOpenPGPEngine.alice, identities: [:]), "someone else's")
    }
}
