import SwiftUI

/// Wraps its subviews onto new rows as fixed-width tiles
/// (`MessageAttachmentChipLayout.frames`), never wider than the pane.
struct AttachmentTileGrid: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        MessageAttachmentChipLayout.frames(
            count: subviews.count, available: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize,
                       subviews: Subviews, cache: inout ()) {
        let laidOut = MessageAttachmentChipLayout.frames(
            count: subviews.count, available: bounds.width)
        for (subview, frame) in zip(subviews, laidOut.frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          anchor: .topLeading,
                          proposal: ProposedViewSize(width: frame.width, height: frame.height))
        }
    }
}
