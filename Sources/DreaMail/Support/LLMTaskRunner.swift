import Foundation

/// Resolves the configured provider for a task and adapts the shared client
/// stream to the text-only stream needed by one-shot app features.
@MainActor
enum LLMTaskRunner {
    struct Resolved {
        var config: LLMProviderConfig
        var model: String
    }

    static func resolve(_ task: LLMTask) -> Resolved? {
        let assignment = LLMProviderStore.assignment(for: task)
        let providers = LLMProviderStore.load()
        guard let config = providers.first(where: { $0.id == assignment.providerID }) else {
            // Never Ollama while its switch is off (DEC-167).
            guard Ollama.isEnabled() else { return nil }
            let fallback = LLMProviderStore.builtInOllama()
            return Resolved(config: fallback, model: fallback.defaultModel)
        }
        return Resolved(config: config, model: assignment.model)
    }

    /// Ends `text` with a full stop when it has no closing punctuation, so a
    /// sentence can follow it ("… HTTP 429: Error. Your text is unchanged.").
    nonisolated static func withFullStop(_ text: String) -> String {
        guard let last = text.last, !".!?…".contains(last) else { return text }
        return text + "."
    }

    static func errorMessage(_ error: Error, task: LLMTask) -> String {
        if let llmError = error as? LLMClientError,
           case .missingCredential = llmError {
            if let resolved = resolve(task),
               let notice = LLMProviderStore.signInRemovedNotice(for: resolved.config.id) {
                return notice + " Open Settings → AI."
            }
            let taskName: String
            switch task {
            case .drafts: taskName = "drafts"
            case .summaries: taskName = "summaries"
            case .triage: taskName = "triage"
            case .askAI: taskName = "Ask AI"
            case .handle: taskName = "Handle with AI"
            case .suggest: taskName = "writing suggestions"
            }
            return "No model configured for \(taskName). Check Settings → AI."
        }
        if let urlError = error as? URLError,
           [.cannotConnectToHost, .networkConnectionLost, .timedOut].contains(urlError.code),
           let resolved = resolve(task), resolved.config.kind == .ollama {
            return "Couldn't reach Ollama at \(Ollama.baseURL). Install it from ollama.com and run: ollama pull \(resolved.model)."
        }
        return error.localizedDescription
    }

    /// `maxOutputTokens` overrides the task's default Ollama output cap for
    /// this one request: nil keeps the per-task default, 0 lifts the cap.
    /// Quick-reply suggestions share the triage task assignment but must not
    /// inherit triage's one-word 32-token cap.
    ///
    /// The stream carries model text only: it lands in drafts, inline edits
    /// and reply chips. A stop notice (length cut, refusal) goes to
    /// `onNotice` instead, or to the log when the caller has no place to
    /// show it.
    static func stream(task: LLMTask, prompt: String,
                       using resolved: Resolved? = nil,
                       maxOutputTokens: Int? = nil,
                       onNotice: (@MainActor @Sendable (String) -> Void)? = nil,
                       enabled: Bool = AIFeatures.isEnabled)
        -> AsyncThrowingStream<String, Error> {
        // Every one-shot feature (drafts, inline edits, reply chips,
        // summaries, sorting) starts here: with the AI features off it ends
        // before a provider is even resolved.
        guard enabled else {
            return AsyncThrowingStream { $0.finish(throwing: LLMClientError.aiDisabled) }
        }
        if DemoLLM.isActive() { return DemoLLM.stream(task: task, prompt: prompt) }
        guard let resolved = resolved ?? resolve(task) else {
            return AsyncThrowingStream { $0.finish(throwing: LLMClientError.missingCredential) }
        }

        return AsyncThrowingStream { continuation in
            let innerTask = Task {
                do {
                    for try await event in await LLMClient.shared.stream(
                        messages: [
                            LLMMessage(role: .system, text: LLMPrompts.systemPrompt(
                                for: task, writingInstructions: AIWritingPreferences.instructions())),
                            LLMMessage(role: .user, text: prompt),
                        ],
                        tools: [], config: resolved.config, model: resolved.model,
                        task: task, maxOutputTokens: maxOutputTokens) {
                        switch event {
                        case .token(let text):
                            continuation.yield(text)
                        case .toolCall, .reasoning, .thinkingBlock, .error:
                            break
                        case .done(let stopReason, let usage):
                            if let notice = LLMStopReason.notice(for: stopReason) {
                                if let onNotice {
                                    onNotice(notice)
                                } else {
                                    NSLog("DreaMail AI %@: %@", task.rawValue, notice)
                                }
                            }
                            if let usage {
                                await recordUsage(task: task, resolved: resolved, usage: usage)
                            }
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in innerTask.cancel() }
        }
    }

    static func generate(task: LLMTask, prompt: String) async throws -> String {
        var output = ""
        for try await token in stream(task: task, prompt: prompt) {
            output += token
        }
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The single write path for usage rows. Ask AI calls this once with its
    /// per-turn aggregate; one-shot tasks call it once per completed stream.
    static func recordUsage(task: LLMTask, resolved: Resolved,
                            usage: LLMUsage) async {
        let row = LLMUsageLog.row(task: task, config: resolved.config,
                                  model: resolved.model, usage: usage, now: Date())
        try? await AppDatabase.shared.dbPool.write { db in
            try row.insert(db)
        }
    }
}
