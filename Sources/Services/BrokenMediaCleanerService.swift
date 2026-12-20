import AVFoundation
import Foundation
import ImageIO

enum BrokenMediaReason: String, CaseIterable, Identifiable, Equatable {
    case emptyFile
    case fakeTextOrWebPage
    case corruptedImage
    case corruptedVideo

    var id: String { rawValue }

    var title: String {
        switch self {
        case .emptyFile:
            return "空文件或极短残缺"
        case .fakeTextOrWebPage:
            return "假媒体（网页/文本错误页）"
        case .corruptedImage:
            return "图片损坏或残缺"
        case .corruptedVideo:
            return "视频损坏或无法解码"
        }
    }

    var symbol: String {
        switch self {
        case .emptyFile:
            return "doc.badge.ellipsis"
        case .fakeTextOrWebPage:
            return "doc.text.fill"
        case .corruptedImage:
            return "photo.badge.exclamationmark"
        case .corruptedVideo:
            return "video.slash.fill"
        }
    }
}

struct BrokenMediaItem: Identifiable, Equatable {
    var id: String { relativePath }
    let fileURL: URL
    let relativePath: String
    let fileSize: Int64
    let kind: DetectedMediaKind
    let reason: BrokenMediaReason
    let detail: String
}

struct BrokenMediaScanProgress: Equatable, Sendable {
    var processed: Int = 0
    var total: Int = 0
    var foundBrokenCount: Int = 0
    var currentFileName: String = ""

    var fraction: Double {
        guard total > 0 else { return 0 }
        return min(1, max(0, Double(processed) / Double(total)))
    }
}

struct BrokenMediaScanResult: Equatable {
    let checkedCount: Int
    let healthyCount: Int
    let brokenItems: [BrokenMediaItem]
    let skippedUnreadableCount: Int

    var totalBrokenBytes: Int64 {
        brokenItems.reduce(0) { $0 + max(0, $1.fileSize) }
    }
}

struct BrokenMediaDeleteResult: Equatable {
    var removedCount: Int = 0
    var failedCount: Int = 0
    var removedIDs: Set<String> = []
    var failureMessages: [String] = []
}

enum BrokenMediaCleanerService {
    private static let minimumValidMediaBytes: Int64 = 16

    static func scan(
        folder: URL,
        includeSubfolders: Bool = true,
        fileManager: FileManager = .default,
        onProgress: @escaping @Sendable (BrokenMediaScanProgress) -> Void = { _ in }
    ) async throws -> BrokenMediaScanResult {
        let access = folder.startAccessingSecurityScopedResource()
        guard access || fileManager.isReadableFile(atPath: folder.path) else {
            throw FolderSyncError.sourceAccessDenied
        }
        defer {
            if access { folder.stopAccessingSecurityScopedResource() }
        }

        let canonicalRoot = folder.standardizedFileURL.resolvingSymlinksInPath()
        let rootPrefix = canonicalRoot.path.hasSuffix("/") ? canonicalRoot.path : canonicalRoot.path + "/"
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]

        struct Candidate {
            let url: URL
            let relativePath: String
            let fileSize: Int64
            let kind: DetectedMediaKind
        }

        var candidates: [Candidate] = []
        var skippedUnreadable = 0

        func collect(_ url: URL) {
            let name = url.lastPathComponent
            guard !name.hasPrefix("."), name != "__MACOSX", !FilenameSanitizer.isManagedTempFileName(name) else {
                return
            }
            guard let kind = MediaFileClassifier.classifyForFolderSync(fileURL: url) else { return }
            do {
                let values = try url.resourceValues(forKeys: keys)
                guard values.isRegularFile == true, values.isSymbolicLink != true else { return }
                let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
                let relPath: String
                if resolved.path.hasPrefix(rootPrefix) {
                    relPath = String(resolved.path.dropFirst(rootPrefix.count))
                } else {
                    relPath = name
                }
                guard !relPath.isEmpty else { return }
                candidates.append(Candidate(
                    url: resolved,
                    relativePath: relPath,
                    fileSize: Int64(values.fileSize ?? 0),
                    kind: kind
                ))
            } catch {
                skippedUnreadable += 1
            }
        }

