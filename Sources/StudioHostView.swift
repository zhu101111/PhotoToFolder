import SwiftUI
import PhotosUI
import WebKit
import AVFoundation
import ImageIO

enum PixivStudio {
    static func artwork(_ url: URL?) -> String? {
        guard let url, url.scheme == "https", url.host == "www.pixiv.net",
              url.pathComponents.dropLast().last == "artworks",
              url.lastPathComponent.range(of: "^[0-9]{1,16}$", options: .regularExpression) != nil else { return nil }
        return url.lastPathComponent
    }
    static func original(_ raw: String) -> URL? {
        guard let u = StudioItem.web(raw), u.host?.hasSuffix(".pximg.net") == true else { return nil }
        return u
    }
}

extension WebBrowserController {
    func loadPixivOriginals() async {
        guard let page = webView.url, let id = PixivStudio.artwork(page) else {
            statusBanner = "请先打开 Pixiv 作品详情页"; return
        }
        guard originalRequest == nil else { return }
        let request = UUID()
        originalRequest = request
        statusBanner = nil
        defer {
            if originalRequest == request { originalRequest = nil }
        }
        do {
            let result = try await webView.callAsyncJavaScript("""
            if(location.origin !== 'https://www.pixiv.net') return [];
            const r = await fetch('/ajax/illust/' + work + '/pages', {credentials:'same-origin'});
            if(!r.ok) return [];
            const j = await r.json();
            if(j.error || !Array.isArray(j.body)) return [];
            return j.body.map(p => [p.urls.original, p.urls.small || p.urls.regular || p.urls.original]);
            """, arguments: ["work":id], in: nil, in: .defaultClient)
            guard originalRequest == request, !Task.isCancelled, PixivStudio.artwork(webView.url) == id else { return }
            let rows = result as? [[String]] ?? []
            var pages: [CapturedMediaItem] = []
            for (i,row) in rows.enumerated() where row.count == 2 {
                guard let u = PixivStudio.original(row[0]) else { continue }
                let key = "pixiv_\(id)_p\(i)"
                pages.append(CapturedMediaItem(id: key, platform: nil, kind: .image,
                    title: "Pixiv \(id) · 第 \(i+1) 页", author: nil, primaryURL: u, pairedVideoURL: nil,
                    thumbnailURL: PixivStudio.original(row[1]), qualityOptions: [],
                    suggestedFileName: key + "." + u.pathExtension, referer: "https://www.pixiv.net/",
                    sourcePageURL: page, capturedAt: Date()))
            }
            guard !pages.isEmpty else { statusBanner = "无可用原图，请检查作品权限或登录状态"; bannerMood = .failure; return }
            let keys = Set(pages.map(\.id))
            capturedItems = pages + capturedItems.filter { !keys.contains($0.id) }
            statusBanner = "已提取 \(pages.count) 张原图，请在素材列表勾选所需页"
            bannerMood = .success
        } catch {
            guard originalRequest == request, !Task.isCancelled else { return }
            statusBanner = "读取失败，请打开可访问的作品后重试"
            bannerMood = .failure
        }
    }
}
