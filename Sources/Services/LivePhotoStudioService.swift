import AVFoundation
import Foundation
import ImageIO
import Photos
import UIKit
import UniformTypeIdentifiers

enum LivePhotoStudioError: LocalizedError {
    case assetNotFound
    case missingPairedVideo
    case missingStillPhoto
    case videoTrimFailed(String)
    case coverFrameFailed
    case gifGenerationFailed(String)
    case folderAccessDenied

    var errorDescription: String? {
        switch self {
        case .assetNotFound:
            return "未在相册中找到所选素材（可能已删除或尚未从 iCloud 下载）。"
        case .missingPairedVideo:
            return "该照片不是实况照片（缺少配对动态视频轨）。"
        case .missingStillPhoto:
            return "无法读取该实况照片的静态原图。"
        case .videoTrimFailed(let detail):
            return "截取视频片段失败：\(detail)"
        case .coverFrameFailed:
            return "无法提取实况封面帧图片。"
        case .gifGenerationFailed(let detail):
            return "生成 GIF 动图失败：\(detail)"
        case .folderAccessDenied:
            return "无法访问目标文件夹，请重新选择。"
        }
    }
}

enum LivePhotoSplitExtractMode: String, CaseIterable, Identifiable {
    case both
    case videoOnly
    case photoOnly

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .both:
            return "原图 + 动态视频"
        case .videoOnly:
            return "仅提取动态视频"
        case .photoOnly:
            return "仅提取静态原图"
        }
    }
}

enum LivePhotoSplitSaveTarget: String, CaseIterable, Identifiable {
    case photoLibrary
    case folder

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .photoLibrary:
            return "保存到苹果相册"
        case .folder:
            return "保存到指定文件夹"
        }
    }
}

struct LivePhotoSplitSummary: Equatable {
    let processedCount: Int
    let savedPhotoCount: Int
    let savedVideoCount: Int
    let skippedNonLiveCount: Int
    let failedCount: Int
}

struct GeneratedGIFResult: Equatable {
    let fileURL: URL
    let fileSize: Int64
    let fileName: String
}

/// Core offline engine for「实况工坊」:
/// 1) Video -> Apple Native Live Photo (trimmed clip + user-selected cover frame + `still-image-time` metadata)
/// 2) Live Photo -> lossless split into standalone still photo and/or `.mov` video
/// 3) Live Photo / Video -> high-quality 2-pass FFmpeg palette GIF
enum LivePhotoStudioService {

    // MARK: - 1. Video -> Apple Native Live Photo

