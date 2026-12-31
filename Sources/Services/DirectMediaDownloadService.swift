import Foundation
import Photos

enum DirectDownloadError: LocalizedError {
    case invalidHTTPStatus(Int)
    case rateLimited
    case htmlResponseInsteadOfMedia
    case suspectedFakeOrPhishingLink(String)
    case missingDestinationFolder
    case folderAccessDenied
    case invalidMotionVideo
    case emptyDownloadedFile
    case cancelled

    var errorDescription: String? {
        switch self {
        case .invalidHTTPStatus(let code):
            return "服务器返回 HTTP \(code)，链接可能已失效、受防盗链限制或需要登录。"
        case .rateLimited:
            return "下载触发限流（HTTP 429），请稍后重试或切换网络节点。"
        case .htmlResponseInsteadOfMedia:
            return "该链接返回的是网页（HTML）且未自动嗅探到视频流（可能受人机验证或登录保护），可点「浏览器」在内置浏览器中打开提取。"
        case .suspectedFakeOrPhishingLink(let reason):
            return "⚠️ 疑似虚假/钓鱼视频链接（已自动拦截）：\(reason)"
        case .missingDestinationFolder:
            return "请先选择一个用于保存下载文件的目标文件夹。"
        case .folderAccessDenied:
            return "无法写入所选保存文件夹，请重新选择目录。"
        case .invalidMotionVideo:
            return "没有获取到实况动态视频，请重新提取。"
        case .emptyDownloadedFile:
            return "下载到的文件为空（0 字节）。"
        case .cancelled:
            return "下载已取消。"
        }
    }
}

final class DownloadControlHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var activeTask: URLSessionDownloadTask?
    private var activeFFmpeg = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        let taskToCancel: URLSessionDownloadTask?
        let shouldCancelFFmpeg: Bool
        lock.lock()
        cancelled = true
        taskToCancel = activeTask
        shouldCancelFFmpeg = activeFFmpeg
        lock.unlock()
        taskToCancel?.cancel()
        if shouldCancelFFmpeg {
            VideoTranscoderService.cancelActiveTranscode()
        }
    }

    func setActiveTask(_ task: URLSessionDownloadTask?) {
        let shouldCancelNow: Bool
        lock.lock()
        activeTask = task
        shouldCancelNow = (task != nil && cancelled)
        lock.unlock()
        if shouldCancelNow {
            task?.cancel()
        }
    }

    func setActiveFFmpeg(_ running: Bool) {
        let shouldCancelNow: Bool
        lock.lock()
        activeFFmpeg = running
        shouldCancelNow = (running && cancelled)
        lock.unlock()
        if shouldCancelNow {
            VideoTranscoderService.cancelActiveTranscode()
        }
    }
}

struct DirectDownloadResult: Equatable {
    let fileName: String
    let fileSize: Int64
    let isVideo: Bool
    let destinationSummary: String
}

final class DirectMediaDownloadService: @unchecked Sendable {
    private static let sharedFolderSaveLock = NSLock()
    private static let sharedAlbumGate = PhotosAlbumCreationGate()
    private let fileManager: FileManager

    init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    // MARK: - Fallback & Retry Classification Helpers (pure static for unit testing)

    static func fallbackImageURLIfOrigFailed(_ url: URL) -> URL? {
        guard url.host?.lowercased() == "pbs.twimg.com",
              var comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              var items = comps.queryItems,
              let idx = items.firstIndex(where: { $0.name.lowercased() == "name" && $0.value?.lowercased() == "orig" }) else {
            return nil
        }
        items[idx] = URLQueryItem(name: "name", value: "large")
        comps.queryItems = items
        return comps.url
    }

    static func defaultRefererFor403Retry(url: URL) -> String? {
        guard let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        if let site = ArtworkLink.mediaSite(url) { return site.defaultReferer }
        if host.hasSuffix("twimg.com") || host.hasSuffix("twitter.com") || host.hasSuffix("x.com") {
            return "https://x.com/"
        }
        if host.hasSuffix("xhscdn.com") || host.hasSuffix("xiaohongshu.com") {
            return "https://www.xiaohongshu.com/"
        }
        if host.hasSuffix("douyinpic.com") || host.hasSuffix("douyinvod.com")
            || host.hasSuffix("byteimg.com") || host.hasSuffix("bytedance.com")
            || host.hasSuffix("snssdk.com") || host.hasSuffix("iesdouyin.com") {
            return "https://www.douyin.com/"
        }
        let scheme = url.scheme ?? "https"
        return "\(scheme)://\(host)/"
    }

    static func isRetryableError(_ error: Error) -> Bool {
        if let dlErr = error as? DirectDownloadError {
            switch dlErr {
            case .rateLimited:
                return true
            case .invalidHTTPStatus(let code):
                return code == 429 || code == 500 || code == 502 || code == 503 || code == 504
            case .htmlResponseInsteadOfMedia, .suspectedFakeOrPhishingLink, .missingDestinationFolder, .folderAccessDenied, .emptyDownloadedFile, .invalidMotionVideo, .cancelled:
                return false
            }
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            let retryableCodes: Set<Int> = [
                NSURLErrorTimedOut,
                NSURLErrorNetworkConnectionLost,
                NSURLErrorCannotConnectToHost,
                NSURLErrorDNSLookupFailed,
                NSURLErrorNotConnectedToInternet,
                NSURLErrorCannotFindHost,
                NSURLErrorResourceUnavailable
            ]
            return retryableCodes.contains(nsError.code)
        }
        return false
    }

