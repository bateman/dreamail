import Foundation

/// What compose knows about the message being written, read when a
/// suggestion request is about to be sent (never on each keystroke).
struct InlineSuggestionContext: Equatable, Sendable {
    var subject = ""
    /// Recipient tokens as typed (`Name <address>` or an address): names
    /// let the model pick the right greeting gender and number.
    var recipients: [String] = []
    /// In a reply: the sender and authored text of the message replied to.
    var quotedFrom = ""
    var quotedBody = ""
    /// The user's own earlier messages to these recipients (authored text
    /// only), for language and register.
    var ownerSamples: [String] = []
}

/// What the body editor needs from compose for writing suggestions.
struct InlineSuggestionSource {
    /// Setting on, AI available, no encryption, no `/` picker. Read on
    /// every edit and again after the pause.
    var isAvailable: () -> Bool
    var context: @MainActor () async -> InlineSuggestionContext
}

/// Gmail Smart Compose-style writing suggestions (PR A3): after a pause at
/// the end of a word, one short continuation drawn as ghost text.
enum InlineSuggestions {
    /// Settings → AI → "Writing suggestions". Off by default (DEC-149): each
    /// pause sends the text before the caret to the model provider.
    static let settingKey = "ai.writingSuggestions"
    static let debounce: Duration = .milliseconds(400)
    /// Most characters of the draft sent, counted back from the caret.
    static let prefixLimit = 2_000
    static let quotedLimit = 3_000
    static let sampleCount = 3
    static let maxSuggestionLength = 120
    /// Output cap for local models (`num_predict`); hosted ones are asked
    /// for one short sentence in the prompt.
    static let maxOutputTokens = 48

    /// Never with Encrypt on (or decrypted mail in the draft), never with the
    /// setting off, never with the AI switch off.
    static func available(settingOn: Bool, encrypting: Bool,
                          aiEnabled: Bool = AIFeatures.isEnabled) -> Bool {
        aiEnabled && settingOn && !encrypting
    }

    /// The text sent for a suggestion, or nil when the caret is not at the
    /// end of a word at the end of a line (the ghost is drawn after the
    /// caret, so text after it on the line would sit under the ghost).
    static func requestPrefix(text: String, caretUTF16: Int) -> String? {
        let ns = text as NSString
        guard caretUTF16 > 0, caretUTF16 <= ns.length else { return nil }
        if caretUTF16 < ns.length {
            let next = ns.character(at: caretUTF16)
            guard next == 0x0A || next == 0x0D else { return nil }
        }
        let head = ns.substring(to: caretUTF16)
        guard let last = head.last, last.isLetter || last.isNumber else { return nil }
        // Not inside quoted text, and not on a word or two of nothing.
        let lineStart = ns.lineRange(for: NSRange(location: caretUTF16, length: 0)).location
        let line = ns.substring(with: NSRange(location: lineStart, length: caretUTF16 - lineStart))
        guard !line.trimmingCharacters(in: .whitespaces).hasPrefix(">") else { return nil }
        guard head.trimmingCharacters(in: .whitespacesAndNewlines).count >= 3 else { return nil }
        return String(head.suffix(prefixLimit))
    }

    /// Greeting completion keeps priority over a writing suggestion.
    static func ghost(greeting: String, suggestion: String) -> String {
        greeting.isEmpty ? suggestion : greeting
    }

    /// One line of model output made safe to draw and insert (no controls,
    /// zero-width or bidi characters), at most `maxSuggestionLength`
    /// characters cut at a word. A leading space is kept: it separates the
    /// suggestion from the word before the caret.
    static func cleaned(_ raw: String) -> String {
        let lines = raw.replacingOccurrences(of: "\r", with: "")
            .drop(while: { $0 == "\n" })
            .split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        let first = String(lines.first ?? "")
        // The limit only bounds the work; the cut at a word follows.
        var text = ChatText.line(first, limit: maxSuggestionLength * 4)
        guard !text.isEmpty else { return "" }
        if text.count > maxSuggestionLength {
            let cut = text.prefix(maxSuggestionLength)
            text = cut.lastIndex(of: " ").map { String(cut[..<$0]) } ?? String(cut)
        }
        return (first.first?.isWhitespace == true ? " " : "") + text
    }

    static func context(subject: String, recipients: [String], original: Message?,
                        ownerSamples: [String]) -> InlineSuggestionContext {
        InlineSuggestionContext(
            subject: subject, recipients: recipients,
            quotedFrom: original?.fromHeader ?? "",
            quotedBody: original.map {
                String(LLMPrompts.authoredText($0).trimmingCharacters(in: .whitespacesAndNewlines)
                    .prefix(quotedLimit))
            } ?? "",
            // `styleContext` trims and caps each one.
            ownerSamples: Array(ownerSamples.prefix(sampleCount)))
    }