    /// Converts any video (including MKV/WebM/AVI/MOV/MP4) into an Apple-native Live Photo pair
    /// trimmed to `[startTime, startTime + duration]`, with the cover JPEG extracted at `coverOffsetWithinClip`.
    static func createLivePhotoPair(
        from sourceVideoURL: URL,
        startTime: TimeInterval,
        duration: TimeInterval,
        coverOffsetWithinClip: TimeInterval,
        muteAudio: Bool,
        creationDate: Date? = nil,
        fileManager: FileManager = .default,
        onProgress: (@Sendable (VideoTranscodeProgress) -> Void)? = nil
    ) async throws -> AssembledLivePhotoFiles {
        let safeStart = max(0, startTime)
        let safeDuration = max(0.5, min(15.0, duration))
        let safeCoverOffset = max(0, min(max(0, safeDuration - 0.05), coverOffsetWithinClip))

        let workDir = fileManager.temporaryDirectory
            .appendingPathComponent("PhotoToFolderLiveStudio", isDirectory: true)
        try fileManager.createDirectory(at: workDir, withIntermediateDirectories: true)

        let trimmedMP4 = workDir.appendingPathComponent("clip_\(UUID().uuidString).mp4")
        let coverJPG = workDir.appendingPathComponent("cover_\(UUID().uuidString).jpg")
        defer {
            try? fileManager.removeItem(at: trimmedMP4)
            try? fileManager.removeItem(at: coverJPG)
        }

        // Step A: Frame-accurate trim + Apple-compatible H.264/AAC (or silent) clip via FFmpeg.
        let startStr = String(format: "%.3f", safeStart)
        let durStr = String(format: "%.3f", safeDuration)

        var vtArgs = [
            "-y",
            "-ss", startStr,
            "-i", sourceVideoURL.path,
            "-t", durStr,
            "-map", "0:v:0"
        ]
        if !muteAudio {
            vtArgs.append(contentsOf: ["-map", "0:a:0?"])
        }
        vtArgs.append(contentsOf: [
            "-c:v", "h264_videotoolbox",
            "-q:v", "72",
            "-pix_fmt", "yuv420p"
        ])
        if muteAudio {
            vtArgs.append("-an")
        } else {
            vtArgs.append(contentsOf: ["-c:a", "aac", "-b:a", "192k"])
        }
        vtArgs.append(contentsOf: ["-movflags", "+faststart", trimmedMP4.path])

        let vtRes = await VideoTranscoderService.executeFFmpegWithProgress(
            arguments: vtArgs,
            totalDuration: safeDuration,
            phase: .livePhotoTrim,
            onProgress: onProgress
        )

        var clipReady = false
        if vtRes.success {
            clipReady = await VideoTranscoderService.isNativeApplePlayable(url: trimmedMP4)
        }
        if !clipReady {
            // Software fallback (e.g. simulator or unusual pixel format)
            try? fileManager.removeItem(at: trimmedMP4)
            var swArgs = [
                "-y",
                "-ss", startStr,
                "-i", sourceVideoURL.path,
                "-t", durStr,
                "-map", "0:v:0"
            ]
            if !muteAudio {
                swArgs.append(contentsOf: ["-map", "0:a:0?"])
            }
            swArgs.append(contentsOf: [
                "-c:v", "mpeg4",
                "-q:v", "3",
                "-pix_fmt", "yuv420p"
            ])
            if muteAudio {
                swArgs.append("-an")
            } else {
                swArgs.append(contentsOf: ["-c:a", "aac", "-b:a", "192k"])
            }
            swArgs.append(contentsOf: ["-movflags", "+faststart", trimmedMP4.path])

            let swRes = await VideoTranscoderService.executeFFmpegWithProgress(
                arguments: swArgs,
                totalDuration: safeDuration,
                phase: .softwareTranscode,
                onProgress: onProgress
            )
            if swRes.success {
                clipReady = await VideoTranscoderService.isNativeApplePlayable(url: trimmedMP4)
            }
            if !clipReady {
                throw LivePhotoStudioError.videoTrimFailed(swRes.errorTail ?? vtRes.errorTail ?? "未知 FFmpeg 错误")
            }
        }

        // Step B: Extract crisp full-resolution cover frame JPEG at `safeCoverOffset`.
        let coverImage = await extractCoverFrame(from: trimmedMP4, at: safeCoverOffset)
        guard let coverImage, let jpegData = coverImage.jpegData(compressionQuality: 0.95) else {
            throw LivePhotoStudioError.coverFrameFailed
        }
        try jpegData.write(to: coverJPG, options: .atomic)

        // Step C: Assemble genuine Apple Live Photo (MakerApple 17 + QuickTime content.identifier + still-image-time).
        return try await LivePhotoAssembler.assemble(
            stillImageURL: coverJPG,
            pairedVideoURL: trimmedMP4,
            creationDate: creationDate ?? Date(),
            stillImageTimeSeconds: safeCoverOffset,
            fileManager: fileManager
        )
    }

    static func saveAssembledLivePhotoToLibrary(
        _ assembled: AssembledLivePhotoFiles,
        baseFileName: String,
        creationDate: Date? = nil
    ) async throws {
        let stem = FilenameSanitizer.sanitizeFolderName(
            (baseFileName as NSString).deletingPathExtension,
            fallback: "LivePhoto"
        )
        try await PHPhotoLibrary.shared().performChanges {
            let req = PHAssetCreationRequest.forAsset()
            if let creationDate {
                req.creationDate = creationDate
            }
            let photoOpts = PHAssetResourceCreationOptions()
            photoOpts.originalFilename = "\(stem).jpg"
            photoOpts.shouldMoveFile = false
            req.addResource(with: .photo, fileURL: assembled.imageURL, options: photoOpts)

            let videoOpts = PHAssetResourceCreationOptions()
            videoOpts.originalFilename = "\(stem).mov"
            videoOpts.shouldMoveFile = false
            req.addResource(with: .pairedVideo, fileURL: assembled.videoURL, options: videoOpts)
        }
    }

