import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import PhotoToFolder

final class MediaCreationDateResolverTests: XCTestCase {
    private typealias Resolver = MediaCreationDateResolver
    private let zone = TimeZone(secondsFromGMT: 8 * 3600)!
    private let now = Date(timeIntervalSince1970: 1_735_689_600)

    private func parse(_ name: String) -> Date? {
        Resolver.filenameDate(name, now: now, zone: zone)
    }

    func testWeChatEpochSecondsAndMilliseconds() throws {
        for name in ["mmexport1712345678901.jpg", "mmexport1712345678901.mp4",
                     "wx_camera_1712345678901.jpg", "wx_camera_1712345678901.mp4",
                     "microMsg.1712345678901.jpg", "1712345678901.mp4",
                     "1712345678901_1.jpg", "mmexport1712345678901 (1).jpg"] {
            XCTAssertEqual(try XCTUnwrap(parse(name)).timeIntervalSince1970, 1_712_345_678.901,
                           accuracy: 0.0001, name)
        }
        XCTAssertEqual(parse("1712345678.jpg"), Date(timeIntervalSince1970: 1_712_345_678))
    }

    func testCalendarNamesAndCopies() throws {
        let expected = try XCTUnwrap(ISO8601DateFormatter().date(from: "2024-05-12T10:30:45Z"))
        for name in ["微信图片_20240512183045.jpg", "微信视频_20240512183045(1).mp4",
                     "微信图片_20240512183045_1.jpg", "IMG_20240512_183045.jpg",
                     "VID_20240512_183045.mp4", "20240512_183045.jpg", "2024-05-12 183045.jpg",
                     "2024-05-12_18-30-45.mp4", "Screenshot_2024-05-12-18-30-45-123_com.app.png",
                     "MP4_20240512_183045_MOVIE.mp4"] {
            XCTAssertEqual(parse(name), expected, name)
        }
    }

    func testDateOnlyUsesLocalNoon() throws {
        let expected = try XCTUnwrap(ISO8601DateFormatter().date(from: "2024-05-12T04:00:00Z"))
        XCTAssertEqual(parse("20240512.jpg"), expected)
        XCTAssertEqual(parse("2024-05-12_xxx.jpg"), expected)
        XCTAssertNotNil(parse("20240229.jpg"))
    }

    func testImpossibleDatesAndTimesAreRejected() {
        for name in ["20230229.jpg", "2024-02-30.jpg", "20001301.jpg", "19991231.jpg",
                     "20270101.jpg", "20240100.jpg", "IMG_20240512_243000.jpg",
                     "20240512_236000.mp4", "20240512_235960.jpg", "2024-05-12_25-01-01.jpg",
                     "20240512_12345.jpg", "202405121830459999.jpg"] {
            XCTAssertNil(parse(name), name)
        }
    }

    func testNumericIDAndEpochBounds() {
        for name in ["0000000000.jpg", "9999999999999.jpg", "1104537599.jpg",
                     "1735776001.jpg", "1735776000001.mp4", "QQ1712345678.jpg",
                     "order_1712345678901.jpg", "17123456789012.jpg", "mmexport171234567890.jpg"] {
            XCTAssertNil(parse(name), name)
        }
        XCTAssertNotNil(parse("1104537600.jpg"))
        XCTAssertNotNil(parse("1735776000000.mp4"))
    }

    func testLegacyOptionsAndRoundTrip() throws {
        var options = try JSONDecoder().decode(ImportOptions.self, from: Data("{}".utf8))
        XCTAssertTrue(options.recognizeFilenameDate)
        XCTAssertFalse(options.useModificationDateFallback)
        options.recognizeFilenameDate = false
        options.useModificationDateFallback = true
        XCTAssertEqual(try JSONDecoder().decode(ImportOptions.self, from: JSONEncoder().encode(options)), options)
    }

    func testPriorityAndDisabledFallbacks() {
        let name = "mmexport1712345678901.jpg"
        let original = Date(timeIntervalSince1970: 1_500_000_000)
        var options = ImportOptions()
        XCTAssertEqual(Resolver.choose(embedded: original, filename: name, modification: now,
                                       options: options).date, original)
        XCTAssertEqual(Resolver.choose(embedded: nil, filename: name, modification: now,
                                       options: options).source, .filename)
        options.recognizeFilenameDate = false
        XCTAssertNil(Resolver.choose(embedded: nil, filename: name, modification: now, options: options).date)
        options.useModificationDateFallback = true
        XCTAssertEqual(Resolver.choose(embedded: nil, filename: name, modification: now, options: options).date, now)
        XCTAssertEqual(Resolver.choose(embedded: nil, filename: name, modification: nil,
                                       options: options).source, .system)
    }

