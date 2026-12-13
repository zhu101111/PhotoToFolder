import XCTest
@testable import PhotoToFolder

final class QQNovelTests: XCTestCase {
    func testExtractBookIDFromVariousInputs() {
        XCTAssertEqual(QQNovelService.extractBookID(from: "20868264"), 20868264)
        XCTAssertEqual(QQNovelService.extractBookID(from: "https://book.qq.com/book-detail/20868264"), 20868264)
        XCTAssertEqual(QQNovelService.extractBookID(from: "https://book.qq.com/book-read/20868264/12"), 20868264)
        XCTAssertEqual(QQNovelService.extractBookID(from: "https://book.qq.com/api/book/detail?bid=20868264"), 20868264)
        XCTAssertNil(QQNovelService.extractBookID(from: "诡秘之主"))
    }

    func testParseSearchAndCatalogHTML() {
        let searchHTML = """
        <a href="//book.qq.com/book-detail/20868264">诡秘之主</a>
        <a href="//book.qq.com/book-detail/20868264">重复</a>
        <a href="//book.qq.com/book-detail/53434031">宿命之环</a>
        """
        XCTAssertEqual(QQNovelService.parseSearchBookIDs(from: searchHTML), [20868264, 53434031])

        let detailHTML = """
        <a href="//book.qq.com/book-read/20868264/1">开始阅读</a>
        <a href="//book.qq.com/book-read/20868264/2">第2章 情况</a>
        <a href="//book.qq.com/book-read/20868264/1">第1章 绯红</a>
        <a href="//book.qq.com/book-read/20868264/200" class="vip">第200章 投骰</a>
        """
        let catalog = QQNovelService.parseCatalogHTML(detailHTML, bid: 20868264)
        XCTAssertEqual(catalog.map(\.cid), [1, 2, 200])
        XCTAssertEqual(catalog[0].title, "第1章 绯红")
        XCTAssertTrue(catalog[2].isVIP)
    }

    func testParseReadAPIAndVIPPolicies() throws {
        let freeJSON = """
        {"code":0,"data":{"chapterTitle":"第1章 绯红","totalWords":2408,"updateTime":"2018-04-01","authStatus":1,"chapterVipFlag":0,"content":"痛！\\r\\n好痛！"}}
        """
        let vipJSON = """
        {"code":0,"data":{"chapterTitle":"第200章 投骰","totalWords":3296,"updateTime":"2018-06-30","authStatus":0,"chapterVipFlag":1,"content":"试读片段"}}
        """
        let c1 = try XCTUnwrap(QQNovelService.parseReadAPIResponse(data: Data(freeJSON.utf8), fallbackItem: .init(cid: 1, title: "c1")))
        let c2 = try XCTUnwrap(QQNovelService.parseReadAPIResponse(data: Data(vipJSON.utf8), fallbackItem: .init(cid: 200, title: "c200", isVIP: true)))
        XCTAssertTrue(c1.isFullAuthorized)
        XCTAssertFalse(c2.isFullAuthorized)
        XCTAssertTrue(c2.isVIP)

        let skipped = QQNovelExporter.prepareChapters([c1, c2], vipPolicy: .skipUnauthorized)
        XCTAssertEqual(skipped.map(\.cid), [1])

        let preview = QQNovelExporter.prepareChapters([c1, c2], vipPolicy: .keepPreview)
        XCTAssertEqual(preview.count, 2)
        XCTAssertTrue(preview[1].title.contains("未订阅仅试读"))
    }

    func testBuildTXTAndEPUBArchiveStructure() {
        let book = QQNovelBook(
            bid: 20868264,
            title: "诡秘之主",
            author: "爱潜水的乌贼",
            category: "玄幻",
            intro: "蒸汽与机械的浪潮中",
            coverURL: nil,
            totalWords: 4_465_030,
            totalChapters: 2,
            isFinished: true,
            isFree: false
        )
        let chapters = [
            QQNovelChapterContent(cid: 1, title: "第1章 绯红", content: "第一段\n第二段", wordCount: 6, updateTime: "", isVIP: false, authStatus: 1, fontEncrypted: false)
        ]

        let txt = QQNovelExporter.buildTXT(book: book, chapters: chapters)
        XCTAssertTrue(txt.contains("书名：诡秘之主"))
        XCTAssertTrue(txt.contains("第1章 绯红"))
        XCTAssertTrue(txt.contains("第一段\n\n第二段"))

        let epub = QQNovelExporter.buildEPUBData(book: book, chapters: chapters)
        // ZIP magic PK\x03\x04 and uncompressed mimetype entry
        XCTAssertEqual(Array(epub.prefix(4)), [0x50, 0x4B, 0x03, 0x04])
        XCTAssertTrue(epub.range(of: Data("application/epub+zip".utf8)) != nil)
        XCTAssertTrue(epub.range(of: Data("OEBPS/ch1.xhtml".utf8)) != nil)
    }

    func testQQReadingCookieParsing() {
        let cookies = StudioLogin.parse("ywguid=12345; ywkey=abcdef", site: "QQ阅读")
        XCTAssertEqual(cookies.count, 2)
        XCTAssertTrue(cookies.allSatisfy { $0.domain.contains("qq.com") })
    }
}
