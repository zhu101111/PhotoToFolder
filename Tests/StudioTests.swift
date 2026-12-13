import XCTest
@testable import PhotoToFolder

final class StudioTests: XCTestCase {
    func testStudioEnvelope() throws {
        let item = StudioItem(name: "角色.png", ext: "png", bytes: 1024, thumb: nil)
        XCTAssertTrue(try JSONDecoder().decode(StudioItem.self, from: JSONEncoder().encode(item)).valid)
        XCTAssertFalse(StudioItem(name: "file", ext: "../json", bytes: 64, thumb: nil).valid)
        XCTAssertFalse(StudioItem(name: "file", ext: "png", bytes: 100_663_297, thumb: nil).valid)
        XCTAssertEqual(StudioLink.service, "pd-studio-v1")
    }
    func testSearchLinks() {
        for site in StudioSites.names {
            let url = StudioSites.search(site, "角色 A & B/图")!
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
}
