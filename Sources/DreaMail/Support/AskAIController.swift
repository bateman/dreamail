import Foundation
import GRDB
import Observation

/// The Ask AI agent loop: one user turn in, streamed assistant text and
/// tool round-trips out, until the model answers or the tool cap is hit.
///
/// App-target only (it owns a `MailStore` and touches the shared database).
/// Every pure piece it leans on is tested elsewhere: prompt and history
/// assembly in `AskAIContext`, the tool surface in `AskAITools`, token
/// labels in `LLMTokens`, tool execution in `MCPRouter`.
///
/// Two rules shape the persistence here:
/// - An assistant row and its tool-results row are written **together**, in one
///   transaction, with exactly one `LLMToolResult` per tool call id.
///   `AskAIContext.llmMessages` drops any turn whose ids do not match, so a
///   half-written turn would silently vanish on reload.
/// - All tool results of one assistant turn go into **one** `.tool` message.
///   Anthropic requires strictly alternating roles.
@MainActor
@Observable
final class AskAIController {

    /// One rendered row in the transcript. Tool results are not shown as
    /// bubbles; a call appears on the assistant bubble that requested it.
    struct Bubble: Identifiable {
        let id: UUID
        var role: LLMRole
        var text: String
        /// The model's thinking trace, when it emits one. Rendered collapsed;
        /// transient — not persisted with the conversation.
        var reasoningText: String = ""
        var toolCalls: [LLMToolCall] = []
        /// Live (and reloaded) tool rows shown under the bubble.
        var toolTraces: [AskAITrace.Tool] = []
        var auditLine: String? = nil
        var followUps: [AskAITrace.PromptChip] = []
        var costLabel: String? = nil
        var isStreaming: Bool = false
        var isError: Bool = false
    }

    /// A write tool waiting for the user. The loop is parked on a continuation
    /// until `confirmPendingTool(allow:)` resolves it.
    struct PendingToolConfirmation: Identifiable {
        let id: UUID
        let toolName: String
        /// One short user-facing line. For `send_draft` this comes from the
        /// resolved draft, not from the model's arguments.
        let summary: String
        let argumentsJSON: String
        /// Draft body shown on the card. Nil when the tool has no body.
        var bodyPreview: String? = nil
        /// True for every write: Return must never confirm a mutation.
        var requiresExplicitClick: Bool = false
        /// Snapshot of the draft at confirm time. Send aborts if it drifts.
        var sendFingerprint: String? = nil
        /// Existing draft id for `send_draft` "Open in compose".
        var composeDraftID: String? = nil
    }

    // MARK: - Rendered state

    private(set) var bubbles: [Bubble] = []
    private enum Turn {
        case idle, running(Task<Void, Never>), stopping(Task<Void, Never>), shutDown

        var task: Task<Void, Never>? {
            switch self {
            case .running(let task), .stopping(let task): return task
            case .idle, .shutDown: return nil
            }
        }
    }
    private var turn: Turn = .idle
    var isRunning: Bool { turn.task != nil }
    private(set) var conversationID: String?
    private struct Confirmation {
        let card: PendingToolConfirmation
        let answer: CheckedContinuation<Bool, Never>
    }
    private var confirmation: Confirmation?
    var pendingConfirmation: PendingToolConfirmation? { confirmation?.card }

    /// Context chip: send the open thread with the conversation. On by default —
    /// "summarize this" is the common ask.
    var includeSelectedThread = true

    /// A thread the user pinned to the conversation from the attach popover.
    struct AttachedThread: Identifiable, Equatable {
        let id: String
        let subject: String
    }

    /// Threads pinned beyond the open one. Each goes into the history once,
    /// on the next user turn.
    private(set) var attachedThreads: [AttachedThread] = []

    /// Model choice for this conversation. Defaults from the per-task
    /// assignment; persisted on the conversation row.
    var providerID: UUID
    var modelID: String
    /// Hosted chats: Fast picks a cheaper sibling of the assigned model.
    var hostedSpeedFast: Bool
    /// Which task's thinking setting the turns use. `.handle` while a
    /// Handle-with-AI conversation runs; back to `.askAI` on a new chat.
    private(set) var activeTask: LLMTask = .askAI

    /// Running token/cost total for the whole conversation. Nil until a turn
    /// reports usage (local models often report none).
    private(set) var conversationCostLabel: String?

    // MARK: - Internals

    private weak var store: MailStore?
    private let bridge: MCPBridge

    /// Wire history for this conversation, including the injected thread
    /// context. Rebuilt from the database on `loadConversation`.
    @ObservationIgnored private var history: [LLMMessage] = []
    /// Revisions and transient snapshots already in history. A reply arriving
    /// during a chat refreshes its context on the next turn.
    @ObservationIgnored private var injectedThreadRevisions: [String: ThreadContentRevision] = [:]
    @ObservationIgnored private var injectedThreadContexts: [String: LLMMessage] = [:]
    @ObservationIgnored private var totalPromptTokens = 0
    @ObservationIgnored private var totalCompletionTokens = 0
    /// Text of a turn that failed before `appendUser` ran. Retry sends it.
    @ObservationIgnored private var unsentUserText: String?
    @ObservationIgnored private var bufferedBubbleID: UUID?
    @ObservationIgnored private var bufferedBubbleText = ""
    @ObservationIgnored private var bubbleFlushTask: Task<Void, Never>?
    /// Provenance not yet stored for this conversation (F-04). Written with
    /// the next rows, and kept until a write succeeds.
    @ObservationIgnored private var provenance = ChatProvenance.Pending()

    init(store: MailStore) {
        self.store = store
        self.bridge = MCPBridge(store: store)
        let assignment = LLMProviderStore.assignment(for: .askAI)
        self.providerID = assignment.providerID
        self.modelID = assignment.model
        self.hostedSpeedFast =
            UserDefaults.standard.string(forKey: Self.hostedSpeedKey) == "fast"
    }

    private static let hostedSpeedKey = "askAI.hostedSpeed"

    /// A new provider cannot decrypt reasoning items from the current turn.
    func dropCurrentTurnReasoningItems() {
        history = OpenAIResponses.withoutCurrentTurnReasoning(history)
    }

    func setHostedSpeedFast(_ fast: Bool) {
        hostedSpeedFast = fast
        UserDefaults.standard.set(fast ? "fast" : "default", forKey: Self.hostedSpeedKey)
    }

    /// Model sent on the wire. Fast remaps a hosted pick to a cheaper sibling
    /// when the provider list has one.
    func resolvedModelID(for config: LLMProviderConfig) -> String {
        guard hostedSpeedFast, LLMRemotePolicy.sendsMailOffDevice(config) else {
            return modelID
        }
        var available = config.models ?? []
        if !available.contains(config.defaultModel) { available.append(config.defaultModel) }
        if !available.contains(modelID) { available.append(modelID) }
        return LLMFastModel.fastVariant(of: modelID, available: available) ?? modelID
    }

    // MARK: - Turn lifecycle

    /// Starts one user turn. Ignored while a turn is running or the text is blank.
    func send(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        startTurn(trimmed, appendUser: true)
    }

