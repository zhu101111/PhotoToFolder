import Foundation

enum XiaohongshuPostResolveError: LocalizedError {
    case notAXiaohongshuNoteURL
    case loginRequiredOrRestricted(String)
    case noMediaInNote
    case networkFailure(String)

    var errorDescription: String? {
        switch self {
        case .notAXiaohongshuNoteURL:
            return "该链接不是小红书笔记或分享短链地址。"
        case .loginRequiredOrRestricted(let detail):
            return "该小红书笔记需登录或触发风控（\(detail)），请点右侧「浏览器」在内置浏览器中打开提取。"
        case .noMediaInNote:
            return "未从该小红书笔记中解析出可下载的图片、实况照片或视频。"
        case .networkFailure(let detail):
            return "无法获取小红书笔记页面，请检查网络连接后重试（\(detail)）。"
        }
    }
}

final class XiaohongshuPostResolver {
    private static let mobileSafariUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
    private static let defaultReferer = "https://www.xiaohongshu.com/"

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

    // MARK: - URL Classification

    /// Returns true for Xiaohongshu share short links (xhslink.cn / xhslink.com / xhs.cn)
    /// and specific note URLs (/discovery/item/<id>, /explore/<id>, /user/profile/<uid>/<id>).
    /// Home / explore feed pages without a note ID return false so they stay routed to the browser.
    static func isXiaohongshuNoteURL(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        let parts = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }

        if host == "xhslink.cn" || host.hasSuffix(".xhslink.cn")
            || host == "xhslink.com" || host.hasSuffix(".xhslink.com")
            || host == "xhs.cn" || host.hasSuffix(".xhs.cn") {
            return !parts.isEmpty
        }

        if host == "xiaohongshu.com" || host.hasSuffix(".xiaohongshu.com") {
            if parts.count >= 3,
               parts[0].lowercased() == "discovery",
               parts[1].lowercased() == "item",
               !parts[2].isEmpty {
                return true
            }
            if parts.count >= 2,
               parts[0].lowercased() == "explore",
               !parts[1].isEmpty {
                return true
            }
            if parts.count >= 4,
               parts[0].lowercased() == "user",
               parts[1].lowercased() == "profile",
               !parts[3].isEmpty {
                return true
            }
        }

