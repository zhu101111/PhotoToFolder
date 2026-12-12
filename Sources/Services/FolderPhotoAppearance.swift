import Accelerate
import CoreGraphics
import Foundation
import ImageIO

struct FolderPhotoAppearance: Equatable {
    struct PatchSignature: Equatable {
        let rgbStd: Float
        let meanRGB: [Float]
        let rgbUnit: [Float]
        let gradUnit: [Float]

        func matches(_ other: Self, minRGBCorrelation: Float, minGradCorrelation: Float) -> Bool {
            if rgbStd < 2.5 && other.rgbStd < 2.5 {
                return zip(meanRGB, other.meanRGB).allSatisfy { abs($0 - $1) <= 12.0 }
            }
            guard rgbStd >= 2.5 && other.rgbStd >= 2.5 else { return false }
            let rgbCorrelation = Self.dot(rgbUnit, other.rgbUnit)
            guard rgbCorrelation >= minRGBCorrelation else { return false }
            let gradCorrelation = Self.dot(gradUnit, other.gradUnit)
            return gradCorrelation >= minGradCorrelation
        }

        static func make(from image: CGImage, side: Int) -> Self? {
            guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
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
            context.draw(image, in: bounds)

            let pixelCount = side * side
            let channelCount = pixelCount * 3
            let rgba = data.assumingMemoryBound(to: UInt8.self)
            var rgb = [Float](repeating: 0, count: channelCount)
            var sumR: Float = 0
            var sumG: Float = 0
            var sumB: Float = 0
            for pixel in 0..<pixelCount {
                let src = pixel * 4
                let dst = pixel * 3
                let r = Float(rgba[src])
                let g = Float(rgba[src + 1])
                let b = Float(rgba[src + 2])
                rgb[dst] = r
                rgb[dst + 1] = g
                rgb[dst + 2] = b
                sumR += r
                sumG += g
                sumB += b
            }

            let countFloat = Float(pixelCount)
            let meanR = sumR / countFloat
            let meanG = sumG / countFloat
            let meanB = sumB / countFloat

            var centered = [Float](repeating: 0, count: channelCount)
            var sumSq: Float = 0
            for pixel in 0..<pixelCount {
                let idx = pixel * 3
                let dr = rgb[idx] - meanR
                let dg = rgb[idx + 1] - meanG
                let db = rgb[idx + 2] - meanB
                centered[idx] = dr
                centered[idx + 1] = dg
                centered[idx + 2] = db
                sumSq += dr * dr + dg * dg + db * db
            }

            let rgbStd = sqrt(sumSq / Float(channelCount))
            let rgbNorm = sqrt(sumSq)
            var rgbUnit = [Float](repeating: 0, count: channelCount)
            if rgbNorm > 1e-3 {
                let inv = 1.0 / rgbNorm
                for i in 0..<channelCount {
                    rgbUnit[i] = centered[i] * inv
                }
            }

            let gradCount = ((side - 1) * side + side * (side - 1)) * 3
            var grad = [Float]()
            grad.reserveCapacity(gradCount)
            var gradSumSq: Float = 0

            for y in 0..<side {
                for x in 0..<(side - 1) {
                    let a = (y * side + x) * 3
                    let b = a + 3
                    for c in 0..<3 {
                        let d = rgb[b + c] - rgb[a + c]
                        grad.append(d)
                        gradSumSq += d * d
                    }
                }
            }
            for y in 0..<(side - 1) {
                for x in 0..<side {
                    let a = (y * side + x) * 3
                    let b = ((y + 1) * side + x) * 3
                    for c in 0..<3 {
                        let d = rgb[b + c] - rgb[a + c]
                        grad.append(d)
                        gradSumSq += d * d
                    }
                }
            }

            let gradNorm = sqrt(gradSumSq)
            var gradUnit = [Float](repeating: 0, count: grad.count)
            if gradNorm > 1e-3 {
                let inv = 1.0 / gradNorm
                for i in 0..<grad.count {
                    gradUnit[i] = grad[i] * inv
                }
            }

            return PatchSignature(
                rgbStd: rgbStd,
                meanRGB: [meanR, meanG, meanB],
                rgbUnit: rgbUnit,
                gradUnit: gradUnit
            )
        }

