import Foundation

struct XPostReference: Equatable, Hashable {
    let screenName: String
    let tweetId: String
    let originalURL: URL
}

struct XMediaQualityOption: Identifiable, Equatable, Hashable {
    var id: String { url.absoluteString }
    let label: String
    let url: URL
    let bitrate: Int?
}

struct XResolvedMediaItem: Identifiable, Equatable, Hashable {
    let id: String
    let mediaURL: URL
    let pairedVideoURL: URL?
    let fallbackURL: URL?
    let overrideReferer: String?
    let thumbnailURL: URL?
    let isVideo: Bool
    let width: Int?
    let height: Int?
    let durationSeconds: Double?
    let suggestedFileName: String
    let qualityOptions: [XMediaQualityOption]

    init(
        id: String,
        mediaURL: URL,
        pairedVideoURL: URL? = nil,
        fallbackURL: URL? = nil,
        overrideReferer: String? = nil,
        thumbnailURL: URL?,
        isVideo: Bool,
        width: Int?,
        height: Int?,
        durationSeconds: Double?,
        suggestedFileName: String,
        qualityOptions: [XMediaQualityOption]
    ) {
        self.id = id
        self.mediaURL = mediaURL
        self.pairedVideoURL = pairedVideoURL
        self.fallbackURL = fallbackURL
        self.overrideReferer = overrideReferer
        self.thumbnailURL = thumbnailURL
        self.isVideo = isVideo
        self.width = width
        self.height = height
        self.durationSeconds = durationSeconds
        self.suggestedFileName = suggestedFileName
        self.qualityOptions = qualityOptions
    }

    var isLivePhoto: Bool {
        !isVideo && pairedVideoURL != nil
    }

    func withSelectedQuality(_ option: XMediaQualityOption) -> XResolvedMediaItem {
        let nextFallback = (fallbackURL == option.url) ? nil : fallbackURL
        return XResolvedMediaItem(
            id: id,
            mediaURL: option.url,
            pairedVideoURL: pairedVideoURL,
            fallbackURL: nextFallback,
            overrideReferer: overrideReferer,
            thumbnailURL: thumbnailURL,
            isVideo: isVideo,
            width: width,
            height: height,
            durationSeconds: durationSeconds,
            suggestedFileName: suggestedFileName,
            qualityOptions: qualityOptions
        )
    }
}

struct XResolvedPost: Identifiable, Equatable {
    var id: String { "\(platform.rawValue)_\(tweetId)" }
    let tweetId: String
    let authorName: String
    let authorScreenName: String
    let text: String
    let originalURL: URL
    let providerName: String
    let mediaItems: [XResolvedMediaItem]
    let platform: SupportedWebPlatform
    let publishedAt: Date?

    init(
        tweetId: String,
        authorName: String,
        authorScreenName: String,
        text: String,
        originalURL: URL,
        providerName: String,
        mediaItems: [XResolvedMediaItem],
        platform: SupportedWebPlatform = .x,
        publishedAt: Date? = nil
    ) {
        self.tweetId = tweetId
        self.authorName = authorName
        self.authorScreenName = authorScreenName
        self.text = text
        self.originalURL = originalURL
        self.providerName = providerName
        self.mediaItems = mediaItems
        self.platform = platform
        self.publishedAt = publishedAt
    }
}

enum XPostResolveError: LocalizedError {
    case notAnXPostURL
    case rateLimited
    case restrictedOrUnavailable(String)
    case noMediaInPost
    case networkFailure(String)

    var errorDescription: String? {
        switch self {
        case .notAnXPostURL:
            return "该链接不是 X（Twitter）推文地址。"
        case .rateLimited:
            return "解析请求触发限流（HTTP 429），请稍等片刻或切换网络节点后重试。"
        case .restrictedOrUnavailable(let detail):
            return "无法解析该推文（可能是私密锁推、已删除或受 18+ 登录限制）：\(detail)"
        case .noMediaInPost:
            return "该推文仅包含文字，未发现可下载的图片或视频。"
        case .networkFailure(let detail):
            return "无法连接 X 解析接口，请确认手机当前网络可正常访问 X（\(detail)）。"
        }
    }
}

final class XPostResolver {
    private static let supportedHosts: Set<String> = [
        "x.com", "www.x.com", "mobile.x.com",
        "twitter.com", "www.twitter.com", "mobile.twitter.com",
        "fxtwitter.com", "www.fxtwitter.com",
        "vxtwitter.com", "www.vxtwitter.com",
        "fixupx.com", "www.fixupx.com",
        "fixvx.com", "www.fixvx.com"
    ]