    private func startTurn(_ text: String, appendUser: Bool) {
        guard case .idle = turn else { return }
        turn = .running(Task { [weak self] in
            guard let self else { return }
            if !Task.isCancelled {
                await self.runTurn(userText: text, shouldAppendUser: appendUser)
            }
            if case .shutDown = self.turn { return }
            self.turn = .idle
        })
    }

    /// Re-runs the last turn against the already persisted history. The user
    /// bubble and database row are intentionally not appended a second time.
    ///
    /// A re-run is only valid when the history ends on a user turn or tool
    /// results. A turn that failed before its text reached the history ("No
    /// model is set up"), or one that ended on an assistant message, is sent
    /// again as a new turn instead. `AskAIContext.retryPlan` decides.
    func retryLastTurn() {
        guard !isRunning else { return }
        switch retryPlan {
        case .rerun:
            guard let text = bubbles.last(where: { $0.role == .user })?.text
                    ?? history.last(where: { $0.role == .user })?.text else { return }
            startTurn(text, appendUser: false)
        case .resend(let text):
            send(text)
        case .nothing:
            return
        }
    }

    var canRetry: Bool {
        !isRunning && retryPlan != .nothing
    }

    private var retryPlan: AskAIContext.RetryPlan {
        AskAIContext.retryPlan(
            lastRole: history.last?.role,
            unsentUserText: unsentUserText,
            lastUserBubbleText: bubbles.last(where: { $0.role == .user })?.text)
    }

    /// Cancels the in-flight turn. A parked confirm card counts as declined,
    /// otherwise the loop would wait for an answer that can no longer come.
    func stop() {
        guard let task = turn.task else { return }
        turn = .stopping(task)
        task.cancel()
        resolvePendingConfirmation(allow: false)
    }

    func confirmPendingTool(id: UUID, allow: Bool) {
        guard pendingConfirmation?.id == id else { return }
        resolvePendingConfirmation(allow: allow)
    }

    /// Longest the quit path waits for a cancelled turn to unwind.
    private static let shutdownWaitSeconds: Double = 3

    /// Holds the "the turn finished" bit for the bounded wait below. A captured
    /// local `var` cannot be written from another task.
    @MainActor private final class DoneFlag { var isSet = false }

    /// Cancel and await the in-flight turn. Called from
    /// `MailStore.executeTermination` before the database pool closes.
    ///
    /// The wait is **bounded**. Declining the parked confirm card and
    /// cancelling the task releases every stage that checks cancellation, but a
    /// tool call already inside `MCPRouter` (an IMAP or HTTP round-trip) may not
    /// observe it, and an unbounded `await turnTask?.value` then stalls the
    /// whole quit path — the failure mode the app has hit before. After
    /// `shutdownWaitSeconds` we stop waiting and let termination continue: an
    /// orphaned request can only fail harmlessly once the pool closes.
    func shutdown() async {
        let task = turn.task
        turn = .shutDown
        task?.cancel()
        resolvePendingConfirmation(allow: false)
        if let task {
            let flag = DoneFlag()
            let waiter = Task { @MainActor in
                _ = await task.value
                flag.isSet = true
            }
            let deadline = Date().addingTimeInterval(Self.shutdownWaitSeconds)
            while !flag.isSet, Date() < deadline, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
            waiter.cancel()
        }
    }

    private func resolvePendingConfirmation(allow: Bool) {
        let pending = confirmation
        confirmation = nil
        pending?.answer.resume(returning: allow)
    }

    // MARK: - Conversations

    /// Clears the panel. The old conversation stays on disk.
    func newConversation() {
        guard !isRunning else { return }
        bubbleFlushTask?.cancel()
        bubbleFlushTask = nil
        bufferedBubbleID = nil
        bufferedBubbleText = ""
        activeTask = .askAI
        conversationID = nil
        bubbles = []
        history = []
        injectedThreadRevisions = [:]
        injectedThreadContexts = [:]
        attachedThreads = []
        unsentUserText = nil
        provenance = ChatProvenance.Pending()
        totalPromptTokens = 0
        totalCompletionTokens = 0
        conversationCostLabel = nil
        let assignment = LLMProviderStore.assignment(for: .askAI)
        providerID = assignment.providerID
        modelID = assignment.model
    }

    /// Starts a fresh conversation on the Handle-with-AI model and sends
    /// the handle prompt with the open thread attached. A running turn is
    /// stopped first so the click always does something visible.
    func handleSelectedThread() {
        let previous = turn.task
        let threadID = store?.selectedThreadId
        if isRunning { stop() }
        Task { [weak self] in
            // Let the cancelled turn unwind first: its completion clears
            // `isRunning`, which must not land on the new turn.
            await previous?.value
            guard let self, case .idle = self.turn, self.store?.selectedThreadId == threadID else { return }
            self.newConversation()
            let assignment = LLMProviderStore.assignment(for: .handle)
            self.providerID = assignment.providerID
            self.modelID = assignment.model
            self.includeSelectedThread = true
            self.activeTask = .handle
            self.send(AskAIContext.handlePrompt)
        }
    }

    /// Reloads a stored conversation into the panel.
    func loadConversation(id: String) {
        guard !isRunning else { return }
        let rows = (try? AppDatabase.shared.dbPool.read { db in
            try ChatMessageRow
                .filter(Column("conversationId") == id)
                .order(Column("createdAt"), Column("id"))
                .fetchAll(db)
        }) ?? []
        let conversation = try? AppDatabase.shared.dbPool.read { db in
            try ChatConversationRow.fetchOne(db, key: id)
        }
        conversationID = id
        if let conversation, let storedProvider = UUID(uuidString: conversation.providerID) {
            providerID = storedProvider
            modelID = conversation.modelID
        }
        // The thread context is deliberately not persisted: it is a snapshot of
        // whatever was open, and it would show up as a wall of quoted mail in
        // the transcript. It goes in again on the next turn.
        history = AskAIContext.llmMessages(history: rows)
        injectedThreadRevisions = [:]
        injectedThreadContexts = [:]
        attachedThreads = []
        unsentUserText = nil
        provenance = ChatProvenance.Pending()
        let totals = AskAIContext.usageTotals(rows: rows)
        totalPromptTokens = totals.promptTokens
        totalCompletionTokens = totals.completionTokens
        bubbles = reloadedBubbles(from: rows)
        conversationCostLabel = totalCostLabel()
    }

    /// Newest first, for the conversation picker.
    func listConversations() async -> [ChatConversationRow] {
        let rows = try? await AppDatabase.shared.dbPool.read { db in
            try ChatConversationRow
                .order(Column("updatedAt").desc)
                .limit(200)
                .fetchAll(db)
        }
        return rows ?? []
    }

    /// Deletes a conversation and its messages. Clears the panel when it is
    /// the one on screen.
    ///
    /// Refused while a turn is running: deleting the live conversation would
    /// leave `conversationID` pointing at a deleted row, and the turn's next
    /// write would fail the foreign key. The UI disables the control instead.
    func deleteConversation(id: String) {
        guard !isRunning else { return }
        _ = try? AppDatabase.shared.dbPool.write { db in
            try ChatConversationRow.deleteOne(db, key: id)
        }
        if conversationID == id { newConversation() }
    }

