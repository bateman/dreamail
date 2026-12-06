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
}
