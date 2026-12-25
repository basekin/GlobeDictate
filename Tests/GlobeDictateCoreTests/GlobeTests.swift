import CoreGraphics
import Foundation
import ImageIO
import simd
import Testing
@testable import GlobeDictateCore

private func fixture(_ name: String) throws -> Data {
    let root = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return try Data(contentsOf: root.appending(path: "Resources/\(name)"))
}

private func worldMask() throws -> LandMask {
    try LandMask(pngData: fixture("land_mask.png"))
}

/// Encodes an RGBA PNG; `pixels` is row-major from the top, premultiplied.
private func rgbaPNG(width: Int, height: Int, pixels: [SIMD4<UInt8>]) throws -> Data {
    let bytes = Data(pixels.flatMap { [$0.x, $0.y, $0.z, $0.w] })
    let provider = try #require(CGDataProvider(data: bytes as CFData))
    let image = try #require(CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
    ))
    let data = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    try #require(CGImageDestinationFinalize(destination))
    return data as Data
}

private let white = SIMD4<UInt8>(255, 255, 255, 255)
private let black = SIMD4<UInt8>(0, 0, 0, 255)
private let clear = SIMD4<UInt8>(0, 0, 0, 0)

private func isClose(_ a: SIMD3<Float>, _ b: SIMD3<Float>, within tolerance: Float = 1e-5) -> Bool {
    simd_distance(a, b) <= tolerance
}

// MARK: - Land mask

@Test func maskKnowsContinents() throws {
    let m = try worldMask()
    #expect(m.isLand(latitude: 39, longitude: 35)) // Türkiye
    #expect(m.isLand(latitude: 40, longitude: -100)) // USA
    #expect(m.isLand(latitude: -10, longitude: -55)) // Brazil
    #expect(m.isLand(latitude: -25, longitude: 135)) // Australia
    #expect(m.isLand(latitude: -85, longitude: 0)) // Antarctica
    #expect(!m.isLand(latitude: 30, longitude: -40)) // Atlantic
    #expect(!m.isLand(latitude: 42, longitude: 51)) // Caspian Sea, a hole in the source polygon
    #expect(!m.isLand(latitude: 89, longitude: 0)) // Arctic Ocean
}

@Test func maskWrapsLongitudeAndClampsLatitude() throws {
    let m = try worldMask()
    for turns in [-720, -360, 360, 720] as [Float] {
        #expect(m.isLand(latitude: 39, longitude: 35 + turns))
        #expect(!m.isLand(latitude: 30, longitude: -40 + turns))
    }
    #expect(m.isLand(latitude: 68, longitude: 180) == m.isLand(latitude: 68, longitude: -180))
    #expect(m.isLand(latitude: -90, longitude: 0))
    #expect(m.isLand(latitude: -500, longitude: 0))
    #expect(!m.isLand(latitude: 500, longitude: 0))
    #expect(!m.isLand(latitude: .nan, longitude: 0))
    #expect(!m.isLand(latitude: 0, longitude: .infinity))
}

@Test func maskReadsAnySizeAndPixelFormat() throws {
    // 4x2 RGBA: only the north-west pixel and the south-east pixel are land.
    let png = try rgbaPNG(width: 4, height: 2, pixels: [white, black, clear, black, black, clear, black, white])
    let m = try LandMask(pngData: png)
    #expect(m.isLand(latitude: 45, longitude: -135))
    #expect(m.isLand(latitude: -45, longitude: 135))
    #expect(!m.isLand(latitude: -45, longitude: -135))
    #expect(!m.isLand(latitude: 45, longitude: 135))
    #expect(!m.isLand(latitude: 45, longitude: 45)) // transparent counts as sea
}

@Test func maskRejectsGarbage() {
    #expect(throws: LandMask.DecodingError.self) { try LandMask(pngData: Data("not a png".utf8)) }
    #expect(throws: LandMask.DecodingError.self) { try LandMask(pngData: Data()) }
}

// MARK: - Coordinates

