import Foundation
import SwiftSoup

enum ArtworkError: LocalizedError {
    case unavailable(SupportedWebPlatform)
    case noImages(SupportedWebPlatform)
    case animated
    case rateLimit

    var errorDescription: String? {
        switch self {
        case .unavailable(let site):
            return "无法读取\(site.displayName)作品，请检查链接，或点「浏览器」登录后重试。"
        case .noImages(let site):
            return "未在这条\(site.displayName)链接中找到可保存的作品图片，请打开「浏览器」核对原页面。"
        case .animated: return "这是一篇 Pixiv 动图作品，链接下载目前支持静态插画和多页漫画。"
        case .rateLimit: return "网站暂时限制了请求次数，请稍后再试。"
        }
    }
}

enum ArtworkResolver {
    typealias Object = [String: Any]
    private static let mobile = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1"
    private static let desktop = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Safari/605.1.15"

    static func resolve(_ link: ArtworkLink) async throws -> XResolvedPost {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCache = nil
        let session = URLSession(configuration: config, delegate: ArtworkRedirects(site: link.platform), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        @Sendable func fetch(_ url: URL, timeout: TimeInterval = 16) async throws -> (Data, URL) {
            var request = URLRequest(url: url, timeoutInterval: timeout)
            request.setValue(link.platform == .bilibili ? desktop : mobile, forHTTPHeaderField: "User-Agent")
            request.setValue(link.platform.defaultReferer, forHTTPHeaderField: "Referer")
            if link.platform == .pixiv && url.host == "www.pixiv.net" {
                let cookie = await BrowserMediaSniffer.cookieHeader(for: url, platform: .pixiv)
                request.setValue(cookie, forHTTPHeaderField: "Cookie")
            }
            try Task.checkCancellation()
            let (file, response) = try await session.download(for: request)
            defer { try? FileManager.default.removeItem(at: file) }
            if (response as? HTTPURLResponse)?.statusCode == 429 { throw ArtworkError.rateLimit }
            guard let http = response as? HTTPURLResponse, http.statusCode == 200, let final = http.url,
                  let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 8 * 1024 * 1024 else {
                throw ArtworkError.unavailable(link.platform)
            }
            return (try Data(contentsOf: file), final)
        }

        switch link {
        case .pixiv(let id):
            let info = URL(string: "https://www.pixiv.net/ajax/illust/\(id)")!
            async let metadata: Data? = try? fetch(info, timeout: 5).0
            let pages = try await fetch(info.appendingPathComponent("pages")).0
            return try await pixiv(id: id, pages: pages, metadata: metadata)
        case .wallpaper(let id):
            let endpoint = URL(string: "https://wallhaven.cc/api/v1/w/\(id)")!
            return try await wallhaven(id: id, data: fetch(endpoint).0)
        case .pin, .opus, .share:
            let (data, final) = try await fetch(link.page)
            try Task.checkCancellation()
            guard let target = ArtworkLink(final), target.platform == link.platform else {
                throw ArtworkError.unavailable(link.platform)
            }
            switch target {
            case .pin(let id): return try pinterest(id: id, data: data)
            case .opus(let id): return try bilibili(id: id, data: data)
            default: throw ArtworkError.noImages(link.platform)
            }
        }
    }

    private static func object(_ data: Data) -> Object? {
        try? JSONSerialization.jsonObject(with: data) as? Object
    }

    private static func image(_ raw: String?, site: SupportedWebPlatform) -> URL? {
        guard let raw, let url = StudioItem.web(raw), ArtworkLink.mediaSite(url) == site,
              ["jpg", "jpeg", "png", "webp", "gif"].contains(url.pathExtension.lowercased()) else { return nil }
        return url
    }

    private static func item(_ link: ArtworkLink, key: String, url: URL, thumb: URL?,
                             dimensions: Object, fallback: URL? = nil) -> XResolvedMediaItem {
        XResolvedMediaItem(id: key, mediaURL: url, fallbackURL: fallback,
            overrideReferer: link.platform.defaultReferer, thumbnailURL: thumb ?? url,
            isVideo: false, width: dimensions["width"] as? Int, height: dimensions["height"] as? Int,
            durationSeconds: nil, suggestedFileName: key + "." + url.pathExtension.lowercased(), qualityOptions: [])
    }

    static func pixiv(id: String, pages: Data, metadata: Data? = nil) throws -> XResolvedPost {
        guard let response = object(pages), response["error"] as? Bool == false,
              let rows = response["body"] as? [Object], !rows.isEmpty else { throw ArtworkError.unavailable(.pixiv) }
        let info = metadata.flatMap(object)?["body"] as? Object
        if info?["illustType"] as? Int == 2 { throw ArtworkError.animated }
        let link = ArtworkLink.pixiv(id)
        var items: [XResolvedMediaItem] = []
        var seen = Set<URL>()
        for (index, row) in rows.enumerated() {
            guard let urls = row["urls"] as? [String: String],
                  let original = image(urls["original"], site: .pixiv),
                  original.path.hasPrefix("/img-original/"), seen.insert(original).inserted else { continue }
            if original.lastPathComponent.contains("_ugoira") { throw ArtworkError.animated }
            let thumb = image(urls["small"], site: .pixiv) ?? image(urls["regular"], site: .pixiv)
            items.append(item(link, key: "pixiv_\(id)_p\(index)", url: original, thumb: thumb, dimensions: row))
        }
        guard !items.isEmpty else { throw ArtworkError.noImages(.pixiv) }
        let date = (info?["uploadDate"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) }
        return XResolvedPost(tweetId: id, authorName: info?["userName"] as? String ?? "Pixiv \(id)",
            authorScreenName: info?["userId"] as? String ?? "", text: info?["title"] as? String ?? "",
            originalURL: link.page, providerName: "Pixiv 原图", mediaItems: items, platform: .pixiv, publishedAt: date)
    }

    static func wallhaven(id: String, data: Data) throws -> XResolvedPost {
        guard let work = object(data)?["data"] as? Object, work["id"] as? String == id,
              let url = image(work["path"] as? String, site: .wallhaven), url.host == "w.wallhaven.cc",
              url.path.hasPrefix("/full/") else { throw ArtworkError.noImages(.wallhaven) }
        let link = ArtworkLink.wallpaper(id)
        let thumb = image((work["thumbs"] as? Object)?["large"] as? String, site: .wallhaven)
        let size: Object = ["width": work["dimension_x"] ?? 0, "height": work["dimension_y"] ?? 0]
        let media = item(link, key: "wallhaven-\(id)", url: url, thumb: thumb, dimensions: size)
        let uploader = (work["uploader"] as? Object)?["username"] as? String
        return XResolvedPost(tweetId: id, authorName: uploader ?? "Wallhaven", authorScreenName: "",
            text: "Wallhaven · \(id)", originalURL: link.page, providerName: "Wallhaven 壁纸原图",
            mediaItems: [media], platform: .wallhaven)
    }

    static func pinterest(id: String, data: Data) throws -> XResolvedPost {
        let doc = try SwiftSoup.parse(data)
        let script = try doc.select("script#__PWS_INITIAL_PROPS__").first()?.data()
        let state = script.flatMap { object(Data($0.utf8)) }?["initialReduxState"] as? Object
        let pin = (state?["pins"] as? Object)?[id] as? Object
        let orig = (pin?["images"] as? Object)?["orig"] as? Object
        let original = image(orig?["url"] as? String, site: .pinterest)
        let preview = image(try doc.select("meta[property=og:image]").attr("content"), site: .pinterest)
        guard let url = original ?? preview else { throw ArtworkError.noImages(.pinterest) }
        let link = ArtworkLink.pin(id)
        let media = item(link, key: "pinterest_\(id)", url: url, thumb: preview,
                         dimensions: orig ?? [:], fallback: url == preview ? nil : preview)
        let title = try doc.select("meta[property=og:title]").attr("content")
        return XResolvedPost(tweetId: id, authorName: "Pinterest", authorScreenName: "", text: title,
            originalURL: link.page, providerName: original == nil ? "Pinterest 页面主图" : "Pinterest 作品图",
            mediaItems: [media], platform: .pinterest)
    }

    static func bilibili(id: String, data: Data) throws -> XResolvedPost {
        guard let html = String(data: data, encoding: .utf8),
              let raw = XiaohongshuPostResolver.extractInitialStateJSON(from: html),
              let root = object(Data(raw.utf8)),
              let detail = (root["detail"] ?? (root["opus"] as? Object)?["detail"]) as? Object,
              detail["id_str"] as? String == id, let modules = detail["modules"] as? [Object] else {
            throw ArtworkError.unavailable(.bilibili)
        }
        let link = ArtworkLink.opus(id)
        var title = ""
        var author: Object = [:]
        var pictures: [Object] = []
        for module in modules {
            if let value = module["module_author"] as? Object { author = value }
            if let value = module["module_title"] as? Object { title = value["text"] as? String ?? "" }
            let display = (module["module_top"] as? Object)?["display"] as? Object
            if let album = display?["album"] as? Object { pictures += album["pics"] as? [Object] ?? [] }
            let content = module["module_content"] as? Object
            for paragraph in content?["paragraphs"] as? [Object] ?? [] {
                if let pic = paragraph["pic"] as? Object { pictures += pic["pics"] as? [Object] ?? [] }
            }
        }
        var seen = Set<URL>()
        var items: [XResolvedMediaItem] = []
        for pic in pictures {
            guard var rawURL = pic["url"] as? String else { continue }
            if rawURL.hasPrefix("http://") { rawURL = "https:" + rawURL.dropFirst(5) }
            if rawURL.hasPrefix("//") { rawURL = "https:" + rawURL }
            guard let url = image(rawURL, site: .bilibili), url.path.hasPrefix("/bfs/"),
                  seen.insert(url).inserted else { continue }
            items.append(item(link, key: "bilibili_\(id)_p\(items.count)", url: url, thumb: nil, dimensions: pic))
        }
        guard !items.isEmpty else { throw ArtworkError.noImages(.bilibili) }
        let date = (author["pub_ts"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
        return XResolvedPost(tweetId: id, authorName: author["name"] as? String ?? "哔哩哔哩",
            authorScreenName: "", text: title, originalURL: link.page, providerName: "哔哩哔哩图文",
            mediaItems: items, platform: .bilibili, publishedAt: date)
    }
}

/// Restrict short links to their own website. Authenticated Pixiv API calls never follow redirects.
private final class ArtworkRedirects: NSObject, URLSessionTaskDelegate {
    let site: SupportedWebPlatform
    init(site: SupportedWebPlatform) { self.site = site }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard site == .bilibili || site == .pinterest, let url = request.url,
              StudioItem.web(url.absoluteString) != nil, ArtworkLink.site(url) == site else {
            completionHandler(nil)
            return
        }
        var next = request
        if let link = ArtworkLink(url) {
            switch link {
            case .pin, .opus: next.url = link.page
            default: break
            }
        }
        completionHandler(next)
    }
}
