import AppKit
import GlobeDictateCore
import simd

/// Where everything of the hint for a waiting text is: the globe, small, and beside it the keys that type
/// the text, with a caption below. In points from the middle of its panel, to the
/// right and up. The keys are drawn by the system and then set in dots, so any name works.
struct HintLayout {
    /// Middle of a dot and its radius.
    var dots: [SIMD3<Float>] = []
    var plate = CGRect.zero
    var caption = ""
    /// The middle of the text.
    var captionAt = CGPoint.zero
    /// Of the small globe.
    var globeAt = CGPoint.zero
    static let globeRadius: CGFloat = 21
    var panel = CGSize.zero

    static let captionFont = NSFont.systemFont(ofSize: 11, weight: .medium)
    /// The middle of the resting globe above the lower edge of its panel, which is also that of this one.
    static let middleHeight = OverlayPanel.size.height / 2
    /// Around the plate, for the dots on their way.
    private static let room: CGFloat = 60
    private static let padding = CGSize(width: 18, height: 10)
    private static let gap: CGFloat = 6

    /// `shortcut`: nil if only the menu types the text.
    init(shortcut: String?, caption: String? = nil) {
        let caption = caption ?? (shortcut == nil ? Text.waitingHintMenu() : Text.waitingHint())
        self.caption = caption
        let captionSize = Self.size(of: caption, Self.captionFont)
        let picture = shortcut.map(Self.picture)
        let written = picture?.size ?? .zero

        let globeWidth = 2 * Self.globeRadius + 14
        let textWidth = max(written.width, captionSize.width)
        let textHeight = captionSize.height + (picture == nil ? 0 : written.height + Self.gap)
        let size = CGSize(
            width: globeWidth + textWidth + 2 * Self.padding.width,
            height: max(textHeight, 2 * Self.globeRadius) + 2 * Self.padding.height
        )
        panel = CGSize(width: ceil(size.width + 2 * Self.room), height: 2 * Self.middleHeight + 24)
        // The panel is higher than that of the globe, for the dust that rises.
        let middle = Self.middleHeight - panel.height / 2
        plate = CGRect(x: -size.width / 2, y: middle - size.height / 2, width: size.width, height: size.height)
        let textX = globeWidth / 2
        captionAt = CGPoint(x: textX, y: middle - textHeight / 2 + captionSize.height / 2)
        globeAt = CGPoint(x: plate.minX + Self.padding.width + Self.globeRadius, y: middle)
        if let picture {
            let corner = CGPoint(x: textX - written.width / 2, y: middle + textHeight / 2 - written.height)
            dots = Stipple.dots(in: picture).map { $0 + SIMD3(Float(corner.x), Float(corner.y), 0) }
        }
    }

    static func size(of text: String, _ font: NSFont) -> CGSize {
        let size = NSAttributedString(string: text, attributes: [.font: font]).size()
        return CGSize(width: ceil(size.width), height: ceil(size.height))
    }

    // MARK: - Picture of the keys

    struct Picture {
        var size: CGSize
        var draw: () -> Void
    }

    /// "fn+⌃M" is fn, ⌃ and M.
    static func keyNames(_ shortcut: String) -> [String] {
        var rest = Substring(shortcut), names: [String] = []
        if rest.hasPrefix("fn+"), rest.count > 3 {
            names.append("fn")
            rest = rest.dropFirst(3)
        }
        while let first = rest.first, "⌃⌥⇧⌘".contains(first), rest.count > 1 { names.append(String(rest.removeFirst())) }
        return names + [String(rest)]
    }

    private static func picture(_ shortcut: String) -> Picture {
        let font = NSFont.systemFont(ofSize: 30, weight: .heavy)
        let name = keyNames(shortcut).joined(separator: " + ")
        let text = size(of: name, font)
        // Without the empty space above and below the letters.
        let box = CGRect(x: 0, y: 0, width: text.width, height: ceil(font.capHeight - font.descender))
        return Picture(size: box.size) {
            NSAttributedString(string: name, attributes: [.font: font, .foregroundColor: NSColor.white]).draw(at: .zero)
        }
    }
}

