import XCTest
@testable import PhotoToFolder

final class ImportUndoTests: XCTestCase {
    private let batch = UUID()
    private let other = UUID()
    private let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    override func tearDown() {
        try? FileManager.default.removeItem(at: url.appendingPathExtension("pending"))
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

    func testInterruptedBatchJournalSurvivesAndDoesNotResurrectAfterUndo() async throws {
        let first = record("a", batch)
        let retry = record("retry", batch)
        var manifest = ImportSyncManifest()
        manifest.upsert(first)
        try ImportSyncManifestStore.save(manifest, to: url)
        try ImportSyncManifestStore.stage([first, retry], at: url)
        XCTAssertEqual(try remaining(), ["a", "retry"])
        let plan = ImportUndoPlan(batchID: batch, records: [first, retry], wholeBatch: true,
                                  available: ["a", "retry"])
        let count = try await plan.commit(url: url, lookup: { $0 }, verify: { _ in [] }) { ids in
            XCTAssertEqual(ids, ["a", "retry"])
            return true
        }
        XCTAssertEqual(count, 0)
        XCTAssertTrue(try remaining().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.appendingPathExtension("pending").path))
    }

    func testCancellationLeavesPendingJournalUntouched() async throws {
        let item = record("pending", batch)
        try ImportSyncManifestStore.stage([item], at: url)
        let journal = url.appendingPathExtension("pending")
        let before = try Data(contentsOf: journal)
        let plan = ImportUndoPlan(batchID: batch, records: [item], wholeBatch: true, available: ["pending"])
        do {
            try await plan.commit(url: url, lookup: { $0 }) { _ in false }
            XCTFail()
        } catch ImportUndoError.cancelled {}
        XCTAssertEqual(try Data(contentsOf: journal), before)
        XCTAssertEqual(try remaining(), ["pending"])
    }

    func testSurvivingAssetRetainsRecordForSecondAttempt() async throws {
        let plan = try prepare(["a", "b"])
        let count = try await plan.commit(url: url, lookup: { $0 }, verify: { _ in ["b"] }) { _ in true }
        XCTAssertEqual(count, 1)
        XCTAssertEqual(try remaining(), ["b", "earlier", "legacy"])
        let retry = ImportUndoPlan(batchID: batch, records: [record("b", batch)], wholeBatch: true, available: ["b"])
        try await retry.commit(url: url, lookup: { $0 }, verify: { _ in [] }) { _ in true }
        XCTAssertEqual(try remaining(), ["earlier", "legacy"])
    }

    func testTransferSnapshotAndRoutes() {
        XCTAssertEqual(TransferSnapshot(done: 2, total: 4, fraction: 0.5).percent, 50)
        XCTAssertEqual(TransferSnapshot(done: 0, total: 1, fraction: .nan).percent, 0)
        XCTAssertEqual(TransferSnapshot(done: 3, total: 4, fraction: 1).percent, 99)
        XCTAssertEqual(TransferSnapshot(done: 4, total: 4, fraction: 1).percent, 100)
        XCTAssertEqual([TransferKind.export, .album, .folder, .download].map(\.tab), [0, 1, 1, 2])
    }

    func testToolOrderPreservesChoicesAndIncludesNewTools() {
        let order = ToolboxItem.ordered("dates,invalid,dates,player")
        XCTAssertEqual(order.first, .dates)
        XCTAssertEqual(order.count, ToolboxItem.allCases.count)
        XCTAssertEqual(Set(order), Set(ToolboxItem.allCases))
    }
}
