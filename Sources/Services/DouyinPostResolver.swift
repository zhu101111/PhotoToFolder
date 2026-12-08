import Foundation
import UIKit
import WebKit

enum DouyinPostResolveError: LocalizedError {
    case notADouyinPostURL
    case verificationOrLoginRequired(String)
    case noMediaInPost

    var errorDescription: String? {
        switch self {
        case .notADouyinPostURL:
            return "该链接不是抖音作品或分享短链地址。"
        case .verificationOrLoginRequired(let detail):
            return "未能免登录提取该抖音作品（\(detail)），请点右侧「浏览器」在内置浏览器中打开提取。"
        case .noMediaInPost:
            return "未从该抖音作品中解析出可下载的视频、图片或实况照片。"
        }
    }
}

final class DouyinPostResolver {
    private static let defaultReferer = "https://www.iesdouyin.com/"

    // MARK: - URL Classification & Normalization (Pure Static)

    /// Returns true for Douyin share short links (v.douyin.com/...) and specific video/note/slides URLs.
    /// Homepages and user profiles return false so they continue opening in the embedded browser.
    static func isDouyinPostURL(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        let parts = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }

        if host == "v.douyin.com" {
            return !parts.isEmpty
        }

        if host == "douyin.com" || host.hasSuffix(".douyin.com")
            || host == "iesdouyin.com" || host.hasSuffix(".iesdouyin.com") {
            return extractAwemeId(from: url) != nil
        }