    static let liveFetch: InlineSuggestionController.Fetch = { prompt in
        var text = ""
        // No notice handler: a length cut is expected here and not worth a log line.
        for try await piece in LLMTaskRunner.stream(task: .suggest, prompt: prompt,
                                                    maxOutputTokens: maxOutputTokens,
                                                    onNotice: { _ in }) {
            text += piece
        }
        return text
    }
}

/// Debounce, single flight, cache and back-off for writing suggestions.
/// Never logs text.
@MainActor
final class InlineSuggestionController {
    /// Prompt in, the model's raw text out.
    typealias Fetch = @MainActor (String) async throws -> String

    static let cacheLifetime: TimeInterval = 120
    static let cacheLimit = 32
    /// After a failure (a 429 the client gave up on, a missing key, no
    /// Ollama), stop asking for this long.
    static let backoff: TimeInterval = 60

    private struct Input: Equatable {
        var text: String
        var caret: Int
    }

    private let fetch: Fetch
    private let debounce: Duration
    private let now: () -> Date
    private var task: Task<Void, Never>?
    private var lastInput: Input?
    // shortcut: keyed by the prefix only, so a changed subject or recipient
    // can reuse an answer for up to `cacheLifetime`; key on the context too
    // if that shows.
    private var cache: [String: (text: String, at: Date)] = [:]
    private var pausedUntil: Date?

    var onSuggestion: ((String) -> Void)?
    private(set) var suggestion = "" {
        didSet { if oldValue != suggestion { onSuggestion?(suggestion) } }
    }

    init(debounce: Duration = InlineSuggestions.debounce,
         now: @escaping () -> Date = Date.init,
         fetch: @escaping Fetch) {
        self.debounce = debounce
        self.now = now
        self.fetch = fetch
    }

    /// Every edit and caret move lands here. The previous request is
    /// cancelled and the ghost hidden; a new one is scheduled when the caret
    /// ends a word. `prompt` is asked after the pause, and nil means "not
    /// now" (setting off, encryption, greeting ghost showing, no focus).
    func inputChanged(text: String, caretUTF16: Int,
                      prompt: @escaping @MainActor (String) async -> String?) {
        let input = Input(text: text, caret: caretUTF16)
        guard input != lastInput else { return }
        stop()
        lastInput = input
        guard let prefix = InlineSuggestions.requestPrefix(text: text, caretUTF16: caretUTF16)
        else { return }
        let previous = task
        let debounce = debounce
        task = Task { [weak self] in
            // Single flight: the cancelled request ends before a new one starts.
            await previous?.value
            do { try await Task.sleep(for: debounce) } catch { return }
            guard let self, !Task.isCancelled else { return }
            if let hit = self.cached(prefix) {
                self.suggestion = hit
                return
            }
            if let until = self.pausedUntil, self.now() < until { return }
            guard let request = await prompt(prefix), !Task.isCancelled else { return }
            do {
                let text = InlineSuggestions.cleaned(try await self.fetch(request))
                guard !Task.isCancelled else { return }
                self.remember(prefix, text)
                self.suggestion = text
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                self.pausedUntil = self.now().addingTimeInterval(Self.backoff)
            }
        }
    }

    /// Hides the ghost and cancels the request (a key, a click, lost focus).
    /// `clearingCache` when suggestions became unavailable (setting off,
    /// Encrypt on): no earlier answer may come back.
    func cancel(clearingCache: Bool = false) {
        stop()
        lastInput = nil
        if clearingCache { cache = [:] }
    }

    /// Tab or → : the text to insert, or nil when there is none.
    func accept() -> String? {
        guard !suggestion.isEmpty else { return nil }
        let text = suggestion
        cancel()
        return text
    }

    private func stop() {
        task?.cancel()
        suggestion = ""
    }

    private func cached(_ prefix: String) -> String? {
        guard let entry = cache[prefix],
              now().timeIntervalSince(entry.at) < Self.cacheLifetime else { return nil }
        // An empty answer is cached too: the same prefix is not asked again.
        return entry.text
    }

    private func remember(_ prefix: String, _ text: String) {
        let date = now()
        cache = cache.filter { date.timeIntervalSince($0.value.at) < Self.cacheLifetime }
        if cache.count >= Self.cacheLimit,
           let oldest = cache.min(by: { $0.value.at < $1.value.at })?.key {
            cache[oldest] = nil
        }
        cache[prefix] = (text, date)
    }
}
