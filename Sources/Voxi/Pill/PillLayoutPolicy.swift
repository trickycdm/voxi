import Foundation

/// Pure geometry for where the pill sits on screen. Kept free of AppKit so
/// it can be unit-tested; `PillPanel` feeds it `NSScreen` frames.
enum PillLayoutPolicy {
    /// Default gap between the pill and whatever is directly below it.
    static let defaultPadding: CGFloat = 24
    /// Minimum distance from the *physical* bottom edge of the screen.
    /// `NSScreen.visibleFrame` only reserves Dock space while the Dock is
    /// visible; with auto-hide on it reports (almost) the full screen, which
    /// would drop the pill into the Dock's slide-in zone. 96 pt clears a
    /// default-size Dock (~70–80 pt) with room to spare.
    static let defaultMinBottomInset: CGFloat = 96

    /// Bottom-centre origin for a pill of `size` (AppKit coordinates: origin
    /// is bottom-left). Horizontally centred on `visibleFrame`; vertically the
    /// higher of "just above the visible area" and "minimum inset from the
    /// physical screen bottom", so the pill is never buried under a hidden Dock.
    static func bottomCenterOrigin(
        size: CGSize,
        screenFrame: CGRect,
        visibleFrame: CGRect,
        padding: CGFloat = defaultPadding,
        minBottomInset: CGFloat = defaultMinBottomInset
    ) -> CGPoint {
        let x = visibleFrame.midX - size.width / 2
        let y = max(visibleFrame.minY + padding, screenFrame.minY + minBottomInset)
        return CGPoint(x: x, y: y)
    }
}