    private let session: URLSession

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 18
            config.timeoutIntervalForResource = 30
            self.session = URLSession(configuration: config)
        }
    }

    // MARK: - URL Parsing & Quality Helpers

    static func parsePostReference(from url: URL) -> XPostReference? {
        guard let host = url.host?.lowercased(), supportedHosts.contains(host) else {
            return nil
        }

        let parts = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
        guard let statusIndex = parts.firstIndex(where: { $0.lowercased() == "status" || $0.lowercased() == "statuses" }),
              statusIndex + 1 < parts.count else {
            return nil
        }

        let idCandidate = parts[statusIndex + 1]
        guard !idCandidate.isEmpty, idCandidate.allSatisfy(\.isNumber) else {
            return nil
        }

        let screenName: String
        if statusIndex >= 1, parts[statusIndex - 1].lowercased() != "web", parts[statusIndex - 1].lowercased() != "i" {
            screenName = parts[statusIndex - 1]
        } else {
            screenName = "i"
        }

        return XPostReference(screenName: screenName, tweetId: idCandidate, originalURL: url)
    }

    static func isXPostURL(_ url: URL) -> Bool {
        parsePostReference(from: url) != nil
    }

    static func pbsImageURL(_ url: URL, qualityName: String) -> URL {
        guard let host = url.host?.lowercased(), host == "pbs.twimg.com" else {
            return url
        }
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url
        }

        let pathExt = url.pathExtension.lowercased()
        var queryItems = components.queryItems ?? []
        let hasFormat = queryItems.contains { $0.name.lowercased() == "format" }

        if !hasFormat && ["jpg", "jpeg", "png", "webp"].contains(pathExt) {
            let extWithoutDot = pathExt == "jpeg" ? "jpg" : pathExt
            let basePath = (components.path as NSString).deletingPathExtension
            components.path = basePath
            queryItems.append(URLQueryItem(name: "format", value: extWithoutDot))
        }

        queryItems.removeAll { $0.name.lowercased() == "name" }
        queryItems.append(URLQueryItem(name: "name", value: qualityName))
        components.queryItems = queryItems
        return components.url ?? url
    }

    static func upgradeImageToOrigQuality(_ url: URL) -> URL {
        pbsImageURL(url, qualityName: "orig")
    }

    static func imageQualityOptions(for url: URL) -> [XMediaQualityOption] {
        guard url.host?.lowercased() == "pbs.twimg.com" else {
            return [XMediaQualityOption(label: "原图", url: url, bitrate: nil)]
        }
        return [
            XMediaQualityOption(label: "原图 (orig)", url: pbsImageURL(url, qualityName: "orig"), bitrate: nil),
            XMediaQualityOption(label: "高清 (large)", url: pbsImageURL(url, qualityName: "large"), bitrate: nil),
            XMediaQualityOption(label: "标准 (medium)", url: pbsImageURL(url, qualityName: "medium"), bitrate: nil)
        ]
    }

    static func parseResolutionFromVideoURL(_ url: URL) -> (width: Int, height: Int)? {
        let pattern = #"/(\d{2,4})x(\d{2,4})/"#
        let path = url.path
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: path, range: NSRange(location: 0, length: (path as NSString).length)),
              match.numberOfRanges == 3 else {
            return nil
        }
        let nsPath = path as NSString
        guard let w = Int(nsPath.substring(with: match.range(at: 1))),
              let h = Int(nsPath.substring(with: match.range(at: 2))),
              w > 0, h > 0 else {
            return nil
        }
        return (w, h)
    }

    static func buildVideoQualityOptions(
        variants: [(url: URL, bitrate: Int?)],
        fallbackURL: URL,
        fallbackWidth: Int?,
        fallbackHeight: Int?
    ) -> [XMediaQualityOption] {
        var seen = Set<String>()
        var raw: [(url: URL, bitrate: Int?, res: (width: Int, height: Int)?)] = []

        for v in variants {
            let key = v.url.absoluteString
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            raw.append((v.url, v.bitrate, parseResolutionFromVideoURL(v.url)))
        }

        if raw.isEmpty {
            let fallbackRes: (Int, Int)? = {
                if let parsed = parseResolutionFromVideoURL(fallbackURL) { return parsed }
                if let w = fallbackWidth, let h = fallbackHeight, w > 0, h > 0 { return (w, h) }
                return nil
            }()
            raw.append((fallbackURL, nil, fallbackRes))
        }

        raw.sort { lhs, rhs in
            let lArea = (lhs.res?.width ?? 0) * (lhs.res?.height ?? 0)
            let rArea = (rhs.res?.width ?? 0) * (rhs.res?.height ?? 0)
            if lArea != rArea { return lArea > rArea }
            return (lhs.bitrate ?? 0) > (rhs.bitrate ?? 0)
        }

        return raw.enumerated().map { idx, item in
            var parts: [String] = []
            if let res = item.res {
                let shortSide = min(res.width, res.height)
                parts.append("\(shortSide)p (\(res.width)×\(res.height))")
            } else {
                parts.append(idx == 0 ? "最高清" : "画质 \(idx + 1)")
            }
            if let br = item.bitrate, br > 0 {
                if br >= 1_000_000 {
                    parts.append(String(format: "%.1f Mbps", Double(br) / 1_000_000.0))
                } else {
                    parts.append("\(br / 1000) kbps")
                }
            }
            return XMediaQualityOption(
                label: parts.joined(separator: " · "),
                url: item.url,
                bitrate: item.bitrate
            )
        }
    }

    /// Computes the public embed token used by Twitter/X's official cdn.syndication.twimg.com endpoint.
    static func syndicationToken(for tweetId: String) -> String {
        guard let numericId = Double(tweetId), numericId > 0 else {
            return "1"
        }
        let scaled = (numericId / 1e15) * Double.pi
        let digits = Array("0123456789abcdefghijklmnopqrstuvwxyz")

        var intPart = Int64(scaled)
        var fracPart = scaled - Double(intPart)

        var intChars: [Character] = []
        if intPart == 0 {
            intChars.append("0")
        } else {
            while intPart > 0 {
                let rem = Int(intPart % 36)
                intChars.append(digits[rem])
                intPart /= 36
            }
            intChars.reverse()
        }

        var fracChars: [Character] = []
        for _ in 0..<11 {
            fracPart *= 36.0
            let d = Int(fracPart)
            if d >= 0 && d < 36 {
                fracChars.append(digits[d])
                fracPart -= Double(d)
            }
            if fracPart <= 1e-12 {
                break
            }
        }

        let raw = String(intChars) + String(fracChars)
        let cleaned = raw.filter { $0 != "0" && $0 != "." }
        return cleaned.isEmpty ? "1" : cleaned
    }

    // MARK: - 3-Tier Network Resolution (FxTwitter -> VxTwitter -> Official Syndication CDN)

    func resolve(url: URL) async throws -> XResolvedPost {
        guard let ref = Self.parsePostReference(from: url) else {
            throw XPostResolveError.notAnXPostURL
        }

        var errors: [Error] = []
        var firstEmptyMediaPost: XResolvedPost?

        // Tier 1: FxTwitter (includes video variants array when available)
        do {
            let post = try await fetchFromFxTwitter(ref: ref)
            if !post.mediaItems.isEmpty { return post }
            if firstEmptyMediaPost == nil { firstEmptyMediaPost = post }
            errors.append(XPostResolveError.noMediaInPost)
        } catch {
            errors.append(error)
        }

        // Tier 2: Official X Syndication CDN (often returns full video bitrate variants)
        do {
            let post = try await fetchFromSyndication(ref: ref)
            if !post.mediaItems.isEmpty { return post }
            if firstEmptyMediaPost == nil { firstEmptyMediaPost = post }
            errors.append(XPostResolveError.noMediaInPost)
        } catch {
            errors.append(error)
        }

        // Tier 3: VxTwitter fallback
        do {
            let post = try await fetchFromVxTwitter(ref: ref)
            if !post.mediaItems.isEmpty { return post }
            if firstEmptyMediaPost == nil { firstEmptyMediaPost = post }
            errors.append(XPostResolveError.noMediaInPost)
        } catch {
            errors.append(error)
        }

        // Tier 4: Tweet has no native Twitter media, but contains an external video link (e.g. t.co / aceimp / videy / streamable)
        if let emptyPost = firstEmptyMediaPost {
            let externalCandidates = Self.extractExternalCandidateURLs(from: emptyPost.text)
            if !externalCandidates.isEmpty {
                let externalItems = await resolveExternalVideoLinks(
                    externalCandidates,
                    handle: emptyPost.authorScreenName,
                    tweetId: ref.tweetId
                )
                if !externalItems.isEmpty {
                    return XResolvedPost(
                        tweetId: emptyPost.tweetId,
                        authorName: emptyPost.authorName,
                        authorScreenName: emptyPost.authorScreenName,
                        text: emptyPost.text,
                        originalURL: emptyPost.originalURL,
                        providerName: "\(emptyPost.providerName) + 外链解析",
                        mediaItems: externalItems,
                        publishedAt: emptyPost.publishedAt
                    )
                }
            }
        }

        if errors.contains(where: {
            if case XPostResolveError.noMediaInPost = $0 { return true }
            return false
        }) {
            throw XPostResolveError.noMediaInPost
        }

        if errors.contains(where: {
            if case XPostResolveError.rateLimited = $0 { return true }
            return false
        }) {
            throw XPostResolveError.rateLimited
        }

        if let restricted = errors.first(where: {
            if case XPostResolveError.restrictedOrUnavailable = $0 { return true }
            return false
        }) {
            throw restricted
        }

        if let last = errors.last {
            if let xErr = last as? XPostResolveError {
                throw xErr
            }
            throw XPostResolveError.networkFailure(last.localizedDescription)
        }
        throw XPostResolveError.noMediaInPost
    }

    private func fetchFromFxTwitter(ref: XPostReference) async throws -> XResolvedPost {
        guard let apiURL = URL(string: "https://api.fxtwitter.com/\(ref.screenName)/status/\(ref.tweetId)") else {
            throw XPostResolveError.notAnXPostURL
        }
        let data = try await fetchJSONData(from: apiURL, useBrowserUA: false)
        return try Self.decodeFxTwitterResponse(data: data, ref: ref)
    }

    private func fetchFromVxTwitter(ref: XPostReference) async throws -> XResolvedPost {
        guard let apiURL = URL(string: "https://api.vxtwitter.com/\(ref.screenName)/status/\(ref.tweetId)") else {
            throw XPostResolveError.notAnXPostURL
        }
        let data = try await fetchJSONData(from: apiURL, useBrowserUA: false)
        return try Self.decodeVxTwitterResponse(data: data, ref: ref)
    }

    private func fetchFromSyndication(ref: XPostReference) async throws -> XResolvedPost {
        let token = Self.syndicationToken(for: ref.tweetId)
        guard let apiURL = URL(string: "https://cdn.syndication.twimg.com/tweet-result?id=\(ref.tweetId)&lang=en&token=\(token)") else {
            throw XPostResolveError.notAnXPostURL
        }
        let data = try await fetchJSONData(from: apiURL, useBrowserUA: true)
        return try Self.decodeSyndicationResponse(data: data, ref: ref)
    }

    private func fetchJSONData(from apiURL: URL, useBrowserUA: Bool) async throws -> Data {
        var request = URLRequest(url: apiURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18)
        if useBrowserUA {
            request.setValue(
                "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1",
                forHTTPHeaderField: "User-Agent"
            )
            request.setValue("https://platform.twitter.com/", forHTTPHeaderField: "Referer")
        } else {
            request.setValue("PhotoToFolder/1.5.1 (iOS)", forHTTPHeaderField: "User-Agent")
        }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("zh-CN,zh-Hans;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw XPostResolveError.networkFailure(error.localizedDescription)
        }

        if let http = response as? HTTPURLResponse {
            if http.statusCode == 429 {
                throw XPostResolveError.rateLimited
            }
            if http.statusCode == 401 || http.statusCode == 403 || http.statusCode == 404 {
                throw XPostResolveError.restrictedOrUnavailable("HTTP \(http.statusCode)")
            }
            guard (200...299).contains(http.statusCode) else {
                throw XPostResolveError.networkFailure("HTTP \(http.statusCode)")
            }
        }
        return data
    }

    // MARK: - External Video Link Extraction from Tweet Text

    static func extractExternalCandidateURLs(from tweetText: String) -> [URL] {
        let urls = DirectLinkParser.extractURLs(from: tweetText)
        return urls.filter { url in
            guard let host = url.host?.lowercased() else { return false }
            // Keep t.co short links (they expand to external video hosts), skip self-links to x.com/twitter.com
            // and known fake-MP4 ad cloakers like videy.rest.
            if host == "x.com" || host.hasSuffix(".x.com")
                || host == "twitter.com" || host.hasSuffix(".twitter.com") {
                return false
            }
            if FakeVideoLinkDetector.assessURL(url).isHighConfidenceFake {
                return false
            }
            return true
        }
    }

    private func resolveExternalVideoLinks(
        _ urls: [URL],
        handle: String,
        tweetId: String
    ) async -> [XResolvedMediaItem] {
        var results: [XResolvedMediaItem] = []
        let cleanHandle = FilenameSanitizer.sanitizeFolderName(handle, fallback: "x")

        for (idx, rawURL) in urls.prefix(3).enumerated() {
            if let probed = await probeExternalURLForVideo(rawURL, depth: 0) {
                let resolvedName = DirectLinkParser.resolveFileName(
                    url: probed.mediaURL,
                    suggestedFilename: nil,
                    mimeType: probed.isHLS ? "application/vnd.apple.mpegurl" : "video/mp4"
                ).fileName
                let finalExt = probed.isHLS ? "mp4" : ((resolvedName as NSString).pathExtension.isEmpty ? "mp4" : (resolvedName as NSString).pathExtension)
                let suggestedName = String(format: "%@_%@_ext%02d.%@", cleanHandle, tweetId, idx + 1, finalExt)
                let label = probed.isHLS ? "外链视频流 (HLS)" : "外链高清视频"
                results.append(XResolvedMediaItem(
                    id: "\(tweetId)_ext_\(idx)_\(probed.mediaURL.absoluteString)",
                    mediaURL: probed.mediaURL,
                    overrideReferer: probed.refererURL?.absoluteString,
                    thumbnailURL: nil,
                    isVideo: true,
                    width: nil,
                    height: nil,
                    durationSeconds: nil,
                    suggestedFileName: suggestedName,
                    qualityOptions: [XMediaQualityOption(label: label, url: probed.mediaURL, bitrate: nil)]
                ))
            }
        }
        return results
    }

    private func probeExternalURLForVideo(
        _ url: URL,
        depth: Int,
        referer: URL? = nil
    ) async -> (mediaURL: URL, refererURL: URL?, isHLS: Bool)? {
        guard depth <= 2 else { return nil }
        if DirectLinkParser.isHLSURL(url) {
            return (url, referer, true)
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1",
            forHTTPHeaderField: "User-Agent"
        )
        if let referer {
            request.setValue(referer.absoluteString, forHTTPHeaderField: "Referer")
        }
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return nil
            }
            let finalURL = response.url ?? url
            let mime = (http.mimeType ?? "").lowercased()
            let sniffed = DirectLinkParser.sniffFileKind(prefixData: data)

            if mime.hasPrefix("video/") || { if case .video = sniffed { return true }; return false }() {
                return (finalURL, referer, false)
            }
            if DirectLinkParser.isHLSMimeType(mime) || sniffed == .hlsPlaylist {
                return (finalURL, referer, true)
            }
            if DirectLinkParser.isHTMLContentType(mime) || sniffed == .html {
                let sample = data.prefix(512 * 1024)
                let html = String(data: sample, encoding: .utf8) ?? String(data: sample, encoding: .isoLatin1)
                let fakeCheck = FakeVideoLinkDetector.assessRuntimeResponse(
                    originalURL: url,
                    finalURL: finalURL,
                    mimeType: mime,
                    htmlSample: html
                )
                if fakeCheck.isFlagged {
                    return nil
                }
                if let html,
                   let extracted = DirectLinkParser.extractEmbeddedMediaTarget(fromHTML: html, baseURL: finalURL) {
                    switch extracted {
                    case .directVideo(let vidURL):
                        return (vidURL, finalURL, false)
                    case .hlsStream(let m3u8URL):
                        return (m3u8URL, finalURL, true)
                    case .nestedPage(let nextURL):
                        return await probeExternalURLForVideo(nextURL, depth: depth + 1, referer: finalURL)
                    }
                }
                // Pure client-side JS video host fallback (e.g. videy/streamable)
                if let sniffedWeb = await WebPageVideoSnifferService.sniffVideo(at: finalURL, timeoutSeconds: 8.0) {
                    return (sniffedWeb.mediaURL, sniffedWeb.refererURL, sniffedWeb.isHLS)
                }
            }
        } catch {
            return nil
        }
        return nil
    }

    // MARK: - JSON Decoders

    static func decodeFxTwitterResponse(data: Data, ref: XPostReference) throws -> XResolvedPost {
        let decoded = try JSONDecoder().decode(FxTwitterEnvelope.self, from: data)
        guard let tweet = decoded.tweet else {
            let reason = decoded.message ?? "返回内容为空"
            throw XPostResolveError.restrictedOrUnavailable(reason)
        }

        let handle = (tweet.author?.screenName?.isEmpty == false) ? tweet.author!.screenName! : ref.screenName
        let authorName = (tweet.author?.name?.isEmpty == false) ? tweet.author!.name! : handle
        let rawItems: [FxMediaItem]
        if let all = tweet.media?.all, !all.isEmpty {
            rawItems = all
        } else {
            rawItems = (tweet.media?.photos ?? []) + (tweet.media?.videos ?? [])
        }

        var mediaItems: [XResolvedMediaItem] = []
        for (idx, item) in rawItems.enumerated() {
            guard let urlStr = item.url, let rawURL = URL(string: urlStr) else { continue }
            let typeLower = (item.type ?? "").lowercased()
            let isVideo = typeLower == "video" || typeLower == "gif" || (item.format?.lowercased().hasPrefix("video/") ?? false)

            let qualityOptions: [XMediaQualityOption]
            if isVideo {
                let mp4Variants: [(URL, Int?)] = (item.variants ?? []).compactMap { v in
                    guard let vUrlStr = v.url, let vURL = URL(string: vUrlStr) else { return nil }
                    let ct = (v.contentType ?? "").lowercased()
                    if !ct.isEmpty && !ct.contains("mp4") { return nil }
                    return (vURL, v.bitrate)
                }
                qualityOptions = buildVideoQualityOptions(
                    variants: mp4Variants,
                    fallbackURL: rawURL,
                    fallbackWidth: item.width,
                    fallbackHeight: item.height
                )
            } else {
                qualityOptions = imageQualityOptions(for: rawURL)
            }

            let bestURL = qualityOptions.first?.url ?? (isVideo ? rawURL : upgradeImageToOrigQuality(rawURL))
            let thumbURL = item.thumbnailURL.flatMap(URL.init(string:)) ?? (isVideo ? nil : rawURL)

            let ext = Self.fileExtension(for: bestURL, isVideo: isVideo)
            let cleanHandle = FilenameSanitizer.sanitizeFolderName(handle, fallback: "x")
            let suggestedName = String(format: "%@_%@_%02d.%@", cleanHandle, ref.tweetId, idx + 1, ext)

            mediaItems.append(XResolvedMediaItem(
                id: "\(ref.tweetId)_\(idx)_\(bestURL.absoluteString)",
                mediaURL: bestURL,
                thumbnailURL: thumbURL,
                isVideo: isVideo,
                width: item.width,
                height: item.height,
                durationSeconds: item.duration,
                suggestedFileName: suggestedName,
                qualityOptions: qualityOptions
            ))
        }

        let publishedAt = tweet.createdTimestamp.flatMap { $0 > 946_684_800 ? Date(timeIntervalSince1970: TimeInterval($0)) : nil }
        var combinedText = tweet.text ?? ""
        if let extURL = tweet.media?.external?.url, !extURL.isEmpty, !combinedText.contains(extURL) {
            combinedText = combinedText.isEmpty ? extURL : "\(combinedText)\n\(extURL)"
        }
        return XResolvedPost(
            tweetId: ref.tweetId,
            authorName: authorName,
            authorScreenName: handle,
            text: combinedText,
            originalURL: ref.originalURL,
            providerName: "FxTwitter",
            mediaItems: mediaItems,
            publishedAt: publishedAt
        )
    }

    static func decodeVxTwitterResponse(data: Data, ref: XPostReference) throws -> XResolvedPost {
        let decoded = try JSONDecoder().decode(VxTwitterResponse.self, from: data)
        let handle = (decoded.userScreenName?.isEmpty == false) ? decoded.userScreenName! : ref.screenName
        let authorName = (decoded.userName?.isEmpty == false) ? decoded.userName! : handle

        let rawItems = decoded.mediaExtended ?? []
        var mediaItems: [XResolvedMediaItem] = []

        for (idx, item) in rawItems.enumerated() {
            guard let urlStr = item.url, let rawURL = URL(string: urlStr) else { continue }
            let typeLower = (item.type ?? "").lowercased()
            let isVideo = typeLower == "video" || typeLower == "gif"

            let qualityOptions: [XMediaQualityOption] = isVideo
                ? buildVideoQualityOptions(
                    variants: [(rawURL, nil)],
                    fallbackURL: rawURL,
                    fallbackWidth: item.size?.width,
                    fallbackHeight: item.size?.height
                )
                : imageQualityOptions(for: rawURL)

            let bestURL = qualityOptions.first?.url ?? (isVideo ? rawURL : upgradeImageToOrigQuality(rawURL))
            let thumbURL = item.thumbnailURL.flatMap(URL.init(string:)) ?? (isVideo ? nil : rawURL)

            let ext = Self.fileExtension(for: bestURL, isVideo: isVideo)
            let cleanHandle = FilenameSanitizer.sanitizeFolderName(handle, fallback: "x")
            let suggestedName = String(format: "%@_%@_%02d.%@", cleanHandle, ref.tweetId, idx + 1, ext)
            let durationSec = item.durationMillis.map { Double($0) / 1000.0 }

            mediaItems.append(XResolvedMediaItem(
                id: "\(ref.tweetId)_\(idx)_\(bestURL.absoluteString)",
                mediaURL: bestURL,
                thumbnailURL: thumbURL,
                isVideo: isVideo,
                width: item.size?.width,
                height: item.size?.height,
                durationSeconds: durationSec,
                suggestedFileName: suggestedName,
                qualityOptions: qualityOptions
            ))
        }

        let publishedAt = decoded.dateEpoch.flatMap { $0 > 946_684_800 ? Date(timeIntervalSince1970: TimeInterval($0)) : nil }
        return XResolvedPost(
            tweetId: ref.tweetId,
            authorName: authorName,
            authorScreenName: handle,
            text: decoded.text ?? "",
            originalURL: ref.originalURL,
            providerName: "VxTwitter",
            mediaItems: mediaItems,
            publishedAt: publishedAt
        )
    }

    static func decodeSyndicationResponse(data: Data, ref: XPostReference) throws -> XResolvedPost {
        let decoded = try JSONDecoder().decode(SyndicationTweet.self, from: data)
        if decoded.tombstone != nil {
            throw XPostResolveError.restrictedOrUnavailable("推文已被删除或受年龄/登录限制")
        }

        let handle = (decoded.user?.screenName?.isEmpty == false) ? decoded.user!.screenName! : ref.screenName
        let authorName = (decoded.user?.name?.isEmpty == false) ? decoded.user!.name! : handle
        let details = decoded.mediaDetails ?? []

        var mediaItems: [XResolvedMediaItem] = []
        for (idx, item) in details.enumerated() {
            let typeLower = (item.type ?? "").lowercased()
            let isVideo = typeLower == "video" || typeLower == "animated_gif"

            let qualityOptions: [XMediaQualityOption]
            if isVideo {
                let mp4Variants: [(URL, Int?)] = (item.videoInfo?.variants ?? []).compactMap { v in
                    guard let vUrlStr = v.url, let vURL = URL(string: vUrlStr),
                          (v.contentType ?? "").lowercased().contains("mp4") else {
                        return nil
                    }
                    return (vURL, v.bitrate)
                }
                guard let fallbackURL = mp4Variants.first?.0 else { continue }
                qualityOptions = buildVideoQualityOptions(
                    variants: mp4Variants,
                    fallbackURL: fallbackURL,
                    fallbackWidth: item.originalInfo?.width,
                    fallbackHeight: item.originalInfo?.height
                )
            } else {
                guard let rawStr = item.mediaURLHttps, let rawURL = URL(string: rawStr) else { continue }
                qualityOptions = imageQualityOptions(for: rawURL)
            }

            guard let bestURL = qualityOptions.first?.url else { continue }
            let thumbURL = item.mediaURLHttps.flatMap(URL.init(string:))
            let ext = Self.fileExtension(for: bestURL, isVideo: isVideo)
            let cleanHandle = FilenameSanitizer.sanitizeFolderName(handle, fallback: "x")
            let suggestedName = String(format: "%@_%@_%02d.%@", cleanHandle, ref.tweetId, idx + 1, ext)
            let durationSec = item.videoInfo?.durationMillis.map { Double($0) / 1000.0 }

            mediaItems.append(XResolvedMediaItem(
                id: "\(ref.tweetId)_\(idx)_\(bestURL.absoluteString)",
                mediaURL: bestURL,
                thumbnailURL: thumbURL,
                isVideo: isVideo,
                width: item.originalInfo?.width,
                height: item.originalInfo?.height,
                durationSeconds: durationSec,
                suggestedFileName: suggestedName,
                qualityOptions: qualityOptions
            ))
        }

        let publishedAt: Date? = decoded.createdAt.flatMap { raw in
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = iso.date(from: raw) { return d }
            let isoBasic = ISO8601DateFormatter()
            return isoBasic.date(from: raw)
        }
        return XResolvedPost(
            tweetId: ref.tweetId,
            authorName: authorName,
            authorScreenName: handle,
            text: decoded.text ?? "",
            originalURL: ref.originalURL,
            providerName: "X 官方嵌入通道",
            mediaItems: mediaItems,
            publishedAt: publishedAt
        )
    }

    private static func fileExtension(for url: URL, isVideo: Bool) -> String {
        if let queryFmt = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?
            .first(where: { $0.name.lowercased() == "format" })?
            .value?
            .lowercased(),
           !queryFmt.isEmpty {
            return queryFmt == "jpeg" ? "jpg" : queryFmt
        }
        let ext = url.pathExtension.lowercased()
        if !ext.isEmpty && ext.count <= 5 {
            return ext == "jpeg" ? "jpg" : ext
        }
        return isVideo ? "mp4" : "jpg"
    }
}

