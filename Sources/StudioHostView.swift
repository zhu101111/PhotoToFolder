import WebKit

extension PixivStudio {
    static func capturedPages(id: String, data: Data) throws -> [CapturedMediaItem] {
        let post = try ArtworkResolver.pixiv(id: id, pages: data)
        return post.mediaItems.enumerated().map { index, media in
            CapturedMediaItem(id: media.id, platform: .pixiv, kind: .image,
                title: "Pixiv \(id) · 第 \(index + 1) 页", author: nil, primaryURL: media.mediaURL,
                pairedVideoURL: nil, thumbnailURL: media.thumbnailURL, qualityOptions: [],
                suggestedFileName: media.suggestedFileName, referer: media.overrideReferer,
                sourcePageURL: post.originalURL, capturedAt: Date())
        }
    }
}

extension WebBrowserController {
    func loadPixivOriginals() async {
        guard let id = PixivStudio.artwork(webView.url) else {
            statusBanner = "请先打开 Pixiv 作品详情页"
            return
        }
        guard originalRequest == nil else { return }
        let request = UUID()
        originalRequest = request
        statusBanner = nil
        defer {
            if originalRequest == request { originalRequest = nil }
        }

        // Explicitly receive the completion result. The overload with a default nil handler returns Void.
        let payload: String? = await withCheckedContinuation { continuation in
            webView.callAsyncJavaScript("""
            if (location.origin !== 'https://www.pixiv.net') return null;
            const response = await fetch('/ajax/illust/' + work + '/pages', {credentials:'same-origin'});
            return response.ok ? await response.text() : null;
            """, arguments: ["work": id], in: nil, in: .defaultClient) { result in
                continuation.resume(returning: (try? result.get()) as? String)
            }
        }
        guard originalRequest == request, !Task.isCancelled, PixivStudio.artwork(webView.url) == id else { return }
        do {
            guard let payload else { throw ArtworkError.unavailable(.pixiv) }
            let pages = try PixivStudio.capturedPages(id: id, data: Data(payload.utf8))
            let keys = Set(pages.map(\.id))
            let originals = Set(pages.map(\.primaryURL))
            capturedItems = pages + capturedItems.filter { !keys.contains($0.id) && !originals.contains($0.primaryURL) }
            statusBanner = "已提取 \(pages.count) 张原图，请在素材列表勾选所需页"
            bannerMood = .success
        } catch {
            statusBanner = error.localizedDescription
            bannerMood = .failure
        }
    }
}
