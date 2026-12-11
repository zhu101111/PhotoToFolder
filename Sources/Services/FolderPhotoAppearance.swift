import CoreGraphics
import Foundation
import ImageIO

struct FolderPhotoAppearance: Equatable {
    let width: Int
    let height: Int
    let rgb: [UInt8]

    private static let side = 16
    private var aspect: Double { Double(width) / Double(height) }

    var area: Double { Double(width) * Double(height) }
    var resolution: String { "\(width) × \(height)" }
    var aspectBand: Int { Int((log(aspect) / log(1.03)).rounded(.down)) }
    var brightnessBand: Int { rgb.reduce(0) { $0 + Int($1) } / (rgb.count * 16) }

    func matchesResizedVersion(of other: Self) -> Bool {
        guard (width != other.width || height != other.height),
              abs(log(aspect / other.aspect)) <= log(1.03) else { return false }

        var totalDifference = 0
        var divergentPixels = 0
        for index in stride(from: 0, to: rgb.count, by: 3) {
            let difference = abs(Int(rgb[index]) - Int(other.rgb[index]))
                + abs(Int(rgb[index + 1]) - Int(other.rgb[index + 1]))
                + abs(Int(rgb[index + 2]) - Int(other.rgb[index + 2]))
            totalDifference += difference
            if difference > 105 { divergentPixels += 1 }
        }
        return totalDifference <= rgb.count * 10 && divergentPixels <= Self.side * Self.side / 12
    }

    static func read(at url: URL) -> Self? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) == 1,
              let metadata = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let rawWidth = metadata[kCGImagePropertyPixelWidth] as? Int,
              let rawHeight = metadata[kCGImagePropertyPixelHeight] as? Int,
              min(rawWidth, rawHeight) >= side,
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 192
              ] as CFDictionary),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil,
                  width: side,
                  height: side,
                  bitsPerComponent: 8,
                  bytesPerRow: side * 4,
                  space: colorSpace,
                  bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
              ),
              let data = context.data else { return nil }

        let bounds = CGRect(x: 0, y: 0, width: side, height: side)
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(bounds)
        context.interpolationQuality = .high
        context.draw(thumbnail, in: bounds)

        let rgba = data.assumingMemoryBound(to: UInt8.self)
        var rgb: [UInt8] = []
        rgb.reserveCapacity(side * side * 3)
        for pixel in 0..<(side * side) {
            let offset = pixel * 4
            rgb.append(rgba[offset])
            rgb.append(rgba[offset + 1])
            rgb.append(rgba[offset + 2])
        }

        let orientation = (metadata[kCGImagePropertyOrientation] as? Int) ?? 1
        let swapDimensions = (5...8).contains(orientation)
        return Self(width: swapDimensions ? rawHeight : rawWidth, height: swapDimensions ? rawWidth : rawHeight, rgb: rgb)
    }
}
