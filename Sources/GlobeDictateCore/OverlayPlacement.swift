import CoreGraphics

/// Overlay frames in AppKit screen coordinates (y grows upwards).
public enum OverlayPlacement {
    /// Space between the lower edge of the visible frame and the panel. The globe leaves a margin
    /// inside its panel, so this brings the globe itself close to the Dock without touching it: at rest the globe is about
    /// 15 pt above the Dock, and swollen by a very loud voice 4 pt.
    public static let bottomGap: CGFloat = 2

    /// Horizontally in the middle of `visibleFrame`, just above its lower edge, which is the top of
    /// the Dock or, with the Dock hidden or at the side, the bottom of the screen.
    public static func bottomCentre(size: CGSize, in visibleFrame: CGRect) -> CGRect {
        CGRect(
            x: visibleFrame.midX - size.width / 2,
            y: visibleFrame.minY + bottomGap,
            width: size.width,
            height: size.height
        )
    }

    /// Whether a menu bar item can be seen on this screen, all in AppKit coordinates. `notch` is
    /// the part of the menu bar behind the camera housing.
    public static func isInMenuBar(
        _ item: CGRect, screen: CGRect, visibleFrame: CGRect, notch: CGRect?
    ) -> Bool {
        // While the menu bar is hidden, the visible frame reaches the top of the screen or, on
        // screens with a notch, items lie outside it.
        item.width > 0 && item.height > 0 && screen.contains(item)
            && visibleFrame.maxY < screen.maxY && item.minY >= visibleFrame.maxY - 1
            && !(notch.map(item.intersects) ?? false)
    }
}
