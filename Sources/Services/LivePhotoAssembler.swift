// Each reader output and writer input is confined to its own serial queue until the group finishes.
@preconcurrency import AVFoundation
import CoreMedia
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum LivePhotoAssemblyError: LocalizedError {
    case imageDecodeFailed
    case imageEncodeFailed
    case videoExportFailed(String)

    var errorDescription: String? {
        switch self {
        case .imageDecodeFailed:
            return "无法解码实况静态图片。"
        case .imageEncodeFailed:
            return "无法为实况静态图片写入配对标识。"
        case .videoExportFailed(let reason):
            return "实况短片元数据封装失败：\(reason)"
        }
    }
}

struct AssembledLivePhotoFiles {
    let imageURL: URL
    let videoURL: URL
    let assetIdentifier: String
}

enum LivePhotoAssembler {
    private static let appleMakerNoteAssetIdKey = "17"

    /// Converts formats like WebP that Apple Photos cannot ingest directly into high-quality JPEG.
    /// Returns nil if no conversion is needed.
    static func convertToPhotosCompatibleJPEGIfNeeded(
        sourceURL: URL,
        fallbackCreationDate: Date? = nil,
        fileManager: FileManager = .default
    ) throws -> URL? {
        let ext = sourceURL.pathExtension.lowercased()
        guard ext == "webp" || ext == "bmp" || ext == "avif" else {
            return nil
        }

        guard let source = CGImageSourceCreateWithURL(sourceURL as CFURL, nil) else {
            throw LivePhotoAssemblyError.imageDecodeFailed
        }

        // Preserve animated multi-frame WebP by transcoding to animated GIF instead of flattening to frame 0 JPEG.
        let frameCount = CGImageSourceGetCount(source)
        if ext == "webp" && frameCount > 1 {
            return try convertAnimatedImageToGIF(source: source, sourceURL: sourceURL, fileManager: fileManager)
        }

        guard let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw LivePhotoAssemblyError.imageDecodeFailed
        }

        let stagingDir = fileManager.temporaryDirectory
            .appendingPathComponent("PhotoToFolderConverted", isDirectory: true)
        try fileManager.createDirectory(at: stagingDir, withIntermediateDirectories: true)

        let stem = (sourceURL.lastPathComponent as NSString).deletingPathExtension
        let outURL = stagingDir.appendingPathComponent("\(UUID().uuidString)_\(stem).jpg")

        guard let destination = CGImageDestinationCreateWithURL(
            outURL as CFURL,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            throw LivePhotoAssemblyError.imageEncodeFailed
        }

