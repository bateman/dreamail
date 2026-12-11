import Foundation

/// Compose footer / format-bar controls the user can hide in Settings.
///
/// Stored as a comma-separated list of raw values under
/// `ComposeToolbarVisibility.storageKey` (empty = show everything).
/// Pure helpers stay free of AppKit/SwiftUI so unit tests can drive them.
enum ComposeToolbarItem: String, CaseIterable, Identifiable, Codable {
    // Left tools
    case attach
    case link
    /// Gmail's "Insert files using Drive" (DEC-210).
    case drive
    case signature
    case snippets
    case ai
    // Format strip (no second link — dedicated link button owns ⌘K)
    case bold
    case italic
    case strikethrough
    case code
    case heading
    case quote
    case bullet
    case math

    var id: String { rawValue }

    var title: String {
        switch self {
        case .attach: return "Attach"
        case .link: return "Link"
        case .drive: return "Insert files using Drive"
        case .signature: return "Signature"
        case .snippets: return "Snippets"
        case .ai: return "Help me write"
        case .bold: return "Bold"
        case .italic: return "Italic"
        case .strikethrough: return "Strikethrough"
        case .code: return "Code"
        case .heading: return "Heading"
        case .quote: return "Quote"
        case .bullet: return "Bullet list"
        case .math: return "Math"
        }
    }

    /// Hover tooltip (includes shortcut when one exists).
    var help: String {
        switch self {
        case .attach: return "Attach files"
        case .link: return "Insert link (⌘K)"
        case .drive: return "Insert files using Drive"
        case .signature: return "Insert signature"
        case .snippets: return "Insert a saved snippet (\(AppShortcut.snippets.glyphs))"
        case .ai: return "Help me write: draft or refine the message with AI"
        case .bold: return "Bold (⌘B)"
        case .italic: return "Italic (⌘I)"
        case .strikethrough: return "Strikethrough (⌘⇧X)"
        case .code: return "Code (⌘E)"
        case .heading: return "Heading (⌘⌥1)"
        case .quote: return "Quote (⌘⇧.)"
        case .bullet: return "Bullet list (⌘⇧8)"
        case .math: return "Math (⌘⇧M)"
        }
    }

    var systemImage: String {
        switch self {
        case .attach: return "paperclip"
        case .link: return "link"
        case .drive: return "externaldrive"
        case .signature: return "pencil"
        case .snippets: return "text.badge.plus"
        case .ai: return "sparkles"
        case .bold: return "bold"
        case .italic: return "italic"
        case .strikethrough: return "strikethrough"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .heading: return "number"
        case .quote: return "text.quote"
        case .bullet: return "list.bullet"
        case .math: return "function"
        }
    }

    /// Left cluster before the format strip.
    var isLeftTool: Bool {
        switch self {
        case .attach, .link, .drive, .signature, .snippets, .ai: return true
        default: return false
        }
    }

    /// Markdown format strip items (order matches the bar).
    var isFormat: Bool { !isLeftTool }

    /// Stable Settings / toolbar order.
    static let displayOrder: [ComposeToolbarItem] = [
        .attach, .link, .drive, .signature, .snippets, .ai,
        .bold, .italic, .strikethrough, .code,
        .heading, .quote, .bullet, .math,
    ]

    static let formatOrder: [ComposeToolbarItem] = displayOrder.filter(\.isFormat)

    /// Format items that start the "structure" half of the strip: the bar
    /// draws a hairline where a style item meets a structure item.
    var isStructure: Bool {
        switch self {
        case .heading, .quote, .bullet, .math: return true
        default: return false
        }
    }
}

enum ComposeToolbarVisibility {
    static let storageKey = "composeToolbar.hidden"
    /// Comma-separated raw values in the user's order (empty = default order).
    static let orderKey = "composeToolbar.order"

    /// Every item, in the stored order: ids not known to this build are
    /// dropped, items missing from the list (new in a later version) follow
    /// in the default order.
    static func ordered(from raw: String) -> [ComposeToolbarItem] {
        var seen = Set<ComposeToolbarItem>()
        let stored = raw.split(separator: ",").compactMap {
            ComposeToolbarItem(rawValue: $0.trimmingCharacters(in: .whitespacesAndNewlines))
        }.filter { seen.insert($0).inserted }
        return stored + ComposeToolbarItem.displayOrder.filter { !seen.contains($0) }
    }

    /// The order with `item` moved to `target`'s row among `shown` (the
    /// Settings rows); items this build does not offer follow at the end.
    static func moving(_ item: ComposeToolbarItem, to target: ComposeToolbarItem,
                       in shown: [ComposeToolbarItem], orderRaw: String) -> String? {
        var rows = shown
        guard item != target, let from = rows.firstIndex(of: item),
              let to = rows.firstIndex(of: target) else { return nil }
        rows.insert(rows.remove(at: from), at: to)
        let rest = ordered(from: orderRaw).filter { !rows.contains($0) }
        return encodeOrder(rows + rest)
    }

    /// The order after a list move, ready to store.
    static func encodeOrder(_ items: [ComposeToolbarItem]) -> String {
        items.map(\.rawValue).joined(separator: ",")
    }

    /// Whether this build offers the item at all, whatever the user chose:
    /// `.ai` exists only with the AI features on.
    static func isOffered(_ item: ComposeToolbarItem, aiFeatures: Bool) -> Bool {
        item != .ai || aiFeatures
    }

    /// The Settings list of toggles: only items this build offers.
    static func settingsItems(aiFeatures: Bool, orderRaw: String = "") -> [ComposeToolbarItem] {
        ordered(from: orderRaw).filter { isOffered($0, aiFeatures: aiFeatures) }
    }

    /// Parse the UserDefaults / `@AppStorage` string into a set of hidden raw values.
    /// Unknown tokens are kept so a future version's keys aren't wiped.
    static func hiddenSet(from raw: String) -> Set<String> {
        Set(raw.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty })
    }

    static func encode(_ hidden: Set<String>) -> String {
        hidden.sorted().joined(separator: ",")
    }

    static func isVisible(_ item: ComposeToolbarItem, hiddenRaw: String) -> Bool {
        !hiddenSet(from: hiddenRaw).contains(item.rawValue)
    }

    static func isVisible(_ item: ComposeToolbarItem,
                          hidden: Set<String>) -> Bool {
        !hidden.contains(item.rawValue)
    }

    /// Toggle one item; returns the new encoded string.
    static func toggling(_ item: ComposeToolbarItem, in raw: String) -> String {
        var set = hiddenSet(from: raw)
        if set.contains(item.rawValue) {
            set.remove(item.rawValue)
        } else {
            set.insert(item.rawValue)
        }
        return encode(set)
    }

    /// Force-hide (or show) an item.
    static func setting(_ item: ComposeToolbarItem, hidden: Bool, in raw: String) -> String {
        var set = hiddenSet(from: raw)
        if hidden {
            set.insert(item.rawValue)
        } else {
            set.remove(item.rawValue)
        }
        return encode(set)
    }
}
