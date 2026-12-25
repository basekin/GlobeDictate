import CoreGraphics
import Testing
@testable import GlobeDictateCore

private let overlaySize = CGSize(width: 160, height: 160)
private let mainScreen = CGRect(x: 0, y: 0, width: 1920, height: 1080)

@Test func overlayBottomRightOfCursor() {
    let f = OverlayPlacement.frame(cursor: .init(x: 500, y: 500), size: overlaySize, visibleFrame: mainScreen)
    #expect(f == CGRect(x: 524, y: 316, width: 160, height: 160))
}

@Test func overlayClampedToScreenEdge() {
    let f = OverlayPlacement.frame(cursor: .init(x: 1900, y: 20), size: overlaySize, visibleFrame: mainScreen)
    #expect(f == CGRect(x: 1760, y: 0, width: 160, height: 160))
}

@Test func overlayClampedToTopLeftWhenCursorIsOutsideVisibleFrame() {
    // Menu bar and Dock areas are outside the visible frame but the cursor can be there.
    let visible = CGRect(x: 80, y: 0, width: 1840, height: 800)
    let f = OverlayPlacement.frame(cursor: .init(x: 0, y: 1075), size: overlaySize, visibleFrame: visible)
    #expect(f == CGRect(x: 80, y: 640, width: 160, height: 160))
}

@Test func overlayOnSecondaryScreen() {
    let secondary = CGRect(x: 1920, y: 0, width: 1920, height: 1080)
    let f = OverlayPlacement.frame(cursor: .init(x: 3830, y: 900), size: overlaySize, visibleFrame: secondary)
    #expect(secondary.contains(f))
    #expect(f == CGRect(x: 3680, y: 716, width: 160, height: 160))
}

@Test func overlayOnScreenWithNegativeOrigin() {
    let visible = CGRect(x: -1920, y: -1080, width: 1920, height: 1080)
    let inside = OverlayPlacement.frame(cursor: .init(x: -1000, y: -500), size: overlaySize, visibleFrame: visible)
    #expect(inside == CGRect(x: -976, y: -684, width: 160, height: 160))
    let corner = OverlayPlacement.frame(cursor: .init(x: -5, y: -1075), size: overlaySize, visibleFrame: visible)
    #expect(corner == CGRect(x: -160, y: -1080, width: 160, height: 160))
}

@Test func overlayCenteredInVisibleFrame() {
    let size = CGSize(width: 240, height: 240)
    #expect(OverlayPlacement.centered(size: size, in: mainScreen)
        == CGRect(x: 840, y: 420, width: 240, height: 240))
    #expect(OverlayPlacement.centered(size: size, in: CGRect(x: -1920, y: -1080, width: 1920, height: 1080))
        == CGRect(x: -1080, y: -660, width: 240, height: 240))
}

@Test func onlyAVisibleMenuBarItemCounts() {
    // An external display, and a built-in one with a notch below it.
    let external = CGRect(x: 0, y: 0, width: 2560, height: 1440)
    let externalVisible = CGRect(x: 0, y: 0, width: 2560, height: 1410)
    let builtIn = CGRect(x: 465, y: -982, width: 1512, height: 982)
    let builtInVisible = CGRect(x: 465, y: -904, width: 1512, height: 871)
    let notch = CGRect(x: 1128, y: -32, width: 185, height: 32)
    func isThere(_ x: CGFloat, _ y: CGFloat, _ screen: CGRect, _ visible: CGRect, notch: CGRect? = nil) -> Bool {
        OverlayPlacement.isInMenuBar(
            CGRect(x: x, y: y, width: 18, height: 18), screen: screen, visibleFrame: visible, notch: notch)
    }
    #expect(isThere(1838, 1416, external, externalVisible))
    #expect(isThere(1400, -25, builtIn, builtInVisible, notch: notch))
    // Behind the notch, or partly.
    #expect(!isThere(1247, -25, builtIn, builtInVisible, notch: notch))
    #expect(!isThere(1300, -25, builtIn, builtInVisible, notch: notch))
    // Menu bar hidden: no room for it, or the item moved out of the screen.
    #expect(!isThere(1838, 1416, external, external))
    #expect(!isThere(1838, 1446, external, externalVisible))
    // Not placed yet, pushed off the side, or on the other screen.
    #expect(!isThere(0, 0, external, externalVisible))
    #expect(!isThere(-900, 1416, external, externalVisible))
    #expect(!isThere(1838, 1416, builtIn, builtInVisible))
    #expect(!OverlayPlacement.isInMenuBar(.zero, screen: external, visibleFrame: externalVisible, notch: nil))
}
