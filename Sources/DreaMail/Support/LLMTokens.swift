import Foundation

/// Token counts as the AI features show them. No dollar figures: a price
/// table shipped with the app goes stale, and the provider's console has
/// the real bill (DEC-166).
enum LLMTokens {
    /// Where the removed price editor kept its overrides. Cleared at launch.
    /// shortcut: runs every launch, remove once 0.9 is out.
    static let retiredPricesKey = "llm.prices"

    /// "1.2k in · 300 out"; nil without usage.
    static func label(_ usage: LLMUsage?) -> String? {
        guard let usage else { return nil }
        return "\(compactCount(usage.promptTokens)) in · \(compactCount(usage.completionTokens)) out"
    }

    static func compactCount(_ n: Int) -> String {
        if n >= 1_000_000 { return String(format: "%.1fM", Double(n) / 1_000_000) }
        if n >= 1000 { return String(format: "%.1fk", Double(n) / 1000) }
        return "\(n)"
    }
}