        private static func dot(_ a: [Float], _ b: [Float]) -> Float {
            guard a.count == b.count, !a.isEmpty else { return 0 }
            var result: Float = 0
            vDSP_dotpr(a, 1, b, 1, &result, vDSP_Length(a.count))
            return result
        }
    }

    let width: Int
    let height: Int
    let full: PatchSignature
    let centerSquare: PatchSignature?

    private static let side = 16
    private var aspect: Double { Double(width) / Double(height) }

    var area: Double { Double(width) * Double(height) }
    var resolution: String { "\(width) × \(height)" }
    var aspectBand: Int { Int((log(aspect) / log(1.06)).rounded(.down)) }
    var isNearSquare: Bool { abs(log(aspect)) <= log(1.08) }

    func matchesFrame(_ frame: Self) -> Bool {
        guard full.rgbStd >= 3, frame.full.rgbStd >= 3 else { return false }
        if abs(log(aspect / frame.aspect)) <= log(1.12),
           full.matches(frame.full, minRGBCorrelation: 0.88, minGradCorrelation: 0.72) {
            return true
        }
        guard isNearSquare, let crop = frame.centerSquare else { return false }
        return full.matches(crop, minRGBCorrelation: 0.90, minGradCorrelation: 0.78)
    }

    func matchesResizedVersion(of other: Self) -> Bool {
        guard width != other.width || height != other.height else { return false }

        if abs(log(aspect / other.aspect)) <= log(1.13),
           full.matches(other.full, minRGBCorrelation: 0.84, minGradCorrelation: 0.68) {
            return true
        }

        if isNearSquare,
           let otherSquare = other.centerSquare,
           full.matches(otherSquare, minRGBCorrelation: 0.90, minGradCorrelation: 0.78) {
            return true
        }

        if other.isNearSquare,
           let selfSquare = centerSquare,
           other.full.matches(selfSquare, minRGBCorrelation: 0.90, minGradCorrelation: 0.78) {
            return true
        }

        return false
    }

    static func read(at url: URL) -> Self? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) >= 1 else {
            return nil
        }

        let metadata = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 192
        ] as CFDictionary)
            ?? CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 192
            ] as CFDictionary)


        guard let thumbnail else { return nil }

        let metaWidth = (metadata?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue
        let metaHeight = (metadata?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
        let rawWidth: Int
        let rawHeight: Int
        if let metaWidth, let metaHeight, metaWidth > 0, metaHeight > 0 {
            rawWidth = metaWidth
            rawHeight = metaHeight
        } else {
            rawWidth = thumbnail.width
            rawHeight = thumbnail.height
        }

        let orientation = (metadata?[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let orientationSwaps = (5...8).contains(orientation)
        let thumbSwapped = (rawWidth > rawHeight && thumbnail.height > thumbnail.width)
            || (rawHeight > rawWidth && thumbnail.width > thumbnail.height)
        let swapDimensions = orientationSwaps || thumbSwapped
        let width = swapDimensions ? rawHeight : rawWidth
        let height = swapDimensions ? rawWidth : rawHeight
        return make(thumbnail, width: width, height: height)
    }

    static func make(_ thumbnail: CGImage, width: Int, height: Int) -> Self? {
        guard min(width, height) >= side else { return nil }

        guard let full = PatchSignature.make(from: thumbnail, side: side) else { return nil }

        var centerSquare: PatchSignature?
        if Double(max(width, height)) > Double(min(width, height)) * 1.06 {
            let cropSide = min(thumbnail.width, thumbnail.height)
            if cropSide >= side {
                let cropRect = CGRect(
                    x: (thumbnail.width - cropSide) / 2,
                    y: (thumbnail.height - cropSide) / 2,
                    width: cropSide,
                    height: cropSide
                )
                if let cropped = thumbnail.cropping(to: cropRect) {
                    centerSquare = PatchSignature.make(from: cropped, side: side)
                }
            }
        }

        return Self(width: width, height: height, full: full, centerSquare: centerSquare)
    }
}
