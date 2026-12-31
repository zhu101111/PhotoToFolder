import XCTest
@testable import PhotoToFolder

final class ArtworkResolverTests: XCTestCase {
    private func link(_ string: String) -> ArtworkLink? {
        URL(string: string).flatMap(ArtworkLink.init)
    }

    private let pages = Data(#"""
    {"error":false,"body":[
      {"urls":{"original":"https://i.pximg.net/img-original/42_p0.jpg","small":"https://i.pximg.net/c/42_p0.jpg"},"width":1200,"height":890},
      {"urls":{"original":"https://i.pximg.net/img-original/42_p1.png","regular":"https://i.pximg.net/img-master/42_p1.jpg"},"width":780,"height":1100}
    ]}
    """#.utf8)

    func testPixivShareForms() {
        for s in ["https://www.pixiv.net/en/artworks/42?utm_source=ios", "https://pixiv.net/i/42",
                  "https://www.pixiv.net/zh-cn/artworks/42#1", "https://pixiv.net/member_illust.php?mode=medium&illust_id=42"] {
            XCTAssertEqual(link(s), .pixiv("42"))
        }
        XCTAssertNil(link("https://www.pixiv.net.example.org/artworks/42"))
        XCTAssertNil(link("https://www.pixiv.net:5000/artworks/42"))
        XCTAssertNil(link("https://www.pixiv.net/users/42"))
        XCTAssertNil(link("https://www.pixiv.net/artworks/4a"))
        XCTAssertNil(link("https://www.pixiv.net/artworks/42/extra"))
    }

    func testArtworkURLsAndShortLinks() {
        XCTAssertEqual(link("https://t.bilibili.com/123"), .opus("123"))
        XCTAssertEqual(link("https://m.bilibili.com/opus/123?x=y"), .opus("123"))
        XCTAssertEqual(link("https://b23.tv/aBcD")?.platform, .bilibili)
        XCTAssertEqual(link("https://www.bilibili.com/read/cv123/")?.platform, .bilibili)
        XCTAssertNil(link("https://www.bilibili.com/video/BV1abcd"))
        XCTAssertEqual(link("https://pin.it/aBcDE")?.platform, .pinterest)
        XCTAssertEqual(link("https://www.pinterest.com/pin/red-flowers--123/sent/"), .pin("123"))
        XCTAssertNil(link("https://notpinterest.com/pin/123/"))
        XCTAssertEqual(link("https://wallhaven.cc/w/1a2b3c"), .wallpaper("1a2b3c"))
        XCTAssertEqual(link("https://whvn.cc/1a2b3c"), .wallpaper("1a2b3c"))
        XCTAssertNil(link("https://wallhaven.cc/w/invalid"))
    }

    func testPixivOriginalPagesAndMetadata() throws {
        let metadata = Data(#"{"body":{"userName":"作者","title":"绘本","uploadDate":"2026-01-01T00:00:00+00:00"}}"#.utf8)
        let post = try ArtworkResolver.pixiv(id: "42", pages: pages, metadata: metadata)
        XCTAssertEqual(post.platform, .pixiv)
        XCTAssertEqual(post.authorName, "作者")
        XCTAssertEqual(post.text, "绘本")
        XCTAssertNotNil(post.publishedAt)
        XCTAssertEqual(post.mediaItems.map(\.suggestedFileName), ["pixiv_42_p0.jpg", "pixiv_42_p1.png"])
        XCTAssertEqual(post.mediaItems[0].width, 1200)
        XCTAssertEqual(post.mediaItems[1].thumbnailURL?.path, "/img-master/42_p1.jpg")
        XCTAssertTrue(post.mediaItems.allSatisfy { $0.overrideReferer == "https://www.pixiv.net/" && !$0.isVideo })
    }

    func testBrowserAndPastedPixivLinksReturnSameOriginals() throws {
        let browser = try PixivStudio.capturedPages(id: "42", data: pages)
        let post = try ArtworkResolver.pixiv(id: "42", pages: pages)
        XCTAssertEqual(browser.map(\.primaryURL), post.mediaItems.map(\.mediaURL))
        XCTAssertEqual(browser.map(\.suggestedFileName), post.mediaItems.map(\.suggestedFileName))
        XCTAssertTrue(browser.allSatisfy { $0.sourcePageURL == post.originalURL && $0.platform == .pixiv })
        XCTAssertEqual(browser.last?.title, "Pixiv 42 · 第 2 页")
        XCTAssertThrowsError(try PixivStudio.capturedPages(id: "42", data: Data("null".utf8)))
    }

    func testPixivRejectsErrorsAnimationAndUntrustedURLs() {
        for invalid in [#"{"error":true,"body":[]}"#, #"<html>login</html>"#,
                        #"{"error":false,"body":[{"urls":{"original":"https://badpximg.net/img-original/42_p0.jpg"}}]}"#,
                        #"{"error":false,"body":[{"urls":{"original":"https://i.pximg.net/img-master/42_p0.jpg"}}]}"#] {
            XCTAssertThrowsError(try ArtworkResolver.pixiv(id: "42", pages: Data(invalid.utf8)))
        }
        XCTAssertThrowsError(try ArtworkResolver.pixiv(id: "42", pages: pages, metadata: Data(#"{"body":{"illustType":2}}"#.utf8)))
    }

    func testPinOriginalAndFallback() throws {
        let html = #"""
        <html><head><meta content="Sun &amp; sea" property="og:title">
        <meta property="og:image" content="https://i.pinimg.com/736x/sea.jpg"></head>
        <body><script type="application/json" id="__PWS_INITIAL_PROPS__">
        {"initialReduxState":{"pins":{"42":{"images":{"orig":{"url":"https://i.pinimg.com/originals/sea.png","width":1024}}}}}}
        </script></body></html>
        """#
        let post = try ArtworkResolver.pinterest(id: "42", data: Data(html.utf8))
        XCTAssertEqual(post.text, "Sun & sea")
        XCTAssertEqual(post.mediaItems.first?.mediaURL.path, "/originals/sea.png")
        XCTAssertEqual(post.mediaItems.first?.fallbackURL?.path, "/736x/sea.jpg")
        let fallback = try ArtworkResolver.pinterest(id: "43", data: Data(html.utf8))
        XCTAssertEqual(fallback.mediaItems.first?.mediaURL.path, "/736x/sea.jpg")
        XCTAssertThrowsError(try ArtworkResolver.pinterest(id: "42", data: Data(#"<meta property="og:image" content="https://example.com/icon.png">"#.utf8)))
    }

    func testOpusExtractsOnlyArticleAndAlbumPictures() throws {
        let html = #"""
        <script>window.__INITIAL_STATE__={"detail":{"id_str":"42","modules":[
        {"module_author":{"name":"画师","face":"https://i0.hdslb.com/bfs/avatar.jpg","pub_ts":1700000000}},
        {"module_top":{"display":{"album":{"pics":[{"url":"http:\u002F\u002Fi0.hdslb.com/bfs/1.jpg"}]}}}},
        {"module_content":{"paragraphs":[{"pic":{"pics":[{"url":"//i0.hdslb.com/bfs/1.jpg"},{"url":"https://i1.hdslb.com/bfs/2.png"},{"url":"https://other.org/bfs/3.jpg"}]}}]}}
        ]}};(function(){})();</script>
        """#
        let post = try ArtworkResolver.bilibili(id: "42", data: Data(html.utf8))
        XCTAssertEqual(post.authorName, "画师")
        XCTAssertNotNil(post.publishedAt)
        XCTAssertEqual(post.mediaItems.map(\.mediaURL.absoluteString), ["https://i0.hdslb.com/bfs/1.jpg", "https://i1.hdslb.com/bfs/2.png"])
        XCTAssertThrowsError(try ArtworkResolver.bilibili(id: "43", data: Data(html.utf8)))
    }

    func testWallhavenUsesFullSizeAndValidatesIdentity() throws {
        let data = Data(#"{"data":{"id":"1a2b3c","path":"https://w.wallhaven.cc/full/1a/wallhaven-1a2b3c.jpg","dimension_x":1920,"dimension_y":1080,"thumbs":{"large":"https://th.wallhaven.cc/lg/1a/1a2b3c.jpg"}}}"#.utf8)
        let post = try ArtworkResolver.wallhaven(id: "1a2b3c", data: data)
        XCTAssertEqual(post.mediaItems.first?.height, 1080)
        XCTAssertEqual(post.mediaItems.first?.thumbnailURL?.host, "th.wallhaven.cc")
        XCTAssertEqual(post.mediaItems.first?.mediaURL.host, "w.wallhaven.cc")
        XCTAssertThrowsError(try ArtworkResolver.wallhaven(id: "abcdef", data: data))
    }

    @MainActor
    func testMixedInputRoutesAndDeduplicatesWorks() async throws {
        let model = DirectDownloadViewModel()
        model.inputText = """
        分享 https://www.pixiv.net/artworks/42，https://pixiv.net/i/42
        https://www.pixiv.net/users/42
        https://wallhaven.cc/w/k8vzqd
        https://example.com/movie.mp4
        """
        XCTAssertEqual(model.parsedResolvablePostURLs.count, 2)
        XCTAssertEqual(model.parsedBrowserRequiredURLs.map(\.path), ["/users/42"])
        XCTAssertEqual(model.parsedDirectURLs.map(\.path), ["/movie.mp4"])
        model.previewLoader = { url in
            if ArtworkLink(url) == .pixiv("42") {
                return .init(post: try ArtworkResolver.pixiv(id: "42", pages: self.pages))
            }
            throw ArtworkError.unavailable(.wallhaven)
        }
        model.previewXPostsFromInput()
        for _ in 0..<200 {
            if !model.isResolvingXPosts { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(model.showXPreviewSheet)
        XCTAssertEqual(model.resolvedXPosts.first?.mediaItems.count, 2)
        XCTAssertEqual(model.previewLinks.count, 1)
        XCTAssertEqual(model.missedPosts, 1)
        model.showXPreviewSheet = false
    }

    func testPreviewAndDownloadUseConsistentArtworkHeaders() throws {
        let url = try XCTUnwrap(URL(string: "https://i.pximg.net/img-original/42_p1.jpg"))
        let ref = SupportedWebPlatform.pixiv.defaultReferer
        let preview = DirectMediaDownloadService.mediaRequest(url: url, referer: ref, timeout: 15)
        let options = DownloadOptions(customReferer: "https://example.com/", customCookie: "test=1")
        let download = DirectMediaDownloadService().buildRequest(url: url, options: options, overrideReferer: nil)
        XCTAssertEqual(download.value(forHTTPHeaderField: "Referer"), ref)
        XCTAssertEqual(preview.value(forHTTPHeaderField: "Referer"), ref)
        XCTAssertNotNil(preview.value(forHTTPHeaderField: "User-Agent"))
        XCTAssertEqual(preview.value(forHTTPHeaderField: "User-Agent"), download.value(forHTTPHeaderField: "User-Agent"))
        XCTAssertNil(download.value(forHTTPHeaderField: "Cookie"))
    }

    func testArtworkDirectLinkAndFolder() throws {
        let url = try XCTUnwrap(URL(string: "https://i.pximg.net/img-original/42_p1.png"))
        XCTAssertFalse(DirectLinkParser.requiresEmbeddedBrowser(url))
        XCTAssertEqual(DirectMediaDownloadService.defaultRefererFor403Retry(url: url), "https://www.pixiv.net/")
        XCTAssertEqual(DirectMediaDownloadService.resolvePlatformSubfolderName(mediaURL: url, sourcePageURL: nil,
            platform: nil, rootFolderName: "下载"), "Pixiv")
        XCTAssertNil(DirectMediaDownloadService.resolvePlatformSubfolderName(mediaURL: url, sourcePageURL: nil,
            platform: .pixiv, rootFolderName: "pixiv"))
    }
}