// MARK: - Provider JSON Schemas

private struct FxTwitterEnvelope: Decodable {
    let code: Int?
    let message: String?
    let tweet: FxTweet?
}

private struct FxTweet: Decodable {
    let text: String?
    let author: FxAuthor?
    let media: FxMediaContainer?
    let createdTimestamp: Int?

    enum CodingKeys: String, CodingKey {
        case text
        case author
        case media
        case createdTimestamp = "created_timestamp"
    }
}

private struct FxAuthor: Decodable {
    let name: String?
    let screenName: String?

    enum CodingKeys: String, CodingKey {
        case name
        case screenName = "screen_name"
    }
}

private struct FxMediaContainer: Decodable {
    let all: [FxMediaItem]?
    let photos: [FxMediaItem]?
    let videos: [FxMediaItem]?
    let external: FxExternalMedia?
}

private struct FxExternalMedia: Decodable {
    let type: String?
    let url: String?
}

private struct FxMediaItem: Decodable {
    let type: String?
    let url: String?
    let thumbnailURL: String?
    let width: Int?
    let height: Int?
    let duration: Double?
    let format: String?
    let variants: [FxVideoVariant]?

    enum CodingKeys: String, CodingKey {
        case type
        case url
        case thumbnailURL = "thumbnail_url"
        case width
        case height
        case duration
        case format
        case variants
    }
}

