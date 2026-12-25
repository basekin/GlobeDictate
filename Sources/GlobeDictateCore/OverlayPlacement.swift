import CoreGraphics

/// Overlay frames in AppKit screen coordinates (y grows upwards).
public enum OverlayPlacement {
    /// Below and to the right of the cursor, moved as needed to stay inside `visibleFrame`.
    public static func frame(
        cursor: CGPoint, size: CGSize, visibleFrame: CGRect, offset: CGFloat = 24
    ) -> CGRect {
        let x = min(cursor.x + offset, visibleFrame.maxX - size.width)
        let y = min(cursor.y - offset - size.height, visibleFrame.maxY - size.height)
        return CGRect(
            origin: CGPoint(x: max(x, visibleFrame.minX), y: max(y, visibleFrame.minY)),
            size: size
        )
    }

    public static func centered(size: CGSize, in visibleFrame: CGRect) -> CGRect {
        CGRect(
            x: visibleFrame.midX - size.width / 2,
            y: visibleFrame.midY - size.height / 2,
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
