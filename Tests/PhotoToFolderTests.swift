import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import ImageIO
import UniformTypeIdentifiers
import XCTest
import SwiftUI
@testable import PhotoToFolder

final class PhotoToFolderTests: XCTestCase {
    func testDumplingChasesInBothDirectionsAndSettles() {
        XCTAssertEqual(DumplingPose(.working, elapsed: 0.5).reach, 1, accuracy: 0.001)
        XCTAssertEqual(DumplingPose(.working, elapsed: 1.5).reach, -1, accuracy: 0.001)
        XCTAssertGreaterThan(DumplingPose(.success, elapsed: 0.2).lift, 0)
        XCTAssertEqual(DumplingPose(.success, elapsed: 1.2).lift, 0)
        XCTAssertNotEqual(DumplingPose(.paused, elapsed: 0.5).stretch, DumplingPose(.paused, elapsed: 1.5).stretch)
    }

    func testDumplingReducedMotion() {
        for mood in [DumplingMood.working, .success, .failure, .partial, .paused] {
            let pose = DumplingPose(mood, elapsed: 0.45, reduced: true)
            XCTAssertEqual(pose.lift, 0)
            XCTAssertEqual(pose.stretch, 0)
            XCTAssertEqual(pose.reach, 0)
            XCTAssertEqual(pose.tilt, 0)
            XCTAssertFalse(pose.blink)
        }
    }

    @MainActor
    func testDumplingRenderedStates() throws {
        let moods: [DumplingMood] = [.working, .success, .failure, .partial, .paused]
        var samples = Set<Data>()
        for index in 0..<24 {
            let t = Double(index) / 12
            let row = HStack(spacing: 0) {
                ForEach(moods.indices, id: \.self) { n in
                    VStack(spacing: 6) {
                        DumplingFrame(mood: moods[n], size: 108, symbol: "photo.fill",
                                      pose: DumplingPose(moods[n], elapsed: t))
                        Text(moods[n].extractionLine)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .frame(width: 136, height: 42, alignment: .top)
                    }
                    .frame(width: 152, height: 178)
                }
            }
            .background(Color(rgb: 0x17292D))
            let renderer = ImageRenderer(content: row)
            renderer.scale = 1
            let image = try XCTUnwrap(renderer.uiImage)
            XCTAssertEqual(image.size.width, 760)
            let png = try XCTUnwrap(image.pngData())
            samples.insert(png)
            let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
            attachment.name = String(format: "DumplingFrame%02d", index)
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        XCTAssertGreaterThan(samples.count, 12)
    }

    private func sampleDouyinPreview(url: URL, id: String = "7000000000000000001") throws -> DouyinPostResolver.Preview {
        let json = """
        {"aweme_detail":{"aweme_id":"\(id)","images":[
            {"url_list":["https://p3.douyinpic.com/source.jpg"],
             "thumbnail":{"url_list":["https://p3.douyinpic.com/small.jpg"]}},
            {"url_list":["https://p3.douyinpic.com/second.jpg"]}]}}
        """
        return .init(post: try XCTUnwrap(DouyinPostResolver.parseAwemeDetailJSON(Data(json.utf8), originalURL: url)))
    }

    func testDouyinPreviewKeepsOriginalAndExpiresCache() throws {
        let url = try XCTUnwrap(URL(string: "https://v.douyin.com/abc/"))
        let seed = try sampleDouyinPreview(url: url)
        XCTAssertTrue(seed.needsMotionCheck)
        XCTAssertEqual(seed.post.mediaItems[0].thumbnailURL?.lastPathComponent, "small.jpg")
        XCTAssertEqual(seed.post.mediaItems[0].mediaURL.lastPathComponent, "source.jpg")
        XCTAssertEqual(seed.post.mediaItems[1].thumbnailURL, seed.post.mediaItems[1].mediaURL)
        var cache = DouyinPreviewCache()
        let now = Date()
        cache.insert(seed, for: url, now: now)
        XCTAssertEqual(cache.value(for: url, now: now.addingTimeInterval(44))?.post, seed.post)
        XCTAssertNil(cache.value(for: url, now: now.addingTimeInterval(45)))
    }

    @MainActor
    func testDouyinFirstPaintDoesNotWaitForMotion() async throws {
        let url = try XCTUnwrap(URL(string: "https://v.douyin.com/iABC123/"))
        let seed = try sampleDouyinPreview(url: url)
        let model = DirectDownloadViewModel()
        model.inputText = url.absoluteString
        model.previewLoader = { _ in seed }
        var started = false
        var cancelled = false
        model.motionLoader = { preview in
            started = true
            do { try await Task.sleep(nanoseconds: 30_000_000_000) }
            catch { cancelled = true; throw error }
            return preview.post
        }
        model.previewXPostsFromInput()
        for _ in 0..<200 {
            if started { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(started)
        XCTAssertTrue(model.showXPreviewSheet)
        XCTAssertTrue(model.checkingMotion.contains(seed.post.id))
        XCTAssertEqual(model.resolvedXPosts, [seed.post])
        XCTAssertNil(model.extraction)
        model.showXPreviewSheet = false
        for _ in 0..<200 {
            if cancelled { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(cancelled)
        XCTAssertTrue(model.checkingMotion.isEmpty)
        XCTAssertEqual(model.inputText, url.absoluteString)
        XCTAssertTrue(model.tasks.isEmpty)
    }

    @MainActor
    func testDouyinPreviewConcurrencyLimitAndFailureIsolation() async throws {
        let model = DirectDownloadViewModel()
        let urls = (1...5).map { "https://www.douyin.com/note/700000000000000000\($0)" }
        model.inputText = urls.joined(separator: "\n")
        var running = 0
        var peak = 0
        model.previewLoader = { url in
            running += 1
            peak = max(peak, running)
            defer { running -= 1 }
            try await Task.sleep(nanoseconds: 25_000_000)
            if url.lastPathComponent.hasSuffix("2") { throw DouyinPostResolveError.noMediaInPost }
            return try self.sampleDouyinPreview(url: url, id: url.lastPathComponent)
        }
        model.motionLoader = { $0.post }
        model.previewXPostsFromInput()
        for _ in 0..<200 {
            if !model.isResolvingXPosts { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(peak, 2)
        XCTAssertEqual(model.remainingLinks, 0)
        XCTAssertEqual(model.missedPosts, 1)
        XCTAssertEqual(model.resolvedXPosts.count, 4)
        model.showXPreviewSheet = false
    }

    @MainActor
    func testCancelExtractionKeepsInputAndAllowsRestart() {
        let model = DirectDownloadViewModel()
        let input = "https://v.douyin.com/iABC123/"
        model.inputText = input
        model.previewXPostsFromInput()
        let first = model.extraction?.id
        XCTAssertNotNil(first)
        model.previewXPostsFromInput()
        XCTAssertEqual(model.extraction?.id, first)
        model.cancelExtraction()
        XCTAssertNil(model.extraction)
        XCTAssertFalse(model.isResolvingXPosts)
        XCTAssertFalse(model.showXPreviewSheet)
        XCTAssertTrue(model.tasks.isEmpty)
        XCTAssertEqual(model.inputText, input)
        model.previewXPostsFromInput()
        XCTAssertNotEqual(model.extraction?.id, first)
        model.cancelExtraction()
    }

    func testDumplingDistinguishesPartialResultsAndPause() {
        XCTAssertEqual(DumplingMood.outcome(succeeded: 2, failed: 0), .success)
        XCTAssertEqual(DumplingMood.outcome(succeeded: 2, failed: 1), .partial)
        XCTAssertEqual(DumplingMood.outcome(succeeded: 0, failed: 2), .failure)
        XCTAssertEqual(DumplingMood.outcome(succeeded: 2, failed: 1, paused: true), .paused)
    }

    func testDumplingExtractionLines() {
        XCTAssertEqual(DumplingMood.working.extractionLine, "努力抓取")
        XCTAssertEqual(DumplingMood.success.extractionLine, "成功了")
        XCTAssertEqual(DumplingMood.failure.extractionLine, "提取失败了绝对不是我的错")
    }

    func testExtractionReportsActualLinkPosition() {
        var progress = ExtractionProgress(total: 3)
        XCTAssertEqual(progress.current, 1)
        progress.advance(to: 2)
        XCTAssertEqual(progress.title, "正在提取第 2 / 3 条")
        progress.advance(to: 1)
        XCTAssertEqual(progress.current, 2)
        progress.advance(to: 4)
        XCTAssertEqual(progress.current, 3)
    }

    func testExtractionWaitFeedbackAndIdentity() {
        let progress = ExtractionProgress(total: 1)
        XCTAssertNotEqual(progress.id, ExtractionProgress(total: 1).id)
        XCTAssertFalse(progress.title.contains("/"))
        XCTAssertTrue(progress.detail(at: progress.started).contains("预览"))
        XCTAssertTrue(progress.detail(at: progress.started.addingTimeInterval(4)).contains("4 秒"))
        XCTAssertTrue(progress.detail(at: progress.started.addingTimeInterval(12)).contains("多图"))
    }

    func testToolboxPinPreservesRemainingOrder() {
        let items = ToolboxItem.ordered("converter,live,dates,player,cleanup")
        let result = ToolboxItem.ordered(ToolboxItem.dates.pinned(in: items))
        XCTAssertEqual(result, [.dates, .converter, .live, .player, .cleanup, .brokenMedia, .organize, .scramble])
        XCTAssertEqual(ToolboxItem.ordered(result[0].pinned(in: result)), result)
    }

    func testToolboxLegacyOrderRestoresMissingTools() {
        let items = ToolboxItem.ordered("cleanup,invalid,cleanup,player")
        XCTAssertEqual(items, [.cleanup, .player, .brokenMedia, .organize, .dates, .converter, .live, .scramble])
        XCTAssertEqual(ToolboxItem.ordered(""), ToolboxItem.allCases)
    }

    func testLiveFormatDefaultsAndPersistence() throws {
        var options = try JSONDecoder().decode(DownloadOptions.self, from: Data("{}".utf8))
        XCTAssertEqual(options.liveFormat, .livePhoto)
        options.liveFormat = .video
        let data = try JSONEncoder().encode(options)
        XCTAssertEqual(try JSONDecoder().decode(DownloadOptions.self, from: data), options)
    }

    func testLiveDownloadRoutesOnlyMotionWithoutCoverFallback() throws {
        let still = try XCTUnwrap(URL(string: "https://example.org/cover.jpg"))
        let motion = try XCTUnwrap(URL(string: "https://example.org/track.MOV?token=test"))
        let source = DownloadTaskItem(url: still, fallbackURL: still, pairedVideoURL: motion,
                                      sourcePageURL: still, batchKey: "post", preferredFileName: "sample.jpg")
        XCTAssertEqual(source.resolvingLiveFormat(.livePhoto), source)
        let video = source.resolvingLiveFormat(.video)
        XCTAssertTrue(video.requiresMotionVideo)
        XCTAssertEqual(video.url, motion)
        XCTAssertNil(video.fallbackURL)
        XCTAssertNil(video.pairedVideoURL)
        XCTAssertEqual(video.preferredFileName, "sample_video.mov")
        XCTAssertEqual(video.batchKey, source.batchKey)
        XCTAssertEqual(video.id, source.id)
        for url in [still, motion] {
            let ordinary = DownloadTaskItem(url: url)
            XCTAssertEqual(ordinary.resolvingLiveFormat(.video), ordinary)
        }
    }

    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("PhotoToFolderTests_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    func testFolderDuplicateScanFindsRenamedMediaAndProtectsLivePhotoPairs() throws {
        let nested = tempRoot.appendingPathComponent("Nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)

        let image = Data([1, 2, 3, 4])
        let movie = Data([4, 3, 2, 1])
        try image.write(to: tempRoot.appendingPathComponent("Original.jpg"))
        try image.write(to: nested.appendingPathComponent("Renamed.jpg"))
        try Data([0, 2, 3, 4]).write(to: nested.appendingPathComponent("Different.jpg"))
        try movie.write(to: tempRoot.appendingPathComponent("Clip.mkv"))
        try movie.write(to: nested.appendingPathComponent("Copy.mkv"))
        try image.write(to: nested.appendingPathComponent("Live.jpg"))
        try movie.write(to: nested.appendingPathComponent("Live.mov"))
        try image.write(to: nested.appendingPathComponent(".Hidden.jpg"))
        try FileManager.default.createSymbolicLink(
            at: nested.appendingPathComponent("Link.jpg"),
            withDestinationURL: tempRoot.appendingPathComponent("Original.jpg")
        )

        let scan = try FolderDuplicateScanner.scan(folder: tempRoot)
        XCTAssertEqual(scan.groups.map { $0.items.map(\.relativePath) }, [
            ["Clip.mkv", "Nested/Copy.mkv"],
            ["Original.jpg", "Nested/Renamed.jpg"]
        ])
        XCTAssertEqual(scan.skippedCount, 2)
    }

    func testFolderDuplicateScanMatchesResizedJPEGCopiesAndRetainsHighResolution() throws {
        func writePhoto(_ url: URL, size: Int, flip: Bool = false) throws {
            let context = try XCTUnwrap(CGContext(
                data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ))
            context.setFillColor(red: 0.15, green: 0.5, blue: 0.75, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: size, height: size))
            context.setFillColor(red: 0.9, green: 0.25, blue: 0.1, alpha: 1)
            context.fill(CGRect(x: flip ? size / 2 : 0, y: 0, width: size / 2, height: size / 2))
            let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(
                url as CFURL, UTType.jpeg.identifier as CFString, 1, nil
            ))
            CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), [
                kCGImageDestinationLossyCompressionQuality: size < 100 ? 0.5 : 0.95
            ] as CFDictionary)
            XCTAssertTrue(CGImageDestinationFinalize(destination))
        }

        let high = tempRoot.appendingPathComponent("High.jpg")
        let low = tempRoot.appendingPathComponent("Thumb.jpg")
        let different = tempRoot.appendingPathComponent("Different.jpg")
        try writePhoto(high, size: 320)
        try writePhoto(low, size: 64)
        try writePhoto(different, size: 64, flip: true)

        XCTAssertTrue(try FolderDuplicateScanner.scan(folder: tempRoot).groups.isEmpty)
        let scan = try FolderDuplicateScanner.scan(folder: tempRoot, mode: .resized)
        XCTAssertEqual(scan.groups.map { $0.items.map(\.id) }, [["High.jpg", "Thumb.jpg"]])
        let group = try XCTUnwrap(scan.groups.first)
        XCTAssertEqual(group.resolutions["High.jpg"], "320 × 320")
        XCTAssertEqual(group.resolutions["Thumb.jpg"], "64 × 64")

        let keepHigh = FolderDuplicateScanner.clean(folder: tempRoot, groups: scan.groups, selected: ["High.jpg"])
        XCTAssertEqual(keepHigh.removedCount, 0)
        let cleanup = FolderDuplicateScanner.clean(folder: tempRoot, groups: scan.groups, selected: ["Thumb.jpg"])
        XCTAssertEqual(cleanup.removedCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: high.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: different.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: low.path))
    }

    func testFolderDuplicateScanMatchesToneShiftedAndSquareCroppedThumbnails() throws {
        func makeSceneImage(width: Int, height: Int, brightnessOffset: CGFloat = 0, flipped: Bool = false) throws -> CGImage {
            let context = try XCTUnwrap(CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ))
            let clamp = { (v: CGFloat) in min(1, max(0, v + brightnessOffset)) }
            context.setFillColor(red: clamp(0.18), green: clamp(0.42), blue: clamp(0.70), alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))

            let accentX = flipped ? CGFloat(width) * 0.55 : CGFloat(width) * 0.25
            context.setFillColor(red: clamp(0.75), green: clamp(0.22), blue: clamp(0.16), alpha: 1)
            context.fill(CGRect(x: accentX, y: CGFloat(height) * 0.2, width: CGFloat(width) * 0.28, height: CGFloat(height) * 0.45))

            context.setFillColor(red: clamp(0.68), green: clamp(0.72), blue: clamp(0.20), alpha: 1)
            context.fill(CGRect(x: CGFloat(width) * 0.35, y: CGFloat(height) * 0.65, width: CGFloat(width) * 0.3, height: CGFloat(height) * 0.25))
            return try XCTUnwrap(context.makeImage())
        }

        func writeJPEG(_ image: CGImage, to url: URL, quality: CGFloat) throws {
            let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(
                url as CFURL, UTType.jpeg.identifier as CFString, 1, nil
            ))
            CGImageDestinationAddImage(destination, image, [
                kCGImageDestinationLossyCompressionQuality: quality
            ] as CFDictionary)
            XCTAssertTrue(CGImageDestinationFinalize(destination))
        }

        let highImage = try makeSceneImage(width: 480, height: 360)
        try writeJPEG(highImage, to: tempRoot.appendingPathComponent("High.jpg"), quality: 0.95)

        let toneShiftedThumb = try makeSceneImage(width: 120, height: 90, brightnessOffset: 0.14)
        try writeJPEG(toneShiftedThumb, to: tempRoot.appendingPathComponent("ToneShiftedThumb.jpg"), quality: 0.45)

        let centerCropRect = CGRect(x: 60, y: 0, width: 360, height: 360)
        let cropped = try XCTUnwrap(highImage.cropping(to: centerCropRect))
        let squareContext = try XCTUnwrap(CGContext(
            data: nil, width: 100, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        squareContext.interpolationQuality = .high
        squareContext.draw(cropped, in: CGRect(x: 0, y: 0, width: 100, height: 100))
        try writeJPEG(try XCTUnwrap(squareContext.makeImage()), to: tempRoot.appendingPathComponent("SquareThumb.jpg"), quality: 0.5)

        let differentThumb = try makeSceneImage(width: 120, height: 90, flipped: true)
        try writeJPEG(differentThumb, to: tempRoot.appendingPathComponent("Different.jpg"), quality: 0.8)

        let scan = try FolderDuplicateScanner.scan(folder: tempRoot, mode: .resized)
        XCTAssertEqual(scan.groups.count, 1)
        let ids = scan.groups.first?.items.map(\.id) ?? []
        XCTAssertEqual(ids.first, "High.jpg")
        XCTAssertEqual(Set(ids), ["High.jpg", "ToneShiftedThumb.jpg", "SquareThumb.jpg"])
    }

    func testFolderDuplicateScanReadsMultiFrameImagesAndKeepsLivePhotoProtected() throws {
        func makeFrame(r: CGFloat, g: CGFloat, b: CGFloat, width: Int, height: Int) throws -> CGImage {
            let context = try XCTUnwrap(CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ))
            context.setFillColor(red: r, green: g, blue: b, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.setFillColor(red: 0.9, green: 0.85, blue: 0.15, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height / 2))
            return try XCTUnwrap(context.makeImage())
        }

        let gifURL = tempRoot.appendingPathComponent("Live.gif")
        let gifDest = try XCTUnwrap(CGImageDestinationCreateWithURL(
            gifURL as CFURL, UTType.gif.identifier as CFString, 2, nil
        ))
        CGImageDestinationAddImage(gifDest, try makeFrame(r: 0.15, g: 0.35, b: 0.75, width: 240, height: 180), nil)
        CGImageDestinationAddImage(gifDest, try makeFrame(r: 0.15, g: 0.35, b: 0.75, width: 240, height: 180), nil)
        XCTAssertTrue(CGImageDestinationFinalize(gifDest))

        try Data([1, 2, 3, 4]).write(to: tempRoot.appendingPathComponent("Live.mov"))

        let thumbURL = tempRoot.appendingPathComponent("LiveThumb.png")
        let pngDest = try XCTUnwrap(CGImageDestinationCreateWithURL(
            thumbURL as CFURL, UTType.png.identifier as CFString, 1, nil
        ))
        CGImageDestinationAddImage(pngDest, try makeFrame(r: 0.15, g: 0.35, b: 0.75, width: 80, height: 60), nil)
        XCTAssertTrue(CGImageDestinationFinalize(pngDest))

        let scan = try FolderDuplicateScanner.scan(folder: tempRoot, mode: .resized)
        XCTAssertEqual(scan.groups.map { $0.items.map(\.id) }, [["Live.gif", "LiveThumb.png"]])

        let deleteProtected = FolderDuplicateScanner.clean(folder: tempRoot, groups: scan.groups, selected: ["Live.gif"])
        XCTAssertEqual(deleteProtected.removedCount, 0)
        let deleteThumb = FolderDuplicateScanner.clean(folder: tempRoot, groups: scan.groups, selected: ["LiveThumb.png"])
        XCTAssertEqual(deleteThumb.removedCount, 1)
    }

    func testFolderDuplicateCleanupRevalidatesBothFilesAndKeepsOneCopy() throws {
        let keeper = tempRoot.appendingPathComponent("A.jpg")
        let changed = tempRoot.appendingPathComponent("B.jpg")
        let duplicate = tempRoot.appendingPathComponent("C.jpg")
        let original = Data([1, 2, 3])
        let replacement = Data([4, 5, 6])

        for url in [keeper, changed, duplicate] {
            try original.write(to: url)
        }
        let scan = try FolderDuplicateScanner.scan(folder: tempRoot)
        XCTAssertEqual(scan.groups.count, 1)
        let all = FolderDuplicateScanner.clean(folder: tempRoot, groups: scan.groups, selected: ["A.jpg", "B.jpg", "C.jpg"])
        XCTAssertEqual(all.removedCount, 0)
        XCTAssertEqual(all.skippedCount, 3)

        try replacement.write(to: keeper)
        let staleKeeper = FolderDuplicateScanner.clean(folder: tempRoot, groups: scan.groups, selected: ["B.jpg", "C.jpg"])
        XCTAssertEqual(staleKeeper.removedCount, 0)
        XCTAssertEqual(staleKeeper.skippedCount, 2)

        try original.write(to: keeper)
        try replacement.write(to: changed)
        let result = FolderDuplicateScanner.clean(folder: tempRoot, groups: scan.groups, selected: ["B.jpg", "C.jpg"])
        XCTAssertEqual(result.removedCount, 1)
        XCTAssertEqual(result.skippedCount, 1)
        XCTAssertEqual(try Data(contentsOf: keeper), original)
        XCTAssertEqual(try Data(contentsOf: changed), replacement)
        XCTAssertFalse(FileManager.default.fileExists(atPath: duplicate.path))
    }

    func testSanitizeFolderNameReplacesIllegalCharactersAndFallback() {
        XCTAssertEqual(FilenameSanitizer.sanitizeFolderName("旅行/2026:日本*"), "旅行_2026_日本_")
        XCTAssertEqual(FilenameSanitizer.sanitizeFolderName("   ...   "), "未命名相簿")
        XCTAssertEqual(FilenameSanitizer.sanitizeFolderName(".."), "未命名相簿")
    }

    func testYearMonthFolderNameFormatting() {
        var comps = DateComponents()
        comps.calendar = Calendar(identifier: .gregorian)
        comps.timeZone = .current
        comps.year = 2026
        comps.month = 5
        comps.day = 9
        let date = comps.date
        XCTAssertEqual(FilenameSanitizer.yearMonthFolderName(for: date), "2026-05")
        XCTAssertEqual(FilenameSanitizer.yearMonthFolderName(for: nil), "未知日期")
    }

    func testSanitizeFileNamePreservesExtension() {
        let name = FilenameSanitizer.sanitizeFileName("IMG:001/test.HEIC", fallbackStem: "MEDIA_1", fallbackExtension: "heic")
        XCTAssertEqual(name, "IMG_001_test.HEIC")
    }

    func testUniqueDestinationURLAvoidsOverwrite() throws {
        let first = tempRoot.appendingPathComponent("IMG_0001.JPG")
        try Data([1, 2, 3]).write(to: first)

        let second = FilenameSanitizer.uniqueDestinationURL(in: tempRoot, preferredFileName: "IMG_0001.JPG")
        XCTAssertEqual(second.lastPathComponent, "IMG_0001_2.JPG")

        try Data([4, 5, 6]).write(to: second)
        let third = FilenameSanitizer.uniqueDestinationURL(in: tempRoot, preferredFileName: "IMG_0001.JPG")
        XCTAssertEqual(third.lastPathComponent, "IMG_0001_3.JPG")
    }

    func testSyncManifestRoundTripAndDeletedFileDetection() throws {
        let albumDir = tempRoot.appendingPathComponent("测试相簿", isDirectory: true)
        try FileManager.default.createDirectory(at: albumDir, withIntermediateDirectories: true)

        let exportedFile = albumDir.appendingPathComponent("IMG_1001.HEIC")
        try Data(repeating: 0xAB, count: 64).write(to: exportedFile)

        var manifest = SyncManifest()
        let key = SyncManifest.recordKey(albumId: "album-1", assetId: "asset-1", resourceTag: "photo")
        manifest.upsert(SyncRecord(
            albumId: "album-1",
            assetId: "asset-1",
            resourceTag: "photo",
            relativePath: "测试相簿/IMG_1001.HEIC",
            fileSize: 64,
            exportedAt: Date()
        ))

        try SyncManifestStore.save(manifest, to: tempRoot)
        let reloaded = SyncManifestStore.load(from: tempRoot)
        XCTAssertNotNil(reloaded.existingValidFileURL(forKey: key, in: tempRoot))

        // Deleting the exported file should invalidate the skip check so next sync restores it.
        try FileManager.default.removeItem(at: exportedFile)
        XCTAssertNil(reloaded.existingValidFileURL(forKey: key, in: tempRoot))
    }

    func testSyncManifestWALReplaySurvivesCrashBeforeCompact() throws {
        let albumDir = tempRoot.appendingPathComponent("旅行", isDirectory: true)
        try FileManager.default.createDirectory(at: albumDir, withIntermediateDirectories: true)

        let fileURL = albumDir.appendingPathComponent("IMG_2002.MOV")
        try Data(repeating: 0xCD, count: 128).write(to: fileURL)

        let record = SyncRecord(
            albumId: "album-trip",
            assetId: "asset-2002",
            resourceTag: "video",
            relativePath: "旅行/IMG_2002.MOV",
            fileSize: 128,
            exportedAt: Date()
        )
        try SyncManifestStore.appendWALRecord(
            record,
            folderMapping: (albumId: "album-trip", folderName: "旅行"),
            to: tempRoot
        )

        // Simulate crash before SyncManifestStore.save() was ever called.
        let recovered = SyncManifestStore.load(from: tempRoot)
        let key = SyncManifest.recordKey(albumId: "album-trip", assetId: "asset-2002", resourceTag: "video")
        XCTAssertNotNil(recovered.existingValidFileURL(forKey: key, in: tempRoot))
        XCTAssertEqual(recovered.albumFolderNames["album-trip"], "旅行")

        // Compacting should fold WAL into primary manifest and remove the WAL file.
        try SyncManifestStore.save(recovered, to: tempRoot)
        XCTAssertFalse(FileManager.default.fileExists(atPath: SyncManifestStore.walURL(in: tempRoot).path))
    }

    func testSyncManifestFallsBackToBackupWhenPrimaryCorrupted() throws {
        let albumDir = tempRoot.appendingPathComponent("收藏", isDirectory: true)
        try FileManager.default.createDirectory(at: albumDir, withIntermediateDirectories: true)
        let fileURL = albumDir.appendingPathComponent("IMG_3003.JPG")
        try Data(repeating: 0xEF, count: 32).write(to: fileURL)

        var manifest = SyncManifest()
        manifest.upsert(SyncRecord(
            albumId: "fav",
            assetId: "a3003",
            resourceTag: "photo",
            relativePath: "收藏/IMG_3003.JPG",
            fileSize: 32,
            exportedAt: Date()
        ))
        // First save creates primary; second save rotates previous primary into .bak.
        try SyncManifestStore.save(manifest, to: tempRoot)
        try SyncManifestStore.save(manifest, to: tempRoot)

        // Corrupt the primary manifest file.
        try Data("{corrupted json".utf8).write(to: SyncManifestStore.manifestURL(in: tempRoot))

        let recovered = SyncManifestStore.load(from: tempRoot)
        let key = SyncManifest.recordKey(albumId: "fav", assetId: "a3003", resourceTag: "photo")
        XCTAssertNotNil(recovered.existingValidFileURL(forKey: key, in: tempRoot))
    }

    func testCleanupOrphanedTempFilesOnlyRemovesManagedTemps() throws {
        let subDir = tempRoot.appendingPathComponent("子目录", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)

        let v2Temp = subDir.appendingPathComponent("\(FilenameSanitizer.tempFilePrefix)\(UUID().uuidString)_big.mov")
        let v1Temp = subDir.appendingPathComponent(".tmp_\(UUID().uuidString)_old.heic")
        let normalFile = subDir.appendingPathComponent("IMG_0001.HEIC")
        let userDotFile = subDir.appendingPathComponent(".user_notes.txt")

        try Data([1]).write(to: v2Temp)
        try Data([1]).write(to: v1Temp)
        try Data([1]).write(to: normalFile)
        try Data([1]).write(to: userDotFile)

        let removed = FilenameSanitizer.cleanupOrphanedTempFiles(in: tempRoot)
        XCTAssertEqual(removed, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: v2Temp.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: v1Temp.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: normalFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: userDotFile.path))
    }

    func testSilentWAVHeaderValidity() {
        let wav = BackgroundExecutionManager.makeSilentWAVData(durationSeconds: 1, sampleRate: 8000)
        XCTAssertEqual(wav.count, 44 + 8000 * 2)
        XCTAssertEqual(String(data: wav.subdata(in: 0..<4), encoding: .ascii), "RIFF")
        XCTAssertEqual(String(data: wav.subdata(in: 8..<12), encoding: .ascii), "WAVE")
        XCTAssertEqual(String(data: wav.subdata(in: 36..<40), encoding: .ascii), "data")
    }

    func testOutOfDiskSpaceErrorDetection() {
        let posixErr = NSError(domain: NSPOSIXErrorDomain, code: Int(POSIXErrorCode.ENOSPC.rawValue))
        let cocoaErr = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError)
        let otherErr = NSError(domain: NSPOSIXErrorDomain, code: Int(POSIXErrorCode.ENOENT.rawValue))