    func testExifOffsetBeatsLocalZone() {
        let date = Resolver.exifDate("2024:05:12 18:30:45", offset: "-04:30", zone: zone, now: now)
        XCTAssertEqual(date, ISO8601DateFormatter().date(from: "2024-05-12T23:00:45Z"))
        XCTAssertNil(Resolver.exifDate("2024:02:31 12:30:45", offset: nil, zone: zone, now: now))
    }

    func testActualJPEGMetadataBeatsMisleadingFilenameWithoutChangingFile() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("微信图片_20240512183045.jpg")
        let context = try XCTUnwrap(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8,
            bytesPerRow: 32, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let target = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let exif = [kCGImagePropertyExifDateTimeOriginal as String: "2022:03:10 12:15:00",
                    kCGImagePropertyExifOffsetTimeOriginal as String: "+05:30",
                    kCGImagePropertyExifDateTimeDigitized as String: "2023:05:02 01:02:03"]
        CGImageDestinationAddImage(target, try XCTUnwrap(context.makeImage()),
                                   [kCGImagePropertyExifDictionary as String: exif] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(target))
        let before = try Data(contentsOf: url)
        let file = ScannedMediaFile(fileURL: url, relativePath: url.lastPathComponent, subfolderName: nil,
                                    isVideo: false, fileSize: Int64(before.count), modificationDate: now)
        let result = await Resolver.resolve(file, options: ImportOptions())
        XCTAssertEqual(result.source, .embedded)
        XCTAssertEqual(result.date, ISO8601DateFormatter().date(from: "2022-03-10T06:45:00Z"))
        XCTAssertEqual(try Data(contentsOf: url), before)
    }

    func testWeChatAlbumCorrectionAndUndoConflict() throws {
        let current = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-11T14:18:00Z"))
        let item = try XCTUnwrap(AlbumDateChange.suggestion(id: "photo", name: "wx_camera_1733478247813.jpg",
            previous: current, isVideo: false, weChatOnly: true, now: current, zone: zone))
        XCTAssertEqual(item.proposed.timeIntervalSince1970, 1_733_478_247.813, accuracy: 0.001)
        let expected = try XCTUnwrap(ISO8601DateFormatter().date(from: "2024-12-06T17:44:07+08:00"))
        XCTAssertEqual(item.proposed.timeIntervalSince(expected), 0.813, accuracy: 0.001)
        XCTAssertTrue(item.matches(current, undo: false))
        XCTAssertTrue(item.matches(expected, undo: true))
        XCTAssertFalse(item.matches(current, undo: true))
        XCTAssertFalse(item.matches(expected, undo: false))
    }

    func testAlbumCorrectionOnlyOffersOlderDatesAndRespectsScope() {
        func suggest(_ name: String, _ previous: Date?, weChat: Bool = true) -> AlbumDateChange? {
            AlbumDateChange.suggestion(id: "video", name: name, previous: previous, isVideo: true,
                                       weChatOnly: weChat, now: now, zone: zone)
        }
        XCTAssertNotNil(suggest("mmexport1712345678901.mp4", now))
        XCTAssertNil(suggest("mmexport1712345678901.mp4", nil))
        XCTAssertNil(suggest("mmexport1712345678901.mp4", Date(timeIntervalSince1970: 1_712_345_680)))
        XCTAssertNil(suggest("mmexport1712345678901.mp4", Date(timeIntervalSince1970: 1_600_000_000)))
        XCTAssertNil(suggest("VID_20240512_183045.mp4", now))
        XCTAssertNotNil(suggest("VID_20240512_183045.mp4", now, weChat: false))
        XCTAssertNil(suggest("8e700cdaea56c827e154186edd4388a8.jpg", now, weChat: false))
    }