    /// Extracts a single video frame for interactive cover-frame scrubbing.
    static func extractCoverFrame(
        from videoURL: URL,
        at seconds: TimeInterval,
        maxPixelSize: CGFloat? = nil
    ) async -> UIImage? {
        let asset = AVURLAsset(url: videoURL)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.05, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.05, preferredTimescale: 600)
        if let maxPixelSize {
            generator.maximumSize = CGSize(width: maxPixelSize, height: maxPixelSize)
        }
        let targetTime = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        if let result = try? await generator.image(at: targetTime) {
            return UIImage(cgImage: result.image)
        }
        if let zeroResult = try? await generator.image(at: .zero) {
            return UIImage(cgImage: zeroResult.image)
        }

        // Fallback via FFmpeg for non-Apple containers (MKV/WebM/AVI/FLV/RMVB)
        let fm = FileManager.default
        let tmpDir = fm.temporaryDirectory.appendingPathComponent("PhotoToFolderLiveFrames", isDirectory: true)
        try? fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        let outJPG = tmpDir.appendingPathComponent("\(UUID().uuidString).jpg")
        defer { try? fm.removeItem(at: outJPG) }

        var args = ["-y", "-ss", String(format: "%.3f", max(0, seconds)), "-i", videoURL.path, "-frames:v", "1"]
        if let maxPixelSize {
            let dim = max(160, Int(maxPixelSize.rounded()))
            args.append(contentsOf: ["-vf", "scale='min(\(dim),iw)':'min(\(dim),ih)':force_original_aspect_ratio=decrease"])
        }
        args.append(contentsOf: ["-q:v", "2", outJPG.path])