    /// Resolves the platform subfolder name when auto-organizing downloads.
    /// Returns nil when the platform is unknown or when the chosen root folder is already named after the same platform.
    static func resolvePlatformSubfolderName(
        mediaURL: URL,
        sourcePageURL: URL?,
        platform: SupportedWebPlatform?,
        rootFolderName: String?
    ) -> String? {
        let detected: SupportedWebPlatform? = {
            if let platform { return platform }
            if let sourcePageURL, let p = DirectLinkParser.detectPlatform(for: sourcePageURL) {
                return p
            }
            if let p = DirectLinkParser.detectPlatform(for: mediaURL) {
                return p
            }
            if let site = ArtworkLink.mediaSite(mediaURL) { return site }
            guard let host = mediaURL.host?.lowercased() else { return nil }
            if host.hasSuffix("twimg.com") || host.hasSuffix("twitter.com") || host.hasSuffix("x.com") {
                return .x
            }
            if host.hasSuffix("xhscdn.com") || host.hasSuffix("xiaohongshu.com")
                || host.hasSuffix("xhslink.com") || host.hasSuffix("xhslink.cn") {
                return .xiaohongshu
            }
            if host.hasSuffix("douyinpic.com") || host.hasSuffix("douyinvod.com")
                || host.hasSuffix("douyin.com") || host.hasSuffix("iesdouyin.com")
                || host.hasSuffix("byteimg.com") || host.hasSuffix("snssdk.com") {
                return .douyin
            }
            return nil
        }()

        guard let folderName = detected?.shortName else { return nil }
        if let root = rootFolderName?.trimmingCharacters(in: .whitespacesAndNewlines),
           root.caseInsensitiveCompare(folderName) == .orderedSame {
            return nil
        }
        return folderName
    }

    // MARK: - Download & Save