        return false
    }

    static func extractAwemeId(from url: URL) -> String? {
        let parts = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
        let targetSegments: Set<String> = ["video", "note", "slides"]

        for idx in 0..<parts.count {
            if targetSegments.contains(parts[idx].lowercased()), idx + 1 < parts.count {
                let candidate = parts[idx + 1]
                if candidate.count >= 10 && candidate.allSatisfy(\.isNumber) {
                    return candidate
                }
            }
        }

        if let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems {
            for name in ["modal_id", "item_ids", "aweme_id"] {
                if let value = queryItems.first(where: { $0.name.lowercased() == name })?.value,
                   value.count >= 10,
                   value.allSatisfy(\.isNumber) {
                    return value
                }
            }
        }

        return nil
    }

    /// Converts desktop douyin.com/video/<id> or /note/<id> links into lightweight mobile iesdouyin.com share URLs
    /// that load /web/api/v2/aweme/iteminfo/ without desktop login walls, while keeping v.douyin.com links intact.
    static func mobileShareURL(for url: URL) -> URL {
        guard let host = url.host?.lowercased() else { return url }
        if host == "v.douyin.com" || host == "iesdouyin.com" || host.hasSuffix(".iesdouyin.com") {
            return url
        }
        guard let awemeId = extractAwemeId(from: url) else { return url }
        let lowerPath = url.path.lowercased()
        let kindSegment = (lowerPath.contains("/note/") || lowerPath.contains("/slides/")) ? "slides" : "video"
        return URL(string: "https://www.iesdouyin.com/share/\(kindSegment)/\(awemeId)/") ?? url
    }

    /// Returns the mobile slides share URL (`iesdouyin.com/share/slides/<id>/`) which triggers
    /// Douyin's official `slides.js` + `secsdk` to call `/web/api/v2/aweme/slidesinfo/`.
    static func mobileSlidesShareURL(for awemeId: String) -> URL? {
        guard awemeId.count >= 10, awemeId.allSatisfy(\.isNumber) else { return nil }
        return URL(string: "https://www.iesdouyin.com/share/slides/\(awemeId)/")
    }

    /// Returns the desktop Douyin note URL used to extract Live Photo motion videos when the mobile
    /// iesdouyin.com endpoint strips `images[].video` and returns static images only.
    static func desktopNoteURL(for awemeId: String) -> URL? {
        guard awemeId.count >= 10, awemeId.allSatisfy(\.isNumber) else { return nil }
        return URL(string: "https://www.douyin.com/note/\(awemeId)")
    }

    /// Parses Douyin's `/aweme/v1/web/aweme/detail/` (or `slidesinfo` / `iteminfo`) JSON directly in Swift,
    /// supporting single-image `image_info.live_photo`, mixed `image_post_info.images`, `images[].video`,
    /// `live_photo_info.video`, `bitRateList`, and normal videos.
    static func parseAwemeDetailJSON(_ data: Data, originalURL: URL) -> XResolvedPost? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        let aweme: [String: Any]? = {
            if let detail = root["aweme_detail"] as? [String: Any] { return detail }
            if let details = root["aweme_details"] as? [[String: Any]], let first = details.first { return first }
            if let items = root["item_list"] as? [[String: Any]], let first = items.first { return first }
            return nil
        }()
        guard let aweme else { return nil }

        let awemeId = stringValue(aweme["aweme_id"] ?? aweme["awemeId"]) ?? extractAwemeId(from: originalURL) ?? "douyin"
        let desc = (aweme["desc"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let authorDict = aweme["author"] as? [String: Any]
        let authorName = (authorDict?["nickname"] as? String ?? authorDict?["nickName"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let finalAuthor = (authorName?.isEmpty == false) ? authorName! : "抖音作者"
        let cleanAuthor = FilenameSanitizer.sanitizeFolderName(finalAuthor, fallback: "douyin")
        let shortAuthor = String(cleanAuthor.prefix(16))

        let publishedAt: Date? = {
            let raw = (aweme["create_time"] as? NSNumber)?.doubleValue
                ?? (aweme["createTime"] as? NSNumber)?.doubleValue
                ?? 0
            guard raw > 946_684_800 else { return nil }
            let seconds = raw > 1_000_000_000_000 ? raw / 1000.0 : raw
            return Date(timeIntervalSince1970: seconds)
        }()

        var mediaItems: [XResolvedMediaItem] = []

        // Path 1: single-image Live Photo under image_info.live_photo
        if let imageInfo = (aweme["image_info"] ?? aweme["imageInfo"]) as? [String: Any],
           let topLive = (imageInfo["live_photo"] ?? imageInfo["livePhoto"]) as? [String: Any] {
            let imgObj = (topLive["image"] as? [String: Any])
                ?? (aweme["images"] as? [[String: Any]])?.first
            if let imgObj,
               let imageURL = pickBestImageURL(from: imgObj),
               let liveVideoURL = extractLiveVideoURL(from: topLive) {
                let fileName = FilenameSanitizer.sanitizeFileName(
                    "dy_\(shortAuthor)_\(awemeId)_01.jpg",
                    fallbackStem: "dy_\(awemeId)_01",
                    fallbackExtension: "jpg"
                )
                mediaItems.append(XResolvedMediaItem(
                    id: "dy_\(awemeId)_img_0",
                    mediaURL: imageURL,
                    pairedVideoURL: liveVideoURL,
                    fallbackURL: nil,
                    overrideReferer: "https://www.douyin.com/",
                    thumbnailURL: imageURL,
                    isVideo: false,
                    width: nil,
                    height: nil,
                    durationSeconds: nil,
                    suggestedFileName: fileName,
                    qualityOptions: [XMediaQualityOption(label: "实况原件", url: imageURL, bitrate: nil)]
                ))
            }
        }

        // Path 2: image_post_info.images or images / imageList
        if mediaItems.isEmpty {
            let postInfo = (aweme["image_post_info"] ?? aweme["imagePostInfo"]) as? [String: Any]
            let rawImages = (postInfo?["images"] as? [[String: Any]])
                ?? (aweme["images"] as? [[String: Any]])
                ?? (aweme["imageList"] as? [[String: Any]])

            if let rawImages, !rawImages.isEmpty {
                for (idx, imgDict) in rawImages.enumerated() {
                    guard let imageURL = pickBestImageURL(from: imgDict) else { continue }
                    let liveVideoURL = extractLiveVideoURL(from: imgDict)
                    let fileName = FilenameSanitizer.sanitizeFileName(
                        String(format: "dy_%@_%@_%02d.jpg", shortAuthor, awemeId, idx + 1),
                        fallbackStem: String(format: "dy_%@_%02d", awemeId, idx + 1),
                        fallbackExtension: "jpg"
                    )
                    mediaItems.append(XResolvedMediaItem(
                        id: "dy_\(awemeId)_img_\(idx)",
                        mediaURL: imageURL,
                        pairedVideoURL: liveVideoURL,
                        fallbackURL: nil,
                        overrideReferer: "https://www.douyin.com/",
                        thumbnailURL: imageURL,
                        isVideo: false,
                        width: (imgDict["width"] as? NSNumber)?.intValue,
                        height: (imgDict["height"] as? NSNumber)?.intValue,
                        durationSeconds: nil,
                        suggestedFileName: fileName,
                        qualityOptions: [XMediaQualityOption(label: liveVideoURL != nil ? "实况原件" : "原图", url: imageURL, bitrate: nil)]
                    ))
                }
            }
        }

        // Path 3: standard video post
        if mediaItems.isEmpty, let videoDict = aweme["video"] as? [String: Any] {
            var variants: [(URL, Int?)] = []
            if let bitRates = (videoDict["bit_rate"] ?? videoDict["bitRate"] ?? videoDict["bitRateList"]) as? [[String: Any]] {
                for br in bitRates {
                    let rate = (br["bit_rate"] as? NSNumber)?.intValue ?? (br["bitRate"] as? NSNumber)?.intValue
                    if let u = extractVideoURLs(from: br["play_addr"] ?? br["playAddr"]).first {
                        variants.append((u, rate))
                    }
                }
            }
            let fallbackVideo = extractVideoURLs(from: videoDict["play_addr"] ?? videoDict["playAddr"]).first
            let qualityOptions: [XMediaQualityOption]
            if let primaryFallback = fallbackVideo ?? variants.first?.0 {
                qualityOptions = XPostResolver.buildVideoQualityOptions(
                    variants: variants,
                    fallbackURL: primaryFallback,
                    fallbackWidth: (videoDict["width"] as? NSNumber)?.intValue,
                    fallbackHeight: (videoDict["height"] as? NSNumber)?.intValue
                )
            } else {
                qualityOptions = []
            }
            if let primary = qualityOptions.first?.url {
                let thumb = (videoDict["cover"] as? [String: Any]).flatMap { pickBestImageURL(from: $0) }
                    ?? (videoDict["origin_cover"] as? [String: Any]).flatMap { pickBestImageURL(from: $0) }
                let fileName = FilenameSanitizer.sanitizeFileName(
                    "dy_\(shortAuthor)_\(awemeId)_01.mp4",
                    fallbackStem: "dy_\(awemeId)_01",
                    fallbackExtension: "mp4"
                )
                mediaItems.append(XResolvedMediaItem(
                    id: "dy_\(awemeId)_vid",
                    mediaURL: primary,
                    pairedVideoURL: nil,
                    fallbackURL: qualityOptions.count > 1 ? qualityOptions[1].url : nil,
                    overrideReferer: "https://www.douyin.com/",
                    thumbnailURL: thumb,
                    isVideo: true,
                    width: (videoDict["width"] as? NSNumber)?.intValue,
                    height: (videoDict["height"] as? NSNumber)?.intValue,
                    durationSeconds: nil,
                    suggestedFileName: fileName,
                    qualityOptions: qualityOptions
                ))
            }
        }

        guard !mediaItems.isEmpty else { return nil }

        return XResolvedPost(
            tweetId: awemeId,
            authorName: finalAuthor,
            authorScreenName: finalAuthor,
            text: desc.isEmpty ? "抖音作品 \(awemeId)" : desc,
            originalURL: originalURL,
            providerName: "抖音详情直连",
            mediaItems: mediaItems,
            platform: .douyin,
            publishedAt: publishedAt
        )
    }

    private static func stringValue(_ raw: Any?) -> String? {
        if let s = raw as? String, !s.isEmpty { return s }
        if let n = raw as? NSNumber { return n.stringValue }
        return nil
    }

    private static func isAudioOnlyURL(_ urlString: String) -> Bool {
        let lower = urlString.lowercased()
        return lower.contains(".mp3") || lower.contains(".m4a") || lower.contains(".aac") || lower.contains("ies-music")
    }

    private static func pickBestImageURL(from dict: [String: Any]) -> URL? {
        var rawStrings: [String] = []
        let listKeys = ["url_list", "urlList", "download_url_list", "downloadUrlList"]
        for key in listKeys {
            if let arr = dict[key] as? [String] {
                rawStrings.append(contentsOf: arr)
            }
        }
        for nestedKey in ["display_image", "displayImage", "origin_image", "originImage"] {
            if let nested = dict[nestedKey] as? [String: Any] {
                for key in listKeys {
                    if let arr = nested[key] as? [String] {
                        rawStrings.append(contentsOf: arr)
                    }
                }
            }
        }
        for singleKey in ["imageUrl", "originUrl", "url"] {
            if let s = dict[singleKey] as? String {
                rawStrings.append(s)
            }
        }

        let validURLs: [URL] = rawStrings.compactMap { raw in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://"),
                  let u = URL(string: trimmed) else { return nil }
            return u
        }
        if let nonWebp = validURLs.first(where: { !$0.absoluteString.lowercased().contains(".webp") }) {
            return nonWebp
        }
        return validURLs.first
    }

    private static func extractLiveVideoURL(from record: [String: Any]) -> URL? {
        var candidates: [URL] = []

        let videoContainer: [String: Any]? = (record["video"] as? [String: Any])
            ?? ((record["live_photo_info"] as? [String: Any])?["video"] as? [String: Any])
            ?? ((record["livePhotoInfo"] as? [String: Any])?["video"] as? [String: Any])

        if let videoContainer {
            if let bitRates = (videoContainer["bit_rate"] ?? videoContainer["bitRate"] ?? videoContainer["bitRateList"]) as? [[String: Any]] {
                let sorted = bitRates.sorted { lhs, rhs in
                    let l = (lhs["bit_rate"] as? NSNumber)?.intValue ?? (lhs["bitRate"] as? NSNumber)?.intValue ?? 0
                    let r = (rhs["bit_rate"] as? NSNumber)?.intValue ?? (rhs["bitRate"] as? NSNumber)?.intValue ?? 0
                    return l > r
                }
                for br in sorted {
                    candidates.append(contentsOf: extractVideoURLs(from: br["play_addr"] ?? br["playAddr"]))
                }
            }
            for key in ["play_addr", "playAddr", "play_addr_h264", "play_addr_265", "play_addr_lowbr", "download_addr", "downloadAddr"] {
                candidates.append(contentsOf: extractVideoURLs(from: videoContainer[key]))
            }
            if candidates.isEmpty {
                var budget = 180
                collectDeepDouyinVodURLs(from: videoContainer, into: &candidates, budget: &budget)
            }
        }

        for directKey in ["live_photo_url", "livePhotoUrl", "video_url", "videoUrl", "live_url_list", "live_url"] {
            candidates.append(contentsOf: extractVideoURLs(from: record[directKey]))
        }

        if let preferred = candidates.first(where: {
            let h = ($0.host ?? "").lowercased()
            return h.contains("douyinvod.com") || h.contains("bytecdn.cn") || h.contains("zjcdn.com") || h.contains("douyinvideo.net")
        }) {
            return preferred
        }
        return candidates.first
    }

    private static func extractVideoURLs(from node: Any?) -> [URL] {
        guard let node else { return [] }
        var out: [URL] = []
        if let str = node as? String {
            let clean = str.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "playwm", with: "play")
            if (clean.hasPrefix("http://") || clean.hasPrefix("https://")),
               !isAudioOnlyURL(clean),
               let u = URL(string: clean) {
                out.append(u)
            }
        } else if let arr = node as? [Any] {
            for item in arr {
                out.append(contentsOf: extractVideoURLs(from: item))
            }
        } else if let dict = node as? [String: Any] {
            for key in ["url_list", "urlList", "src", "url"] {
                out.append(contentsOf: extractVideoURLs(from: dict[key]))
            }
        }
        return out
    }

    private static func collectDeepDouyinVodURLs(from node: Any?, into out: inout [URL], budget: inout Int) {
        guard let node, budget > 0 else { return }
        budget -= 1
        if let str = node as? String {
            let lower = str.lowercased()
            if (lower.hasPrefix("http://") || lower.hasPrefix("https://")),
               !isAudioOnlyURL(lower),
               (lower.contains("douyinvod.com") || lower.contains("bytecdn.cn") || lower.contains("douyinvideo.net") || lower.contains("zjcdn.com")),
               let u = URL(string: str.replacingOccurrences(of: "playwm", with: "play")) {
                out.append(u)
            }
        } else if let arr = node as? [Any] {
            for item in arr {
                collectDeepDouyinVodURLs(from: item, into: &out, budget: &budget)
            }
        } else if let dict = node as? [String: Any] {
            for (k, v) in dict {
                if k == "cover" || k == "origin_cover" || k == "dynamic_cover" { continue }
                collectDeepDouyinVodURLs(from: v, into: &out, budget: &budget)
            }
        }
    }

    static func imageResourceKey(for url: URL) -> String? {
        let path = url.path
        guard !path.isEmpty else { return nil }
        let base = path.components(separatedBy: "~").first ?? path
        return base.isEmpty ? nil : base
    }

    /// Merges Live Photo motion videos discovered on desktop `/note/<id>` into a mobile Stage-1 image post
    /// while preserving authoritative author, caption, and publish timestamp from Stage 1.
    static func mergeLivePhotoEnrichment(base: XResolvedPost, enrichment: XResolvedPost) -> XResolvedPost {
        let enrichedLiveItems = enrichment.mediaItems.filter { $0.pairedVideoURL != nil }
        guard !enrichedLiveItems.isEmpty else { return base }

        var liveVideoByKey: [String: URL] = [:]
        for item in enrichedLiveItems {
            if let key = imageResourceKey(for: item.mediaURL), let paired = item.pairedVideoURL {
                liveVideoByKey[key] = paired
            }
        }

        var matchedAny = false
        let mergedByMatch: [XResolvedMediaItem] = base.mediaItems.enumerated().map { idx, item in
            if item.pairedVideoURL != nil {
                return item
            }
            let matchedPaired: URL? = {
                if let key = imageResourceKey(for: item.mediaURL), let found = liveVideoByKey[key] {
                    return found
                }
                if base.mediaItems.count == enrichment.mediaItems.count,
                   let byIndex = enrichment.mediaItems[idx].pairedVideoURL {
                    return byIndex
                }
                if base.mediaItems.count == 1, enrichedLiveItems.count == 1 {
                    return enrichedLiveItems[0].pairedVideoURL
                }
                return nil
            }()

            guard let matchedPaired else { return item }
            matchedAny = true
            return XResolvedMediaItem(
                id: item.id,
                mediaURL: item.mediaURL,
                pairedVideoURL: matchedPaired,
                fallbackURL: item.fallbackURL,
                overrideReferer: "https://www.douyin.com/",
                thumbnailURL: item.thumbnailURL,
                isVideo: false,
                width: item.width,
                height: item.height,
                durationSeconds: item.durationSeconds,
                suggestedFileName: item.suggestedFileName,
                qualityOptions: item.qualityOptions
            )
        }

        let finalMedia: [XResolvedMediaItem] = matchedAny ? mergedByMatch : enrichment.mediaItems.enumerated().map { idx, item in
            let cleanAuthor = FilenameSanitizer.sanitizeFolderName(base.authorName, fallback: "douyin")
            let shortAuthor = String(cleanAuthor.prefix(16))
            let ext = item.isVideo ? "mp4" : "jpg"
            let fileName = FilenameSanitizer.sanitizeFileName(
                String(format: "dy_%@_%@_%02d.%@", shortAuthor, base.tweetId, idx + 1, ext),
                fallbackStem: String(format: "dy_%@_%02d", base.tweetId, idx + 1),
                fallbackExtension: ext
            )
            return XResolvedMediaItem(
                id: item.id,
                mediaURL: item.mediaURL,
                pairedVideoURL: item.pairedVideoURL,
                fallbackURL: item.fallbackURL,
                overrideReferer: "https://www.douyin.com/",
                thumbnailURL: item.thumbnailURL,
                isVideo: item.isVideo,
                width: item.width,
                height: item.height,
                durationSeconds: item.durationSeconds,
                suggestedFileName: fileName,
                qualityOptions: item.qualityOptions
            )
        }

        return XResolvedPost(
            tweetId: base.tweetId,
            authorName: base.authorName,
            authorScreenName: base.authorScreenName,
            text: base.text,
            originalURL: base.originalURL,
            providerName: base.providerName,
            mediaItems: finalMedia,
            platform: base.platform,
            publishedAt: base.publishedAt ?? enrichment.publishedAt
        )
    }

    /// Filters sniffed items to the requested Douyin aweme (avoiding unrelated recommended feed videos)
    /// and converts them into a unified `XResolvedPost`.
    static func buildResolvedPost(
        from capturedItems: [CapturedMediaItem],
        originalURL: URL,
        targetAwemeId: String?,
        allowDOMFallback: Bool = true
    ) -> XResolvedPost? {
        let nonEmpty = capturedItems.filter { item in
            item.platform == .douyin || item.platform == nil
        }
        guard !nonEmpty.isEmpty else { return nil }

        let matchingItems: [CapturedMediaItem]
        if let targetAwemeId, !targetAwemeId.isEmpty {
            let exactPrefix = "dy_\(targetAwemeId)_"
            let exact = nonEmpty.filter { $0.id.hasPrefix(exactPrefix) }
            if !exact.isEmpty {
                matchingItems = exact
            } else {
                // Accept DOM fallback only when explicitly permitted (prevents early poster <img> from beating API JSON).
                guard allowDOMFallback else { return nil }
                let domLive = nonEmpty.filter { $0.id.hasPrefix("dom_live_") && $0.pairedVideoURL != nil }
                if !domLive.isEmpty {
                    matchingItems = domLive
                } else {
                    let domOnly = nonEmpty.filter { $0.id.hasPrefix("dom_") }
                    guard !domOnly.isEmpty else { return nil }
                    matchingItems = domOnly
                }
            }
        } else {
            let apiItems = nonEmpty.filter { $0.id.hasPrefix("dy_") }
            if let firstApi = apiItems.first, let inferredPrefix = awemeIdPrefix(from: firstApi.id) {
                matchingItems = apiItems.filter { $0.id.hasPrefix(inferredPrefix) }
            } else {
                guard allowDOMFallback else { return nil }
                matchingItems = nonEmpty
            }
        }

        guard !matchingItems.isEmpty else { return nil }

        // Prefer livePhoto items over static image duplicates that share the same image resource key.
        let liveResourceKeys: Set<String> = Set(
            matchingItems.compactMap { item in
                guard item.kind == .livePhoto, item.pairedVideoURL != nil else { return nil }
                return imageResourceKey(for: item.primaryURL) ?? item.primaryURL.absoluteString
            }
        )
        let prioritizedItems = matchingItems.filter { item in
            if item.kind == .image,
               let key = imageResourceKey(for: item.primaryURL) ?? Optional(item.primaryURL.absoluteString),
               liveResourceKeys.contains(key) {
                return false
            }
            return true
        }
        let effectiveItems = prioritizedItems.isEmpty ? matchingItems : prioritizedItems

        let resolvedAwemeId: String = {
            if let targetAwemeId, !targetAwemeId.isEmpty { return targetAwemeId }
            if let first = effectiveItems.first, let inferred = awemeId(from: first.id) { return inferred }
            return "douyin"
        }()

        let firstItem = effectiveItems[0]
        let authorName = effectiveItems.compactMap(\.author).first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "抖音作者"
        let cleanAuthor = FilenameSanitizer.sanitizeFolderName(authorName, fallback: "douyin")
        let shortAuthor = String(cleanAuthor.prefix(16))
        let publishedAt = effectiveItems.compactMap(\.publishedAt).first

        var mediaItems: [XResolvedMediaItem] = []
        var seenKeys = Set<String>()

        for (idx, item) in effectiveItems.enumerated() {
            let resKey = imageResourceKey(for: item.primaryURL) ?? item.primaryURL.absoluteString
            let dedupKey = "\(item.kind.rawValue)::\(resKey)::\(item.pairedVideoURL?.absoluteString ?? "")"
            guard !seenKeys.contains(dedupKey) else { continue }
            seenKeys.insert(dedupKey)

            let ext = item.isVideo ? "mp4" : "jpg"
            let fileName = FilenameSanitizer.sanitizeFileName(
                String(format: "dy_%@_%@_%02d.%@", shortAuthor, resolvedAwemeId, idx + 1, ext),
                fallbackStem: String(format: "dy_%@_%02d", resolvedAwemeId, idx + 1),
                fallbackExtension: ext
            )

            let fallbackURL: URL? = item.qualityOptions.count > 1 ? item.qualityOptions[1].url : nil

            mediaItems.append(XResolvedMediaItem(
                id: item.id,
                mediaURL: item.primaryURL,
                pairedVideoURL: item.pairedVideoURL,
                fallbackURL: fallbackURL,
                overrideReferer: item.referer ?? defaultReferer,
                thumbnailURL: item.thumbnailURL,
                isVideo: item.isVideo,
                width: nil,
                height: nil,
                durationSeconds: nil,
                suggestedFileName: fileName,
                qualityOptions: item.qualityOptions
            ))
        }

        guard !mediaItems.isEmpty else { return nil }

        return XResolvedPost(
            tweetId: resolvedAwemeId,
            authorName: authorName,
            authorScreenName: authorName,
            text: firstItem.title,
            originalURL: originalURL,
            providerName: "抖音直连解析",
            mediaItems: mediaItems,
            platform: .douyin,
            publishedAt: publishedAt
        )
    }

    private static func awemeId(from itemId: String) -> String? {
        guard itemId.hasPrefix("dy_") else { return nil }
        let parts = itemId.split(separator: "_")
        guard parts.count >= 3 else { return nil }
        let candidate = String(parts[1])
        return candidate.isEmpty ? nil : candidate
    }

    private static func awemeIdPrefix(from itemId: String) -> String? {
        guard let id = awemeId(from: itemId) else { return nil }
        return "dy_\(id)_"
    }

    // MARK: - Offscreen WebKit Resolution (Executes Douyin secsdk natively without login)

    /// Follows v.douyin.com short links quickly so we know the exact awemeId and whether the target
    /// is a `/note/` or `/slides/` post before launching WebKit.
    private func resolveShortLinkRedirect(for url: URL) async -> URL? {
        guard url.host?.lowercased() == "v.douyin.com" else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1",
            forHTTPHeaderField: "User-Agent"
        )
        request.setValue("zh-CN,zh-Hans;q=0.9", forHTTPHeaderField: "Accept-Language")
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            return response.url
        } catch {
            return nil
        }
    }

    @MainActor
    private static func readDouyinCookieSnapshot() async -> (header: String, uifid: String?, verifyFp: String?, msToken: String?) {
        let allCookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        let filtered = allCookies.filter { cookie in
            let domain = cookie.domain.lowercased()
            return domain.contains("douyin.com") || domain.contains("iesdouyin.com")
        }
        var byName: [String: String] = [:]
        for cookie in filtered {
            byName[cookie.name] = cookie.value
        }
        let cookieHeader = byName.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
        let cookieUifid = byName["UIFID"] ?? byName["UIFID_TEMP"]
        let cookieVerifyFp = byName["s_v_web_id"]
        let cookieMsToken = byName["msToken"]
        return (cookieHeader, cookieUifid, cookieVerifyFp, cookieMsToken)
    }

    /// Calls `/aweme/v1/web/aweme/detail/` directly using the user's logged-in Douyin cookies from
    /// `WKWebsiteDataStore.default()` plus pure-Swift `a_bogus` + Argus (`uifid` / `fp` / `x-tt-argus`).
    private func fetchAuthenticatedWebDetail(awemeId: String, originalURL: URL) async -> XResolvedPost? {
        guard awemeId.count >= 10, awemeId.allSatisfy(\.isNumber) else { return nil }

        let snapshot = await Self.readDouyinCookieSnapshot()
        let cookieHeader = snapshot.header
        let cookieUifid = snapshot.uifid
        let cookieVerifyFp = snapshot.verifyFp
        let cookieMsToken = snapshot.msToken

        // Only attempt authenticated detail API when the user has Douyin cookies (especially UIFID/ttwid/session).
        guard !cookieHeader.isEmpty else { return nil }

        let query = DouyinABogusSigner.buildWebDetailQuery(
            awemeId: awemeId,
            uifid: cookieUifid,
            verifyFp: cookieVerifyFp,
            msToken: cookieMsToken
        )
        let aBogus = DouyinABogusSigner.sign(query: query)
        let urlString = "\(DouyinABogusSigner.webDetailEndpoint)?\(query)&a_bogus=\(DouyinABogusSigner.queryEscape(aBogus))"
        guard let reqURL = URL(string: urlString) else { return nil }

        var request = URLRequest(url: reqURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue(DouyinABogusSigner.webDetailUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://www.douyin.com/", forHTTPHeaderField: "Referer")
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        request.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")
        request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        request.setValue("1", forHTTPHeaderField: "x-tt-argus")
        if let cookieUifid, !cookieUifid.isEmpty {
            request.setValue(cookieUifid, forHTTPHeaderField: "uifid")
        }

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  !data.isEmpty else {
                return nil
            }
            return Self.parseAwemeDetailJSON(data, originalURL: originalURL)
        } catch {
            return nil
        }
    }

    func resolve(url: URL, timeoutSeconds: Double = 14.0) async throws -> XResolvedPost {
        guard Self.isDouyinPostURL(url) else {
            throw DouyinPostResolveError.notADouyinPostURL
        }

        let redirectedURL = await resolveShortLinkRedirect(for: url)
        let loadURL = redirectedURL ?? Self.mobileShareURL(for: url)
        let initialAwemeId = Self.extractAwemeId(from: url)
            ?? redirectedURL.flatMap { Self.extractAwemeId(from: $0) }
            ?? Self.extractAwemeId(from: loadURL)

        // Layer 1 (~0.3s): Fast signed web detail API using logged-in Douyin cookies from embedded browser.
        // Returns full Live Photo `images[].video` / `image_info.live_photo` / `image_post_info.images` directly!
        var authenticatedBasePost: XResolvedPost?
        if let awemeId = initialAwemeId,
           let detailPost = await fetchAuthenticatedWebDetail(awemeId: awemeId, originalURL: url) {
            let hasVideoOrLive = detailPost.mediaItems.contains { $0.isVideo || $0.pairedVideoURL != nil }
            if hasVideoOrLive {
                return detailPost
            }
            authenticatedBasePost = detailPost
        }

        // Layer 2: Mobile iesdouyin.com WebKit session.
        // For /note/ or /slides/ posts, prefer /share/slides/<id>/ so Douyin's own slides.js calls
        // /web/api/v2/aweme/slidesinfo/ signed natively by secsdk.
        let lowerLoadPath = loadURL.path.lowercased()
        let isNoteOrSlides = lowerLoadPath.contains("/note/") || lowerLoadPath.contains("/slides/")
        let stage2LoadURL: URL = {
            if isNoteOrSlides, let awemeId = initialAwemeId,
               let slidesURL = Self.mobileSlidesShareURL(for: awemeId) {
                return slidesURL
            }
            return loadURL
        }()

        let hasAuthBase = (authenticatedBasePost != nil)
        let stage1Session = await MainActor.run {
            DouyinWebResolveSession(
                originalURL: url,
                loadURL: stage2LoadURL,
                initialAwemeId: initialAwemeId,
                timeoutSeconds: hasAuthBase ? 9.0 : timeoutSeconds,
                desktopMode: false,
                requireLivePhoto: hasAuthBase
            )
        }

        do {
            let mobilePost = try await stage1Session.run()
            let basePost: XResolvedPost
            if let authBase = authenticatedBasePost {
                basePost = Self.mergeLivePhotoEnrichment(base: authBase, enrichment: mobilePost)
            } else {
                basePost = mobilePost
            }

            // Layer 3: When mobile still returned static images only, run desktop /note/<id> with
            // live bdms-signed in-page detail fetch + __pace_f + .dySwiperSlide Live Photo pairing.
            let isImageOnly = !basePost.mediaItems.isEmpty
                && basePost.mediaItems.allSatisfy { !$0.isVideo && $0.pairedVideoURL == nil }
            if isImageOnly, let noteURL = Self.desktopNoteURL(for: basePost.tweetId) {
                let desktopSession = await MainActor.run {
                    DouyinWebResolveSession(
                        originalURL: url,
                        loadURL: noteURL,
                        initialAwemeId: basePost.tweetId,
                        timeoutSeconds: 14.0,
                        desktopMode: true,
                        requireLivePhoto: true
                    )
                }
                if let enriched = try? await desktopSession.run() {
                    return Self.mergeLivePhotoEnrichment(base: basePost, enrichment: enriched)
                }
            }

            return basePost
        } catch let stage1Error {
            // If /share/slides/ failed and we didn't try the original /share/note/ yet, try desktop /note/<id>.
            let discoveredId = await MainActor.run { stage1Session.resolvedAwemeId } ?? initialAwemeId
            if let awemeId = discoveredId, let noteURL = Self.desktopNoteURL(for: awemeId) {
                let fallbackSession = await MainActor.run {
                    DouyinWebResolveSession(
                        originalURL: url,
                        loadURL: noteURL,
                        initialAwemeId: awemeId,
                        timeoutSeconds: 14.0,
                        desktopMode: true,
                        requireLivePhoto: hasAuthBase
                    )
                }
                if let desktopPost = try? await fallbackSession.run() {
                    if let authBase = authenticatedBasePost {
                        return Self.mergeLivePhotoEnrichment(base: authBase, enrichment: desktopPost)
                    }
                    return desktopPost
                }
            }
            if let authBase = authenticatedBasePost {
                return authBase
            }
            // Last resort: if /share/slides/ failed for a note link, try the original mobile /share/note/ URL.
            if stage2LoadURL != loadURL {
                let retryMobileSession = await MainActor.run {
                    DouyinWebResolveSession(
                        originalURL: url,
                        loadURL: loadURL,
                        initialAwemeId: discoveredId,
                        timeoutSeconds: 10.0,
                        desktopMode: false,
                        requireLivePhoto: false
                    )
                }
                if let mobileFallback = try? await retryMobileSession.run() {
                    return mobileFallback
                }
            }
            throw stage1Error
        }
    }
}