        let ok = await VideoTranscoderService.runCustomCommand(arguments: args)
        if ok, let data = try? Data(contentsOf: outJPG), let img = UIImage(data: data) {
            return img
        }
        return nil
    }

    // MARK: - 2. Live Photo -> Lossless Split (Still Photo + Paired Video)

    static func splitLivePhotoAssets(
        assetIdentifiers: [String],
        extractMode: LivePhotoSplitExtractMode,
        saveTarget: LivePhotoSplitSaveTarget,
        destinationFolderURL: URL?,
        fileManager: FileManager = .default,
        onProgress: (@Sendable (Int, Int) -> Void)? = nil
    ) async throws -> LivePhotoSplitSummary {
        var didAccessFolder = false
        if saveTarget == .folder {
            guard let folderURL = destinationFolderURL else {
                throw LivePhotoStudioError.folderAccessDenied
            }
            didAccessFolder = folderURL.startAccessingSecurityScopedResource()
            if !didAccessFolder {
                throw LivePhotoStudioError.folderAccessDenied
            }
        }
        defer {
            if didAccessFolder, let folderURL = destinationFolderURL {
                folderURL.stopAccessingSecurityScopedResource()
            }
        }

        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: assetIdentifiers, options: nil)
        var assetsById: [String: PHAsset] = [:]
        fetched.enumerateObjects { asset, _, _ in
            assetsById[asset.localIdentifier] = asset
        }

        let orderedAssets = assetIdentifiers.compactMap { assetsById[$0] }
        let total = orderedAssets.count
        var savedPhotos = 0
        var savedVideos = 0
        var skippedNonLive = 0
        var failed = 0

        let tempDir = fileManager.temporaryDirectory
            .appendingPathComponent("PhotoToFolderLiveSplit", isDirectory: true)
        try fileManager.createDirectory(at: tempDir, withIntermediateDirectories: true)

        for (index, asset) in orderedAssets.enumerated() {
            onProgress?(index, total)
            let resources = PHAssetResource.assetResources(for: asset)
            let photoRes = resources.first(where: { $0.type == .photo })
                ?? resources.first(where: { $0.type == .fullSizePhoto })
            let videoRes = resources.first(where: { $0.type == .pairedVideo })
                ?? resources.first(where: { $0.type == .fullSizePairedVideo })

            if videoRes == nil && extractMode != .photoOnly {
                skippedNonLive += 1
                continue
            }

            let creationDate = asset.creationDate

            // Extract still photo if requested
            if (extractMode == .both || extractMode == .photoOnly), let photoRes {
                let rawName = photoRes.originalFilename.isEmpty ? "LivePhoto_\(index + 1).heic" : photoRes.originalFilename
                let tmpPhoto = tempDir.appendingPathComponent("\(UUID().uuidString)_\(rawName)")
                defer { try? fileManager.removeItem(at: tmpPhoto) }
                do {
                    try await writeResourceToDisk(photoRes, to: tmpPhoto)
                    if saveTarget == .photoLibrary {
                        try await PHPhotoLibrary.shared().performChanges {
                            let req = PHAssetCreationRequest.forAsset()
                            if let creationDate { req.creationDate = creationDate }
                            let opts = PHAssetResourceCreationOptions()
                            opts.originalFilename = rawName
                            opts.shouldMoveFile = false
                            req.addResource(with: .photo, fileURL: tmpPhoto, options: opts)
                        }
                    } else if let folderURL = destinationFolderURL {
                        let destURL = FilenameSanitizer.uniqueDestinationURL(
                            in: folderURL,
                            preferredFileName: rawName,
                            fileManager: fileManager
                        )
                        try fileManager.copyItem(at: tmpPhoto, to: destURL)
                        if let creationDate {
                            try? fileManager.setAttributes([.creationDate: creationDate, .modificationDate: creationDate], ofItemAtPath: destURL.path)
                        }
                    }
                    savedPhotos += 1
                } catch {
                    failed += 1
                }
            }

            // Extract paired video if requested
            if (extractMode == .both || extractMode == .videoOnly), let videoRes {
                let rawName = videoRes.originalFilename.isEmpty ? "LiveVideo_\(index + 1).mov" : videoRes.originalFilename
                let tmpVideo = tempDir.appendingPathComponent("\(UUID().uuidString)_\(rawName)")
                defer { try? fileManager.removeItem(at: tmpVideo) }
                do {
                    try await writeResourceToDisk(videoRes, to: tmpVideo)
                    if saveTarget == .photoLibrary {
                        try await PHPhotoLibrary.shared().performChanges {
                            let req = PHAssetCreationRequest.forAsset()
                            if let creationDate { req.creationDate = creationDate }
                            let opts = PHAssetResourceCreationOptions()
                            opts.originalFilename = rawName
                            opts.shouldMoveFile = false
                            req.addResource(with: .video, fileURL: tmpVideo, options: opts)
                        }
                    } else if let folderURL = destinationFolderURL {
                        let destURL = FilenameSanitizer.uniqueDestinationURL(
                            in: folderURL,
                            preferredFileName: rawName,
                            fileManager: fileManager
                        )
                        try fileManager.copyItem(at: tmpVideo, to: destURL)
                        if let creationDate {
                            try? fileManager.setAttributes([.creationDate: creationDate, .modificationDate: creationDate], ofItemAtPath: destURL.path)
                        }
                    }
                    savedVideos += 1
                } catch {
                    failed += 1
                }
            }
        }
        onProgress?(total, total)

        return LivePhotoSplitSummary(
            processedCount: total,
            savedPhotoCount: savedPhotos,
            savedVideoCount: savedVideos,
            skippedNonLiveCount: skippedNonLive,
            failedCount: failed
        )
    }

    // MARK: - 3. Live Photo / Video -> High-Quality 2-Pass Palette GIF

    static func convertVideoToGIF(
        sourceVideoURL: URL,
        startTime: TimeInterval = 0,
        duration: TimeInterval? = nil,
        fps: Int = 15,
        maxWidth: Int = 480,
        fileManager: FileManager = .default,
        onProgress: (@Sendable (VideoTranscodeProgress) -> Void)? = nil
    ) async throws -> GeneratedGIFResult {
        let safeFPS = max(5, min(30, fps))
        let safeWidth = max(180, min(1080, maxWidth))
        let safeStart = max(0, startTime)

        let outDir = fileManager.temporaryDirectory
            .appendingPathComponent("PhotoToFolderGIFs", isDirectory: true)
        try fileManager.createDirectory(at: outDir, withIntermediateDirectories: true)

        let stem = FilenameSanitizer.sanitizeFolderName(
            (sourceVideoURL.lastPathComponent as NSString).deletingPathExtension,
            fallback: "LiveGIF"
        )
        let fileName = "\(stem).gif"
        let outURL = outDir.appendingPathComponent("\(UUID().uuidString)_\(fileName)")

        let probedDur = await VideoTranscoderService.probeDurationAsync(at: sourceVideoURL)
        let effectiveDur: TimeInterval? = {
            if let duration, duration > 0 {
                return min(15.0, duration)
            }
            if let probedDur, probedDur > 0 {
                return min(15.0, max(0.5, probedDur - safeStart))
            }
            return nil
        }()

        // High-quality 2-pass palettegen/paletteuse filtergraph for sharp colors & low banding.
        let filterGraph = "fps=\(safeFPS),scale='min(\(safeWidth),iw)':-1:flags=lanczos,split[s0][s1];[s0]palettegen=stats_mode=diff[p];[s1][p]paletteuse=dither=bayer:bayer_scale=3"

        var args = ["-y"]
        if safeStart > 0.01 {
            args.append(contentsOf: ["-ss", String(format: "%.3f", safeStart)])
        }
        args.append(contentsOf: ["-i", sourceVideoURL.path])
        if let effectiveDur {
            args.append(contentsOf: ["-t", String(format: "%.3f", effectiveDur)])
        }
        args.append(contentsOf: [
            "-vf", filterGraph,
            "-loop", "0",
            outURL.path
        ])

        let res = await VideoTranscoderService.executeFFmpegWithProgress(
            arguments: args,
            totalDuration: effectiveDur,
            phase: .gifGenerate,
            onProgress: onProgress
        )

        guard res.success,
              let attrs = try? fileManager.attributesOfItem(atPath: outURL.path),
              let size = (attrs[.size] as? NSNumber)?.int64Value,
              size > 16 else {
            try? fileManager.removeItem(at: outURL)
            throw LivePhotoStudioError.gifGenerationFailed(res.errorTail ?? "输出 GIF 文件为空")
        }

        return GeneratedGIFResult(fileURL: outURL, fileSize: size, fileName: fileName)
    }

    static func saveGIFToPhotos(_ gifURL: URL, fileName: String) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            let req = PHAssetCreationRequest.forAsset()
            let opts = PHAssetResourceCreationOptions()
            opts.originalFilename = fileName
            opts.shouldMoveFile = false
            req.addResource(with: .photo, fileURL: gifURL, options: opts)
        }
    }

    // MARK: - PHAsset Resource Export Helper

    /// Exports a PHAsset's video (or Live Photo paired video) to a temporary local file for editing / GIF conversion.
    static func exportPHAssetVideoToTemp(
        assetIdentifier: String,
        fileManager: FileManager = .default
    ) async throws -> (fileURL: URL, fileName: String, creationDate: Date?, isLivePhotoSource: Bool) {
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: [assetIdentifier], options: nil)
        guard let asset = fetched.firstObject else {
            throw LivePhotoStudioError.assetNotFound
        }
        let resources = PHAssetResource.assetResources(for: asset)
        let targetRes: PHAssetResource?
        let isLiveSource: Bool
        if let paired = resources.first(where: { $0.type == .pairedVideo })
            ?? resources.first(where: { $0.type == .fullSizePairedVideo }) {
            targetRes = paired
            isLiveSource = true
        } else if let video = resources.first(where: { $0.type == .video })
            ?? resources.first(where: { $0.type == .fullSizeVideo }) {
            targetRes = video
            isLiveSource = false
        } else {
            throw LivePhotoStudioError.missingPairedVideo
        }

        guard let res = targetRes else {
            throw LivePhotoStudioError.missingPairedVideo
        }

        let workDir = fileManager.temporaryDirectory
            .appendingPathComponent("PhotoToFolderStudioImports", isDirectory: true)
        try fileManager.createDirectory(at: workDir, withIntermediateDirectories: true)

        let rawName = res.originalFilename.isEmpty ? "media.mov" : res.originalFilename
        let tempURL = workDir.appendingPathComponent("\(UUID().uuidString)_\(rawName)")
        try await writeResourceToDisk(res, to: tempURL)
        return (tempURL, rawName, asset.creationDate, isLiveSource)
    }

    private static func writeResourceToDisk(_ resource: PHAssetResource, to destinationURL: URL) async throws {
        try? FileManager.default.removeItem(at: destinationURL)
        let opts = PHAssetResourceRequestOptions()
        opts.isNetworkAccessAllowed = true
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHAssetResourceManager.default().writeData(for: resource, toFile: destinationURL, options: opts) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }
}