        return false
    }

    // MARK: - Network Resolution

    func resolve(url: URL) async throws -> XResolvedPost {
        guard Self.isXiaohongshuNoteURL(url) else {
            throw XiaohongshuPostResolveError.notAXiaohongshuNoteURL
        }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18)
        request.setValue(Self.mobileSafariUA, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        request.setValue("zh-CN,zh-Hans;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw XiaohongshuPostResolveError.networkFailure(error.localizedDescription)
        }

        if let http = response as? HTTPURLResponse {
            if http.statusCode == 401 || http.statusCode == 403 || http.statusCode == 461 || http.statusCode == 471 {
                throw XiaohongshuPostResolveError.loginRequiredOrRestricted("HTTP \(http.statusCode)")
            }
            guard (200...299).contains(http.statusCode) else {
                throw XiaohongshuPostResolveError.networkFailure("HTTP \(http.statusCode)")
            }
        }

        guard let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1),
              !html.isEmpty else {
            throw XiaohongshuPostResolveError.networkFailure("返回页面内容为空")
        }

        return try Self.parseInitialStateHTML(html, originalURL: url, finalURL: response.url)
    }

    // MARK: - Pure Static SSR State Parsers (Unit Testable)

    static func parseInitialStateHTML(
        _ html: String,
        originalURL: URL,
        finalURL: URL?
    ) throws -> XResolvedPost {
        if let finalPath = finalURL?.path.lowercased(),
           finalPath == "/login"
            || finalPath.hasPrefix("/login/")
            || finalPath.contains("captcha")
            || finalPath.contains("/website-login/") {
            throw XiaohongshuPostResolveError.loginRequiredOrRestricted("重定向至登录或验证页")
        }

        guard let rawState = extractInitialStateJSON(from: html) else {
            throw XiaohongshuPostResolveError.loginRequiredOrRestricted("页面未包含笔记状态数据")
        }

        let sanitized = sanitizeJavaScriptJSON(rawState)
        guard let jsonData = sanitized.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
            throw XiaohongshuPostResolveError.loginRequiredOrRestricted("笔记状态数据格式异常")
        }

        guard let note = locateNoteDictionary(in: root) else {
            throw XiaohongshuPostResolveError.loginRequiredOrRestricted("未解析到笔记正文内容")
        }

        let noteId = extractNoteId(from: note, finalURL: finalURL)
        let title = (note["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let desc = (note["desc"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let combinedText: String = {
            if !title.isEmpty && !desc.isEmpty && !desc.hasPrefix(title) {
                return "\(title)\n\(desc)"
            }
            return title.isEmpty ? desc : title
        }()

        let userDict = note["user"] as? [String: Any]
        let rawAuthor = (userDict?["nickName"] as? String)
            ?? (userDict?["nickname"] as? String)
            ?? ""
        let authorName = rawAuthor.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "小红书作者" : rawAuthor.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanAuthorForFile = FilenameSanitizer.sanitizeFolderName(authorName, fallback: "xhs")
        let shortAuthorPrefix = String(cleanAuthorForFile.prefix(16))

        let rawImages = (note["imageList"] as? [[String: Any]])
            ?? (note["image_list"] as? [[String: Any]])
            ?? (note["imagesList"] as? [[String: Any]])
            ?? []

        let coverThumbURL: URL? = rawImages.first.flatMap { extractBestSignedImageURL(from: $0) }
        var mediaItems: [XResolvedMediaItem] = []

        // 1. Video extraction (if note has video stream or originVideoKey)
        if let videoDict = note["video"] as? [String: Any] {
            let videoVariants = extractVideoVariants(from: videoDict)
            if let bestVideo = videoVariants.first {
                let durationSec = extractVideoDurationSeconds(from: videoDict)
                let fallbackVideoURL = videoVariants.count > 1 ? videoVariants[1].url : nil
                let fileName = FilenameSanitizer.sanitizeFileName(
                    "xhs_\(shortAuthorPrefix)_\(noteId)_01.mp4",
                    fallbackStem: "xhs_\(noteId)_01",
                    fallbackExtension: "mp4"
                )
                let qualityOptions = videoVariants.map { variant -> XMediaQualityOption in
                    XMediaQualityOption(label: variant.label, url: variant.url, bitrate: variant.bitrate)
                }
                mediaItems.append(XResolvedMediaItem(
                    id: "xhs_\(noteId)_vid",
                    mediaURL: bestVideo.url,
                    pairedVideoURL: nil,
                    fallbackURL: fallbackVideoURL,
                    overrideReferer: defaultReferer,
                    thumbnailURL: coverThumbURL,
                    isVideo: true,
                    width: bestVideo.width,
                    height: bestVideo.height,
                    durationSeconds: durationSec,
                    suggestedFileName: fileName,
                    qualityOptions: qualityOptions
                ))
            }
        }

        // 2. Image & Live Photo extraction (skip cover-only imageList when note is a video note)
        let noteType = (note["type"] as? String ?? "").lowercased()
        let isPureVideoNote = (noteType == "video" && !mediaItems.isEmpty)

        if !isPureVideoNote {
            for (idx, img) in rawImages.enumerated() {
                let signedURL = extractBestSignedImageURL(from: img)
                let originalURL = losslessOriginalImageURL(fileId: img["fileId"] as? String ?? img["file_id"] as? String)
                guard let primaryURL = originalURL ?? signedURL else { continue }

                var qualityOptions: [XMediaQualityOption] = []
                if let originalURL, let signedURL, originalURL != signedURL {
                    qualityOptions.append(XMediaQualityOption(label: "原图 (无水印)", url: originalURL, bitrate: nil))
                    qualityOptions.append(XMediaQualityOption(label: "高清 (1080p)", url: signedURL, bitrate: nil))
                } else {
                    qualityOptions.append(XMediaQualityOption(label: "原图", url: primaryURL, bitrate: nil))
                }

                let fallbackURL: URL? = (originalURL != nil && signedURL != nil && originalURL != signedURL)
                    ? signedURL
                    : nil

                let isLiveFlag = (img["livePhoto"] as? Bool == true) || (img["live_photo"] as? Bool == true)
                let pairedVideoURL: URL? = isLiveFlag
                    ? extractStreamCandidates(from: img["stream"] as? [String: Any]).first?.url
                    : nil

                let width = intValue(img["width"])
                let height = intValue(img["height"])
                let fileName = FilenameSanitizer.sanitizeFileName(
                    String(format: "xhs_%@_%@_%02d.jpg", shortAuthorPrefix, noteId, idx + 1),
                    fallbackStem: String(format: "xhs_%@_%02d", noteId, idx + 1),
                    fallbackExtension: "jpg"
                )

                mediaItems.append(XResolvedMediaItem(
                    id: "xhs_\(noteId)_img_\(idx)",
                    mediaURL: primaryURL,
                    pairedVideoURL: pairedVideoURL,
                    fallbackURL: fallbackURL,
                    overrideReferer: defaultReferer,
                    thumbnailURL: signedURL ?? primaryURL,
                    isVideo: false,
                    width: width,
                    height: height,
                    durationSeconds: nil,
                    suggestedFileName: fileName,
                    qualityOptions: qualityOptions
                ))
            }
        }

        guard !mediaItems.isEmpty else {
            throw XiaohongshuPostResolveError.noMediaInNote
        }

        let publishedAt = extractNotePublishDate(from: note)

        return XResolvedPost(
            tweetId: noteId,
            authorName: authorName,
            authorScreenName: authorName,
            text: combinedText,
            originalURL: originalURL,
            providerName: "小红书直连解析",
            mediaItems: mediaItems,
            platform: .xiaohongshu,
            publishedAt: publishedAt
        )
    }

    static func extractInitialStateJSON(from html: String) -> String? {
        guard let markerRange = html.range(of: "window.__INITIAL_STATE__")
            ?? html.range(of: "__INITIAL_STATE__") else {
            return nil
        }

        var idx = markerRange.upperBound
        while idx < html.endIndex && html[idx] != "=" {
            idx = html.index(after: idx)
        }
        guard idx < html.endIndex else { return nil }
        idx = html.index(after: idx)

        while idx < html.endIndex && html[idx] != "{" {
            idx = html.index(after: idx)
        }
        guard idx < html.endIndex else { return nil }

        let start = idx
        var depth = 0
        var inString = false
        var escaped = false

        while idx < html.endIndex {
            let ch = html[idx]
            if inString {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inString = false
                }
            } else {
                if ch == "\"" {
                    inString = true
                } else if ch == "{" {
                    depth += 1
                } else if ch == "}" {
                    depth -= 1
                    if depth == 0 {
                        let end = html.index(after: idx)
                        return String(html[start..<end])
                    }
                }
            }
            idx = html.index(after: idx)
        }

        return nil
    }

    /// Replaces bare JavaScript `undefined` tokens outside JSON strings with `null`.
    static func sanitizeJavaScriptJSON(_ raw: String) -> String {
        let chars = Array(raw)
        let count = chars.count
        let target = Array("undefined")
        let targetLen = target.count

        var out: [Character] = []
        out.reserveCapacity(count)

        var i = 0
        var inString = false
        var escaped = false

        func isIdentifierChar(_ c: Character) -> Bool {
            c.isLetter || c.isNumber || c == "_" || c == "$"
        }

        while i < count {
            let ch = chars[i]
            if inString {
                out.append(ch)
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inString = false
                }
                i += 1
                continue
            }

            if ch == "\"" {
                inString = true
                out.append(ch)
                i += 1
                continue
            }

            if ch == "u", i + targetLen <= count {
                let prevOK = (i == 0) || !isIdentifierChar(chars[i - 1])
                let nextOK = (i + targetLen == count) || !isIdentifierChar(chars[i + targetLen])
                if prevOK && nextOK {
                    var matched = true
                    for j in 0..<targetLen where chars[i + j] != target[j] {
                        matched = false
                        break
                    }
                    if matched {
                        out.append(contentsOf: "null")
                        i += targetLen
                        continue
                    }
                }
            }

            out.append(ch)
            i += 1
        }

        return String(out)
    }

    static func normalizeMediaURL(_ raw: String?) -> URL? {
        guard var trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        if trimmed.hasPrefix("//") {
            trimmed = "https:" + trimmed
        }
        guard var comps = URLComponents(string: trimmed),
              let scheme = comps.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = comps.host?.lowercased(),
              !host.isEmpty else {
            return nil
        }
        if scheme == "http" && (host.hasSuffix("xhscdn.com") || host.hasSuffix("xiaohongshu.com")) {
            comps.scheme = "https"
        }
        return comps.url
    }

    static func losslessOriginalImageURL(fileId: String?) -> URL? {
        guard let raw = fileId?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        let clean = raw.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !clean.isEmpty, !clean.contains(" "), !clean.contains("://") else {
            return nil
        }
        return URL(string: "https://ci.xiaohongshu.com/\(clean)")
    }

    // MARK: - Private Helpers

    private struct StreamCandidate {
        let url: URL
        let label: String
        let bitrate: Int?
        let width: Int?
        let height: Int?
        let codecPriority: Int
    }

    private static func locateNoteDictionary(in root: [String: Any]) -> [String: Any]? {
        // 1. Mobile H5 shape: noteData.data.noteData
        if let noteDataRoot = root["noteData"] as? [String: Any] {
            if let dataObj = noteDataRoot["data"] as? [String: Any],
               let inner = dataObj["noteData"] as? [String: Any],
               hasMediaPayload(inner) {
                return inner
            }
            if hasMediaPayload(noteDataRoot) {
                return noteDataRoot
            }
        }

        // 2. Desktop web shape: note.noteDetailMap.<noteId>.note
        if let noteRoot = root["note"] as? [String: Any],
           let detailMap = noteRoot["noteDetailMap"] as? [String: Any] {
            for (_, value) in detailMap {
                if let entry = value as? [String: Any] {
                    if let innerNote = entry["note"] as? [String: Any], hasMediaPayload(innerNote) {
                        return innerNote
                    }
                    if let innerCard = (entry["noteCard"] as? [String: Any]) ?? (entry["note_card"] as? [String: Any]),
                       hasMediaPayload(innerCard) {
                        return innerCard
                    }
                }
            }
        }

        // 3. Fallback: noteData.normalNotePreloadData
        if let noteDataRoot = root["noteData"] as? [String: Any],
           let preload = noteDataRoot["normalNotePreloadData"] as? [String: Any],
           hasMediaPayload(preload) {
            return preload
        }

        return nil
    }

    private static func hasMediaPayload(_ dict: [String: Any]) -> Bool {
        if let list = dict["imageList"] as? [Any], !list.isEmpty { return true }
        if let list = dict["image_list"] as? [Any], !list.isEmpty { return true }
        if let list = dict["imagesList"] as? [Any], !list.isEmpty { return true }
        if let video = dict["video"] as? [String: Any], !video.isEmpty { return true }
        return false
    }

    private static func extractNoteId(from note: [String: Any], finalURL: URL?) -> String {
        for key in ["noteId", "note_id", "id"] {
            if let val = note[key] as? String, !val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return val.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        if let parts = finalURL?.pathComponents.filter({ $0 != "/" && !$0.isEmpty }),
           let last = parts.last,
           !last.isEmpty {
            return last
        }
        return "note"
    }

    private static func extractBestSignedImageURL(from img: [String: Any]) -> URL? {
        for key in ["urlDefault", "url_default", "url", "urlSizeLarge", "urlPre"] {
            if let url = normalizeMediaURL(img[key] as? String) {
                return url
            }
        }
        if let infoList = img["infoList"] as? [[String: Any]], !infoList.isEmpty {
            if let preferred = infoList.first(where: {
                let scene = ($0["imageScene"] as? String ?? "").uppercased()
                return scene == "WB_DFT" || scene == "H5_DTL"
            }), let url = normalizeMediaURL(preferred["url"] as? String) {
                return url
            }
            for info in infoList.reversed() {
                if let url = normalizeMediaURL(info["url"] as? String) {
                    return url
                }
            }
        }
        return nil
    }

    private static func extractVideoVariants(from videoDict: [String: Any]) -> [StreamCandidate] {
        var candidates: [StreamCandidate] = []
        var seen = Set<String>()

        if let media = videoDict["media"] as? [String: Any],
           let stream = media["stream"] as? [String: Any] {
            for item in extractStreamCandidates(from: stream) {
                let key = item.url.absoluteString
                if !seen.contains(key) {
                    seen.insert(key)
                    candidates.append(item)
                }
            }
        }

        if let consumer = videoDict["consumer"] as? [String: Any],
           let originKey = (consumer["originVideoKey"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !originKey.isEmpty {
            let cleanKey = originKey.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if let originURL = URL(string: "https://sns-video-bd.xhscdn.com/\(cleanKey)"),
               !seen.contains(originURL.absoluteString) {
                seen.insert(originURL.absoluteString)
                candidates.insert(StreamCandidate(
                    url: originURL,
                    label: "原画无水印",
                    bitrate: nil,
                    width: nil,
                    height: nil,
                    codecPriority: 4
                ), at: 0)
            }
        }

        return candidates
    }

    private static func extractStreamCandidates(from stream: [String: Any]?) -> [StreamCandidate] {
        guard let stream else { return [] }
        let groups: [(key: String, codecName: String, priority: Int)] = [
            ("h264", "H.264", 3),
            ("h265", "HEVC", 2),
            ("av1", "AV1", 1)
        ]

        var list: [StreamCandidate] = []
        var seen = Set<String>()

        for group in groups {
            guard let items = stream[group.key] as? [[String: Any]] else { continue }
            for item in items {
                let backupFirst = (item["backupUrls"] as? [String])?.first
                    ?? (item["backup_urls"] as? [String])?.first
                guard let url = normalizeMediaURL(
                    (item["masterUrl"] as? String)
                        ?? (item["master_url"] as? String)
                        ?? backupFirst
                ) else { continue }

                let key = url.absoluteString
                guard !seen.contains(key) else { continue }
                seen.insert(key)

                let width = intValue(item["width"])
                let height = intValue(item["height"])
                let bitrate = intValue(item["videoBitrate"]) ?? intValue(item["avgBitrate"])

                var labelParts: [String] = []
                if let w = width, let h = height, w > 0, h > 0 {
                    labelParts.append("\(min(w, h))p (\(w)×\(h))")
                } else {
                    labelParts.append("高清视频")
                }
                labelParts.append(group.codecName)
                if let br = bitrate, br > 0 {
                    if br >= 1_000_000 {
                        labelParts.append(String(format: "%.1f Mbps", Double(br) / 1_000_000.0))
                    } else {
                        labelParts.append("\(br / 1000) kbps")
                    }
                }

                list.append(StreamCandidate(
                    url: url,
                    label: labelParts.joined(separator: " · "),
                    bitrate: bitrate,
                    width: width,
                    height: height,
                    codecPriority: group.priority
                ))
            }
        }

        list.sort { lhs, rhs in
            let lArea = (lhs.width ?? 0) * (lhs.height ?? 0)
            let rArea = (rhs.width ?? 0) * (rhs.height ?? 0)
            if lArea != rArea { return lArea > rArea }
            if lhs.codecPriority != rhs.codecPriority { return lhs.codecPriority > rhs.codecPriority }
            return (lhs.bitrate ?? 0) > (rhs.bitrate ?? 0)
        }

        return list
    }

    private static func extractVideoDurationSeconds(from videoDict: [String: Any]) -> Double? {
        if let capa = videoDict["capa"] as? [String: Any],
           let dur = doubleValue(capa["duration"]), dur > 0 {
            return dur > 3600 ? dur / 1000.0 : dur
        }
        if let media = videoDict["media"] as? [String: Any],
           let inner = media["video"] as? [String: Any],
           let dur = doubleValue(inner["duration"]), dur > 0 {
            return dur > 3600 ? dur / 1000.0 : dur
        }
        return nil
    }

    private static func extractNotePublishDate(from note: [String: Any]) -> Date? {
        for key in ["time", "lastUpdateTime", "last_update_time"] {
            if let raw = doubleValue(note[key]), raw > 0 {
                let seconds = raw > 1_000_000_000_000 ? raw / 1000.0 : raw
                if seconds >= 946_684_800 {
                    return Date(timeIntervalSince1970: seconds)
                }
            }
        }
        return nil
    }

    private static func intValue(_ any: Any?) -> Int? {
        if let i = any as? Int { return i }
        if let n = any as? NSNumber { return n.intValue }
        if let s = any as? String { return Int(s) }
        return nil
    }

    private static func doubleValue(_ any: Any?) -> Double? {
        if let d = any as? Double { return d }
        if let n = any as? NSNumber { return n.doubleValue }
        if let s = any as? String { return Double(s) }
        return nil
    }
}
