import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Swift adaptation of Jakub Červený's gilbert2d (BSD-2-Clause).
/// https://github.com/jakubcerveny/gilbert/tree/9b080a74c5e3b6fe189785c52742f83ac85ba181
/// The full notice ships in Resources/Gilbert-LICENSE.txt.
enum GilbertPixels {
    enum Direction: Sendable { case scramble, unscramble }
    static let maxSide = 4_000
    static let maxPixels = 8_000_000

    /// The browser walks a rectangle along two signed axes. Store only linear
    /// indices (4 bytes per pixel) and swap the strides when turning a corner.
    static func order(width: Int, height: Int) throws -> [Int32] {
        guard (1...maxSide).contains(width), (1...maxSide).contains(height),
              width * height <= maxPixels else { throw GilbertImage.Failure.size }
        try Task.checkCancellation()
        var path: [Int32] = []
        path.reserveCapacity(width * height)
        var checkpoint = 65_536

        func walk(_ start: Int, _ a: Int, _ b: Int, _ u: Int, _ v: Int) throws {
            let w = abs(a), h = abs(b)
            if h == 1 || w == 1 {
                let delta = h == 1 ? u * a.signum() : v * b.signum()
                for i in 0..<max(w, h) { path.append(Int32(start + i * delta)) }
                if path.count >= checkpoint {
                    try Task.checkCancellation()
                    checkpoint += 65_536
                }
                return
            }
            // Arithmetic shift matches Math.floor on negative odd axes.
            var halfA = a >> 1
            var halfB = b >> 1
            if 2 * w > 3 * h {
                if abs(halfA) % 2 == 1 && w > 2 { halfA += a.signum() }
                try walk(start, halfA, b, u, v)
                try walk(start + halfA * u, a - halfA, b, u, v)
            } else {
                if abs(halfB) % 2 == 1 && h > 2 { halfB += b.signum() }
                try walk(start, halfB, halfA, v, u)
                try walk(start + halfB * v, a, b - halfB, u, v)
                let corner = start + (a - a.signum()) * u + (halfB - b.signum()) * v
                try walk(corner, -halfB, halfA - a, v, u)
            }
        }

        if width >= height { try walk(0, width, height, 1, width) }
        else { try walk(0, height, width, width, 1) }
        guard path.count == width * height else { throw GilbertImage.Failure.size }
        return path
    }

    static func apply(_ input: [UInt32], width: Int, height: Int, direction: Direction) throws -> [UInt32] {
        let path = try order(width: width, height: height)
        let n = path.count
        guard input.count == n else { throw GilbertImage.Failure.size }
        let shift = Int(((sqrt(5.0) - 1) / 2 * Double(n)).rounded())
        var j = (direction == .scramble ? shift : n - shift) % n
        var output = [UInt32](repeating: 0, count: n)
        for i in 0..<n {
            if i & 0xffff == 0 { try Task.checkCancellation() }
            output[Int(path[j])] = input[Int(path[i])]
            j += 1
            if j == n { j = 0 }
        }
        return output
    }
}

/// Static, orientation-corrected, 8-bit sRGB pixels. Keep all four channels
/// together and avoid a lossy image encode between consecutive operations.
struct GilbertImage: Sendable {
    enum Failure: LocalizedError {
        case read, size, write
        var errorDescription: String? {
            switch self {
            case .read: return "读不到这张图片，请选择可用的 PNG、JPEG 或 HEIC 文件。"
            case .size: return "图片尺寸异常，无法处理。"
            case .write: return "无法生成 PNG，请检查设备可用空间后重试。"
            }
        }
    }

    let width: Int
    let height: Int
    let pixels: [UInt32]
    let resized: Bool
    let firstFrameOnly: Bool
    private static let info = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue

    static func dimensions(_ width: Int, _ height: Int) throws -> (width: Int, height: Int) {
        guard width > 0, height > 0 else { throw Failure.size }
        let w = Double(width), h = Double(height)
        let scale = min(1, sqrt(Double(GilbertPixels.maxPixels) / (w * h)),
                        Double(GilbertPixels.maxSide) / max(w, h))
        var x = max(1, Int((w * scale).rounded()))
        var y = max(1, Int((h * scale).rounded()))
        // Rounding both dimensions upwards can exceed the page's 8 MP guard.
        if x * y > GilbertPixels.maxPixels {
            if x >= y { x = GilbertPixels.maxPixels / y }
            else { y = GilbertPixels.maxPixels / x }
        }
        return (x, y)
    }

    static func read(file: URL) throws -> Self {
        let access = file.startAccessingSecurityScopedResource()
        defer { if access { file.stopAccessingSecurityScopedResource() } }
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { throw Failure.read }
        return try decode(source)
    }

    static func read(data: Data) throws -> Self {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw Failure.read }
        return try decode(source)
    }

    private static func decode(_ source: CGImageSource) throws -> Self {
        try Task.checkCancellation()
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let rawWidth = properties[kCGImagePropertyPixelWidth] as? Int,
              let rawHeight = properties[kCGImagePropertyPixelHeight] as? Int else { throw Failure.read }
        let rotated = (5...8).contains(properties[kCGImagePropertyOrientation] as? Int ?? 1)
        let w = rotated ? rawHeight : rawWidth
        let h = rotated ? rawWidth : rawHeight
        let size = try dimensions(w, h)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(size.width, size.height),
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let color = CGColorSpace(name: CGColorSpace.sRGB) else { throw Failure.read }
        var pixels = [UInt32](repeating: 0, count: size.width * size.height)
        try pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: size.width, height: size.height,
                bitsPerComponent: 8, bytesPerRow: size.width * 4, space: color, bitmapInfo: info) else {
                throw Failure.read
            }
            context.interpolationQuality = .high
            context.setBlendMode(.copy)
            context.draw(image, in: CGRect(x: 0, y: 0, width: size.width, height: size.height))
        }
        return Self(width: size.width, height: size.height, pixels: pixels,
                    resized: size.width != w || size.height != h, firstFrameOnly: CGImageSourceGetCount(source) > 1)
    }

    func applying(_ direction: GilbertPixels.Direction) throws -> Self {
        let output = try GilbertPixels.apply(pixels, width: width, height: height, direction: direction)
        return Self(width: width, height: height, pixels: output, resized: resized, firstFrameOnly: firstFrameOnly)
    }

    func cgImage() throws -> CGImage {
        let data = pixels.withUnsafeBytes { Data($0) }
        guard let provider = CGDataProvider(data: data as CFData),
              let color = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                  bytesPerRow: width * 4, space: color, bitmapInfo: CGBitmapInfo(rawValue: Self.info),
                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
            throw Failure.write
        }
        return image
    }

    func png() throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { throw Failure.write }
        CGImageDestinationAddImage(destination, try cgImage(), nil)
        guard CGImageDestinationFinalize(destination) else { throw Failure.write }
        return data as Data
    }
}
