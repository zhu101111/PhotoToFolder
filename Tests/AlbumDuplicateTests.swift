import Photos
import XCTest
@testable import PhotoToFolder

final class AlbumDuplicateTests: XCTestCase {
    private func item(_ id: String, _ hash: String, pixels: String? = nil,
                      favorite: Bool = false, review: Bool = false) -> DuplicateAssetDescriptor {
        .init(id: id, fileName: "\(id).PNG", fileSize: 10, pixelWidth: 800, pixelHeight: 800,
              isVideo: false, isLivePhoto: false, isFavorite: favorite, creationDate: nil,
              contentHash: hash, pixelHash: pixels, requiresReview: review)
    }

    #if DEBUG && targetEnvironment(simulator)
    func testBlinkInsideOtherwiseIdenticalSceneIsNeverADuplicate() throws {
        let open = try SimulatorAlbumFixture.png(SimulatorAlbumFixture.image(), comment: "sample")
        let closed = try SimulatorAlbumFixture.png(SimulatorAlbumFixture.image(closed: true), comment: "sample")
        let openKeys = try XCTUnwrap(DuplicateImageFingerprint.previewKeys(open))
        let closedKeys = try XCTUnwrap(DuplicateImageFingerprint.previewKeys(closed))
        XCTAssertFalse(Set(openKeys).isDisjoint(with: closedKeys))
        let openPixels = try XCTUnwrap(DuplicateImageFingerprint.pixels(open, orientation: .up))
        let closedPixels = try XCTUnwrap(DuplicateImageFingerprint.pixels(closed, orientation: .up))
        XCTAssertNotEqual(openPixels, closedPixels)
        let groups = PhotoDuplicateScannerService.buildExactDuplicateGroups(from: [
            item("a", "open", pixels: openPixels), item("b", "closed", pixels: closedPixels),
            item("c", "open", pixels: openPixels)
        ])
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups.first?.items.map(\.id), ["a", "c"])
        XCTAssertEqual(groups.first?.suggestedIDs, ["c"])
    }

    func testReSavedPhotoWithDifferentMetadataRequiresReview() throws {
        let original = SimulatorAlbumFixture.image()
        let a = try SimulatorAlbumFixture.png(original, comment: "1")
        let b = try SimulatorAlbumFixture.png(original, comment: "changed description")
        XCTAssertNotEqual(a.count, b.count)
        let pa = try XCTUnwrap(DuplicateImageFingerprint.pixels(a, orientation: .up))
        let pb = try XCTUnwrap(DuplicateImageFingerprint.pixels(b, orientation: .up))
        XCTAssertEqual(pa, pb)
        XCTAssertNotEqual(pa, DuplicateImageFingerprint.pixels(a, orientation: .down))
        let group = try XCTUnwrap(PhotoDuplicateScannerService.buildExactDuplicateGroups(from: [
            item("copy", DuplicateImageFingerprint.digest(a), pixels: pa),
            item("again", DuplicateImageFingerprint.digest(b), pixels: pb)
        ]).first)
        XCTAssertTrue(group.differentFiles)
        XCTAssertTrue(group.suggestedIDs.isEmpty)
    }
    #endif

    func testLiveVideoAndEditsMustMatchEvenWhenSizesMatch() {
        let photo = DuplicateResourceDigest(type: .photo, byteCount: 10, hash: "same")
        let movie = DuplicateResourceDigest(type: .pairedVideo, byteCount: 20, hash: "first")
        let different = DuplicateResourceDigest(type: .pairedVideo, byteCount: 20, hash: "other")
        let edit = DuplicateResourceDigest(type: .adjustmentData, byteCount: 20, hash: "first")
        func key(_ parts: [DuplicateResourceDigest], _ current: String? = "open", live: Bool = true) -> String? {
            DuplicateResourceDigest.signature(parts, currentImage: current, isVideo: false,
                                              isLive: live, width: 800, height: 800)
        }
        XCTAssertNotNil(key([photo, movie]))
        XCTAssertEqual(key([photo, movie]), key([movie, photo]))
        XCTAssertNotEqual(key([photo, movie]), key([photo, different]))
        XCTAssertNotEqual(key([photo, movie]), key([photo, movie], "closed"))
        XCTAssertNotEqual(key([photo], live: false), key([photo, edit], live: false))
        XCTAssertNil(key([photo]))
        XCTAssertNil(key([photo, movie], nil))
        XCTAssertNil(key([photo, movie], live: false))
        XCTAssertNil(key([movie]))
        XCTAssertNil(key([]))
    }

    func testMissingSizeAlsoChecksOtherCopiesWithKnownSizes() {
        XCTAssertEqual(PhotoDuplicateScannerService.matchingSizeIndices(["1", "2", nil]), [0, 1, 2])
        XCTAssertEqual(PhotoDuplicateScannerService.matchingSizeIndices(["1", "2", "1"]), [0, 2])
        XCTAssertTrue(PhotoDuplicateScannerService.matchingSizeIndices([nil]).isEmpty)
    }

    func testStreamedResourceRequiresCompleteNonemptyData() {
        func hash(_ expected: Int64, data: Data) -> DuplicateResourceDigest? {
            let state = DuplicateHashStateBox()
            state.update(data.prefix(1))
            state.update(data.dropFirst())
            XCTAssertTrue(state.markFinished())
            XCTAssertFalse(state.markFinished())
            state.update(Data([99]))
            return state.finalize(type: .photo, expected: expected)
        }
        let bytes = Data([3, 1, 2])
        XCTAssertNil(hash(0, data: Data()))
        XCTAssertNil(hash(4, data: bytes))
        XCTAssertEqual(hash(0, data: bytes)?.hash, DuplicateImageFingerprint.digest(bytes))
        XCTAssertEqual(hash(3, data: bytes)?.byteCount, 3)
        XCTAssertNil(DuplicateImageFingerprint.pixels(bytes, orientation: .up))
    }

    func testSmartSelectionProtectsAllFavoritesAndReviewGroups() {
        let groups = PhotoDuplicateScannerService.buildExactDuplicateGroups(from: [
            item("a", "same", favorite: true), item("b", "same", favorite: true), item("c", "same"),
            item("d", "burst", review: true), item("e", "burst"),
            item("f", "alone"), item("f", "alone"), item("g", ""), item("h", "")
        ])
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups.flatMap(\.suggestedIDs), ["c"])
    }

    func testDeletionRequiresKnownSelectionAndVerifiesBothSidesOfTouchedGroups() throws {
        let groups = PhotoDuplicateScannerService.buildExactDuplicateGroups(from: [
            item("a", "abc"), item("b", "abc"), item("c", "xyz"), item("d", "xyz")
        ])
        let service = PhotoDuplicateScannerService.self
        XCTAssertThrowsError(try service.itemsToVerify(groups: groups, deleting: []))
        XCTAssertThrowsError(try service.itemsToVerify(groups: groups, deleting: ["a", "b"]))
        XCTAssertThrowsError(try service.itemsToVerify(groups: groups, deleting: ["a", "missing"]))
        XCTAssertEqual(try service.itemsToVerify(groups: groups, deleting: ["b"]).map(\.id), ["a", "b"])
    }
}
