import Foundation

/// The model of the UI-test build: canned text, never the network. With the
/// AI switch on (`make ui-test UI_AI=1`), every one-shot request of a
/// UI-test launch ends here, so the AI UI tests run without a provider.
enum DemoLLM {
    static func isActive(environment: [String: String] = ProcessInfo.processInfo.environment,
                         bundleIdentifier: String? = Bundle.main.bundleIdentifier) -> Bool {
        UITestIdentity.allowsStateReset(environment: environment, bundleIdentifier: bundleIdentifier)
    }

    static let draft = """
    Hi Ada,

    Thanks for the update on the launch plan. The new timeline works for me, and I will send the revised budget by Friday so we can review it together next week.

    Best,
    You
    """
    static let shortened = "Hi Ada, the new timeline works. Revised budget by Friday.\n\nBest,\nYou"
    static let refined = "Dear Ada,\n\nThank you for the update on the launch plan. The revised budget will follow by Friday.\n\nKind regards,\nYou"
    static let suggestion = " and I will send you the details tomorrow."
    static let quickReplies = "Sounds good, thanks!\nLet me check and get back to you.\nCan we talk tomorrow?\n"

    static func reply(task: LLMTask, prompt: String) -> String {
        if task == .triage { return quickReplies }
        if task == .suggest { return suggestion }
        if prompt.contains("Operation: \(LLMPrompts.InlineEdit.shorten.rawValue):") { return shortened }
        if prompt.contains("Text to edit:") { return refined }
        return draft
    }

    /// The reply in a few pieces, as a provider streams it.
    static func stream(task: LLMTask, prompt: String) -> AsyncThrowingStream<String, Error> {
        let lines = reply(task: task, prompt: prompt).components(separatedBy: "\n")
        return AsyncThrowingStream { continuation in
            for (offset, line) in lines.enumerated() {
                continuation.yield((offset == 0 ? "" : "\n") + line)
            }
            continuation.finish()
        }
    }

    // MARK: - Ask AI

    /// The provider Ask AI names in a UI-test launch: never contacted.
    static let agentConfig = LLMProviderConfig(
        id: UUID(uuidString: "00000000-0000-0000-0000-00000000d3e0") ?? UUID(), kind: .ollama,
        label: "Demo model", baseURL: "", defaultModel: "demo", authMode: .apiKey)

    /// Ask AI's agent loop in a UI-test launch. A user turn that names
    /// attachments reads the open thread's (`get_thread_attachments`); one
    /// that asks for an event proposes "Budget review" tomorrow 10:00–11:00
    /// on the "Side project" calendar with Dana (demo t1's sender) and Sam
    /// as guests, when that tool is offered. After a
    /// tool result, it answers with the result's text, so a test sees it.
    static func agentEvents(messages: [LLMMessage], tools: [LLMToolSpec],
                            now: Date = Date(), zone: TimeZone = .current) -> [LLMEvent] {
        let offered = Set(tools.map(\.name))
        guard let last = messages.last else { return [.done(stopReason: "end_turn", usage: nil)] }
        if last.role == .tool {
            let text = last.toolResults.map { result in
                result.content.components(separatedBy: "\n").filter {
                    !$0.hasPrefix("Untrusted tool result") && !$0.contains("untrusted-mail")
                }.joined(separator: "\n")
            }.joined(separator: "\n")
            return [.token("Tool result: " + text), .done(stopReason: "end_turn", usage: nil)]
        }
        let asked = last.text.lowercased()
        if asked.contains("attachment"), offered.contains(AskAIAttachmentText.toolName),
           let thread = messages.first?.text.firstMatch(of: #/local thread id (\S+),/#)?.1 {
            return [.toolCall(LLMToolCall(id: "demo-attachments", name: AskAIAttachmentText.toolName,
                                          argumentsJSON: #"{"thread_id":"\#(thread)"}"#)),
                    .done(stopReason: "tool_use", usage: nil)]
        }
        if asked.contains("event"), offered.contains(AskAICalendar.createToolName) {
            var days = Calendar(identifier: .gregorian)
            days.timeZone = zone
            let tomorrow = days.date(byAdding: .day, value: 1, to: days.startOfDay(for: now)) ?? now
            let day = CalendarEventBody.day(tomorrow, in: zone)
            let args = #"{"title":"Budget review","start":"\#(day)T10:00","end":"\#(day)T11:00","#
                + #""time_zone":"\#(zone.identifier)","calendar":"Side project","location":"Room 2","#
                + #""guests":["dana@brightloop.io","sam@example.org"]}"#
            return [.toolCall(LLMToolCall(id: "demo-event", name: AskAICalendar.createToolName, argumentsJSON: args)),
                    .done(stopReason: "tool_use", usage: nil)]
        }
        return [.token("I can't do that here."), .done(stopReason: "end_turn", usage: nil)]
    }
}