        var props = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]) ?? [:]
        if let fallbackCreationDate {
            applyExifDateIfMissing(to: &props, date: fallbackCreationDate)
        }
        props[kCGImageDestinationLossyCompressionQuality as String] = 0.96
        CGImageDestinationAddImage(destination, cgImage, props as CFDictionary)

        guard CGImageDestinationFinalize(destination) else {
            try? fileManager.removeItem(at: outURL)
            throw LivePhotoAssemblyError.imageEncodeFailed
        }
        return outURL
    }

    private static func convertAnimatedImageToGIF(
        source: CGImageSource,
        sourceURL: URL,
        fileManager: FileManager
    ) throws -> URL {
        let count = CGImageSourceGetCount(source)
        let stagingDir = fileManager.temporaryDirectory
            .appendingPathComponent("PhotoToFolderConverted", isDirectory: true)
        try fileManager.createDirectory(at: stagingDir, withIntermediateDirectories: true)

        let stem = (sourceURL.lastPathComponent as NSString).deletingPathExtension
        let outURL = stagingDir.appendingPathComponent("\(UUID().uuidString)_\(stem).gif")

        guard let destination = CGImageDestinationCreateWithURL(
            outURL as CFURL,
            UTType.gif.identifier as CFString,
            count,
            nil
        ) else {
            throw LivePhotoAssemblyError.imageEncodeFailed
        }

        let gifFileProps: [String: Any] = [
            kCGImagePropertyGIFDictionary as String: [
                kCGImagePropertyGIFLoopCount as String: 0
            ]
        ]
        CGImageDestinationSetProperties(destination, gifFileProps as CFDictionary)

        for idx in 0..<count {
            guard let frame = CGImageSourceCreateImageAtIndex(source, idx, nil) else { continue }
            let rawProps = (CGImageSourceCopyPropertiesAtIndex(source, idx, nil) as? [String: Any]) ?? [:]
            let webpDict = rawProps[kCGImagePropertyWebPDictionary as String] as? [String: Any]
            let gifDict = rawProps[kCGImagePropertyGIFDictionary as String] as? [String: Any]
            let rawDelay = (webpDict?[kCGImagePropertyWebPUnclampedDelayTime as String] as? Double)
                ?? (webpDict?[kCGImagePropertyWebPDelayTime as String] as? Double)
                ?? (gifDict?[kCGImagePropertyGIFUnclampedDelayTime as String] as? Double)
                ?? (gifDict?[kCGImagePropertyGIFDelayTime as String] as? Double)
                ?? 0.08
            let safeDelay = max(0.02, rawDelay)
            let frameProps: [String: Any] = [
                kCGImagePropertyGIFDictionary as String: [
                    kCGImagePropertyGIFDelayTime as String: safeDelay
                ]
            ]
            CGImageDestinationAddImage(destination, frame, frameProps as CFDictionary)
        }

        guard CGImageDestinationFinalize(destination) else {
            try? fileManager.removeItem(at: outURL)
            throw LivePhotoAssemblyError.imageEncodeFailed
        }
        return outURL
    }

    /// Converts a non-Live-Photo static image (JPEG / WebP / HEIC / etc.) into lossless PNG while
    /// preserving image metadata and populating EXIF date if missing. Animated GIFs are kept untouched.
    /// Returns nil if the file is already PNG or an animated GIF.
    static func convertStillImageToPNGIfNeeded(
        sourceURL: URL,
        fallbackCreationDate: Date? = nil,
        fileManager: FileManager = .default
    ) throws -> URL? {
        let ext = sourceURL.pathExtension.lowercased()
        if ext == "gif" {
            return nil
        }

        guard let source = CGImageSourceCreateWithURL(sourceURL as CFURL, nil) else {
            throw LivePhotoAssemblyError.imageDecodeFailed
        }
        // Keep multi-frame animated images (e.g. animated GIF/WebP) untouched.
        if CGImageSourceGetCount(source) > 1 {
            return nil
        }
        if let sourceType = CGImageSourceGetType(source) as String?,
           sourceType == UTType.png.identifier,
           ext == "png" {
            return nil
        }

        guard let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw LivePhotoAssemblyError.imageDecodeFailed
        }

        let stagingDir = fileManager.temporaryDirectory
            .appendingPathComponent("PhotoToFolderConverted", isDirectory: true)
        try fileManager.createDirectory(at: stagingDir, withIntermediateDirectories: true)

        let stem = (sourceURL.lastPathComponent as NSString).deletingPathExtension
        let outURL = stagingDir.appendingPathComponent("\(UUID().uuidString)_\(stem).png")

        guard let destination = CGImageDestinationCreateWithURL(
            outURL as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw LivePhotoAssemblyError.imageEncodeFailed
        }

        var props = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]) ?? [:]
        if let fallbackCreationDate {
            applyExifDateIfMissing(to: &props, date: fallbackCreationDate)
        }
        CGImageDestinationAddImage(destination, cgImage, props as CFDictionary)

        guard CGImageDestinationFinalize(destination) else {
            try? fileManager.removeItem(at: outURL)
            throw LivePhotoAssemblyError.imageEncodeFailed
        }
        return outURL
    }

    /// Checks whether a local still image and video file already share an identical Apple Live Photo
    /// ContentIdentifier (e.g. a lossless HEIC + MOV pair originally exported from Apple Photos).
    static func hasMatchingLivePhotoIdentifiers(imageURL: URL, videoURL: URL) async -> Bool {
        guard let imageId = extractAppleMakerNoteAssetId(from: imageURL), !imageId.isEmpty else {
            return false
        }
        let asset = AVURLAsset(url: videoURL)
        guard let metadata = try? await asset.load(.metadata) else {
            return false
        }
        for item in metadata {
            guard item.keySpace == .quickTimeMetadata,
                  let keyStr = item.key as? String,
                  keyStr == "com.apple.quicktime.content.identifier",
                  let val = try? await item.load(.stringValue),
                  val == imageId else {
                continue
            }
            return true
        }
        return false
    }

    static func extractAppleMakerNoteAssetId(from imageURL: URL) -> String? {
        guard let source = CGImageSourceCreateWithURL(imageURL as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
              let makerApple = props[kCGImagePropertyMakerAppleDictionary as String] as? [String: Any],
              let raw = makerApple[appleMakerNoteAssetIdKey] as? String else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Reads an embedded shooting date from image EXIF/TIFF metadata if present and sane (>= year 2000).
    static func extractEmbeddedImageCreationDate(from imageURL: URL) -> Date? {
        guard let source = CGImageSourceCreateWithURL(imageURL as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] else {
            return nil
        }
        let exif = props[kCGImagePropertyExifDictionary as String] as? [String: Any]
        let tiff = props[kCGImagePropertyTIFFDictionary as String] as? [String: Any]

        let rawDateString = (exif?[kCGImagePropertyExifDateTimeOriginal as String] as? String)
            ?? (exif?[kCGImagePropertyExifDateTimeDigitized as String] as? String)
            ?? (tiff?[kCGImagePropertyTIFFDateTime as String] as? String)
        guard let rawDateString = rawDateString?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawDateString.isEmpty else {
            return nil
        }

        let offsetString = (exif?[kCGImagePropertyExifOffsetTimeOriginal as String] as? String)
            ?? (exif?[kCGImagePropertyExifOffsetTimeDigitized as String] as? String)
        return parseExifDateString(rawDateString, offsetString: offsetString)
    }

    /// Reads a valid embedded creation date from a video asset, ignoring bogus 1904/1970 epoch dates.
    static func extractEmbeddedVideoCreationDate(from videoURL: URL) async -> Date? {
        let asset = AVURLAsset(url: videoURL)
        guard let item = try? await asset.load(.creationDate),
              let date = try? await item.load(.dateValue),
              isSaneMediaDate(date) else {
            return nil
        }
        return date
    }

    /// Pairs a still image and a short video with a shared Apple ContentIdentifier UUID
    /// and preserves/writes creation date metadata so Apple Photos displays accurate timestamps.
    static func assemble(
        stillImageURL: URL,
        pairedVideoURL: URL,
        creationDate: Date? = nil,
        stillImageTimeSeconds: Double = 0.0,
        fileManager: FileManager = .default
    ) async throws -> AssembledLivePhotoFiles {
        let assetIdentifier = UUID().uuidString

        let stagingDir = fileManager.temporaryDirectory
            .appendingPathComponent("PhotoToFolderLivePhoto", isDirectory: true)
        try fileManager.createDirectory(at: stagingDir, withIntermediateDirectories: true)

        let outImageURL = stagingDir.appendingPathComponent("LP_\(assetIdentifier).jpg")
        let outVideoURL = stagingDir.appendingPathComponent("LP_\(assetIdentifier).mov")

        try writeTaggedJPEG(
            from: stillImageURL,
            to: outImageURL,
            assetIdentifier: assetIdentifier,
            creationDate: creationDate
        )

        do {
            try await writeTaggedMOV(
                from: pairedVideoURL,
                to: outVideoURL,
                assetIdentifier: assetIdentifier,
                creationDate: creationDate,
                stillImageTimeSeconds: stillImageTimeSeconds
            )
        } catch {
            try? fileManager.removeItem(at: outImageURL)
            try? fileManager.removeItem(at: outVideoURL)
            throw error
        }

        return AssembledLivePhotoFiles(
            imageURL: outImageURL,
            videoURL: outVideoURL,
            assetIdentifier: assetIdentifier
        )
    }

    static func writeTaggedJPEG(
        from sourceImageURL: URL,
        to destinationURL: URL,
        assetIdentifier: String,
        creationDate: Date? = nil
    ) throws {
        guard let source = CGImageSourceCreateWithURL(sourceImageURL as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw LivePhotoAssemblyError.imageDecodeFailed
        }

        var metadata = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]) ?? [:]
        let makerKey = kCGImagePropertyMakerAppleDictionary as String
        var makerApple = (metadata[makerKey] as? [String: Any]) ?? [:]
        makerApple[appleMakerNoteAssetIdKey] = assetIdentifier
        metadata[makerKey] = makerApple

        if let creationDate {
            applyExifDateIfMissing(to: &metadata, date: creationDate)
        }
        metadata[kCGImageDestinationLossyCompressionQuality as String] = 0.96

        guard let destination = CGImageDestinationCreateWithURL(
            destinationURL as CFURL,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            throw LivePhotoAssemblyError.imageEncodeFailed
        }

        CGImageDestinationAddImage(destination, cgImage, metadata as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw LivePhotoAssemblyError.imageEncodeFailed
        }
    }

    static func quickTimeCreationDateString(from date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ssZ"
        return formatter.string(from: date)
    }

    /// Checks whether a QuickTime movie contains Apple's required `com.apple.quicktime.still-image-time`
    /// timed metadata track for iOS 16+ Live Photo validation.
    static func hasStillImageTimeTrack(in videoURL: URL) async -> Bool {
        let asset = AVURLAsset(url: videoURL)
        guard let tracks = try? await asset.loadTracks(withMediaType: .metadata) else {
            return false
        }
        for track in tracks {
            guard let descriptions = try? await track.load(.formatDescriptions) else { continue }
            for desc in descriptions {
                if let ids = CMMetadataFormatDescriptionGetIdentifiers(desc) as? [String],
                   ids.contains(where: { $0.contains("still-image-time") }) {
                    return true
                }
            }
        }
        return false
    }

    static func writeTaggedMOV(
        from sourceVideoURL: URL,
        to destinationURL: URL,
        assetIdentifier: String,
        creationDate: Date?,
        stillImageTimeSeconds: Double = 0.0
    ) async throws {
        let asset = AVURLAsset(url: sourceVideoURL)
        let existingMetadata = (try? await asset.load(.metadata)) ?? []

        var mergedMetadata: [AVMetadataItem] = existingMetadata.filter { item in
            if item.keySpace == .quickTimeMetadata,
               let keyStr = item.key as? String,
               keyStr == "com.apple.quicktime.content.identifier"
                || (creationDate != nil && keyStr == AVMetadataKey.quickTimeMetadataKeyCreationDate.rawValue) {
                return false
            }
            if creationDate != nil && item.commonKey == .commonKeyCreationDate {
                return false
            }
            return true
        }

        let contentIdItem = AVMutableMetadataItem()
        contentIdItem.keySpace = .quickTimeMetadata
        contentIdItem.key = "com.apple.quicktime.content.identifier" as NSString
        contentIdItem.value = assetIdentifier as NSString
        contentIdItem.dataType = kCMMetadataBaseDataType_UTF8 as String
        mergedMetadata.append(contentIdItem)

        if let creationDate {
            let creationDateItem = AVMutableMetadataItem()
            creationDateItem.keySpace = .quickTimeMetadata
            creationDateItem.key = AVMetadataKey.quickTimeMetadataKeyCreationDate as NSString
            creationDateItem.value = quickTimeCreationDateString(from: creationDate) as NSString
            creationDateItem.dataType = kCMMetadataBaseDataType_UTF8 as String
            mergedMetadata.append(creationDateItem)
        }

        // Primary path: lossless AVAssetReader/AVAssetWriter remux injecting Apple's required
        // `mdta/com.apple.quicktime.still-image-time` timed metadata track (required by iOS 16+ Photos
        // for MP4 videos re-encoded by platforms like Douyin that strip original Live Photo tracks).
        do {
            try await remuxWithStillImageTime(
                sourceAsset: asset,
                to: destinationURL,
                topLevelMetadata: mergedMetadata,
                stillImageTimeSeconds: stillImageTimeSeconds
            )
            return
        } catch {
            // Secondary path: re-encode incompatible codec to Apple-compatible MOV first,
            // then inject the `still-image-time` metadata track.
            let transcodeTempURL = destinationURL.deletingLastPathComponent()
                .appendingPathComponent("transcode_\(UUID().uuidString).mov")
            defer {
                try? FileManager.default.removeItem(at: transcodeTempURL)
            }
            if let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality),
               exporter.supportedFileTypes.contains(.mov) {
                exporter.outputURL = transcodeTempURL
                exporter.outputFileType = .mov
                exporter.metadata = mergedMetadata
                exporter.shouldOptimizeForNetworkUse = false
                await exporter.export()
                if exporter.status == .completed {
                    let transcodedAsset = AVURLAsset(url: transcodeTempURL)
                    do {
                        try await remuxWithStillImageTime(
                            sourceAsset: transcodedAsset,
                            to: destinationURL,
                            topLevelMetadata: mergedMetadata,
                            stillImageTimeSeconds: stillImageTimeSeconds
                        )
                        return
                    } catch {
                        // Fall back to transcoded MOV directly if metadata remux still fails.
                        try? FileManager.default.removeItem(at: destinationURL)
                        try FileManager.default.moveItem(at: transcodeTempURL, to: destinationURL)
                        return
                    }
                }
            }
            throw LivePhotoAssemblyError.videoExportFailed(error.localizedDescription)
        }
    }

    private static func remuxWithStillImageTime(
        sourceAsset: AVURLAsset,
        to destinationURL: URL,
        topLevelMetadata: [AVMetadataItem],
        stillImageTimeSeconds: Double = 0.0
    ) async throws {
        try? FileManager.default.removeItem(at: destinationURL)

        let videoTracks = try await sourceAsset.loadTracks(withMediaType: .video)
        guard let videoTrack = videoTracks.first else {
            throw LivePhotoAssemblyError.videoExportFailed("视频中未找到有效画面轨道")
        }
        let audioTracks = (try? await sourceAsset.loadTracks(withMediaType: .audio)) ?? []
        let audioTrack = audioTracks.first

        let videoDescriptions = try await videoTrack.load(.formatDescriptions)
        let videoFormatHint = videoDescriptions.first
        let videoTransform = try await videoTrack.load(.preferredTransform)

        var audioFormatHint: CMFormatDescription?
        if let audioTrack {
            audioFormatHint = (try? await audioTrack.load(.formatDescriptions))?.first
        }

        let reader = try AVAssetReader(asset: sourceAsset)
        let writer = try AVAssetWriter(outputURL: destinationURL, fileType: .mov)
        writer.metadata = topLevelMetadata
        writer.shouldOptimizeForNetworkUse = false

        let videoOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: nil)
        videoOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOutput) else {
            throw LivePhotoAssemblyError.videoExportFailed("无法读取视频轨")
        }
        reader.add(videoOutput)

        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: videoFormatHint)
        videoInput.expectsMediaDataInRealTime = false
        videoInput.transform = videoTransform
        guard writer.canAdd(videoInput) else {
            throw LivePhotoAssemblyError.videoExportFailed("无法写入视频轨")
        }
        writer.add(videoInput)

        var audioOutput: AVAssetReaderTrackOutput?
        var audioInput: AVAssetWriterInput?
        if let audioTrack {
            let aOut = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: nil)
            aOut.alwaysCopiesSampleData = false
            let aIn = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: audioFormatHint)
            aIn.expectsMediaDataInRealTime = false
            if reader.canAdd(aOut) && writer.canAdd(aIn) {
                reader.add(aOut)
                writer.add(aIn)
                audioOutput = aOut
                audioInput = aIn
            }
        }

        let stillImageTimeSpec: [String: Any] = [
            kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier as String: "mdta/com.apple.quicktime.still-image-time",
            kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType as String: kCMMetadataBaseDataType_SInt8 as String
        ]
        var metadataDesc: CMFormatDescription?
        let status = CMMetadataFormatDescriptionCreateWithMetadataSpecifications(
            allocator: kCFAllocatorDefault,
            metadataType: kCMMetadataFormatType_Boxed,
            metadataSpecifications: [stillImageTimeSpec] as CFArray,
            formatDescriptionOut: &metadataDesc
        )
        guard status == noErr, let metadataDesc else {
            throw LivePhotoAssemblyError.videoExportFailed("无法创建实况时间元数据轨")
        }

        let metadataInput = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: metadataDesc)
        metadataInput.expectsMediaDataInRealTime = false
        let metadataAdaptor = AVAssetWriterInputMetadataAdaptor(assetWriterInput: metadataInput)
        guard writer.canAdd(metadataInput) else {
            throw LivePhotoAssemblyError.videoExportFailed("无法添加实况时间元数据轨")
        }
        writer.add(metadataInput)

        guard reader.startReading() else {
            throw LivePhotoAssemblyError.videoExportFailed(reader.error?.localizedDescription ?? "无法启动视频读取")
        }
        guard writer.startWriting() else {
            reader.cancelReading()
            throw LivePhotoAssemblyError.videoExportFailed(writer.error?.localizedDescription ?? "无法启动视频写入")
        }
        writer.startSession(atSourceTime: .zero)

        let stillTimeItem = AVMutableMetadataItem()
        stillTimeItem.key = "com.apple.quicktime.still-image-time" as NSString
        stillTimeItem.keySpace = .quickTimeMetadata
        stillTimeItem.value = NSNumber(value: Int8(0))
        stillTimeItem.dataType = kCMMetadataBaseDataType_SInt8 as String

        let clampedStillSec = max(0.0, stillImageTimeSeconds)
        let stillStart = clampedStillSec > 0
            ? CMTime(seconds: clampedStillSec, preferredTimescale: 600)
            : .zero
        let timedGroup = AVTimedMetadataGroup(
            items: [stillTimeItem],
            timeRange: CMTimeRange(start: stillStart, duration: CMTime(value: 1, timescale: 30))
        )
        metadataAdaptor.append(timedGroup)
        metadataInput.markAsFinished()

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let group = DispatchGroup()

            group.enter()
            let videoQueue = DispatchQueue(label: "com.local.phototofolder.livephoto.video")
            var videoFinished = false
            videoInput.requestMediaDataWhenReady(on: videoQueue) {
                guard !videoFinished else { return }
                while videoInput.isReadyForMoreMediaData {
                    if let sample = videoOutput.copyNextSampleBuffer() {
                        if !videoInput.append(sample) {
                            videoFinished = true
                            videoInput.markAsFinished()
                            group.leave()
                            return
                        }
                    } else {
                        videoFinished = true
                        videoInput.markAsFinished()
                        group.leave()
                        return
                    }
                }
            }

            if let aOut = audioOutput, let aIn = audioInput {
                group.enter()
                let audioQueue = DispatchQueue(label: "com.local.phototofolder.livephoto.audio")
                var audioFinished = false
                aIn.requestMediaDataWhenReady(on: audioQueue) {
                    guard !audioFinished else { return }
                    while aIn.isReadyForMoreMediaData {
                        if let sample = aOut.copyNextSampleBuffer() {
                            if !aIn.append(sample) {
                                audioFinished = true
                                aIn.markAsFinished()
                                group.leave()
                                return
                            }
                        } else {
                            audioFinished = true
                            aIn.markAsFinished()
                            group.leave()
                            return
                        }
                    }
                }
            }

            group.notify(queue: DispatchQueue.global(qos: .userInitiated)) {
                writer.finishWriting {
                    if writer.status == .completed {
                        continuation.resume()
                    } else {
                        let reason = writer.error?.localizedDescription
                            ?? reader.error?.localizedDescription
                            ?? "写入状态 \(writer.status.rawValue)"
                        continuation.resume(throwing: LivePhotoAssemblyError.videoExportFailed(reason))
                    }
                }
            }
        }
    }

    private static func applyExifDateIfMissing(
        to metadata: inout [String: Any],
        date: Date,
        timeZone: TimeZone = .current
    ) {
        let exifKey = kCGImagePropertyExifDictionary as String
        let tiffKey = kCGImagePropertyTIFFDictionary as String

        var exif = (metadata[exifKey] as? [String: Any]) ?? [:]
        let existingOriginal = (exif[kCGImagePropertyExifDateTimeOriginal as String] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !existingOriginal.isEmpty {
            return
        }

        let exifFormatter = DateFormatter()
        exifFormatter.locale = Locale(identifier: "en_US_POSIX")
        exifFormatter.calendar = Calendar(identifier: .gregorian)
        exifFormatter.timeZone = timeZone
        exifFormatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        let formattedDate = exifFormatter.string(from: date)

        let offsetFormatter = DateFormatter()
        offsetFormatter.locale = Locale(identifier: "en_US_POSIX")
        offsetFormatter.calendar = Calendar(identifier: .gregorian)
        offsetFormatter.timeZone = timeZone
        offsetFormatter.dateFormat = "XXX"
        let formattedOffset = offsetFormatter.string(from: date)

        exif[kCGImagePropertyExifDateTimeOriginal as String] = formattedDate
        exif[kCGImagePropertyExifDateTimeDigitized as String] = formattedDate
        exif[kCGImagePropertyExifOffsetTimeOriginal as String] = formattedOffset
        exif[kCGImagePropertyExifOffsetTimeDigitized as String] = formattedOffset
        metadata[exifKey] = exif

        var tiff = (metadata[tiffKey] as? [String: Any]) ?? [:]
        if ((tiff[kCGImagePropertyTIFFDateTime as String] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty {
            tiff[kCGImagePropertyTIFFDateTime as String] = formattedDate
            metadata[tiffKey] = tiff
        }
    }

    private static func parseExifDateString(_ raw: String, offsetString: String?) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        if let offsetString = offsetString?.trimmingCharacters(in: .whitespacesAndNewlines),
           !offsetString.isEmpty {
            formatter.dateFormat = "yyyy:MM:dd HH:mm:ssXXX"
            if let d = formatter.date(from: "\(raw)\(offsetString)"), isSaneMediaDate(d) {
                return d
            }
        }
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        if let d = formatter.date(from: raw), isSaneMediaDate(d) {
            return d
        }
        return nil
    }

    private static func isSaneMediaDate(_ date: Date) -> Bool {
        // Reject QuickTime 1904-01-01 / Unix 1970-01-01 placeholder timestamps.
        date.timeIntervalSince1970 >= 946_684_800
    }
}
