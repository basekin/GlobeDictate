// Draws the app icon and writes Resources/AppIcon.icns.
//
//   swift scripts/make_app_icon.swift                    the default design (bulge)
//   swift scripts/make_app_icon.swift dots               another design: dots, slices or bulge
//   swift scripts/make_app_icon.swift dots --png 1024 out.png
//                                                        one size as a PNG; the icns stays as it is
//
// Every design is a globe with one red spot, the voice. Coordinates are those of Apple's
// 1024-point icon grid with y pointing down: an 824-point tile centred on the canvas.

import SwiftUI

// MARK: - Palette and drawing

func color(_ red: Double, _ green: Double, _ blue: Double) -> CGColor {
    CGColor(srgbRed: red / 255, green: green / 255, blue: blue / 255, alpha: 1)
}

let ink = color(20, 19, 18)
let paper = color(246, 242, 235)
let voice = color(228, 72, 58)

let canvas = 1024.0
let centre = canvas / 2

struct Dot {
    var x, y, radius: Double
    var color: CGColor
}

func fill(_ dot: Dot, in context: CGContext) {
    context.setFillColor(dot.color)
    context.fillEllipse(in: CGRect(
        x: dot.x - dot.radius, y: dot.y - dot.radius, width: 2 * dot.radius, height: 2 * dot.radius))
}

func fillTile(_ color: CGColor, in context: CGContext) {
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    context.setFillColor(color)
    context.addPath(RoundedRectangle(cornerRadius: 185.4, style: .continuous).path(in: tile).cgPath)
    context.fillPath()
}

/// The smallest bitmap in the icns: it gets fewer, larger shapes, measured in its own pixels.
let smallest = 32
let smallPixel = canvas / Double(smallest)

// MARK: - Dots: a sphere of 19 dots, one of them swollen by the voice

func drawDots(in context: CGContext, pixels: Int) {
    fillTile(ink, in: context)
    (pixels <= smallest ? smallDots() : sphereDots()).forEach { fill($0, in: context) }
}

/// Rings of 1, 6 and 12 dots at equal angles on a sphere seen from the front: they shrink and move
/// closer together towards the rim. One dot of the inner ring swells and pushes out between its neighbours.
func sphereDots() -> [Dot] {
    let globeRadius = 262.0, ringAngle = 0.525, gap = 17.0
    let towardsVoice = Double.pi / 4
    var dots: [Dot] = []
    for ring in 0...2 {
        let latitude = Double(ring) * ringAngle
        let distance = globeRadius * sin(latitude) / sin(2 * ringAngle)
        let radius = 66 * (0.25 + 0.75 * cos(latitude))
        for index in 0..<max(1, 6 * ring) {
            let angle = towardsVoice + 2 * .pi * (Double(index) + (ring == 2 ? 0.5 : 0)) / Double(max(1, 6 * ring))
            dots.append(Dot(x: distance * cos(angle), y: distance * sin(angle), radius: radius, color: paper))
        }
    }
    let swollen = 1
    dots[swollen].x *= 1.12
    dots[swollen].y *= 1.12
    dots[swollen].radius = 92
    dots[swollen].color = voice

    // Push overlapping dots apart until every gap is at least `gap`; the red dot stays put.
    for _ in 0..<400 {
        for a in dots.indices {
            for b in dots.indices where b > a {
                let dx = dots[b].x - dots[a].x, dy = dots[b].y - dots[a].y
                let distance = hypot(dx, dy)
                let missing = dots[a].radius + dots[b].radius + gap - distance
                guard missing > 0 else { continue }
                let shareOfA = a == swollen ? 0 : b == swollen ? 1 : 0.5
                dots[a].x -= dx / distance * missing * shareOfA
                dots[a].y -= dy / distance * missing * shareOfA
                dots[b].x += dx / distance * missing * (1 - shareOfA)
                dots[b].y += dy / distance * missing * (1 - shareOfA)
            }
        }
    }
    return centred(dots)
}

/// Seven dots, for sizes at which nineteen would blur into gray.
func smallDots() -> [Dot] {
    let pitch = 6.3 * smallPixel, radius = 2.7 * smallPixel, voiceRadius = 3.9 * smallPixel
    var dots = [Dot(x: 0, y: 0, radius: radius, color: paper)]
    for index in 0..<6 {
        let angle = Double.pi / 4 + Double(index) * .pi / 3
        let isVoice = index == 0
        let distance = isVoice ? pitch + voiceRadius - radius : pitch
        dots.append(Dot(
            x: distance * cos(angle), y: distance * sin(angle),
            radius: isVoice ? voiceRadius : radius, color: isVoice ? voice : paper))
    }
    return centred(dots)
}

/// Moves the dots so that their bounding box is centred on the canvas.
func centred(_ dots: [Dot]) -> [Dot] {
    func middle(_ position: (Dot) -> Double) -> Double {
        (dots.map { position($0) - $0.radius }.min()! + dots.map { position($0) + $0.radius }.max()!) / 2
    }
    let x = middle(\.x), y = middle(\.y)
    return dots.map { Dot(x: $0.x - x + centre, y: $0.y - y + centre, radius: $0.radius, color: $0.color) }
}

// MARK: - Slices: a globe cut into sound bars, one of them raised by the voice

