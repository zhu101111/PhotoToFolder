import AVFoundation
import Foundation
import ImageIO
import UIKit

struct LocalMediaPreviewMeta {
    let thumbnail: UIImage?
    let duration: TimeInterval?
}

final class LocalMediaThumbnailService: @unchecked Sendable {
    static let shared = LocalMediaThumbnailService()

    private let imageCache = NSCache<NSString, UIImage>()
    private let durationCache = NSCache<NSString, NSNumber>()

    init() {
        imageCache.countLimit = 400
        imageCache.totalCostLimit = 80 * 1024 * 1024
        durationCache.countLimit = 1000
    }

    func loadThumbnail(
        for file: ScannedMediaFile,
        rootFolderURL: URL,
        maxPixelSize: CGFloat = 280
    ) async -> LocalMediaPreviewMeta {
        let cacheKey = "\(file.fileURL.path)#\(Int(maxPixelSize))" as NSString
        if let cachedImage = imageCache.object(forKey: cacheKey) {
            let cachedDuration = durationCache.object(forKey: file.fileURL.path as NSString)?.doubleValue
            return LocalMediaPreviewMeta(thumbnail: cachedImage, duration: cachedDuration)
        }

        return await Task.detached(priority: .userInitiated) { [weak self] in
            let didAccess = rootFolderURL.startAccessingSecurityScopedResource()
            defer {
                if didAccess {
                    rootFolderURL.stopAccessingSecurityScopedResource()
                }
            }

            if file.isOtherFile {
                return LocalMediaPreviewMeta(thumbnail: nil, duration: nil)
            } else if file.isVideo {
                return await self?.generateVideoThumbnail(
                    fileURL: file.fileURL,
                    cacheKey: cacheKey,
                    maxPixelSize: maxPixelSize
                ) ?? LocalMediaPreviewMeta(thumbnail: nil, duration: nil)
            } else {
                let image = self?.downsampleImage(at: file.fileURL, maxPixelSize: maxPixelSize)
                if let image {
                    let cost = Int(image.size.width * image.size.height * 4)
                    self?.imageCache.setObject(image, forKey: cacheKey, cost: cost)
                }
                return LocalMediaPreviewMeta(thumbnail: image, duration: nil)
            }
        }.value
    }

    func loadFullScreenImage(
        for fileURL: URL,
        rootFolderURL: URL,
        maxPixelSize: CGFloat = 2048
    ) async -> UIImage? {
        await Task.detached(priority: .userInitiated) { [weak self] in
            let didAccess = rootFolderURL.startAccessingSecurityScopedResource()
            defer {
                if didAccess {
                    rootFolderURL.stopAccessingSecurityScopedResource()
                }
            }
            return self?.downsampleImage(at: fileURL, maxPixelSize: maxPixelSize)
        }.value
    }

    private func downsampleImage(at url: URL, maxPixelSize: CGFloat) -> UIImage? {
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
            return nil
        }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) {
            return UIImage(cgImage: cgImage)
        }
        let fallbackOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, fallbackOptions as CFDictionary) {
            return UIImage(cgImage: cgImage)
        }
        guard let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }

    private func generateVideoThumbnail(
        fileURL: URL,
        cacheKey: NSString,
        maxPixelSize: CGFloat
    ) async -> LocalMediaPreviewMeta {
        var durationSeconds: TimeInterval?
        var uiImage: UIImage?

        if !MediaFileClassifier.isExtendedVideoExtension(fileURL) {
            let asset = AVURLAsset(url: fileURL)

            if let loadedDuration = try? await asset.load(.duration) {
                let seconds = CMTimeGetSeconds(loadedDuration)
                if seconds.isFinite && seconds >= 0 {
                    durationSeconds = seconds
                    durationCache.setObject(NSNumber(value: seconds), forKey: fileURL.path as NSString)
                }
            }

            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: maxPixelSize, height: maxPixelSize)

            let captureTime = CMTime(seconds: min(0.5, (durationSeconds ?? 0) * 0.1), preferredTimescale: 600)
            if let cgResult = try? await generator.image(at: captureTime) {
                uiImage = UIImage(cgImage: cgResult.image)
            } else if let fallbackResult = try? await generator.image(at: .zero) {
                uiImage = UIImage(cgImage: fallbackResult.image)
            }
        }

        // Fall back to built-in FFmpeg for non-Apple containers (MKV/WebM/AVI/FLV/WMV/TS/RMVB)
        // or MP4/MOV files with codecs AVFoundation cannot decode (e.g. VP9/AV1/10-bit H.264).
        if uiImage == nil {
            let ffResult = await VideoTranscoderService.generateThumbnailAndDuration(
                for: fileURL,
                maxPixelSize: maxPixelSize
            )
            uiImage = ffResult.image
            if durationSeconds == nil, let ffDuration = ffResult.duration, ffDuration.isFinite, ffDuration >= 0 {
                durationSeconds = ffDuration
                durationCache.setObject(NSNumber(value: ffDuration), forKey: fileURL.path as NSString)
            }
        }

        if let uiImage {
            let cost = Int(uiImage.size.width * uiImage.size.height * 4)
            imageCache.setObject(uiImage, forKey: cacheKey, cost: cost)
        }
        return LocalMediaPreviewMeta(thumbnail: uiImage, duration: durationSeconds)
    }
}