@Test func coordinateConvention() {
    #expect(isClose(GlobeCoordinates.position(latitude: 0, longitude: 0), [0, 0, 1]))
    #expect(isClose(GlobeCoordinates.position(latitude: 0, longitude: 90), [1, 0, 0]))
    #expect(isClose(GlobeCoordinates.position(latitude: 0, longitude: -90), [-1, 0, 0]))
    #expect(isClose(GlobeCoordinates.position(latitude: 90, longitude: 0), [0, 1, 0]))
    #expect(isClose(GlobeCoordinates.position(latitude: -90, longitude: 77), [0, -1, 0]))
}

// MARK: - Points

@Test func pointsAreOnUnitSphereAndDeterministic() throws {
    let mask = try worldMask()
    let points = GlobePoints.generate(count: 2000, mask: mask, seed: 42)
    #expect(points.count == 2000)
    #expect(points.allSatisfy { abs(simd_length($0.position) - 1) <= 1e-4 })
    #expect(points == GlobePoints.generate(count: 2000, mask: mask, seed: 42))
    #expect(points != GlobePoints.generate(count: 2000, mask: mask, seed: 43))
    let land = points.count { $0.isLand }
    #expect(Float(land) / 2000 > 0.85)
    #expect(land == 1840) // exactly 1 - oceanFraction
}

@Test func pointLandFlagMatchesMask() throws {
    let mask = try worldMask()
    let points = GlobePoints.generate(count: 2000, mask: mask, seed: 1)
    // Points on a pixel border can flip in the round trip, so allow a handful.
    let mismatches = points.count { point in
        let p = point.position
        let latitude = asin(p.y) * 180 / .pi
        let longitude = atan2(p.x, p.z) * 180 / .pi
        return mask.isLand(latitude: latitude, longitude: longitude) != point.isLand
    }
    #expect(mismatches <= 4)
}

@Test func landPointsAreEvenlySpread() throws {
    let points = GlobePoints.generate(count: 10_000, mask: try worldMask(), oceanFraction: 0, seed: 5)
    // Points per steradian in boxes that are entirely land.
    func density(_ latitudes: ClosedRange<Float>, _ longitudes: ClosedRange<Float>) -> Float {
        let inside = points.count {
            latitudes.contains(asin($0.position.y) * 180 / .pi)
                && longitudes.contains(atan2($0.position.x, $0.position.z) * 180 / .pi)
        }
        let radians = Float.pi / 180
        let area = (sin(latitudes.upperBound * radians) - sin(latitudes.lowerBound * radians))
            * (longitudes.upperBound - longitudes.lowerBound) * radians
        return Float(inside) / area
    }
    let sahara = density(15...30, 0...30)
    #expect(abs(density(52...66, 65...130) / sahara - 1) < 0.12) // Siberia
    #expect(abs(density(35...48, -115 ... -85) / sahara - 1) < 0.12) // USA
    #expect(abs(density(-88 ... -80, 0...170) / sahara - 1) < 0.12) // Antarctica
}

@Test func pointOrderIsUnrelatedToGeography() throws {
    // Halves by index parity become the two startup spheres, so each must cover the whole globe.
    let points = GlobePoints.generate(count: 4000, mask: try worldMask(), seed: 9)
    for parity in 0...1 {
        let half = points.indices.filter { $0 % 2 == parity }
        let north = half.count { points[$0].position.y > 0 }
        let allNorth = points.count { $0.position.y > 0 }
        #expect(abs(north - allNorth / 2) < 100)
    }
}

@Test func pointCountIsExactForExtremeInputs() throws {
    let world = try worldMask()
    let allLand = try LandMask(pngData: rgbaPNG(width: 1, height: 1, pixels: [white]))
    let allSea = try LandMask(pngData: rgbaPNG(width: 1, height: 1, pixels: [black]))
    for count in [1, 2, 7, 1200] {
        for mask in [world, allLand, allSea] {
            #expect(GlobePoints.generate(count: count, mask: mask, seed: 3).count == count)
        }
    }
    #expect(GlobePoints.generate(count: 0, mask: world, seed: 3).isEmpty)
    #expect(GlobePoints.generate(count: -5, mask: world, seed: 3).isEmpty)
    #expect(GlobePoints.generate(count: 100, mask: world, oceanFraction: 0, seed: 3).allSatisfy { $0.isLand })
    #expect(GlobePoints.generate(count: 100, mask: world, oceanFraction: 9, seed: 3).allSatisfy { !$0.isLand })
    #expect(GlobePoints.generate(count: 100, mask: world, oceanFraction: .nan, seed: 3).allSatisfy { $0.isLand })
}