func drawSlices(in context: CGContext, pixels: Int) {
    fillTile(paper, in: context)
    let count = 5, raised = 3
    let isSmall = pixels <= smallest
    let width = isSmall ? 3 * smallPixel : 88
    let gap = isSmall ? smallPixel : 30
    let overshoot = isSmall ? 2 * smallPixel : 52
    // Nineteen small pixels cannot be centred on thirty-two; half a pixel keeps the edges sharp.
    let centre = isSmall ? centre - smallPixel / 2 : centre
    let span = Double(count) * width + Double(count - 1) * gap
    let radius = span / 2
    for index in 0..<count {
        let left = centre - radius + Double(index) * (width + gap)
        if index == raised {
            let offset = left + width / 2 - centre
            let half = (radius * radius - offset * offset).squareRoot() + overshoot
            let bar = CGRect(x: left, y: canvas / 2 - half, width: width, height: 2 * half)
            context.setFillColor(voice)
            context.addPath(CGPath(
                roundedRect: bar, cornerWidth: width / 2, cornerHeight: width / 2, transform: nil))
            context.fillPath()
        } else {
            context.saveGState()
            context.clip(to: CGRect(x: left, y: 0, width: width, height: canvas))
            fill(Dot(x: centre, y: canvas / 2, radius: radius, color: ink), in: context)
            context.restoreGState()
        }
    }
}

// MARK: - Bulge: a plain globe with the voice pushing out of its edge

func drawBulge(in context: CGContext, pixels: Int) {
    fillTile(ink, in: context)
    let globe = Dot(x: 474, y: 474, radius: 218, color: paper)
    let bulge = Dot(x: 660, y: 660, radius: 108, color: voice)
    // Two circles touch both the globe and the bulge from outside; between them runs the neck.
    let neck = 150.0
    let distance = hypot(bulge.x - globe.x, bulge.y - globe.y)
    let globeSide = globe.radius + neck, bulgeSide = bulge.radius + neck
    let along = (distance * distance + globeSide * globeSide - bulgeSide * bulgeSide) / (2 * distance)
    let across = (globeSide * globeSide - along * along).squareRoot()
    let axis = Double.pi / 4
    let globeTurn = atan2(across, along), bulgeTurn = atan2(across, distance - along)

    let outline = CGMutablePath()
    func arc(_ x: Double, _ y: Double, _ radius: Double, _ start: Double, _ end: Double, clockwise: Bool) {
        outline.addArc(
            center: CGPoint(x: x, y: y), radius: radius, startAngle: start, endAngle: end, clockwise: clockwise)
    }
    func neckCentre(_ side: Double) -> (x: Double, y: Double) {
        (globe.x + globeSide * cos(axis + side * globeTurn), globe.y + globeSide * sin(axis + side * globeTurn))
    }
    let first = neckCentre(-1), second = neckCentre(1)
    arc(globe.x, globe.y, globe.radius, axis + globeTurn, axis - globeTurn + 2 * .pi, clockwise: false)
    arc(first.x, first.y, neck, axis - globeTurn + .pi, axis + bulgeTurn, clockwise: true)
    arc(bulge.x, bulge.y, bulge.radius, axis - .pi + bulgeTurn, axis + .pi - bulgeTurn, clockwise: false)
    arc(second.x, second.y, neck, axis - bulgeTurn, axis + globeTurn - .pi, clockwise: true)
    outline.closeSubpath()
    context.setFillColor(globe.color)
    context.addPath(outline)
    context.fillPath()
    fill(bulge, in: context)
}

// MARK: - Output

let designs: [String: (CGContext, Int) -> Void] = ["dots": drawDots, "slices": drawSlices, "bulge": drawBulge]

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(1)
}

func writePNG(of draw: (CGContext, Int) -> Void, pixels: Int, to file: URL) throws {
    guard let context = CGContext(
        data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { fail("cannot draw \(pixels) pixels") }
    let scale = Double(pixels) / canvas
    context.translateBy(x: 0, y: Double(pixels))
    context.scaleBy(x: scale, y: -scale)
    draw(context, pixels)
    let bitmap = NSBitmapImageRep(cgImage: context.makeImage()!)
    try bitmap.representation(using: .png, properties: [:])!.write(to: file)
}

func writeICNS(of draw: (CGContext, Int) -> Void, to file: URL) throws {
    let files = FileManager.default
    let folder = files.temporaryDirectory.appendingPathComponent("AppIcon-\(UUID().uuidString)")
    let iconset = folder.appendingPathComponent("AppIcon.iconset")
    try files.createDirectory(at: iconset, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: folder) }
    // Without the plain 16 and 32 pixel images: macOS 26 puts those, and only those, on a gray plate
    // whatever their shape. It scales the larger images down for them instead.
    for (name, pixels) in [
        ("16x16@2x", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256),
        ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024),
    ] {
        try writePNG(of: draw, pixels: pixels, to: iconset.appendingPathComponent("icon_\(name).png"))
    }
    let iconutil = Process()
    iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    iconutil.arguments = ["--convert", "icns", "--output", file.path, iconset.path]
    try iconutil.run()
    iconutil.waitUntilExit()
    guard iconutil.terminationStatus == 0 else { fail("iconutil failed") }
}

let usage = "usage: make_app_icon.swift [\(designs.keys.sorted().joined(separator: "|"))] [--png <pixels> <file>]"
var arguments = Array(CommandLine.arguments.dropFirst())
let name = arguments.first.map { $0.hasPrefix("--") } == false ? arguments.removeFirst() : "bulge"
guard let design = designs[name] else { fail(usage) }

if arguments.isEmpty {
    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let icon = repo.appendingPathComponent("Resources/AppIcon.icns")
    try writeICNS(of: design, to: icon)
    print("\(name): \(icon.path)")
} else if arguments.count == 3, arguments[0] == "--png", let pixels = Int(arguments[1]), pixels > 0 {
    try writePNG(of: design, pixels: pixels, to: URL(fileURLWithPath: arguments[2]))
} else {
    fail(usage)
}
