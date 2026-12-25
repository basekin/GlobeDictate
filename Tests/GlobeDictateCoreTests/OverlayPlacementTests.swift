import CoreGraphics
import Testing
@testable import GlobeDictateCore

private let mainScreen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
private let gap = OverlayPlacement.bottomGap

@Test func overlayAtTheBottomCentreOfTheVisibleFrame() {
    let size = CGSize(width: 128, height: 128)
    #expect(OverlayPlacement.bottomCentre(size: size, in: mainScreen)
        == CGRect(x: 896, y: gap, width: 128, height: 128))
}

@Test func overlayStaysAboveTheDockAtTheBottom() {
    // The Dock takes the lower 70 pt, and the menu bar the upper 25.
    let visible = CGRect(x: 0, y: 70, width: 1920, height: 985)
    let f = OverlayPlacement.bottomCentre(size: CGSize(width: 240, height: 240), in: visible)
    #expect(f == CGRect(x: 840, y: 70 + gap, width: 240, height: 240))
}

@Test func overlayIsCentredBesideADockAtTheSide() {
    // The Dock at the left takes 80 pt of the width: the centre is that of the free part.
    let visible = CGRect(x: 80, y: 0, width: 1840, height: 1055)
    let f = OverlayPlacement.bottomCentre(size: CGSize(width: 128, height: 128), in: visible)
    #expect(f == CGRect(x: 936, y: gap, width: 128, height: 128))
}

@Test func overlayOnScreensWithAnyOrigin() {
    let size = CGSize(width: 128, height: 128)
    let secondary = CGRect(x: 1920, y: 0, width: 1920, height: 1080)
    #expect(OverlayPlacement.bottomCentre(size: size, in: secondary)
        == CGRect(x: 2816, y: gap, width: 128, height: 128))
    let below = CGRect(x: -1920, y: -1080, width: 1920, height: 1055)
    #expect(OverlayPlacement.bottomCentre(size: size, in: below)
        == CGRect(x: -1024, y: -1080 + gap, width: 128, height: 128))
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
