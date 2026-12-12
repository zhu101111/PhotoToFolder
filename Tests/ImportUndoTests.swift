import XCTest
@testable import PhotoToFolder

final class ImportUndoTests: XCTestCase {
    private let batch = UUID()
    private let other = UUID()
    private let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    override func tearDown() {
        try? FileManager.default.removeItem(at: url)
        super.tearDown()
    }

    private func record(_ id: String, _ group: UUID?, key: String? = nil) -> ImportSyncRecord {
        ImportSyncRecord(fingerprintKey: key ?? id, assetLocalIdentifier: id,
                         relativePath: "folder/image.jpg", fileSize: 12,
                         importedAt: Date(timeIntervalSince1970: 100), batchID: group)
    }

    private func prepare(_ visible: Set<String>, partial: Bool = false) throws -> ImportUndoPlan {
        var manifest = ImportSyncManifest()
        manifest.upsert(record("earlier", other, key: "a"))
        manifest.upsert(record("legacy", nil))
        let records = [record("a", batch), record("b", batch)]
        for item in records { manifest.upsert(item) }
        try ImportSyncManifestStore.save(manifest, to: url)
        return ImportUndoPlan(batchID: batch, records: partial ? [records[0]] : records,
                              wholeBatch: !partial, available: visible)
    }

    private func remaining() throws -> Set<String> {
        Set(try ImportSyncManifestStore.checkedLoad(from: url).records.values.map(\.assetLocalIdentifier))
    }

    func testWholeBatchKeepsOtherCreationOfSameFileAndLegacy() async throws {
        let plan = try prepare(["a", "b"])
        try await plan.commit(url: url, lookup: { $0 }) { ids in
            XCTAssertEqual(ids, ["a", "b"])
            return true
        }
        XCTAssertEqual(try remaining(), ["earlier", "legacy"])
    }

    func testMissingAssetOnlyDeletesSurvivor() async throws {
        let plan = try prepare(["a"])
        try await plan.commit(url: url, lookup: { _ in ["a"] }) { ids in
            XCTAssertEqual(ids, ["a"])
            return true
        }
        XCTAssertEqual(try remaining(), ["earlier", "legacy"])
    }

    func testPartialUndoKeepsUnselected() async throws {
        let plan = try prepare(["a"], partial: true)
        try await plan.commit(url: url, lookup: { $0 }) { ids in
            XCTAssertEqual(ids, ["a"])
            return true
        }
        XCTAssertEqual(try remaining(), ["earlier", "legacy", "b"])
    }

    func testCancelledOrThrownDeletionNeverWrites() async throws {
        let plan = try prepare(["a", "b"])
        let before = try Data(contentsOf: url)
        for throwing in [true, false] {
            do {
                try await plan.commit(url: url, lookup: { $0 }) { _ in
                    if throwing { throw CancellationError() }
                    return false
                }
                XCTFail("Unexpected commit")
            } catch is CancellationError { XCTAssertTrue(throwing) }
            catch ImportUndoError.cancelled { XCTAssertFalse(throwing) }
            XCTAssertEqual(try Data(contentsOf: url), before)
        }
    }

    func testAllMissingSkipsPhotoKit() async throws {
        let plan = try prepare([])
        try await plan.commit(url: url, lookup: { _ in [] }) { _ in XCTFail(); return false }
        XCTAssertEqual(try remaining(), ["earlier", "legacy"])
    }

    func testChangedAvailabilityStopsBeforeDeletion() async throws {
        let plan = try prepare(["a"])
        let before = try Data(contentsOf: url)
        do {
            try await plan.commit(url: url, lookup: { $0 }) { _ in XCTFail(); return false }
            XCTFail()
        } catch ImportUndoError.changed {}
        XCTAssertEqual(try Data(contentsOf: url), before)
    }

    func testSharedIdentifierIsRejected() async throws {
        let plan = try prepare(["a", "b"])
        var manifest = try ImportSyncManifestStore.checkedLoad(from: url)
        manifest.upsert(record("a", other, key: "collision"))
        try ImportSyncManifestStore.save(manifest, to: url)
        XCTAssertThrowsError(try plan.validate(manifest))
    }

    func testUnreadableFileCannotBecomeEmptyHistory() throws {
        try Data("invalid".utf8).write(to: url)
        XCTAssertThrowsError(try ImportSyncManifestStore.checkedLoad(from: url))
    }
}
