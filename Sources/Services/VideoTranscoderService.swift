import AVFoundation
import ffmpegkit
import Foundation
import UIKit

enum VideoTranscodeError: LocalizedError {
    case ffprobeFailed
    case transcodeFailed(String)

    var errorDescription: String? {
        switch self {
        case .ffprobeFailed:
            return "无法识别该视频文件的编码格式。"
        case .transcodeFailed(let reason):
            return "视频转码为苹果兼容 MP4 失败：\(reason)"
        }
    }
}

enum VideoTranscodePhase: String, Equatable, Sendable {
    case probing = "正在分析视频编码…"
    case hlsDownload = "正在拉取 HLS (.m3u8) 视频流…"
    case losslessRemux = "正在无损换壳为 MP4…"
    case hardwareTranscode = "正在硬件加速转码 (H.264)…"
    case softwareTranscode = "正在软件兼容转码…"
    case livePhotoTrim = "正在截取并优化实况片段…"
    case gifGenerate = "正在生成高清调色板 GIF…"
}

struct VideoTranscodeProgress: Equatable, Sendable {
    let phase: VideoTranscodePhase
    let fraction: Double?
    let processedSeconds: TimeInterval?
    let totalSeconds: TimeInterval?
    let speed: Double?

    var formattedSummary: String {
        var parts: [String] = [phase.rawValue]
        if let fraction {
            parts.append("\(Int((min(1.0, max(0.0, fraction)) * 100).rounded()))%")
        }
        if let processed = processedSeconds, let total = totalSeconds, total > 0 {
            parts.append("\(Self.formatClock(processed)) / \(Self.formatClock(total))")
        }
        if let speed, speed.isFinite, speed > 0.05 {
            parts.append(String(format: "%.1fx", speed))
        }
        return parts.joined(separator: " · ")
    }

    private static func formatClock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }
}

struct ProbedVideoInfo: Equatable, Sendable {
    let videoCodec: String?
    let videoPixelFormat: String?
    let audioCodec: String?
    let durationSeconds: TimeInterval?
    let width: Int?
    let height: Int?

    var canLosslessRemuxVideoToMP4: Bool {
        guard let vc = videoCodec?.lowercased() else { return false }
        if vc == "h264" {
            // iOS AVFoundation / Photos does not support 10-bit H.264 (High10).
            if let pix = videoPixelFormat?.lowercased(), pix.contains("10") || pix.contains("12") {
                return false
            }
            return true
        }
        return vc == "hevc" || vc == "h265"
    }

    var isHEVC: Bool {
        let vc = videoCodec?.lowercased() ?? ""
        return vc == "hevc" || vc == "h265"
    }

    var canLosslessRemuxAudioToMP4: Bool {
        guard let ac = audioCodec?.lowercased(), !ac.isEmpty else {
            return true // No audio track
        }
        return ac == "aac" || ac == "mp3" || ac == "alac"
    }
}

/// Built-in FFmpeg engine for probing, thumbnailing, lossless container remuxing (`-c:v copy`),
/// and VideoToolbox hardware-accelerated MP4 transcoding of non-Apple video formats
/// (e.g. MKV / WebM / AVI / FLV / WMV / TS / RMVB / VP9 / AV1 / Opus).
enum VideoTranscoderService {
    private static let nativeAppleExtensions: Set<String> = [
        "mp4", "mov", "m4v", "3gp", "3g2"
    ]

    /// Fast check whether Apple's native AVFoundation / Photos can play the video file directly.
    static func isNativeApplePlayable(url: URL) async -> Bool {
        let ext = url.pathExtension.lowercased()
        guard nativeAppleExtensions.contains(ext) else {
            return false
        }
        let asset = AVURLAsset(url: url)
        guard let playable = try? await asset.load(.isPlayable), playable else {
            return false
        }
        guard let videoTracks = try? await asset.loadTracks(withMediaType: .video),
              !videoTracks.isEmpty else {
            return false
        }
        return true
    }

    /// Scans a list of files and marks each video that Apple AVFoundation / Photos cannot play natively
    /// (both extended containers like MKV/WebM/AVI/FLV/TS/RMVB and MP4/MOV files with unsupported codecs
    /// such as VP9/AV1/10-bit H.264).
    static func annotateIncompatibleVideos(_ files: [ScannedMediaFile]) async -> [ScannedMediaFile] {
        var result: [ScannedMediaFile] = []
        result.reserveCapacity(files.count)
        for file in files {
            guard file.isVideo else {
                result.append(file)
                continue
            }
            let incompatible: Bool
            if MediaFileClassifier.isExtendedVideoExtension(file.fileURL) {
                incompatible = true
            } else {
                incompatible = !(await isNativeApplePlayable(url: file.fileURL))
            }
            if incompatible == file.needsAppleTranscode {
                result.append(file)
            } else {
                result.append(file.withNeedsAppleTranscode(incompatible))
            }
        }
        return result
    }