    func testExtendedRealWorldFilenameEpochAndCalendarFormats() throws {
        let futureNow = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-20T00:00:00Z"))
        func parseReal(_ name: String) -> Date? {
            Resolver.filenameDate(name, now: futureNow, zone: zone)
        }

        let epochSamples: [(String, TimeInterval)] = [
            ("img-1818505061_1753250754805.jpg", 1_753_250_754.805),
            ("img156047755_1754489863866.jpg", 1_754_489_863.866),
            ("img209331187_1753251394698.jpeg", 1_753_251_394.698),
            ("media_1759831870.png", 1_759_831_870),
            ("media_1759831934.png", 1_759_831_934),
            ("share_38ecda8b80ae9b6014d2f4b9f06ca3991772532449206.mp4", 1_772_532_449.206),
            ("share_a68f1e24a064eb85804a39f49297c5201770773998911.mp4", 1_770_773_998.911),
            ("1778907636644_6b2c571f.jpg", 1_778_907_636.644),
            ("sd1787825720_2.mp4", 1_787_825_720)
        ]
        for (name, expectedEpoch) in epochSamples {
            XCTAssertEqual(try XCTUnwrap(parseReal(name), name).timeIntervalSince1970, expectedEpoch, accuracy: 0.001, name)
        }

        let tgExpected = try XCTUnwrap(ISO8601DateFormatter().date(from: "2023-07-04T09:21:07+08:00"))
        XCTAssertEqual(parseReal("TG-2023-07-04-092107549.mp4"), tgExpected)

        let doubleExtExpected = try XCTUnwrap(ISO8601DateFormatter().date(from: "2024-02-02T01:10:30+08:00"))
        XCTAssertEqual(parseReal("20240202_01103045.png.jpg"), doubleExtExpected)

        // Platform IDs like 17_1519603184_.png must remain rejected.
        XCTAssertNil(parseReal("17_1519603184_.png"))

        // AlbumDateChange weChatOnly scope should include these social/export prefixes without catching standard IMG_/VID_.
        for socialName in ["img-1818505061_1753250754805.jpg", "img156047755_1754489863866.jpg",
                           "media_1759831870.png", "share_38ecda8b80ae9b6014d2f4b9f06ca3991772532449206.mp4",
                           "sd1787825720_2.mp4", "TG-2023-07-04-092107549.mp4"] {
            XCTAssertNotNil(AlbumDateChange.suggestion(id: socialName, name: socialName, previous: futureNow,
                                                       isVideo: socialName.hasSuffix(".mp4"),
                                                       weChatOnly: true, now: futureNow, zone: zone), socialName)
        }
        XCTAssertNil(AlbumDateChange.suggestion(id: "cam", name: "IMG_20240512_183045.jpg", previous: futureNow,
                                                isVideo: false, weChatOnly: true, now: futureNow, zone: zone))
    }

    func testPollutedVideoContainerDateFallsBackToEarlierFilenameWhileImageExifWins() throws {
        let futureNow = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-20T00:00:00Z"))
        let pollutedExportDate = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-11T14:22:00Z"))
        let options = ImportOptions()

        // Polluted video container date (>= 24h later than real filename timestamp) -> trust earlier filename date.
        let videoRes = Resolver.choose(
            embedded: pollutedExportDate,
            filename: "wx_camera_1712345678901.mp4",
            modification: pollutedExportDate,
            options: options,
            isVideo: true,
            now: futureNow,
            zone: zone
        )
        XCTAssertEqual(videoRes.source, .filename)
        XCTAssertEqual(try XCTUnwrap(videoRes.date).timeIntervalSince1970, 1_712_345_678.901, accuracy: 0.001)

        // Video container date within 24h of filename -> keep embedded.
        let nearDate = Date(timeIntervalSince1970: 1_712_345_678.901 + 3600)
        let nearRes = Resolver.choose(
            embedded: nearDate,
            filename: "wx_camera_1712345678901.mp4",
            modification: pollutedExportDate,
            options: options,
            isVideo: true,
            now: futureNow,
            zone: zone
        )
        XCTAssertEqual(nearRes.source, .embedded)
        XCTAssertEqual(nearRes.date, nearDate)

        // Still image with real embedded EXIF -> embedded still wins.
        let imageRes = Resolver.choose(
            embedded: pollutedExportDate,
            filename: "wx_camera_1712345678901.jpg",
            modification: pollutedExportDate,
            options: options,
            isVideo: false,
            now: futureNow,
            zone: zone
        )
        XCTAssertEqual(imageRes.source, .embedded)
        XCTAssertEqual(imageRes.date, pollutedExportDate)

        // Apple QuickTime colon-free timezone offset format parses cleanly.
        let qtDate = Resolver.parseVideoDateString("2025-11-29T08:55:53+0800")
        XCTAssertEqual(qtDate, ISO8601DateFormatter().date(from: "2025-11-29T08:55:53+08:00"))
    }
}
