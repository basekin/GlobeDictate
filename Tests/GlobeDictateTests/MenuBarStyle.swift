import AppKit
@testable import GlobeDictate

/// A menu bar for previews. Glyphs are template images, which macOS draws white or black.
struct MenuBarStyle {
    let top: SIMD3<Double>
    let bottom: SIMD3<Double>
    let glyph: CGFloat

    /// The two bars of the user's displays, and a plain dark and light one.
    static let salmon = MenuBarStyle(top: [0.80, 0.42, 0.35], bottom: [0.73, 0.37, 0.31], glyph: 1)
    static let green = MenuBarStyle(top: [0.80, 0.88, 0.57], bottom: [0.75, 0.84, 0.52], glyph: 0)
    static let dark = MenuBarStyle(top: [0.13, 0.13, 0.14], bottom: [0.11, 0.11, 0.12], glyph: 1)
    static let light = MenuBarStyle(top: [0.95, 0.95, 0.96], bottom: [0.93, 0.93, 0.94], glyph: 0)
    static let all = [salmon, green, dark, light]

    func fill(_ rect: CGRect, in context: CGContext) {
        let colours = [top, bottom].map { CGColor(srgbRed: $0.x, green: $0.y, blue: $0.z, alpha: 1) }
        let gradient = CGGradient(colorsSpace: context.colorSpace, colors: colours as CFArray, locations: nil)!
        context.saveGState()
        context.clip(to: rect)
        context.drawLinearGradient(
            gradient, start: CGPoint(x: 0, y: rect.maxY), end: CGPoint(x: 0, y: rect.minY), options: [])
        context.restoreGState()
    }

    /// As macOS draws a template image: its opacity, in the colour of the bar's glyphs.
    func draw(_ template: CGImage, in rect: CGRect, of context: CGContext) {
        context.saveGState()
        context.setAlpha(0.9)
        context.beginTransparencyLayer(in: rect, auxiliaryInfo: nil)
        context.draw(template, in: rect)
        context.setBlendMode(.sourceIn)
        context.setFillColor(gray: glyph, alpha: 1)
        context.fill(rect)
        context.endTransparencyLayer()
        context.restoreGState()
    }

    /// Icons like those next to ours, with the clock at the right end. `right` is the end of the bar.
    /// Returns the middle of the gap for our icon.
    func drawNeighbours(right: CGFloat, middle: CGFloat, in context: CGContext) -> CGFloat {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        defer { NSGraphicsContext.restoreGraphicsState() }
        let colour = NSColor(white: glyph, alpha: 0.9)
        let clock = NSAttributedString(string: "Thu Dec 24  13:55", attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: colour,
        ])
        var x = right - clock.size().width - 12
        clock.draw(at: CGPoint(x: x, y: middle - clock.size().height / 2))
        var gap: CGFloat = 0
        for name in ["switch.2", "magnifyingglass", "play.circle", "battery.75percent", "wifi", "", "asterisk", "triangle", "chevron.right"] {
            x -= 36
            if name.isEmpty { gap = x; continue }
            let configuration = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
                .applying(.init(paletteColors: [colour]))
            guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(configuration) else { continue }
            symbol.draw(in: CGRect(
                x: x - symbol.size.width / 2, y: middle - symbol.size.height / 2,
                width: symbol.size.width, height: symbol.size.height))
        }
        return gap
    }
}