    /// Verifies that FFmpeg can actually decode at least one video frame from `url`.
    /// Used by broken-media scanning to distinguish healthy non-Apple containers (MKV/AVI/FLV/WebM)
    /// from corrupted or truncated video files with zero false positives.
    static func canDecodeFirstVideoFrame(at url: URL) async -> Bool {
        let result = await runFFmpeg(arguments: [
            "-v", "error",
            "-i", url.path,
            "-map", "0:v:0",
            "-frames:v", "1",
            "-f", "null",
            "-"
        ])
        return result.success
    }

    /// Inspects video/audio codecs, pixel format, resolution, and duration.
    /// Uses FFprobeKit first (including `-o` pure JSON file output to avoid stdout/av_log mixing),
    /// and falls back to parsing `ffmpeg -hide_banner -i` stream dump logs via `av_log`.
    static func probeVideoInfo(at url: URL) -> ProbedVideoInfo? {
        // 1. Direct FFprobeKit MediaInformationSession
        let session = FFprobeKit.getMediaInformation(url.path)
        if let info = session.getMediaInformation(), let parsed = extractInfo(from: info) {
            return parsed
        }
        let rawOutput = session.getOutput()
        if let jsonParsed = extractInfo(fromJSONString: rawOutput) {
            return jsonParsed
        }

        // 2. FFprobeKit writing clean JSON to a temporary file via `-o`
        let fm = FileManager.default
        let probeDir = fm.temporaryDirectory.appendingPathComponent("PhotoToFolderFFProbe", isDirectory: true)
        try? fm.createDirectory(at: probeDir, withIntermediateDirectories: true)
        let jsonURL = probeDir.appendingPathComponent("\(UUID().uuidString).json")
        defer { try? fm.removeItem(at: jsonURL) }

        let fileSession = FFprobeKit.executeWithArguments([
            "-v", "error",
            "-print_format", "json",
            "-show_format",
            "-show_streams",
            "-o", jsonURL.path,
            url.path
        ])
        if ReturnCode.isSuccess(fileSession.getReturnCode()),
           let jsonText = try? String(contentsOf: jsonURL, encoding: .utf8),
           let parsed = extractInfo(fromJSONString: jsonText) {
            return parsed
        }

        // 3. Bulletproof fallback: `ffmpeg -hide_banner -i <file>` emits stream info through av_log.
        let dumpSession = FFmpegKit.executeWithArguments(["-hide_banner", "-i", url.path])
        let dumpLogs = dumpSession.getAllLogsAsString()
        if let parsed = parseFFmpegProbeLogs(dumpLogs) {
            return parsed
        }

        let summary = [
            "s1(rc=\(session.getReturnCode()?.getValue() ?? -1),out=\(session.getOutput().prefix(240)),log=\(session.getAllLogsAsString().prefix(240)))",
            "s2(rc=\(fileSession.getReturnCode()?.getValue() ?? -1),log=\(fileSession.getAllLogsAsString().prefix(240)))",
            "s3(rc=\(dumpSession.getReturnCode()?.getValue() ?? -1),log=\(dumpLogs.prefix(360)))"
        ].joined(separator: " | ")
        setLastProbeDiagnostics(summary)
        return nil
    }

    private static func extractInfo(from info: MediaInformation) -> ProbedVideoInfo? {
        var videoCodec: String?
        var videoPixelFormat: String?
        var audioCodec: String?
        var width: Int?
        var height: Int?

        for stream in info.getStreams() {
            let type = stream.getType()?.lowercased()
            if type == "video", videoCodec == nil {
                videoCodec = stream.getCodec()?.lowercased()
                videoPixelFormat = stream.getFormat()?.lowercased()
                width = stream.getWidth()?.intValue
                height = stream.getHeight()?.intValue
            } else if type == "audio", audioCodec == nil {
                audioCodec = stream.getCodec()?.lowercased()
            }
        }

        let durationSeconds: TimeInterval? = {
            if let raw = info.getDuration(), let val = Double(raw), val.isFinite, val > 0 {
                return val
            }
            return nil
        }()

        guard videoCodec != nil || audioCodec != nil || durationSeconds != nil else {
            return nil
        }

        return ProbedVideoInfo(
            videoCodec: videoCodec,
            videoPixelFormat: videoPixelFormat,
            audioCodec: audioCodec,
            durationSeconds: durationSeconds,
            width: width,
            height: height
        )
    }

    private static func extractInfo(fromJSONString text: String) -> ProbedVideoInfo? {
        guard let startIdx = text.firstIndex(of: "{"),
              let endIdx = text.lastIndex(of: "}"),
              startIdx < endIdx else {
            return nil
        }
        let slice = String(text[startIdx...endIdx])
        guard let info = MediaInformationJsonParser.from(slice) else {
            return nil
        }
        return extractInfo(from: info)
    }

