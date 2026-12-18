import XCTest
@testable import PhotoToFolder

final class DuplicateCleanupTests: XCTestCase {
    private func item(_ name: String, _ kind: DetectedMediaKind = .image) -> FolderDuplicateScanner.Item {
        .init(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(name),
              relativePath: name, size: 3_000_000, kind: kind)
    }

    func testFolderCountsSelectedCopiesAcrossGroupsAndGuardsStaleSelection() {
        let scan = FolderDuplicateScanner.Scan(groups: [
            .init(digests: [:], items: [item("one/a.jpg"), item("two/a.jpg")]),
            .init(digests: [:], items: [item("first.mp4", .video), item("copy.mp4", .video)])
        ], checkedCount: 4, skippedCount: 0)
        let chosen = DuplicateCleanupSelection(scan, selected: ["one/a.jpg", "copy.mp4"])
        XCTAssertTrue(chosen.canClean)
        XCTAssertEqual(chosen.count, 2)
        XCTAssertEqual(chosen.bytes, 6_000_000)
        XCTAssertFalse(DuplicateCleanupSelection(scan, selected: []).canClean)
        XCTAssertFalse(DuplicateCleanupSelection(scan, selected: ["copy.mp4", "gone.mp4"]).canClean)
        let all = DuplicateCleanupSelection(scan, selected: ["one/a.jpg", "first.mp4", "copy.mp4"])
        XCTAssertFalse(all.canClean)
        XCTAssertEqual(all.blockedGroup, 2)
    }

    func testFrameAndResizedMatchesCannotSelectTheProtectedFile() {
        for original in [item("video.mov", .video), item("large.jpg")] {
            let scan = FolderDuplicateScanner.Scan(groups: [
                .init(digests: [:], resolutions: [original.id: "1920×1080", "small.jpg": "480×270"],
                      items: [original, item("small.jpg")])
            ], checkedCount: 2, skippedCount: 0)
            XCTAssertFalse(DuplicateCleanupSelection(scan, selected: [original.id]).canClean)
            XCTAssertTrue(DuplicateCleanupSelection(scan, selected: ["small.jpg"]).canClean)
        }
    }

    func testAlbumKeepsAtLeastOneCopyEvenWhenManuallySelected() {
        let items = ["favorite", "copy", "other"].map { id in
            DuplicateAssetDescriptor(id: id, fileName: id, fileSize: 4_500_000, pixelWidth: 1920, pixelHeight: 1080,
                                     isVideo: true, isLivePhoto: false, isFavorite: id == "favorite",
                                     creationDate: nil, contentHash: "same")
        }
        let scan = DuplicateScanResult(totalAssetsScanned: 3, candidateAssetsChecked: 3,
                                       groups: PhotoDuplicateScannerService.buildExactDuplicateGroups(from: items),
                                       skippedICloudCount: 0)
        let chosen = DuplicateCleanupSelection(scan, selected: Set(scan.groups.flatMap { $0.duplicateItems.map(\.id) }))
        XCTAssertTrue(chosen.canClean)
        XCTAssertEqual(chosen.bytes, 9_000_000)
        XCTAssertFalse(DuplicateCleanupSelection(scan, selected: Set(items.map(\.id))).canClean)
    }
}
