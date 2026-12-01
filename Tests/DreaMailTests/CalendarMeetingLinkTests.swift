import XCTest

/// The invitation's description and meeting link carried into the imported
/// event, as Gmail keeps them. Synthetic invitations only.
final class CalendarMeetingLinkTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!

    private func ics(_ extra: [String]) -> String {
        (["BEGIN:VCALENDAR", "METHOD:REQUEST", "BEGIN:VEVENT", "UID:uid-link@example.com",
          "SUMMARY:Sync", "DTSTART:20260105T100000Z", "DTEND:20260105T110000Z",
          "ORGANIZER:mailto:org@example.com", "ATTENDEE:mailto:guest@example.com"]
         + extra + ["END:VEVENT", "END:VCALENDAR"]).joined(separator: "\r\n")
    }

    private func body(_ extra: [String]) throws -> [String: Any] {
        let invite = try XCTUnwrap(CalendarInvite.parse(ics(extra)))
        return try XCTUnwrap(CalendarInvitePlan.importBody(CalendarInviteFacts(invite),
                                                           ownerEmail: "guest@example.com", zone: utc))
    }

    private func facts(_ extra: [String]) throws -> CalendarInviteFacts {
        CalendarInviteFacts(try XCTUnwrap(CalendarInvite.parse(ics(extra))))
    }

    func testTeamsInvitationKeepsTheJoinLinkInPlaceAndDescription() throws {
        let join = "https://teams.microsoft.com/l/meetup-join/19%3ameeting_TEST%40thread.v2/0?context=%7b%7d"
        let b = try body([
            "LOCATION:Microsoft Teams Meeting",
            "DESCRIPTION:Join on your computer\\nClick here to join the meeting<\(join)>\\n"
                + "Meeting ID: 000 000 000\\nLearn more<https://aka.ms/JoinTeamsMeeting>",
            "X-MICROSOFT-SKYPETEAMSMEETINGURL:\(join)",
        ])
        XCTAssertEqual(b["location"] as? String, "Microsoft Teams Meeting \(join)",
                       "the place's text stays, the link follows it")
        let description = try XCTUnwrap(b["description"] as? String)
        XCTAssertTrue(description.hasPrefix("Join on your computer\nClick here"), "lines kept")
        XCTAssertTrue(description.contains("Click here to join the meeting \(join)\n"),
                      "Outlook's text<link> stays visible as text and link")
        XCTAssertTrue(description.contains("Learn more https://aka.ms/JoinTeamsMeeting"))
        XCTAssertFalse(description.contains("<"), "no tag reaches Calendar's HTML")
        XCTAssertTrue(description.contains("Meeting ID: 000 000 000"))
        XCTAssertEqual(description.components(separatedBy: join).count, 2, "the link is not added twice")
        XCTAssertNil(b["conferenceData"], "only Meet gets a conference")
    }

    func testTeamsLinkFoundInTheDescriptionAlone() throws {
        let join = "https://teams.microsoft.com/l/meetup-join/abc"
        let f = try facts([
            "LOCATION:Microsoft Teams Meeting",
            "X-MICROSOFT-ONLINEMEETINGCONFLINK:conf:sip:someone@example.com;gruu",
            "DESCRIPTION:Help<https://www.example.com/help> Join<\(join)>.",
        ])
        XCTAssertEqual(f.meetingLink, join, "a help page is not the meeting; conf:sip is not https")
    }

    func testZoomLinkInLocationStaysAsTheLocation() throws {
        let zoom = "https://example.zoom.us/j/1234567890?pwd=TEST"
        let b = try body(["LOCATION:\(zoom)", "DESCRIPTION:Meeting ID: 123 456 7890\\nPasscode: TEST"])
        XCTAssertEqual(b["location"] as? String, zoom)
        XCTAssertEqual(b["description"] as? String, "Meeting ID: 123 456 7890\nPasscode: TEST\n\n\(zoom)",
                       "the link is added to a description that lacked it")
        XCTAssertNil(b["conferenceData"])
    }

    func testMeetLinkBecomesTheConferenceWithoutCreatingOne() throws {
        let b = try body(["X-GOOGLE-CONFERENCE:https://meet.google.com/abc-defg-hij"])
        XCTAssertNil(b["location"], "as Gmail: the Join button, not the place, carries a Meet link")
        XCTAssertEqual(b["description"] as? String, "https://meet.google.com/abc-defg-hij")
        let conference = try XCTUnwrap(b["conferenceData"] as? [String: Any])
        XCTAssertNil(conference["createRequest"], "never a new conference")
        XCTAssertEqual(conference["conferenceId"] as? String, "abc-defg-hij")
        XCTAssertEqual((conference["conferenceSolution"] as? [String: [String: String]])?["key"]?["type"],
                       "hangoutsMeet")
        XCTAssertEqual((conference["entryPoints"] as? [[String: String]])?.first?["uri"],
                       "https://meet.google.com/abc-defg-hij")

        let plain = try XCTUnwrap(CalendarInvitePlan.importBody(
            try facts(["X-GOOGLE-CONFERENCE:https://meet.google.com/abc-defg-hij"]),
            ownerEmail: "guest@example.com", zone: utc, conference: false))
        XCTAssertNil(plain["conferenceData"])
        XCTAssertEqual(plain["location"] as? String, "https://meet.google.com/abc-defg-hij")

        XCTAssertNil(CalendarMeetingLink.meetConference("https://meet.google.com/not-a-code"))
        XCTAssertNil(CalendarMeetingLink.meetConference("https://meet.google.com.example.com/abc-defg-hij"))
    }

    func testUnsafeLinksAreIgnored() throws {
        let f = try facts([
            "X-MICROSOFT-SKYPETEAMSMEETINGURL:javascript:alert(1)",
            "X-GOOGLE-CONFERENCE:http://meet.google.com/abc-defg-hij",
            "URL:data:text/html;base64,AAAA",
            "LOCATION:Room 4 https://teams.microsoft.com@attacker.example.com/x",
            "DESCRIPTION:https://zoom.us/j/1\"onmouseover=x and https://attacker.example.com/zoom.us",
        ])
        XCTAssertEqual(f.meetingLink, "https://zoom.us/j/1", "the quote ends the link")

        let none = try facts(["URL:javascript:alert(1)", "LOCATION:Room 4",
                              "DESCRIPTION:see https://attacker.example.com/teams.microsoft.com"])
        XCTAssertNil(none.meetingLink, "an unknown host in a description is not the meeting")
        let b = try XCTUnwrap(CalendarInvitePlan.importBody(none, ownerEmail: "guest@example.com", zone: utc))
        XCTAssertEqual(b["location"] as? String, "Room 4")

        XCTAssertNil(CalendarMeetingLink.https("https://user:pw@zoom.us/j/1"))
        XCTAssertNil(CalendarMeetingLink.https("https://zoom.us/j/1 x"))
        XCTAssertNil(CalendarMeetingLink.https("HTTPS://zoom.us/<script>"))
        XCTAssertNil(CalendarMeetingLink.https("https://" + String(repeating: "a", count: 2_100) + ".com"))
        XCTAssertNil(CalendarMeetingLink.https("https://192.168.0.1/j/1"), "no IP address")
        XCTAssertNil(CalendarMeetingLink.https("https://[::1]/j/1"))
        XCTAssertNotNil(CalendarMeetingLink.https("https://zoom.us/j/1"))

        var forged = try facts([])
        forged.meetingLinkValues = ["X-GOOGLE-CONFERENCE": "javascript:alert(1)"]
        XCTAssertNil(forged.meetingLink)
        let forgedBody = try XCTUnwrap(CalendarInvitePlan.importBody(forged, ownerEmail: "guest@example.com",
                                                                     zone: utc))
        XCTAssertNil(forgedBody["description"])
    }

    /// `URL` and LOCATION may name any page (a map, an agenda): only a
    /// conferencing link there is the meeting.
    func testOnlyConferencingLinksCountFromURLAndLocation() throws {
        let zoom = "https://example.zoom.us/j/1"
        let f = try facts(["URL:https://agenda.example.com/sync",
                           "LOCATION:https://maps.example.com/?q=Room+4",
                           "DESCRIPTION:Join: \(zoom)"])
        XCTAssertEqual(f.meetingLink, zoom)
        let b = try XCTUnwrap(CalendarInvitePlan.importBody(f, ownerEmail: "guest@example.com", zone: utc))
        XCTAssertEqual(b["location"] as? String, "https://maps.example.com/?q=Room+4",
                       "a place that has a link keeps it alone")
        XCTAssertEqual(try facts(["URL:\(zoom)"]).meetingLink, zoom)
    }

    /// Calendar renders the description as HTML: the sender's markup is
    /// shown as text, never as a link whose text and target differ.
    func testDescriptionMarkupIsEscaped() throws {
        let b = try body([#"DESCRIPTION:<a href="http://evil.example/login">https://teams.microsoft.com/l/x</a> & more"#])
        let description = try XCTUnwrap(b["description"] as? String)
        XCTAssertFalse(description.contains("<"))
        XCTAssertTrue(description.hasPrefix("&lt;a href=\"http://evil.example/login\"&gt;"))
        XCTAssertTrue(description.contains("&lt;/a&gt; &amp; more"))
    }

    func testFoldedLinesAndEscapes() throws {
        let f = try facts([
            "X-MICROSOFT-SKYPETEAMSMEETINGURL:https://teams.microsoft.com/l/meetup-join/19%3ameeting",
            " _FOLDED%40thread.v2/0",
            "DESCRIPTION:Dial in\\, then press 1\\; passcode 42",
        ])
        XCTAssertEqual(f.meetingLink, "https://teams.microsoft.com/l/meetup-join/19%3ameeting_FOLDED%40thread.v2/0")
        let b = try XCTUnwrap(CalendarInvitePlan.importBody(f, ownerEmail: "guest@example.com", zone: utc))
        XCTAssertTrue((b["description"] as? String)?.hasPrefix("Dial in, then press 1; passcode 42") == true)
    }

    /// A place holding the link is not cut short before the import.
    @MainActor
    func testImportableKeepsALongLinkInThePlace() throws {
        let zoom = "https://example.zoom.us/j/1234567890?pwd=" + String(repeating: "A", count: 250)
        let f = try facts(["LOCATION:\(zoom)"])
        let safe = CalendarIntegration.importable(f)
        XCTAssertEqual(safe.location, zoom)
        let b = try XCTUnwrap(CalendarInvitePlan.importBody(safe, ownerEmail: "guest@example.com", zone: utc))
        XCTAssertEqual(b["location"] as? String, zoom, "not added twice")
        XCTAssertEqual(CalendarIntegration.importable(try facts(["LOCATION:" + String(repeating: "r", count: 300)]))
            .location.count, CalendarIntegration.importTextLimit + 1)
    }

    func testOversizeDescriptionIsCappedAndCleaned() throws {
        let long = String(repeating: "x", count: 30_000)
        let b = try body(["DESCRIPTION:\u{202E}line\u{200B} one\u{E0041}\\n\u{0007}\(long)"])
        let description = try XCTUnwrap(b["description"] as? String)
        XCTAssertEqual(description.count, CalendarMeetingLink.maxDescriptionLength + 1, "capped with …")
        XCTAssertTrue(description.hasPrefix("line one\nxxx"),
                      "bidi override, zero-width space, tag character and BEL dropped, line kept")
        XCTAssertTrue(description.hasSuffix("…"))
        XCTAssertEqual(CalendarInvite.textSafe("a\u{200D}b", limit: 10), "a\u{200D}b", "emoji joiner kept")
    }

    /// One character with endless combining marks is still bounded.
    func testCapsCountUnicodeScalars() {
        let heavy = "e" + String(repeating: "\u{0301}", count: 50_000)
        XCTAssertEqual(heavy.count, 1)
        XCTAssertEqual(CalendarInvite.textSafe(heavy, limit: 100), "…", "the whole character does not fit")
        XCTAssertEqual(CalendarInvite.scalarPrefix("ab" + heavy, limit: 100), "ab")
        XCTAssertEqual(CalendarInvite.displaySafe("abcdef", limit: 3), "abc…")
    }

    /// Google refusing the copied Meet conference does not lose the import.
    func testRefusedConferenceFallsBackToAPlainImport() async throws {
        let net = CalendarStubTransport()
        net.respond = { request, _ in
            (request.url?.query ?? "").contains("conferenceDataVersion=1")
                ? (400, #"{"error":{"errors":[{"reason":"invalid"}]}}"#, [:])
                : (200, #"{"id":"new1","iCalUID":"uid-link@example.com"}"#, [:])
        }
        let tokens = CalendarTokenSource(accountId: "guest@example.com", enabled: true,
                                         readRefreshToken: CalendarStubKeychain().reader,
                                         refresh: { _ in ("t", 3600) })
        let client = CalendarClient(grant: CalendarGrant(scopes: Set(CalendarScope.recommended)),
                                    tokens: tokens, transport: net.transport)
        let event = try await client.importEvent(
            calendarId: "primary", facts: try facts(["X-GOOGLE-CONFERENCE:https://meet.google.com/abc-defg-hij"]),
            ownerEmail: "guest@example.com", zone: utc)
        XCTAssertEqual(event.id, "new1")
        XCTAssertEqual(net.requests.count, 2)
        let second = try XCTUnwrap(JSONSerialization.jsonObject(with: net.requests[1].httpBody ?? Data())
                                   as? [String: Any])
        XCTAssertNil(second["conferenceData"])
        XCTAssertEqual(second["location"] as? String, "https://meet.google.com/abc-defg-hij",
                       "without the Join button the link goes back in the place")
    }
}