    func downloadAndSave(
        url: URL,
        fallbackURL: URL? = nil,
        pairedVideoURL: URL? = nil,
        requiresMotionVideo: Bool = false,
        sourcePageURL: URL? = nil,
        platform: SupportedWebPlatform? = nil,
        preferredFileName: String? = nil,
        preferredCreationDate: Date? = nil,
        overrideReferer: String? = nil,
        overrideCookie: String? = nil,
        options: DownloadOptions,
        destinationFolderURL: URL?,
        control: DownloadControlHandle,
        onProgress: @escaping @Sendable (Double, Int64, Int64, Double) -> Void,
        onSaving: @escaping @Sendable () -> Void
    ) async throws -> DirectDownloadResult {
        if control.isCancelled {
            throw DirectDownloadError.cancelled
        }

        if (options.saveTarget == .folder || options.saveTarget == .both), destinationFolderURL == nil {
            throw DirectDownloadError.missingDestinationFolder
        }

        var effectiveOptions = options
        if let overrideReferer, !overrideReferer.isEmpty,
           effectiveOptions.customReferer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            effectiveOptions.customReferer = overrideReferer
        }
        if let overrideCookie, !overrideCookie.isEmpty,
           effectiveOptions.customCookie.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            effectiveOptions.customCookie = overrideCookie
        }

        let staged = try await downloadWithResilience(
            url: url,
            fallbackURL: fallbackURL,
            preferredFileName: preferredFileName,
            options: effectiveOptions,
            control: control,
            onProgress: onProgress
        )

        defer {
            try? fileManager.removeItem(at: staged.stagedURL)
        }

        if requiresMotionVideo && !staged.isVideo { throw DirectDownloadError.invalidMotionVideo }
        var stagedPairedVideo: StagedDownload?
        if let pairedVideoURL {
            if control.isCancelled {
                throw DirectDownloadError.cancelled
            }
            let stem = (staged.fileName as NSString).deletingPathExtension
            let pairedExt = pairedVideoURL.pathExtension.lowercased() == "mov" ? "mov" : "mp4"
            stagedPairedVideo = try await downloadWithResilience(
                url: pairedVideoURL,
                preferredFileName: "\(stem).\(pairedExt)",
                options: effectiveOptions,
                control: control,
                onProgress: onProgress
            )
        }
        defer {
            if let videoURL = stagedPairedVideo?.stagedURL {
                try? fileManager.removeItem(at: videoURL)
            }
        }

        if control.isCancelled {
            throw DirectDownloadError.cancelled
        }

        onSaving()

        // Resolve best creation date: embedded EXIF/video date -> post publish date -> download time.
        let embeddedDate: Date?
        if staged.isVideo {
            embeddedDate = await LivePhotoAssembler.extractEmbeddedVideoCreationDate(from: staged.stagedURL)
        } else {
            embeddedDate = LivePhotoAssembler.extractEmbeddedImageCreationDate(from: staged.stagedURL)
        }
        let resolvedCreationDate = embeddedDate ?? preferredCreationDate ?? Date()

        // Preserve artwork bytes and avoid decoding very large illustrations just to re-encode as PNG.
        let convertedPNGURL: URL?
        if !staged.isVideo && stagedPairedVideo == nil && platform?.isArtworkSite != true && ArtworkLink.mediaSite(url) == nil {
            convertedPNGURL = try? LivePhotoAssembler.convertStillImageToPNGIfNeeded(
                sourceURL: staged.stagedURL,
                fallbackCreationDate: resolvedCreationDate,
                fileManager: fileManager
            )
        } else {
            convertedPNGURL = nil
        }
        defer {
            if let convertedPNGURL {
                try? fileManager.removeItem(at: convertedPNGURL)
            }
        }

        let finalPrimaryURL = convertedPNGURL ?? staged.stagedURL
        let finalPrimaryFileName: String = {
            guard convertedPNGURL != nil else { return staged.fileName }
            let stem = (staged.fileName as NSString).deletingPathExtension
            return "\(stem).png"
        }()
        let finalPrimarySize: Int64 = {
            guard let convertedPNGURL,
                  let attrs = try? fileManager.attributesOfItem(atPath: convertedPNGURL.path),
                  let size = (attrs[.size] as? NSNumber)?.int64Value,
                  size > 0 else {
                return staged.fileSize
            }
            return size
        }()

        var savedLocations: [String] = []
        let totalSavedSize = finalPrimarySize + (stagedPairedVideo?.fileSize ?? 0)

        if options.saveTarget == .photosAlbum || options.saveTarget == .both {
            let albumName = options.targetAlbumName.trimmingCharacters(in: .whitespacesAndNewlines)
            if let paired = stagedPairedVideo {
                try await saveLivePhotoToPhotos(
                    stillImageURL: staged.stagedURL,
                    pairedVideoURL: paired.stagedURL,
                    baseFileName: staged.fileName,
                    creationDate: resolvedCreationDate,
                    albumName: albumName.isEmpty ? nil : albumName
                )
                savedLocations.append(albumName.isEmpty ? "相册（原生实况）" : "相册「\(albumName)」(实况)")
            } else {
                try await saveToPhotos(
                    stagedURL: finalPrimaryURL,
                    fileName: finalPrimaryFileName,
                    isVideo: staged.isVideo,
                    creationDate: resolvedCreationDate,
                    albumName: albumName.isEmpty ? nil : albumName
                )
                savedLocations.append(albumName.isEmpty ? "相册（最近项目）" : "相册「\(albumName)」")
            }
        }

        if options.saveTarget == .folder || options.saveTarget == .both {
            guard let folderURL = destinationFolderURL else {
                throw DirectDownloadError.missingDestinationFolder
            }
            let platformSubfolder: String? = options.organizeByPlatformSubfolder
                ? Self.resolvePlatformSubfolderName(
                    mediaURL: url,
                    sourcePageURL: sourcePageURL,
                    platform: platform,
                    rootFolderName: folderURL.lastPathComponent
                )
                : nil
            let folderLabel = platformSubfolder.map { "\(folderURL.lastPathComponent)/\($0)" } ?? folderURL.lastPathComponent

            let savedFileName = try saveToFolder(
                stagedURL: finalPrimaryURL,
                preferredFileName: finalPrimaryFileName,
                subfolderName: platformSubfolder,
                creationDate: resolvedCreationDate,
                folderURL: folderURL
            )
            if let paired = stagedPairedVideo {
                let stem = (savedFileName as NSString).deletingPathExtension
                _ = try saveToFolder(
                    stagedURL: paired.stagedURL,
                    preferredFileName: "\(stem).mov",
                    subfolderName: platformSubfolder,
                    creationDate: resolvedCreationDate,
                    folderURL: folderURL
                )
                savedLocations.append("文件夹「\(folderLabel)/\(savedFileName) + .mov」")
            } else {
                savedLocations.append("文件夹「\(folderLabel)/\(savedFileName)」")
            }
        }

        return DirectDownloadResult(
            fileName: finalPrimaryFileName,
            fileSize: totalSavedSize,
            isVideo: staged.isVideo,
            destinationSummary: savedLocations.joined(separator: " + ")
        )
    }

    static func mediaRequest(url: URL, referer: String?, timeout: TimeInterval) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1",
            forHTTPHeaderField: "User-Agent"
        )
        request.setValue(referer, forHTTPHeaderField: "Referer")
        return request
    }

    func buildRequest(
        url: URL,
        options: DownloadOptions,
        overrideReferer: String?,
        overrideCookie: String? = nil,
        suppressReferer: Bool = false
    ) -> URLRequest {
        // The four image CDNs do not require account cookies or unrelated saved header overrides.
        let site = ArtworkLink.mediaSite(url)
        var request = Self.mediaRequest(url: url, referer: suppressReferer ? nil : site?.defaultReferer, timeout: 45)
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.setValue("zh-CN,zh-Hans;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")

        if site != nil { return request }

        if !suppressReferer {
            let customRef = options.customReferer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !customRef.isEmpty {
                request.setValue(customRef, forHTTPHeaderField: "Referer")
            } else if let overrideReferer, !overrideReferer.isEmpty {
                request.setValue(overrideReferer, forHTTPHeaderField: "Referer")
            }
        }

        let customCookie = options.customCookie.trimmingCharacters(in: .whitespacesAndNewlines)
        if !customCookie.isEmpty {
            request.setValue(customCookie, forHTTPHeaderField: "Cookie")
        } else if let overrideCookie, !overrideCookie.isEmpty {
            request.setValue(overrideCookie, forHTTPHeaderField: "Cookie")
        }
        return request
    }

    /// Performs streaming download with:
    /// - Automatic multi-hop HTML/JS/iframe/meta-refresh unwrapping (up to 3 hops + cycle guard)
    /// - Automatic magic-byte sniffing (HTML in text/plain, `#EXTM3U` HLS, MP4/MKV/WebM/FLV/AVI/TS)
    /// - Built-in FFmpeg HLS (`.m3u8`) direct stream download & MP4 remux
    /// - Passive headless WKWebView JS sniffer fallback when static HTML contains no video URL
    /// - Multi-stage 403 Referer fallback, pbs.twimg.com orig->large downgrade, and resumeData retries
    private func downloadWithResilience(
        url: URL,
        fallbackURL: URL? = nil,
        preferredFileName: String?,
        options: DownloadOptions,
        control: DownloadControlHandle,
        onProgress: @escaping @Sendable (Double, Int64, Int64, Double) -> Void
    ) async throws -> StagedDownload {
        var currentURL = url
        var overrideReferer: String?
        var overrideCookie: String?
        var suppressReferer = false
        var refererRetryStage = 0
        var triedOrigDowngrade = false
        var triedExplicitFallback = false
        var htmlExtractionDepth = 0
        let maxHTMLHops = 3
        var triedHeadlessSniff = false
        var visitedURLs: Set<String> = [url.absoluteString]
        var pendingResumeData: Data?
        var retryAttempt = 0
        let maxNetworkRetries = 2

        while true {
            if control.isCancelled {
                throw DirectDownloadError.cancelled
            }

            // Pre-flight fake/phishing video link check before making network requests.
            let urlAssessment = FakeVideoLinkDetector.assessURL(currentURL)
            if urlAssessment.isHighConfidenceFake, let reason = urlAssessment.reason {
                throw DirectDownloadError.suspectedFakeOrPhishingLink(reason)
            }

            if DirectLinkParser.isHLSURL(currentURL) {
                return try await downloadHLSWithFFmpeg(
                    m3u8URL: currentURL,
                    preferredFileName: preferredFileName,
                    referer: suppressReferer ? nil : (overrideReferer ?? options.customReferer),
                    cookie: overrideCookie ?? options.customCookie,
                    control: control,
                    onProgress: onProgress
                )
            }

            let request = buildRequest(
                url: currentURL,
                options: options,
                overrideReferer: overrideReferer,
                overrideCookie: overrideCookie,
                suppressReferer: suppressReferer
            )
            do {
                return try await performStreamingDownload(
                    request: request,
                    resumeData: pendingResumeData,
                    originalURL: currentURL,
                    preferredFileName: preferredFileName,
                    control: control,
                    onProgress: onProgress
                )
            } catch let attemptFailure as DownloadAttemptFailure {
                if control.isCancelled {
                    throw DirectDownloadError.cancelled
                }

                let underlying = attemptFailure.error

                // Fallback 0a: HLS playlist detected via Content-Type or #EXTM3U magic header.
                if let hlsRedirect = underlying as? HLSMediaRedirectError {
                    let hlsReferer = suppressReferer ? nil : (overrideReferer ?? hlsRedirect.refererPageURL.absoluteString)
                    return try await downloadHLSWithFFmpeg(
                        m3u8URL: hlsRedirect.m3u8URL,
                        preferredFileName: preferredFileName,
                        referer: hlsReferer,
                        cookie: overrideCookie ?? options.customCookie,
                        control: control,
                        onProgress: onProgress
                    )
                }

                // Fallback 0b: HTML/JS/iframe/meta-refresh video wrapper (up to 3 hops with cycle protection).
                if let htmlRedirect = underlying as? HTMLMediaRedirectError {
                    let nextURL = htmlRedirect.target.url
                    let nextReferer = htmlRedirect.refererPageURL.absoluteString
                    if case .hlsStream(let m3u8URL) = htmlRedirect.target {
                        return try await downloadHLSWithFFmpeg(
                            m3u8URL: m3u8URL,
                            preferredFileName: preferredFileName,
                            referer: options.customReferer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? nextReferer
                                : options.customReferer,
                            cookie: overrideCookie ?? options.customCookie,
                            control: control,
                            onProgress: onProgress
                        )
                    }
                    if htmlExtractionDepth < maxHTMLHops && !visitedURLs.contains(nextURL.absoluteString) {
                        htmlExtractionDepth += 1
                        visitedURLs.insert(nextURL.absoluteString)
                        currentURL = nextURL
                        if options.customReferer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            overrideReferer = nextReferer
                            suppressReferer = false
                        }
                        pendingResumeData = nil
                        continue
                    }
                }

                // Fallback 0c: Static HTML had no video URL -> run passive headless WKWebView JS sniffer once.
                if case DirectDownloadError.htmlResponseInsteadOfMedia = underlying,
                   !triedHeadlessSniff {
                    triedHeadlessSniff = true
                    if let sniffed = await WebPageVideoSnifferService.sniffVideo(at: currentURL) {
                        if !visitedURLs.contains(sniffed.mediaURL.absoluteString) {
                            visitedURLs.insert(sniffed.mediaURL.absoluteString)
                            currentURL = sniffed.mediaURL
                            if options.customReferer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                overrideReferer = sniffed.refererURL.absoluteString
                                suppressReferer = false
                            }
                            if options.customCookie.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                               let cookie = sniffed.cookieHeader, !cookie.isEmpty {
                                overrideCookie = cookie
                            }
                            pendingResumeData = nil
                            continue
                        }
                    }
                }

                // Fallback 1: 403 Forbidden -> try default origin Referer, then retry without Referer.
                if case DirectDownloadError.invalidHTTPStatus(403) = underlying,
                   options.customReferer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    if refererRetryStage == 0, let autoReferer = Self.defaultRefererFor403Retry(url: currentURL),
                       autoReferer != overrideReferer {
                        refererRetryStage = 1
                        overrideReferer = autoReferer
                        suppressReferer = false
                        pendingResumeData = nil
                        continue
                    } else if refererRetryStage < 2, overrideReferer != nil {
                        refererRetryStage = 2
                        overrideReferer = nil
                        suppressReferer = true
                        pendingResumeData = nil
                        continue
                    }
                }

                // Fallback 2: pbs.twimg.com name=orig returned 400/404 -> downgrade to name=large once.
                if case DirectDownloadError.invalidHTTPStatus(let code) = underlying,
                   (code == 400 || code == 404),
                   !triedOrigDowngrade,
                   let downgraded = Self.fallbackImageURLIfOrigFailed(currentURL) {
                    triedOrigDowngrade = true
                    currentURL = downgraded
                    pendingResumeData = nil
                    continue
                }

                // Fallback 2b: explicit secondary URL (e.g. XHS lossless ci.xiaohongshu.com -> signed xhscdn.com).
                let shouldTryExplicitFallback: Bool = {
                    switch underlying {
                    case DirectDownloadError.invalidHTTPStatus(let code):
                        return code == 400 || code == 403 || code == 404
                    case DirectDownloadError.htmlResponseInsteadOfMedia, DirectDownloadError.emptyDownloadedFile:
                        return true
                    default:
                        return false
                    }
                }()
                if shouldTryExplicitFallback,
                   !triedExplicitFallback,
                   let fallbackURL,
                   fallbackURL != currentURL {
                    triedExplicitFallback = true
                    currentURL = fallbackURL
                    pendingResumeData = nil
                    continue
                }

                // Fallback 3: transient network drop / 429 / 5xx -> resume with resumeData and exponential backoff.
                if Self.isRetryableError(underlying), retryAttempt < maxNetworkRetries {
                    retryAttempt += 1
                    pendingResumeData = attemptFailure.resumeData
                    let delaySeconds = retryAttempt == 1 ? 1.0 : 2.5
                    try? await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
                    continue
                }

                throw underlying
            }
        }
    }

    // MARK: - Streaming Download

    private struct StagedDownload {
        let stagedURL: URL
        let fileName: String
        let fileSize: Int64
        let isVideo: Bool
    }

    private struct DownloadAttemptFailure: Error {
        let error: Error
        let resumeData: Data?
    }

    private struct HTMLMediaRedirectError: Error {
        let target: DirectLinkParser.ExtractedHTMLTarget
        let refererPageURL: URL
    }

    private struct HLSMediaRedirectError: Error {
        let m3u8URL: URL
        let refererPageURL: URL
    }

    private func downloadHLSWithFFmpeg(
        m3u8URL: URL,
        preferredFileName: String?,
        referer: String?,
        cookie: String?,
        control: DownloadControlHandle,
        onProgress: @escaping @Sendable (Double, Int64, Int64, Double) -> Void
    ) async throws -> StagedDownload {
        control.setActiveFFmpeg(true)
        defer { control.setActiveFFmpeg(false) }

        let outURL = try await VideoTranscoderService.downloadHLSToMP4(
            m3u8URL: m3u8URL,
            referer: referer,
            cookie: cookie,
            preferredFileName: preferredFileName,
            fileManager: fileManager,
            onProgress: { tp in
                onProgress(tp.fraction ?? 0.0, 0, 0, 0)
            }
        )
        if control.isCancelled {
            try? fileManager.removeItem(at: outURL)
            throw DirectDownloadError.cancelled
        }
        let attrs = try? fileManager.attributesOfItem(atPath: outURL.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 0 else {
            try? fileManager.removeItem(at: outURL)
            throw DirectDownloadError.emptyDownloadedFile
        }
        onProgress(1.0, size, size, 0)

        let rawStem = ((preferredFileName ?? m3u8URL.lastPathComponent) as NSString).deletingPathExtension
        let finalName = FilenameSanitizer.sanitizeFileName(
            "\(rawStem.isEmpty ? "video_\(Int(Date().timeIntervalSince1970))" : rawStem).mp4",
            fallbackStem: "video_\(Int(Date().timeIntervalSince1970))",
            fallbackExtension: "mp4"
        )
        return StagedDownload(
            stagedURL: outURL,
            fileName: finalName,
            fileSize: size,
            isVideo: true
        )
    }

    private func performStreamingDownload(
        request: URLRequest,
        resumeData: Data?,
        originalURL: URL,
        preferredFileName: String?,
        control: DownloadControlHandle,
        onProgress: @escaping @Sendable (Double, Int64, Int64, Double) -> Void
    ) async throws -> StagedDownload {
        try await withCheckedThrowingContinuation { continuation in
            let delegate = StreamingDownloadDelegate(
                originalURL: originalURL,
                preferredFileName: preferredFileName,
                fileManager: fileManager,
                control: control,
                onProgress: onProgress,
                onFinish: { result in
                    continuation.resume(with: result)
                }
            )
            let config = URLSessionConfiguration.ephemeral
            config.waitsForConnectivity = true
            config.timeoutIntervalForRequest = 45
            config.timeoutIntervalForResource = 3600

            let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
            let task: URLSessionDownloadTask
            if let resumeData {
                task = session.downloadTask(withResumeData: resumeData)
            } else {
                task = session.downloadTask(with: request)
            }
            control.setActiveTask(task)
            task.resume()
            session.finishTasksAndInvalidate()
        }
    }

    // MARK: - Save Destinations

    private func saveToFolder(
        stagedURL: URL,
        preferredFileName: String,
        subfolderName: String? = nil,
        creationDate: Date?,
        folderURL: URL
    ) throws -> String {
        // Serialize folder writes across concurrent download workers so security-scoped
        // access and uniqueDestinationURL + copyItem never race.
        Self.sharedFolderSaveLock.lock()
        defer { Self.sharedFolderSaveLock.unlock() }

        let hasAccess = folderURL.startAccessingSecurityScopedResource()
        guard hasAccess else {
            throw DirectDownloadError.folderAccessDenied
        }
        defer {
            folderURL.stopAccessingSecurityScopedResource()
        }

        let targetDirURL: URL
        if let sub = subfolderName?.trimmingCharacters(in: .whitespacesAndNewlines), !sub.isEmpty {
            let safeSub = FilenameSanitizer.sanitizeFolderName(sub, fallback: sub)
            targetDirURL = folderURL.appendingPathComponent(safeSub, isDirectory: true)
            try fileManager.createDirectory(at: targetDirURL, withIntermediateDirectories: true)
        } else {
            targetDirURL = folderURL
        }

        let destinationURL = FilenameSanitizer.uniqueDestinationURL(
            in: targetDirURL,
            preferredFileName: preferredFileName,
            fileManager: fileManager
        )
        try fileManager.copyItem(at: stagedURL, to: destinationURL)
        if let creationDate {
            try? fileManager.setAttributes(
                [.creationDate: creationDate, .modificationDate: creationDate],
                ofItemAtPath: destinationURL.path
            )
        }
        return destinationURL.lastPathComponent
    }

    private func saveToPhotos(
        stagedURL: URL,
        fileName: String,
        isVideo: Bool,
        creationDate: Date,
        albumName: String?
    ) async throws {
        let targetCollection: PHAssetCollection?
        if let albumName {
            targetCollection = try await findOrCreateAlbum(named: albumName)
        } else {
            targetCollection = nil
        }

        // Convert non-Apple videos via built-in FFmpeg and WebP / unsupported still images to JPEG
        // before importing to Apple Photos.
        var tempConvertedURL: URL?
        defer {
            if let tempConvertedURL {
                try? fileManager.removeItem(at: tempConvertedURL)
            }
        }

        let importFileURL: URL
        let importFileName: String
        if isVideo {
            let transcodedURL = try await VideoTranscoderService.makeAppleCompatibleMP4IfNeeded(
                sourceURL: stagedURL,
                creationDate: creationDate,
                fileManager: fileManager
            )
            tempConvertedURL = transcodedURL
            importFileURL = transcodedURL ?? stagedURL
            if transcodedURL != nil {
                let stem = (fileName as NSString).deletingPathExtension
                importFileName = "\(stem).mp4"
            } else {
                importFileName = fileName
            }
        } else {
            let convertedImageURL = try LivePhotoAssembler.convertToPhotosCompatibleJPEGIfNeeded(
                sourceURL: stagedURL,
                fallbackCreationDate: creationDate,
                fileManager: fileManager
            )
            tempConvertedURL = convertedImageURL
            importFileURL = convertedImageURL ?? stagedURL
            if let convertedImageURL {
                let stem = (fileName as NSString).deletingPathExtension
                let ext = convertedImageURL.pathExtension.isEmpty ? "jpg" : convertedImageURL.pathExtension.lowercased()
                importFileName = "\(stem).\(ext)"
            } else {
                importFileName = fileName
            }
        }

        try await PHPhotoLibrary.shared().performChanges {
            let creationRequest = PHAssetCreationRequest.forAsset()
            creationRequest.creationDate = creationDate

            let resourceOptions = PHAssetResourceCreationOptions()
            resourceOptions.originalFilename = importFileName
            resourceOptions.shouldMoveFile = false

            let resourceType: PHAssetResourceType = isVideo ? .video : .photo
            creationRequest.addResource(with: resourceType, fileURL: importFileURL, options: resourceOptions)

            if let placeholder = creationRequest.placeholderForCreatedAsset,
               let targetCollection,
               let albumRequest = PHAssetCollectionChangeRequest(for: targetCollection) {
                albumRequest.addAssets([placeholder] as NSArray)
            }
        }
    }

    private func saveLivePhotoToPhotos(
        stillImageURL: URL,
        pairedVideoURL: URL,
        baseFileName: String,
        creationDate: Date,
        albumName: String?
    ) async throws {
        let assembled = try await LivePhotoAssembler.assemble(
            stillImageURL: stillImageURL,
            pairedVideoURL: pairedVideoURL,
            creationDate: creationDate,
            fileManager: fileManager
        )
        defer {
            try? fileManager.removeItem(at: assembled.imageURL)
            try? fileManager.removeItem(at: assembled.videoURL)
        }

        let targetCollection: PHAssetCollection?
        if let albumName {
            targetCollection = try await findOrCreateAlbum(named: albumName)
        } else {
            targetCollection = nil
        }

        let stem = (baseFileName as NSString).deletingPathExtension
        try await PHPhotoLibrary.shared().performChanges {
            let creationRequest = PHAssetCreationRequest.forAsset()
            creationRequest.creationDate = creationDate

            let photoOptions = PHAssetResourceCreationOptions()
            photoOptions.originalFilename = "\(stem).jpg"
            photoOptions.shouldMoveFile = false
            creationRequest.addResource(with: .photo, fileURL: assembled.imageURL, options: photoOptions)

            let videoOptions = PHAssetResourceCreationOptions()
            videoOptions.originalFilename = "\(stem).mov"
            videoOptions.shouldMoveFile = false
            creationRequest.addResource(with: .pairedVideo, fileURL: assembled.videoURL, options: videoOptions)

            if let placeholder = creationRequest.placeholderForCreatedAsset,
               let targetCollection,
               let albumRequest = PHAssetCollectionChangeRequest(for: targetCollection) {
                albumRequest.addAssets([placeholder] as NSArray)
            }
        }
    }

    private func findOrCreateAlbum(named title: String) async throws -> PHAssetCollection {
        try await Self.sharedAlbumGate.findOrCreateAlbum(named: title)
    }

    // MARK: - Delegate

    private final class StreamingDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        private let originalURL: URL
        private let preferredFileName: String?
        private let fileManager: FileManager
        private let control: DownloadControlHandle
        private let onProgress: @Sendable (Double, Int64, Int64, Double) -> Void
        private let onFinish: (Result<StagedDownload, Error>) -> Void

        private let lock = NSLock()
        private let startTime = Date()
        private var lastProgressEmit = Date.distantPast
        private var stagedResult: StagedDownload?
        private var stagedError: Error?
        private var hasCompleted = false

        init(
            originalURL: URL,
            preferredFileName: String?,
            fileManager: FileManager,
            control: DownloadControlHandle,
            onProgress: @escaping @Sendable (Double, Int64, Int64, Double) -> Void,
            onFinish: @escaping (Result<StagedDownload, Error>) -> Void
        ) {
            self.originalURL = originalURL
            self.preferredFileName = preferredFileName
            self.fileManager = fileManager
            self.control = control
            self.onProgress = onProgress
            self.onFinish = onFinish
        }

        func urlSession(
            _ session: URLSession,
            downloadTask: URLSessionDownloadTask,
            didWriteData bytesWritten: Int64,
            totalBytesWritten: Int64,
            totalBytesExpectedToWrite: Int64
        ) {
            let now = Date()
            lock.lock()
            let shouldEmit = now.timeIntervalSince(lastProgressEmit) >= 0.1
            if shouldEmit {
                lastProgressEmit = now
            }
            lock.unlock()

            guard shouldEmit else { return }

            let expected = max(0, totalBytesExpectedToWrite)
            let fraction: Double
            if expected > 0 {
                fraction = min(0.99, max(0.0, Double(totalBytesWritten) / Double(expected)))
            } else {
                fraction = 0
            }
            let elapsed = max(0.25, now.timeIntervalSince(startTime))
            let speed = Double(totalBytesWritten) / elapsed
            onProgress(fraction, totalBytesWritten, expected, speed)
        }

        func urlSession(
            _ session: URLSession,
            downloadTask: URLSessionDownloadTask,
            didFinishDownloadingTo location: URL
        ) {
            do {
                let pageURL = downloadTask.response?.url ?? originalURL
                var prefixBytes = Data()
                if let handle = try? FileHandle(forReadingFrom: location) {
                    prefixBytes = (try? handle.read(upToCount: 512)) ?? Data()
                    try? handle.close()
                }
                let sniffedKind = DirectLinkParser.sniffFileKind(prefixData: prefixBytes)

                if let http = downloadTask.response as? HTTPURLResponse {
                    if http.statusCode == 429 {
                        throw DirectDownloadError.rateLimited
                    }
                    guard (200...299).contains(http.statusCode) else {
                        throw DirectDownloadError.invalidHTTPStatus(http.statusCode)
                    }
                    if DirectLinkParser.isHLSMimeType(http.mimeType) || sniffedKind == .hlsPlaylist {
                        throw HLSMediaRedirectError(m3u8URL: pageURL, refererPageURL: originalURL)
                    }
                    if DirectLinkParser.isHTMLContentType(http.mimeType) || sniffedKind == .html {
                        if let handle = try? FileHandle(forReadingFrom: location) {
                            let sampleData = (try? handle.read(upToCount: 512 * 1024)) ?? Data()
                            try? handle.close()
                            let htmlText = String(data: sampleData, encoding: .utf8)
                                ?? String(data: sampleData, encoding: .isoLatin1)

                            // Runtime phishing / ad-cloaker detection BEFORE extracting or following any redirect!
                            let runtimeCheck = FakeVideoLinkDetector.assessRuntimeResponse(
                                originalURL: originalURL,
                                finalURL: pageURL,
                                mimeType: http.mimeType,
                                htmlSample: htmlText
                            )
                            if runtimeCheck.isFlagged, let reason = runtimeCheck.reason {
                                throw DirectDownloadError.suspectedFakeOrPhishingLink(reason)
                            }

                            if let htmlText,
                               let extracted = DirectLinkParser.extractEmbeddedMediaTarget(fromHTML: htmlText, baseURL: pageURL) {
                                throw HTMLMediaRedirectError(target: extracted, refererPageURL: pageURL)
                            }
                        }
                        throw DirectDownloadError.htmlResponseInsteadOfMedia
                    }
                } else if sniffedKind == .hlsPlaylist {
                    throw HLSMediaRedirectError(m3u8URL: pageURL, refererPageURL: originalURL)
                }

                var resolved = DirectLinkParser.resolveFileName(
                    url: pageURL,
                    suggestedFilename: preferredFileName ?? downloadTask.response?.suggestedFilename,
                    mimeType: downloadTask.response?.mimeType
                )
                switch sniffedKind {
                case .video(let realExt):
                    let curExt = (resolved.fileName as NSString).pathExtension.lowercased()
                    if !resolved.isVideo || curExt.isEmpty || curExt == "bin" || curExt == "dat" || curExt == "php" {
                        let stem = (resolved.fileName as NSString).deletingPathExtension
                        resolved = ("\(stem.isEmpty ? "video" : stem).\(realExt)", true)
                    }
                case .image(let realExt):
                    let curExt = (resolved.fileName as NSString).pathExtension.lowercased()
                    if resolved.isVideo || curExt.isEmpty || curExt == "bin" || curExt == "dat" {
                        let stem = (resolved.fileName as NSString).deletingPathExtension
                        resolved = ("\(stem.isEmpty ? "image" : stem).\(realExt)", false)
                    }
                default:
                    break
                }

                let stagingDir = fileManager.temporaryDirectory
                    .appendingPathComponent("PhotoToFolderDownloads", isDirectory: true)
                try fileManager.createDirectory(at: stagingDir, withIntermediateDirectories: true)

                let stagedURL = stagingDir.appendingPathComponent("\(UUID().uuidString)_\(resolved.fileName)")
                try fileManager.moveItem(at: location, to: stagedURL)

                let attrs = try fileManager.attributesOfItem(atPath: stagedURL.path)
                let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                guard size > 0 else {
                    try? fileManager.removeItem(at: stagedURL)
                    throw DirectDownloadError.emptyDownloadedFile
                }

                lock.lock()
                stagedResult = StagedDownload(
                    stagedURL: stagedURL,
                    fileName: resolved.fileName,
                    fileSize: size,
                    isVideo: resolved.isVideo
                )
                lock.unlock()
            } catch {
                lock.lock()
                stagedError = error
                lock.unlock()
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            control.setActiveTask(nil)

            lock.lock()
            if hasCompleted {
                lock.unlock()
                return
            }
            hasCompleted = true
            let result = stagedResult
            let stagingErr = stagedError
            lock.unlock()

            if let stagingErr {
                onFinish(.failure(DownloadAttemptFailure(error: stagingErr, resumeData: nil)))
            } else if let error {
                let nsError = error as NSError
                let resumeData = nsError.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
                if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                    onFinish(.failure(DownloadAttemptFailure(error: DirectDownloadError.cancelled, resumeData: nil)))
                } else {
                    onFinish(.failure(DownloadAttemptFailure(error: error, resumeData: resumeData)))
                }
            } else if let result {
                onFinish(.success(result))
            } else {
                onFinish(.failure(DownloadAttemptFailure(error: DirectDownloadError.emptyDownloadedFile, resumeData: nil)))
            }
        }
    }
}

private actor PhotosAlbumCreationGate {
    func findOrCreateAlbum(named title: String) async throws -> PHAssetCollection {
        if let existing = findExistingAlbum(named: title) {
            return existing
        }

        let idBox = DownloadResultBox<String?>(nil)
        try await PHPhotoLibrary.shared().performChanges {
            let req = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title)
            idBox.set(req.placeholderForCreatedAssetCollection.localIdentifier)
        }

        if let id = idBox.get(),
           let created = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject {
            return created
        }
        if let fallback = findExistingAlbum(named: title) {
            return fallback
        }
        throw PhotoImportError.albumCreationFailed(title)
    }

    private func findExistingAlbum(named title: String) -> PHAssetCollection? {
        let collections = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
        var match: PHAssetCollection?
        collections.enumerateObjects { collection, _, stop in
            if collection.localizedTitle == title {
                match = collection
                stop.pointee = true
            }
        }
        return match
    }
}

private final class DownloadResultBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T

    init(_ initial: T) {
        self.value = initial
    }

    func set(_ newValue: T) {
        lock.lock()
        value = newValue
        lock.unlock()
    }

    func get() -> T {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}
