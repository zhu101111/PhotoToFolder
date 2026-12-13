import XCTest
@testable import PhotoToFolder

final class StudioTests: XCTestCase {
    func testStudioEnvelope() throws {
        let item = StudioItem(name: "角色.png", ext: "png", bytes: 1024, thumb: nil)
        XCTAssertTrue(try JSONDecoder().decode(StudioItem.self, from: JSONEncoder().encode(item)).valid)
        XCTAssertFalse(StudioItem(name: "file", ext: "../json", bytes: 64, thumb: nil).valid)
        XCTAssertFalse(StudioItem(name: "file", ext: "png", bytes: 100_663_297, thumb: nil).valid)
        let file = UUID().uuidString + ".png"
        XCTAssertEqual(StudioBridge.callback(file).flatMap(StudioBridge.incomingName), file)
        XCTAssertNil(StudioBridge.callback("../" + file))
        XCTAssertNil(StudioBridge.callback("a.json"))
        XCTAssertNil(StudioBridge.callback(UUID().uuidString + ".exe"))
        let target = URL(string: "https://i.example.com/image?id=1&token=a%2Bb#part")!
        let wire = try XCTUnwrap(StudioBridge.handoff(target))
        XCTAssertEqual(StudioBridge.target(try XCTUnwrap(URL(string: wire.absoluteString))), target)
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
    func testSameDeviceFolder() throws {
        let dir = try StudioOutbox.directory()
        XCTAssertEqual(dir.lastPathComponent, "角色制卡")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent(StudioBridge.marker).path))
        XCTAssertNil(Bundle.main.object(forInfoDictionaryKey: "NSBonjourServices"))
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