/// Sets a picture in dots. They follow its outline, which keeps small letters readable.
enum Stipple {
    /// Pixels per point of the picture that is measured.
    private static let scale = 6

    /// Of the dots, in points.
    private static let radius: Float = 0.7
    private static let spacing: Float = 1.24

    static func dots(in picture: HintLayout.Picture) -> [SIMD3<Float>] {
        let width = Int(ceil(picture.size.width)) * scale, height = Int(ceil(picture.size.height)) * scale
        guard width > 2, height > 2, let depth = depths(picture.draw, width, height) else { return [] }
        let unit = Float(scale)
        // From the outline inwards, line by line, and then whatever is still free.
        let first = 0.75 * radius * unit, step = 0.86 * spacing * unit
        let deepest = depth.max() ?? 0
        var passes = stride(from: first, through: max(first, deepest), by: step).map { $0...($0 + 1) }
        passes.append(first...max(first, deepest))
        // The thinnest lines are nowhere deep enough.
        passes.append(0.5...max(0.5, deepest))

        let cell = max(1, Int(spacing * unit))
        let columns = width / cell + 1
        var grid = [[SIMD2<Float>]](repeating: [], count: columns * (height / cell + 1))
        func isFree(_ at: SIMD2<Float>, _ distance: Float) -> Bool {
            let column = Int(at.x) / cell, row = Int(at.y) / cell
            for y in max(0, row - 2)...min(height / cell, row + 2) {
                for x in max(0, column - 2)...min(columns - 1, column + 2) {
                    if grid[y * columns + x].contains(where: { simd_distance($0, at) < distance }) { return false }
                }
            }
            return true
        }
        var dots: [SIMD3<Float>] = []
        for (number, pass) in passes.enumerated() {
            let distance = (number == passes.count - 1 ? 1.25 : 1) * spacing * unit
            for y in 0..<height {
                for x in 0..<width where pass.contains(depth[y * width + x]) {
                    let at = SIMD2(Float(x), Float(y))
                    guard isFree(at, distance) else { continue }
                    grid[y / cell * columns + x / cell].append(at)
                    dots.append(SIMD3((at.x + 0.5) / unit, (at.y + 0.5) / unit, radius))
                }
            }
        }
        return dots
    }

    /// How deep every pixel is inside the picture, in pixels; 0 outside. Rows from below.
    private static func depths(_ drawing: () -> Void, _ width: Int, _ height: Int) -> [Float]? {
        var ink = [UInt8](repeating: 0, count: width * height)
        let isDrawn = ink.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(
                data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
            context.setFillColor(gray: 1, alpha: 1)
            context.setStrokeColor(gray: 1, alpha: 1)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            NSColor.white.set()
            drawing()
            NSGraphicsContext.restoreGraphicsState()
            return true
        }
        guard isDrawn else { return nil }
        var depth = [Float](repeating: 0, count: width * height)
        // Two sweeps that carry the distance to the nearest pixel outside along.
        func sweep(_ x: Int, _ y: Int, _ side: Int) {
            guard ink[(height - 1 - y) * width + x] > 127 else { return }
            func beyond(_ dx: Int, _ dy: Int, _ length: Float) -> Float {
                let (x, y) = (x + dx, y + dy)
                return (0..<width).contains(x) && (0..<height).contains(y) ? depth[y * width + x] + length : length
            }
            let old = side < 0 ? Float.infinity : depth[y * width + x]
            depth[y * width + x] = min(
                old, beyond(side, 0, 1), beyond(0, side, 1), beyond(side, side, 1.414), beyond(-side, side, 1.414)
            )
        }
        for y in 0..<height { for x in 0..<width { sweep(x, y, -1) } }
        for y in (0..<height).reversed() { for x in (0..<width).reversed() { sweep(x, y, 1) } }
        return depth
    }
}