    /// Called after an account removal. When the conversation on screen was
    /// deleted with the account (`ChatProvenance`), or was never stored, its
    /// transcript and history go too: they may quote the removed mail.
    func discardConversationIfPurged(removedAccount: String) async {
        // Threads of the removed account attached for the next turn would
        // keep their subjects on screen, and their ids in the next request.
        let prefix = "\(removedAccount):"
        attachedThreads.removeAll { $0.id.hasPrefix(prefix) }
        if let id = conversationID {
            let exists = (try? await AppDatabase.shared.dbPool.read { db in
                try ChatConversationRow.exists(db, key: id)
            }) ?? false
            if exists { return }
        } else if history.isEmpty, bubbles.isEmpty {
            return
        }
        let running = turn.task
        stop()
        _ = await running?.value
        newConversation()
    }

    /// Rebuilds the transcript from stored rows. Tool rows carry no text worth
    /// showing, so they are skipped; an assistant row keeps its tool calls.
    private func reloadedBubbles(from rows: [ChatMessageRow]) -> [Bubble] {
        var bubbles: [Bubble] = []
        var index = 0
        while index < rows.count {
            let row = rows[index]
            guard let role = LLMRole(rawValue: row.role), role == .user || role == .assistant
            else {
                index += 1
                continue
            }
            let calls = (try? JSONDecoder().decode(
                [LLMToolCall].self, from: Data(row.toolCallsJSON.utf8))) ?? []
            if row.text.isEmpty, calls.isEmpty {
                index += 1
                continue
            }
            var results: [LLMToolResult] = []
            if role == .assistant, !calls.isEmpty,
               index + 1 < rows.count, rows[index + 1].role == LLMRole.tool.rawValue {
                results = (try? JSONDecoder().decode(
                    [LLMToolResult].self,
                    from: Data(rows[index + 1].toolResultsJSON.utf8))) ?? []
            }
            var label: String?
            if let prompt = row.promptTokens, let completion = row.completionTokens {
                label = LLMTokens.label(LLMUsage(promptTokens: prompt, completionTokens: completion))
            }
            let traces = AskAITrace.traces(calls: calls, results: results)
            bubbles.append(Bubble(
                id: UUID(uuidString: row.id) ?? UUID(),
                role: role, text: row.text, toolCalls: calls,
                toolTraces: traces,
                auditLine: role == .assistant ? AskAITrace.auditLine(tools: traces) : nil,
                costLabel: label))
            index += 1
        }
        return bubbles
    }

    // MARK: - The loop

    private func runTurn(userText: String, shouldAppendUser: Bool) async {
        // The UI-test build's fake model answers Ask AI, never a provider.
        guard let config = DemoLLM.isActive() ? DemoLLM.agentConfig : currentProviderConfig() else {
            if shouldAppendUser { unsentUserText = userText }
            appendError("No model is set up. Pick one in Settings → AI.")
            return
        }
        let wireModel = resolvedModelID(for: config)
        // Freeze the user's selection for the entire turn, even if they open
        // another email while the model or a tool is running.
        let currentThread = includeSelectedThread ? store?.selectedThread : nil
        // Calendar tools only when the switch is on and a grant allows them
        // (DEC-171); otherwise the prompt says why.
        let accountIds = store?.accounts.map(\.id) ?? []
        let calendarAccess = await store?.calendarPanelIntegration.askAIAccess(accountIds: accountIds)
        let turnSystemMessage = systemMessage(currentThread: currentThread,
                                              calendarNote: calendarAccess.map {
            $0.note + " The Mac's time zone is \(TimeZone.current.identifier)."
        } ?? "")
        // The system prompt names the open thread (subject, account) even
        // when no body is injected, and on a retry.
        if let currentThread { provenance.noteThread(accountId: currentThread.accountId) }
        if shouldAppendUser {
            unsentUserText = nil
            await ensureConversation(firstUserText: userText)
            await appendUser(userText, currentThread: currentThread)
        }
        let tools = AskAITools.llmToolSpecs(calendar: calendarAccess)
        let isLocal = config.kind == .ollama
        // Budget for `get_thread` tool results. Local context windows are
        // small, so a local model gets a tighter one than the injected thread.
        let threadCharacterBudget = isLocal
            ? LLMPrompts.localToolThreadBudget
            : LLMPrompts.hostedThreadContextBudget
        let toolResultLimit = isLocal
            ? AskAIContext.localToolResultCharacterLimit
            : AskAIContext.hostedToolResultCharacterLimit
        // The set is captured once for this user turn. Newly returned tool
        // messages are wrapped in full, so the cached prefix does not change
        // unless the total cap below forces the oldest ones to compact.
        var compactToolMessages = AskAIContext.compactionIndices(for: history)
        var turnUsage: LLMUsage?

        for _ in 0..<AskAIContext.maxToolTurnsPerUserTurn {
            var streamedText = ""
            var calls: [LLMToolCall] = []
            var thinkingBlocks: [LLMThinkingBlock] = []
            var usage: LLMUsage?
            var stopNotice: String?
            var toolPlan = AskAIContext.ToolRunPlan.run
            let bubbleID = beginAssistantBubble()
            compactToolMessages = AskAIContext.cappedCompactionIndices(
                for: history, stable: compactToolMessages,
                characterLimit: toolResultLimit,
                threadCharacterBudget: threadCharacterBudget)
            let request = [turnSystemMessage] + AskAIContext.prepareForModel(
                history, compactToolMessageIndices: compactToolMessages,
                threadCharacterBudget: threadCharacterBudget)
            do {
                for try await event in await modelStream(
                    messages: request, tools: tools, config: config,
                    model: wireModel) {
                    switch event {
                    case .token(let token):
                        streamedText += token
                        bufferBubbleToken(bubbleID, token)
                    case .reasoning(let trace):
                        appendReasoning(bubbleID, trace)
                    case .thinkingBlock(let block):
                        thinkingBlocks.append(block)
                    case .toolCall(let call):
                        calls.append(call)
                        appendTrace(bubbleID, AskAITrace.running(call))
                    case .done(let stopReason, let reported):
                        usage = reported
                        mergeUsage(reported, into: &turnUsage)
                        toolPlan = AskAIContext.toolRunPlan(stopReason: stopReason)
                        if let notice = LLMStopReason.notice(for: stopReason) {
                            stopNotice = notice
                        }
                    case .error(let message):
                        throw LLMClientError.http(0, message)
                    }
                }
            } catch is CancellationError {
                // Keep the partial answer, drop the unanswered calls: a stored
                // tool_use without results makes the whole turn unusable.
                flushBufferedBubble()
                markInterrupted(bubbleID)
                await recordAskAIUsage(turnUsage, config: config, model: wireModel)
                await persistTurn(assistantText: streamedText, calls: [],
                                  results: nil, usage: usage,
                                  thinkingBlocks: thinkingBlocks)
                appendToHistory(assistantText: streamedText, calls: [],
                                thinkingBlocks: thinkingBlocks)
                return
            } catch {
                flushBufferedBubble()
                markError(bubbleID, error.localizedDescription)
                await recordAskAIUsage(turnUsage, config: config, model: wireModel)
                return
            }
            flushBufferedBubble()
            if let stopNotice { appendStopNotice(bubbleID, stopNotice) }
            if Task.isCancelled {
                markInterrupted(bubbleID)
                await persistTurn(assistantText: streamedText, calls: [],
                                  results: nil, usage: usage,
                                  thinkingBlocks: thinkingBlocks)
                appendToHistory(assistantText: streamedText, calls: [],
                                thinkingBlocks: thinkingBlocks)
                await recordAskAIUsage(turnUsage, config: config, model: wireModel)
                return
            }
            addUsage(usage)
            finishBubble(bubbleID, costLabel: LLMTokens.label(usage))
            conversationCostLabel = totalCostLabel()

            guard !calls.isEmpty else {
                // No text and no calls: the stream ended without an answer.
                // Treat it as a failure, not as a finished turn.
                if !AskAIContext.hasSendableAssistantContent(text: streamedText, calls: []) {
                    markError(bubbleID, "The model returned nothing. Try again.")
                    await recordAskAIUsage(turnUsage, config: config, model: wireModel)
                    return
                }
                await persistTurn(assistantText: streamedText, calls: [],
                                  results: nil, usage: usage,
                                  thinkingBlocks: thinkingBlocks)
                appendToHistory(assistantText: streamedText, calls: [],
                                thinkingBlocks: thinkingBlocks)
                finishTurnChrome(bubbleID)
                await recordAskAIUsage(turnUsage, config: config, model: wireModel)
                return
            }

            // Run every call, then persist the assistant row and its single
            // tool row in one write. A cancel part-way still answers each
            // remaining call, so the stored ids stay balanced.
            //
            // A response cut off at the output limit, or a refusal, runs
            // nothing: no confirm card, no dispatch. Each call gets an error
            // result instead.
            let unrun = AskAIContext.unrunToolResults(for: calls, plan: toolPlan)
            for result in unrun ?? [] {
                updateTrace(bubbleID, callID: result.callID, result: result)
            }
            var results: [LLMToolResult] = unrun ?? []
            // Tools reach every connected account. Record that before they
            // run, so an account removed mid-call takes this chat with it.
            if unrun == nil, !calls.isEmpty {
                provenance.noteTools()
                await write(rows: [])
            }
            for call in calls where unrun == nil {
                if Task.isCancelled {
                    let stopped = LLMToolResult(
                        callID: call.id, content: "Stopped before this ran.", isError: true)
                    results.append(stopped)
                    updateTrace(bubbleID, callID: call.id, result: stopped)
                    continue
                }
                let result = await execute(call)
                results.append(result)
                updateTrace(bubbleID, callID: call.id, result: result)
            }
            await persistTurn(assistantText: streamedText, calls: calls,
                              results: results, usage: usage,
                              thinkingBlocks: thinkingBlocks)
            appendToHistory(assistantText: streamedText, calls: calls, results: results,
                            thinkingBlocks: thinkingBlocks)
            if Task.isCancelled {
                markInterrupted(bubbleID)
                await recordAskAIUsage(turnUsage, config: config, model: wireModel)
                return
            }
            if toolPlan == .refused {
                finishTurnChrome(bubbleID)
                await recordAskAIUsage(turnUsage, config: config, model: wireModel)
                return
            }
            finishTurnChrome(bubbleID, moreComing: true)
        }
        compactToolMessages = AskAIContext.cappedCompactionIndices(
            for: history, stable: compactToolMessages,
            characterLimit: toolResultLimit,
            threadCharacterBudget: threadCharacterBudget)
        await runFinalAnswer(config: config, model: wireModel,
                             system: turnSystemMessage,
                             tools: tools,
                             threadCharacterBudget: threadCharacterBudget,
                             compactToolMessages: compactToolMessages,
                             turnUsage: turnUsage)
    }