// MARK: - Projection

@Test func projectionFrontAndBack() {
    #expect(GlobeProjection.project([0, 0, 1], rotationY: 0, tilt: 0).depth > 0.99)
    #expect(GlobeProjection.project([0, 0, -1], rotationY: 0, tilt: 0).depth < -0.99)
}

@Test func projectionIsNotMirrored() {
    let east = GlobeProjection.project(GlobeCoordinates.position(latitude: 0, longitude: 40), rotationY: 0)
    let west = GlobeProjection.project(GlobeCoordinates.position(latitude: 0, longitude: -40), rotationY: 0)
    let north = GlobeProjection.project(GlobeCoordinates.position(latitude: 40, longitude: 0), rotationY: 0)
    let south = GlobeProjection.project(GlobeCoordinates.position(latitude: -40, longitude: 0), rotationY: 0)
    #expect(east.x > 0.5 && west.x < -0.5)
    #expect(north.y > south.y)
    #expect(east.depth > 0 && west.depth > 0)
}

@Test func projectionRotatesEastwardAndTiltsNorthTowardViewer() {
    // Rotating by -longitude brings that meridian to the front.
    let p = GlobeProjection.project(
        GlobeCoordinates.position(latitude: 0, longitude: -100), rotationY: 100 * .pi / 180, tilt: 0)
    #expect(abs(p.x) < 1e-5 && p.depth > 0.99)
    #expect(GlobeProjection.project([0, 0, 1], rotationY: 0.5, tilt: 0).x > 0)
    #expect(GlobeProjection.project([0, 1, 0], rotationY: 0).depth > 0.3)
}

@Test func precomputedRotationMatchesDirectProjection() {
    let p = GlobeCoordinates.position(latitude: 33, longitude: 71)
    let matrix = GlobeProjection.rotation(rotationY: 1.2, tilt: 0.35)
    #expect(GlobeProjection.project(p, rotation: matrix) == GlobeProjection.project(p, rotationY: 1.2))
    #expect(abs(simd_length(matrix * p) - 1) < 1e-5)
}

// MARK: - Voice visuals

@Test func voiceVisualsMapping() {
    #expect(VoiceVisuals.from(AudioFeatures()) == .init(strengths: .zero, spinSpeed: 0.15))
    let features = AudioFeatures(bands: [0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0], rate: 1)
    #expect(VoiceVisuals.from(features) == .init(strengths: features.bands, spinSpeed: 0.75))
}

@Test func voiceVisualsClampOutOfRangeFeatures() {
    let visuals = VoiceVisuals.from(.init(bands: [5, -1, .nan, .infinity, 1, 0, 0.5, 9], rate: .nan))
    #expect(visuals == .init(strengths: [1, 0, 0, 1, 1, 0, 0.5, 0], spinSpeed: 0.15))
}

@Test func voiceRegionsRiseFromLowToHighAndFaceTheViewer() {
    let regions = VoiceRegions.directions
    #expect(regions.count == VoiceBands.count)
    #expect(regions.allSatisfy { abs(simd_length($0) - 1) < 1e-5 && $0.z > 0.5 })
    #expect(zip(regions, regions.dropFirst()).allSatisfy { $0.y < $1.y && abs($0.x - $1.x) > 0.25 })
}

@Test func voiceRegionsReactOnTheirOwn() {
    for band in 0..<VoiceBands.count {
        var strengths = VoiceBands.Values.zero
        strengths[band] = 0.6
        let reactions = VoiceRegions.directions.map { VoiceRegions.reaction(at: $0, to: strengths) }
        #expect(abs(reactions[band] - 0.6) < 1e-5)
        for other in 0..<VoiceBands.count where other != band { #expect(reactions[other] < 0.1) }
    }
    // Even with every band at full strength the reaction stays in range.
    for region in VoiceRegions.directions {
        #expect((0...1).contains(VoiceRegions.reaction(at: region, to: .one)))
        #expect(VoiceRegions.reaction(at: -region, to: .one) < 0.001)
        #expect(VoiceRegions.reaction(at: region, to: .zero) == 0)
    }
}