// MARK: - Offscreen WKWebView Session

@MainActor
private final class DouyinWebResolveSession: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    private let originalURL: URL
    private let loadURL: URL
    private var targetAwemeId: String?
    private let timeoutSeconds: Double
    private let desktopMode: Bool
    private let requireLivePhoto: Bool

    var resolvedAwemeId: String? { targetAwemeId }

    private var webView: WKWebView?
    private var capturedItems: [CapturedMediaItem] = []
    private var continuation: CheckedContinuation<XResolvedPost, Error>?
    private var finished = false
    private var timeoutTask: Task<Void, Never>?
    private var fallbackScanTask: Task<Void, Never>?
    private var settleTask: Task<Void, Never>?

    init(
        originalURL: URL,
        loadURL: URL,
        initialAwemeId: String?,
        timeoutSeconds: Double,
        desktopMode: Bool,
        requireLivePhoto: Bool
    ) {
        self.originalURL = originalURL
        self.loadURL = loadURL
        self.targetAwemeId = initialAwemeId
        self.timeoutSeconds = timeoutSeconds
        self.desktopMode = desktopMode
        self.requireLivePhoto = requireLivePhoto
        super.init()
    }

    func run() async throws -> XResolvedPost {
        try await withCheckedThrowingContinuation { cont in
            self.continuation = cont
            self.startWebView()
        }
    }

    private func startWebView() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        if desktopMode {
            config.defaultWebpagePreferences.preferredContentMode = .desktop
        } else {
            config.applicationNameForUserAgent = "Version/18.0 Mobile/15E148 Safari/604.1"
            config.defaultWebpagePreferences.preferredContentMode = .mobile
        }
        config.allowsInlineMediaPlayback = true
        // Allow autoplay in desktop note probe so Douyin's video player mounts <video><source> cleanly.
        config.mediaTypesRequiringUserActionForPlayback = desktopMode ? [] : [.all]

        let userScript = WKUserScript(
            source: BrowserMediaSniffer.injectionScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
        config.userContentController.addUserScript(userScript)
        config.userContentController.add(WeakDouyinScriptProxy(target: self), name: BrowserMediaSniffer.messageHandlerName)

        let frame = desktopMode
            ? CGRect(x: 0, y: 0, width: 1280, height: 900)
            : CGRect(x: -1000, y: -1000, width: 390, height: 844)
        let wv = WKWebView(frame: frame, configuration: config)
        // Let iOS WebKit's native .desktop mode supply the genuine macOS Safari UA matching engine fingerprint.
        wv.alpha = 0.01
        wv.isUserInteractionEnabled = false
        wv.navigationDelegate = self
        self.webView = wv

        // Attach offscreen behind the root view so WebKit runs JS/XHR cleanly without touching foreground hit-testing.
        if let window = Self.activeKeyWindow() {
            window.insertSubview(wv, at: 0)
        }

        timeoutTask = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: UInt64(self.timeoutSeconds * 1_000_000_000))
            self.handleTimeout()
        }

        wv.load(URLRequest(url: loadURL))
    }

    private static func activeKeyWindow() -> UIWindow? {
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            if let key = windowScene.windows.first(where: \.isKeyWindow) {
                return key
            }
            if let first = windowScene.windows.first {
                return first
            }
        }
        return nil
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard !finished, let jsonString = message.body as? String else { return }
        if let currentURL = webView?.url, targetAwemeId == nil {
            targetAwemeId = DouyinPostResolver.extractAwemeId(from: currentURL)
        }

        let decoded = BrowserMediaSniffer.decodeCapturedPayload(jsonString: jsonString)
        if decoded.isEmpty {
            if !requireLivePhoto,
               let notice = BrowserMediaSniffer.decodeCapturedNotice(jsonString: jsonString),
               capturedItems.isEmpty {
                complete(.failure(DouyinPostResolveError.verificationOrLoginRequired(notice)))
            }
            return
        }

        var existingKeys = Set(capturedItems.map { "\($0.kind.rawValue)::\($0.primaryURL.absoluteString)::\($0.pairedVideoURL?.absoluteString ?? "")" })
        for item in decoded {
            let key = "\(item.kind.rawValue)::\(item.primaryURL.absoluteString)::\(item.pairedVideoURL?.absoluteString ?? "")"
            if !existingKeys.contains(key) {
                existingKeys.insert(key)
                capturedItems.append(item)
            }
        }

        // Check if we already have authoritative Douyin API/slide items matching the target aweme.
        let apiItems = capturedItems.filter { $0.id.hasPrefix("dy_") }
        if let post = DouyinPostResolver.buildResolvedPost(
            from: apiItems,
            originalURL: originalURL,
            targetAwemeId: targetAwemeId,
            allowDOMFallback: false
        ), (!requireLivePhoto || post.mediaItems.contains(where: { $0.pairedVideoURL != nil })) {
            // Brief settle window so multi-image/livePhoto batches emitted in the same tick finish cleanly.
            settleTask?.cancel()
            settleTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard let self, !self.finished else { return }
                let latestApi = self.capturedItems.filter { $0.id.hasPrefix("dy_") }
                let finalPost = DouyinPostResolver.buildResolvedPost(
                    from: latestApi,
                    originalURL: self.originalURL,
                    targetAwemeId: self.targetAwemeId,
                    allowDOMFallback: false
                ) ?? post
                self.complete(.success(finalPost))
            }
        }
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }
        if targetAwemeId == nil, let extracted = DouyinPostResolver.extractAwemeId(from: url) {
            targetAwemeId = extracted
        }
        let scheme = (url.scheme ?? "").lowercased()
        if scheme == "http" || scheme == "https" || scheme == "about" || scheme == "blob" || scheme == "data" {
            decisionHandler(.allow)
        } else {
            // Block snssdk1128:// and douyin:// app-jump schemes.
            decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !finished else { return }
        if let url = webView.url, targetAwemeId == nil {
            targetAwemeId = DouyinPostResolver.extractAwemeId(from: url)
        }

        fallbackScanTask?.cancel()
        fallbackScanTask = Task { @MainActor [weak self] in
            let delays: [UInt64] = (self?.desktopMode == true)
                ? [400, 600, 900, 1200, 1500, 2000]
                : [700, 1800, 3500]
            for (idx, delayMs) in delays.enumerated() {
                try? await Task.sleep(nanoseconds: delayMs * 1_000_000)
                guard let self, !self.finished, let wv = self.webView else { return }
                if self.desktopMode, idx == 0, let awemeId = self.targetAwemeId {
                    _ = try? await wv.evaluateJavaScript("window.__p2fFetchDouyinDetail && window.__p2fFetchDouyinDetail('\(awemeId)')")
                }
                _ = try? await wv.evaluateJavaScript("window.__p2fScanDOM && window.__p2fScanDOM()")
                try? await Task.sleep(nanoseconds: 200_000_000)
                let allowDOM = self.desktopMode || idx == delays.count - 1
                if !self.finished,
                   let post = DouyinPostResolver.buildResolvedPost(
                       from: self.capturedItems,
                       originalURL: self.originalURL,
                       targetAwemeId: self.targetAwemeId,
                       allowDOMFallback: allowDOM
                   ),
                   (!self.requireLivePhoto || post.mediaItems.contains(where: { $0.pairedVideoURL != nil })) {
                    self.complete(.success(post))
                    return
                }
            }
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard !finished else { return }
        let nsErr = error as NSError
        // Ignore NSURLErrorCancelled (-999) caused by normal redirects or blocked app schemes.
        if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled {
            return
        }
        complete(.failure(DouyinPostResolveError.verificationOrLoginRequired(error.localizedDescription)))
    }

    private func handleTimeout() {
        guard !finished else { return }
        if let post = DouyinPostResolver.buildResolvedPost(
            from: capturedItems,
            originalURL: originalURL,
            targetAwemeId: targetAwemeId,
            allowDOMFallback: true
        ), (!requireLivePhoto || post.mediaItems.contains(where: { $0.pairedVideoURL != nil })) {
            complete(.success(post))
        } else {
            complete(.failure(DouyinPostResolveError.verificationOrLoginRequired("页面解析超时，可能触发风控或需登录")))
        }
    }

    private func complete(_ result: Result<XResolvedPost, Error>) {
        guard !finished else { return }
        finished = true
        timeoutTask?.cancel()
        fallbackScanTask?.cancel()
        settleTask?.cancel()

        if let wv = webView {
            wv.stopLoading()
            wv.navigationDelegate = nil
            wv.configuration.userContentController.removeScriptMessageHandler(
                forName: BrowserMediaSniffer.messageHandlerName
            )
            wv.removeFromSuperview()
        }
        webView = nil

        let cont = continuation
        continuation = nil
        cont?.resume(with: result)
    }
}

private final class WeakDouyinScriptProxy: NSObject, WKScriptMessageHandler {
    private weak var target: DouyinWebResolveSession?

    init(target: DouyinWebResolveSession) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        Task { @MainActor [weak self] in
            self?.target?.userContentController(userContentController, didReceive: message)
        }
    }
}