private struct FxVideoVariant: Decodable {
    let url: String?
    let contentType: String?
    let bitrate: Int?

    enum CodingKeys: String, CodingKey {
        case url
        case contentType = "content_type"
        case bitrate
    }
}

private struct VxTwitterResponse: Decodable {
    let text: String?
    let userName: String?
    let userScreenName: String?
    let mediaExtended: [VxMediaItem]?
    let dateEpoch: Int?

    enum CodingKeys: String, CodingKey {
        case text
        case userName = "user_name"
        case userScreenName = "user_screen_name"
        case mediaExtended = "media_extended"
        case dateEpoch = "date_epoch"
    }
}

private struct VxMediaItem: Decodable {
    let type: String?
    let url: String?
    let thumbnailURL: String?
    let durationMillis: Int?
    let size: VxMediaSize?

    enum CodingKeys: String, CodingKey {
        case type
        case url
        case thumbnailURL = "thumbnail_url"
        case durationMillis = "duration_millis"
        case size
    }
}

private struct VxMediaSize: Decodable {
    let width: Int?
    let height: Int?
}

private struct SyndicationTweet: Decodable {
    let text: String?
    let user: SyndicationUser?
    let mediaDetails: [SyndicationMediaDetail]?
    let tombstone: SyndicationTombstone?
    let createdAt: String?

