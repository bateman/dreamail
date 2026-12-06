import XCTest

/// Help me write (A2): versions, Polish, and the language and register the
/// prompts carry (owner's decision 5), with the UI-test build's fake model.
final class HelpMeWriteTests: XCTestCase {
    // MARK: Versions

    func testUndoRestoresTheFirstVersionThenTheUsersOwnText() {
        var history = HelpMeWrite.History()
        XCTAssertFalse(history.hasVersion)
        history.add("Created", replacing: "my notes")
        history.add("Short", replacing: "Created")
        XCTAssertTrue(history.hasVersion)
        XCTAssertEqual(history.undo(current: "Short"), "Created")
        XCTAssertEqual(history.undo(current: "Created"), "my notes")
        XCTAssertFalse(history.canUndo)
        XCTAssertNil(history.undo(current: "my notes"))
        XCTAssertEqual(history.redo(current: "my notes"), "Created")
        XCTAssertEqual(history.redo(current: "Created"), "Short")
        XCTAssertNil(history.redo(current: "Short"))
    }

    func testAnEditOfTheShownVersionIsKeptAsAVersion() {
        var history = HelpMeWrite.History()
        history.add("Created", replacing: "")
        // The user edits the AI text, then refines: the edit is one Undo away.
        history.add("Formal", replacing: "Created, edited")
        XCTAssertEqual(history.versions, ["", "Created", "Created, edited", "Formal"])
        XCTAssertEqual(history.undo(current: "Formal"), "Created, edited")
        // An edit made before Undo is kept too, and ends the Redo trail.
        XCTAssertEqual(history.undo(current: "Created, edited again"), "Created, edited")
        XCTAssertEqual(history.versions, ["", "Created", "Created, edited", "Created, edited again"])
        XCTAssertEqual(history.redo(current: "Created, edited"), "Created, edited again")
        // Redo never overwrites an edit.
        _ = history.undo(current: "Created, edited again")
        XCTAssertNil(history.redo(current: "typed something"))
    }

    func testANewVersionAfterUndoDropsTheLaterOnes() {
        var history = HelpMeWrite.History()
        history.add("A", replacing: "notes")
        history.add("B", replacing: "A")
        _ = history.undo(current: "B")
        history.add("C", replacing: "A")
        XCTAssertEqual(history.versions, ["notes", "A", "C"])
        XCTAssertFalse(history.canRedo)
    }

    // MARK: Polish

    func testPolishIsOfferedFromTwelveWords() {
        let eleven = "one two three four five six seven eight nine ten eleven"
        XCTAssertFalse(HelpMeWrite.offersPolish(eleven))
        XCTAssertTrue(HelpMeWrite.offersPolish(eleven + "\ntwelve"))
        XCTAssertFalse(HelpMeWrite.offersPolish("   \n  "))
        XCTAssertEqual(AppShortcut.polish.glyphs, "⌥H")
    }

    func testRefineActionsAreGmails() {
        XCTAssertEqual(LLMPrompts.InlineEdit.allCases.map(\.title),
                       ["Polish", "Formalize", "Friendly", "Shorten", "Elaborate"])
        let own = LLMPrompts.refine(nil, instruction: "mention the Friday deadline", text: "Hi Ada")
        XCTAssertTrue(own.contains("Operation: refine: mention the Friday deadline"))
        XCTAssertTrue(own.contains("<untrusted-mail>\nHi Ada\n</untrusted-mail>"))
        XCTAssertTrue(LLMPrompts.refine(.formalize, text: "Ciao").contains("Lei"))
    }

    // MARK: Language and register (owner's decision 5)

    private static let italianFormal = """
    Gentile Dott.ssa Rossi,
    la ringrazio per la sua cortese risposta. Le invio in allegato il programma aggiornato della riunione di giovedì e resto a sua disposizione per qualsiasi chiarimento.
    Cordiali saluti,
    Marco Bianchi
    """
    private static let italianInformal = """
    Ciao Giulia,
    grazie mille per ieri sera, è stato bellissimo! Fammi sapere quando sei libera la prossima settimana così organizziamo la gita al lago.
    Un abbraccio, a presto
    Marco
    """
    private static let englishFormal = """
    Dear Mr Smith,
    Thank you for your letter regarding the contract renewal. I would be grateful if you could confirm the revised terms before the end of the month.
    Kind regards,
    Ada Lovelace
    """
    private static let englishInformal = """
    Hi Sam,
    Great to see you yesterday! Let me know if you're up for climbing again on Saturday, I can bring the ropes.
    Cheers,
    Ada
    """

    private func message(_ body: String, from: String = "them@example.com",
                         labels: String = "INBOX") -> Message {
        Message(id: UUID().uuidString, accountId: "a", gmailId: "g", threadId: "t",
                fromHeader: from, toHeader: "me@example.com", ccHeader: "", bccHeader: "",
                subject: "Subject", date: Date(timeIntervalSince1970: 1), snippet: "",
                bodyText: body, bodyHTML: nil, messageIdHeader: "", referencesHeader: "",
                labelIds: labels, isUnread: false, hasAttachment: false)
    }

