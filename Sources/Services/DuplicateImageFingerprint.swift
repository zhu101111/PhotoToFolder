import CryptoKit
import ImageIO
import Photos

struct DuplicateResourceDigest {
    let type: PHAssetResourceType
    let byteCount: Int64
    let hash: String

    static func signature(_ parts: [Self], currentImage: String?, isVideo: Bool, isLive: Bool,
                          width: Int, height: Int) -> String? {
        guard !parts.isEmpty, parts.allSatisfy({ $0.byteCount > 0 && !$0.hash.isEmpty }) else { return nil }
        let types = Set(parts.map(\.type))
        if isVideo {
            guard !isLive, types.contains(.video) || types.contains(.fullSizeVideo) else { return nil }
        } else {
            guard currentImage?.isEmpty == false, types.contains(.photo) || types.contains(.fullSizePhoto),
                  isLive == (types.contains(.pairedVideo) || types.contains(.fullSizePairedVideo)) else { return nil }
        }
        // PhotoKit does not promise an order. Keep the type and multiplicity of every resource.
        let manifest = parts.map { "\($0.type.rawValue):\($0.byteCount):\($0.hash)" }.sorted().joined(separator: "\n")
        let key = "\(width)x\(height)|\(isVideo)|\(isLive)|\(currentImage ?? "")\n\(manifest)"
        return DuplicateImageFingerprint.digest(Data(key.utf8))
    }
}

enum DuplicateImageFingerprint {
    static func digest(_ data: Data) -> String {
        Data(SHA256.hash(data: data)).base64EncodedString()
    }

    static func previewKeys(_ data: Data) -> [UInt32]? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 96
              ] as CFDictionary) else { return nil }
        return previewKeys(image)
    }

    // Three independent bands tolerate thumbnail rendering differences. These keys
    // are only used for shortlisting peers, never for grouping or selecting items.
    static func previewKeys(_ image: CGImage) -> [UInt32]? {
        guard let context = CGContext(data: nil, width: 9, height: 9, bitsPerComponent: 8, bytesPerRow: 9,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let data = context.data else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: 9, height: 9))
        let values = data.assumingMemoryBound(to: UInt8.self)
        var keys: [UInt32] = [1, 2, 3]
        for y in 0..<9 {
            for x in 0..<8 {
                let i = y * 9 + x
                let bit: UInt32 = Int(values[i]) > Int(values[i + 1]) + 3 ? 1 : 0
                keys[y / 3] = (keys[y / 3] << 1) | bit
            }
        }
        return keys
    }

    // Only compare single, ordinary SDR frames. Keep the original raster dimensions,
    // color space, alpha and display orientation. Never substitute a reduced image.
    static func pixels(_ data: Data, orientation: CGImagePropertyOrientation) -> String? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              let type = CGImageSourceGetType(source) as String?,
              ["public.jpeg", "public.png", "public.heic", "public.heif"].contains(type),
              CGImageSourceGetCount(source) == 1,
              CGImageSourceGetStatus(source) == .statusComplete,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 25_000_000 / height,
              (props[kCGImagePropertyDepth] as? Int ?? 8) <= 8 else { return nil }
        for kind in [kCGImageAuxiliaryDataTypeDepth, kCGImageAuxiliaryDataTypeDisparity,
                     kCGImageAuxiliaryDataTypePortraitEffectsMatte, kCGImageAuxiliaryDataTypeHDRGainMap] {
            if CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kind) != nil { return nil }
        }
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, options),
              image.width == width, image.height == height, image.bitsPerComponent == 8,
              let space = image.colorSpace, space.model == .rgb, let name = space.name as String?,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue),
              let bytes = context.data else { return nil }
        context.setBlendMode(.copy)
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { return nil }
        return withExtendedLifetime(context) {
            let raster = Data(bytesNoCopy: bytes, count: width * height * 4, deallocator: .none)
            return "\(width)x\(height)|\(orientation.rawValue)|\(name)|\(digest(raster))"
        }
    }
}