        if includeSubfolders {
            if let enumerator = fileManager.enumerator(
                at: canonicalRoot,
                includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles, .skipsPackageDescendants],
                errorHandler: { _, _ in
                    skippedUnreadable += 1
                    return true
                }
            ) {
                while let entry = enumerator.nextObject() {
                    try Task.checkCancellation()
                    guard let url = entry as? URL else { continue }
                    let name = url.lastPathComponent
                    if name.hasPrefix(".") || name == "__MACOSX" {
                        enumerator.skipDescendants()
                        continue
                    }
                    collect(url)
                }
            }
        } else {
            let children = (try? fileManager.contentsOfDirectory(
                at: canonicalRoot,
                includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles]
            )) ?? []
            for url in children {
                try Task.checkCancellation()
                collect(url)
            }
        }

        candidates.sort {
            $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending
        }

        var brokenItems: [BrokenMediaItem] = []
        var healthyCount = 0

        for (index, item) in candidates.enumerated() {
            try Task.checkCancellation()
            if index % 5 == 0 || index + 1 == candidates.count {
                onProgress(BrokenMediaScanProgress(
                    processed: index,
                    total: candidates.count,
                    foundBrokenCount: brokenItems.count,
                    currentFileName: item.url.lastPathComponent
                ))
            }

            if let diagnosis = await diagnoseFile(url: item.url, fileSize: item.fileSize, kind: item.kind) {
                brokenItems.append(BrokenMediaItem(
                    fileURL: item.url,
                    relativePath: item.relativePath,
                    fileSize: item.fileSize,
                    kind: item.kind,
                    reason: diagnosis.reason,
                    detail: diagnosis.detail
                ))
            } else {
                healthyCount += 1
            }
        }

        onProgress(BrokenMediaScanProgress(
            processed: candidates.count,
            total: candidates.count,
            foundBrokenCount: brokenItems.count,
            currentFileName: ""
        ))

        Diagnostics.record("损坏媒体扫描完成：检查 \(candidates.count) 项，发现损坏 \(brokenItems.count) 项")
        return BrokenMediaScanResult(
            checkedCount: candidates.count,
            healthyCount: healthyCount,
            brokenItems: brokenItems,
            skippedUnreadableCount: skippedUnreadable
        )
    }

    static func delete(
        folder: URL,
        items: [BrokenMediaItem],
        fileManager: FileManager = .default
    ) -> BrokenMediaDeleteResult {
        guard !items.isEmpty else { return BrokenMediaDeleteResult() }
        let access = folder.startAccessingSecurityScopedResource()
        defer {
            if access { folder.stopAccessingSecurityScopedResource() }
        }

        let canonicalRoot = folder.standardizedFileURL.resolvingSymlinksInPath()
        let rootCanonicalPath = normalizedCanonicalPath(canonicalRoot)
        let rootPrefix = rootCanonicalPath.hasSuffix("/") ? rootCanonicalPath : rootCanonicalPath + "/"
        var result = BrokenMediaDeleteResult()

        for item in items {
            let targetURL = canonicalRoot.appendingPathComponent(item.relativePath)
            let expectedPath = normalizedCanonicalPath(targetURL)
            guard expectedPath.hasPrefix(rootPrefix) else {
                result.failedCount += 1
                result.failureMessages.append("\(item.relativePath)：路径校验未通过")
                continue
            }

            var coordinatorError: NSError?
            var removed = false
            var deleteError: Error?

            NSFileCoordinator().coordinate(
                writingItemAt: targetURL,
                options: .forDeleting,
                error: &coordinatorError
            ) { writeURL in
                guard normalizedCanonicalPath(writeURL) == expectedPath else { return }
                do {
                    try fileManager.removeItem(at: writeURL)
                    removed = true
                } catch {
                    deleteError = error
                }
            }

            if removed {
                result.removedCount += 1
                result.removedIDs.insert(item.id)
            } else {
                result.failedCount += 1
                let errText = (deleteError ?? coordinatorError)?.localizedDescription ?? "文件无法删除"
                if result.failureMessages.count < 15 {
                    result.failureMessages.append("\(item.relativePath)：\(errText)")
                }
            }
        }

        Diagnostics.record("损坏媒体清理完成：删除 \(result.removedCount) 项，失败 \(result.failedCount) 项")
        return result
    }

    // MARK: - Single-File Diagnosis (Zero False Positives)

    private struct Diagnosis {
        let reason: BrokenMediaReason
        let detail: String
    }

    private static func diagnoseFile(
        url: URL,
        fileSize: Int64,
        kind: DetectedMediaKind
    ) async -> Diagnosis? {
        if fileSize == 0 {
            return Diagnosis(reason: .emptyFile, detail: "文件为空（0 字节）")
        }
        if fileSize < minimumValidMediaBytes {
            return Diagnosis(reason: .emptyFile, detail: "文件过小（仅 \(fileSize) 字节），已残缺")
        }

        guard let header = readHeadBytes(at: url, maxCount: 512), !header.isEmpty else {
            return Diagnosis(
                reason: kind == .video ? .corruptedVideo : .corruptedImage,
                detail: "无法读取文件数据"
            )
        }

        if let fakeDetail = detectTextOrWebErrorPayload(header: header) {
            return Diagnosis(reason: .fakeTextOrWebPage, detail: fakeDetail)
        }

        switch kind {
        case .image:
            return diagnoseImage(url: url, fileSize: fileSize, header: header)
        case .video:
            return await diagnoseVideo(url: url)
        }
    }

    private static func diagnoseImage(url: URL, fileSize: Int64, header: Data) -> Diagnosis? {
        // Explicit PNG structural end check (`IEND`) catches truncated downloads that still have valid IHDR.
        let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let isPNGMagic = header.count >= 8 && header.prefix(8) == pngSignature

        let imageResult: Diagnosis? = autoreleasepool {
            let sourceOptions = [kCGImageSourceShouldCache as String: false] as CFDictionary
            guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else {
                return Diagnosis(reason: .corruptedImage, detail: "无法识别图片格式或文件头已损坏")
            }

            let status = CGImageSourceGetStatus(source)
            switch status {
            case .statusInvalidData:
                return Diagnosis(reason: .corruptedImage, detail: "图片数据损坏，无法打开")
            case .statusUnknownType:
                return Diagnosis(reason: .corruptedImage, detail: "非有效图片编码或格式已损坏")
            case .statusUnexpectedEOF, .statusIncomplete:
                return Diagnosis(reason: .corruptedImage, detail: "图片数据不完整（文件被截断）")
            default:
                break
            }

            let count = CGImageSourceGetCount(source)
            guard count > 0 else {
                return Diagnosis(reason: .corruptedImage, detail: "图片不包含可显示的画面帧")
            }

            let frameStatus = CGImageSourceGetStatusAtIndex(source, 0)
            if frameStatus == .statusInvalidData || frameStatus == .statusUnknownType || frameStatus == .statusUnexpectedEOF {
                return Diagnosis(reason: .corruptedImage, detail: "图片首帧数据损坏或残缺")
            }

            guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, sourceOptions) as? [CFString: Any],
                  let width = props[kCGImagePropertyPixelWidth] as? Int,
                  let height = props[kCGImagePropertyPixelHeight] as? Int,
                  width > 0, height > 0 else {
                return Diagnosis(reason: .corruptedImage, detail: "无法读取有效图片尺寸")
            }

            let thumbOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: false,
                kCGImageSourceCreateThumbnailWithTransform: false,
                kCGImageSourceThumbnailMaxPixelSize: 128
            ]
            guard CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) != nil else {
                return Diagnosis(reason: .corruptedImage, detail: "图片像素数据损坏，解码失败")
            }

            if isPNGMagic && !fileContainsPNGIEND(at: url, fileSize: fileSize) {
                return Diagnosis(reason: .corruptedImage, detail: "PNG 缺少结束标记（IEND），文件残缺")
            }

            return nil
        }

        return imageResult
    }

    private static func diagnoseVideo(url: URL) async -> Diagnosis? {
        // Fast path: Apple-native container playable and decodes a real frame via AVFoundation.
        if await VideoTranscoderService.isNativeApplePlayable(url: url) {
            let asset = AVURLAsset(url: url)
            if let duration = try? await asset.load(.duration) {
                let sec = CMTimeGetSeconds(duration)
                if sec.isFinite && sec > 0 {
                    if (try? FolderDuplicateScanner.firstFrame(at: url)) != nil {
                        return nil
                    }
                }
            }
        }

        // Universal fallback (handles MKV/AVI/FLV/WebM/TS/RMVB/VP9/AV1 with zero false positives):
        // probe via FFprobeKit and confirm at least 1 video frame decodes cleanly via FFmpeg.
        guard let probed = VideoTranscoderService.probeVideoInfo(at: url) else {
            return Diagnosis(reason: .corruptedVideo, detail: "视频容器损坏或缺少索引信息，无法打开")
        }

        let hasVideo = (probed.videoCodec?.isEmpty == false)
        let hasAudio = (probed.audioCodec?.isEmpty == false)
        if !hasVideo && !hasAudio {
            return Diagnosis(reason: .corruptedVideo, detail: "未检测到有效视频或音频流")
        }

        if hasVideo {
            let canDecode = await VideoTranscoderService.canDecodeFirstVideoFrame(at: url)
            if !canDecode {
                return Diagnosis(reason: .corruptedVideo, detail: "视频流数据残缺，无法解码画面")
            }
            return nil
        }

        // Audio-only file with video extension (e.g. audio-only mp4) with valid duration is still openable.
        if let dur = probed.durationSeconds, dur.isFinite, dur > 0 {
            return nil
        }
        return Diagnosis(reason: .corruptedVideo, detail: "视频时长异常且无有效画面轨")
    }

    /// Detects HTML / XML / JSON / plain HTTP error text disguised with an image or video extension.
    static func detectTextOrWebErrorPayload(header: Data) -> String? {
        // Strip UTF-8 BOM if present
        var bytes = header
        if bytes.count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF {
            bytes = bytes.dropFirst(3)
        }
        // Only treat as text if there are no NUL bytes in the inspected header.
        guard !bytes.contains(0x00),
              let text = String(data: bytes, encoding: .utf8) else {
            return nil
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()

        if lower.hasPrefix("<!doctype html") || lower.hasPrefix("<html") || lower.hasPrefix("<head") || lower.hasPrefix("<body") {
            return "文件内容实际为 HTML 网页（常见于失效下载链接）"
        }
        if lower.hasPrefix("<?xml") || lower.hasPrefix("<error") || lower.hasPrefix("<svg") {
            if lower.hasPrefix("<svg") { return nil }
            return "文件内容实际为 XML 错误响应"
        }
        if lower.hasPrefix("{") && (lower.contains("\"error\"") || lower.contains("\"message\"") || lower.contains("\"code\"") || lower.contains("\"status\"")) {
            return "文件内容实际为 JSON 接口报错文本"
        }
        if lower.hasPrefix("http/1.") || lower.hasPrefix("http/2") || lower.hasPrefix("404 not found") || lower.hasPrefix("403 forbidden") {
            return "文件内容实际为网络错误文本"
        }
        return nil
    }

    private static func readHeadBytes(at url: URL, maxCount: Int) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return try? handle.read(upToCount: maxCount)
    }

    private static func fileContainsPNGIEND(at url: URL, fileSize: Int64) -> Bool {
        let iendMarker = Data([0x49, 0x45, 0x4E, 0x44]) // "IEND"
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let tailLen = min(fileSize, 65_536)
        let offset = UInt64(max(0, fileSize - tailLen))
        do {
            try handle.seek(toOffset: offset)
            guard let tail = try handle.read(upToCount: Int(tailLen)) else { return false }
            return tail.range(of: iendMarker) != nil
        } catch {
            return false
        }
    }

    private static func normalizedCanonicalPath(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path.precomposedStringWithCanonicalMapping
    }
}
