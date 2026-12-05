import Foundation
import SwiftUI

/// Gmail's "Density" setting for the thread list: Comfortable (the default)
/// or Compact. App-wide, stored in UserDefaults.
enum ListDensity: String, CaseIterable, Identifiable {
    case comfortable, compact

    static let storageKey = "listDensity"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .comfortable: return "Comfortable"
        case .compact: return "Compact"
        }
    }

    /// A stored value that is not a density (old or edited defaults) is Comfortable.
    static func from(raw: String) -> ListDensity { ListDensity(rawValue: raw) ?? .comfortable }
}

/// The one source of the thread row's vertical measures that depend on the
/// density. Comfortable is today's layout. Section headers do not change.
struct ThreadListMetrics: Equatable {
    let density: ListDensity
    let fontScale: Double

    init(density: ListDensity, fontScale: Double = 1.0) {
        self.density = density
        self.fontScale = fontScale
    }

    /// Padding above and below a thread row's content.
    var rowVerticalPadding: Double { (density == .compact ? 2 : 6) * fontScale }

    /// The row's content: the trailing strip (chips, icons, date).
    var rowContentHeight: Double { ThreadRowChipLayout.trailingStripHeight * fontScale }

    /// Extra hit area of a hover action, above and below. Compact: no more
    /// than the row's padding, so a target never reaches the next row.
    var hitExtraV: Double {
        density == .compact ? min(ThreadRowActionLayout.hitExtraV, rowVerticalPadding)
                            : ThreadRowActionLayout.hitExtraV
    }
}

/// Density of the sidebar, a setting of its own (Settings → Appearance).
/// Comfortable is today's sidebar.
enum SidebarDensity: String, CaseIterable, Identifiable {
    case comfortable, compact

    static let storageKey = "sidebarDensity"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .comfortable: return "Comfortable"
        case .compact: return "Compact"
        }
    }

    static func from(raw: String) -> SidebarDensity { SidebarDensity(rawValue: raw) ?? .comfortable }

    /// Minimum height of a sidebar row, in points. Icons and fonts keep their size.
    var minRowHeight: Double { self == .compact ? 22 : 30 }

    /// The system row size the sidebar list is drawn with: Compact asks for
    /// the small one (the system sets the row's height from it; a minimum
    /// row height, a row inset and a negative padding did not move it).
    /// Comfortable keeps the user's own "Sidebar icon size" setting (`nil`).
    /// Glyph and title sizes stay those of the user's setting
    /// (`mailRowSizeOverride`).
    var listRowSize: SidebarRowSize? { self == .compact ? .small : nil }
}

/// When a thread row wraps onto three lines, as Gmail's rows do in a narrow
/// list (sender and date; subject; snippet and labels).
///
/// Gmail's breakpoint could not be measured; this one is where the single
/// line no longer leaves the subject and snippet a readable stretch: the
/// row's fixed parts at scale 1 plus `minimumTextWidth`, times the font
/// scale.
enum ThreadRowWrapping {
    /// Checkbox, star and unread dot (16 + 16 + 7) and their three 8 pt gaps.
    static let leadingWidth = 63.0
    /// The sender column (168) and its gap.
    static let senderWidth = 176.0
    /// About 30 characters at 14 pt: the subject and a start of the snippet.
    static let minimumTextWidth = 240.0
    /// The spacer's minimum and its gap, the paperclip and its gap, and the
    /// date slot (the four hover actions, 75.5 pt).
    static let trailingWidth = 16.0 + 17.0 + 75.5
    /// The List's own row insets, both sides.
    static let listInsets = 20.0

    /// Narrowest list that keeps the single line, at `fontScale`
    /// (607.5 pt at scale 1).
    static func minimumSingleLineWidth(fontScale: Double) -> Double {
        (leadingWidth + senderWidth + minimumTextWidth + trailingWidth + listInsets) * fontScale
    }

    /// True when a list `width` points wide shows three-line rows.
    static func wraps(width: Double, fontScale: Double) -> Bool {
        width < minimumSingleLineWidth(fontScale: fontScale)
    }
}