    /// One last answer-only request after the tool cap. The tools stay on the
    /// wire, because Anthropic rejects tool_use/tool_result blocks in a
    /// request that defines no tools; `toolChoiceNone` forbids new calls, so
    /// the model must explain what it found instead of starting another loop.
    private func runFinalAnswer(config: LLMProviderConfig, model: String,
                                system: LLMMessage,
                                tools: [LLMToolSpec],
                                threadCharacterBudget: Int,
                                compactToolMessages: Set<Int>,
                                turnUsage: LLMUsage?) async {
        let bubbleID = beginAssistantBubble()
        var text = ""
        var thinkingBlocks: [LLMThinkingBlock] = []
        var usage: LLMUsage?
        var aggregate = turnUsage
        var stopNotice: String?
        let request = [system] + AskAIContext.prepareForModel(
            history, compactToolMessageIndices: compactToolMessages,
            threadCharacterBudget: threadCharacterBudget)
        do {
            for try await event in await modelStream(
                messages: request, tools: tools, config: config, model: model,
                toolChoiceNone: true) {
                switch event {
                case .token(let token):
                    text += token
                    bufferBubbleToken(bubbleID, token)
                case .reasoning(let trace):
                    appendReasoning(bubbleID, trace)
                case .thinkingBlock(let block):
                    thinkingBlocks.append(block)
                case .toolCall:
                    // tool_choice none forbids calls; ignore a stray one.
                    break
                case .done(let reason, let reported):
                    usage = reported
                    mergeUsage(reported, into: &aggregate)
                    stopNotice = LLMStopReason.notice(for: reason)
                case .error(let message):
                    throw LLMClientError.http(0, message)
                }
            }
        } catch is CancellationError {
            flushBufferedBubble()
            markInterrupted(bubbleID)
            await recordAskAIUsage(aggregate, config: config, model: model)
            return
        } catch {
            flushBufferedBubble()
            markError(bubbleID, error.localizedDescription)
            await recordAskAIUsage(aggregate, config: config, model: model)
            return
        }
        flushBufferedBubble()
        if let stopNotice { appendStopNotice(bubbleID, stopNotice) }
        addUsage(usage)
        finishBubble(bubbleID, costLabel: LLMTokens.label(usage))
        conversationCostLabel = totalCostLabel()
        if !AskAIContext.hasSendableAssistantContent(text: text, calls: []) {
            markError(bubbleID, "The model returned nothing after the tool limit.")
        } else {
            await persistTurn(assistantText: text, calls: [], results: nil,
                              usage: usage, thinkingBlocks: thinkingBlocks)
            appendToHistory(assistantText: text, calls: [], thinkingBlocks: thinkingBlocks)
            finishTurnChrome(bubbleID)
        }
        await recordAskAIUsage(aggregate, config: config, model: model)
    }