        XCTAssertTrue(PhotoExportService.isOutOfDiskSpaceError(posixErr))
        XCTAssertTrue(PhotoExportService.isOutOfDiskSpaceError(cocoaErr))
        XCTAssertFalse(PhotoExportService.isOutOfDiskSpaceError(otherErr))
    }

    func testNumberedFileNameFormatting() {
        XCTAssertEqual(FilenameSanitizer.numberedFileName("IMG_1234.MOV", oneBasedIndex: 1, totalCount: 50), "0001_IMG_1234.MOV")
        XCTAssertEqual(FilenameSanitizer.numberedFileName("IMG_1234.MOV", oneBasedIndex: 12, totalCount: 12000), "00012_IMG_1234.MOV")
    }

    func testExportOptionsBackwardsCompatibleFileDateDecoding() throws {
        // Legacy v1.1 JSON using preserveCreationDate = false should decode as .exportTime.
        let legacyJSON = #"{"preserveCreationDate": false, "incrementalSkip": true}"#.data(using: .utf8)!
        let decodedLegacy = try JSONDecoder().decode(ExportOptions.self, from: legacyJSON)
        XCTAssertEqual(decodedLegacy.fileDateStrategy, .exportTime)
        XCTAssertFalse(decodedLegacy.preserveOrderWithNumberPrefix)
        XCTAssertTrue(decodedLegacy.smartMatchExistingDestination)

        // New v1.2 JSON should round-trip fileDateStrategy, preserveOrderWithNumberPrefix, and smartMatchExistingDestination cleanly.
        var modern = ExportOptions()
        modern.fileDateStrategy = .originalCreationDate
        modern.preserveOrderWithNumberPrefix = true
        modern.smartMatchExistingDestination = false
        let encoded = try JSONEncoder().encode(modern)
        let decodedModern = try JSONDecoder().decode(ExportOptions.self, from: encoded)
        XCTAssertEqual(decodedModern.fileDateStrategy, .originalCreationDate)
        XCTAssertTrue(decodedModern.preserveOrderWithNumberPrefix)
        XCTAssertFalse(decodedModern.smartMatchExistingDestination)
    }

    func testExportDestinationIndexMatchesExactPrefixSuffixAndCrossFolder() throws {
        let tripDir = tempRoot.appendingPathComponent("海边旅行", isDirectory: true)
        let otherDir = tempRoot.appendingPathComponent("其他文件夹", isDirectory: true)
        try FileManager.default.createDirectory(at: tripDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: otherDir, withIntermediateDirectories: true)

        try Data(repeating: 0x11, count: 100).write(to: tripDir.appendingPathComponent("IMG_1234.HEIC"))
        try Data(repeating: 0x22, count: 200).write(to: tripDir.appendingPathComponent("0001_IMG_2000.JPG"))
        try Data(repeating: 0x33, count: 300).write(to: tripDir.appendingPathComponent("IMG_3000_2.MOV"))
        try Data(repeating: 0x44, count: 400).write(to: tripDir.appendingPathComponent("IMG_4000 (2).PNG"))
        try Data(repeating: 0x55, count: 500).write(to: otherDir.appendingPathComponent("IMG_5000.HEIC"))
        try Data(repeating: 0x66, count: 600).write(to: tripDir.appendingPathComponent("IMG_0002.JPG"))
        try Data("{}".utf8).write(to: tempRoot.appendingPathComponent(".photo-folder-sync.json"))

        let index = ExportDestinationIndex.build(in: tempRoot)
        XCTAssertFalse(index.isEmpty)

        // Exact match in target folder
        XCTAssertEqual(
            index.findMetadataMatch(
                inRelativeFolder: "海边旅行",
                sanitizedFileName: "IMG_1234.HEIC",
                preferredFileName: "IMG_1234.HEIC",
                expectedSize: 100,
                matchAcrossFolders: false
            )?.relativePath,
            "海边旅行/IMG_1234.HEIC"
        )

        // Different byte size must NOT match
        XCTAssertNil(
            index.findMetadataMatch(
                inRelativeFolder: "海边旅行",
                sanitizedFileName: "IMG_1234.HEIC",
                preferredFileName: "IMG_1234.HEIC",
                expectedSize: 101,
                matchAcrossFolders: true
            )
        )

        // Order-numbered prefix `0001_` stripped match
        XCTAssertEqual(
            index.findMetadataMatch(
                inRelativeFolder: "海边旅行",
                sanitizedFileName: "IMG_2000.JPG",
                preferredFileName: "IMG_2000.JPG",
                expectedSize: 200,
                matchAcrossFolders: false
            )?.relativePath,
            "海边旅行/0001_IMG_2000.JPG"
        )

        // `_2` and ` (2)` duplicate suffix match
        XCTAssertEqual(
            index.findMetadataMatch(
                inRelativeFolder: "海边旅行",
                sanitizedFileName: "IMG_3000.MOV",
                preferredFileName: "IMG_3000.MOV",
                expectedSize: 300,
                matchAcrossFolders: false
            )?.relativePath,
            "海边旅行/IMG_3000_2.MOV"
        )
        XCTAssertEqual(
            index.findMetadataMatch(
                inRelativeFolder: "海边旅行",
                sanitizedFileName: "IMG_4000.PNG",
                preferredFileName: "IMG_4000.PNG",
                expectedSize: 400,
                matchAcrossFolders: false
            )?.relativePath,
            "海边旅行/IMG_4000 (2).PNG"
        )

        // Leading-zero 4-digit camera IDs (`IMG_0002.JPG`) must NOT collapse into `img.jpg`
        XCTAssertEqual(ExportDestinationIndex.canonicalFileName("IMG_0002.JPG"), "img_0002.jpg")
        XCTAssertNil(
            index.findMetadataMatch(
                inRelativeFolder: "海边旅行",
                sanitizedFileName: "IMG.JPG",
                preferredFileName: "IMG.JPG",
                expectedSize: 600,
                matchAcrossFolders: true
            )
        )

        // Cross-folder match respects `matchAcrossFolders`
        XCTAssertNil(
            index.findMetadataMatch(
                inRelativeFolder: "海边旅行",
                sanitizedFileName: "IMG_5000.HEIC",
                preferredFileName: "IMG_5000.HEIC",
                expectedSize: 500,
                matchAcrossFolders: false
            )
        )
        XCTAssertEqual(
            index.findMetadataMatch(
                inRelativeFolder: "海边旅行",
                sanitizedFileName: "IMG_5000.HEIC",
                preferredFileName: "IMG_5000.HEIC",
                expectedSize: 500,
                matchAcrossFolders: true
            )?.relativePath,
            "其他文件夹/IMG_5000.HEIC"
        )
    }

    func testExportDestinationIndexContentMatchCatchesRenamedFilesAndRejectsDifferentBytes() throws {
        let dir = tempRoot.appendingPathComponent("相册", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let payloadA = Data((0..<2048).map { UInt8($0 & 0xFF) })
        let payloadB = Data((0..<2048).map { UInt8((255 - $0) & 0xFF) })

        let existingURL = dir.appendingPathComponent("x_downloaded_original.jpg")
        try payloadA.write(to: existingURL)

        let tempSame = tempRoot.appendingPathComponent(".tmp_p2f_same.jpg")
        let tempDifferent = tempRoot.appendingPathComponent(".tmp_p2f_diff.jpg")
        try payloadA.write(to: tempSame)
        try payloadB.write(to: tempDifferent)

        var index = ExportDestinationIndex.build(in: tempRoot)

        // Renamed file with identical bytes must be matched via content fingerprint
        let hit = index.findContentMatch(
            forTempFile: tempSame,
            fileSize: Int64(payloadA.count),
            inRelativeFolder: "另一相簿",
            matchAcrossFolders: true
        )
        XCTAssertEqual(hit?.relativePath, "相册/x_downloaded_original.jpg")

        // Same byte size but different content must NOT false-positive match
        let miss = index.findContentMatch(
            forTempFile: tempDifferent,
            fileSize: Int64(payloadB.count),
            inRelativeFolder: "相册",
            matchAcrossFolders: true
        )
        XCTAssertNil(miss)

        // Recording a newly exported file immediately deduplicates subsequent identical items
        let newlyWritten = dir.appendingPathComponent("IMG_9001.JPG")
        try payloadB.write(to: newlyWritten)
        index.recordExportedFile(
            url: newlyWritten,
            relativePath: "相册/IMG_9001.JPG",
            relativeFolder: "相册",
            fileSize: Int64(payloadB.count)
        )
        let intraBatchHit = index.findContentMatch(
            forTempFile: tempDifferent,
            fileSize: Int64(payloadB.count),
            inRelativeFolder: "相册",
            matchAcrossFolders: false
        )
        XCTAssertEqual(intraBatchHit?.relativePath, "相册/IMG_9001.JPG")
    }

    func testSyncManifestCrossScopeLookupFindsExistingExportedFile() throws {
        let recentDir = tempRoot.appendingPathComponent("最近保存", isDirectory: true)
        try FileManager.default.createDirectory(at: recentDir, withIntermediateDirectories: true)
        let fileURL = recentDir.appendingPathComponent("IMG_7777.HEIC")
        try Data("photo-bytes".utf8).write(to: fileURL)

        var manifest = SyncManifest()
        manifest.upsert(SyncRecord(
            albumId: "picked::最近保存",
            assetId: "asset-7777",
            resourceTag: "photo",
            relativePath: "最近保存/IMG_7777.HEIC",
            fileSize: 11,
            exportedAt: Date()
        ))

        XCTAssertNil(
            manifest.existingValidFileURL(
                matchingAssetId: "asset-7777",
                resourceTag: "photo",
                preferredRelativeFolder: "海边旅行",
                allowAnyFolder: false,
                in: tempRoot
            )
        )
        XCTAssertEqual(
            manifest.existingValidFileURL(
                matchingAssetId: "asset-7777",
                resourceTag: "photo",
                preferredRelativeFolder: "最近保存",
                allowAnyFolder: false,
                in: tempRoot
            )?.relativePath,
            "最近保存/IMG_7777.HEIC"
        )
        XCTAssertEqual(
            manifest.existingValidFileURL(
                matchingAssetId: "asset-7777",
                resourceTag: "photo",
                preferredRelativeFolder: "海边旅行",
                allowAnyFolder: true,
                in: tempRoot
            )?.relativePath,
            "最近保存/IMG_7777.HEIC"
        )
    }

    func testFolderDuplicateScannerCleansThroughSymlinkedRootAndUnicodeFolderName() throws {
        let realRoot = tempRoot.appendingPathComponent("real-target", isDirectory: true)
        let chineseDir = realRoot.appendingPathComponent("中文相册", isDirectory: true)
        let backupDir = realRoot.appendingPathComponent("备份", isDirectory: true)
        try FileManager.default.createDirectory(at: chineseDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)

        let payload = Data((0..<1024).map { UInt8(($0 * 7) & 0xFF) })
        let keeperFile = chineseDir.appendingPathComponent("测试照片.jpg")
        let duplicateFile = backupDir.appendingPathComponent("测试照片.jpg")
        try payload.write(to: keeperFile)
        try payload.write(to: duplicateFile)

        let symlinkRoot = tempRoot.appendingPathComponent("symlink-root")
        try FileManager.default.createSymbolicLink(at: symlinkRoot, withDestinationURL: realRoot)

        let scan = try FolderDuplicateScanner.scan(folder: symlinkRoot, mode: .exact)
        XCTAssertEqual(scan.groups.count, 1)
        let group = try XCTUnwrap(scan.groups.first)
        XCTAssertEqual(group.items.count, 2)
        XCTAssertTrue(group.items.allSatisfy { !$0.relativePath.hasPrefix("real-target/") })

        let target = group.items[1]
        let cleanup = FolderDuplicateScanner.clean(
            folder: symlinkRoot,
            groups: scan.groups,
            selected: [target.id]
        )
        XCTAssertEqual(cleanup.removedCount, 1)
        XCTAssertEqual(cleanup.skippedCount, 0)
        XCTAssertEqual(cleanup.removedIDs, [target.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: realRoot.appendingPathComponent(group.items[0].relativePath).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: realRoot.appendingPathComponent(target.relativePath).path))
    }

    func testFolderTimeOrganizerFormatsMultiYearSlashAndDashStyles() {
        let tz = TimeZone(secondsFromGMT: 8 * 3600)!
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let d2024 = cal.date(from: DateComponents(year: 2024, month: 3, day: 15, hour: 12))!
        let d2025 = cal.date(from: DateComponents(year: 2025, month: 8, day: 21, hour: 12))!
        let d2026 = cal.date(from: DateComponents(year: 2026, month: 10, day: 2, hour: 12))!

        XCTAssertEqual(FolderTimeStyle.yearSlashMonth.folderPath(for: d2024, timeZone: tz), "2024/3月")
        XCTAssertEqual(FolderTimeStyle.yearSlashMonth.folderPath(for: d2025, timeZone: tz), "2025/8月")
        XCTAssertEqual(FolderTimeStyle.yearSlashMonth.folderPath(for: d2026, timeZone: tz), "2026/10月")
        XCTAssertEqual(FolderTimeStyle.yearSlashMonth.folderPath(for: nil, timeZone: tz), "未知日期")

        XCTAssertEqual(FolderTimeStyle.yearDashMonth.folderPath(for: d2024, timeZone: tz), "2024-03")
        XCTAssertEqual(FolderTimeStyle.yearDashMonth.folderPath(for: d2025, timeZone: tz), "2025-08")
        XCTAssertEqual(FolderTimeStyle.yearDashMonth.folderPath(for: d2026, timeZone: tz), "2026-10")
        XCTAssertEqual(FolderTimeStyle.yearDashMonth.folderPath(for: nil, timeZone: tz), "未知日期")
    }

    func testFolderTimeOrganizerMoveInPlaceMultiYearLivePhotoPairAndUndo() async throws {
        let root = tempRoot.appendingPathComponent("organize-root", isDirectory: true)
        let oldSub = root.appendingPathComponent("自选导出", isDirectory: true)
        let existingMonth = root.appendingPathComponent("2025/8月", isDirectory: true)
        try FileManager.default.createDirectory(at: oldSub, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: existingMonth, withIntermediateDirectories: true)

        // Multi-year files: 2025 photo + 2026 Live Photo pair + already-in-place 2025 photo
        try Data("photo-2025".utf8).write(to: oldSub.appendingPathComponent("IMG_20250821_120000.jpg"))
        try Data("still-2026".utf8).write(to: oldSub.appendingPathComponent("IMG_20261002_093000.jpg"))
        try Data("video-2026".utf8).write(to: oldSub.appendingPathComponent("IMG_20261002_093000.mov"))
        try Data("already-here".utf8).write(to: existingMonth.appendingPathComponent("IMG_20250801_080000.jpg"))

        let opts = FolderTimeOrganizerOptions(
            style: .yearSlashMonth,
            operationMode: .moveInPlace,
            includeSubfolders: true,
            recognizeFilenameDate: true,
            useFileDateFallback: false,
            removeEmptySourceSubfolders: true
        )

        let tz = TimeZone(secondsFromGMT: 8 * 3600)!
        let plan = try await FolderTimeOrganizerService.scanPlan(
            sourceURL: root,
            destinationURL: nil,
            options: opts,
            timeZone: tz
        )

        // Live Photo pair counts as 1 paired item, total = 3 items across 2026/10月 & 2025/8月
        XCTAssertEqual(plan.totalItems, 3)
        XCTAssertEqual(plan.actionableItems, 2)
        XCTAssertEqual(plan.alreadyInPlaceItems, 1)
        XCTAssertEqual(plan.groups.map(\.targetFolder), ["2026/10月", "2025/8月"])

        let result = try await FolderTimeOrganizerService.execute(
            plan: plan,
            sourceURL: root,
            destinationURL: nil,
            options: opts
        )
        XCTAssertEqual(result.movedOrCopiedCount, 2)
        XCTAssertEqual(result.alreadyInPlaceCount, 1)
        XCTAssertEqual(result.failedCount, 0)
        XCTAssertEqual(result.removedEmptyDirsCount, 1)

        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("2025/8月/IMG_20250821_120000.jpg").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("2026/10月/IMG_20261002_093000.jpg").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("2026/10月/IMG_20261002_093000.mov").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldSub.path))

        // Undo restores all moved files back to 自选导出
        let restored = try FolderTimeOrganizerService.undoMove(records: result.movedRecords, rootURL: root)
        XCTAssertEqual(restored, 3)
        XCTAssertTrue(FileManager.default.fileExists(atPath: oldSub.appendingPathComponent("IMG_20250821_120000.jpg").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: oldSub.appendingPathComponent("IMG_20261002_093000.jpg").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: oldSub.appendingPathComponent("IMG_20261002_093000.mov").path))
    }

    func testFolderTimeOrganizerCopyModeSkipsDuplicateAndRenamesDifferentContent() async throws {
        let src = tempRoot.appendingPathComponent("org-src", isDirectory: true)
        let dst = tempRoot.appendingPathComponent("org-dst", isDirectory: true)
        let existingDir = dst.appendingPathComponent("2025-11", isDirectory: true)
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: existingDir, withIntermediateDirectories: true)

        let sameBytes = Data("identical-photo-data".utf8)
        let diffBytesA = Data("version-A-bytes".utf8)
        let diffBytesB = Data("version-B-bytes".utf8)

        try sameBytes.write(to: src.appendingPathComponent("IMG_20251105_100000.jpg"))
        try sameBytes.write(to: existingDir.appendingPathComponent("IMG_20251105_100000.jpg"))
        try diffBytesA.write(to: src.appendingPathComponent("IMG_20251106_100000.jpg"))
        try diffBytesB.write(to: existingDir.appendingPathComponent("IMG_20251106_100000.jpg"))

        let opts = FolderTimeOrganizerOptions(
            style: .yearDashMonth,
            operationMode: .copyToDestination,
            includeSubfolders: true,
            recognizeFilenameDate: true,
            useFileDateFallback: false
        )
        let tz = TimeZone(secondsFromGMT: 8 * 3600)!
        let plan = try await FolderTimeOrganizerService.scanPlan(
            sourceURL: src,
            destinationURL: dst,
            options: opts,
            timeZone: tz
        )
        let result = try await FolderTimeOrganizerService.execute(
            plan: plan,
            sourceURL: src,
            destinationURL: dst,
            options: opts
        )

        XCTAssertEqual(result.skippedDuplicateCount, 1)
        XCTAssertEqual(result.movedOrCopiedCount, 1)
        XCTAssertEqual(result.failedCount, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: existingDir.appendingPathComponent("IMG_20251106_100000_2.jpg").path))
        // Source files must stay untouched in copy mode
        XCTAssertTrue(FileManager.default.fileExists(atPath: src.appendingPathComponent("IMG_20251105_100000.jpg").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: src.appendingPathComponent("IMG_20251106_100000.jpg").path))
    }

    func testBrokenMediaCleanerDetectsEmptyFakeTruncatedAndKeepsHealthyImagesAndAVI() async throws {
        let root = tempRoot.appendingPathComponent("broken-scan", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        // 1. Healthy PNG image
        let validPNG = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).pngData { ctx in
            UIColor.systemTeal.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        }
        let validPNGURL = root.appendingPathComponent("valid.png")
        try validPNG.write(to: validPNGURL)

        // 2. Healthy non-Apple AVI video (must NOT be false-positive flagged)
        let bundle = Bundle(for: type(of: self))
        let aviSource = try XCTUnwrap(bundle.url(forResource: "LegacyMPEG4", withExtension: "avi"))
        let validAVIURL = root.appendingPathComponent("valid.avi")
        try FileManager.default.copyItem(at: aviSource, to: validAVIURL)

        // 3. Non-media text file (must be ignored completely)
        let notesURL = root.appendingPathComponent("notes.txt")
        try Data("keep me".utf8).write(to: notesURL)

        // 4. Broken files across all 4 categories
        let emptyMP4URL = root.appendingPathComponent("empty.mp4")
        try Data().write(to: emptyMP4URL)

        let fakeHTMLMP4URL = root.appendingPathComponent("fake_web.mp4")
        try Data("<!DOCTYPE html><html><body>404 Not Found</body></html>".utf8).write(to: fakeHTMLMP4URL)

        let fakeJSONJPGURL = root.appendingPathComponent("api_err.jpg")
        try Data(#"{"code": 403, "error": "expired link"}"#.utf8).write(to: fakeJSONJPGURL)

        let corruptJPGURL = root.appendingPathComponent("corrupt.jpg")
        try Data((0..<256).map { UInt8(($0 * 13) & 0xFF) }).write(to: corruptJPGURL)

        let corruptMP4URL = root.appendingPathComponent("corrupt.mp4")
        try Data((0..<512).map { UInt8(($0 * 29) & 0xFF) }).write(to: corruptMP4URL)

        // Truncated PNG (remove trailing IEND chunk)
        let truncatedPNGURL = root.appendingPathComponent("truncated.png")
        let truncatedData = validPNG.prefix(max(32, validPNG.count - 16))
        try Data(truncatedData).write(to: truncatedPNGURL)

        let scan = try await BrokenMediaCleanerService.scan(folder: root, includeSubfolders: true)
        XCTAssertEqual(scan.checkedCount, 8)
        XCTAssertEqual(scan.healthyCount, 2)
        XCTAssertEqual(scan.brokenItems.count, 6)

        let reasonByPath = Dictionary(uniqueKeysWithValues: scan.brokenItems.map { ($0.relativePath, $0.reason) })
        XCTAssertNil(reasonByPath["valid.png"])
        XCTAssertNil(reasonByPath["valid.avi"])
        XCTAssertEqual(reasonByPath["empty.mp4"], .emptyFile)
        XCTAssertEqual(reasonByPath["fake_web.mp4"], .fakeTextOrWebPage)
        XCTAssertEqual(reasonByPath["api_err.jpg"], .fakeTextOrWebPage)
        XCTAssertEqual(reasonByPath["corrupt.jpg"], .corruptedImage)
        XCTAssertEqual(reasonByPath["corrupt.mp4"], .corruptedVideo)
        XCTAssertEqual(reasonByPath["truncated.png"], .corruptedImage)

        // Delete all detected broken files; healthy files & non-media files must remain untouched
        let deletion = BrokenMediaCleanerService.delete(folder: root, items: scan.brokenItems)
        XCTAssertEqual(deletion.removedCount, 6)
        XCTAssertEqual(deletion.failedCount, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: validPNGURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: validAVIURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: notesURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: emptyMP4URL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fakeHTMLMP4URL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: corruptMP4URL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: truncatedPNGURL.path))
    }

    func testMediaFileClassifierRecognizesMediaAndIgnoresHiddenFiles() {
        XCTAssertEqual(MediaFileClassifier.classify(fileURL: URL(fileURLWithPath: "/tmp/IMG_001.HEIC")), .image)
        XCTAssertEqual(MediaFileClassifier.classify(fileURL: URL(fileURLWithPath: "/tmp/clip.mp4")), .video)
        XCTAssertEqual(MediaFileClassifier.classify(fileURL: URL(fileURLWithPath: "/tmp/video.MOV")), .video)
        XCTAssertNil(MediaFileClassifier.classify(fileURL: URL(fileURLWithPath: "/tmp/._IMG_001.HEIC")))
        XCTAssertNil(MediaFileClassifier.classify(fileURL: URL(fileURLWithPath: "/tmp/.DS_Store")))
        XCTAssertNil(MediaFileClassifier.classify(fileURL: URL(fileURLWithPath: "/tmp/readme.txt")))
    }

    func testImportHistorySeparatesBatchesAndReadsLegacyFolder() throws {
        let old = ImportSyncRecord(fingerprintKey: "小米::A::子目录/图.jpg::42::0",
            assetLocalIdentifier: "old", relativePath: "子目录/图.jpg", fileSize: 42, importedAt: Date())
        XCTAssertEqual(old.folderName, "小米::A")
        var first = old
        first.batchID = UUID()
        var second = old
        second.batchID = UUID()
        let batches = ImportBatch.grouped([old, first, second])
        XCTAssertEqual(batches.count, 3)
        XCTAssertEqual(batches.filter(\.legacy).count, 1)
        XCTAssertEqual(try JSONDecoder().decode(ImportSyncRecord.self, from: JSONEncoder().encode(old)), old)
    }

    func testImportSyncManifestRoundTripAndAssetPresenceCheck() throws {
        let storageURL = tempRoot.appendingPathComponent("import-manifest.json")
        let modDate = Date(timeIntervalSince1970: 1_760_000_000)
        let key = ImportSyncManifest.fingerprintKey(
            rootFolderName: "旅游素材",
            relativePath: "日本/IMG_01.HEIC",
            fileSize: 2048,
            modificationDate: modDate
        )

        var manifest = ImportSyncManifest()
        manifest.upsert(ImportSyncRecord(
            fingerprintKey: key,
            assetLocalIdentifier: "local-asset-abc",
            relativePath: "日本/IMG_01.HEIC",
            fileSize: 2048,
            importedAt: Date()
        ))

        try ImportSyncManifestStore.save(manifest, to: storageURL)
        let reloaded = ImportSyncManifestStore.load(from: storageURL)

        XCTAssertEqual(
            reloaded.existingAssetIdentifier(forKey: key, assetExists: { $0 == "local-asset-abc" }),
            "local-asset-abc"
        )
        // If user deleted the photo from Apple Photos, deduplication must re-import it.
        XCTAssertNil(
            reloaded.existingAssetIdentifier(forKey: key, assetExists: { _ in false })
        )
    }

    func testResolveTargetAlbumNameForImportModes() {
        let nestedFile = ScannedMediaFile(
            fileURL: URL(fileURLWithPath: "/tmp/Export/旅行/001.jpg"),
            relativePath: "旅行/001.jpg",
            subfolderName: "旅行",
            isVideo: false,
            fileSize: 100,
            modificationDate: nil
        )
        let rootFile = ScannedMediaFile(
            fileURL: URL(fileURLWithPath: "/tmp/Export/002.mov"),
            relativePath: "002.mov",
            subfolderName: nil,
            isVideo: true,
            fileSize: 200,
            modificationDate: nil
        )

        var bySub = ImportOptions()
        bySub.albumMode = .bySubfolder
        XCTAssertEqual(PhotoImportService.resolveTargetAlbumName(for: nestedFile, rootFolderName: "导出合集", options: bySub), "旅行")
        XCTAssertEqual(PhotoImportService.resolveTargetAlbumName(for: rootFile, rootFolderName: "导出合集", options: bySub), "导出合集")

        var single = ImportOptions()
        single.albumMode = .singleCustomAlbum
        single.customAlbumName = "自定义相簿"
        XCTAssertEqual(PhotoImportService.resolveTargetAlbumName(for: nestedFile, rootFolderName: "导出合集", options: single), "自定义相簿")

        var recents = ImportOptions()
        recents.albumMode = .recentsOnly
        XCTAssertNil(PhotoImportService.resolveTargetAlbumName(for: nestedFile, rootFolderName: "导出合集", options: recents))
    }

    @MainActor
    func testMediaPreviewDoesNotEnqueueDirectLinks() {
        let model = DirectDownloadViewModel()
        model.inputText = "https://example.com/a.jpg\nhttps://example.com/b.mp4"
        model.previewXPostsFromInput()
        XCTAssertTrue(model.showXPreviewSheet)
        XCTAssertEqual(model.previewLinks.count, 2)
        XCTAssertEqual(model.previewLinks.filter(\.isVideo).count, 1)
        XCTAssertTrue(model.tasks.isEmpty)
        model.showXPreviewSheet = false
        XCTAssertTrue(model.tasks.isEmpty)
        XCTAssertFalse(model.inputText.isEmpty)
    }

    func testDirectLinkParserExtractsTwimgAndMixedChineseText() {
        let pasted = """
        https://video.twimg.com/amplify_video/1000000000000000001/vid/avc1/714x1280/SampleVideoClip.mp4，这是测试视频
        第二条：https://pbs.twimg.com/media/AbCdEf123?format=jpg&name=orig。
        重复一条 https://video.twimg.com/amplify_video/1000000000000000001/vid/avc1/714x1280/SampleVideoClip.mp4
        """
        let urls = DirectLinkParser.extractURLs(from: pasted)
        XCTAssertEqual(urls.count, 2)
        XCTAssertEqual(
            urls[0].absoluteString,
            "https://video.twimg.com/amplify_video/1000000000000000001/vid/avc1/714x1280/SampleVideoClip.mp4"
        )
        XCTAssertEqual(
            urls[1].absoluteString,
            "https://pbs.twimg.com/media/AbCdEf123?format=jpg&name=orig"
        )
    }

    func testDirectLinkParserResolvesFileNamesAndMediaKinds() {
        let mp4URL = URL(string: "https://video.twimg.com/amplify_video/1000000000000000001/vid/avc1/714x1280/SampleVideoClip.mp4")!
        let r1 = DirectLinkParser.resolveFileName(url: mp4URL, suggestedFilename: nil, mimeType: "video/mp4")
        XCTAssertEqual(r1.fileName, "SampleVideoClip.mp4")
        XCTAssertTrue(r1.isVideo)

        let twitterImageURL = URL(string: "https://pbs.twimg.com/media/AbCdEf123?format=jpg&name=orig")!
        let r2 = DirectLinkParser.resolveFileName(url: twitterImageURL, suggestedFilename: nil, mimeType: "image/jpeg")
        XCTAssertEqual(r2.fileName, "AbCdEf123.jpg")
        XCTAssertFalse(r2.isVideo)
    }

    func testDirectLinkParserDetectsHTMLResponses() {
        XCTAssertTrue(DirectLinkParser.isHTMLContentType("text/html; charset=utf-8"))
        XCTAssertTrue(DirectLinkParser.isHTMLContentType("application/xhtml+xml"))
        XCTAssertFalse(DirectLinkParser.isHTMLContentType("video/mp4"))
        XCTAssertFalse(DirectLinkParser.isHTMLContentType(nil))
    }

    func testXPostResolverParsesPostURLsAndIgnoresDirectMedia() {
        let xPost = URL(string: "https://x.com/elonmusk/status/1845123456789012345?s=20&t=abc")!
        let ref1 = XPostResolver.parsePostReference(from: xPost)
        XCTAssertEqual(ref1?.screenName, "elonmusk")
        XCTAssertEqual(ref1?.tweetId, "1845123456789012345")

        let iPost = URL(string: "https://twitter.com/i/web/status/1845123456789012345/video/1")!
        let ref2 = XPostResolver.parsePostReference(from: iPost)
        XCTAssertEqual(ref2?.screenName, "i")
        XCTAssertEqual(ref2?.tweetId, "1845123456789012345")

        // Direct CDN media URLs must NOT be treated as X post pages.
        let directMp4 = URL(string: "https://video.twimg.com/amplify_video/1000000000000000001/vid/avc1/714x1280/SampleVideoClip.mp4")!
        XCTAssertNil(XPostResolver.parsePostReference(from: directMp4))
    }

    func testXPostResolverUpgradesPbsImageToOrig() {
        let url = URL(string: "https://pbs.twimg.com/media/ExamplePhoto.jpg")!
        let upgraded = XPostResolver.upgradeImageToOrigQuality(url)
        XCTAssertTrue(upgraded.absoluteString.contains("format=jpg"))
        XCTAssertTrue(upgraded.absoluteString.contains("name=orig"))
    }

    func testXPostResolverDecodesFxTwitterJSON() throws {
        let json = """
        {
          "code": 200,
          "message": "OK",
          "tweet": {
            "text": "多图与视频测试",
            "author": { "name": "Demo", "screen_name": "demo_user" },
            "media": {
              "all": [
                {
                  "type": "photo",
                  "url": "https://pbs.twimg.com/media/PicOne.jpg",
                  "width": 1200,
                  "height": 800
                },
                {
                  "type": "video",
                  "url": "https://video.twimg.com/ext_tw_video/1/pu/vid/720x1280/clip.mp4",
                  "thumbnail_url": "https://pbs.twimg.com/ext_tw_video_thumb/1/pu/img/thumb.jpg",
                  "width": 720,
                  "height": 1280,
                  "duration": 18.5,
                  "format": "video/mp4"
                }
              ]
            }
          }
        }
        """.data(using: .utf8)!

        let ref = XPostReference(
            screenName: "demo_user",
            tweetId: "999888777",
            originalURL: URL(string: "https://x.com/demo_user/status/999888777")!
        )
        let post = try XPostResolver.decodeFxTwitterResponse(data: json, ref: ref)
        XCTAssertEqual(post.authorScreenName, "demo_user")
        XCTAssertEqual(post.mediaItems.count, 2)
        XCTAssertFalse(post.mediaItems[0].isVideo)
        XCTAssertTrue(post.mediaItems[0].mediaURL.absoluteString.contains("name=orig"))
        XCTAssertEqual(post.mediaItems[0].suggestedFileName, "demo_user_999888777_01.jpg")
        XCTAssertTrue(post.mediaItems[1].isVideo)
        XCTAssertEqual(post.mediaItems[1].suggestedFileName, "demo_user_999888777_02.mp4")
    }

    func testXPostResolverDecodesVxTwitterJSON() throws {
        let json = """
        {
          "text": "Vx fallback test",
          "user_name": "Creator",
          "user_screen_name": "creator_x",
          "media_extended": [
            {
              "type": "video",
              "url": "https://video.twimg.com/amplify_video/123/vid/720x1280/a.mp4",
              "thumbnail_url": "https://pbs.twimg.com/thumb.jpg",
              "duration_millis": 15000,
              "size": { "width": 720, "height": 1280 }
            }
          ]
        }
        """.data(using: .utf8)!

        let ref = XPostReference(
            screenName: "i",
            tweetId: "123456",
            originalURL: URL(string: "https://x.com/i/status/123456")!
        )
        let post = try XPostResolver.decodeVxTwitterResponse(data: json, ref: ref)
        XCTAssertEqual(post.authorScreenName, "creator_x")
        XCTAssertEqual(post.mediaItems.count, 1)
        XCTAssertEqual(post.mediaItems[0].durationSeconds, 15.0)
        XCTAssertEqual(post.mediaItems[0].suggestedFileName, "creator_x_123456_01.mp4")
    }

    func testXPostResolverSyndicationTokenAndMultiQualitySorting() throws {
        let token = XPostResolver.syndicationToken(for: "1845123456789012345")
        XCTAssertFalse(token.isEmpty)
        XCTAssertFalse(token.contains("0"))
        XCTAssertFalse(token.contains("."))

        let json = """
        {
          "text": "Multi-quality video post",
          "user": { "name": "Studio", "screen_name": "studio_x" },
          "mediaDetails": [
            {
              "type": "video",
              "media_url_https": "https://pbs.twimg.com/thumb.jpg",
              "original_info": { "width": 1080, "height": 1920 },
              "video_info": {
                "duration_millis": 22000,
                "variants": [
                  { "bitrate": 632000, "content_type": "video/mp4", "url": "https://video.twimg.com/vid/480x854/low.mp4" },
                  { "content_type": "application/x-mpegURL", "url": "https://video.twimg.com/pl/playlist.m3u8" },
                  { "bitrate": 2176000, "content_type": "video/mp4", "url": "https://video.twimg.com/vid/1080x1920/high.mp4" },
                  { "bitrate": 950000, "content_type": "video/mp4", "url": "https://video.twimg.com/vid/720x1280/mid.mp4" }
                ]
              }
            }
          ]
        }
        """.data(using: .utf8)!

        let ref = XPostReference(
            screenName: "studio_x",
            tweetId: "777666",
            originalURL: URL(string: "https://x.com/studio_x/status/777666")!
        )
        let post = try XPostResolver.decodeSyndicationResponse(data: json, ref: ref)
        XCTAssertEqual(post.mediaItems.count, 1)
        let media = post.mediaItems[0]
        XCTAssertEqual(media.qualityOptions.count, 3)
        XCTAssertEqual(media.mediaURL.absoluteString, "https://video.twimg.com/vid/1080x1920/high.mp4")
        XCTAssertTrue(media.qualityOptions[0].label.contains("1080p"))
        XCTAssertTrue(media.qualityOptions[1].label.contains("720p"))
        XCTAssertTrue(media.qualityOptions[2].label.contains("480p"))

        let lowered = media.withSelectedQuality(media.qualityOptions[1])
        XCTAssertEqual(lowered.mediaURL.absoluteString, "https://video.twimg.com/vid/720x1280/mid.mp4")
    }

    func testXPostResolverImageQualityOptions() {
        let imgURL = URL(string: "https://pbs.twimg.com/media/SamplePic.jpg")!
        let options = XPostResolver.imageQualityOptions(for: imgURL)
        XCTAssertEqual(options.count, 3)
        XCTAssertTrue(options[0].url.absoluteString.contains("name=orig"))
        XCTAssertTrue(options[1].url.absoluteString.contains("name=large"))
        XCTAssertTrue(options[2].url.absoluteString.contains("name=medium"))
    }

    func testDirectDownloadResilienceHelpers() {
        let origURL = URL(string: "https://pbs.twimg.com/media/Pic1?format=jpg&name=orig")!
        let fallback = DirectMediaDownloadService.fallbackImageURLIfOrigFailed(origURL)
        XCTAssertEqual(fallback?.absoluteString, "https://pbs.twimg.com/media/Pic1?format=jpg&name=large")

        let videoURL = URL(string: "https://video.twimg.com/amplify_video/1/vid/720x1280/a.mp4")!
        XCTAssertEqual(DirectMediaDownloadService.defaultRefererFor403Retry(url: videoURL), "https://x.com/")
    }

    func testDirectDownloadRetryableErrorClassification() {
        XCTAssertTrue(DirectMediaDownloadService.isRetryableError(DirectDownloadError.rateLimited))
        XCTAssertTrue(DirectMediaDownloadService.isRetryableError(DirectDownloadError.invalidHTTPStatus(503)))
        XCTAssertTrue(DirectMediaDownloadService.isRetryableError(NSError(domain: NSURLErrorDomain, code: NSURLErrorNetworkConnectionLost)))
        XCTAssertFalse(DirectMediaDownloadService.isRetryableError(DirectDownloadError.invalidHTTPStatus(404)))
        XCTAssertFalse(DirectMediaDownloadService.isRetryableError(DirectDownloadError.htmlResponseInsteadOfMedia))
        XCTAssertFalse(DirectMediaDownloadService.isRetryableError(DirectDownloadError.cancelled))
    }

    func testDirectLinkParserDetectsPlatformsAndBrowserRequirement() {
        let xURL = URL(string: "https://x.com/user/status/123456789")!
        let dyShort = URL(string: "https://v.douyin.com/iABC123/")!
        let dyWeb = URL(string: "https://www.douyin.com/video/7400000000000000000")!
        let xhsShort = URL(string: "https://xhslink.com/a/xyz123")!
        let xhsWeb = URL(string: "https://www.xiaohongshu.com/explore/66abcdef")!
        let directCDN = URL(string: "https://video.twimg.com/amplify_video/1/vid/720x1280/clip.mp4")!

        XCTAssertEqual(DirectLinkParser.detectPlatform(for: xURL), .x)
        XCTAssertFalse(DirectLinkParser.requiresEmbeddedBrowser(xURL))

        XCTAssertEqual(DirectLinkParser.detectPlatform(for: dyShort), .douyin)
        XCTAssertTrue(DirectLinkParser.requiresEmbeddedBrowser(dyShort))
        XCTAssertEqual(DirectLinkParser.detectPlatform(for: dyWeb), .douyin)
        XCTAssertTrue(DirectLinkParser.requiresEmbeddedBrowser(dyWeb))

        XCTAssertEqual(DirectLinkParser.detectPlatform(for: xhsShort), .xiaohongshu)
        XCTAssertTrue(DirectLinkParser.requiresEmbeddedBrowser(xhsShort))
        XCTAssertEqual(DirectLinkParser.detectPlatform(for: xhsWeb), .xiaohongshu)
        XCTAssertTrue(DirectLinkParser.requiresEmbeddedBrowser(xhsWeb))

        XCTAssertNil(DirectLinkParser.detectPlatform(for: directCDN))
        XCTAssertFalse(DirectLinkParser.requiresEmbeddedBrowser(directCDN))
    }

    func testBrowserMediaSnifferDecodesXMultiQualityAndDouyinXhsLivePhotos() {
        let payload = """
        {
          "pageURL": "https://x.com/home",
          "pageTitle": "Home / X",
          "items": [
            {
              "platform": "x",
              "kind": "video",
              "id": "x_1001_0",
              "title": "X Multi Bitrate Clip",
              "author": "alice_x",
              "primaryURL": "https://video.twimg.com/ext_tw_video/1/pu/vid/1080x1920/hi.mp4",
              "thumbnailURL": "https://pbs.twimg.com/thumb.jpg",
              "variants": [
                { "url": "https://video.twimg.com/ext_tw_video/1/pu/vid/480x854/lo.mp4", "bitrate": 632000, "label": "" },
                { "url": "https://video.twimg.com/ext_tw_video/1/pu/vid/1080x1920/hi.mp4", "bitrate": 2176000, "label": "" }
              ]
            },
            {
              "platform": "douyin",
              "kind": "livePhoto",
              "id": "dy_2002_img_0",
              "title": "抖音实况测试",
              "author": "dy_creator",
              "primaryURL": "https://p3-sign.douyinpic.com/tos-cn-i-0813/photo1.jpeg",
              "pairedVideoURL": "https://v26-web.douyinvod.com/live/motion1.mp4",
              "thumbnailURL": "https://p3-sign.douyinpic.com/tos-cn-i-0813/photo1.jpeg",
              "variants": []
            },
            {
              "platform": "xiaohongshu",
              "kind": "livePhoto",
              "id": "xhs_3003_img_0",
              "title": "小红书实况测试",
              "author": "xhs_creator",
              "primaryURL": "https://sns-webpic-qc.xhscdn.com/pic1.webp",
              "pairedVideoURL": "https://sns-video-bd.xhscdn.com/stream/live1.mp4",
              "thumbnailURL": "https://sns-webpic-qc.xhscdn.com/pic1.webp",
              "variants": []
            }
          ]
        }
        """

        let items = BrowserMediaSniffer.decodeCapturedPayload(jsonString: payload)
        XCTAssertEqual(items.count, 3)

        let xVideo = items[0]
        XCTAssertEqual(xVideo.platform, .x)
        XCTAssertEqual(xVideo.kind, .video)
        XCTAssertEqual(xVideo.qualityOptions.count, 2)
        XCTAssertEqual(xVideo.primaryURL.absoluteString, "https://video.twimg.com/ext_tw_video/1/pu/vid/1080x1920/hi.mp4")

        let dyLive = items[1]
        XCTAssertEqual(dyLive.platform, .douyin)
        XCTAssertTrue(dyLive.isLivePhoto)
        XCTAssertEqual(dyLive.pairedVideoURL?.absoluteString, "https://v26-web.douyinvod.com/live/motion1.mp4")

        let xhsLive = items[2]
        XCTAssertEqual(xhsLive.platform, .xiaohongshu)
        XCTAssertTrue(xhsLive.isLivePhoto)
        XCTAssertEqual(xhsLive.pairedVideoURL?.absoluteString, "https://sns-video-bd.xhscdn.com/stream/live1.mp4")
    }

    func testLivePhotoAssemblerWritesAppleMakerNoteAssetId() throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let ctx = CGContext(
            data: nil,
            width: 4,
            height: 4,
            bitsPerComponent: 8,
            bytesPerRow: 16,
            space: colorSpace,
            bitmapInfo: bitmapInfo.rawValue
        ) else {
            XCTFail("Failed to create CGContext")
            return
        }
        ctx.setFillColor(red: 0.2, green: 0.6, blue: 0.9, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        guard let cgImage = ctx.makeImage() else {
            XCTFail("Failed to render CGImage")
            return
        }

        let sourcePNG = tempRoot.appendingPathComponent("still.png")
        guard let pngDest = CGImageDestinationCreateWithURL(
            sourcePNG as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            XCTFail("Failed to create PNG destination")
            return
        }
        CGImageDestinationAddImage(pngDest, cgImage, nil)
        XCTAssertTrue(CGImageDestinationFinalize(pngDest))

        let expectedAssetId = "550E8400-E29B-41D4-A716-446655440000"
        let taggedJPG = tempRoot.appendingPathComponent("tagged.jpg")
        try LivePhotoAssembler.writeTaggedJPEG(
            from: sourcePNG,
            to: taggedJPG,
            assetIdentifier: expectedAssetId
        )

        guard let imgSource = CGImageSourceCreateWithURL(taggedJPG as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(imgSource, 0, nil) as? [String: Any],
              let makerApple = props[kCGImagePropertyMakerAppleDictionary as String] as? [String: Any] else {
            XCTFail("Failed to read Apple MakerNote properties from tagged JPEG")
            return
        }
        XCTAssertEqual(makerApple["17"] as? String, expectedAssetId)
    }

    func testSupportedWebPlatformDesktopDefaults() {
        XCTAssertFalse(SupportedWebPlatform.x.prefersDesktopMode)
        XCTAssertTrue(SupportedWebPlatform.douyin.prefersDesktopMode)
        XCTAssertTrue(SupportedWebPlatform.xiaohongshu.prefersDesktopMode)
    }

    func testBrowserMediaSnifferSensitiveAuthURLDetection() {
        XCTAssertTrue(BrowserMediaSniffer.isSensitiveAuthURL(URL(string: "https://x.com/i/flow/login")!))
        XCTAssertTrue(BrowserMediaSniffer.isSensitiveAuthURL(URL(string: "https://x.com/i/jf/onboarding/web?mode=login")!))
        XCTAssertTrue(BrowserMediaSniffer.isSensitiveAuthURL(URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!))
        XCTAssertTrue(BrowserMediaSniffer.isSensitiveAuthURL(URL(string: "https://appleid.apple.com/auth/authorize")!))
        XCTAssertTrue(BrowserMediaSniffer.isSensitiveAuthURL(URL(string: "https://www.douyin.com/login")!))

        XCTAssertFalse(BrowserMediaSniffer.isSensitiveAuthURL(URL(string: "https://x.com/home")!))
        XCTAssertFalse(BrowserMediaSniffer.isSensitiveAuthURL(URL(string: "https://x.com/alice/status/123456789")!))
        XCTAssertFalse(BrowserMediaSniffer.isSensitiveAuthURL(URL(string: "https://www.douyin.com/video/7400000000000000000")!))
        XCTAssertFalse(BrowserMediaSniffer.isSensitiveAuthURL(URL(string: "https://www.xiaohongshu.com/explore/66abcdef")!))
    }

    func testBrowserMediaSnifferParsesXAuthTokenAndHeaderCookies() {
        let rawToken = "a1b2c3d4e5f6a1b2c3d4e5f6a1b2c3d4e5f6a1b2"
        let xTokenPairs = BrowserMediaSniffer.parseCookiePairs(from: rawToken, for: .x)
        XCTAssertEqual(xTokenPairs.count, 1)
        XCTAssertEqual(xTokenPairs[0].name, "auth_token")
        XCTAssertEqual(xTokenPairs[0].value, rawToken)

        // Bare token without '=' should not be treated as a valid cookie on Douyin / Xiaohongshu
        XCTAssertTrue(BrowserMediaSniffer.parseCookiePairs(from: rawToken, for: .douyin).isEmpty)
        XCTAssertTrue(BrowserMediaSniffer.parseCookiePairs(from: rawToken, for: .xiaohongshu).isEmpty)

        // Header prefix + duplicate key override
        let headerInput = "Cookie: auth_token=old_tok; ct0=csrf_123; auth_token=new_tok;"
        let parsedHeader = BrowserMediaSniffer.parseCookiePairs(from: headerInput, for: .x)
        XCTAssertEqual(parsedHeader.count, 2)
        XCTAssertEqual(parsedHeader[0].name, "auth_token")
        XCTAssertEqual(parsedHeader[0].value, "new_tok")
        XCTAssertEqual(parsedHeader[1].name, "ct0")
        XCTAssertEqual(parsedHeader[1].value, "csrf_123")
    }

    func testBrowserMediaSnifferParsesDouyinAndXiaohongshuCookieFormats() {
        // Multi-line / semicolon Douyin cookie file style
        let douyinText = """
        sessionid=dy_sess_999; ttwid=tt_abc123
        passport_csrf_token=csrf_xyz
        """
        let dyPairs = BrowserMediaSniffer.parseCookiePairs(from: douyinText, for: .douyin)
        XCTAssertEqual(dyPairs.count, 3)
        XCTAssertEqual(dyPairs[0].name, "sessionid")
        XCTAssertEqual(dyPairs[0].value, "dy_sess_999")
        XCTAssertEqual(dyPairs[1].name, "ttwid")
        XCTAssertEqual(dyPairs[2].name, "passport_csrf_token")

        // Cookie-Editor JSON array style for Xiaohongshu (with extra fields ignored)
        let xhsJSON = """
        [
          { "name": "web_session", "value": "040069b_session", "domain": ".xiaohongshu.com", "httpOnly": true },
          { "name": "a1", "value": "18f1234567890", "domain": ".xiaohongshu.com" },
          { "name": "empty_cookie", "value": "" }
        ]
        """
        let xhsPairs = BrowserMediaSniffer.parseCookiePairs(from: xhsJSON, for: .xiaohongshu)
        XCTAssertEqual(xhsPairs.count, 2)
        XCTAssertEqual(xhsPairs[0].name, "web_session")
        XCTAssertEqual(xhsPairs[0].value, "040069b_session")
        XCTAssertEqual(xhsPairs[1].name, "a1")
        XCTAssertEqual(xhsPairs[1].value, "18f1234567890")

        // Domain mapping sanity check
        XCTAssertEqual(BrowserMediaSniffer.primaryCookieDomains(for: .x), [".x.com", ".twitter.com"])
        XCTAssertEqual(BrowserMediaSniffer.primaryCookieDomains(for: .douyin), [".douyin.com", ".iesdouyin.com"])
        XCTAssertEqual(BrowserMediaSniffer.primaryCookieDomains(for: .xiaohongshu), [".xiaohongshu.com"])

        // Invalid / empty inputs
        XCTAssertTrue(BrowserMediaSniffer.parseCookiePairs(from: "   ", for: .x).isEmpty)
        XCTAssertTrue(BrowserMediaSniffer.parseCookiePairs(from: "short", for: .x).isEmpty)
    }

    func testDownloadHistoryStorePersistsAndAutoDeletesAfter30Days() {
        let historyFile = tempRoot.appendingPathComponent("history/download-history.json")
        let store = DownloadHistoryStore(fileURL: historyFile)
        let now = Date(timeIntervalSince1970: 1_796_528_400)
        let day: TimeInterval = 24 * 60 * 60

        let freshRecord = DownloadHistoryRecord(
            fileName: "fresh_video.mp4",
            downloadURL: URL(string: "https://video.twimg.com/ext_tw_video/1/vid/720x1280/fresh.mp4")!,
            sourcePageURL: URL(string: "https://x.com/demo/status/111")!,
            fileSize: 2_048_000,
            destinationSummary: "文件夹「X/fresh_video.mp4」",
            downloadedAt: now.addingTimeInterval(-1 * day)
        )
        let almostExpiredRecord = DownloadHistoryRecord(
            fileName: "day29_live.jpg",
            downloadURL: URL(string: "https://p3-sign.douyinpic.com/photo.jpg")!,
            pairedVideoURL: URL(string: "https://v26-web.douyinvod.com/motion.mp4")!,
            sourcePageURL: URL(string: "https://www.douyin.com/video/222")!,
            fileSize: 1_024_000,
            destinationSummary: "相册（链接下载）",
            downloadedAt: now.addingTimeInterval(-(29 * day + 23 * 3600))
        )
        let exactExpiredRecord = DownloadHistoryRecord(
            fileName: "day30_expired.mp4",
            downloadURL: URL(string: "https://video.twimg.com/expired30.mp4")!,
            fileSize: 512_000,
            destinationSummary: "文件夹「X/day30_expired.mp4」",
            downloadedAt: now.addingTimeInterval(-30 * day)
        )
        let oldExpiredRecord = DownloadHistoryRecord(
            fileName: "day45_expired.mp4",
            downloadURL: URL(string: "https://video.twimg.com/expired45.mp4")!,
            fileSize: 512_000,
            destinationSummary: "文件夹「X/day45_expired.mp4」",
            downloadedAt: now.addingTimeInterval(-45 * day)
        )

        // Append records when they were all valid (31 days earlier), then simulate time passing to `now`
        let earlier = now.addingTimeInterval(-46 * day)
        store.append(oldExpiredRecord, now: earlier)
        store.append(exactExpiredRecord, now: earlier)
        store.append(almostExpiredRecord, now: earlier)
        store.append(freshRecord, now: earlier)

        // Loading at `now` must auto-prune >= 30 days records and persist the pruned list to disk
        let loaded = store.loadRecords(now: now)
        XCTAssertEqual(loaded.count, 2)
        XCTAssertEqual(loaded[0].id, freshRecord.id)
        XCTAssertEqual(loaded[0].sourcePageURL?.absoluteString, "https://x.com/demo/status/111")
        XCTAssertEqual(loaded[0].remainingDays(referenceDate: now), 29)
        XCTAssertEqual(loaded[1].id, almostExpiredRecord.id)
        XCTAssertTrue(loaded[1].isLivePhoto)
        XCTAssertEqual(loaded[1].remainingDays(referenceDate: now), 1)
        XCTAssertEqual(exactExpiredRecord.remainingDays(referenceDate: now), 0)

        // Verify disk file itself no longer contains expired entries
        let reloaded = store.loadRecords(now: earlier)
        XCTAssertEqual(reloaded.count, 2)

        // Delete single record & clear all
        let afterDelete = store.delete(id: freshRecord.id, now: now)
        XCTAssertEqual(afterDelete.count, 1)
        XCTAssertEqual(afterDelete[0].id, almostExpiredRecord.id)

        store.clearAll()
        XCTAssertTrue(store.loadRecords(now: now).isEmpty)
    }

    func testBrowserMediaSnifferPreservesSourcePageURLAcrossQualitySwitch() {
        let payload = """
        {
          "pageURL": "https://x.com/demo_creator/status/1000000000000000002",
          "pageTitle": "Demo Post / X",
          "items": [
            {
              "platform": "x",
              "kind": "video",
              "id": "x_1000000000000000002_0",
              "title": "Demo Video",
              "author": "demo_creator",
              "primaryURL": "https://video.twimg.com/ext_tw_video/1/vid/1080x1920/hi.mp4",
              "variants": [
                { "url": "https://video.twimg.com/ext_tw_video/1/vid/480x854/lo.mp4", "bitrate": 632000, "label": "" },
                { "url": "https://video.twimg.com/ext_tw_video/1/vid/1080x1920/hi.mp4", "bitrate": 2176000, "label": "" }
              ]
            }
          ]
        }
        """
        let items = BrowserMediaSniffer.decodeCapturedPayload(jsonString: payload)
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].sourcePageURL?.absoluteString, "https://x.com/demo_creator/status/1000000000000000002")

        let lowered = items[0].withSelectedQuality(items[0].qualityOptions[1])
        XCTAssertEqual(lowered.primaryURL.absoluteString, "https://video.twimg.com/ext_tw_video/1/vid/480x854/lo.mp4")
        XCTAssertEqual(lowered.sourcePageURL?.absoluteString, "https://x.com/demo_creator/status/1000000000000000002")
    }

    func testXiaohongshuShortLinkCnAndNoteURLClassification() {
        let shareText = "示例分享文案｜测试图片 💙 https://xhslink.cn/o/sampleNote1 跳转【小红书】看看这篇分享！"
        let extracted = DirectLinkParser.extractURLs(from: shareText)
        XCTAssertEqual(extracted.count, 1)
        let xhsCn = extracted[0]
        XCTAssertEqual(xhsCn.absoluteString, "https://xhslink.cn/o/sampleNote1")
        XCTAssertEqual(DirectLinkParser.detectPlatform(for: xhsCn), .xiaohongshu)
        XCTAssertTrue(DirectLinkParser.requiresEmbeddedBrowser(xhsCn))
        XCTAssertTrue(XiaohongshuPostResolver.isXiaohongshuNoteURL(xhsCn))

        let xhsCom = URL(string: "https://xhslink.com/a/xyz123")!
        let xhsShortCn = URL(string: "https://xhs.cn/abc123")!
        let discoveryItem = URL(string: "https://www.xiaohongshu.com/discovery/item/600000000000000000000001?xsec_token=abc")!
        let exploreNote = URL(string: "https://www.xiaohongshu.com/explore/600000000000000000000001")!
        let profileNote = URL(string: "https://www.xiaohongshu.com/user/profile/500000000000000000000001/600000000000000000000001")!
        let exploreHome = URL(string: "https://www.xiaohongshu.com/explore")!
        let profileHome = URL(string: "https://www.xiaohongshu.com/user/profile/500000000000000000000001")!

        XCTAssertTrue(XiaohongshuPostResolver.isXiaohongshuNoteURL(xhsCom))
        XCTAssertTrue(XiaohongshuPostResolver.isXiaohongshuNoteURL(xhsShortCn))
        XCTAssertTrue(XiaohongshuPostResolver.isXiaohongshuNoteURL(discoveryItem))
        XCTAssertTrue(XiaohongshuPostResolver.isXiaohongshuNoteURL(exploreNote))
        XCTAssertTrue(XiaohongshuPostResolver.isXiaohongshuNoteURL(profileNote))
        XCTAssertFalse(XiaohongshuPostResolver.isXiaohongshuNoteURL(exploreHome))
        XCTAssertFalse(XiaohongshuPostResolver.isXiaohongshuNoteURL(profileHome))
    }

    func testXiaohongshuPostResolverParsesMobileH5InitialStateAndLosslessOriginal() throws {
        let html = """
        <!doctype html>
        <html>
        <head><title>小红书</title></head>
        <body>
        <script>
        window.__INITIAL_STATE__={"global":{"extra":undefined},"noteData":{"data":{"noteData":{"noteId":"600000000000000000000001","type":"normal","title":"","desc":"示例图文｜测试文案 undefined 保留","user":{"nickName":"DemoUser"},"imageList":[{"url":"http://sns-webpic-qc.xhscdn.com/202612061345/abc/notes_pre_post/sample_img1!h5_1080jpg","fileId":"notes_pre_post/sample_img1","width":1344,"height":1792,"livePhoto":false,"stream":{}},{"url":"http://sns-webpic-qc.xhscdn.com/202612061345/def/notes_pre_post/sample_live2!h5_1080jpg","fileId":"notes_pre_post/sample_live2","width":1344,"height":1792,"livePhoto":true,"stream":{"h264":[{"masterUrl":"http://sns-video-bd.xhscdn.com/stream/live2.mp4","videoBitrate":1200000}]}}]}}}};
        </script>
        </body>
        </html>
        """

        let originalURL = URL(string: "https://xhslink.cn/o/sampleNote1")!
        let finalURL = URL(string: "https://www.xiaohongshu.com/discovery/item/600000000000000000000001")!
        let post = try XiaohongshuPostResolver.parseInitialStateHTML(html, originalURL: originalURL, finalURL: finalURL)

        XCTAssertEqual(post.platform, .xiaohongshu)
        XCTAssertEqual(post.tweetId, "600000000000000000000001")
        XCTAssertEqual(post.authorName, "DemoUser")
        XCTAssertTrue(post.text.contains("undefined 保留"))
        XCTAssertEqual(post.mediaItems.count, 2)

        let first = post.mediaItems[0]
        XCTAssertFalse(first.isVideo)
        XCTAssertFalse(first.isLivePhoto)
        XCTAssertEqual(first.mediaURL.absoluteString, "https://ci.xiaohongshu.com/notes_pre_post/sample_img1")
        XCTAssertEqual(
            first.fallbackURL?.absoluteString,
            "https://sns-webpic-qc.xhscdn.com/202612061345/abc/notes_pre_post/sample_img1!h5_1080jpg"
        )
        XCTAssertEqual(first.overrideReferer, "https://www.xiaohongshu.com/")
        XCTAssertEqual(first.qualityOptions.count, 2)

        let downgraded = first.withSelectedQuality(first.qualityOptions[1])
        XCTAssertEqual(
            downgraded.mediaURL.absoluteString,
            "https://sns-webpic-qc.xhscdn.com/202612061345/abc/notes_pre_post/sample_img1!h5_1080jpg"
        )
        XCTAssertNil(downgraded.fallbackURL)

        let second = post.mediaItems[1]
        XCTAssertTrue(second.isLivePhoto)
        XCTAssertEqual(second.pairedVideoURL?.absoluteString, "https://sns-video-bd.xhscdn.com/stream/live2.mp4")
    }

    func testXiaohongshuPostResolverParsesVideoNoteAndRejectsLoginRedirect() throws {
        let videoHTML = """
        <script>window.__INITIAL_STATE__={"noteData":{"data":{"noteData":{"noteId":"6b9999990000000011223344","type":"video","title":"舞蹈视频","desc":"","user":{"nickName":"Dancer"},"imageList":[{"url":"http://sns-webpic-qc.xhscdn.com/cover.jpg"}],"video":{"capa":{"duration":18},"consumer":{"originVideoKey":"sample_origin_video.mp4"},"media":{"stream":{"h264":[{"masterUrl":"http://sns-video-bd.xhscdn.com/720p.mp4","width":720,"height":1280,"videoBitrate":1500000}]}}}}}}}</script>
        """
        let origin = URL(string: "https://xhslink.cn/o/videoDemo")!
        let post = try XiaohongshuPostResolver.parseInitialStateHTML(videoHTML, originalURL: origin, finalURL: nil)

        XCTAssertEqual(post.mediaItems.count, 1)
        XCTAssertTrue(post.mediaItems[0].isVideo)
        XCTAssertEqual(post.mediaItems[0].mediaURL.absoluteString, "https://sns-video-bd.xhscdn.com/sample_origin_video.mp4")
        XCTAssertEqual(post.mediaItems[0].fallbackURL?.absoluteString, "https://sns-video-bd.xhscdn.com/720p.mp4")
        XCTAssertEqual(post.mediaItems[0].thumbnailURL?.absoluteString, "https://sns-webpic-qc.xhscdn.com/cover.jpg")
        XCTAssertEqual(post.mediaItems[0].durationSeconds, 18)

        // Login redirect must throw loginRequiredOrRestricted
        let loginURL = URL(string: "https://www.xiaohongshu.com/login?redirectPath=abc")!
        XCTAssertThrowsError(
            try XiaohongshuPostResolver.parseInitialStateHTML("<html></html>", originalURL: origin, finalURL: loginURL)
        ) { error in
            guard case XiaohongshuPostResolveError.loginRequiredOrRestricted = error else {
                XCTFail("Expected loginRequiredOrRestricted error, got \(error)")
                return
            }
        }
    }

    func testDirectDownloadDefaultRefererCoversXiaohongshuAndDouyinCDNs() {
        let xhsOrigin = URL(string: "https://ci.xiaohongshu.com/notes_pre_post/demo")!
        let xhsCdn = URL(string: "https://sns-webpic-qc.xhscdn.com/demo!h5_1080jpg")!
        let dyCdn = URL(string: "https://v26-web.douyinvod.com/stream/demo.mp4")!

        XCTAssertEqual(DirectMediaDownloadService.defaultRefererFor403Retry(url: xhsOrigin), "https://www.xiaohongshu.com/")
        XCTAssertEqual(DirectMediaDownloadService.defaultRefererFor403Retry(url: xhsCdn), "https://www.xiaohongshu.com/")
        XCTAssertEqual(DirectMediaDownloadService.defaultRefererFor403Retry(url: dyCdn), "https://www.douyin.com/")
    }

    func testLivePhotoAssemblerWritesAndPreservesExifDateAndQuickTimeDateString() throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let ctx = CGContext(
            data: nil,
            width: 4,
            height: 4,
            bitsPerComponent: 8,
            bytesPerRow: 16,
            space: colorSpace,
            bitmapInfo: bitmapInfo.rawValue
        ) else {
            XCTFail("Failed to create CGContext")
            return
        }
        ctx.setFillColor(red: 0.9, green: 0.4, blue: 0.2, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        guard let cgImage = ctx.makeImage() else {
            XCTFail("Failed to render CGImage")
            return
        }

        let sourcePNG = tempRoot.appendingPathComponent("no_exif.png")
        guard let pngDest = CGImageDestinationCreateWithURL(
            sourcePNG as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            XCTFail("Failed to create PNG destination")
            return
        }
        CGImageDestinationAddImage(pngDest, cgImage, nil)
        XCTAssertTrue(CGImageDestinationFinalize(pngDest))
        XCTAssertNil(LivePhotoAssembler.extractEmbeddedImageCreationDate(from: sourcePNG))

        // Writing tagged JPEG with creationDate must populate EXIF DateTimeOriginal & round-trip cleanly.
        let targetDate = Date(timeIntervalSince1970: 1_796_472_015) // 2026-12-05T20:00:15+08:00
        let tagged1 = tempRoot.appendingPathComponent("tagged_with_date.jpg")
        try LivePhotoAssembler.writeTaggedJPEG(
            from: sourcePNG,
            to: tagged1,
            assetIdentifier: "11111111-2222-3333-4444-555555555555",
            creationDate: targetDate
        )
        let extracted1 = LivePhotoAssembler.extractEmbeddedImageCreationDate(from: tagged1)
        XCTAssertNotNil(extracted1)
        if let extracted1 {
            XCTAssertLessThan(abs(extracted1.timeIntervalSince(targetDate)), 1.0)
        }

        // Re-tagging an image that already has EXIF DateTimeOriginal must preserve the existing shooting date.
        let laterDate = targetDate.addingTimeInterval(86_400 * 10)
        let tagged2 = tempRoot.appendingPathComponent("tagged_preserve_date.jpg")
        try LivePhotoAssembler.writeTaggedJPEG(
            from: tagged1,
            to: tagged2,
            assetIdentifier: "66666666-7777-8888-9999-000000000000",
            creationDate: laterDate
        )
        let extracted2 = LivePhotoAssembler.extractEmbeddedImageCreationDate(from: tagged2)
        XCTAssertNotNil(extracted2)
        if let extracted2 {
            XCTAssertLessThan(abs(extracted2.timeIntervalSince(targetDate)), 1.0)
        }

        // QuickTime creationdate ISO 8601 formatting
        let tz = TimeZone(secondsFromGMT: 8 * 3600)!
        XCTAssertEqual(
            LivePhotoAssembler.quickTimeCreationDateString(from: targetDate, timeZone: tz),
            "2026-12-05T20:00:15+0800"
        )
    }

    func testResolversAndSnifferExtractPostPublishTimestamp() throws {
        let html = """
        <script>window.__INITIAL_STATE__={"noteData":{"data":{"noteData":{"noteId":"600000000000000000000001","type":"normal","title":"","desc":"带时间测试","time":1796472015000,"user":{"nickName":"Tester"},"imageList":[{"url":"http://sns-webpic-qc.xhscdn.com/a.jpg","fileId":"notes_pre_post/a"}]}}}}</script>
        """
        let post = try XiaohongshuPostResolver.parseInitialStateHTML(
            html,
            originalURL: URL(string: "https://xhslink.cn/o/sampleNote1")!,
            finalURL: nil
        )
        XCTAssertEqual(post.publishedAt?.timeIntervalSince1970, 1_796_472_015)

        let payload = """
        {
          "pageURL": "https://www.xiaohongshu.com/discovery/item/600000000000000000000001",
          "pageTitle": "小红书",
          "items": [
            {
              "platform": "xiaohongshu",
              "kind": "livePhoto",
              "id": "xhs_live_ts_0",
              "title": "实况时间测试",
              "author": "Tester",
              "primaryURL": "https://sns-webpic-qc.xhscdn.com/pic1.jpg",
              "pairedVideoURL": "https://sns-video-bd.xhscdn.com/live1.mp4",
              "createdAt": 1796472015,
              "variants": []
            }
          ]
        }
        """
        let captured = BrowserMediaSniffer.decodeCapturedPayload(jsonString: payload)
        XCTAssertEqual(captured.count, 1)
        XCTAssertEqual(captured[0].publishedAt?.timeIntervalSince1970, 1_796_472_015)
        let switched = captured[0].withSelectedQuality(captured[0].qualityOptions[0])
        XCTAssertEqual(switched.publishedAt?.timeIntervalSince1970, 1_796_472_015)
    }

    func testDownloadHistoryStoreMergesMultiItemBatchIntoSingleRecordWithSourceURL() {
        let historyFile = tempRoot.appendingPathComponent("history/batch-history.json")
        let store = DownloadHistoryStore(fileURL: historyFile)
        let now = Date(timeIntervalSince1970: 1_796_536_000)
        let xhsLink = URL(string: "https://xhslink.cn/o/sampleNote2")!
        let xLink = URL(string: "https://x.com/demo/status/999888")!

        let run1XhsKey = "run1::\(xhsLink.absoluteString)"
        for i in 1...3 {
            let imgURL = URL(string: "https://ci.xiaohongshu.com/notes_pre_post/live_\(i)")!
            let vidURL = URL(string: "https://sns-video-v6.xhscdn.com/stream/live_\(i).mp4")!
            let entry = DownloadHistoryMediaEntry(
                fileName: "xhs_demo_0\(i).jpg",
                downloadURL: imgURL,
                pairedVideoURL: vidURL,
                fileSize: 1_000_000,
                destinationSummary: "相册「链接下载」(实况)"
            )
            let record = DownloadHistoryRecord(
                fileName: entry.fileName,
                downloadURL: imgURL,
                pairedVideoURL: vidURL,
                sourcePageURL: xhsLink,
                fileSize: entry.fileSize,
                destinationSummary: entry.destinationSummary,
                downloadedAt: now.addingTimeInterval(TimeInterval(i)),
                batchKey: run1XhsKey,
                displayTitle: "秋天的第一杯奶茶实况live素材",
                mediaItems: [entry]
            )
            store.appendOrMerge(record, now: now.addingTimeInterval(10))
        }

        // All 3 Live Photos from the same XHS link in run1 must merge into 1 record copying the pure XHS URL.
        var loaded = store.loadRecords(now: now.addingTimeInterval(20))
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded[0].itemCount, 3)
        XCTAssertEqual(loaded[0].livePhotoCount, 3)
        XCTAssertEqual(loaded[0].fileSize, 3_000_000)
        XCTAssertEqual(loaded[0].primaryCopyURL.absoluteString, "https://xhslink.cn/o/sampleNote2")
        XCTAssertEqual(loaded[0].rowTitle, "秋天的第一杯奶茶实况live素材")
        XCTAssertEqual(loaded[0].itemCountBadgeText, "3 实况")

        // A different post in the same run creates a separate record.
        let xEntry = DownloadHistoryMediaEntry(
            fileName: "demo_999888_01.jpg",
            downloadURL: URL(string: "https://pbs.twimg.com/media/X1?format=jpg&name=orig")!,
            fileSize: 500_000,
            destinationSummary: "文件夹「X/demo_999888_01.jpg」"
        )
        store.appendOrMerge(
            DownloadHistoryRecord(
                fileName: xEntry.fileName,
                downloadURL: xEntry.downloadURL,
                sourcePageURL: xLink,
                fileSize: xEntry.fileSize,
                destinationSummary: xEntry.destinationSummary,
                downloadedAt: now.addingTimeInterval(30),
                batchKey: "run1::\(xLink.absoluteString)",
                displayTitle: "X Demo",
                mediaItems: [xEntry]
            ),
            now: now.addingTimeInterval(30)
        )
        loaded = store.loadRecords(now: now.addingTimeInterval(35))
        XCTAssertEqual(loaded.count, 2)
        XCTAssertEqual(loaded[0].primaryCopyURL.absoluteString, "https://x.com/demo/status/999888")

        // Re-downloading the same XHS link in a later run (new batchKey) creates a new entry.
        let repeatEntry = DownloadHistoryMediaEntry(
            fileName: "xhs_demo_01.jpg",
            downloadURL: URL(string: "https://ci.xiaohongshu.com/notes_pre_post/live_1")!,
            pairedVideoURL: URL(string: "https://sns-video-v6.xhscdn.com/stream/live_1.mp4")!,
            fileSize: 1_000_000,
            destinationSummary: "相册「链接下载」(实况)"
        )
        store.appendOrMerge(
            DownloadHistoryRecord(
                fileName: repeatEntry.fileName,
                downloadURL: repeatEntry.downloadURL,
                pairedVideoURL: repeatEntry.pairedVideoURL,
                sourcePageURL: xhsLink,
                fileSize: repeatEntry.fileSize,
                destinationSummary: repeatEntry.destinationSummary,
                downloadedAt: now.addingTimeInterval(60),
                batchKey: "run2::\(xhsLink.absoluteString)",
                displayTitle: "秋天的第一杯奶茶实况live素材",
                mediaItems: [repeatEntry]
            ),
            now: now.addingTimeInterval(60)
        )
        loaded = store.loadRecords(now: now.addingTimeInterval(65))
        XCTAssertEqual(loaded.count, 3)

        // Deleting one merged record removes that batch cleanly.
        let afterDelete = store.delete(id: loaded[2].id, now: now.addingTimeInterval(70))
        XCTAssertEqual(afterDelete.count, 2)
    }

    func testDownloadHistoryRecordBackwardsCompatibleLegacyDecoding() throws {
        let legacyJSON = """
        [
          {
            "id": "550E8400-E29B-41D4-A716-446655440000",
            "fileName": "legacy_clip.mp4",
            "downloadURL": "https://video.twimg.com/ext_tw_video/1/vid/720x1280/legacy.mp4",
            "sourcePageURL": "https://x.com/legacy/status/123",
            "fileSize": 2048000,
            "destinationSummary": "文件夹「X/legacy_clip.mp4」",
            "downloadedAt": "2026-12-06T03:50:00Z"
          },
          {
            "id": "660E8400-E29B-41D4-A716-446655440000",
            "fileName": "raw_direct.jpg",
            "downloadURL": "https://example.com/raw_direct.jpg",
            "fileSize": 102400,
            "destinationSummary": "相册（最近项目）",
            "downloadedAt": "2026-12-06T03:40:00Z"
          }
        ]
        """.data(using: .utf8)!

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode([DownloadHistoryRecord].self, from: legacyJSON)
        XCTAssertEqual(decoded.count, 2)
        XCTAssertEqual(decoded[0].itemCount, 1)
        XCTAssertEqual(decoded[0].primaryCopyURL.absoluteString, "https://x.com/legacy/status/123")
        XCTAssertEqual(decoded[0].rowTitle, "legacy_clip.mp4")
        XCTAssertEqual(decoded[1].primaryCopyURL.absoluteString, "https://example.com/raw_direct.jpg")
        XCTAssertNil(decoded[1].itemCountBadgeText)
    }

    func testDouyinPostResolverClassifiesURLsExtractsAwemeIdAndNormalizesShareURL() {
        let shareText = "0.28 复制打开抖音，看看【示例作者的作品】示例视频标题测试 # 标签一 # 标签二... https://v.douyin.com/sampleVid01/ Fus:/ 05/12 :4pm i@P.Kw"
        let extracted = DirectLinkParser.extractURLs(from: shareText)
        XCTAssertEqual(extracted.count, 1)
        let shortURL = extracted[0]
        XCTAssertEqual(shortURL.absoluteString, "https://v.douyin.com/sampleVid01/")
        XCTAssertTrue(DouyinPostResolver.isDouyinPostURL(shortURL))
        XCTAssertEqual(DouyinPostResolver.mobileShareURL(for: shortURL), shortURL)

        let desktopVideo = URL(string: "https://www.douyin.com/video/7000000000000000001")!
        let desktopNote = URL(string: "https://www.douyin.com/note/7000000000000000001")!
        let modalVideo = URL(string: "https://www.douyin.com/jingxuan?modal_id=7000000000000000001")!
        let mobileShare = URL(string: "https://www.iesdouyin.com/share/video/7000000000000000001/?from_ssr=1")!
        let douyinHome = URL(string: "https://www.douyin.com/")!

        XCTAssertTrue(DouyinPostResolver.isDouyinPostURL(desktopVideo))
        XCTAssertTrue(DouyinPostResolver.isDouyinPostURL(desktopNote))
        XCTAssertTrue(DouyinPostResolver.isDouyinPostURL(modalVideo))
        XCTAssertTrue(DouyinPostResolver.isDouyinPostURL(mobileShare))
        XCTAssertFalse(DouyinPostResolver.isDouyinPostURL(douyinHome))

        XCTAssertEqual(DouyinPostResolver.extractAwemeId(from: desktopVideo), "7000000000000000001")
        XCTAssertEqual(DouyinPostResolver.extractAwemeId(from: modalVideo), "7000000000000000001")
        XCTAssertEqual(DouyinPostResolver.extractAwemeId(from: mobileShare), "7000000000000000001")
        XCTAssertEqual(
            DouyinPostResolver.mobileShareURL(for: desktopVideo).absoluteString,
            "https://www.iesdouyin.com/share/video/7000000000000000001/"
        )
        XCTAssertEqual(
            DouyinPostResolver.mobileShareURL(for: desktopNote).absoluteString,
            "https://www.iesdouyin.com/share/slides/7000000000000000001/"
        )
    }

    func testDouyinPostResolverFiltersTargetAwemeFromRecommendedFeed() {
        let payload = """
        {
          "pageURL": "https://www.iesdouyin.com/share/video/7000000000000000001/",
          "pageTitle": "抖音",
          "items": [
            {
              "platform": "douyin",
              "kind": "video",
              "id": "dy_9999999999999999999_vid",
              "title": "推荐流无关视频",
              "author": "other_user",
              "primaryURL": "https://v26-web.douyinvod.com/other.mp4",
              "createdAt": 1796000000,
              "variants": []
            },
            {
              "platform": "douyin",
              "kind": "video",
              "id": "dy_7000000000000000001_vid",
              "title": "示例视频标题测试 #标签",
              "author": "示例作者",
              "primaryURL": "https://aweme.snssdk.com/aweme/v1/play/?video_id=v0200fg1",
              "thumbnailURL": "https://p3-sign.douyinpic.com/cover.jpeg",
              "createdAt": 1796543835,
              "variants": [
                { "url": "https://aweme.snssdk.com/aweme/v1/play/?video_id=v0200fg1", "bitrate": 2400000, "label": "normal_1080_0" }
              ]
            }
          ]
        }
        """

        let captured = BrowserMediaSniffer.decodeCapturedPayload(jsonString: payload)
        let originalURL = URL(string: "https://v.douyin.com/sampleVid01/")!
        let post = DouyinPostResolver.buildResolvedPost(
            from: captured,
            originalURL: originalURL,
            targetAwemeId: "7000000000000000001"
        )

        XCTAssertNotNil(post)
        XCTAssertEqual(post?.platform, .douyin)
        XCTAssertEqual(post?.tweetId, "7000000000000000001")
        XCTAssertEqual(post?.authorName, "示例作者")
        XCTAssertEqual(post?.publishedAt?.timeIntervalSince1970, 1_796_543_835)
        XCTAssertEqual(post?.mediaItems.count, 1)
        XCTAssertEqual(
            post?.mediaItems[0].mediaURL.absoluteString,
            "https://aweme.snssdk.com/aweme/v1/play/?video_id=v0200fg1"
        )
    }

    func testBrowserMediaSnifferDecodesDouyinFilterNotice() {
        let noticePayload = """
        {
          "pageURL": "https://www.iesdouyin.com/share/video/7000000000000000002/",
          "pageTitle": "抖音",
          "items": [],
          "notice": "抖音服务端限制该作品（如日常/隐私/仅 App 可见），网页端不返回视频"
        }
        """
        XCTAssertTrue(BrowserMediaSniffer.decodeCapturedPayload(jsonString: noticePayload).isEmpty)
        XCTAssertEqual(
            BrowserMediaSniffer.decodeCapturedNotice(jsonString: noticePayload),
            "抖音服务端限制该作品（如日常/隐私/仅 App 可见），网页端不返回视频"
        )

        let emptyNoticePayload = """
        {
          "pageURL": "https://www.iesdouyin.com/share/video/7000000000000000002/",
          "pageTitle": "抖音",
          "items": [],
          "notice": null
        }
        """
        XCTAssertNil(BrowserMediaSniffer.decodeCapturedNotice(jsonString: emptyNoticePayload))
    }

    func testPhotoImportServicePairsLivePhotosAndSkipsOversizedVideos() throws {
        let rawFiles: [ScannedMediaFile] = [
            ScannedMediaFile(
                fileURL: URL(fileURLWithPath: "/tmp/Export/旅行/IMG_001.HEIC"),
                relativePath: "旅行/IMG_001.HEIC",
                subfolderName: "旅行",
                isVideo: false,
                fileSize: 2_000_000,
                modificationDate: nil
            ),
            ScannedMediaFile(
                fileURL: URL(fileURLWithPath: "/tmp/Export/旅行/IMG_001.MOV"),
                relativePath: "旅行/IMG_001.MOV",
                subfolderName: "旅行",
                isVideo: true,
                fileSize: 3_000_000,
                modificationDate: nil
            ),
            ScannedMediaFile(
                fileURL: URL(fileURLWithPath: "/tmp/Export/封面/movie.jpg"),
                relativePath: "封面/movie.jpg",
                subfolderName: "封面",
                isVideo: false,
                fileSize: 400_000,
                modificationDate: nil
            ),
            ScannedMediaFile(
                fileURL: URL(fileURLWithPath: "/tmp/Export/封面/movie.mp4"),
                relativePath: "封面/movie.mp4",
                subfolderName: "封面",
                isVideo: true,
                fileSize: 50 * 1024 * 1024,
                modificationDate: nil
            ),
            ScannedMediaFile(
                fileURL: URL(fileURLWithPath: "/tmp/Export/A/IMG_002.jpg"),
                relativePath: "A/IMG_002.jpg",
                subfolderName: "A",
                isVideo: false,
                fileSize: 500_000,
                modificationDate: nil
            ),
            ScannedMediaFile(
                fileURL: URL(fileURLWithPath: "/tmp/Export/B/IMG_002.mov"),
                relativePath: "B/IMG_002.mov",
                subfolderName: "B",
                isVideo: true,
                fileSize: 1_500_000,
                modificationDate: nil
            )
        ]

        let paired = PhotoImportService.pairLivePhotoFiles(rawFiles)
        XCTAssertEqual(paired.count, 5)

        let liveItem = paired.first { $0.relativePath == "旅行/IMG_001.HEIC" }
        XCTAssertNotNil(liveItem)
        XCTAssertTrue(liveItem?.isLivePhoto == true)
        XCTAssertEqual(liveItem?.pairedVideoURL?.lastPathComponent, "IMG_001.MOV")
        XCTAssertEqual(liveItem?.fileSize, 5_000_000)
        XCTAssertFalse(paired.contains { $0.relativePath == "旅行/IMG_001.MOV" })

        // Oversized video (>40 MB) and different-folder files must NOT be paired.
        let movieCover = paired.first { $0.relativePath == "封面/movie.jpg" }
        XCTAssertFalse(movieCover?.isLivePhoto == true)
        XCTAssertTrue(paired.contains { $0.relativePath == "封面/movie.mp4" })

        let diffFolderImg = paired.first { $0.relativePath == "A/IMG_002.jpg" }
        XCTAssertFalse(diffFolderImg?.isLivePhoto == true)
        XCTAssertTrue(paired.contains { $0.relativePath == "B/IMG_002.mov" })

        // Legacy ImportOptions JSON without pairLivePhotos defaults to true.
        let legacyImportJSON = #"{"albumMode":"bySubfolder","includeSubfolders":true}"#.data(using: .utf8)!
        let decodedImport = try JSONDecoder().decode(ImportOptions.self, from: legacyImportJSON)
        XCTAssertTrue(decodedImport.pairLivePhotos)
    }

    func testDirectDownloadResolvesPlatformSubfoldersWithoutDuplicateNesting() throws {
        let xMedia = URL(string: "https://pbs.twimg.com/media/Sample?format=jpg&name=orig")!
        let xPost = URL(string: "https://x.com/demo/status/123456")!
        let xhsMedia = URL(string: "https://ci.xiaohongshu.com/notes_pre_post/demo")!
        let xhsPost = URL(string: "https://xhslink.cn/o/sampleNote1")!
        let dyMedia = URL(string: "https://v26-web.douyinvod.com/clip.mp4")!
        let genericMedia = URL(string: "https://example.com/photo.jpg")!

        XCTAssertEqual(
            DirectMediaDownloadService.resolvePlatformSubfolderName(
                mediaURL: xMedia,
                sourcePageURL: xPost,
                platform: .x,
                rootFolderName: "媒体下载"
            ),
            "X"
        )
        XCTAssertNil(
            DirectMediaDownloadService.resolvePlatformSubfolderName(
                mediaURL: xMedia,
                sourcePageURL: xPost,
                platform: .x,
                rootFolderName: "X"
            )
        )
        XCTAssertEqual(
            DirectMediaDownloadService.resolvePlatformSubfolderName(
                mediaURL: xhsMedia,
                sourcePageURL: xhsPost,
                platform: nil,
                rootFolderName: "媒体下载"
            ),
            "小红书"
        )
        XCTAssertEqual(
            DirectMediaDownloadService.resolvePlatformSubfolderName(
                mediaURL: dyMedia,
                sourcePageURL: nil,
                platform: nil,
                rootFolderName: "媒体下载"
            ),
            "抖音"
        )
        XCTAssertNil(
            DirectMediaDownloadService.resolvePlatformSubfolderName(
                mediaURL: genericMedia,
                sourcePageURL: nil,
                platform: nil,
                rootFolderName: "媒体下载"
            )
        )

        // Legacy DownloadOptions JSON without organizeByPlatformSubfolder defaults to false.
        let legacyDownloadJSON = #"{"saveTarget":"folder","targetAlbumName":"链接下载"}"#.data(using: .utf8)!
        let decodedDownload = try JSONDecoder().decode(DownloadOptions.self, from: legacyDownloadJSON)
        XCTAssertFalse(decodedDownload.organizeByPlatformSubfolder)
    }

    func testLivePhotoAssemblerConvertsNonLiveImageToPNGPreservingDateAndSkipsGIF() throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)
        guard let ctx = CGContext(
            data: nil,
            width: 4,
            height: 4,
            bitsPerComponent: 8,
            bytesPerRow: 16,
            space: colorSpace,
            bitmapInfo: bitmapInfo.rawValue
        ) else {
            XCTFail("Failed to create CGContext")
            return
        }
        ctx.setFillColor(red: 0.1, green: 0.5, blue: 0.8, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        guard let cgImage = ctx.makeImage() else {
            XCTFail("Failed to render CGImage")
            return
        }

        let sourceJPG = tempRoot.appendingPathComponent("sample.jpg")
        guard let jpgDest = CGImageDestinationCreateWithURL(
            sourceJPG as CFURL,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            XCTFail("Failed to create JPEG destination")
            return
        }
        CGImageDestinationAddImage(jpgDest, cgImage, nil)
        XCTAssertTrue(CGImageDestinationFinalize(jpgDest))

        let targetDate = Date(timeIntervalSince1970: 1_786_074_048)
        let convertedPNG = try LivePhotoAssembler.convertStillImageToPNGIfNeeded(
            sourceURL: sourceJPG,
            fallbackCreationDate: targetDate
        )
        XCTAssertNotNil(convertedPNG)
        if let convertedPNG {
            defer { try? FileManager.default.removeItem(at: convertedPNG) }
            XCTAssertEqual(convertedPNG.pathExtension.lowercased(), "png")
            let data = try Data(contentsOf: convertedPNG)
            XCTAssertEqual(Array(data.prefix(4)), [0x89, 0x50, 0x4E, 0x47])
            let extractedDate = LivePhotoAssembler.extractEmbeddedImageCreationDate(from: convertedPNG)
            XCTAssertNotNil(extractedDate)
            if let extractedDate {
                XCTAssertLessThan(abs(extractedDate.timeIntervalSince(targetDate)), 1.0)
            }
            // Already-PNG image returns nil without redundant re-encoding.
            let secondPass = try LivePhotoAssembler.convertStillImageToPNGIfNeeded(
                sourceURL: convertedPNG,
                fallbackCreationDate: targetDate
            )
            XCTAssertNil(secondPass)
        }

        // GIF file must be left untouched.
        let fakeGIF = tempRoot.appendingPathComponent("anim.gif")
        try Data([0x47, 0x49, 0x46, 0x38, 0x39, 0x61]).write(to: fakeGIF)
        XCTAssertNil(try LivePhotoAssembler.convertStillImageToPNGIfNeeded(sourceURL: fakeGIF))
    }

    func testImportOptionsBackwardsCompatibleDecodingAndFolderSyncDefaults() throws {
        let legacyJSON = #"{"albumMode": "recentsOnly", "incrementalSkip": true, "pairLivePhotos": false}"#.data(using: .utf8)!
        let decodedLegacy = try JSONDecoder().decode(ImportOptions.self, from: legacyJSON)
        XCTAssertEqual(decodedLegacy.destinationMode, .photoLibrary)
        XCTAssertEqual(decodedLegacy.albumMode, .recentsOnly)
        XCTAssertEqual(decodedLegacy.folderSyncLayout, .preserveSubfolders)
        XCTAssertEqual(decodedLegacy.folderConflictPolicy, .keepBothRename)
        XCTAssertTrue(decodedLegacy.smartMatchExistingDestination)
        XCTAssertFalse(decodedLegacy.includeNonMediaFiles)
        XCTAssertFalse(decodedLegacy.pairLivePhotos)

        var modern = ImportOptions()
        modern.destinationMode = .destinationFolder
        modern.folderSyncLayout = .flatToRoot
        modern.folderConflictPolicy = .overwriteExisting
        modern.includeNonMediaFiles = true
        modern.smartMatchExistingDestination = false
        let encoded = try JSONEncoder().encode(modern)
        let decodedModern = try JSONDecoder().decode(ImportOptions.self, from: encoded)
        XCTAssertEqual(decodedModern, modern)
    }

    func testPhotoLibraryDuplicateIndexMatchesFilenameSizeLivePhotoAndRenamedVideo() {
        let index = PhotoLibraryDuplicateIndex(records: [
            PhotoLibraryAssetRecord(
                originalFilename: "TRIP_01.MP4",
                fileSize: 500_000,
                isVideo: true,
                durationSeconds: 42.3
            ),
            PhotoLibraryAssetRecord(
                originalFilename: "IMG_8888.HEIC",
                fileSize: 120_000,
                isVideo: false,
                pairedCombinedSize: 320_000
            )
        ])

        let sameVideo = ScannedMediaFile(
            fileURL: URL(fileURLWithPath: "/usb/trip_01.mp4"),
            relativePath: "trip_01.mp4",
            subfolderName: nil,
            isVideo: true,
            fileSize: 500_000,
            modificationDate: nil
        )
        XCTAssertTrue(index.containsMatch(for: sameVideo))

        let differentSizeVideo = ScannedMediaFile(
            fileURL: URL(fileURLWithPath: "/usb/trip_01.mp4"),
            relativePath: "trip_01.mp4",
            subfolderName: nil,
            isVideo: true,
            fileSize: 500_001,
            modificationDate: nil
        )
        XCTAssertFalse(index.containsMatch(for: differentSizeVideo))

        // Renamed video with identical byte size (>= 256 KB) and matching duration within 1.5s.
        let renamedVideo = ScannedMediaFile(
            fileURL: URL(fileURLWithPath: "/usb/USB_NEW_NAME.MP4"),
            relativePath: "USB_NEW_NAME.MP4",
            subfolderName: nil,
            isVideo: true,
            fileSize: 500_000,
            modificationDate: nil
        )
        XCTAssertTrue(index.containsMatch(for: renamedVideo, videoDurationProvider: { 42.8 }))
        XCTAssertFalse(index.containsMatch(for: renamedVideo, videoDurationProvider: { 12.0 }))

        // Paired Live Photo matches via combined size or still size.
        let pairedLive = ScannedMediaFile(
            fileURL: URL(fileURLWithPath: "/usb/IMG_8888.HEIC"),
            relativePath: "IMG_8888.HEIC",
            subfolderName: nil,
            isVideo: false,
            fileSize: 320_000,
            modificationDate: nil,
            pairedVideoURL: URL(fileURLWithPath: "/usb/IMG_8888.MOV"),
            isOtherFile: false,
            pairedStillFileSize: 120_000
        )
        XCTAssertTrue(index.containsMatch(for: pairedLive))
    }

    func testImportSyncManifestActiveNameSizeKeysResilientToModTimeDrift() {
        var manifest = ImportSyncManifest()
        manifest.upsert(ImportSyncRecord(
            fingerprintKey: "USB::A/clip.mp4::4096::1700000000",
            assetLocalIdentifier: "live-id-1",
            relativePath: "A/clip.mp4",
            fileSize: 4096,
            importedAt: Date()
        ))
        manifest.upsert(ImportSyncRecord(
            fingerprintKey: "USB::B/deleted.mp4::8192::1700000000",
            assetLocalIdentifier: "deleted-id-2",
            relativePath: "B/deleted.mp4",
            fileSize: 8192,
            importedAt: Date()
        ))

        let active = manifest.activeNameSizeKeys(existingAssetIds: ["live-id-1"])
        XCTAssertTrue(active.contains(ImportSyncManifest.normalizedFileNameSizeKey(fileName: "CLIP.MP4", fileSize: 4096)))
        XCTAssertFalse(active.contains(ImportSyncManifest.normalizedFileNameSizeKey(fileName: "deleted.mp4", fileSize: 8192)))
    }

    func testMediaFileClassifierFolderSyncSupportsExtendedVideoFormats() {
        let mkv = URL(fileURLWithPath: "/usb/movie.mkv")
        let avi = URL(fileURLWithPath: "/usb/clip.AVI")
        let srt = URL(fileURLWithPath: "/usb/movie.srt")

        XCTAssertNil(MediaFileClassifier.classify(fileURL: mkv))
        XCTAssertEqual(MediaFileClassifier.classifyForFolderSync(fileURL: mkv), .video)
        XCTAssertEqual(MediaFileClassifier.classifyForFolderSync(fileURL: avi), .video)
        XCTAssertNil(MediaFileClassifier.classifyForFolderSync(fileURL: srt))
    }

    func testFolderSyncValidateSourceAndDestinationPreventsRecursion() throws {
        let sourceDir = tempRoot.appendingPathComponent("USB", isDirectory: true)
        let nestedDir = sourceDir.appendingPathComponent("Inside", isDirectory: true)
        let siblingDir = tempRoot.appendingPathComponent("LocalDest", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: siblingDir, withIntermediateDirectories: true)

        XCTAssertThrowsError(
            try FolderSyncService.validateSourceAndDestination(sourceURL: sourceDir, destinationURL: sourceDir)
        ) { error in
            XCTAssertEqual(error as? FolderSyncError, .sameSourceAndDestination)
        }

        XCTAssertThrowsError(
            try FolderSyncService.validateSourceAndDestination(sourceURL: sourceDir, destinationURL: nestedDir)
        ) { error in
            XCTAssertEqual(error as? FolderSyncError, .destinationInsideSource)
        }

        XCTAssertNoThrow(
            try FolderSyncService.validateSourceAndDestination(sourceURL: sourceDir, destinationURL: siblingDir)
        )
    }

    func testFolderSyncScanAndIncrementalCopySkipsExistingWithoutOverwriting() async throws {
        let sourceDir = tempRoot.appendingPathComponent("USB_Drive", isDirectory: true)
        let sourceSub = sourceDir.appendingPathComponent("Day2", isDirectory: true)
        let destDir = tempRoot.appendingPathComponent("iPhone_Videos", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceSub, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)

        // 1. Existing identical file at same path.
        let oldData = Data(repeating: 0x11, count: 256)
        try oldData.write(to: sourceDir.appendingPathComponent("old.mp4"))
        try oldData.write(to: destDir.appendingPathComponent("old.mp4"))

        // 2. Existing identical file already in destination root (different subfolder in source).
        let movedData = Data(repeating: 0x22, count: 512)
        try movedData.write(to: sourceSub.appendingPathComponent("already_copied.mp4"))
        try movedData.write(to: destDir.appendingPathComponent("already_copied.mp4"))

        // 3. Brand-new video added to USB.
        let newData = Data(repeating: 0x33, count: 1024)
        let newSrcURL = sourceSub.appendingPathComponent("new_clip.mp4")
        try newData.write(to: newSrcURL)
        let expectedModDate = Date(timeIntervalSince1970: 1_765_000_000)
        try FileManager.default.setAttributes([.modificationDate: expectedModDate], ofItemAtPath: newSrcURL.path)

        // 4. Same relative path with different size -> conflict (keepBothRename must not overwrite).
        let oldConflictData = Data(repeating: 0x44, count: 128)
        let newConflictData = Data(repeating: 0x55, count: 300)
        try oldConflictData.write(to: destDir.appendingPathComponent("conflict.mp4"))
        try newConflictData.write(to: sourceDir.appendingPathComponent("conflict.mp4"))

        var options = ImportOptions()
        options.destinationMode = .destinationFolder
        options.folderSyncLayout = .preserveSubfolders
        options.folderConflictPolicy = .keepBothRename
        options.folderDuplicatePolicy = .skipDuplicate
        options.incrementalSkip = true
        options.smartMatchExistingDestination = true

        let syncService = FolderSyncService(requireSecurityScope: false)
        let scan = try syncService.scanForFolderSync(
            sourceURL: sourceDir,
            destinationURL: destDir,
            options: options
        )

        XCTAssertEqual(scan.totalCount, 4)
        XCTAssertEqual(scan.alreadyImportedCount, 2)
        XCTAssertEqual(scan.conflictCount, 1)
        XCTAssertEqual(scan.pendingCount, 2)

        let control = ExportControlHandle()
        let summary = try await syncService.syncFiles(
            scan.files,
            from: sourceDir,
            to: destDir,
            options: options,
            control: control
        ) { _ in }

        XCTAssertEqual(summary.stopReason, .completed)
        XCTAssertEqual(summary.importedFiles, 2)
        XCTAssertEqual(summary.skippedFiles, 2)
        XCTAssertEqual(summary.failedFiles, 0)

        // Verify new file copied cleanly with original mtime.
        let copiedNewURL = destDir.appendingPathComponent("Day2/new_clip.mp4")
        XCTAssertEqual(try Data(contentsOf: copiedNewURL), newData)
        let copiedAttrs = try FileManager.default.attributesOfItem(atPath: copiedNewURL.path)
        if let copiedDate = copiedAttrs[.modificationDate] as? Date {
            XCTAssertLessThan(abs(copiedDate.timeIntervalSince(expectedModDate)), 2.0)
        }

        // Verify original conflict file remained intact and new one was renamed to conflict_2.mp4.
        XCTAssertEqual(try Data(contentsOf: destDir.appendingPathComponent("conflict.mp4")), oldConflictData)
        XCTAssertEqual(try Data(contentsOf: destDir.appendingPathComponent("conflict_2.mp4")), newConflictData)

        // Verify cross-subfolder duplicate was NOT duplicated into Day2/.
        XCTAssertFalse(FileManager.default.fileExists(atPath: destDir.appendingPathComponent("Day2/already_copied.mp4").path))
    }

    func testFolderSyncConflictPoliciesSkipAndOverwrite() async throws {
        let sourceDir = tempRoot.appendingPathComponent("SrcPolicy", isDirectory: true)
        let destDir = tempRoot.appendingPathComponent("DstPolicy", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)

        let existingData = Data(repeating: 0xAA, count: 100)
        let updatedData = Data(repeating: 0xBB, count: 220)
        try existingData.write(to: destDir.appendingPathComponent("clip.mp4"))
        try updatedData.write(to: sourceDir.appendingPathComponent("clip.mp4"))

        let syncService = FolderSyncService(requireSecurityScope: false)

        // Policy 1: skipSameName -> keeps existing file untouched.
        var skipOptions = ImportOptions()
        skipOptions.destinationMode = .destinationFolder
        skipOptions.folderConflictPolicy = .skipSameName
        let scanSkip = try syncService.scanForFolderSync(sourceURL: sourceDir, destinationURL: destDir, options: skipOptions)
        let skipSummary = try await syncService.syncFiles(
            scanSkip.files,
            from: sourceDir,
            to: destDir,
            options: skipOptions,
            control: ExportControlHandle()
        ) { _ in }
        XCTAssertEqual(skipSummary.importedFiles, 0)
        XCTAssertEqual(skipSummary.skippedFiles, 1)
        XCTAssertEqual(try Data(contentsOf: destDir.appendingPathComponent("clip.mp4")), existingData)

        // Policy 2: overwriteExisting -> atomically replaces with updated content.
        var overwriteOptions = ImportOptions()
        overwriteOptions.destinationMode = .destinationFolder
        overwriteOptions.folderConflictPolicy = .overwriteExisting
        let overwriteSummary = try await syncService.syncFiles(
            scanSkip.files,
            from: sourceDir,
            to: destDir,
            options: overwriteOptions,
            control: ExportControlHandle()
        ) { _ in }
        XCTAssertEqual(overwriteSummary.importedFiles, 1)
        XCTAssertEqual(overwriteSummary.skippedFiles, 0)
        XCTAssertEqual(try Data(contentsOf: destDir.appendingPathComponent("clip.mp4")), updatedData)
    }

    func testDouyinPostResolverDesktopNoteURLAndLivePhotoEnrichmentMerge() {
        XCTAssertEqual(
            DouyinPostResolver.desktopNoteURL(for: "7000000000000000003")?.absoluteString,
            "https://www.douyin.com/note/7000000000000000003"
        )
        XCTAssertNil(DouyinPostResolver.desktopNoteURL(for: "douyin"))

        let originalURL = URL(string: "https://v.douyin.com/sampleLive01/")!
        let published = Date(timeIntervalSince1970: 1_796_600_000)

        let basePost = XResolvedPost(
            tweetId: "7000000000000000003",
            authorName: "示例宠物号",
            authorScreenName: "示例宠物号",
            text: "示例实况图测试。#标签一 #标签二",
            originalURL: originalURL,
            providerName: "抖音直连解析",
            mediaItems: [
                XResolvedMediaItem(
                    id: "dy_7000000000000000003_img_0",
                    mediaURL: URL(string: "https://p3-sign.douyinpic.com/tos-cn-i-0813c000-ce/sampleImageToken123456~noop.jpeg?from=1")!,
                    pairedVideoURL: nil,
                    fallbackURL: nil,
                    overrideReferer: "https://www.iesdouyin.com/",
                    thumbnailURL: URL(string: "https://p3-sign.douyinpic.com/tos-cn-i-0813c000-ce/sampleImageToken123456~noop.jpeg?from=1")!,
                    isVideo: false,
                    width: nil,
                    height: nil,
                    durationSeconds: nil,
                    suggestedFileName: "dy_示例宠物号_7000000000000000003_01.jpg",
                    qualityOptions: []
                )
            ],
            platform: .douyin,
            publishedAt: published
        )

        let desktopEnrichment = XResolvedPost(
            tweetId: "7000000000000000003",
            authorName: "抖音作者",
            authorScreenName: "抖音作者",
            text: "示例实况图测试。",
            originalURL: originalURL,
            providerName: "抖音直连解析",
            mediaItems: [
                XResolvedMediaItem(
                    id: "dy_7000000000000000003_slide_0",
                    mediaURL: URL(string: "https://p3-pc-sign.douyinpic.com/tos-cn-i-0813c000-ce/sampleImageToken123456~tplv-dy-aweme-images:q75.webp?biz_tag=aweme_images")!,
                    pairedVideoURL: URL(string: "https://v26-web.douyinvod.com/video/tos/cn/live_clip/?mime_type=video_mp4")!,
                    fallbackURL: nil,
                    overrideReferer: "https://www.douyin.com/",
                    thumbnailURL: nil,
                    isVideo: false,
                    width: nil,
                    height: nil,
                    durationSeconds: nil,
                    suggestedFileName: "dy_抖音作者_7000000000000000003_01.jpg",
                    qualityOptions: []
                )
            ],
            platform: .douyin,
            publishedAt: nil
        )

        let merged = DouyinPostResolver.mergeLivePhotoEnrichment(base: basePost, enrichment: desktopEnrichment)
        XCTAssertEqual(merged.authorName, "示例宠物号")
        XCTAssertEqual(merged.text, "示例实况图测试。#标签一 #标签二")
        XCTAssertEqual(merged.publishedAt, published)
        XCTAssertEqual(merged.mediaItems.count, 1)
        XCTAssertEqual(
            merged.mediaItems[0].pairedVideoURL?.absoluteString,
            "https://v26-web.douyinvod.com/video/tos/cn/live_clip/?mime_type=video_mp4"
        )
        XCTAssertEqual(merged.mediaItems[0].overrideReferer, "https://www.douyin.com/")
        XCTAssertEqual(merged.mediaItems[0].suggestedFileName, "dy_示例宠物号_7000000000000000003_01.jpg")
    }

    func testDouyinPostResolverPrefersLivePhotoOverStaticImageAndBlocksEarlyDOMPreemption() {
        let originalURL = URL(string: "https://v.douyin.com/sampleLive01/")!

        let domOnlyPayload = """
        {
          "pageURL": "https://www.iesdouyin.com/share/video/7000000000000000003/",
          "pageTitle": "抖音",
          "items": [
            {
              "platform": "douyin",
              "kind": "image",
              "id": "dom_img_cover",
              "title": "封面图",
              "author": "",
              "primaryURL": "https://p3-sign.douyinpic.com/tos-cn-i-0813c000-ce/cover~noop.jpeg",
              "variants": []
            }
          ]
        }
        """
        let domOnlyItems = BrowserMediaSniffer.decodeCapturedPayload(jsonString: domOnlyPayload)
        XCTAssertNil(
            DouyinPostResolver.buildResolvedPost(
                from: domOnlyItems,
                originalURL: originalURL,
                targetAwemeId: "7000000000000000003",
                allowDOMFallback: false
            )
        )
        XCTAssertNotNil(
            DouyinPostResolver.buildResolvedPost(
                from: domOnlyItems,
                originalURL: originalURL,
                targetAwemeId: "7000000000000000003",
                allowDOMFallback: true
            )
        )

        let mixedPayload = """
        {
          "pageURL": "https://www.douyin.com/note/7000000000000000003",
          "pageTitle": "示例实况图测试",
          "items": [
            {
              "platform": "douyin",
              "kind": "image",
              "id": "dy_7000000000000000003_img_0",
              "title": "示例实况图测试",
              "author": "示例作者",
              "primaryURL": "https://p3-sign.douyinpic.com/tos-cn-i-0813c000-ce/abc123~noop.jpeg",
              "variants": []
            },
            {
              "platform": "douyin",
              "kind": "livePhoto",
              "id": "dy_7000000000000000003_slide_0",
              "title": "示例实况图测试",
              "author": "",
              "primaryURL": "https://p3-pc-sign.douyinpic.com/tos-cn-i-0813c000-ce/abc123~tplv-dy-aweme-images:q75.webp",
              "pairedVideoURL": "https://v26-web.douyinvod.com/live.mp4",
              "variants": []
            }
          ]
        }
        """
        let mixedItems = BrowserMediaSniffer.decodeCapturedPayload(jsonString: mixedPayload)
        let resolved = DouyinPostResolver.buildResolvedPost(
            from: mixedItems,
            originalURL: originalURL,
            targetAwemeId: "7000000000000000003",
            allowDOMFallback: false
        )
        XCTAssertNotNil(resolved)
        XCTAssertEqual(resolved?.mediaItems.count, 1)
        XCTAssertEqual(resolved?.mediaItems[0].pairedVideoURL?.absoluteString, "https://v26-web.douyinvod.com/live.mp4")
    }

    func testBrowserMediaSnifferDecodesDouyinLivePhotoSlidePayload() {
        let payload = """
        {
          "pageURL": "https://www.douyin.com/note/7000000000000000003",
          "pageTitle": "示例实况图测试。#标签一 #标签二",
          "items": [
            {
              "platform": "douyin",
              "kind": "livePhoto",
              "id": "dy_7000000000000000003_slide_0",
              "title": "示例实况图测试。#标签一 #标签二",
              "author": "",
              "primaryURL": "https://p3-pc-sign.douyinpic.com/tos-cn-i-0813c000-ce/sampleImageToken123456~tplv-dy-aweme-images:q75.webp?biz_tag=aweme_images",
              "pairedVideoURL": "https://v26-web.douyinvod.com/abc/video/tos/cn/sampleVideoToken123456/?mime_type=video_mp4",
              "thumbnailURL": "https://p3-pc-sign.douyinpic.com/tos-cn-i-0813c000-ce/sampleImageToken123456~tplv-dy-aweme-images:q75.webp?biz_tag=aweme_images",
              "variants": []
            }
          ]
        }
        """
        let decoded = BrowserMediaSniffer.decodeCapturedPayload(jsonString: payload)
        XCTAssertEqual(decoded.count, 1)
        XCTAssertEqual(decoded[0].platform, .douyin)
        XCTAssertEqual(decoded[0].kind, .livePhoto)
        XCTAssertTrue(decoded[0].isLivePhoto)
        XCTAssertEqual(
            decoded[0].pairedVideoURL?.absoluteString,
            "https://v26-web.douyinvod.com/abc/video/tos/cn/sampleVideoToken123456/?mime_type=video_mp4"
        )
    }

    func testDirectLinkParserExtractsEmbeddedHTMLVideoAndQueryFilename() {
        let aceimpPageURL = URL(string: "https://cdn2.aceimp.com/upload/?f=sample01.mp4")!
        let aceimpHTML = """
        <!DOCTYPE html>
        <html lang="id">
        <body>
        <div class="video-area">
        <video id="video" controls playsinline autoplay muted loop preload="auto">
        <source src="https://cdn2.aceimp.com/raw/?f=sample01.mp4" type="video/mp4">
        </video>
        </div>
        </body>
        </html>
        """
        let extracted = DirectLinkParser.extractEmbeddedMediaURL(fromHTML: aceimpHTML, baseURL: aceimpPageURL)
        XCTAssertEqual(extracted?.absoluteString, "https://cdn2.aceimp.com/raw/?f=sample01.mp4")

        let resolved = DirectLinkParser.resolveFileName(
            url: extracted!,
            suggestedFilename: "raw.mp4",
            mimeType: "video/mp4"
        )
        XCTAssertEqual(resolved.fileName, "sample01.mp4")
        XCTAssertTrue(resolved.isVideo)

        let audioPlusOgHTML = """
        <html><head>
        <meta property="og:video:secure_url" content="https://media.example.com/v/clip.mp4?token=1&amp;hd=1">
        </head><body>
        <audio><source src="https://media.example.com/bgm.mp3" type="audio/mpeg"></audio>
        </body></html>
        """
        let ogURL = DirectLinkParser.extractEmbeddedMediaURL(
            fromHTML: audioPlusOgHTML,
            baseURL: URL(string: "https://media.example.com/watch/1")!
        )
        XCTAssertEqual(ogURL?.absoluteString, "https://media.example.com/v/clip.mp4?token=1&hd=1")
    }

    func testLivePhotoAssemblerProducesMatchingIdentifierAndStillImageTimeTrack() async throws {
        // 1. Generate a synthetic 32x32 JPEG still image
        let stillURL = tempRoot.appendingPathComponent("synthetic_still.jpg")
        let width = 32
        let height = 32
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let cgImage = ctx.makeImage() else {
            XCTFail("Failed to create synthetic CGImage")
            return
        }
        guard let dest = CGImageDestinationCreateWithURL(stillURL as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            XCTFail("Failed to create JPEG destination")
            return
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))

        // 2. Generate a real tiny H.264 MP4 without any metadata track (simulating Douyin Live Photo MP4)
        let mp4URL = tempRoot.appendingPathComponent("synthetic_douyin_live.mp4")
        let writer = try AVAssetWriter(outputURL: mp4URL, fileType: .mp4)
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAllowFrameReorderingKey: false,
                AVVideoMaxKeyFrameIntervalKey: 1,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264BaselineAutoLevel
            ]
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32ARGB),
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height
            ]
        )
        XCTAssertTrue(writer.canAdd(input))
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        for frameIdx in 0..<3 {
            var pixelBuffer: CVPixelBuffer?
            CVPixelBufferCreate(
                kCFAllocatorDefault,
                width,
                height,
                kCVPixelFormatType_32ARGB,
                nil,
                &pixelBuffer
            )
            if let pb = pixelBuffer {
                CVPixelBufferLockBaseAddress(pb, [])
                if let base = CVPixelBufferGetBaseAddress(pb) {
                    let totalBytes = CVPixelBufferGetBytesPerRow(pb) * height
                    memset(base, Int32((frameIdx * 35 + 40) & 0xFF), totalBytes)
                }
                CVPixelBufferUnlockBaseAddress(pb, [])
                while !input.isReadyForMoreMediaData {
                    try await Task.sleep(nanoseconds: 10_000_000)
                }
                XCTAssertTrue(adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(frameIdx), timescale: 10)))
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)

        // Confirm source MP4 does NOT have a still-image-time track initially
        let hadBefore = await LivePhotoAssembler.hasStillImageTimeTrack(in: mp4URL)
        XCTAssertFalse(hadBefore)

        // 3. Assemble Live Photo and verify Apple ContentIdentifier + still-image-time timed metadata track
        let creationDate = Date(timeIntervalSince1970: 1_696_627_756)
        let assembled = try await LivePhotoAssembler.assemble(
            stillImageURL: stillURL,
            pairedVideoURL: mp4URL,
            creationDate: creationDate
        )
        defer {
            try? FileManager.default.removeItem(at: assembled.imageURL)
            try? FileManager.default.removeItem(at: assembled.videoURL)
        }

        // Check the actual QuickTime creation tag on both standalone and paired paths.
        for standalone in [true, false] {
            let source = standalone ? assembled.videoURL : stillURL
            let media = ScannedMediaFile(fileURL: source, relativePath: source.lastPathComponent,
                                         subfolderName: nil, isVideo: standalone, fileSize: 1,
                                         modificationDate: nil, pairedVideoURL: standalone ? nil : assembled.videoURL)
            let resolved = await MediaCreationDateResolver.resolve(media, options: ImportOptions())
            XCTAssertEqual(resolved.source, .embedded)
            XCTAssertEqual(try XCTUnwrap(resolved.date).timeIntervalSince1970,
                           creationDate.timeIntervalSince1970, accuracy: 1)
        }

        let identifiersMatch = await LivePhotoAssembler.hasMatchingLivePhotoIdentifiers(
            imageURL: assembled.imageURL,
            videoURL: assembled.videoURL
        )
        XCTAssertTrue(identifiersMatch)

        let hasStillTimeTrack = await LivePhotoAssembler.hasStillImageTimeTrack(in: assembled.videoURL)
        XCTAssertTrue(hasStillTimeTrack)
    }

    func testDouyinABogusSignerMatchesGoldenSM3AndABogusVectors() {
        let sm3Hex = DouyinABogusSigner.sm3(Array("abc".utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        XCTAssertEqual(sm3Hex, "66c7f0f462eeedd9d1f2d46bdc10e4e24167c4875cf2f7a2297da02b8f4ba8e0")

        let aBogus = DouyinABogusSigner.sign(
            query: "aid=6383&aweme_id=7703514841114379099",
            method: "GET",
            startedMs: 1_700_000_000_000,
            finishedMs: 1_700_000_000_005,
            random1: 1234,
            random2: 5678,
            random3: 9012
        )
        XCTAssertEqual(
            aBogus,
            "E7mhBdugDifihdWk56KLfY3q6vjVYmQI0SVkMD2fT-DOqL39HMYh9exoIBGvXYdbZvLv2-ujy5kSYrrMicQnA3v6HSRKl2xp-g00t-P2so0j5ZhjCfuDnzfF-vzWt-Bd-Jd3Ech/ovKSKYi0AIee-wHvyhnFwo8sNiku"
        )
    }

    func testDouyinPostResolverParsesAwemeDetailLivePhotoSchemas() {
        let originalURL = URL(string: "https://v.douyin.com/sampleLive02/")!

        // Schema A: image_post_info.images with bit_rate + live_photo_info.video
        let mixedDetailJSON = """
        {
          "status_code": 0,
          "aweme_detail": {
            "aweme_id": "7703514841114379099",
            "desc": "实况测试作品",
            "create_time": 1796618426,
            "author": { "nickname": "测试作者" },
            "image_post_info": {
              "images": [
                {
                  "clip_type": 5,
                  "url_list": [
                    "https://p3-sign.douyinpic.com/tos-cn-i-0813/live1~tplv-dy-aweme-images:q75.webp",
                    "https://p3-sign.douyinpic.com/tos-cn-i-0813/live1~noop.jpeg"
                  ],
                  "video": {
                    "bit_rate": [
                      { "bit_rate": 500000, "play_addr": { "url_list": ["https://v11.douyinvod.com/low.mp4"] } },
                      { "bit_rate": 1800000, "play_addr": { "url_list": ["https://v26-web.douyinvod.com/high.mp4"] } }
                    ]
                  }
                },
                {
                  "live_photo_type": 1,
                  "url_list": ["https://p3-sign.douyinpic.com/tos-cn-i-0813/live2~noop.jpeg"],
                  "live_photo_info": {
                    "video": {
                      "play_addr": { "url_list": ["https://v26-web.douyinvod.com/live2.mp4"] }
                    }
                  }
                }
              ]
            }
          }
        }
        """.data(using: .utf8)!

        let mixedPost = DouyinPostResolver.parseAwemeDetailJSON(mixedDetailJSON, originalURL: originalURL)
        XCTAssertNotNil(mixedPost)
        XCTAssertEqual(mixedPost?.authorName, "测试作者")
        XCTAssertEqual(mixedPost?.mediaItems.count, 2)
        XCTAssertEqual(mixedPost?.mediaItems[0].mediaURL.absoluteString, "https://p3-sign.douyinpic.com/tos-cn-i-0813/live1~noop.jpeg")
        XCTAssertEqual(mixedPost?.mediaItems[0].pairedVideoURL?.absoluteString, "https://v26-web.douyinvod.com/high.mp4")
        XCTAssertEqual(mixedPost?.mediaItems[1].pairedVideoURL?.absoluteString, "https://v26-web.douyinvod.com/live2.mp4")

        // Schema B: single-image image_info.live_photo
        let singleLiveJSON = """
        {
          "status_code": 0,
          "aweme_detail": {
            "aweme_id": "7000000000000000003",
            "desc": "单图实况",
            "create_time": 1796612614,
            "author": { "nickname": "测试作者2" },
            "image_info": {
              "live_photo": {
                "image": { "url_list": ["https://p3-sign.douyinpic.com/single~noop.jpeg"] },
                "video": { "bitRateList": [{ "playAddr": [{ "src": "https://v26-web.douyinvod.com/single_live.mp4" }] }] }
              }
            }
          }
        }
        """.data(using: .utf8)!

        let singlePost = DouyinPostResolver.parseAwemeDetailJSON(singleLiveJSON, originalURL: originalURL)
        XCTAssertNotNil(singlePost)
        XCTAssertEqual(singlePost?.mediaItems.count, 1)
        XCTAssertEqual(singlePost?.mediaItems[0].pairedVideoURL?.absoluteString, "https://v26-web.douyinvod.com/single_live.mp4")
    }

    func testFolderSyncRelocatesStrayAndRenamedFilesWhileProtectingExistingSubfolders() async throws {
        // Simulate phone folder A/{B, C, D} synced to USB folder A/{B, C + stray files}.
        let phoneA = tempRoot.appendingPathComponent("Phone_A", isDirectory: true)
        let phoneB = phoneA.appendingPathComponent("B", isDirectory: true)
        let phoneC = phoneA.appendingPathComponent("C", isDirectory: true)
        let phoneD = phoneA.appendingPathComponent("D", isDirectory: true)

        let usbA = tempRoot.appendingPathComponent("USB_A", isDirectory: true)
        let usbB = usbA.appendingPathComponent("B", isDirectory: true)
        let usbC = usbA.appendingPathComponent("C", isDirectory: true)

        for dir in [phoneB, phoneC, phoneD, usbB, usbC] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        // 1. Existing file in B/ -> skipped
        let keepBData = Data(repeating: 0x10, count: 1024)
        try keepBData.write(to: phoneB.appendingPathComponent("keep_b.mp4"))
        try keepBData.write(to: usbB.appendingPathComponent("keep_b.mp4"))

        // 2. File in C/ ALSO present in D/ -> C/shared_name.mp4 is PROTECTED and must NOT be stolen into D/!
        let sharedData = Data(repeating: 0x20, count: 2048)
        try sharedData.write(to: phoneC.appendingPathComponent("shared_name.mp4"))
        try sharedData.write(to: usbC.appendingPathComponent("shared_name.mp4"))
        try sharedData.write(to: phoneD.appendingPathComponent("shared_name.mp4"))

        // 3. Stray file in USB root organized into phone D/ with same filename -> relocate in place!
        let straySameData = Data(repeating: 0x30, count: 4096)
        try straySameData.write(to: usbA.appendingPathComponent("stray_same_name.mp4"))
        try straySameData.write(to: phoneD.appendingPathComponent("stray_same_name.mp4"))

        // 4. Large (>256 KB) stray file in USB root renamed & organized into phone D/ -> head/mid/tail SHA-256 relocate!
        var largeData = Data(repeating: 0x41, count: 300_000)
        largeData[150_000] = 0x99
        largeData[299_999] = 0x77
        try largeData.write(to: usbA.appendingPathComponent("IMG_9999.mp4"))
        try largeData.write(to: phoneD.appendingPathComponent("renamed_clip.mp4"))

        // 5. Same name + same >256 KB size as USB stray, but DIFFERENT middle byte -> MUST NOT relocate; copy instead!
        var fakeSourceData = Data(repeating: 0x55, count: 260_000)
        var fakeUsbData = Data(repeating: 0x55, count: 260_000)
        fakeSourceData[130_000] = 0xAA
        fakeUsbData[130_000] = 0xBB
        try fakeUsbData.write(to: usbA.appendingPathComponent("fake_same_size.mp4"))
        try fakeSourceData.write(to: phoneD.appendingPathComponent("fake_same_size.mp4"))

        // 6. Brand new file in phone D/ -> copy
        let brandNewData = Data(repeating: 0x66, count: 1500)
        try brandNewData.write(to: phoneD.appendingPathComponent("brand_new.mp4"))

        // 7. Unmatched stray file in USB root -> MUST remain untouched (never deleted!)
        let unmatchedData = Data(repeating: 0x77, count: 512)
        try unmatchedData.write(to: usbA.appendingPathComponent("unmatched_stray.mp4"))

        var options = ImportOptions()
        options.destinationMode = .destinationFolder
        options.folderSyncLayout = .preserveSubfolders
        options.folderDuplicatePolicy = .relocateInPlace
        options.incrementalSkip = true

        let syncService = FolderSyncService(requireSecurityScope: false)
        let scan = try syncService.scanForFolderSync(
            sourceURL: phoneA,
            destinationURL: usbA,
            options: options
        )

        XCTAssertEqual(scan.totalCount, 7)
        XCTAssertEqual(scan.alreadyImportedCount, 2) // B/keep_b.mp4, C/shared_name.mp4
        XCTAssertEqual(scan.relocateCount, 2)        // D/stray_same_name.mp4, D/renamed_clip.mp4
        XCTAssertEqual(scan.pendingCount, 3)         // D/shared_name.mp4, D/fake_same_size.mp4, D/brand_new.mp4
        XCTAssertEqual(scan.relocateSourcesByFileId["D/stray_same_name.mp4"], "stray_same_name.mp4")
        XCTAssertEqual(scan.relocateSourcesByFileId["D/renamed_clip.mp4"], "IMG_9999.mp4")
        // Pending copy bytes must exclude relocated files (0 bytes extra write for relocations).
        XCTAssertEqual(scan.pendingBytes, Int64(sharedData.count + fakeSourceData.count + brandNewData.count))

        // Sync ONLY folder D files to verify C/shared_name.mp4 is still protected even when C is unselected!
        let onlyDFiles = scan.files.filter { $0.subfolderName == "D" }
        XCTAssertEqual(onlyDFiles.count, 5)

        let summary = try await syncService.syncFiles(
            onlyDFiles,
            from: phoneA,
            to: usbA,
            options: options,
            control: ExportControlHandle()
        ) { _ in }

        XCTAssertEqual(summary.stopReason, .completed)
        XCTAssertEqual(summary.relocatedFiles, 2)
        XCTAssertEqual(summary.importedFiles, 3)
        XCTAssertEqual(summary.skippedFiles, 0)
        XCTAssertEqual(summary.failedFiles, 0)

        // Relocated files moved cleanly into USB/D and no longer clutter USB root!
        XCTAssertFalse(FileManager.default.fileExists(atPath: usbA.appendingPathComponent("stray_same_name.mp4").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: usbA.appendingPathComponent("IMG_9999.mp4").path))
        XCTAssertEqual(try Data(contentsOf: usbA.appendingPathComponent("D/stray_same_name.mp4")), straySameData)
        XCTAssertEqual(try Data(contentsOf: usbA.appendingPathComponent("D/renamed_clip.mp4")), largeData)

        // Protected C/shared_name.mp4 remained intact AND D/shared_name.mp4 was copied cleanly.
        XCTAssertEqual(try Data(contentsOf: usbC.appendingPathComponent("shared_name.mp4")), sharedData)
        XCTAssertEqual(try Data(contentsOf: usbA.appendingPathComponent("D/shared_name.mp4")), sharedData)

        // Fingerprint-mismatched file copied cleanly while keeping USB root original intact.
        XCTAssertEqual(try Data(contentsOf: usbA.appendingPathComponent("fake_same_size.mp4")), fakeUsbData)
        XCTAssertEqual(try Data(contentsOf: usbA.appendingPathComponent("D/fake_same_size.mp4")), fakeSourceData)

        // Brand new file copied and unmatched stray file never deleted.
        XCTAssertEqual(try Data(contentsOf: usbA.appendingPathComponent("D/brand_new.mp4")), brandNewData)
        XCTAssertEqual(try Data(contentsOf: usbA.appendingPathComponent("unmatched_stray.mp4")), unmatchedData)
    }

    func testFolderSyncCopyToNewPathPolicyKeepsStrayFilesUntouched() async throws {
        let phoneA = tempRoot.appendingPathComponent("PhoneCopyPolicy", isDirectory: true)
        let phoneD = phoneA.appendingPathComponent("D", isDirectory: true)
        let usbA = tempRoot.appendingPathComponent("USBCopyPolicy", isDirectory: true)
        try FileManager.default.createDirectory(at: phoneD, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: usbA, withIntermediateDirectories: true)

        let payload = Data(repeating: 0x88, count: 2048)
        try payload.write(to: phoneD.appendingPathComponent("clip.mp4"))
        try payload.write(to: usbA.appendingPathComponent("clip.mp4"))

        var options = ImportOptions()
        options.destinationMode = .destinationFolder
        options.folderSyncLayout = .preserveSubfolders
        options.folderDuplicatePolicy = .copyToNewPath
        options.incrementalSkip = true

        let syncService = FolderSyncService(requireSecurityScope: false)
        let scan = try syncService.scanForFolderSync(sourceURL: phoneA, destinationURL: usbA, options: options)
        XCTAssertEqual(scan.relocateCount, 0)
        XCTAssertEqual(scan.alreadyImportedCount, 0)
        XCTAssertEqual(scan.pendingCount, 1)

        let summary = try await syncService.syncFiles(
            scan.files,
            from: phoneA,
            to: usbA,
            options: options,
            control: ExportControlHandle()
        ) { _ in }
        XCTAssertEqual(summary.importedFiles, 1)
        XCTAssertEqual(summary.relocatedFiles, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: usbA.appendingPathComponent("clip.mp4").path))
        XCTAssertEqual(try Data(contentsOf: usbA.appendingPathComponent("D/clip.mp4")), payload)
    }

    private func makeSyntheticH264MP4(named fileName: String) async throws -> URL {
        let width = 160
        let height = 120
        let mp4URL = tempRoot.appendingPathComponent(fileName)
        let writer = try AVAssetWriter(outputURL: mp4URL, fileType: .mp4)
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAllowFrameReorderingKey: false,
                AVVideoMaxKeyFrameIntervalKey: 1,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264BaselineAutoLevel
            ]
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height
            ]
        )
        XCTAssertTrue(writer.canAdd(input))
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        for frameIdx in 0..<10 {
            var pixelBuffer: CVPixelBuffer?
            CVPixelBufferCreate(
                kCFAllocatorDefault,
                width,
                height,
                kCVPixelFormatType_32BGRA,
                nil,
                &pixelBuffer
            )
            if let pb = pixelBuffer {
                CVPixelBufferLockBaseAddress(pb, [])
                if let base = CVPixelBufferGetBaseAddress(pb) {
                    let bytesPerRow = CVPixelBufferGetBytesPerRow(pb)
                    let ptr = base.assumingMemoryBound(to: UInt8.self)
                    let blue = UInt8((frameIdx * 24 + 30) & 0xFF)
                    let green = UInt8((frameIdx * 17 + 80) & 0xFF)
                    let red = UInt8((frameIdx * 13 + 140) & 0xFF)
                    for y in 0..<height {
                        let row = ptr.advanced(by: y * bytesPerRow)
                        for x in 0..<width {
                            let offset = x * 4
                            row[offset] = fileName == "frame_test.mp4" && x < width / 2 ? 230 : blue
                            row[offset + 1] = green
                            row[offset + 2] = red
                            row[offset + 3] = 255
                        }
                    }
                }
                CVPixelBufferUnlockBaseAddress(pb, [])
                while !input.isReadyForMoreMediaData {
                    try await Task.sleep(nanoseconds: 10_000_000)
                }
                XCTAssertTrue(adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(frameIdx), timescale: 10)))
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)
        let attrs = try FileManager.default.attributesOfItem(atPath: mp4URL.path)
        XCTAssertGreaterThan((attrs[.size] as? NSNumber)?.int64Value ?? 0, 0)
        return mp4URL
    }

    func testFrameMatchProtectsVideoAndRequiresImageSelection() async throws {
        let video = try await makeSyntheticH264MP4(named: "frame_test.mp4")
        let frame = try FolderDuplicateScanner.firstFrame(at: video)
        let photo = tempRoot.appendingPathComponent("unrelated-name.png")
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(photo as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, frame, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let scan = try FolderDuplicateScanner.scan(folder: tempRoot, mode: .firstFrame)
        let group = try XCTUnwrap(scan.groups.first)
        XCTAssertTrue(group.isFrameMatch)
        XCTAssertEqual(group.id, video.lastPathComponent)
        XCTAssertEqual(FolderDuplicateScanner.clean(folder: tempRoot, groups: scan.groups, selected: []).removedCount, 0)
        XCTAssertEqual(FolderDuplicateScanner.clean(folder: tempRoot, groups: scan.groups, selected: [group.id]).removedCount, 0)
        XCTAssertEqual(FolderDuplicateScanner.clean(folder: tempRoot, groups: scan.groups, selected: [photo.lastPathComponent]).removedCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: video.path))
    }

    func testLargeFolderMixedMediaScan() throws {
        for index in 0..<1200 {
            let ext = index.isMultiple(of: 2) ? "jpg" : "mp4"
            try Data([UInt8(index % 24)]).write(to: tempRoot.appendingPathComponent("file\(index).\(ext)"))
        }
        let result = try FolderDuplicateScanner.scan(folder: tempRoot)
        XCTAssertEqual(result.checkedCount, 1200)
        XCTAssertEqual(result.groups.count, 24)
        XCTAssertTrue(result.groups.allSatisfy { $0.items.count == 50 })
        XCTAssertTrue(Diagnostics.report().contains("1200"))
        let documents = try XCTUnwrap(FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first)
        let log = documents.appendingPathComponent("诊断日志/运行日志.txt")
        XCTAssertTrue(try String(contentsOf: log, encoding: .utf8).contains("1200"))
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "UIFileSharingEnabled") as? Bool, true)
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "LSSupportsOpeningDocumentsInPlace") as? Bool, true)
    }

    func testVideoTranscoderLosslessRemuxesMKVAndPassthroughsNativeMP4() async throws {
        let mp4URL = try await makeSyntheticH264MP4(named: "native_clip.mp4")

        // 1. Native Apple H.264 MP4 passes straight through with zero conversion overhead.
        let isNative = await VideoTranscoderService.isNativeApplePlayable(url: mp4URL)
        XCTAssertTrue(isNative)
        let passthrough = try await VideoTranscoderService.makeAppleCompatibleMP4IfNeeded(sourceURL: mp4URL)
        XCTAssertNil(passthrough)

        // 2. Wrap the H.264 stream into an .mkv container via FFmpeg.
        // Keep Matroska muxer IDs deterministic across the synthetic MKV tests.
        let mkvURL = tempRoot.appendingPathComponent("remux_source.mkv")
        let createdMKV = await VideoTranscoderService.runCustomCommand(arguments: [
            "-y", "-i", mp4URL.path, "-c", "copy", "-fflags", "+bitexact", mkvURL.path
        ])
        XCTAssertTrue(createdMKV)
        let isMKVNative = await VideoTranscoderService.isNativeApplePlayable(url: mkvURL)
        XCTAssertFalse(isMKVNative)

        // 3. Lossless remux should produce an Apple-playable MP4.
        let convertedURL = try await VideoTranscoderService.makeAppleCompatibleMP4IfNeeded(sourceURL: mkvURL)
        guard let convertedURL else {
            XCTFail("Expected non-nil remuxed MP4 URL for MKV input")
            return
        }
        defer { try? FileManager.default.removeItem(at: convertedURL) }
        XCTAssertEqual(convertedURL.pathExtension.lowercased(), "mp4")
        let isConvertedPlayable = await VideoTranscoderService.isNativeApplePlayable(url: convertedURL)
        XCTAssertTrue(isConvertedPlayable)
    }

    func testVideoTranscoderProbesThumbnailsAndTranscodesNonH264AVI() async throws {
        let mp4URL = try await makeSyntheticH264MP4(named: "source_for_avi.mp4")
        let mkvURL = tempRoot.appendingPathComponent("probe_source.mkv")
        let aviURL = tempRoot.appendingPathComponent("legacy_mpeg4.avi")

        let mkvOK = await VideoTranscoderService.runCustomCommand(arguments: [
            "-y", "-i", mp4URL.path, "-c", "copy", "-fflags", "+bitexact", mkvURL.path
        ])
        XCTAssertTrue(mkvOK)
        let mp4Bytes = (try? Data(contentsOf: mp4URL).count) ?? -1
        let mkvData = try Data(contentsOf: mkvURL)
        let mkvHead = mkvData.prefix(16).map { String(format: "%02x", $0) }.joined(separator: " ")
        let mkvTail = mkvData.suffix(16).map { String(format: "%02x", $0) }.joined(separator: " ")
        XCTAssertGreaterThan(mkvData.count, 0, "Expected non-empty probe_source.mkv")

        // Probe codec info & extract thumbnail frame from MKV via FFprobe/FFmpeg.
        let probedMKV = await VideoTranscoderService.probeVideoInfoAsync(at: mkvURL)
        var mkvDiag = "mp4Bytes=\(mp4Bytes) mkvBytes=\(mkvData.count) head=\(mkvHead) tail=\(mkvTail)"
        if probedMKV?.videoCodec != "h264" || probedMKV?.canLosslessRemuxVideoToMP4 != true {
            let probeTrace = VideoTranscoderService.lastProbeDiagnostics ?? "no probe diagnostics"
            let ffmpegTrace = await VideoTranscoderService.debugInspectFFmpegState(for: mkvURL, format: "matroska")
            mkvDiag += "\nprobeDiag=\(probeTrace)\n\(ffmpegTrace)"
        }
        XCTAssertEqual(probedMKV?.videoCodec, "h264", mkvDiag)
        XCTAssertEqual(probedMKV?.canLosslessRemuxVideoToMP4, true, mkvDiag)

        let thumbResult = await VideoTranscoderService.generateThumbnailAndDuration(
            for: mkvURL,
            maxPixelSize: 160
        )
        XCTAssertNotNil(
            thumbResult.image,
            "FFmpeg thumbnail extraction failed: \(VideoTranscoderService.lastThumbnailDiagnostics ?? "no diagnostics")"
        )

        // Use a known MPEG-4 Part 2 input independent of the simulator's H.264 decoder.
        // Generated locally with FFmpeg from a 160x120 blue frame with a red rectangle, 10 fps, 1 s.
        let fixture = try XCTUnwrap(Bundle(for: PhotoToFolderTests.self).url(forResource: "LegacyMPEG4", withExtension: "avi"))
        try FileManager.default.copyItem(at: fixture, to: aviURL)
        XCTAssertEqual(try Data(contentsOf: aviURL).count, 7324)

        let probedAVI = await VideoTranscoderService.probeVideoInfoAsync(at: aviURL)
        var aviDiag = ""
        if probedAVI?.videoCodec != "mpeg4" || probedAVI?.canLosslessRemuxVideoToMP4 != false {
            let probeTrace = VideoTranscoderService.lastProbeDiagnostics ?? "no probe diagnostics"
            let ffmpegTrace = await VideoTranscoderService.debugInspectFFmpegState(for: aviURL, format: "avi")
            aviDiag = "probeDiag=\(probeTrace)\n\(ffmpegTrace)"
        }
        XCTAssertEqual(probedAVI?.videoCodec, "mpeg4", aviDiag)
        XCTAssertEqual(probedAVI?.canLosslessRemuxVideoToMP4, false, aviDiag)

        let transcodedURL = try await VideoTranscoderService.makeAppleCompatibleMP4IfNeeded(sourceURL: aviURL)
        guard let transcodedURL else {
            XCTFail("Expected transcoded MP4 URL for MPEG-4 AVI")
            return
        }
        defer { try? FileManager.default.removeItem(at: transcodedURL) }
        let isPlayable = await VideoTranscoderService.isNativeApplePlayable(url: transcodedURL)
        XCTAssertTrue(isPlayable)

        // Verify extended video extension helper & DirectLinkParser extended video detection.
        XCTAssertTrue(MediaFileClassifier.isExtendedVideoExtension(mkvURL))
        XCTAssertTrue(MediaFileClassifier.isExtendedVideoExtension(aviURL))
        XCTAssertFalse(MediaFileClassifier.isExtendedVideoExtension(mp4URL))

        let resolved = DirectLinkParser.resolveFileName(
            url: URL(string: "https://cdn.example.com/archive/clip_01.mkv")!,
            suggestedFilename: nil,
            mimeType: "video/x-matroska"
        )
        XCTAssertEqual(resolved.fileName, "clip_01.mkv")
        XCTAssertTrue(resolved.isVideo)

        // Verify 10-bit H.264 detection rejects lossless remux (iOS Photos does not support High10).
        let tenBitSample = """
        Input #0, matroska,webm, from '/tmp/anime.mkv':
          Duration: 00:01:23.45, start: 0.000000, bitrate: 3200 kb/s
          Stream #0:0(jpn): Video: h264 (High 10), yuv420p10le(tv, bt709, progressive), 1920x1080 [SAR 1:1 DAR 16:9], 23.98 fps
          Stream #0:1(jpn): Audio: opus, 48000 Hz, stereo, fltp
        """
        let tenBit = VideoTranscoderService.parseFFmpegProbeLogs(tenBitSample)
        XCTAssertEqual(tenBit?.videoCodec, "h264")
        XCTAssertEqual(tenBit?.videoPixelFormat, "yuv420p10le")
        XCTAssertEqual(tenBit?.audioCodec, "opus")
        XCTAssertEqual(tenBit?.width, 1920)
        XCTAssertEqual(tenBit?.height, 1080)
        XCTAssertEqual(tenBit?.canLosslessRemuxVideoToMP4, false)
        XCTAssertEqual(tenBit?.canLosslessRemuxAudioToMP4, false)
    }

    func testVideoTranscoderReportsProgressAndAnnotatesIncompatibleVideos() async throws {
        let mp4URL = try await makeSyntheticH264MP4(named: "good_native.mp4")
        let mkvURL = tempRoot.appendingPathComponent("needs_remux.mkv")
        let mkvOK = await VideoTranscoderService.runCustomCommand(arguments: [
            "-y", "-i", mp4URL.path, "-c", "copy", "-fflags", "+bitexact", mkvURL.path
        ])
        XCTAssertTrue(mkvOK)

        let scannedFiles = [
            ScannedMediaFile(
                fileURL: mp4URL,
                relativePath: "good_native.mp4",
                subfolderName: nil,
                isVideo: true,
                fileSize: 1000,
                modificationDate: nil
            ),
            ScannedMediaFile(
                fileURL: mkvURL,
                relativePath: "needs_remux.mkv",
                subfolderName: nil,
                isVideo: true,
                fileSize: 1000,
                modificationDate: nil
            )
        ]

        let annotated = await VideoTranscoderService.annotateIncompatibleVideos(scannedFiles)
        XCTAssertEqual(annotated.count, 2)
        XCTAssertFalse(annotated[0].needsAppleTranscode)
        XCTAssertTrue(annotated[1].needsAppleTranscode)

        let collectedLock = NSLock()
        var collectedPhases: [VideoTranscodePhase] = []
        let converted = try await VideoTranscoderService.makeAppleCompatibleMP4IfNeeded(
            sourceURL: mkvURL,
            onProgress: { tp in
                collectedLock.lock()
                collectedPhases.append(tp.phase)
                collectedLock.unlock()
                XCTAssertFalse(tp.formattedSummary.isEmpty)
            }
        )
        guard let converted else {
            XCTFail("Expected converted MP4 URL")
            return
        }
        defer { try? FileManager.default.removeItem(at: converted) }

        collectedLock.lock()
        let phasesSnapshot = collectedPhases
        collectedLock.unlock()
        XCTAssertTrue(phasesSnapshot.contains(.probing))
        XCTAssertTrue(phasesSnapshot.contains(.losslessRemux))
    }

    func testFolderSyncOptionalTranscodeConvertsMKVToPlayableMP4() async throws {
        let srcDir = tempRoot.appendingPathComponent("SyncSrcTranscode", isDirectory: true)
        let dstDir = tempRoot.appendingPathComponent("SyncDstTranscode", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dstDir, withIntermediateDirectories: true)

        let tempMP4 = try await makeSyntheticH264MP4(named: "seed_for_sync.mp4")
        let srcMKV = srcDir.appendingPathComponent("movie.mkv")
        let mkvOK = await VideoTranscoderService.runCustomCommand(arguments: [
            "-y", "-i", tempMP4.path, "-c", "copy", "-fflags", "+bitexact", srcMKV.path
        ])
        XCTAssertTrue(mkvOK)

        var options = ImportOptions()
        options.destinationMode = .destinationFolder
        options.transcodeIncompatibleVideosToMP4 = true

        let syncService = FolderSyncService(requireSecurityScope: false)
        let rawScan = try syncService.scanForFolderSync(sourceURL: srcDir, destinationURL: dstDir, options: options)
        let scan = await syncService.annotateIncompatibleVideos(in: rawScan, sourceURL: srcDir)
        XCTAssertEqual(scan.incompatibleVideoCount, 1)

        let progressLock = NSLock()
        var sawOperationDetail = false
        let summary = try await syncService.syncFiles(
            scan.files,
            from: srcDir,
            to: dstDir,
            options: options,
            control: ExportControlHandle()
        ) { prog in
            if let detail = prog.currentOperationDetail, !detail.isEmpty {
                progressLock.lock()
                sawOperationDetail = true
                progressLock.unlock()
            }
        }

        XCTAssertEqual(summary.importedFiles, 1)
        XCTAssertEqual(summary.failedFiles, 0)
        progressLock.lock()
        let hadDetail = sawOperationDetail
        progressLock.unlock()
        XCTAssertTrue(hadDetail)

        let outMP4 = dstDir.appendingPathComponent("movie.mp4")
        XCTAssertTrue(FileManager.default.fileExists(atPath: outMP4.path))
        let isPlayable = await VideoTranscoderService.isNativeApplePlayable(url: outMP4)
        XCTAssertTrue(isPlayable)
        // Source file must remain completely untouched.
        XCTAssertTrue(FileManager.default.fileExists(atPath: srcMKV.path))
    }

    func testPhotoDuplicateScannerBuildsExactGroupsAndProtectsFavoritesAndOriginals() {
        let keyA = PhotoDuplicateScannerService.makePreFilterKey(
            mediaTypeRawValue: 1,
            pixelWidth: 4032,
            pixelHeight: 3024,
            fileSize: 2_500_000
        )
        let keyB = PhotoDuplicateScannerService.makePreFilterKey(
            mediaTypeRawValue: 1,
            pixelWidth: 4032,
            pixelHeight: 3024,
            fileSize: 2_500_000
        )
        let keyDiff = PhotoDuplicateScannerService.makePreFilterKey(
            mediaTypeRawValue: 1,
            pixelWidth: 4032,
            pixelHeight: 3024,
            fileSize: 2_500_001
        )
        XCTAssertEqual(keyA, keyB)
        XCTAssertNotEqual(keyA, keyDiff)

        let early = Date(timeIntervalSince1970: 1_700_000_000)
        let later = Date(timeIntervalSince1970: 1_710_000_000)

        let descriptors = [
            // Group 1 (small, favorite copy saved later must still be kept!)
            DuplicateAssetDescriptor(
                id: "asset-early-nonfav",
                fileName: "IMG_1001.JPG",
                fileSize: 1_000_000,
                pixelWidth: 2000,
                pixelHeight: 1500,
                isVideo: false,
                isLivePhoto: false,
                isFavorite: false,
                creationDate: early,
                contentHash: "hash_fav_group"
            ),
            DuplicateAssetDescriptor(
                id: "asset-later-fav",
                fileName: "IMG_1001_copy.JPG",
                fileSize: 1_000_000,
                pixelWidth: 2000,
                pixelHeight: 1500,
                isVideo: false,
                isLivePhoto: false,
                isFavorite: true,
                creationDate: later,
                contentHash: "hash_fav_group"
            ),
            // Group 2 (larger reclaimable space: 3 copies of 4 MB each -> 8 MB reclaimable, must sort first!)
            DuplicateAssetDescriptor(
                id: "asset-big-later",
                fileName: "IMG_2002_saved.HEIC",
                fileSize: 4_000_000,
                pixelWidth: 4032,
                pixelHeight: 3024,
                isVideo: false,
                isLivePhoto: false,
                isFavorite: false,
                creationDate: later,
                contentHash: "hash_big_group"
            ),
            DuplicateAssetDescriptor(
                id: "asset-big-earliest",
                fileName: "IMG_2002.HEIC",
                fileSize: 4_000_000,
                pixelWidth: 4032,
                pixelHeight: 3024,
                isVideo: false,
                isLivePhoto: false,
                isFavorite: false,
                creationDate: early,
                contentHash: "hash_big_group"
            ),
            DuplicateAssetDescriptor(
                id: "asset-big-third",
                fileName: "IMG_2002_dup2.HEIC",
                fileSize: 4_000_000,
                pixelWidth: 4032,
                pixelHeight: 3024,
                isVideo: false,
                isLivePhoto: false,
                isFavorite: false,
                creationDate: later,
                contentHash: "hash_big_group"
            ),
            // Unique asset -> must not appear in any duplicate group
            DuplicateAssetDescriptor(
                id: "asset-unique",
                fileName: "IMG_9999.HEIC",
                fileSize: 3_000_000,
                pixelWidth: 4032,
                pixelHeight: 3024,
                isVideo: false,
                isLivePhoto: false,
                isFavorite: false,
                creationDate: early,
                contentHash: "hash_unique"
            )
        ]

        let groups = PhotoDuplicateScannerService.buildExactDuplicateGroups(from: descriptors)
        XCTAssertEqual(groups.count, 2)

        // Largest reclaimable group comes first.
        XCTAssertEqual(groups[0].contentHash, "hash_big_group")
        XCTAssertEqual(groups[0].keepItem.id, "asset-big-earliest")
        XCTAssertEqual(groups[0].duplicateItems.count, 2)
        XCTAssertEqual(groups[0].reclaimableBytes, 8_000_000)

        // Favorite copy is protected as keepItem even though its creation date is later.
        XCTAssertEqual(groups[1].contentHash, "hash_fav_group")
        XCTAssertEqual(groups[1].keepItem.id, "asset-later-fav")
        XCTAssertEqual(groups[1].duplicateItems.map(\.id), ["asset-early-nonfav"])
        XCTAssertEqual(groups[1].reclaimableBytes, 1_000_000)
    }

    func testVideoTranscoderForceReencodeProducesPlayableH264EvenForNativeMP4() async throws {
        let mp4URL = try await makeSyntheticH264MP4(named: "force_reencode_input.mp4")

        let normalPass = try await VideoTranscoderService.makeAppleCompatibleMP4IfNeeded(
            sourceURL: mp4URL,
            forceReencodeToH264: false
        )
        XCTAssertNil(normalPass)

        let forcedOut = try await VideoTranscoderService.makeAppleCompatibleMP4IfNeeded(
            sourceURL: mp4URL,
            forceReencodeToH264: true
        )
        guard let forcedOut else {
            XCTFail("Expected non-nil re-encoded MP4 when forceReencodeToH264 is true")
            return
        }
        defer { try? FileManager.default.removeItem(at: forcedOut) }

        let isPlayable = await VideoTranscoderService.isNativeApplePlayable(url: forcedOut)
        XCTAssertTrue(isPlayable)
    }

    func testDirectLinkParserExtractsJSConfigAtobIframeMetaRefreshAndHLS() {
        let baseURL = URL(string: "https://videohost.example.com/watch/abc")!

        // 1. Inline JS player config with JSON-escaped URLs + quality scoring (1080p MP4 beats preview & m3u8)
        let jsConfigHTML = #"""
        <html><head><script>
          window.__PLAYER__ = {
            preview: "https:\/\/cdn.example.com\/preview_240p.mp4",
            hlsUrl: "https:\/\/cdn.example.com\/master.m3u8?token=1",
            video_url: "https:\/\/cdn.example.com\/clip_1080p.mp4?sign=ok"
          };
        </script></head></html>
        """#
        let jsTarget = DirectLinkParser.extractEmbeddedMediaTarget(fromHTML: jsConfigHTML, baseURL: baseURL)
        XCTAssertEqual(jsTarget, .directVideo(URL(string: "https://cdn.example.com/clip_1080p.mp4?sign=ok")!))

        // 2. Base64 atob(...) encoded video URL
        let b64 = Data("https://media.example.com/stream/secret_720p.mp4".utf8).base64EncodedString()
        let atobHTML = "<script>const src = atob('\(b64)');</script>"
        let atobTarget = DirectLinkParser.extractEmbeddedMediaTarget(fromHTML: atobHTML, baseURL: baseURL)
        XCTAssertEqual(atobTarget, .directVideo(URL(string: "https://media.example.com/stream/secret_720p.mp4")!))

        // 3. Pure HLS .m3u8 player page
        let hlsHTML = #"<script>new Hls().loadSource("https://edge.example.com/hls/live_1/index.m3u8?k=9");</script>"#
        let hlsTarget = DirectLinkParser.extractEmbeddedMediaTarget(fromHTML: hlsHTML, baseURL: baseURL)
        XCTAssertEqual(hlsTarget, .hlsStream(URL(string: "https://edge.example.com/hls/live_1/index.m3u8?k=9")!))

        // 4. Embedded iframe skipping ad iframe and choosing real player iframe as nestedPage
        let iframeHTML = #"""
        <html><body>
          <iframe src="https://googleads.g.doubleclick.net/pagead/ads"></iframe>
          <iframe src="/embed/player?id=7788"></iframe>
        </body></html>
        """#
        let iframeTarget = DirectLinkParser.extractEmbeddedMediaTarget(fromHTML: iframeHTML, baseURL: baseURL)
        XCTAssertEqual(iframeTarget, .nestedPage(URL(string: "https://videohost.example.com/embed/player?id=7788")!))

        // 5. Meta refresh redirect wrapper (to another watch page -> nestedPage; direct .mp4 -> directVideo)
        let refreshPageHTML = #"<html><head><meta http-equiv="refresh" content="0;url=https://cdn2.example.com/watch/99"></head></html>"#
        let refreshPageTarget = DirectLinkParser.extractEmbeddedMediaTarget(fromHTML: refreshPageHTML, baseURL: baseURL)
        XCTAssertEqual(refreshPageTarget, .nestedPage(URL(string: "https://cdn2.example.com/watch/99")!))

        let refreshDirectHTML = #"<html><head><meta http-equiv="refresh" content="0;url=https://cdn2.example.com/v/99.mp4"></head></html>"#
        let refreshDirectTarget = DirectLinkParser.extractEmbeddedMediaTarget(fromHTML: refreshDirectHTML, baseURL: baseURL)
        XCTAssertEqual(refreshDirectTarget, .directVideo(URL(string: "https://cdn2.example.com/v/99.mp4")!))

        // 6. Lazy data-src on <video>
        let lazyHTML = #"<video data-src="//static.example.com/clips/demo.webm" controls></video>"#
        let lazyTarget = DirectLinkParser.extractEmbeddedMediaTarget(fromHTML: lazyHTML, baseURL: baseURL)
        XCTAssertEqual(lazyTarget, .directVideo(URL(string: "https://static.example.com/clips/demo.webm")!))

        // 7. X tweet external link extraction ignores x.com self-links and keeps t.co + external video hosts
        let tweetText = "Check this out https://t.co/AbCdEf123 and https://cdn2.aceimp.com/upload/?f=sample01.mp4 via https://x.com/user/status/123"
        let external = XPostResolver.extractExternalCandidateURLs(from: tweetText)
        XCTAssertEqual(external.map(\.absoluteString), [
            "https://t.co/AbCdEf123",
            "https://cdn2.aceimp.com/upload/?f=sample01.mp4"
        ])
    }

    func testDirectLinkParserMagicByteSniffingDetectsHTMLHLSVideoAndImages() {
        XCTAssertEqual(DirectLinkParser.sniffFileKind(prefixData: Data("<!DOCTYPE html><html><body>hi</body></html>".utf8)), .html)
        XCTAssertEqual(DirectLinkParser.sniffFileKind(prefixData: Data("#EXTM3U\n#EXT-X-VERSION:3\n".utf8)), .hlsPlaylist)

        // ISO BMFF MP4 (`....ftypisom`) & QuickTime MOV (`....ftypqt  `)
        let mp4Header = Data([0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70, 0x69, 0x73, 0x6F, 0x6D])
        XCTAssertEqual(DirectLinkParser.sniffFileKind(prefixData: mp4Header), .video(fileExtension: "mp4"))

        let movHeader = Data([0x00, 0x00, 0x00, 0x14, 0x66, 0x74, 0x79, 0x70, 0x71, 0x74, 0x20, 0x20])
        XCTAssertEqual(DirectLinkParser.sniffFileKind(prefixData: movHeader), .video(fileExtension: "mov"))

        // EBML WebM & MKV
        var webmHeader = Data([0x1A, 0x45, 0xDF, 0xA3, 0x9F, 0x42, 0x82])
        webmHeader.append(Data("webm".utf8))
        XCTAssertEqual(DirectLinkParser.sniffFileKind(prefixData: webmHeader), .video(fileExtension: "webm"))

        let mkvHeader = Data([0x1A, 0x45, 0xDF, 0xA3, 0x01, 0x00, 0x00, 0x00])
        XCTAssertEqual(DirectLinkParser.sniffFileKind(prefixData: mkvHeader), .video(fileExtension: "mkv"))

        // FLV, JPEG, PNG, WebP
        XCTAssertEqual(DirectLinkParser.sniffFileKind(prefixData: Data([0x46, 0x4C, 0x56, 0x01, 0x05])), .video(fileExtension: "flv"))
        XCTAssertEqual(DirectLinkParser.sniffFileKind(prefixData: Data([0xFF, 0xD8, 0xFF, 0xE0])), .image(fileExtension: "jpg"))
        XCTAssertEqual(DirectLinkParser.sniffFileKind(prefixData: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A])), .image(fileExtension: "png"))
        let webpHeader = Data([0x52, 0x49, 0x46, 0x46, 0x24, 0x00, 0x00, 0x00, 0x57, 0x45, 0x42, 0x50])
        XCTAssertEqual(DirectLinkParser.sniffFileKind(prefixData: webpHeader), .image(fileExtension: "webp"))
    }

    func testLivePhotoStudioCreatesNativeLivePhotoPairFromVideoWithCoverFrame() async throws {
        let mp4URL = try await makeSyntheticH264MP4(named: "studio_live_input.mp4")

        let assembled = try await LivePhotoStudioService.createLivePhotoPair(
            from: mp4URL,
            startTime: 0,
            duration: 0.6,
            coverOffsetWithinClip: 0.2,
            muteAudio: true
        )
        defer {
            try? FileManager.default.removeItem(at: assembled.imageURL)
            try? FileManager.default.removeItem(at: assembled.videoURL)
        }

        XCTAssertTrue(FileManager.default.fileExists(atPath: assembled.imageURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: assembled.videoURL.path))

        let idsMatch = await LivePhotoAssembler.hasMatchingLivePhotoIdentifiers(
            imageURL: assembled.imageURL,
            videoURL: assembled.videoURL
        )
        XCTAssertTrue(idsMatch)

        let hasStillTime = await LivePhotoAssembler.hasStillImageTimeTrack(in: assembled.videoURL)
        XCTAssertTrue(hasStillTime)
    }

    func testLivePhotoStudioGeneratesValidAnimatedPaletteGIF() async throws {
        let mp4URL = try await makeSyntheticH264MP4(named: "studio_gif_input.mp4")

        let gif = try await LivePhotoStudioService.convertVideoToGIF(
            sourceVideoURL: mp4URL,
            startTime: 0,
            duration: 0.6,
            fps: 10,
            maxWidth: 240
        )
        defer { try? FileManager.default.removeItem(at: gif.fileURL) }

        XCTAssertTrue(FileManager.default.fileExists(atPath: gif.fileURL.path))
        XCTAssertGreaterThan(gif.fileSize, 64)

        let gifData = try Data(contentsOf: gif.fileURL)
        XCTAssertEqual(DirectLinkParser.sniffFileKind(prefixData: gifData), .image(fileExtension: "gif"))

        guard let source = CGImageSourceCreateWithURL(gif.fileURL as CFURL, nil) else {
            XCTFail("Expected readable GIF image source")
            return
        }
        XCTAssertGreaterThanOrEqual(CGImageSourceGetCount(source), 2)
    }

    func testDownloadDuplicateDetectorChecksHistoryAndIgnoresFailedDownloads() {
        let pastDate = Date(timeIntervalSince1970: 1_796_700_000)
        let savedRecord = DownloadHistoryRecord(
            fileName: "sample_author_1000000000000000003_01.mp4",
            downloadURL: URL(string: "https://video.twimg.com/amplify_video/1000000000000000004/vid/avc1/320x568/sampleClip1.mp4?tag=29")!,
            sourcePageURL: URL(string: "https://x.com/sample_author/status/1000000000000000003?s=20")!,
            fileSize: 2_400_000,
            destinationSummary: "相册「链接下载」",
            downloadedAt: pastDate,
            mediaItems: [
                DownloadHistoryMediaEntry(
                    fileName: "sample_author_1000000000000000003_01.mp4",
                    downloadURL: URL(string: "https://video.twimg.com/amplify_video/1000000000000000004/vid/avc1/320x568/sampleClip1.mp4?tag=29")!,
                    fileSize: 2_400_000,
                    destinationSummary: "相册「链接下载」"
                )
            ]
        )

        // 1. Same video with rotated query param (?tag=30) -> detected in history
        let dupTask = DownloadTaskItem(
            url: URL(string: "https://video.twimg.com/amplify_video/1000000000000000004/vid/avc1/320x568/sampleClip1.mp4?tag=30")!,
            sourcePageURL: URL(string: "https://x.com/sample_author/status/1000000000000000003?a=xyz&s=46")!,
            preferredFileName: "sample_author_1000000000000000003_01.mp4"
        )
        // 2. Second photo from same tweet that was NOT downloaded before -> must NOT warn!
        let newItemSamePost = DownloadTaskItem(
            url: URL(string: "https://pbs.twimg.com/media/SampleImage2.jpg?name=orig")!,
            sourcePageURL: URL(string: "https://x.com/sample_author/status/1000000000000000003?a=xyz&s=46")!,
            preferredFileName: "sample_author_1000000000000000003_02.jpg"
        )
        // 3. Previously failed URL (never added to historyRecords) -> must NOT warn!
        let previouslyFailedTask = DownloadTaskItem(
            url: URL(string: "https://cdn2.aceimp.com/upload/?f=failed999.mp4")!
        )

        let options = DownloadOptions(saveTarget: .photosAlbum)
        let hits = DownloadDuplicateDetector.detectDuplicates(
            tasks: [dupTask, newItemSamePost, previouslyFailedTask],
            historyRecords: [savedRecord],
            options: options,
            destinationFolderURL: nil,
            checkPhotosLibrary: false
        )

        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits[0].taskId, dupTask.id)
        XCTAssertEqual(hits[0].historyDownloadedAt, pastDate)
        XCTAssertNil(hits[0].destinationMatchLabel)

        let prompt = PendingDownloadDuplicatePrompt(
            allCandidateTasks: [dupTask, newItemSamePost, previouslyFailedTask],
            duplicateHits: hits,
            clearInputTo: ""
        )
        XCTAssertEqual(prompt.nonDuplicateTasks.map(\.id), [newItemSamePost.id, previouslyFailedTask.id])
        XCTAssertTrue(prompt.alertMessage.contains("疑似重复"))
    }

    func testDownloadDuplicateDetectorChecksSelectedFolderDestinationOnlyWhenTargeted() throws {
        let saveRoot = tempRoot.appendingPathComponent("DownloadSaveRoot", isDirectory: true)
        let xSub = saveRoot.appendingPathComponent("X", isDirectory: true)
        try FileManager.default.createDirectory(at: xSub, withIntermediateDirectories: true)

        try Data("mp4".utf8).write(to: xSub.appendingPathComponent("sample_author_1000000000000000003_01.mp4"))
        try Data("png".utf8).write(to: saveRoot.appendingPathComponent("sample01.png"))

        let taskInSubfolder = DownloadTaskItem(
            url: URL(string: "https://video.twimg.com/ext_tw_video/1/vid/clip.mp4")!,
            preferredFileName: "sample_author_1000000000000000003_01.mp4"
        )
        let taskStemMatch = DownloadTaskItem(
            url: URL(string: "https://cdn2.aceimp.com/upload/?f=sample01.jpg")!
        )
        let brandNewTask = DownloadTaskItem(
            url: URL(string: "https://cdn2.aceimp.com/upload/?f=brandnew888.mp4")!
        )

        // When saveTarget is .folder, both existing files (including X/ subfolder & .jpg -> .png stem match) are flagged even with empty history!
        let folderOptions = DownloadOptions(saveTarget: .folder, organizeByPlatformSubfolder: true)
        let folderHits = DownloadDuplicateDetector.detectDuplicates(
            tasks: [taskInSubfolder, taskStemMatch, brandNewTask],
            historyRecords: [],
            options: folderOptions,
            destinationFolderURL: saveRoot,
            requireFolderSecurityScope: false,
            checkPhotosLibrary: false
        )
        XCTAssertEqual(folderHits.count, 2)
        XCTAssertTrue(folderHits[0].destinationMatchLabel?.contains("DownloadSaveRoot/X") == true)
        XCTAssertTrue(folderHits[1].destinationMatchLabel?.contains("sample01.png") == true)

        // When saveTarget is .photosAlbum, folder is NOT checked.
        let photosOptions = DownloadOptions(saveTarget: .photosAlbum)
        let photosHits = DownloadDuplicateDetector.detectDuplicates(
            tasks: [taskInSubfolder, taskStemMatch, brandNewTask],
            historyRecords: [],
            options: photosOptions,
            destinationFolderURL: saveRoot,
            requireFolderSecurityScope: false,
            checkPhotosLibrary: false
        )
        XCTAssertTrue(photosHits.isEmpty)
    }

    func testFakeVideoLinkDetectorFlagsCloakersSpoofsAndProtectsLegitimateHosts() {
        // Known fake-MP4 cloaker (real-world ViralShortLink sample)
        let videyRest = FakeVideoLinkDetector.assessURL(URL(string: "https://videy.rest/sample1.mp4")!)
        XCTAssertTrue(videyRest.isHighConfidenceFake)

        // Brand-spoofing look-alike on spam TLD
        let spoofed = FakeVideoLinkDetector.assessURL(URL(string: "https://videy-cdn.cfd/abc123.mp4")!)
        XCTAssertTrue(spoofed.isHighConfidenceFake)

        // Dangerous iOS mobileconfig disguised as media
        let profileLure = FakeVideoLinkDetector.assessURL(URL(string: "https://evil.example.com/player.mobileconfig")!)
        XCTAssertTrue(profileLure.isHighConfidenceFake)

        // Short random .mp4 on spam TLD -> suspicious warning
        let suspiciousShort = FakeVideoLinkDetector.assessURL(URL(string: "https://randomclip.sbs/aB9x2K.mp4")!)
        XCTAssertTrue(suspiciousShort.isFlagged)

        // Legitimate hosts must remain completely safe!
        XCTAssertFalse(FakeVideoLinkDetector.assessURL(URL(string: "https://videy.co/v/?id=abc123")!).isFlagged)
        XCTAssertFalse(FakeVideoLinkDetector.assessURL(URL(string: "https://cdn.videy.co/abc123.mp4")!).isFlagged)
        XCTAssertFalse(FakeVideoLinkDetector.assessURL(URL(string: "https://cdn2.aceimp.com/upload/?f=sample01.mp4")!).isFlagged)
        XCTAssertFalse(FakeVideoLinkDetector.assessURL(URL(string: "https://video.twimg.com/amplify_video/1/vid/clip.mp4")!).isFlagged)
    }

    func testFakeVideoLinkDetectorRuntimeCatchesPhishingLoginAndAdRedirectTraps() {
        let origFake = URL(string: "https://unknown-new-domain.net/clip123.mp4")!

        // 1. Unknown domain redirecting .mp4 to PropellerAds/Monetag `/4/<digits>` + history hijack + google decoy
        let adRedirectURL = URL(string: "https://brandnew-ad-host.com/4/12345678")!
        let adHTML = #"""
        <!doctype html><html><head><title>Redirect</title></head><body><script>
        window.history.pushState(null, document.title, "/partitial/5117867");
        navigator.sendBeacon("https:\/\/my.rtmark.net/img.gif?f=merge");
        window.location.href = "https:\/\/www.google.com\/";
        </script></body></html>
        """#
        let adCheck = FakeVideoLinkDetector.assessRuntimeResponse(
            originalURL: origFake,
            finalURL: adRedirectURL,
            mimeType: "text/html",
            htmlSample: adHTML
        )
        XCTAssertTrue(adCheck.isHighConfidenceFake)

        // 2. Credential phishing login page hidden behind a `.mp4` URL
        let phishHTML = #"<html><body><form><input type="email"><input type="password" name="pw"></form></body></html>"#
        let phishCheck = FakeVideoLinkDetector.assessRuntimeResponse(
            originalURL: origFake,
            finalURL: URL(string: "https://fake-login-check.org/auth")!,
            mimeType: "text/html",
            htmlSample: phishHTML
        )
        XCTAssertTrue(phishCheck.isHighConfidenceFake)
        XCTAssertTrue(phishCheck.reason?.contains("密码") == true)

        // 3. Legitimate HTML video wrapper (`cdn2.aceimp.com`) must NOT be flagged!
        let aceimpURL = URL(string: "https://cdn2.aceimp.com/upload/?f=sample01.mp4")!
        let aceimpHTML = #"<html><body><video controls><source src="../raw/?f=sample01.mp4" type="video/mp4"></video></body></html>"#
        let legitCheck = FakeVideoLinkDetector.assessRuntimeResponse(
            originalURL: aceimpURL,
            finalURL: aceimpURL,
            mimeType: "text/html",
            htmlSample: aceimpHTML
        )
        XCTAssertFalse(legitCheck.isFlagged)
    }

    func testDownloadQueueSchedulerDynamicEnqueueConcurrencyPriorityAndCancellation() {
        var scheduler = DownloadQueueScheduler()
        let t1 = UUID()
        let t2 = UUID()
        let t3 = UUID()
        let t4 = UUID()
        let t5 = UUID()

        // Initial batch of 3 with concurrency 2: t1 & t2 start, t3 queues at #1.
        scheduler.enqueue([t1, t2, t3])
        let firstWave = scheduler.dequeueNextBatch(maxConcurrent: 2)
        XCTAssertEqual(firstWave, [t1, t2])
        XCTAssertEqual(scheduler.activeCount, 2)
        XCTAssertEqual(scheduler.queuedCount, 1)
        XCTAssertEqual(scheduler.queuePosition(of: t3), 1)

        // Dynamically enqueue t4 & t5 (plus duplicate t2/t3 which must be ignored) while t1 & t2 are active.
        scheduler.enqueue([t2, t3, t4, t5])
        XCTAssertEqual(scheduler.pendingIds, [t3, t4, t5])
        XCTAssertEqual(scheduler.queuePosition(of: t5), 3)

        // Priority bump t5 to front of pending queue.
        XCTAssertTrue(scheduler.moveToFront(t5))
        XCTAssertEqual(scheduler.pendingIds, [t5, t3, t4])
        XCTAssertEqual(scheduler.queuePosition(of: t5), 1)
        XCTAssertFalse(scheduler.moveToFront(t5))

        // Remove queued t3 without disturbing active t1/t2.
        XCTAssertTrue(scheduler.removeQueued(t3))
        XCTAssertEqual(scheduler.pendingIds, [t5, t4])
        XCTAssertEqual(scheduler.activeCount, 2)

        // Single active task t1 finishes -> t5 immediately promoted.
        scheduler.markFinished(t1)
        let secondWave = scheduler.dequeueNextBatch(maxConcurrent: 2)
        XCTAssertEqual(secondWave, [t5])
        XCTAssertEqual(scheduler.activeCount, 2)
        XCTAssertEqual(scheduler.pendingIds, [t4])

        // Increasing concurrency mid-run from 2 -> 3 immediately starts t4.
        let thirdWave = scheduler.dequeueNextBatch(maxConcurrent: 3)
        XCTAssertEqual(thirdWave, [t4])
        XCTAssertEqual(scheduler.activeCount, 3)
        XCTAssertEqual(scheduler.queuedCount, 0)

        // Enqueue another item and stop all pending cleanly.
        let t6 = UUID()
        scheduler.enqueue([t6])
        let drained = scheduler.clearPending()
        XCTAssertEqual(drained, [t6])
        XCTAssertEqual(scheduler.queuedCount, 0)

        scheduler.markFinished(t2)
        scheduler.markFinished(t5)
        scheduler.markFinished(t4)
        XCTAssertFalse(scheduler.hasWork)
    }

    func testDownloadOptionsConcurrencyClampingAndBackwardCompatibleDecode() throws {
        // Legacy persisted JSON without maxConcurrentDownloads should default to 2.
        let legacyJSON = #"{"saveTarget":"photosAlbum","targetAlbumName":"链接下载"}"#.data(using: .utf8)!
        let decodedLegacy = try JSONDecoder().decode(DownloadOptions.self, from: legacyJSON)
        XCTAssertEqual(decodedLegacy.maxConcurrentDownloads, 2)

        // Out-of-range values clamp cleanly into 1...3.
        let tooLow = DownloadOptions(maxConcurrentDownloads: 0)
        let tooHigh = DownloadOptions(maxConcurrentDownloads: 99)
        XCTAssertEqual(tooLow.maxConcurrentDownloads, 1)
        XCTAssertEqual(tooHigh.maxConcurrentDownloads, 3)
    }

    func testDownloadDuplicateDetectorFlagsActiveOrQueuedTasks() {
        let activeDownloading = DownloadTaskItem(
            url: URL(string: "https://cdn2.aceimp.com/upload/?f=queue_active.mp4")!,
            status: .downloading(fraction: 0.4, bytesWritten: 400, expectedBytes: 1000, bytesPerSecond: 100)
        )
        let waitingQueued = DownloadTaskItem(
            url: URL(string: "https://cdn2.aceimp.com/upload/?f=queue_waiting.mp4")!,
            status: .queued
        )
        let failedTask = DownloadTaskItem(
            url: URL(string: "https://cdn2.aceimp.com/upload/?f=queue_failed.mp4")!,
            status: .failed(reason: "network timeout")
        )

        let dupOfActive = DownloadTaskItem(url: URL(string: "https://cdn2.aceimp.com/upload/?f=queue_active.mp4")!)
        let dupOfQueued = DownloadTaskItem(url: URL(string: "https://cdn2.aceimp.com/upload/?f=queue_waiting.mp4")!)
        let retryOfFailed = DownloadTaskItem(url: URL(string: "https://cdn2.aceimp.com/upload/?f=queue_failed.mp4")!)
        let freshTask = DownloadTaskItem(url: URL(string: "https://cdn2.aceimp.com/upload/?f=queue_fresh.mp4")!)

        let hits = DownloadDuplicateDetector.detectDuplicates(
            tasks: [dupOfActive, dupOfQueued, retryOfFailed, freshTask],
            historyRecords: [],
            options: DownloadOptions(saveTarget: .photosAlbum),
            destinationFolderURL: nil,
            activeOrQueuedTasks: [activeDownloading, waitingQueued, failedTask],
            requireFolderSecurityScope: false,
            checkPhotosLibrary: false
        )

        XCTAssertEqual(hits.count, 2)
        XCTAssertEqual(Set(hits.map(\.taskId)), Set([dupOfActive.id, dupOfQueued.id]))
        XCTAssertTrue(hits.allSatisfy { $0.isAlreadyInQueue && $0.reasonSummary.contains("当前下载队列") })
    }

    @MainActor
    func testBackgroundCoordinatorDoesNotCancelKeepAliveSessionOn30sExpirationAndRefCountsMultiTab() {
        let coordinator = BackgroundKeepAliveCoordinator(enableSystemIntegration: false)
        let downloadManager = BackgroundExecutionManager(coordinator: coordinator)
        let folderSyncManager = BackgroundExecutionManager(coordinator: coordinator)
        let standardManager = BackgroundExecutionManager(coordinator: coordinator)

        var downloadExpiredCount = 0
        var folderExpiredCount = 0
        var standardExpiredCount = 0

        downloadManager.beginExportSession(experimentalKeepAlive: true) {
            downloadExpiredCount += 1
        }
        folderSyncManager.beginExportSession(experimentalKeepAlive: true) {
            folderExpiredCount += 1
        }
        standardManager.beginExportSession(experimentalKeepAlive: false) {
            standardExpiredCount += 1
        }

        XCTAssertTrue(coordinator.isKeepAliveAudioActive)
        XCTAssertEqual(coordinator.activeSessionCount, 3)

        // When iOS's 30s beginBackgroundTask expires while keep-alive audio IS active:
        // ONLY the non-keep-alive session cancels; download & folder transfer keep running!
        coordinator.handleBackgroundTaskExpired(simulatedAudioStillActive: true)
        XCTAssertEqual(downloadExpiredCount, 0)
        XCTAssertEqual(folderExpiredCount, 0)
        XCTAssertEqual(standardExpiredCount, 1)

        // Ending download tab must NOT tear down keep-alive while folder transfer is still active!
        standardManager.endExportSession()
        downloadManager.endExportSession()
        XCTAssertTrue(coordinator.isKeepAliveAudioActive)
        XCTAssertEqual(coordinator.activeSessionCount, 1)

        // If audio genuinely fails and cannot recover, folder sync safely receives expiration callback.
        coordinator.handleBackgroundTaskExpired(simulatedAudioStillActive: false)
        XCTAssertEqual(folderExpiredCount, 1)

        // Ending the last session completely tears down keep-alive.
        folderSyncManager.endExportSession()
        XCTAssertFalse(coordinator.isKeepAliveAudioActive)
        XCTAssertEqual(coordinator.activeSessionCount, 0)
    }

    func testAppPreferencesStoreMigratesLegacyBackgroundKeepAliveDefaultOnceAndRespectsManualDisable() throws {
        let suiteName = "com.local.phototofolder.tests.bgMigration.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Simulate legacy v3.5 persisted options with experimentalBackgroundKeepAlive == false.
        let legacyDownload = DownloadOptions(experimentalBackgroundKeepAlive: false)
        let legacyImport = ImportOptions(experimentalBackgroundKeepAlive: false)
        let legacyExport = ExportOptions(experimentalBackgroundKeepAlive: false)
        defaults.set(try JSONEncoder().encode(legacyDownload), forKey: "com.local.phototofolder.downloadOptions.v1")
        defaults.set(try JSONEncoder().encode(legacyImport), forKey: "com.local.phototofolder.importOptions.v1")
        defaults.set(try JSONEncoder().encode(legacyExport), forKey: "com.local.phototofolder.exportOptions.v1")

        // First initialization after upgrade migrates all three to true.
        let store1 = AppPreferencesStore(defaults: defaults)
        XCTAssertTrue(store1.loadDownloadOptions().experimentalBackgroundKeepAlive)
        XCTAssertTrue(store1.loadImportOptions().experimentalBackgroundKeepAlive)
        XCTAssertTrue(store1.loadOptions().experimentalBackgroundKeepAlive)

        // If user later turns it off manually, subsequent launches respect false.
        var manualOff = store1.loadDownloadOptions()
        manualOff.experimentalBackgroundKeepAlive = false
        store1.saveDownloadOptions(manualOff)

        let store2 = AppPreferencesStore(defaults: defaults)
        XCTAssertFalse(store2.loadDownloadOptions().experimentalBackgroundKeepAlive)
    }

    func testLocalNotificationPayloadBuildsRichMediaBoxSummary() {
        let single = LocalNotificationService.buildDirectDownloadNotificationPayload(
            succeeded: 1,
            failed: 0,
            latestFileName: "clip_01.mp4",
            latestDestination: "文件夹「媒体下载/X」"
        )
        XCTAssertEqual(single.title, "媒体已下载完成")
        XCTAssertEqual(single.subtitle, "媒体魔盒 · 链接快下")
        XCTAssertTrue(single.body.contains("clip_01.mp4"))
        XCTAssertTrue(single.body.contains("文件夹「媒体下载/X」"))
        XCTAssertEqual(single.threadIdentifier, "mediabox.download")

        let partial = LocalNotificationService.buildDirectDownloadNotificationPayload(
            succeeded: 3,
            failed: 1,
            latestFileName: "clip_03.mp4",
            latestDestination: "相册「链接下载」"
        )
        XCTAssertEqual(partial.title, "下载完成（成功 3 · 失败 1）")
        XCTAssertTrue(partial.body.contains("相册「链接下载」"))
    }

    func testFolderVideoLibraryScansNestedAndExtendedVideosAndIgnoresPhotos() throws {
        let root = tempRoot.appendingPathComponent("VideoRoot", isDirectory: true)
        let season1 = root.appendingPathComponent("Season 1", isDirectory: true)
        try FileManager.default.createDirectory(at: season1, withIntermediateDirectories: true)

        try Data("mp4".utf8).write(to: root.appendingPathComponent("intro.mp4"))
        try Data("mkv".utf8).write(to: season1.appendingPathComponent("ep10.mkv"))
        try Data("avi".utf8).write(to: season1.appendingPathComponent("ep2.avi"))
        try Data("jpg".utf8).write(to: season1.appendingPathComponent("poster.jpg"))
        try Data("hidden".utf8).write(to: root.appendingPathComponent(".DS_Store.mp4"))
        try Data().write(to: root.appendingPathComponent("broken_empty.mp4"))

        // Recursive scan picks all 3 videos sorted naturally (ep2 before ep10, intro first or subfolder order).
        let recursive = FolderVideoLibraryService.scanVideos(in: root, includeSubfolders: true, sortMode: .nameAscending)
        XCTAssertEqual(recursive.count, 3)
        XCTAssertEqual(recursive.map(\.relativePath), ["intro.mp4", "Season 1/ep2.avi", "Season 1/ep10.mkv"])
        XCTAssertFalse(recursive[0].isExtendedFormat)
        XCTAssertTrue(recursive[1].isExtendedFormat)
        XCTAssertTrue(recursive[2].isExtendedFormat)
        XCTAssertEqual(recursive[1].subfolderName, "Season 1")

        // Non-recursive scan only returns root-level intro.mp4.
        let flatOnly = FolderVideoLibraryService.scanVideos(in: root, includeSubfolders: false, sortMode: .nameAscending)
        XCTAssertEqual(flatOnly.map(\.fileName), ["intro.mp4"])
    }

    func testFolderVideoLibrarySortsByDateAndSizeAndFormatsDuration() throws {
        let root = tempRoot.appendingPathComponent("SortRoot", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let smallOld = root.appendingPathComponent("a_small.mp4")
        let largeNew = root.appendingPathComponent("b_large.mp4")
        try Data(repeating: 0x11, count: 100).write(to: smallOld)
        try Data(repeating: 0x22, count: 500).write(to: largeNew)

        let oldDate = Date(timeIntervalSince1970: 1_700_000_000)
        let newDate = Date(timeIntervalSince1970: 1_700_000_500)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: smallOld.path)
        try FileManager.default.setAttributes([.modificationDate: newDate], ofItemAtPath: largeNew.path)

        let byDate = FolderVideoLibraryService.scanVideos(in: root, sortMode: .dateDescending)
        XCTAssertEqual(byDate.map(\.fileName), ["b_large.mp4", "a_small.mp4"])

        let bySize = FolderVideoLibraryService.scanVideos(in: root, sortMode: .sizeDescending)
        XCTAssertEqual(bySize.map(\.fileName), ["b_large.mp4", "a_small.mp4"])

        XCTAssertEqual(FolderVideoLibraryService.formatDuration(65), "1:05")
        XCTAssertEqual(FolderVideoLibraryService.formatDuration(3661), "1:01:01")
    }

    func testVideoPlaybackProgressStoreRetainsPercentageCompletedAndLegacyCompatibility() throws {
        let suiteName = "PhotoToFolderTests.PlaybackProgress.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = VideoPlaybackProgressStore(
            defaults: defaults,
            fileURL: tempRoot.appendingPathComponent("progress/store-test.json")
        )
        let item = FolderVideoItem(
            id: "folderA::Season 1/ep1.mkv",
            folderId: "folderA",
            rootFolderURL: tempRoot,
            fileURL: tempRoot.appendingPathComponent("ep1.mkv"),
            fileName: "ep1.mkv",
            relativePath: "Season 1/ep1.mkv",
            subfolderName: "Season 1",
            fileSize: 12_345_678,
            modificationDate: nil,
            isExtendedFormat: true
        )

        // Short position (< 3s) does not create or overwrite saved progress.
        store.savePosition(for: item, positionSeconds: 1.5, durationSeconds: 600)
        XCTAssertNil(store.position(for: item))

        // Mid-playback position saves percentage (`已看 42%`).
        store.savePosition(for: item, positionSeconds: 252, durationSeconds: 600)
        let mid = store.position(for: item)
        XCTAssertEqual(mid?.positionSeconds, 252)
        XCTAssertEqual(mid?.isCompleted, false)
        XCTAssertEqual(mid?.percentWatched, 42)
        XCTAssertEqual(mid?.shortProgressLabel, "已看 42%")

        // Accidental <3s open later must NOT wipe out the 42% progress!
        store.savePosition(for: item, positionSeconds: 0.8, durationSeconds: 600)
        XCTAssertEqual(store.position(for: item)?.percentWatched, 42)

        // Near-end (>= 96% or within 5s) retains completion marker (`已看完`).
        store.savePosition(for: item, positionSeconds: 590, durationSeconds: 600)
        let completed = store.position(for: item)
        XCTAssertEqual(completed?.isCompleted, true)
        XCTAssertEqual(completed?.percentWatched, 100)
        XCTAssertEqual(completed?.shortProgressLabel, "已看完")

        // Explicit clear removes progress.
        store.clearPosition(for: item)
        XCTAssertNil(store.position(for: item))

        // Legacy JSON without `isCompleted` decodes cleanly.
        let legacyJSON = #"{"positionSeconds":120,"durationSeconds":300,"updatedAt":0}"#.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(VideoPlaybackPositionRecord.self, from: legacyJSON)
        XCTAssertFalse(decoded.isCompleted)
        XCTAssertEqual(decoded.percentWatched, 40)
    }

    @MainActor
    func testFolderVideoPlayerViewModelFiltersFoldersSubfoldersContinueWatchingAndSearch() throws {
        let rootA = tempRoot.appendingPathComponent("LibraryA", isDirectory: true)
        let rootB = tempRoot.appendingPathComponent("LibraryB", isDirectory: true)
        let dirA = rootA.appendingPathComponent("DirA", isDirectory: true)
        let dirB = rootB.appendingPathComponent("DirB", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)

        try Data("a".utf8).write(to: dirA.appendingPathComponent("movie_alpha.mp4"))
        try Data("b".utf8).write(to: dirB.appendingPathComponent("movie_beta.mkv"))

        let suiteName = "PhotoToFolderTests.VM.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let progressFile = tempRoot.appendingPathComponent("progress/vm-progress.json")
        let vm = FolderVideoPlayerViewModel(
            folderStore: VideoLibraryFolderStore(defaults: defaults, storageKey: "test.folders", legacyArrayKey: "test.v1", legacySingleKey: "test.bm"),
            progressStore: VideoPlaybackProgressStore(defaults: defaults, storageKey: "test.prog", fileURL: progressFile)
        )
        let itemsA = FolderVideoLibraryService.scanVideos(in: rootA, folderId: "A", includeSubfolders: true, sortMode: .nameAscending)
        let itemsB = FolderVideoLibraryService.scanVideos(in: rootB, folderId: "B", includeSubfolders: true, sortMode: .nameAscending)
        vm.videos = itemsA + itemsB

        // At folder A root -> shows ONLY DirA child directory and 0 direct videos
        vm.enterFolder("A")
        let rootAListing = vm.currentLevelListing
        XCTAssertEqual(rootAListing.subdirectories.map(\.name), ["DirA"])
        XCTAssertEqual(rootAListing.subdirectories[0].videoCount, 1)
        XCTAssertTrue(rootAListing.directVideos.isEmpty)

        // Drill into DirA -> shows movie_alpha.mp4 directly and 0 deeper subdirectories
        vm.enterSubdirectory(rootAListing.subdirectories[0])
        XCTAssertEqual(vm.currentSubpath, "DirA")
        XCTAssertEqual(vm.currentLevelListing.directVideos.map(\.fileName), ["movie_alpha.mp4"])

        // Navigate up returns to folder A root, then root library
        vm.navigateUp()
        XCTAssertEqual(vm.currentSubpath, "")
        XCTAssertEqual(vm.selectedFolderId, "A")
        vm.navigateUp()
        XCTAssertNil(vm.selectedFolderId)

        // Search across entire library finds movie_beta.mkv
        vm.searchText = "beta"
        XCTAssertEqual(vm.searchResults.map(\.fileName), ["movie_beta.mkv"])

        // Continue Watching selects most recently watched incomplete video
        vm.searchText = ""
        vm.savePlaybackPosition(for: itemsA[0], positionSeconds: 90, durationSeconds: 300)
        XCTAssertEqual(vm.continueWatchingEntry?.item.fileName, "movie_alpha.mp4")
        XCTAssertEqual(vm.continueWatchingEntry?.record.shortProgressLabel, "已看 30%")
    }

    func testFolderVideoLibraryHierarchicalDrillDownAndSiblingPlaylistIsolation() throws {
        let root = tempRoot.appendingPathComponent("AnimeRoot", isDirectory: true)
        let seriesA = root.appendingPathComponent("番剧A/Season 1", isDirectory: true)
        let seriesB = root.appendingPathComponent("番剧B", isDirectory: true)
        try FileManager.default.createDirectory(at: seriesA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: seriesB, withIntermediateDirectories: true)

        try Data("root".utf8).write(to: root.appendingPathComponent("pv.mp4"))
        try Data("a1".utf8).write(to: seriesA.appendingPathComponent("ep1.mp4"))
        try Data("a2".utf8).write(to: seriesA.appendingPathComponent("ep2.mp4"))
        try Data("b1".utf8).write(to: seriesB.appendingPathComponent("ep1.mp4"))

        let all = FolderVideoLibraryService.scanVideos(in: root, folderId: "anime", includeSubfolders: true)
        XCTAssertEqual(all.count, 4)

        // Level 0 (root): ONLY immediate folders ("番剧A", "番剧B") and direct video ("pv.mp4")
        let level0 = FolderVideoLibraryService.directoryListing(from: all, folderId: "anime", currentSubpath: "")
        XCTAssertEqual(level0.subdirectories.map(\.name), ["番剧A", "番剧B"])
        XCTAssertEqual(level0.subdirectories[0].videoCount, 2)
        XCTAssertEqual(level0.subdirectories[0].directSubfolderCount, 1)
        XCTAssertEqual(level0.directVideos.map(\.fileName), ["pv.mp4"])

        // Level 1 ("番剧A"): ONLY "Season 1" child folder, NO videos from Season 1 or 番剧B
        let level1 = FolderVideoLibraryService.directoryListing(from: all, folderId: "anime", currentSubpath: "番剧A")
        XCTAssertEqual(level1.subdirectories.map(\.name), ["Season 1"])
        XCTAssertTrue(level1.directVideos.isEmpty)

        // Level 2 ("番剧A/Season 1"): ONLY ep1.mp4 & ep2.mp4
        let level2 = FolderVideoLibraryService.directoryListing(from: all, folderId: "anime", currentSubpath: "番剧A/Season 1")
        XCTAssertTrue(level2.subdirectories.isEmpty)
        XCTAssertEqual(level2.directVideos.map(\.fileName), ["ep1.mp4", "ep2.mp4"])

        // Sibling playlist for 番剧A/Season 1/ep1.mp4 must NOT include 番剧B/ep1.mp4 or pv.mp4!
        let playlist = FolderVideoLibraryService.siblingPlaylist(for: level2.directVideos[0], in: all)
        XCTAssertEqual(playlist.map(\.relativePath), ["番剧A/Season 1/ep1.mp4", "番剧A/Season 1/ep2.mp4"])
    }

    func testVideoPlaybackProgressSurvivesFolderRemovalReAddAndStoreRestart() throws {
        let suiteName = "PhotoToFolderTests.ProgressPersist.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let jsonFile = tempRoot.appendingPathComponent("AppSupport/video-progress.json")
        let root = tempRoot.appendingPathComponent("番剧", isDirectory: true)
        let sub = root.appendingPathComponent("某部番剧", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try Data(repeating: 0x33, count: 4096).write(to: sub.appendingPathComponent("第四集.mp4"))

        // 1. Watch to 27% inside parent folder `番剧`
        let store1 = VideoPlaybackProgressStore(defaults: defaults, storageKey: "persist.prog", fileURL: jsonFile)
        let scanned1 = FolderVideoLibraryService.scanVideos(in: root, folderId: "run1")
        XCTAssertEqual(scanned1.count, 1)
        store1.savePosition(for: scanned1[0], positionSeconds: 270, durationSeconds: 1000)

        // 2. Simulate removing folder, clearing UserDefaults cache, restarting store, and re-adding either `番剧` OR child `某部番剧` directly!
        defaults.removeObject(forKey: "persist.prog")
        let store2 = VideoPlaybackProgressStore(defaults: defaults, storageKey: "persist.prog", fileURL: jsonFile)
        let rescannedRoot = FolderVideoLibraryService.scanVideos(in: root, folderId: "run2")
        let rescannedChild = FolderVideoLibraryService.scanVideos(in: sub, folderId: "run3")

        XCTAssertEqual(store2.position(for: rescannedRoot[0])?.percentWatched, 27)
        XCTAssertEqual(store2.position(for: rescannedChild[0])?.percentWatched, 27)
        XCTAssertEqual(store2.position(for: rescannedChild[0])?.shortProgressLabel, "已看 27%")
    }

    func testFolderVideoLibrarySortsChineseEpisodeAndSeasonNumeralsNaturally() throws {
        XCTAssertEqual(FolderVideoLibraryService.parseChineseNumber("一"), 1)
        XCTAssertEqual(FolderVideoLibraryService.parseChineseNumber("二"), 2)
        XCTAssertEqual(FolderVideoLibraryService.parseChineseNumber("十"), 10)
        XCTAssertEqual(FolderVideoLibraryService.parseChineseNumber("十一"), 11)
        XCTAssertEqual(FolderVideoLibraryService.parseChineseNumber("二十四"), 24)
        XCTAssertEqual(FolderVideoLibraryService.parseChineseNumber("一百零五"), 105)

        let shuffledEpisodes = [
            "第二集.mp4",
            "第十集.mp4",
            "第一集.mp4",
            "第十一集.mp4",
            "第四集.mp4",
            "第三集.mp4",
            "第二十集.mp4"
        ]
        let sortedEpisodes = shuffledEpisodes.sorted {
            FolderVideoLibraryService.compareNaturalWithChineseNumerals($0, $1)
        }
        XCTAssertEqual(sortedEpisodes, [
            "第一集.mp4",
            "第二集.mp4",
            "第三集.mp4",
            "第四集.mp4",
            "第十集.mp4",
            "第十一集.mp4",
            "第二十集.mp4"
        ])

        let shuffledParts = ["番剧（下）.mp4", "番剧（上）.mp4", "番剧（中）.mp4"]
        let sortedParts = shuffledParts.sorted {
            FolderVideoLibraryService.compareNaturalWithChineseNumerals($0, $1)
        }
        XCTAssertEqual(sortedParts, ["番剧（上）.mp4", "番剧（中）.mp4", "番剧（下）.mp4"])
    }

    func testFullscreenUsesDisplayedVideoSizeAndWaitsForUnknownSize() {
        let landscape = FolderVideoFeedPagingMath.prefersLandscape
        XCTAssertEqual(landscape(CGSize(width: 1920, height: 1080)), true)
        XCTAssertEqual(landscape(CGSize(width: 1080, height: 1920)), false)
        XCTAssertEqual(landscape(CGSize(width: 1080, height: 1080)), false)
        XCTAssertNil(landscape(.zero))
        XCTAssertNil(landscape(CGSize(width: CGFloat.nan, height: 720)))
        XCTAssertNil(landscape(CGSize(width: 1080, height: CGFloat.infinity)))
    }

    func testPlaybackBackgroundProgressSurvivesFastSwipesAndClear() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let file = tempRoot.appendingPathComponent("progress-async.json")
        let store = VideoPlaybackProgressStore(defaults: defaults, fileURL: file, backgroundWrites: true)
        let item = FolderVideoItem(id: "episode", folderId: "folder", rootFolderURL: tempRoot,
            fileURL: tempRoot.appendingPathComponent("video.mp4"), fileName: "video.mp4",
            relativePath: "video.mp4", subfolderName: nil, fileSize: 100, modificationDate: nil,
            isExtendedFormat: false)
        for second in 10...30 {
            store.savePosition(for: item, positionSeconds: Double(second), durationSeconds: 120)
            XCTAssertEqual(store.position(for: item)?.positionSeconds, Double(second))
        }
        store.flushPendingWrites()
        XCTAssertEqual(VideoPlaybackProgressStore(defaults: defaults, fileURL: file).position(for: item)?.positionSeconds, 30)
        store.markCompleted(for: item, durationSeconds: 120)
        store.clearPosition(for: item)
        store.flushPendingWrites()
        XCTAssertNil(VideoPlaybackProgressStore(defaults: defaults, fileURL: file).position(for: item))
    }

    func testFolderVideoFeedPagingMathCalculatesSettledPageAndPrefetchWindow() {
        // Rounding and clamping across page boundaries
        XCTAssertEqual(FolderVideoFeedPagingMath.settledPage(contentOffsetY: -60, pageHeight: 800, pageCount: 5), 0)
        XCTAssertEqual(FolderVideoFeedPagingMath.settledPage(contentOffsetY: 390, pageHeight: 800, pageCount: 5), 0)
        XCTAssertEqual(FolderVideoFeedPagingMath.settledPage(contentOffsetY: 410, pageHeight: 800, pageCount: 5), 1)
        XCTAssertEqual(FolderVideoFeedPagingMath.settledPage(contentOffsetY: 1620, pageHeight: 800, pageCount: 5), 2)
        XCTAssertEqual(FolderVideoFeedPagingMath.settledPage(contentOffsetY: 5000, pageHeight: 800, pageCount: 5), 4)
        XCTAssertEqual(FolderVideoFeedPagingMath.settledPage(contentOffsetY: 100, pageHeight: 0, pageCount: 5), 0)
        XCTAssertEqual(FolderVideoFeedPagingMath.settledPage(contentOffsetY: 100, pageHeight: 800, pageCount: 0), 0)

        // Neighbor prefetch window around current index
        XCTAssertEqual(FolderVideoFeedPagingMath.prefetchIndices(around: 0, pageCount: 5), [0, 1, 2])
        XCTAssertEqual(FolderVideoFeedPagingMath.prefetchIndices(around: 2, pageCount: 5), [1, 2, 3, 4])
        XCTAssertEqual(FolderVideoFeedPagingMath.prefetchIndices(around: 4, pageCount: 5), [3, 4])
        XCTAssertEqual(FolderVideoFeedPagingMath.prefetchIndices(around: 0, pageCount: 1), [0])
        XCTAssertEqual(FolderVideoFeedPagingMath.prefetchIndices(around: 0, pageCount: 0), [])

        // 3-player warm slot ring window (Prev / Current / Next)
        XCTAssertEqual(FolderVideoFeedPagingMath.warmSlotWindow(around: 0, pageCount: 5), [0, 1])
        XCTAssertEqual(FolderVideoFeedPagingMath.warmSlotWindow(around: 2, pageCount: 5), [1, 2, 3])
        XCTAssertEqual(FolderVideoFeedPagingMath.warmSlotWindow(around: 4, pageCount: 5), [3, 4])
        XCTAssertEqual(FolderVideoFeedPagingMath.warmSlotWindow(around: 0, pageCount: 1), [0])
        XCTAssertEqual(FolderVideoFeedPagingMath.warmSlotWindow(around: 0, pageCount: 0), [])
    }

    func testVideoTranscoderPreviewCacheSizeAndClear() throws {
        VideoTranscoderService.clearPreviewCache()
        XCTAssertEqual(VideoTranscoderService.previewCacheSizeBytes(), 0)

        let cacheDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PhotoToFolderPreviewCache", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let dummy = cacheDir.appendingPathComponent("sample_cached_preview.mp4")
        try Data(repeating: 0x5A, count: 2048).write(to: dummy)

        XCTAssertGreaterThanOrEqual(VideoTranscoderService.previewCacheSizeBytes(), 2048)
        VideoTranscoderService.clearPreviewCache()
        XCTAssertEqual(VideoTranscoderService.previewCacheSizeBytes(), 0)
    }

    func testLivePhotoCompanionMapAndSingleSelectionReminderDetectsMissingHalfAndMerges() {
        let still = ScannedMediaFile(
            fileURL: tempRoot.appendingPathComponent("trip/IMG_001.HEIC"),
            relativePath: "trip/IMG_001.HEIC",
            subfolderName: "trip",
            isVideo: false,
            fileSize: 2_400_000,
            modificationDate: nil
        )
        let mov = ScannedMediaFile(
            fileURL: tempRoot.appendingPathComponent("trip/IMG_001.MOV"),
            relativePath: "trip/IMG_001.MOV",
            subfolderName: "trip",
            isVideo: true,
            fileSize: 3_600_000,
            modificationDate: nil
        )
        let otherFolderMov = ScannedMediaFile(
            fileURL: tempRoot.appendingPathComponent("other/IMG_001.MOV"),
            relativePath: "other/IMG_001.MOV",
            subfolderName: "other",
            isVideo: true,
            fileSize: 3_600_000,
            modificationDate: nil
        )
        let bigVideoPhoto = ScannedMediaFile(
            fileURL: tempRoot.appendingPathComponent("trip/BIG_002.JPG"),
            relativePath: "trip/BIG_002.JPG",
            subfolderName: "trip",
            isVideo: false,
            fileSize: 1_500_000,
            modificationDate: nil
        )
        let bigVideo = ScannedMediaFile(
            fileURL: tempRoot.appendingPathComponent("trip/BIG_002.MP4"),
            relativePath: "trip/BIG_002.MP4",
            subfolderName: "trip",
            isVideo: true,
            fileSize: 55 * 1024 * 1024,
            modificationDate: nil
        )

        let all = [still, mov, otherFolderMov, bigVideoPhoto, bigVideo]
        let map = PhotoImportService.buildLivePhotoCompanionMap(from: all, visibleFiles: all)
        XCTAssertEqual(map[still.id]?.id, mov.id)
        XCTAssertEqual(map[mov.id]?.id, still.id)
        XCTAssertNil(map[otherFolderMov.id])
        XCTAssertNil(map[bigVideoPhoto.id])
        XCTAssertNil(map[bigVideo.id])

        // Selecting only the photo triggers reminder and merges into 1 Live Photo for Apple Photos
        let stillOnlyReminder = PhotoImportService.makeLivePhotoSelectionReminder(
            for: [still],
            companionMap: map,
            isFolderSyncMode: false
        )
        XCTAssertEqual(stillOnlyReminder?.missingCompanions.count, 1)
        XCTAssertEqual(stillOnlyReminder?.missingCompanions.first?.companionFile.id, mov.id)

        let mergedForPhotos = PhotoImportService.mergeWithLivePhotoCompanions(
            selectedFiles: [still],
            companionMap: map,
            mergeIntoLivePhotos: true
        )
        XCTAssertEqual(mergedForPhotos.count, 1)
        XCTAssertTrue(mergedForPhotos[0].isLivePhoto)
        XCTAssertEqual(mergedForPhotos[0].pairedVideoURL, mov.fileURL)

        // Selecting only the video triggers reminder and merges into 1 Live Photo for Apple Photos
        let videoOnlyReminder = PhotoImportService.makeLivePhotoSelectionReminder(
            for: [mov],
            companionMap: map,
            isFolderSyncMode: false
        )
        XCTAssertEqual(videoOnlyReminder?.missingCompanions.count, 1)
        XCTAssertEqual(videoOnlyReminder?.missingCompanions.first?.companionFile.id, still.id)

        let mergedFromVideo = PhotoImportService.mergeWithLivePhotoCompanions(
            selectedFiles: [mov],
            companionMap: map,
            mergeIntoLivePhotos: true
        )
        XCTAssertEqual(mergedFromVideo.count, 1)
        XCTAssertTrue(mergedFromVideo[0].isLivePhoto)
        XCTAssertEqual(mergedFromVideo[0].fileURL, still.fileURL)

        // Folder sync mode expands both physical files without merging into one
        let expandedForFolderSync = PhotoImportService.mergeWithLivePhotoCompanions(
            selectedFiles: [mov],
            companionMap: map,
            mergeIntoLivePhotos: false
        )
        XCTAssertEqual(Set(expandedForFolderSync.map(\.id)), Set([still.id, mov.id]))

        // Selecting both halves: no reminder in folder sync mode, merge prompt in Apple Photos mode
        XCTAssertNil(PhotoImportService.makeLivePhotoSelectionReminder(
            for: [still, mov],
            companionMap: map,
            isFolderSyncMode: true
        ))
        let bothUnpairedInPhotos = PhotoImportService.makeLivePhotoSelectionReminder(
            for: [still, mov],
            companionMap: map,
            isFolderSyncMode: false
        )
        XCTAssertEqual(bothUnpairedInPhotos?.missingCompanions.count, 0)
        XCTAssertEqual(bothUnpairedInPhotos?.unpairedCompletePairCount, 1)
    }

    func testFolderDuplicateScannerIgnoresMP4LivePhotoPairsAcrossExactAndFirstFrameModes() async throws {
        let videoA = try await makeSyntheticH264MP4(named: "live_pair.mp4")
        let frame = try FolderDuplicateScanner.firstFrame(at: videoA)
        let photoA = tempRoot.appendingPathComponent("live_pair.png")
        let destA = try XCTUnwrap(CGImageDestinationCreateWithURL(photoA as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destA, frame, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destA))

        let sub = tempRoot.appendingPathComponent("copy", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: videoA, to: sub.appendingPathComponent("live_pair.mp4"))
        try FileManager.default.copyItem(at: photoA, to: sub.appendingPathComponent("live_pair.png"))

        let firstFrameScan = try FolderDuplicateScanner.scan(folder: tempRoot, mode: .firstFrame)
        XCTAssertTrue(firstFrameScan.groups.isEmpty)

        let exactScan = try FolderDuplicateScanner.scan(folder: tempRoot, mode: .exact)
        XCTAssertTrue(exactScan.groups.isEmpty)
    }

    func testFolderDuplicateScannerFirstFrameIgnoresRenamedAppleLivePhotoStill() async throws {
        let video = try await makeSyntheticH264MP4(named: "clip_orig.mp4")
        let frame = try FolderDuplicateScanner.firstFrame(at: video)
        let rawPNG = tempRoot.appendingPathComponent("temp_raw.png")
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(rawPNG as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, frame, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))

        let taggedLiveStill = tempRoot.appendingPathComponent("renamed_live_still.jpg")
        try LivePhotoAssembler.writeTaggedJPEG(
            from: rawPNG,
            to: taggedLiveStill,
            assetIdentifier: UUID().uuidString,
            creationDate: nil
        )
        try FileManager.default.removeItem(at: rawPNG)

        let scan = try FolderDuplicateScanner.scan(folder: tempRoot, mode: .firstFrame)
        XCTAssertTrue(scan.groups.isEmpty)
    }

    func testPhotoDuplicatePreFilterKeyDistinguishesLivePhotosWithDifferentPairedVideos() {
        let plainKey = PhotoDuplicateScannerService.makePreFilterKey(
            mediaTypeRawValue: 1,
            pixelWidth: 4032,
            pixelHeight: 3024,
            fileSize: 2_500_000
        )
        let liveKeyA = PhotoDuplicateScannerService.makePreFilterKey(
            mediaTypeRawValue: 1,
            pixelWidth: 4032,
            pixelHeight: 3024,
            fileSize: 2_500_000,
            pairedVideoSize: 3_100_000
        )
        let liveKeyB = PhotoDuplicateScannerService.makePreFilterKey(
            mediaTypeRawValue: 1,
            pixelWidth: 4032,
            pixelHeight: 3024,
            fileSize: 2_500_000,
            pairedVideoSize: 4_800_000
        )
        XCTAssertNotEqual(plainKey, liveKeyA)
        XCTAssertNotEqual(liveKeyA, liveKeyB)
    }

    func testFolderTimeOrganizerProgressiveCascadeUsesEmbeddedThenFilenameThenFileDate() async throws {
        let defaultOpts = FolderTimeOrganizerOptions()
        XCTAssertTrue(defaultOpts.useFileDateFallback)

        let root = tempRoot.appendingPathComponent("progressive-cascade-root", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let tz = TimeZone(secondsFromGMT: 8 * 3600)!
        let nov25Date = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-25T15:30:00+08:00"))
        let dec19Date = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-19T12:00:00+08:00"))

        // Step 1: Real embedded EXIF (2022-05) beats newer file subtitle date (2026-12-19).
        let exifPhoto = root.appendingPathComponent("IMG_0001.JPG")
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8,
            bytesPerRow: 32, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(exifPhoto as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let exifProps: [String: Any] = [
            kCGImagePropertyExifDictionary as String: [
                kCGImagePropertyExifDateTimeOriginal as String: "2022:05:11 10:20:30",
                kCGImagePropertyExifOffsetTimeOriginal as String: "+08:00"
            ]
        ]
        CGImageDestinationAddImage(dest, try XCTUnwrap(ctx.makeImage()), exifProps as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        try FileManager.default.setAttributes([.creationDate: dec19Date, .modificationDate: dec19Date], ofItemAtPath: exifPhoto.path)

        // Step 2: No EXIF -> filename epoch (2025-07) beats newer file subtitle date (2026-12-19).
        let filenamePhoto = root.appendingPathComponent("img-1818505061_1753250754805.jpg")
        try Data("epoch-photo".utf8).write(to: filenamePhoto)
        try FileManager.default.setAttributes([.creationDate: dec19Date, .modificationDate: dec19Date], ofItemAtPath: filenamePhoto.path)

        // Step 3: No EXIF & no date in filename -> falls back to file subtitle date (2026-11-25).
        let subtitlePhoto = root.appendingPathComponent("IMG_4681.JPG")
        try Data("no-exif-has-file-date".utf8).write(to: subtitlePhoto)
        try FileManager.default.setAttributes([.creationDate: nov25Date, .modificationDate: nov25Date], ofItemAtPath: subtitlePhoto.path)

        let plan = try await FolderTimeOrganizerService.scanPlan(
            sourceURL: root,
            destinationURL: nil,
            options: defaultOpts,
            timeZone: tz
        )

        XCTAssertEqual(plan.totalItems, 3)
        XCTAssertEqual(plan.unknownDateItems, 0)
        let foldersByName = Dictionary(uniqueKeysWithValues: plan.groups.flatMap(\.items).map { ($0.displayName, $0.targetFolder) })
        XCTAssertEqual(foldersByName["IMG_0001.JPG"], "2022/5月")
        XCTAssertEqual(foldersByName["img-1818505061_1753250754805.jpg"], "2025/7月")
        XCTAssertEqual(foldersByName["IMG_4681.JPG"], "2026/11月")

        // When user explicitly disables file date fallback, IMG_4681.JPG routes to 未知日期.
        var noFallbackOpts = defaultOpts
        noFallbackOpts.useFileDateFallback = false
        let noFallbackPlan = try await FolderTimeOrganizerService.scanPlan(
            sourceURL: root,
            destinationURL: nil,
            options: noFallbackOpts,
            timeZone: tz
        )
        let noFallbackFolders = Dictionary(uniqueKeysWithValues: noFallbackPlan.groups.flatMap(\.items).map { ($0.displayName, $0.targetFolder) })
        XCTAssertEqual(noFallbackPlan.unknownDateItems, 1)
        XCTAssertEqual(noFallbackFolders["IMG_4681.JPG"], "未知日期")
    }

    func testByYearMonthExportVerifiesOriginalEXIFQuickTimeAndPollutedVideoDates() async throws {
        let tz = TimeZone(secondsFromGMT: 8 * 3600)!
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-20T00:00:00Z"))
        let pollutedAssetDate = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-11T14:00:00Z"))

        // 1. Hash-named JPEG carrying real EXIF DateTimeOriginal (2022-05-11) beats polluted PHAsset.creationDate.
        let exifJPEG = tempRoot.appendingPathComponent("284cdba9e0e39775.jpg")
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8,
            bytesPerRow: 32, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let jpegDest = try XCTUnwrap(CGImageDestinationCreateWithURL(exifJPEG as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let exifProps: [String: Any] = [
            kCGImagePropertyExifDictionary as String: [
                kCGImagePropertyExifDateTimeOriginal as String: "2022:05:11 10:20:30",
                kCGImagePropertyExifOffsetTimeOriginal as String: "+08:00"
            ]
        ]
        CGImageDestinationAddImage(jpegDest, try XCTUnwrap(ctx.makeImage()), exifProps as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(jpegDest))

        let jpegResolved = await PhotoExportService.resolveYearMonthExportDestination(
            tempFileURL: exifJPEG,
            originalFilename: "284cdba9e0e39775.jpg",
            isVideo: false,
            fallbackAssetDate: pollutedAssetDate,
            now: now,
            zone: tz
        )
        XCTAssertEqual(jpegResolved.folderName, "2022-05")

        // 2. FullSizeRender.mov carrying Apple com.apple.quicktime.creationdate (2025-11-29) beats later PHAsset.creationDate.
        let baseMP4 = try await makeSyntheticH264MP4(named: "qt_base.mp4")
        let qtMOV = tempRoot.appendingPathComponent("FullSizeRender.mov")
        let qtDate = try XCTUnwrap(ISO8601DateFormatter().date(from: "2025-11-29T08:55:53+08:00"))
        try await LivePhotoAssembler.writeTaggedMOV(
            from: baseMP4,
            to: qtMOV,
            assetIdentifier: UUID().uuidString,
            creationDate: qtDate
        )
        let movResolved = await PhotoExportService.resolveYearMonthExportDestination(
            tempFileURL: qtMOV,
            originalFilename: "FullSizeRender.mov",
            isVideo: true,
            fallbackAssetDate: try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-06-20T10:00:00Z")),
            now: now,
            zone: tz
        )
        XCTAssertEqual(movResolved.folderName, "2025-11")

        // 3. Polluted MP4 container creation_time overridden by earlier wx_camera filename timestamp (2024-04).
        let pollutedMP4 = try await makeSyntheticH264MP4(named: "wx_camera_1712345678901.mp4")
        let mp4Resolved = await PhotoExportService.resolveYearMonthExportDestination(
            tempFileURL: pollutedMP4,
            originalFilename: "wx_camera_1712345678901.mp4",
            isVideo: true,
            fallbackAssetDate: pollutedAssetDate,
            now: now,
            zone: tz
        )
        XCTAssertEqual(mp4Resolved.folderName, "2024-04")

        // 4. Undated image cleanly falls back to PHAsset.creationDate.
        let plainPNG = tempRoot.appendingPathComponent("plain.png")
        try Data("not-exif".utf8).write(to: plainPNG)
        let fallbackDate = try XCTUnwrap(ISO8601DateFormatter().date(from: "2025-09-10T10:00:00+08:00"))
        let fallbackResolved = await PhotoExportService.resolveYearMonthExportDestination(
            tempFileURL: plainPNG,
            originalFilename: "plain.png",
            isVideo: false,
            fallbackAssetDate: fallbackDate,
            now: now,
            zone: tz
        )
        XCTAssertEqual(fallbackResolved.folderName, "2025-09")
    }
}