    /// Parses FFmpeg's `av_dump_format` (`ffmpeg -hide_banner -i <path>`) log output.
    internal static func parseFFmpegProbeLogs(_ logs: String) -> ProbedVideoInfo? {
        guard !logs.isEmpty else { return nil }

        var durationSeconds: TimeInterval?
        if let durRegex = try? NSRegularExpression(pattern: #"Duration:\s*(\d+):(\d+):(\d+(?:\.\d+)?)"#),
           let match = durRegex.firstMatch(in: logs, range: NSRange(logs.startIndex..., in: logs)),
           match.numberOfRanges >= 4,
           let hRange = Range(match.range(at: 1), in: logs),
           let mRange = Range(match.range(at: 2), in: logs),
           let sRange = Range(match.range(at: 3), in: logs),
           let h = Double(logs[hRange]),
           let m = Double(logs[mRange]),
           let s = Double(logs[sRange]) {
            let total = h * 3600 + m * 60 + s
            if total.isFinite && total > 0 {
                durationSeconds = total
            }
        }

        var videoCodec: String?
        var videoPixelFormat: String?
        var width: Int?
        var height: Int?
        var audioCodec: String?

        let videoRegex = try? NSRegularExpression(pattern: #"Stream\s+#\d+:\d+[^\n]*?:\s*Video:\s*([^\r\n]+)"#)
        if let match = videoRegex?.firstMatch(in: logs, range: NSRange(logs.startIndex..., in: logs)),
           match.numberOfRanges >= 2,
           let detailRange = Range(match.range(at: 1), in: logs) {
            let detail = String(logs[detailRange])
            let parts = splitTopLevelCommas(detail)
            if let first = parts.first {
                videoCodec = extractLeadingToken(from: first)?.lowercased()
            }
            if parts.count >= 2 {
                let candidatePix = extractLeadingToken(from: parts[1])?.lowercased()
                if let candidatePix, !candidatePix.contains("x") {
                    videoPixelFormat = candidatePix
                }
            }
            if let dimRegex = try? NSRegularExpression(pattern: #"\b(\d{2,5})x(\d{2,5})\b"#) {
                for part in parts.dropFirst() {
                    if let dm = dimRegex.firstMatch(in: part, range: NSRange(part.startIndex..., in: part)),
                       dm.numberOfRanges >= 3,
                       let wRange = Range(dm.range(at: 1), in: part),
                       let hRange = Range(dm.range(at: 2), in: part),
                       let w = Int(part[wRange]),
                       let h = Int(part[hRange]) {
                        width = w
                        height = h
                        break
                    }
                }
            }
        }

        let audioRegex = try? NSRegularExpression(pattern: #"Stream\s+#\d+:\d+[^\n]*?:\s*Audio:\s*([^\r\n]+)"#)
        if let match = audioRegex?.firstMatch(in: logs, range: NSRange(logs.startIndex..., in: logs)),
           match.numberOfRanges >= 2,
           let detailRange = Range(match.range(at: 1), in: logs) {
            let detail = String(logs[detailRange])
            audioCodec = extractLeadingToken(from: detail)?.lowercased()
        }

        guard videoCodec != nil || audioCodec != nil || durationSeconds != nil else {
            return nil
        }
        return ProbedVideoInfo(
            videoCodec: videoCodec,
            videoPixelFormat: videoPixelFormat,
            audioCodec: audioCodec,
            durationSeconds: durationSeconds,
            width: width,
            height: height
        )
    }

    private static func splitTopLevelCommas(_ text: String) -> [String] {
        var result: [String] = []
        var current = ""
        var depth = 0
        for ch in text {
            if ch == "(" || ch == "[" {
                depth += 1
                current.append(ch)
            } else if ch == ")" || ch == "]" {
                depth = max(0, depth - 1)
                current.append(ch)
            } else if ch == "," && depth == 0 {
                result.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(ch)
            }
        }
        let tail = current.trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty {
            result.append(tail)
        }
        return result
    }

    private static func extractLeadingToken(from text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        let delimiters = CharacterSet(charactersIn: " \t(,;[")
        if let range = trimmed.rangeOfCharacter(from: delimiters) {
            let tok = String(trimmed[..<range.lowerBound])
            return tok.isEmpty ? nil : tok
        }
        return trimmed
    }

    static func probeVideoInfoAsync(at url: URL) async -> ProbedVideoInfo? {
        await ffmpegGate.withPermit {
            await Task.detached(priority: .userInitiated) {
                probeVideoInfo(at: url)
            }.value
        }
    }

    static func probeDuration(at url: URL) -> TimeInterval? {
        probeVideoInfo(at: url)?.durationSeconds
    }

    static func probeDurationAsync(at url: URL) async -> TimeInterval? {
        await probeVideoInfoAsync(at: url)?.durationSeconds
    }

    /// Converts non-Apple video containers or unsupported codecs into an Apple Photos & AVPlayer
    /// compatible `.mp4` file in a temporary staging folder.
    /// Returns `nil` if the source video is already natively playable on iOS (zero-overhead passthrough).
    static func makeAppleCompatibleMP4IfNeeded(
        sourceURL: URL,
        creationDate: Date? = nil,
        forceReencodeToH264: Bool = false,
        fileManager: FileManager = .default,
        onProgress: (@Sendable (VideoTranscodeProgress) -> Void)? = nil
    ) async throws -> URL? {
        if !forceReencodeToH264, await isNativeApplePlayable(url: sourceURL) {
            return nil
        }

        let stagingDir = fileManager.temporaryDirectory
            .appendingPathComponent("PhotoToFolderTranscoded", isDirectory: true)
        try fileManager.createDirectory(at: stagingDir, withIntermediateDirectories: true)

        let stem = (sourceURL.lastPathComponent as NSString).deletingPathExtension
        let safeStem = FilenameSanitizer.sanitizeFileName(
            "\(stem).mp4",
            fallbackStem: "video",
            fallbackExtension: "mp4"
        )
        let outURL = stagingDir.appendingPathComponent("\(UUID().uuidString)_\(safeStem)")

        onProgress?(VideoTranscodeProgress(
            phase: .probing,
            fraction: nil,
            processedSeconds: nil,
            totalSeconds: nil,
            speed: nil
        ))
        let probed = await probeVideoInfoAsync(at: sourceURL)
        let totalDuration = probed?.durationSeconds
        let metadataArgs = creationDateMetadataArgs(creationDate)

        // Tier 1: Fast lossless remux (-c:v copy) when video track is already 8-bit H.264 or HEVC
        // (skipped when user explicitly requests force re-encode to universal H.264 MP4).
        if !forceReencodeToH264, let probed, probed.canLosslessRemuxVideoToMP4 {
            var args = [
                "-y",
                "-i", sourceURL.path,
                "-map", "0:v:0",
                "-map", "0:a:0?",
                "-c:v", "copy"
            ]
            if probed.isHEVC {
                args.append(contentsOf: ["-tag:v", "hvc1"])
            }
            if probed.canLosslessRemuxAudioToMP4 {
                args.append(contentsOf: ["-c:a", "copy"])
            } else {
                args.append(contentsOf: ["-c:a", "aac", "-b:a", "192k"])
            }
            args.append(contentsOf: metadataArgs)
            args.append(contentsOf: ["-movflags", "+faststart", outURL.path])

            if await runFFmpegAndVerifyPlayable(
                arguments: args,
                outputURL: outURL,
                fileManager: fileManager,
                totalDuration: totalDuration,
                phase: .losslessRemux,
                onProgress: onProgress
            ) {
                applyFileDate(creationDate, to: outURL, fileManager: fileManager)
                return outURL
            }
        }

        // Tier 2: Apple VideoToolbox hardware-accelerated H.264 + AAC transcoding.
        var vtArgs = [
            "-y",
            "-i", sourceURL.path,
            "-map", "0:v:0",
            "-map", "0:a:0?",
            "-c:v", "h264_videotoolbox",
            "-q:v", "65",
            "-pix_fmt", "yuv420p",
            "-c:a", "aac",
            "-b:a", "192k"
        ]
        vtArgs.append(contentsOf: metadataArgs)
        vtArgs.append(contentsOf: ["-movflags", "+faststart", outURL.path])

        let vtResult = await runFFmpeg(
            arguments: vtArgs,
            totalDuration: totalDuration,
            phase: .hardwareTranscode,
            onProgress: onProgress
        )
        if vtResult.success, await verifyPlayableOutput(at: outURL, fileManager: fileManager) {
            applyFileDate(creationDate, to: outURL, fileManager: fileManager)
            return outURL
        }

        // Tier 3: Software MPEG-4 + AAC fallback (e.g. when VideoToolbox is unavailable on a simulator or odd stream).
        try? fileManager.removeItem(at: outURL)
        var swArgs = [
            "-y",
            "-i", sourceURL.path,
            "-map", "0:v:0",
            "-map", "0:a:0?",
            "-c:v", "mpeg4",
            "-q:v", "3",
            "-pix_fmt", "yuv420p",
            "-c:a", "aac",
            "-b:a", "192k"
        ]
        swArgs.append(contentsOf: metadataArgs)
        swArgs.append(contentsOf: ["-movflags", "+faststart", outURL.path])

        let swResult = await runFFmpeg(
            arguments: swArgs,
            totalDuration: totalDuration,
            phase: .softwareTranscode,
            onProgress: onProgress
        )
        if swResult.success, await verifyPlayableOutput(at: outURL, fileManager: fileManager) {
            applyFileDate(creationDate, to: outURL, fileManager: fileManager)
            return outURL
        }

        try? fileManager.removeItem(at: outURL)
        let detail = swResult.errorTail ?? vtResult.errorTail ?? "未知 FFmpeg 错误"
        throw VideoTranscodeError.transcodeFailed(detail)
    }

    /// Generates a cached playable `.mp4` copy for in-app full-screen preview of non-Apple videos.
    static func preparePlayablePreviewURL(
        for sourceURL: URL,
        fileSize: Int64,
        fileManager: FileManager = .default,
        onProgress: (@Sendable (VideoTranscodeProgress) -> Void)? = nil
    ) async throws -> URL {
        if await isNativeApplePlayable(url: sourceURL) {
            return sourceURL
        }

        let cacheDir = fileManager.temporaryDirectory
            .appendingPathComponent("PhotoToFolderPreviewCache", isDirectory: true)
        try fileManager.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        let cacheKey = "\(sourceURL.lastPathComponent)_\(fileSize)"
        let safeKey = FilenameSanitizer.sanitizeFileName(
            "\(cacheKey).mp4",
            fallbackStem: "preview_\(abs(cacheKey.hashValue))",
            fallbackExtension: "mp4"
        )
        let cachedURL = cacheDir.appendingPathComponent(safeKey)

        if fileManager.fileExists(atPath: cachedURL.path),
           await verifyPlayableOutput(at: cachedURL, fileManager: fileManager) {
            try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: cachedURL.path)
            return cachedURL
        }

        guard let convertedURL = try await makeAppleCompatibleMP4IfNeeded(
            sourceURL: sourceURL,
            creationDate: nil,
            fileManager: fileManager,
            onProgress: onProgress
        ) else {
            return sourceURL
        }

        try? fileManager.removeItem(at: cachedURL)
        do {
            try fileManager.moveItem(at: convertedURL, to: cachedURL)
            prunePreviewCache(in: cacheDir, keepingURL: cachedURL, maxBytes: 512 * 1024 * 1024, fileManager: fileManager)
            return cachedURL
        } catch {
            return convertedURL
        }
    }

    static func previewCacheSizeBytes(fileManager: FileManager = .default) -> Int64 {
        let cacheDir = fileManager.temporaryDirectory
            .appendingPathComponent("PhotoToFolderPreviewCache", isDirectory: true)
        guard let urls = try? fileManager.contentsOfDirectory(
            at: cacheDir,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var total: Int64 = 0
        for url in urls {
            let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            if vals?.isRegularFile == true {
                total += Int64(vals?.fileSize ?? 0)
            }
        }
        return total
    }

    static func clearPreviewCache(fileManager: FileManager = .default) {
        let cacheDir = fileManager.temporaryDirectory
            .appendingPathComponent("PhotoToFolderPreviewCache", isDirectory: true)
        try? fileManager.removeItem(at: cacheDir)
    }

    private static func prunePreviewCache(
        in cacheDir: URL,
        keepingURL: URL,
        maxBytes: Int64,
        fileManager: FileManager
    ) {
        guard let urls = try? fileManager.contentsOfDirectory(
            at: cacheDir,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        struct Entry {
            let url: URL
            let size: Int64
            let modified: Date
        }

        var entries: [Entry] = []
        var totalBytes: Int64 = 0
        let keepPath = keepingURL.resolvingSymlinksInPath().path

        for url in urls {
            let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey])
            guard vals?.isRegularFile == true else { continue }
            let size = Int64(vals?.fileSize ?? 0)
            totalBytes += size
            if url.resolvingSymlinksInPath().path != keepPath {
                entries.append(Entry(url: url, size: size, modified: vals?.contentModificationDate ?? .distantPast))
            }
        }

        guard totalBytes > maxBytes else { return }
        entries.sort { $0.modified < $1.modified }
        for entry in entries {
            guard totalBytes > maxBytes else { break }
            if (try? fileManager.removeItem(at: entry.url)) != nil {
                totalBytes -= entry.size
            }
        }
    }

    /// Extracts a thumbnail frame + duration via FFmpeg/FFprobe for non-Apple video containers
    /// (MKV / WebM / AVI / FLV / WMV / TS / RMVB) where AVAssetImageGenerator fails.
    static func generateThumbnailAndDuration(
        for fileURL: URL,
        maxPixelSize: CGFloat,
        fileManager: FileManager = .default
    ) async -> (image: UIImage?, duration: TimeInterval?) {
        let probed = await probeVideoInfoAsync(at: fileURL)
        let duration = probed?.durationSeconds
        let seekSeconds = min(1.0, max(0.0, (duration ?? 0) * 0.1))

        let thumbDir = fileManager.temporaryDirectory
            .appendingPathComponent("PhotoToFolderFFThumb", isDirectory: true)
        try? fileManager.createDirectory(at: thumbDir, withIntermediateDirectories: true)
        let baseId = UUID().uuidString
        let jpgOutURL = thumbDir.appendingPathComponent("\(baseId).jpg")
        let pngOutURL = thumbDir.appendingPathComponent("\(baseId).png")
        let bmpOutURL = thumbDir.appendingPathComponent("\(baseId).bmp")
        defer {
            try? fileManager.removeItem(at: jpgOutURL)
            try? fileManager.removeItem(at: pngOutURL)
            try? fileManager.removeItem(at: bmpOutURL)
        }

        let maxDim = max(120, Int(maxPixelSize.rounded()))
        let scaleFilter = "scale='min(\(maxDim),iw)':'min(\(maxDim),ih)':force_original_aspect_ratio=decrease"
        let seekStr = String(format: "%.2f", seekSeconds)

        let args = [
            "-y",
            "-ss", seekStr,
            "-i", fileURL.path,
            "-frames:v", "1",
            "-vf", scaleFilter,
            "-strict", "-1",
            "-q:v", "4",
            jpgOutURL.path
        ]

        let result = await runFFmpeg(arguments: args)
        if result.success, let data = try? Data(contentsOf: jpgOutURL), let img = UIImage(data: data) {
            return (img, duration)
        }

        // Fallback 1: timestamp 0 using PNG (immune to MJPEG color-range restrictions and short-clip seek misses).
        let pngArgs = [
            "-y",
            "-i", fileURL.path,
            "-frames:v", "1",
            "-vf", scaleFilter,
            pngOutURL.path
        ]
        let pngResult = await runFFmpeg(arguments: pngArgs)
        if pngResult.success, let data = try? Data(contentsOf: pngOutURL), let img = UIImage(data: data) {
            return (img, duration)
        }

        // Fallback 2: unfiltered BMP frame at timestamp 0 (zero filter / encoder dependency).
        let bmpArgs = [
            "-y",
            "-i", fileURL.path,
            "-frames:v", "1",
            bmpOutURL.path
        ]
        let bmpResult = await runFFmpeg(arguments: bmpArgs)
        if bmpResult.success, let data = try? Data(contentsOf: bmpOutURL), let img = UIImage(data: data) {
            return (img, duration)
        }

        lastThumbnailDiagnosticsLock.lock()
        _lastThumbnailDiagnostics = "jpg=\(result.errorTail ?? "ok-nodata") | png=\(pngResult.errorTail ?? "ok-nodata") | bmp=\(bmpResult.errorTail ?? "ok-nodata")"
        lastThumbnailDiagnosticsLock.unlock()

        return (nil, duration)
    }

    private static let lastThumbnailDiagnosticsLock = NSLock()
    private static var _lastThumbnailDiagnostics: String?
    private static var _lastProbeDiagnostics: String?

    internal static var lastThumbnailDiagnostics: String? {
        lastThumbnailDiagnosticsLock.lock()
        defer { lastThumbnailDiagnosticsLock.unlock() }
        return _lastThumbnailDiagnostics
    }

    internal static var lastProbeDiagnostics: String? {
        lastThumbnailDiagnosticsLock.lock()
        defer { lastThumbnailDiagnosticsLock.unlock() }
        return _lastProbeDiagnostics
    }

    private static func setLastProbeDiagnostics(_ value: String) {
        lastThumbnailDiagnosticsLock.lock()
        _lastProbeDiagnostics = value
        lastThumbnailDiagnosticsLock.unlock()
    }

    internal static func debugInspectFFmpegState(for url: URL, format: String) async -> String {
        await ffmpegGate.withPermit {
            await Task.detached(priority: .userInitiated) {
                let history = FFmpegKitConfig.getSessions().suffix(4).map { session in
                    "[\(session.getSessionId()) rc=\(session.getReturnCode()?.getValue() ?? -1) cmd=\(session.getCommand().prefix(160)) log=\(session.getAllLogsAsString().suffix(200))]"
                }.joined(separator: " ; ")
                let autoProbe = FFmpegKit.executeWithArguments(["-hide_banner", "-v", "debug", "-i", url.path])
                let forcedProbe = FFmpegKit.executeWithArguments(["-hide_banner", "-v", "debug", "-f", format, "-i", url.path])
                let exists = FileManager.default.fileExists(atPath: url.path)
                let size = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? -1
                return [
                    "file(exists=\(exists),size=\(size))",
                    "history=\(history)",
                    "auto(rc=\(autoProbe.getReturnCode()?.getValue() ?? -1),log=\(autoProbe.getAllLogsAsString().suffix(1200)))",
                    "forced-\(format)(rc=\(forcedProbe.getReturnCode()?.getValue() ?? -1),log=\(forcedProbe.getAllLogsAsString().suffix(1200)))"
                ].joined(separator: "\n")
            }.value
        }
    }

    internal static func runCustomCommand(arguments: [String]) async -> Bool {
        await runFFmpeg(arguments: arguments).success
    }

    internal static func executeFFmpegWithProgress(
        arguments: [String],
        totalDuration: TimeInterval?,
        phase: VideoTranscodePhase,
        onProgress: (@Sendable (VideoTranscodeProgress) -> Void)?
    ) async -> (success: Bool, errorTail: String?) {
        await runFFmpeg(
            arguments: arguments,
            totalDuration: totalDuration,
            phase: phase,
            onProgress: onProgress
        )
    }

    static func cancelActiveTranscode() {
        FFmpegKit.cancel()
    }

    /// Downloads an HLS (`.m3u8`) adaptive video stream directly into a local Apple-playable `.mp4`
    /// using built-in FFmpeg (preferring lossless `-c copy` remux, falling back to VideoToolbox H.264).
    static func downloadHLSToMP4(
        m3u8URL: URL,
        referer: String? = nil,
        cookie: String? = nil,
        userAgent: String? = nil,
        preferredFileName: String? = nil,
        fileManager: FileManager = .default,
        onProgress: (@Sendable (VideoTranscodeProgress) -> Void)? = nil
    ) async throws -> URL {
        let stagingDir = fileManager.temporaryDirectory
            .appendingPathComponent("PhotoToFolderDownloads", isDirectory: true)
        try fileManager.createDirectory(at: stagingDir, withIntermediateDirectories: true)

        let rawStem = ((preferredFileName ?? m3u8URL.lastPathComponent) as NSString).deletingPathExtension
        let safeFileName = FilenameSanitizer.sanitizeFileName(
            "\(rawStem.isEmpty ? "hls_video" : rawStem).mp4",
            fallbackStem: "hls_video",
            fallbackExtension: "mp4"
        )
        let outURL = stagingDir.appendingPathComponent("\(UUID().uuidString)_\(safeFileName)")

        let ua = (userAgent?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? userAgent!.trimmingCharacters(in: .whitespacesAndNewlines)
            : "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

        var headerLines: [String] = []
        if let referer = referer?.trimmingCharacters(in: .whitespacesAndNewlines), !referer.isEmpty {
            headerLines.append("Referer: \(referer)")
            if let refURL = URL(string: referer), let scheme = refURL.scheme, let host = refURL.host {
                headerLines.append("Origin: \(scheme)://\(host)")
            }
        }
        if let cookie = cookie?.trimmingCharacters(in: .whitespacesAndNewlines), !cookie.isEmpty {
            headerLines.append("Cookie: \(cookie)")
        }

        var inputPrefix: [String] = ["-y", "-user_agent", ua]
        if !headerLines.isEmpty {
            inputPrefix.append(contentsOf: ["-headers", headerLines.joined(separator: "\r\n") + "\r\n"])
        }
        inputPrefix.append(contentsOf: [
            "-allowed_extensions", "ALL",
            "-protocol_whitelist", "file,http,https,tcp,tls,crypto",
            "-i", m3u8URL.absoluteString
        ])

        // Tier 1: Fast lossless HLS remux (-c copy -bsf:a aac_adtstoasc)
        var copyArgs = inputPrefix
        copyArgs.append(contentsOf: [
            "-c", "copy",
            "-bsf:a", "aac_adtstoasc",
            "-movflags", "+faststart",
            outURL.path
        ])
        if await runFFmpegAndVerifyPlayable(
            arguments: copyArgs,
            outputURL: outURL,
            fileManager: fileManager,
            totalDuration: nil,
            phase: .hlsDownload,
            onProgress: onProgress
        ) {
            return outURL
        }

        // Tier 2: Re-encode with VideoToolbox H.264 + AAC if copy failed or produced non-playable output
        try? fileManager.removeItem(at: outURL)
        var vtArgs = inputPrefix
        vtArgs.append(contentsOf: [
            "-c:v", "h264_videotoolbox",
            "-q:v", "65",
            "-pix_fmt", "yuv420p",
            "-c:a", "aac",
            "-b:a", "192k",
            "-movflags", "+faststart",
            outURL.path
        ])
        let vtRes = await runFFmpeg(
            arguments: vtArgs,
            totalDuration: nil,
            phase: .hardwareTranscode,
            onProgress: onProgress
        )
        if vtRes.success, await verifyPlayableOutput(at: outURL, fileManager: fileManager) {
            return outURL
        }

        try? fileManager.removeItem(at: outURL)
        throw VideoTranscodeError.transcodeFailed(vtRes.errorTail ?? "HLS (.m3u8) 拉流失败")
    }

    // MARK: - Internal Helpers

    private static func creationDateMetadataArgs(_ date: Date?) -> [String] {
        guard let date else { return [] }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return ["-metadata", "creation_time=\(formatter.string(from: date))"]
    }

    private static func applyFileDate(_ date: Date?, to url: URL, fileManager: FileManager) {
        guard let date else { return }
        try? fileManager.setAttributes([.creationDate: date, .modificationDate: date], ofItemAtPath: url.path)
    }

    private static func runFFmpegAndVerifyPlayable(
        arguments: [String],
        outputURL: URL,
        fileManager: FileManager,
        totalDuration: TimeInterval? = nil,
        phase: VideoTranscodePhase = .losslessRemux,
        onProgress: (@Sendable (VideoTranscodeProgress) -> Void)? = nil
    ) async -> Bool {
        let res = await runFFmpeg(
            arguments: arguments,
            totalDuration: totalDuration,
            phase: phase,
            onProgress: onProgress
        )
        guard res.success else {
            try? fileManager.removeItem(at: outputURL)
            return false
        }
        let playable = await verifyPlayableOutput(at: outputURL, fileManager: fileManager)
        if !playable {
            try? fileManager.removeItem(at: outputURL)
        }
        return playable
    }

    private static func verifyPlayableOutput(at url: URL, fileManager: FileManager) async -> Bool {
        guard let attrs = try? fileManager.attributesOfItem(atPath: url.path),
              let size = (attrs[.size] as? NSNumber)?.int64Value,
              size > 0 else {
            return false
        }
        return await isNativeApplePlayable(url: url)
    }

    private static let ffmpegGate = FFmpegSerialGate()

    private static func runFFmpeg(
        arguments: [String],
        totalDuration: TimeInterval? = nil,
        phase: VideoTranscodePhase? = nil,
        onProgress: (@Sendable (VideoTranscodeProgress) -> Void)? = nil
    ) async -> (success: Bool, errorTail: String?) {
        await ffmpegGate.withPermit {
            await Task.detached(priority: .userInitiated) {
                if let phase, let onProgress {
                    onProgress(VideoTranscodeProgress(
                        phase: phase,
                        fraction: 0,
                        processedSeconds: 0,
                        totalSeconds: totalDuration,
                        speed: nil
                    ))
                }

                let throttle = ProgressThrottleBox(minIntervalSeconds: 0.12)
                let statsCallback: StatisticsCallback? = {
                    guard let phase, let onProgress else { return nil }
                    return { stats in
                        guard throttle.shouldEmit() else { return }
                        let timeMs = stats.getTime()
                        let processedSec: TimeInterval? = (timeMs.isFinite && timeMs > 0) ? (timeMs / 1000.0) : nil
                        let fraction: Double? = {
                            guard let processedSec, let totalDuration, totalDuration > 0 else { return nil }
                            return min(0.99, max(0.0, processedSec / totalDuration))
                        }()
                        let rawSpeed = stats.getSpeed()
                        let speed: Double? = (rawSpeed.isFinite && rawSpeed > 0.05) ? rawSpeed : nil
                        onProgress(VideoTranscodeProgress(
                            phase: phase,
                            fraction: fraction,
                            processedSeconds: processedSec,
                            totalSeconds: totalDuration,
                            speed: speed
                        ))
                    }
                }()

                let session = FFmpegSession.create(
                    arguments,
                    withCompleteCallback: nil,
                    withLogCallback: nil,
                    withStatisticsCallback: statsCallback
                )
                FFmpegKitConfig.ffmpegExecute(session)

                let rc = session.getReturnCode()
                if ReturnCode.isSuccess(rc) {
                    if let phase, let onProgress {
                        onProgress(VideoTranscodeProgress(
                            phase: phase,
                            fraction: 1.0,
                            processedSeconds: totalDuration,
                            totalSeconds: totalDuration,
                            speed: nil
                        ))
                    }
                    return (true, nil)
                }
                let rawLogs = session.getAllLogsAsString()
                let lastLine = rawLogs
                    .components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .last { !$0.isEmpty }
                return (false, lastLine ?? "退出码 \(rc?.getValue() ?? -1)")
            }.value
        }
    }
}

private final class ProgressThrottleBox: @unchecked Sendable {
    private let lock = NSLock()
    private let minIntervalSeconds: TimeInterval
    private var lastEmitUptime: TimeInterval = 0

    init(minIntervalSeconds: TimeInterval) {
        self.minIntervalSeconds = minIntervalSeconds
    }

    func shouldEmit() -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        defer { lock.unlock() }
        if now - lastEmitUptime >= minIntervalSeconds {
            lastEmitUptime = now
            return true
        }
        return false
    }
}

/// Serializes FFmpeg/FFprobe C-runtime invocations to prevent memory spikes and global-state contention
/// when browsing folders containing many non-Apple videos.
private actor FFmpegSerialGate {
    private var isBusy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func withPermit<T: Sendable>(_ operation: () async -> T) async -> T {
        await acquire()
        defer { release() }
        return await operation()
    }

    private func acquire() async {
        if !isBusy {
            isBusy = true
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    private func release() {
        if let next = waiters.first {
            waiters.removeFirst()
            next.resume()
        } else {
            isBusy = false
        }
    }
}