    /// The provider's stream, or the UI-test build's fake model.
    private func modelStream(messages: [LLMMessage], tools: [LLMToolSpec], config: LLMProviderConfig,
                             model: String, toolChoiceNone: Bool = false) async
        -> AsyncThrowingStream<LLMEvent, Error> {
        if DemoLLM.isActive() {
            let events = toolChoiceNone
                ? [LLMEvent.done(stopReason: "end_turn", usage: nil)]
                : DemoLLM.agentEvents(messages: messages, tools: tools)
            return AsyncThrowingStream { continuation in
                events.forEach { continuation.yield($0) }
                continuation.finish()
            }
        }
        return await LLMClient.shared.stream(messages: messages, tools: tools, config: config, model: model,
                                             task: activeTask, toolChoiceNone: toolChoiceNone)
    }

    /// Runs one tool call, gating writes behind the confirm card.
    private func execute(_ call: LLMToolCall) async -> LLMToolResult {
        // Ask AI-only tools that run outside MCPRouter. The Calendar write
        // builds its card from the resolved event, so it gates itself.
        if call.name == AskAICalendar.createToolName || call.name == AskAICalendar.availabilityToolName
            || call.name == AskAIAttachmentText.toolName {
            guard let store else {
                return LLMToolResult(callID: call.id, content: "DreaMail is closing.", isError: true)
            }
            let accountIds = store.accounts.map(\.id)
            let calendar = store.calendarPanelIntegration
            let outcome: (text: String, isError: Bool)
            switch call.name {
            case AskAIAttachmentText.toolName:
                outcome = await attachmentText(argumentsJSON: call.argumentsJSON, store: store)
            case _ where !CalendarFeatures.isEnabled:
                outcome = (CalendarFeatures.disabledMessage, true)
            case AskAICalendar.availabilityToolName:
                outcome = await calendar.askAIAvailability(argumentsJSON: call.argumentsJSON,
                                                           accountIds: accountIds)
            default:
                outcome = await calendar.askAICreateEvent(
                    argumentsJSON: call.argumentsJSON, accountIds: accountIds,
                    preferredAccount: store.selectedThread?.accountId,
                    threadAddresses: store.selectedThread.map { thread in
                        // Headers only, as create_draft's off-thread check.
                        store.messageHeaders(inThread: thread.id).flatMap {
                            AskAITools.addresses(in: $0.fromHeader) + AskAITools.addresses(in: $0.toHeader)
                                + AskAITools.addresses(in: $0.ccHeader)
                        }
                    }) { content in
                    await self.askUser(PendingToolConfirmation(
                        id: UUID(), toolName: call.name, summary: content.summary,
                        argumentsJSON: call.argumentsJSON, bodyPreview: content.bodyPreview,
                        requiresExplicitClick: true))
                }
            }
            return LLMToolResult(callID: call.id, content: outcome.text, isError: outcome.isError)
        }
        var sendFingerprint: String?
        if AskAITools.isWriteTool(call.name) {
            switch await requestConfirmation(for: call) {
            case .declined:
                return LLMToolResult(callID: call.id,
                                     content: "The user declined this action.", isError: true)
            case .unavailable(let message):
                return LLMToolResult(callID: call.id, content: message, isError: true)
            case .allowed(let fingerprint):
                sendFingerprint = fingerprint
            }
        }
        do {
            let args = try AskAITools.decodeArguments(call.argumentsJSON)
            // `send_draft` is Ask AI-only: MCPRouter throws unknownTool for it
            // by design, so it must branch before dispatch.
            if call.name == AskAITools.sendDraftToolName {
                guard let store else {
                    return LLMToolResult(callID: call.id,
                                         content: "DreaMail is closing.", isError: true)
                }
                guard case .string(let draftId)? = args["draft_id"] else {
                    return LLMToolResult(callID: call.id,
                                         content: "draft_id is required", isError: true)
                }
                let receipt = try await store.askAISendDraft(
                    draftId: draftId,
                    expectedFingerprint: sendFingerprint)
                return LLMToolResult(callID: call.id, content: receipt, isError: false)
            }
            let text = try await MCPRouter.dispatch(name: call.name, args: args, tools: bridge)
            return LLMToolResult(callID: call.id, content: text, isError: false)
        } catch let error as MCPRouter.ToolDispatchError {
            return LLMToolResult(callID: call.id, content: Self.message(for: error), isError: true)
        } catch {
            return LLMToolResult(callID: call.id, content: error.localizedDescription, isError: true)
        }
    }

    private static func message(for error: MCPRouter.ToolDispatchError) -> String {
        switch error {
        case .unknownTool: return "Unknown tool."
        case .invalidParams(let message): return message
        case .execution(let message): return message
        }
    }

    private enum ConfirmDecision {
        case allowed(sendFingerprint: String?)
        case declined
        case unavailable(String)
    }

    /// Shows the confirm card and parks until the user answers.
    private func requestConfirmation(for call: LLMToolCall) async -> ConfirmDecision {
        if Task.isCancelled { return .declined }
        let fallback = AskAITools.confirmContent(
            toolName: call.name, argumentsJSON: call.argumentsJSON)
        var summary = fallback.summary
        var bodyPreview = fallback.bodyPreview
        var fingerprint: String?
        var composeDraftID: String?
        // Send must resolve the stored draft. A missing draft used to fall
        // back to a one-line card and then send with no fingerprint.
        if call.name == AskAITools.sendDraftToolName {
            guard let store else {
                return .unavailable("DreaMail is closing.")
            }
            guard let args = try? AskAITools.decodeArguments(call.argumentsJSON),
                  case .string(let draftId)? = args["draft_id"],
                  let preview = await store.askAISendConfirmPreview(draftId: draftId)
            else {
                return .unavailable("Draft not found. Confirm again after the draft exists.")
            }
            summary = preview.summary
            bodyPreview = preview.bodyPreview
            fingerprint = preview.fingerprint
            composeDraftID = draftId
        } else if call.name == "create_draft",
                  let store,
                  let threadID = AskAITools.createDraftReplyThreadID(
                    argumentsJSON: call.argumentsJSON) {
            // Headers only: the off-thread check reads From/To/Cc, never the
            // bodies `messages(inThread:)` would hydrate from SQLCipher.
            let threadAddresses = store.messageHeaders(inThread: threadID).flatMap { message in
                AskAITools.addresses(in: message.fromHeader)
                    + AskAITools.addresses(in: message.toHeader)
                    + AskAITools.addresses(in: message.ccHeader)
            }
            let offThread = AskAITools.offThreadRecipients(
                sending: AskAITools.createDraftRecipients(argumentsJSON: call.argumentsJSON),
                threadAddresses: threadAddresses)
            summary = AskAITools.createDraftSummary(
                recipients: AskAITools.createDraftRecipients(argumentsJSON: call.argumentsJSON),
                subject: AskAITools.createDraftSubject(argumentsJSON: call.argumentsJSON),
                hiddenCount: AskAITools.createDraftBccCount(argumentsJSON: call.argumentsJSON),
                offThreadRecipients: offThread)
        }
        if Task.isCancelled { return .declined }
        let card = PendingToolConfirmation(
            id: UUID(), toolName: call.name, summary: summary,
            argumentsJSON: call.argumentsJSON,
            bodyPreview: bodyPreview,
            requiresExplicitClick: fallback.requiresExplicitClick,
            sendFingerprint: fingerprint,
            composeDraftID: composeDraftID)
        return await askUser(card) ? .allowed(sendFingerprint: fingerprint) : .declined
    }