    enum CodingKeys: String, CodingKey {
        case text
        case user
        case mediaDetails
        case tombstone
        case createdAt = "created_at"
    }
}

private struct SyndicationTombstone: Decodable {
    let text: SyndicationTombstoneText?
}

private struct SyndicationTombstoneText: Decodable {
    let text: String?
}

private struct SyndicationUser: Decodable {
    let name: String?
    let screenName: String?

    enum CodingKeys: String, CodingKey {
        case name
        case screenName = "screen_name"
    }
}

private struct SyndicationMediaDetail: Decodable {
    let type: String?
    let mediaURLHttps: String?
    let originalInfo: SyndicationOriginalInfo?
    let videoInfo: SyndicationVideoInfo?

    enum CodingKeys: String, CodingKey {
        case type
        case mediaURLHttps = "media_url_https"
        case originalInfo = "original_info"
        case videoInfo = "video_info"
    }
}

private struct SyndicationOriginalInfo: Decodable {
    let width: Int?
    let height: Int?
}

private struct SyndicationVideoInfo: Decodable {
    let durationMillis: Int?
    let variants: [SyndicationVideoVariant]?

    enum CodingKeys: String, CodingKey {
        case durationMillis = "duration_millis"
        case variants
    }
}

private struct SyndicationVideoVariant: Decodable {
    let bitrate: Int?
    let contentType: String?
    let url: String?

    enum CodingKeys: String, CodingKey {
        case bitrate
        case contentType = "content_type"
        case url
    }
}
