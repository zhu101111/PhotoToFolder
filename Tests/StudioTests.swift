import XCTest
@testable import PhotoToFolder

final class StudioTests: XCTestCase {
    func testSearchLinks() {
        for site in StudioSites.names {
            let url = StudioSites.search(site, "旅行 A & B/图")!
            XCTAssertNotNil(StudioItem.web(url.absoluteString))
            XCTAssertFalse(url.absoluteString.contains("& B"))
        }
        XCTAssertNil(StudioItem.web("file:///test.jpg"))
        XCTAssertNil(StudioItem.web("https://127.0.0.1/private"))
        XCTAssertNil(StudioItem.web("https://name:pass@example.org"))
    }
    func testPixiv() {
        XCTAssertEqual(PixivStudio.artwork(URL(string:"https://www.pixiv.net/en/artworks/123?x=y")), "123")
        XCTAssertNil(PixivStudio.artwork(URL(string:"https://example.org/artworks/123")))
        XCTAssertNotNil(PixivStudio.original("https://i.pximg.net/img-original/a.png"))
        XCTAssertNil(PixivStudio.original("https://badpximg.net/a.png"))
    }
    func testLoginScope() {
        XCTAssertEqual(Set(StudioSites.names), Set(StudioLogin.sites.keys))
        XCTAssertTrue(StudioLogin.matches(".pixiv.net", site: "Pixiv"))
        XCTAssertFalse(StudioLogin.matches("fakepixiv.net", site: "Pixiv"))
        XCTAssertFalse(StudioLogin.matches("pixiv.net.example.org", site: "Pixiv"))
        let json = #"[{"name":"color","value":"blue","domain":"www.pinterest.com"}]"#
        XCTAssertTrue(StudioLogin.parse(json, site: "Pixiv").isEmpty)
        XCTAssertEqual(StudioLogin.parse(json, site: "Pinterest").first?.name, "color")
        XCTAssertEqual(StudioLogin.parse("Cookie: color=blue; fruit=apple", site: "哔哩哔哩").count, 2)
    }
}