    /// Shows the card and parks until the user answers; a cancelled turn
    /// answers no.
    private func askUser(_ card: PendingToolConfirmation) async -> Bool {
        if Task.isCancelled { return false }
        return await withCheckedContinuation { continuation in
            if Task.isCancelled { continuation.resume(returning: false) }
            else { confirmation = Confirmation(card: card, answer: continuation) }
        }
    }

    /// `get_thread_attachments` (DEC-172): the readable attachments of the
    /// thread's messages, through the same download as Open and Quick Look,
    /// within `AskAIAttachmentText`'s caps.
    private func attachmentText(argumentsJSON: String, store: MailStore) async -> (text: String, isError: Bool) {
        guard let args = try? AskAITools.decodeArguments(argumentsJSON),
              case .string(let threadId)? = args["thread_id"], !threadId.isEmpty else {
            return ("thread_id is required", true)
        }
        let rows: [(AttachmentRow, Message)]
        do {
            rows = try await AppDatabase.shared.dbPool.read { db in
                guard let thread = try MailThread.fetchOne(db, key: threadId) else {
                    throw MCPToolError("Thread not found: \(threadId)")
                }
                let messages = TrashedMessages.shown(
                    try Message.filter(Column("threadId") == threadId).order(Column("date")).fetchAll(db),
                    threadInTrash: thread.inTrash)
                let byId = Dictionary(uniqueKeysWithValues: messages.map { ($0.id, $0) })
                return try AttachmentRow.filter(messages.map(\.id).contains(Column("messageId")))
                    .fetchAll(db)
                    .compactMap { row in byId[row.messageId].map { (row, $0) } }
            }
        } catch {
            return (error.localizedDescription, true)
        }
        var entries: [AskAIAttachmentText.Entry] = []
        var read = 0
        for (row, message) in rows {
            let kind = AskAIAttachmentText.kind(mimeType: row.mimeType, filename: row.filename)
            var entry = AskAIAttachmentText.Entry(filename: MessageParser.safeFilename(row.filename),
                                                  mimeType: row.mimeType)
            if let reason = AskAIAttachmentText.skipReason(kind: kind, size: row.size, index: read) {
                entry.skipped = reason
            } else {
                read += 1
                do {
                    let data = try await store.downloadAttachment(row, message: message)
                    if data.count > AskAIAttachmentText.maxBytes {
                        entry.skipped = "larger than \(AskAIAttachmentText.maxBytes / 1_000_000) MB"
                    } else {
                        // PDFKit can take a while on a long file: off the main
                        // actor, and stopped with the turn.
                        let reading = Task.detached(priority: .userInitiated) {
                            AskAIAttachmentText.text(from: data, kind: kind)
                        }
                        let text = await withTaskCancellationHandler {
                            await reading.value
                        } onCancel: {
                            reading.cancel()
                        }
                        entry.text = text
                        if text == nil { entry.skipped = "no text found (a scan or a locked file)" }
                    }
                } catch {
                    entry.skipped = "could not be downloaded"
                }
            }
            entries.append(entry)
        }
        return (AskAIAttachmentText.report(entries), false)
    }

    // MARK: - Message assembly

    private func currentProviderConfig() -> LLMProviderConfig? {
        LLMProviderStore.load().first { $0.id == providerID }
    }

    /// Hosted models send mail text off this Mac. The panel shows a one-time
    /// notice per provider until the user dismisses it.
    var showsHostedNotice: Bool {
        guard let config = currentProviderConfig(),
              LLMRemotePolicy.sendsMailOffDevice(config) else { return false }
        return !UserDefaults.standard.bool(forKey: Self.hostedAckKey(config.id))
    }

    func acknowledgeHostedNotice() {
        guard let config = currentProviderConfig() else { return }
        UserDefaults.standard.set(true, forKey: Self.hostedAckKey(config.id))
    }

    private static func hostedAckKey(_ id: UUID) -> String {
        "askAI.hostedAck.\(id.uuidString)"
    }

    private func systemMessage(currentThread: MailThread?, calendarNote: String) -> LLMMessage {
        LLMMessage(role: .system, text: AskAIContext.systemPrompt(
            date: Date(), accountEmails: store?.accounts.map(\.id) ?? [],
            currentThreadID: currentThread?.id,
            currentThreadSubject: currentThread?.subject ?? "",
            currentThreadAccount: currentThread?.accountId ?? "",
            writingInstructions: AIWritingPreferences.instructions(),
            calendarNote: calendarNote))
    }

    // MARK: - Thread attachments

    /// Pins a thread to the conversation. Its markdown goes into the history
    /// on the next user turn, then again only when its content changes.
    func attachThread(id: String, subject: String) {
        guard !attachedThreads.contains(where: { $0.id == id }) else { return }
        attachedThreads.append(AttachedThread(id: id, subject: subject))
    }

    /// Unpins a thread. Context that already went into the history stays —
    /// a sent message cannot be unsent — but nothing new is added for it.
    func detachThread(id: String) {
        attachedThreads.removeAll { $0.id == id }
    }

    /// FTS-backed thread search for the attach popover.
    func searchThreadsToAttach(query: String) async -> [AttachedThread] {
        let rows = try? await AppDatabase.shared.dbPool.read { db in
            try ThreadTypeahead.fetch(db: db, query: query, limit: 8)
        }
        return (rows ?? []).map { AttachedThread(id: $0.id, subject: $0.subject) }
    }

    /// Refresh changed snapshots and retain unchanged ones. A context refresh
    /// replaces its old copy instead of expanding history on every sync.
    private func contextMessages(current: MailThread?) -> [LLMMessage] {
        guard let store else { return [] }
        let candidates = Set([current?.id].compactMap { $0 } + attachedThreads.map(\.id))
        let revisions = Dictionary(uniqueKeysWithValues: candidates.map {
            ($0, store.contentRevision(of: $0))
        })
        let ids = AskAIContext.threadsToRefresh(
            currentThreadID: current?.id,
            attachedThreadIDs: attachedThreads.map(\.id),
            currentRevisions: revisions, injectedRevisions: injectedThreadRevisions)
        var subjects: [String: String] = [:]
        if let current { subjects[current.id] = current.subject }
        for attached in attachedThreads { subjects[attached.id] = attached.subject }
        var messages: [LLMMessage] = []
        for id in ids {
            // Headers first (ids only), bodies once via `messagesWithBodies`.
            // `messages(inThread:)` here hydrated every body twice.
            let headers = store.messageHeaders(inThread: id)
            let hydrated = store.messagesWithBodies(ids: headers.map(\.id))
            let bodies = hydrated.isEmpty ? headers : hydrated
            guard !bodies.isEmpty else {
                history = AskAIContext.removingContext(injectedThreadContexts[id], from: history)
                injectedThreadContexts.removeValue(forKey: id)
                injectedThreadRevisions.removeValue(forKey: id)
                continue
            }
            let budget = currentProviderConfig()?.kind == .ollama
                ? LLMPrompts.localThreadContextBudget
                : LLMPrompts.hostedThreadContextBudget
            // Budgeted once here. `contextMessage` must not budget again: its
            // markdown pass would re-split the text and cut the newest message.
            let context = AskAIContext.contextMessage(
                threadId: id,
                threadMarkdown: LLMPrompts.threadContext(
                    subject: subjects[id] ?? "", messages: bodies,
                    characterBudget: budget),
                characterBudget: nil)
            history = AskAIContext.removingContext(injectedThreadContexts[id], from: history)
            injectedThreadContexts[id] = context
            injectedThreadRevisions[id] = revisions[id]
            provenance.noteThread(accountId: bodies[0].accountId)
            messages.append(context)
        }
        return messages
    }

