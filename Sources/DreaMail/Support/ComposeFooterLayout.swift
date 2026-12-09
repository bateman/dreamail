import CoreGraphics
import Foundation

/// Pure layout contract for the compose footer (documented + unit-tested).
///
/// The footer is Gmail's: Send (with Send + archive in a reply) at the far
/// left, the tools and "⋮" More options in the middle, Discard at the far
/// right. The live SwiftUI structure in `ComposeView` enforces it with two
/// fixed ends (`.fixedSize()`, layoutPriority 1) around the tools
/// (`.frame(minWidth: 0).clipped()`, layoutPriority 0), whose last buttons
/// move into "⋮" when they do not fit (ViewThatFits). These helpers encode
/// the same numbers for regression tests; they are not called from the view.
///
/// Contract: both ends always get their ideal width; the tools receive
/// only the remainder. Without that split the HStack's ideal width
/// overflowed and the card's clip cut Send (the screenshot bug).
/// The order itself is checked on the real footer (`ComposeFooterUITests`).
enum ComposeFooterLayout {
    /// Width left for the tools and "⋮" after the two ends (Send, Discard)
    /// claim their ideal size (`rightClusterWidth`: both ends). Never negative.
    static func leftToolsMaxWidth(cardInnerWidth: CGFloat,
                                  rightClusterWidth: CGFloat) -> CGFloat {
        max(0, cardInnerWidth - max(0, rightClusterWidth))
    }

    /// The ends stay fully on-screen whenever the card can fit them.
    static func rightClusterFits(cardInnerWidth: CGFloat,
                                 rightClusterWidth: CGFloat) -> Bool {
        guard rightClusterWidth > 0 else { return true }
        return cardInnerWidth + 0.5 >= rightClusterWidth
    }
}
