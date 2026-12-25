import CoreGraphics
import Foundation
import ImageIO

/// Land/sea lookup backed by an equirectangular image: bright pixels are land,
/// row 0 is 90°N and column 0 is 180°W. Any image size and pixel format works;
/// transparent pixels count as sea.
public struct LandMask {
    public enum DecodingError: Error {
        case unreadableImage
    }

    private let width: Int
    private let height: Int
    private let land: [Bool]

    public init(pngData: Data) throws {
        guard let source = CGImageSourceCreateWithData(pngData as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { throw DecodingError.unreadableImage }

        let width = image.width
        let height = image.height
        // Redraw as 8-bit gray so the source's own pixel format does not matter.
        var gray = [UInt8](repeating: 0, count: width * height)
        let drawn = gray.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { throw DecodingError.unreadableImage }

        self.width = width
        self.height = height
        land = gray.map { $0 >= 128 }
    }

    /// Degrees, north and east positive. Longitude wraps, latitude is clamped
    /// to the poles; non-finite input is sea.
    public func isLand(latitude: Float, longitude: Float) -> Bool {
        guard latitude.isFinite, longitude.isFinite else { return false }
        let turns = (longitude + 180) / 360
        let column = Int((turns - turns.rounded(.down)) * Float(width))
        let row = Int((90 - min(90, max(-90, latitude))) / 180 * Float(height))
        return land[min(row, height - 1) * width + min(column, width - 1)]
    }
}