    /// Appends one assistant turn to the wire history.
    ///
    /// The empty guard mirrors `persistTurn`: an assistant message with no text
    /// and no calls serializes to `{"role":"assistant","content":[]}`, which
    /// Anthropic rejects with a 400. A stop before the first token used to
    /// append exactly that and poison every later send in the conversation.
    /// The guard lives here so no caller can bypass it.
    private func appendToHistory(assistantText: String, calls: [LLMToolCall],
                                results: [LLMToolResult]? = nil,
                                thinkingBlocks: [LLMThinkingBlock] = []) {
        guard AskAIContext.hasSendableAssistantContent(
            text: assistantText, calls: calls) else { return }
        history.append(LLMMessage(role: .assistant, text: assistantText,
                                  toolCalls: calls, thinkingBlocks: thinkingBlocks))
        if let results, !results.isEmpty {
            history.append(LLMMessage(role: .tool, text: "", toolResults: results))
        }
    }

    // MARK: - Bubble edits

    private func beginAssistantBubble() -> UUID {
        let bubble = Bubble(id: UUID(), role: .assistant, text: "", isStreaming: true)
        bubbles.append(bubble)
        return bubble.id
    }

    /// Coalesces token-driven observations so SwiftUI does not re-render for
    /// every tiny provider chunk.
    private func bufferBubbleToken(_ id: UUID, _ token: String) {
        if bufferedBubbleID != id {
            flushBufferedBubble()
            bufferedBubbleID = id
            bufferedBubbleText = bubbles.first(where: { $0.id == id })?.text ?? ""
        }
        bufferedBubbleText += token
        guard bubbleFlushTask == nil else { return }
        bubbleFlushTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 40_000_000)
            guard !Task.isCancelled else { return }
            self?.flushBufferedBubble()
        }
    }

    private func flushBufferedBubble() {
        bubbleFlushTask?.cancel()
        bubbleFlushTask = nil
        guard let id = bufferedBubbleID else { return }
        updateBubble(id, text: bufferedBubbleText)
        bufferedBubbleID = nil
        bufferedBubbleText = ""
    }

    private func updateBubble(_ id: UUID, text: String) {
        guard let index = bubbles.firstIndex(where: { $0.id == id }) else { return }
        bubbles[index].text = text
    }

    private func appendStopNotice(_ id: UUID, _ notice: String) {
        guard let index = bubbles.firstIndex(where: { $0.id == id }) else { return }
        if !bubbles[index].text.contains(notice) {
            if !bubbles[index].text.isEmpty { bubbles[index].text += "\n\n" }
            bubbles[index].text += notice
        }
    }

    private func appendReasoning(_ id: UUID, _ trace: String) {
        guard let index = bubbles.firstIndex(where: { $0.id == id }) else { return }
        bubbles[index].reasoningText += trace
    }

    private func finishBubble(_ id: UUID, costLabel: String?) {
        guard let index = bubbles.firstIndex(where: { $0.id == id }) else { return }
        bubbles[index].isStreaming = false
        bubbles[index].costLabel = costLabel
    }

    private func appendTrace(_ id: UUID, _ tool: AskAITrace.Tool) {
        guard let index = bubbles.firstIndex(where: { $0.id == id }) else { return }
        if let existing = bubbles[index].toolTraces.firstIndex(where: { $0.id == tool.id }) {
            bubbles[index].toolTraces[existing] = tool
        } else {
            bubbles[index].toolTraces.append(tool)
        }
    }

    private func updateTrace(_ id: UUID, callID: String, result: LLMToolResult) {
        guard let index = bubbles.firstIndex(where: { $0.id == id }),
              let existing = bubbles[index].toolTraces.firstIndex(where: { $0.id == callID })
        else { return }
        bubbles[index].toolTraces[existing] = AskAITrace.finished(
            from: bubbles[index].toolTraces[existing], result: result)
        bubbles[index].auditLine = AskAITrace.auditLine(tools: bubbles[index].toolTraces)
    }

    /// Audit + follow-up chips once a turn is answering, not mid-tool-loop.
    private func finishTurnChrome(_ id: UUID, moreComing: Bool = false) {
        guard let index = bubbles.firstIndex(where: { $0.id == id }) else { return }
        let traces = bubbles[index].toolTraces
        bubbles[index].auditLine = AskAITrace.auditLine(tools: traces)
        if moreComing { return }
        let names = bubbles.reversed()
            .prefix(while: { $0.role == .assistant })
            .flatMap { $0.toolTraces.map(\.name) }
        bubbles[index].followUps = AskAITrace.followUps(
            toolNames: names,
            hasSelectedThread: store?.selectedThread != nil)
    }

    func openTracedThread(id: String) {
        guard let store else { return }
        if let thread = store.threads.first(where: { $0.id == id }) {
            store.openThread(thread)
            return
        }
        Task { @MainActor in
            let row = try? await AppDatabase.shared.dbPool.read { db in
                try MailThread.fetchOne(db, key: id)
            }
            if let row { store.openThread(row) }
        }
    }

    var canOpenPendingInCompose: Bool {
        guard let pending = pendingConfirmation else { return false }
        if pending.composeDraftID != nil { return true }
        if pending.toolName == "create_draft" {
            return AskAITools.composePrefill(argumentsJSON: pending.argumentsJSON) != nil
        }
        return false
    }

    /// Opens the draft in the real editor. `send_draft` keeps the confirm
    /// card so the user can still Send. `create_draft` declines the tool
    /// so compose does not duplicate the draft.
    func openPendingInCompose(id: UUID) {
        guard let pending = pendingConfirmation, pending.id == id, let store else { return }
        if let id = pending.composeDraftID,
           let draft = store.messageBody(id: id) {
            store.editDraft(draft)
            return
        }
        if pending.toolName == "create_draft",
           let prefill = AskAITools.composePrefill(argumentsJSON: pending.argumentsJSON) {
            store.openCompose(.init(
                replyTo: nil,
                prefillTo: prefill.to,
                prefillCc: prefill.cc.isEmpty ? nil : prefill.cc,
                prefillBcc: prefill.bcc.isEmpty ? nil : prefill.bcc,
                prefillSubject: prefill.subject.isEmpty ? nil : prefill.subject,
                prefillBody: prefill.body.isEmpty ? nil : prefill.body))
            confirmPendingTool(id: pending.id, allow: false)
        }
    }

    func undoQueuedSend(messageID: String) {
        guard store?.pendingSend?.messageId == messageID else { return }
        store?.cancelPendingSend()
    }

    private func markInterrupted(_ id: UUID) {
        guard let index = bubbles.firstIndex(where: { $0.id == id }) else { return }
        bubbles[index].isStreaming = false
        if bubbles[index].text.isEmpty {
            bubbles[index].text = "Stopped."
        } else {
            bubbles[index].text += "\n\n_Stopped._"
        }
    }

    /// Failures replace the streaming bubble instead of adding one, so a dead
    /// stream does not leave an empty bubble above the error.
    private func markError(_ id: UUID, _ message: String) {
        guard let index = bubbles.firstIndex(where: { $0.id == id }) else {
            appendError(message)
            return
        }
        bubbles[index].isStreaming = false
        bubbles[index].isError = true
        if !bubbles[index].text.isEmpty { bubbles[index].text += "\n\n" }
        bubbles[index].text += message
    }

    /// Errors are shown but never stored: they are not part of the model's
    /// history and would only confuse the next turn.
    private func appendError(_ message: String) {
        bubbles.append(Bubble(id: UUID(), role: .assistant, text: message, isError: true))
    }

    // MARK: - Usage

    private func addUsage(_ usage: LLMUsage?) {
        guard let usage else { return }
        totalPromptTokens += usage.promptTokens
        totalCompletionTokens += usage.completionTokens
    }

    private func mergeUsage(_ usage: LLMUsage?, into aggregate: inout LLMUsage?) {
        guard let usage else { return }
        if aggregate == nil { aggregate = LLMUsage(promptTokens: 0, completionTokens: 0) }
        aggregate?.promptTokens += usage.promptTokens
        aggregate?.completionTokens += usage.completionTokens
        aggregate?.cacheCreationInputTokens += usage.cacheCreationInputTokens
        aggregate?.cacheReadInputTokens += usage.cacheReadInputTokens
    }

    private func recordAskAIUsage(_ usage: LLMUsage?, config: LLMProviderConfig,
                                    model: String) async {
        guard let usage else { return }
        await LLMTaskRunner.recordUsage(
            task: activeTask,
            resolved: LLMTaskRunner.Resolved(config: config, model: model),
            usage: usage)
    }

    private func totalCostLabel() -> String? {
        guard totalPromptTokens > 0 || totalCompletionTokens > 0 else { return nil }
        return LLMTokens.label(LLMUsage(promptTokens: totalPromptTokens,
                                        completionTokens: totalCompletionTokens))
    }

    // MARK: - Persistence

    /// Creates the conversation row on the first turn, and keeps the model
    /// choice and `updatedAt` current after that.
    private func ensureConversation(firstUserText: String) async {
        let now = Date()
        if let id = conversationID {
            let provider = providerID.uuidString
            let model = modelID
            try? await AppDatabase.shared.dbPool.write { db in
                guard var row = try ChatConversationRow.fetchOne(db, key: id) else { return }
                row.providerID = provider
                row.modelID = model
                row.updatedAt = now
                try row.update(db)
            }
            return
        }
        let row = ChatConversationRow(
            id: UUID().uuidString,
            title: AskAIContext.title(fromFirstUserText: firstUserText),
            providerID: providerID.uuidString, modelID: modelID,
            createdAt: now, updatedAt: now)
        do {
            try await AppDatabase.shared.dbPool.write { db in try row.insert(db) }
            conversationID = row.id
        } catch {
            // A failed insert only costs persistence; the turn still runs.
            conversationID = nil
        }
    }

    /// Adds the user turn (plus the thread context, when it is due) to the
    /// history, the transcript, and the database.
    private func appendUser(_ text: String, currentThread: MailThread?) async {
        let contexts = contextMessages(current: currentThread)
        history.append(contentsOf: contexts)
        let bubble = Bubble(id: UUID(), role: .user, text: text)
        bubbles.append(bubble)
        history.append(LLMMessage(role: .user, text: text))
        await write(rows: [ChatMessageRow(
            id: bubble.id.uuidString, conversationId: conversationID ?? "",
            role: LLMRole.user.rawValue, text: text,
            toolCallsJSON: "[]", toolResultsJSON: "[]",
            promptTokens: nil, completionTokens: nil, createdAt: Date())])
    }

    /// Writes one assistant turn. The assistant row and its tool row go in the
    /// same transaction so a reload never sees a tool_use without its results.
    private func persistTurn(assistantText: String, calls: [LLMToolCall],
                             results: [LLMToolResult]?, usage: LLMUsage?,
                             thinkingBlocks: [LLMThinkingBlock] = []) async {
        guard AskAIContext.hasSendableAssistantContent(
            text: assistantText, calls: calls) else { return }
        let now = Date()
        var rows = [ChatMessageRow(
            id: UUID().uuidString, conversationId: conversationID ?? "",
            role: LLMRole.assistant.rawValue, text: assistantText,
            toolCallsJSON: Self.encode(calls), toolResultsJSON: "[]",
            thinkingBlocksJSON: Self.encode(thinkingBlocks),
            promptTokens: usage?.promptTokens, completionTokens: usage?.completionTokens,
            cacheCreationTokens: usage?.cacheCreationInputTokens,
            cacheReadTokens: usage?.cacheReadInputTokens,
            createdAt: now)]
        if let results, !results.isEmpty {
            rows.append(ChatMessageRow(
                id: UUID().uuidString, conversationId: conversationID ?? "",
                role: LLMRole.tool.rawValue, text: "",
                toolCallsJSON: "[]", toolResultsJSON: Self.encode(results),
                promptTokens: nil, completionTokens: nil,
                // One millisecond later, so the ordered reload keeps the pair
                // in order even if both rows land on the same instant.
                createdAt: now.addingTimeInterval(0.001)))
        }
        await write(rows: rows)
    }

    /// Writes `rows` together with the provenance they need (F-04). Nothing
    /// is written once the conversation was deleted, or when an account it
    /// drew on was removed meanwhile (`ChatProvenance.record` deletes it).
    private func write(rows: [ChatMessageRow]) async {
        guard let id = conversationID, !id.isEmpty else { return }
        let updatedAt = rows.last?.createdAt ?? Date()
        let pending = provenance
        let stored = (try? await AppDatabase.shared.dbPool.write { db in
            guard try ChatProvenance.record(
                db, conversationId: id, pending: pending) else { return }
            for row in rows { try row.insert(db) }
            if var conversation = try ChatConversationRow.fetchOne(db, key: id) {
                conversation.updatedAt = updatedAt
                try conversation.update(db)
            }
        }) != nil
        // Kept on failure: the next write retries it before any later row
        // can quote that mail.
        if stored { provenance.committed(pending) }
    }

    private static func encode<T: Encodable>(_ value: [T]) -> String {
        guard let data = try? JSONEncoder().encode(value),
              let json = String(data: data, encoding: .utf8) else { return "[]" }
        return json
    }
}
