import CoreGraphics
import Foundation

/// Geometry of the attachment strip under a message in `ThreadDetailView`
/// (Gmail on the web): fixed-width tiles that wrap onto new lines.
///
/// The old strip was one horizontal row in a `ScrollView`: with more than a
/// couple of files, or long names, tiles ran off the right edge and could
/// not be seen, opened or downloaded. Contract now: every tile has a fixed
/// width, never wider than the pane, and tiles flow onto new rows, so
/// nothing is ever clipped horizontally.
///
/// Hit-target contract (kept from the earlier chip fix): the tile is one
/// button over its whole area, padding included; the preview (eye) and
/// download buttons sit on top of its trailing edge and appear on hover or
/// keyboard focus.
enum MessageAttachmentChipLayout {
    static let cornerRadius: CGFloat = 8
    static let horizontalPadding: CGFloat = 12
    static let verticalPadding: CGFloat = 8
    static let iconTextSpacing: CGFloat = 10

    /// Fixed tile size. The width only shrinks when the pane is narrower.
    static let tileWidth: CGFloat = 220
    static let tileHeight: CGFloat = 52
    static let spacing: CGFloat = 8

    /// What a click on the tile body does: Quick Look, as before (never Open).
    static let tileAction = "quickLook"
    /// The buttons that appear on hover or keyboard focus, leading → trailing.
    static let hoverActions = ["quickLook", "save"]

    /// Tile width for a pane `available` points wide: the fixed width,
    /// capped at the pane.
    static func effectiveTileWidth(available: CGFloat) -> CGFloat {
        guard available.isFinite else { return tileWidth }
        return max(0, min(tileWidth, available))
    }

    /// Tiles per row for a pane `available` points wide (at least one).
    static func columns(available: CGFloat) -> Int {
        guard available.isFinite else { return Int.max }
        let width = effectiveTileWidth(available: available)
        return max(1, Int(((available + spacing) / (width + spacing)).rounded(.down)))
    }

    /// Frames of `count` tiles in a pane `available` points wide, row by
    /// row, and the size of the whole strip. Every frame lies inside
    /// `0...available` horizontally. With no width limit (`.infinity`) the
    /// tiles sit in one row.
    static func frames(count: Int, available: CGFloat) -> (frames: [CGRect], size: CGSize) {
        guard count > 0 else { return ([], .zero) }
        let width = effectiveTileWidth(available: available)
        let perRow = min(count, columns(available: available))
        var frames: [CGRect] = []
        frames.reserveCapacity(count)
        for index in 0..<count {
            let row = index / perRow
            let column = index % perRow
            frames.append(CGRect(x: CGFloat(column) * (width + spacing),
                                 y: CGFloat(row) * (tileHeight + spacing),
                                 width: width, height: tileHeight))
        }
        let rows = (count + perRow - 1) / perRow
        return (frames, CGSize(width: CGFloat(perRow) * width + CGFloat(perRow - 1) * spacing,
                               height: CGFloat(rows) * tileHeight + CGFloat(rows - 1) * spacing))
    }

    /// Header above the tiles: "1 attachment" / "N attachments".
    static func headerTitle(count: Int) -> String {
        count == 1 ? "1 attachment" : "\(count) attachments"
    }

    /// The download-all button's accessibility label (its help reads
    /// "Download all"); kept from the old "Download all (N)" button.
    static func downloadAllLabel(count: Int) -> String { "Download all (\(count))" }

    /// Tooltip and accessibility label of a tile: the full name, never the
    /// truncated one.
    static func tileAccessibilityLabel(filename: String, sizeText: String) -> String {
        "\(filename), \(sizeText)"
    }
}
