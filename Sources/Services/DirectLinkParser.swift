import Foundation
import UniformTypeIdentifiers

enum DirectLinkParser {
    private static let trailingTrimCharacters = CharacterSet(
        charactersIn: ".,;:!?)]}>\"'`，。；：！？）】》」』、"
    )

    /// Extracts deduplicated http/https URLs from pasted single links or mixed multi-line text.
    static func extractURLs(from rawText: String) -> [URL] {
        guard !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return []
        }

        let pattern = "https?://[^\\s<>\"'　，。；：！？【】（）]+"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return []
        }

        let nsText = rawText as NSString
        let matches = regex.matches(in: rawText, range: NSRange(location: 0, length: nsText.length))

        var seen = Set<String>()
        var results: [URL] = []

        for match in matches {
            var candidate = nsText.substring(with: match.range)
            while let lastScalar = candidate.unicodeScalars.last,
                  trailingTrimCharacters.contains(lastScalar) {
                candidate.removeLast()
            }
            guard let url = URL(string: candidate),
                  let scheme = url.scheme?.lowercased(),
                  (scheme == "http" || scheme == "https"),
                  let host = url.host,
                  !host.isEmpty else {
                continue
            }
            let normalizedKey = url.absoluteString
            if !seen.contains(normalizedKey) {
                seen.insert(normalizedKey)
                results.append(url)
            }
        }
        return results
    }

    static func isResolvablePost(_ url: URL) -> Bool {
        ArtworkLink(url) != nil || XPostResolver.isXPostURL(url)
            || XiaohongshuPostResolver.isXiaohongshuNoteURL(url)
            || DouyinPostResolver.isDouyinPostURL(url)
    }

    /// Artwork CDNs are direct downloads, distinct from their parent sites.
    static func detectPlatform(for url: URL) -> SupportedWebPlatform? {
        if let site = ArtworkLink.site(url) { return site }
        if XPostResolver.isXPostURL(url) {
            return .x
        }
        guard let host = url.host?.lowercased() else { return nil }
        if host == "x.com" || host.hasSuffix(".x.com")
            || host == "twitter.com" || host.hasSuffix(".twitter.com")
            || host == "fxtwitter.com" || host.hasSuffix(".fxtwitter.com")
            || host == "vxtwitter.com" || host.hasSuffix(".vxtwitter.com") {
            return .x
        }
        if host == "douyin.com" || host.hasSuffix(".douyin.com")
            || host == "iesdouyin.com" || host.hasSuffix(".iesdouyin.com") {
            return .douyin
        }
        if host == "xiaohongshu.com" || host.hasSuffix(".xiaohongshu.com")
            || host == "xhslink.com" || host.hasSuffix(".xhslink.com")
            || host == "xhslink.cn" || host.hasSuffix(".xhslink.cn")
            || host == "xhs.cn" || host.hasSuffix(".xhs.cn") {
            return .xiaohongshu
        }
        return nil
    }

    static func requiresEmbeddedBrowser(_ url: URL) -> Bool {
        guard let platform = detectPlatform(for: url) else { return false }
        if platform.isArtworkSite { return ArtworkLink(url) == nil }
        return platform == .douyin || platform == .xiaohongshu
    }

    static func isHTMLContentType(_ mimeType: String?) -> Bool {
        guard let mime = mimeType?.lowercased() else { return false }
        return mime.contains("text/html") || mime.contains("application/xhtml")
    }

    static func isHLSMimeType(_ mimeType: String?) -> Bool {
        guard let mime = mimeType?.lowercased() else { return false }
        return mime.contains("mpegurl") || mime.contains("x-mpegurl")
    }

    static func isHLSURL(_ url: URL) -> Bool {
        if url.pathExtension.lowercased() == "m3u8" {
            return true
        }
        let lower = url.absoluteString.lowercased()
        return lower.contains(".m3u8?") || lower.hasSuffix(".m3u8")
    }

    enum ExtractedHTMLTarget: Equatable {
        case directVideo(URL)
        case hlsStream(URL)
        case nestedPage(URL)

        var url: URL {
            switch self {
            case .directVideo(let u), .hlsStream(let u), .nestedPage(let u):
                return u
            }
        }
    }

    enum SniffedFileKind: Equatable {
        case html
        case hlsPlaylist
        case video(fileExtension: String)
        case image(fileExtension: String)
        case unknown
    }

    /// Sniffs the true media/container type from the first bytes of a downloaded payload,
    /// protecting against misconfigured CDNs sending HTML as `text/plain` or video as `application/octet-stream`.
    static func sniffFileKind(prefixData: Data) -> SniffedFileKind {
        guard !prefixData.isEmpty else { return .unknown }
        let bytes = [UInt8](prefixData.prefix(512))

        // 1. Binary magic signatures first (fast, unambiguous).
        if bytes.count >= 12 {
            // MP4 / MOV / M4V ISO BMFF (`....ftyp`)
            if bytes[4] == 0x66 && bytes[5] == 0x74 && bytes[6] == 0x79 && bytes[7] == 0x70 {
                let brand = String(bytes: bytes[8..<12], encoding: .ascii)?.lowercased() ?? ""
                if brand.hasPrefix("qt") {
                    return .video(fileExtension: "mov")
                }
                if brand == "heic" || brand == "heix" || brand == "mif1" || brand == "msf1" {
                    return .image(fileExtension: "heic")
                }
                return .video(fileExtension: "mp4")
            }
            // RIFF container: AVI or WebP
            if bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46 {
                let fourCC = String(bytes: bytes[8..<12], encoding: .ascii) ?? ""
                if fourCC == "AVI " { return .video(fileExtension: "avi") }
                if fourCC == "WEBP" { return .image(fileExtension: "webp") }
            }
        }
        if bytes.count >= 4 {
            // EBML (MKV / WebM)
            if bytes[0] == 0x1A && bytes[1] == 0x45 && bytes[2] == 0xDF && bytes[3] == 0xA3 {
                let ascii = String(bytes: bytes.prefix(64), encoding: .isoLatin1)?.lowercased() ?? ""
                return .video(fileExtension: ascii.contains("webm") ? "webm" : "mkv")
            }
            // FLV (`FLV\x01`)
            if bytes[0] == 0x46 && bytes[1] == 0x4C && bytes[2] == 0x56 && bytes[3] == 0x01 {
                return .video(fileExtension: "flv")
            }
            // PNG
            if bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47 {
                return .image(fileExtension: "png")
            }
            // GIF
            if bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x38 {
                return .image(fileExtension: "gif")
            }
        }
        if bytes.count >= 3 && bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF {
            return .image(fileExtension: "jpg")
        }
        // MPEG-TS sync byte 0x47 repeating every 188 bytes
        if bytes.count >= 377 && bytes[0] == 0x47 && bytes[188] == 0x47 && bytes[376] == 0x47 {
            return .video(fileExtension: "ts")
        }

        // 2. Text signatures: HLS (#EXTM3U) or HTML wrapper page.
        if let text = String(bytes: bytes, encoding: .utf8) ?? String(bytes: bytes, encoding: .isoLatin1) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("#EXTM3U") {
                return .hlsPlaylist
            }
            let lower = trimmed.lowercased()
            if lower.hasPrefix("<!doctype html")
                || lower.hasPrefix("<html")
                || lower.hasPrefix("<head")
                || lower.hasPrefix("<meta")
                || lower.hasPrefix("<video")
                || lower.hasPrefix("<script")
                || lower.contains("<html")
                || lower.contains("<video") {
                return .html
            }
        }

        return .unknown
    }

    /// Backward-compatible single-URL wrapper around `extractEmbeddedMediaTarget`.
    static func extractEmbeddedMediaURL(fromHTML html: String, baseURL: URL) -> URL? {
        extractEmbeddedMediaTarget(fromHTML: html, baseURL: baseURL)?.url
    }

    /// Comprehensively extracts an embedded video stream, HLS playlist, or nested player/redirect URL
    /// from external Twitter/CDN wrapper pages:
    /// 1) `<source>` / `<video>` (`src` & lazy `data-src`/`data-video`/`data-mp4`/`data-hls`)
    /// 2) `<meta property="og:video*">` / `twitter:player:stream`
    /// 3) Inline JS player configs (JWPlayer/Video.js/DPlayer/ArtPlayer/Plyr/HLS.js), JSON-LD `contentUrl`,
    ///    JSON-escaped `https:\/\/...` URLs, and Base64 `atob(...)` video URLs (scored & quality-ranked)
    /// 4) Explicit download links (`<a ... download href="...">`)
    /// 5) Redirect / embed hops (`<meta http-equiv="refresh">`, `twitter:player`, `<iframe>`, JS `location.*`)
    static func extractEmbeddedMediaTarget(fromHTML html: String, baseURL: URL) -> ExtractedHTMLTarget? {
        guard !html.isEmpty else { return nil }
        let nsHTML = html as NSString
        let fullRange = NSRange(location: 0, length: nsHTML.length)

        // Priority 1: <source> / <video> tags (including lazy data-* attributes)
        let mediaTagPatterns: [String] = [
            #"<source\b[^>]*\b(?:src|data-src|data-video|data-video-url|data-mp4|data-file|data-hls)\s*=\s*(?:"([^"]+)"|'([^']+)')[^>]*>"#,
            #"<video\b[^>]*\b(?:src|data-src|data-video|data-video-url|data-mp4|data-file|data-hls)\s*=\s*(?:"([^"]+)"|'([^']+)')[^>]*>"#
        ]
        var tagFallback: ExtractedHTMLTarget?
        for (patternIndex, pattern) in mediaTagPatterns.enumerated() {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
                continue
            }
            for match in regex.matches(in: html, range: fullRange) {
                let rawTag = nsHTML.substring(with: match.range)
                guard let rawVal = firstCapturedGroup(in: match, source: nsHTML),
                      let resolved = normalizeCandidateURL(rawVal, baseURL: baseURL) else {
                    continue
                }
                let lowerTag = rawTag.lowercased()
                let lowerURL = resolved.absoluteString.lowercased()
                if isIgnoredMediaAsset(lowerTag: lowerTag, lowerURL: lowerURL) {
                    continue
                }
                if isHLSURL(resolved) || lowerTag.contains("mpegurl") {
                    if tagFallback == nil { tagFallback = .hlsStream(resolved) }
                    continue
                }
                if patternIndex == 0 {
                    if lowerTag.contains("video/") || hasVideoURLHint(lowerURL) {
                        return .directVideo(resolved)
                    }
                    if tagFallback == nil {
                        tagFallback = .directVideo(resolved)
                    }
                } else {
                    return .directVideo(resolved)
                }
            }
        }
        if let tagFallback {
            return tagFallback
        }

        // Priority 2: og:video / twitter:player:stream meta tags
        let metaVideoPatterns: [String] = [
            #"<meta\b[^>]*\b(?:property|name)\s*=\s*["'](?:og:video:secure_url|og:video:url|og:video|twitter:player:stream)["'][^>]*\bcontent\s*=\s*(?:"([^"]+)"|'([^']+)')[^>]*>"#,
            #"<meta\b[^>]*\bcontent\s*=\s*(?:"([^"]+)"|'([^']+)')[^>]*\b(?:property|name)\s*=\s*["'](?:og:video:secure_url|og:video:url|og:video|twitter:player:stream)["'][^>]*>"#
        ]
        var metaNestedFallback: URL?
        for pattern in metaVideoPatterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
                continue
            }
            for match in regex.matches(in: html, range: fullRange) {
                let rawTag = nsHTML.substring(with: match.range)
                guard let rawVal = firstCapturedGroup(in: match, source: nsHTML),
                      let resolved = normalizeCandidateURL(rawVal, baseURL: baseURL) else {
                    continue
                }
                let lowerURL = resolved.absoluteString.lowercased()
                if isIgnoredMediaAsset(lowerTag: rawTag.lowercased(), lowerURL: lowerURL) {
                    continue
                }
                if isHLSURL(resolved) {
                    return .hlsStream(resolved)
                }
                if looksLikeEmbedPlayerPage(resolved) && !hasVideoURLHint(lowerURL) {
                    if metaNestedFallback == nil { metaNestedFallback = resolved }
                    continue
                }
                return .directVideo(resolved)
            }
        }

        // Priority 3: Inline JS player configs, JSON-LD contentUrl, escaped JSON URLs & atob() URLs
        if let bestScriptTarget = extractBestScriptVideoTarget(fromHTML: html, baseURL: baseURL) {
            return bestScriptTarget
        }

        // Priority 4: Explicit download buttons / data-video-url attributes on arbitrary elements
        let anchorPatterns: [String] = [
            #"<a\b[^>]*\bdownload\b[^>]*\bhref\s*=\s*(?:"([^"]+)"|'([^']+)')[^>]*>"#,
            #"<a\b[^>]*\bhref\s*=\s*(?:"([^"]+)"|'([^']+)')[^>]*\bdownload\b[^>]*>"#,
            #"\b(?:data-video-url|data-mp4|data-hls|data-video-src)\s*=\s*(?:"([^"]+)"|'([^']+)')"#
        ]
        for pattern in anchorPatterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
                continue
            }
            for match in regex.matches(in: html, range: fullRange) {
                guard let rawVal = firstCapturedGroup(in: match, source: nsHTML),
                      let resolved = normalizeCandidateURL(rawVal, baseURL: baseURL) else {
                    continue
                }
                let lowerURL = resolved.absoluteString.lowercased()
                if isIgnoredMediaAsset(lowerTag: "", lowerURL: lowerURL) { continue }
                if isHLSURL(resolved) { return .hlsStream(resolved) }
                if hasVideoURLHint(lowerURL) || match.range.length > 0 {
                    return .directVideo(resolved)
                }
            }
        }

        if let metaNestedFallback {
            return .nestedPage(metaNestedFallback)
        }

        // Priority 5: Multi-hop redirects & embedded iframes (meta refresh, twitter:player, iframe, JS location)
        if let nestedURL = extractNestedPageOrRedirectURL(fromHTML: html, baseURL: baseURL) {
            return .nestedPage(nestedURL)
        }

        return nil
    }

    // MARK: - HTML Extraction Internals

    private static func extractBestScriptVideoTarget(fromHTML html: String, baseURL: URL) -> ExtractedHTMLTarget? {
        let nsHTML = html as NSString
        let fullRange = NSRange(location: 0, length: nsHTML.length)
        var candidates: [(url: URL, isHLS: Bool, score: Int)] = []
        var seen = Set<String>()

        func consider(_ rawValue: String, bonusScore: Int) {
            guard let resolved = normalizeCandidateURL(rawValue, baseURL: baseURL) else { return }
            let key = resolved.absoluteString
            guard !seen.contains(key) else { return }
            let lower = key.lowercased()
            if isIgnoredMediaAsset(lowerTag: "", lowerURL: lower) { return }
            let isHLS = isHLSURL(resolved)
            guard isHLS || hasVideoURLHint(lower) else { return }

            seen.insert(key)
            var score = bonusScore + (isHLS ? 70 : 100)
            if lower.contains("2160") || lower.contains("4k") { score += 35 }
            else if lower.contains("1080") { score += 30 }
            else if lower.contains("720") || lower.contains("hd") || lower.contains("high") { score += 20 }
            else if lower.contains("orig") || lower.contains("raw") || lower.contains("full") { score += 15 }

            if lower.contains("preview") || lower.contains("thumb") || lower.contains("sample")
                || lower.contains("trailer") || lower.contains("teaser") || lower.contains("preroll")
                || lower.contains("vast") || lower.contains("240p") || lower.contains("360p") {
                score -= 45
            }
            candidates.append((resolved, isHLS, score))
        }

        // 3a. Keyed JS/JSON video properties (including JSON-LD contentUrl, JWPlayer/DPlayer/ArtPlayer/Video.js)
        let keyedPattern = #"(?:["']?(?:contentUrl|video_url|videoUrl|playUrl|play_url|streamUrl|stream_url|mediaUrl|media_url|mp4Url|mp4_url|hlsUrl|hls_url|downloadUrl|download_url|file|src|source|mp4|hls|hd|sd)["']?\s*:\s*)(?:"([^"<>]{8,1200})"|'([^'<>]{8,1200})')"#
        if let regex = try? NSRegularExpression(pattern: keyedPattern, options: [.caseInsensitive]) {
            for match in regex.matches(in: html, range: fullRange) {
                if let rawVal = firstCapturedGroup(in: match, source: nsHTML) {
                    consider(rawVal, bonusScore: 25)
                }
            }
        }

        // 3b. Direct / JSON-escaped video URLs anywhere in scripts or inline JSON
        let urlPattern = #"https?(?:\\?:/\\?/|://)[^\s"'<>\\`]+?(?:\.(?:mp4|m3u8|mov|m4v|webm|mkv|flv|ts)|/(?:raw|video|stream|play)/\?[^\s"'<>\\`]*\.(?:mp4|m3u8|mov|webm))[^\s"'<>\\`]*"#
        if let regex = try? NSRegularExpression(pattern: urlPattern, options: [.caseInsensitive]) {
            for match in regex.matches(in: html, range: fullRange) {
                let raw = nsHTML.substring(with: match.range)
                consider(raw, bonusScore: 10)
            }
        }

        // 3c. Base64 atob("...") encoded direct video/m3u8 URLs
        let atobPattern = #"atob\(\s*["']([A-Za-z0-9+/=_-]{16,1000})["']\s*\)"#
        if let regex = try? NSRegularExpression(pattern: atobPattern, options: [.caseInsensitive]) {
            for match in regex.matches(in: html, range: fullRange) {
                if let b64 = firstCapturedGroup(in: match, source: nsHTML),
                   let data = Data(base64Encoded: b64),
                   let decoded = String(data: data, encoding: .utf8) {
                    consider(decoded, bonusScore: 20)
                }
            }
        }

        guard let best = candidates.max(by: { $0.score < $1.score }) else {
            return nil
        }
        return best.isHLS ? .hlsStream(best.url) : .directVideo(best.url)
    }

    private static func extractNestedPageOrRedirectURL(fromHTML html: String, baseURL: URL) -> URL? {
        let nsHTML = html as NSString
        let fullRange = NSRange(location: 0, length: nsHTML.length)

        let patterns: [String] = [
            // <meta http-equiv="refresh" content="0; url=https://...">
            #"<meta\b[^>]*http-equiv\s*=\s*["']refresh["'][^>]*content\s*=\s*["'][^"']*?\burl\s*=\s*([^"'>\s;]+)[^"']*["'][^>]*>"#,
            // <meta name/property="twitter:player" content="https://...">
            #"<meta\b[^>]*\b(?:property|name)\s*=\s*["']twitter:player["'][^>]*\bcontent\s*=\s*(?:"([^"]+)"|'([^']+)')[^>]*>"#,
            #"<meta\b[^>]*\bcontent\s*=\s*(?:"([^"]+)"|'([^']+)')[^>]*\b(?:property|name)\s*=\s*["']twitter:player["'][^>]*>"#,
            // <iframe src="...">
            #"<iframe\b[^>]*\b(?:src|data-src)\s*=\s*(?:"([^"]+)"|'([^']+)')[^>]*>"#,
            // JS redirect: window.location / location.href / location.replace(...)
            #"(?:window\.|top\.)?location(?:\.href)?\s*=\s*(?:"([^"]{8,800})"|'([^']{8,800})')"#,
            #"(?:window\.|top\.)?location\.replace\(\s*(?:"([^"]{8,800})"|'([^']{8,800})')\s*\)"#
        ]

        let blockedIframeHosts = [
            "doubleclick.net", "googlesyndication.com", "googletagmanager.com",
            "google-analytics.com", "recaptcha.net", "google.com/recaptcha",
            "hcaptcha.com", "challenges.cloudflare.com", "facebook.com/plugins",
            "platform.twitter.com", "disqus.com", "about:blank"
        ]

        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
                continue
            }
            for match in regex.matches(in: html, range: fullRange) {
                guard let rawVal = firstCapturedGroup(in: match, source: nsHTML),
                      let resolved = normalizeCandidateURL(rawVal, baseURL: baseURL) else {
                    continue
                }
                let lower = resolved.absoluteString.lowercased()
                if blockedIframeHosts.contains(where: { lower.contains($0) }) {
                    continue
                }
                if isIgnoredMediaAsset(lowerTag: "", lowerURL: lower) {
                    continue
                }
                return resolved
            }
        }
        return nil
    }

    private static func firstCapturedGroup(in match: NSTextCheckingResult, source: NSString) -> String? {
        for group in 1..<match.numberOfRanges {
            let r = match.range(at: group)
            if r.location != NSNotFound && r.length > 0 {
                return source.substring(with: r)
            }
        }
        return nil
    }

    private static func normalizeCandidateURL(_ raw: String, baseURL: URL) -> URL? {
        var unescaped = raw
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&#38;", with: "&")
            .replacingOccurrences(of: "&#x2F;", with: "/")
            .replacingOccurrences(of: "&#47;", with: "/")
            .replacingOccurrences(of: "\\/", with: "/")
            .replacingOccurrences(of: "\\u002F", with: "/")
            .replacingOccurrences(of: "\\u002f", with: "/")
            .replacingOccurrences(of: "\\u0026", with: "&")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        while let last = unescaped.last, (last == "\"" || last == "'" || last == ";" || last == "," || last == ")") {
            unescaped.removeLast()
        }
        guard !unescaped.isEmpty else { return nil }
        let lower = unescaped.lowercased()
        if lower.hasPrefix("blob:") || lower.hasPrefix("javascript:") || lower.hasPrefix("data:") || lower.hasPrefix("#") {
            return nil
        }
        guard let resolved = URL(string: unescaped, relativeTo: baseURL)?.absoluteURL,
              let scheme = resolved.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = resolved.host, !host.isEmpty,
              resolved.absoluteString != baseURL.absoluteString else {
            return nil
        }
        return resolved
    }

    private static func isIgnoredMediaAsset(lowerTag: String, lowerURL: String) -> Bool {
        if lowerTag.contains("audio/") { return true }
        let ignoredExtensions = [
            ".mp3", ".m4a", ".wav", ".aac", ".ogg", ".flac",
            ".jpg", ".jpeg", ".png", ".webp", ".gif", ".svg", ".ico", ".avif",
            ".css", ".js", ".mjs", ".woff", ".woff2", ".ttf", ".vtt", ".srt", ".ass", ".xml"
        ]
        if let pathPart = lowerURL.split(separator: "?").first {
            let p = String(pathPart)
            if ignoredExtensions.contains(where: { p.hasSuffix($0) }) {
                return true
            }
        }
        return false
    }

    private static func hasVideoURLHint(_ lowerURL: String) -> Bool {
        let videoExts = [".mp4", ".mov", ".m4v", ".webm", ".mkv", ".flv", ".ts", ".m3u8"]
        if let pathPart = lowerURL.split(separator: "?").first {
            let p = String(pathPart)
            if videoExts.contains(where: { p.hasSuffix($0) }) {
                return true
            }
        }
        return videoExts.contains(where: { lowerURL.contains($0) })
    }

    private static func looksLikeEmbedPlayerPage(_ url: URL) -> Bool {
        let path = url.path.lowercased()
        return path.contains("/embed")
            || path.contains("/player")
            || path.hasSuffix(".html")
            || path.hasSuffix(".htm")
            || path.hasSuffix(".php")
    }

    static func resolveFileName(
        url: URL,
        suggestedFilename: String?,
        mimeType: String?
    ) -> (fileName: String, isVideo: Bool) {
        let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        let queryFormat = queryItems?
            .first(where: { $0.name.lowercased() == "format" })?
            .value?
            .lowercased()

        let queryFileName: String? = {
            let candidateKeys: Set<String> = ["f", "file", "filename", "name", "download"]
            guard let items = queryItems else { return nil }
            for item in items where candidateKeys.contains(item.name.lowercased()) {
                guard let raw = item.value?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !raw.isEmpty else { continue }
                let leaf = (raw as NSString).lastPathComponent
                let ext = (leaf as NSString).pathExtension.lowercased()
                if !ext.isEmpty && MediaFileClassifier.classifyForFolderSync(fileURL: URL(fileURLWithPath: "/tmp/x.\(ext)")) != nil {
                    return leaf
                }
            }
            return nil
        }()

        let mimeExt = extensionForMimeType(mimeType)

        let rawCandidate: String = {
            let last = url.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
            let lastExt = (last as NSString).pathExtension.lowercased()
            let lastHasMediaExt = !lastExt.isEmpty
                && MediaFileClassifier.classifyForFolderSync(fileURL: URL(fileURLWithPath: "/tmp/x.\(lastExt)")) != nil

            if let suggested = suggestedFilename?.trimmingCharacters(in: .whitespacesAndNewlines),
               !suggested.isEmpty,
               suggested.lowercased() != "unknown" {
                let sugNS = suggested as NSString
                let sugExt = sugNS.pathExtension.lowercased()
                let sugStem = sugNS.deletingPathExtension
                let sugHasMediaExt = !sugExt.isEmpty
                    && MediaFileClassifier.classifyForFolderSync(fileURL: URL(fileURLWithPath: "/tmp/x.\(sugExt)")) != nil
                let isSynthesizedFromBarePath = !lastHasMediaExt && !last.isEmpty && sugStem.caseInsensitiveCompare(last) == .orderedSame
                if let queryFileName, isSynthesizedFromBarePath {
                    return queryFileName
                }
                if sugHasMediaExt || queryFileName == nil {
                    return suggested
                }
            }
            if lastHasMediaExt {
                return last
            }
            if let queryFileName {
                return queryFileName
            }
            if !last.isEmpty && last != "/" {
                return last
            }
            return "download_\(Int(Date().timeIntervalSince1970))"
        }()

        let nsCandidate = rawCandidate as NSString
        let candidateExt = nsCandidate.pathExtension.lowercased()
        let validKnownExt = (!candidateExt.isEmpty && MediaFileClassifier.classifyForFolderSync(fileURL: URL(fileURLWithPath: "/tmp/x.\(candidateExt)")) != nil)
            ? candidateExt
            : nil

        let finalExt = validKnownExt ?? queryFormat ?? mimeExt ?? "mp4"
        let stem = candidateExt.isEmpty ? rawCandidate : nsCandidate.deletingPathExtension

        let cleanName = FilenameSanitizer.sanitizeFileName(
            "\(stem).\(finalExt)",
            fallbackStem: "download_\(Int(Date().timeIntervalSince1970))",
            fallbackExtension: finalExt
        )

        let classified = MediaFileClassifier.classifyForFolderSync(fileURL: URL(fileURLWithPath: "/tmp/\(cleanName)"))
        let isVideo: Bool
        if let classified {
            isVideo = (classified == .video)
        } else if let mime = mimeType?.lowercased() {
            isVideo = mime.hasPrefix("video/")
        } else {
            isVideo = ["mp4", "mov", "m4v", "3gp"].contains(finalExt)
        }

        return (cleanName, isVideo)
    }

    static func extensionForMimeType(_ mimeType: String?) -> String? {
        guard let rawMime = mimeType?.split(separator: ";").first else { return nil }
        let mime = rawMime.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch mime {
        case "video/mp4": return "mp4"
        case "video/quicktime": return "mov"
        case "video/x-m4v": return "m4v"
        case "video/3gpp": return "3gp"
        case "video/webm": return "webm"
        case "video/x-matroska": return "mkv"
        case "video/x-flv": return "flv"
        case "video/x-msvideo", "video/avi": return "avi"
        case "video/mp2t": return "ts"
        case "video/x-ms-wmv": return "wmv"
        case "video/mpeg": return "mpg"
        case "video/ogg": return "ogv"
        case "image/jpeg", "image/jpg": return "jpg"
        case "image/png": return "png"
        case "image/heic": return "heic"
        case "image/heif": return "heif"
        case "image/webp": return "webp"
        case "image/gif": return "gif"
        case "image/tiff": return "tiff"
        default:
            if let utType = UTType(mimeType: mime),
               let ext = utType.preferredFilenameExtension,
               !ext.isEmpty {
                return ext.lowercased()
            }
            return nil
        }
    }
}