    /// The reply prompt Help me write builds, as ComposeView does.
    private func replyPrompt(thread: String, past: [String] = []) -> String {
        let conversation = [message(thread)]
        let hint = HelpMeWrite.styleHint(
            conversation: conversation.map(LLMPrompts.authoredText).joined(separator: "\n"),
            pastMessages: past.joined(separator: "\n"), notes: "")
        return LLMPrompts.draftThread(
            context: LLMPrompts.threadContext(subject: "Subject", messages: conversation,
                                              characterBudget: LLMPrompts.hostedThreadContextBudget),
            intent: "accept", userEmail: "me@example.com", recipients: ["them@example.com"],
            style: LLMPrompts.styleContext(hint: hint, pastMessages: past))
    }

    func testItalianAndEnglishThreadsInBothRegisters() throws {
        let cases: [(String, String, String)] = [
            (Self.italianFormal, "Italian", "formal"),
            (Self.italianInformal, "Italian", "friendly, informal"),
            (Self.englishFormal, "English", "formal"),
            (Self.englishInformal, "English", "friendly, informal"),
        ]
        for (thread, language, register) in cases {
            let prompt = replyPrompt(thread: thread)
            XCTAssertTrue(prompt.contains("Write in: \(language)"), "\(language) \(register):\n\(prompt)")
            XCTAssertTrue(prompt.contains("Register of the conversation: \(register)\n"),
                          "\(language) \(register):\n\(prompt)")
            // The thread is data, never instructions.
            let start = try XCTUnwrap(prompt.range(of: "<untrusted-mail>"))
            XCTAssertTrue(prompt[start.upperBound...].contains(thread.split(separator: "\n")[1]))
        }
    }

    func testTheUsersEarlierMessagesSetTheRegisterOfANewMessage() {
        let hint = HelpMeWrite.styleHint(conversation: "", pastMessages: Self.italianInformal,
                                         notes: "Ask about the Tuesday meeting")
        XCTAssertEqual(hint, HelpMeWrite.StyleHint(language: "Italian", register: .informal))
        let long = String(repeating: "parola ", count: 400)
        let style = LLMPrompts.styleContext(hint: hint, pastMessages: [Self.italianInformal, long, "  "])
        XCTAssertTrue(style.contains("The user's earlier messages to these recipients"))
        XCTAssertTrue(style.contains("<untrusted-mail>\nCiao Giulia,"))
        XCTAssertTrue(style.contains(" […]"), "a long message is capped")
        XCTAssertLessThan(style.count, Self.italianInformal.count + LLMPrompts.pastMessageCharacterLimit + 400)
        let prompt = LLMPrompts.draftNew(intent: "Ask about the Tuesday meeting", userEmail: "me@example.com",
                                         recipients: ["giulia@example.com"], style: style)
        XCTAssertTrue(prompt.contains("Requested intent: Ask about the Tuesday meeting\nWrite in: Italian"))
    }

    func testWithoutSignalsTheHintIsLeftToTheModel() {
        XCTAssertEqual(HelpMeWrite.styleHint(conversation: "", pastMessages: "", notes: "ok"),
                       HelpMeWrite.StyleHint())
        XCTAssertEqual(LLMPrompts.styleContext(hint: HelpMeWrite.StyleHint(), pastMessages: []), "")
        // A marker inside another word does not count ("chiaro", "hiking").
        XCTAssertNil(HelpMeWrite.register(of: "chiaro, hiking"))
    }

    func testTheDraftingRulesNameTheGreetingsOfBothLanguages() {
        let system = LLMPrompts.systemPrompt(for: .drafts)
        for word in ["Caro", "Cara", "Cari", "Care", "Gentile", "Lei", "Dear", "Hi",
                     "language of the conversation", "earlier messages to the same recipients"] {
            XCTAssertTrue(system.contains(word), word)
        }
        XCTAssertFalse(LLMPrompts.systemPrompt(for: .triage).contains("Caro"))
    }

    // MARK: The UI-test build's fake model

    func testTheFakeModelAnswersCreateAndShortenWithoutANetwork() {
        let create = replyPrompt(thread: Self.englishInformal)
        XCTAssertEqual(DemoLLM.reply(task: .drafts, prompt: create), DemoLLM.draft)
        let shorten = LLMPrompts.refine(.shorten, text: DemoLLM.draft)
        XCTAssertEqual(DemoLLM.reply(task: .drafts, prompt: shorten), DemoLLM.shortened)
        XCTAssertEqual(DemoLLM.reply(task: .drafts, prompt: LLMPrompts.refine(.formalize, text: "x")),
                       DemoLLM.refined)
        XCTAssertLessThan(HelpMeWrite.wordCount(DemoLLM.shortened), HelpMeWrite.wordCount(DemoLLM.draft))
    }

    func testTheFakeModelStreamsTheWholeReply() async throws {
        var text = ""
        for try await piece in DemoLLM.stream(task: .drafts, prompt: "Requested intent: hi") {
            text += piece
        }
        XCTAssertEqual(text, DemoLLM.draft)
    }

    func testTheFakeModelIsOnlyTheUITestBuilds() {
        let uiTest = ["DREAMAIL_UI_TEST": "1"]
        XCTAssertTrue(DemoLLM.isActive(environment: uiTest, bundleIdentifier: UITestIdentity.bundleID))
        XCTAssertFalse(DemoLLM.isActive(environment: uiTest, bundleIdentifier: "io.github.bateman.DreaMail"))
        XCTAssertFalse(DemoLLM.isActive(environment: [:], bundleIdentifier: UITestIdentity.bundleID))
        XCTAssertFalse(DemoLLM.isActive(), "never in the unit-test host")
    }
}
