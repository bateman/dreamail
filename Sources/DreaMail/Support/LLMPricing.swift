import Foundation

/// USD price per million tokens for one model.
struct LLMPrice: Codable, Equatable, Sendable {
    var inputPerMTok: Double
    var outputPerMTok: Double
}

/// Local, editable price table. Tokens are the source of truth; prices
/// drift, so dollar figures are estimates. Subscription (OAuth) providers
/// show token counts only.
enum LLMPricing {
    static let defaultsKey = "llm.prices"

    static func matchKey(model: String) -> String {
        model.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Shipped defaults, matched by longest key prefix. Update freely;
    /// user overrides win.
    static func shippedDefaults() -> [String: LLMPrice] {
        [
            "claude-fable-5": LLMPrice(inputPerMTok: 10, outputPerMTok: 50),
            "claude-opus-5": LLMPrice(inputPerMTok: 5, outputPerMTok: 25),
            // Dated Opus 4 ids are the newer $15/$75 tier. Keep the broad
            // Opus 4 row for older ids; longest-prefix matching selects these
            // more specific entries first.
            "claude-opus-4-2025": LLMPrice(inputPerMTok: 15, outputPerMTok: 75),
            "claude-opus-4-1": LLMPrice(inputPerMTok: 15, outputPerMTok: 75),
            "claude-opus-4-0": LLMPrice(inputPerMTok: 15, outputPerMTok: 75),
            "claude-opus-4": LLMPrice(inputPerMTok: 5, outputPerMTok: 25),
            "claude-sonnet-5": LLMPrice(inputPerMTok: 3, outputPerMTok: 15),
            "claude-sonnet-4": LLMPrice(inputPerMTok: 3, outputPerMTok: 15),
            "claude-3-7-sonnet": LLMPrice(inputPerMTok: 3, outputPerMTok: 15),
            "claude-3-5-sonnet": LLMPrice(inputPerMTok: 3, outputPerMTok: 15),
            "claude-3-5-haiku": LLMPrice(inputPerMTok: 0.8, outputPerMTok: 4),
            "claude-haiku-4-5": LLMPrice(inputPerMTok: 1, outputPerMTok: 5),
            "gpt-5": LLMPrice(inputPerMTok: 1.25, outputPerMTok: 10),
            "gpt-5-mini": LLMPrice(inputPerMTok: 0.25, outputPerMTok: 2),
            "gpt-5-nano": LLMPrice(inputPerMTok: 0.05, outputPerMTok: 0.4),
            "grok-4.6": LLMPrice(inputPerMTok: 2, outputPerMTok: 6),
            "grok-4.1-fast": LLMPrice(inputPerMTok: 0.2, outputPerMTok: 0.5),
            "grok-4.20": LLMPrice(inputPerMTok: 1.25, outputPerMTok: 2.5),
            "grok-4": LLMPrice(inputPerMTok: 3, outputPerMTok: 15),
            "grok-4-fast": LLMPrice(inputPerMTok: 0.2, outputPerMTok: 0.5),
            "gemini-3.7-pro": LLMPrice(inputPerMTok: 1.25, outputPerMTok: 10),
            "gemini-3.7-flash": LLMPrice(inputPerMTok: 0.15, outputPerMTok: 0.60),
            "gemini-3.1-pro": LLMPrice(inputPerMTok: 1.25, outputPerMTok: 10),
            "gemini-3.1-flash-lite": LLMPrice(inputPerMTok: 0.075, outputPerMTok: 0.30),
            "gemini-3.6-flash": LLMPrice(inputPerMTok: 0.15, outputPerMTok: 0.60),
            "gemini-2.5-pro": LLMPrice(inputPerMTok: 1.25, outputPerMTok: 10),
            "gemini-2.5-flash": LLMPrice(inputPerMTok: 0.15, outputPerMTok: 0.60),
            "gemini-2.0-flash": LLMPrice(inputPerMTok: 0.10, outputPerMTok: 0.40),
            "gemini-2.0-flash-lite": LLMPrice(inputPerMTok: 0.075, outputPerMTok: 0.30),
            "gemini-1.5-pro": LLMPrice(inputPerMTok: 1.25, outputPerMTok: 5.0),
            "gemini-1.5-flash": LLMPrice(inputPerMTok: 0.075, outputPerMTok: 0.30),
        ]
    }

    /// The longest matching key across both tables wins, so an override for
    /// "gpt-5" does not reprice "gpt-5-mini". On equal key length the override wins.
    static func price(model: String, overrides: [String: LLMPrice]) -> LLMPrice? {
        let key = matchKey(model: model)
        let mine = longestPrefixMatch(key: key, in: overrides)
        let shipped = longestPrefixMatch(key: key, in: shippedDefaults())
        guard let shipped else { return mine?.price }
        guard let mine else { return shipped.price }
        return shipped.key.count > mine.key.count ? shipped.price : mine.price
    }

    /// Exact key wins; otherwise the longest non-empty prefix key wins.
    private static func longestPrefixMatch(key: String, in table: [String: LLMPrice])
        -> (key: String, price: LLMPrice)? {
        if let exact = table[key] { return (key, exact) }
        return table
            .filter { key.hasPrefix($0.key) && !$0.key.isEmpty }
            .max { $0.key.count < $1.key.count }
            .map { ($0.key, $0.value) }
    }

    static func loadOverrides(from defaults: UserDefaults = .standard) -> [String: LLMPrice] {
        guard let data = defaults.data(forKey: defaultsKey),
              let stored = try? JSONDecoder().decode([String: LLMPrice].self, from: data)
        else { return [:] }
        return stored
    }

    static func saveOverrides(_ overrides: [String: LLMPrice],
                              to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(overrides) {
            defaults.set(data, forKey: defaultsKey)
        }
    }

    /// Upper bound for an edited price, USD per million tokens. Catches typos
    /// (an extra zero, a pasted token count), not real prices.
    static let maxEditablePrice = 1000.0

    /// Parses an edited price field: a plain decimal from 0 to `maxEditablePrice`.
    static func parsePrice(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        // Plain decimals only: Double() would also take "0x10", "1e2", "nan".
        guard trimmed.range(of: #"^(\d+\.?\d*|\.\d+)$"#, options: .regularExpression) != nil,
              let value = Double(trimmed), value.isFinite,
              value >= 0, value <= maxEditablePrice else { return nil }
        return value
    }

    /// Models the editor lists: the models of keyed providers (their default,
    /// fetched list and per-task picks), de-duplicated by match key, sorted.
    /// Subscription providers and the built-in Ollama have no dollar price.
    static func editableModels(providers: [LLMProviderConfig],
                               assignments: [LLMTaskAssignment]) -> [String] {
        var byKey: [String: String] = [:]
        for provider in providers
        where provider.authMode == .apiKey && provider.id != LLMProviderStore.builtInOllamaID {
            let assigned = assignments.filter { $0.providerID == provider.id }.map(\.model)
            for model in [provider.defaultModel] + (provider.models ?? []) + assigned {
                let key = matchKey(model: model)
                if !key.isEmpty { byKey[key] = byKey[key] ?? model }
            }
        }
        return byKey.values.sorted { matchKey(model: $0) < matchKey(model: $1) }
    }

    static func cost(usage: LLMUsage, price: LLMPrice) -> Double {
        let input = Double(usage.promptTokens) * price.inputPerMTok
            + Double(usage.cacheCreationInputTokens) * price.inputPerMTok * 1.25
            + Double(usage.cacheReadInputTokens) * price.inputPerMTok * 0.1
        return input / 1_000_000
            + Double(usage.completionTokens) / 1_000_000 * price.outputPerMTok
    }

    /// "1.2k in · 300 out · $0.0081" for keyed providers with a known price;
    /// "1.2k in · 300 out" for OAuth or unknown-price models; nil without usage.
    static func costLabel(usage: LLMUsage?, config: LLMProviderConfig,
                          model: String, overrides: [String: LLMPrice]) -> String? {
        guard let usage else { return nil }
        let tokens = "\(compactCount(usage.promptTokens)) in · \(compactCount(usage.completionTokens)) out"
        if case .oauth = config.authMode { return tokens }
        guard let price = price(model: model, overrides: overrides) else { return tokens }
        return "\(tokens) · \(formatUSD(cost(usage: usage, price: price)))"
    }

    static func formatUSD(_ value: Double) -> String {
        value < 0.01 ? String(format: "$%.4f", value) : String(format: "$%.2f", value)
    }

    static func compactCount(_ n: Int) -> String {
        if n >= 1_000_000 { return String(format: "%.1fM", Double(n) / 1_000_000) }
        if n >= 1000 { return String(format: "%.1fk", Double(n) / 1000) }
        return "\(n)"
    }
}
