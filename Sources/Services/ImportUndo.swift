import Foundation
import Photos

enum ImportUndoError: LocalizedError {
    case busy, unreadable, changed, permission, cancelled, saveFailed

    var errorDescription: String? {
        switch self {
        case .busy: return "正在导入或撤销，请稍后重试。"
        case .unreadable: return "无法读取导入记录，已停止操作以保护原记录。"
        case .changed: return "记录或相册内容有变化，请刷新并重新核对。"
        case .permission: return "撤销需要完整相册权限。请在系统设置中允许访问所有照片。"
        case .cancelled: return "系统未完成删除，已保留全部导入记录。"
        case .saveFailed: return "相册已核对，但记录未能保存。请刷新后重试清理记录。"
        }
    }
}

// Reserve the writer without holding a thread lock across a PhotoKit prompt.
enum ImportWriteGate {
    private static let lock = NSLock()
    private static var active = false

    static func begin() throws {
        lock.lock()
        defer { lock.unlock() }
        guard !active else { throw ImportUndoError.busy }
        active = true
    }

    static func end() {
        lock.lock()
        active = false
        lock.unlock()
    }
}

struct ImportUndoPlan: Identifiable {
    let id = UUID()
    let batchID: UUID
    let records: [ImportSyncRecord]
    let wholeBatch: Bool
    let available: Set<String>

    var ids: Set<String> { Set(records.map(\.assetLocalIdentifier)) }

    func validate(_ manifest: ImportSyncManifest) throws {
        let targets = ids
        let matching = manifest.records.values.filter {
            targets.contains($0.assetLocalIdentifier) || (wholeBatch && $0.batchID == batchID)
        }
        guard !records.isEmpty, !targets.contains(""), targets.count == records.count,
              available.isSubset(of: targets), matching.count == records.count,
              records.allSatisfy({ $0.batchID == batchID }) else { throw ImportUndoError.changed }
        let byID = Dictionary(uniqueKeysWithValues: records.map { ($0.assetLocalIdentifier, $0) })
        guard Set(matching.map(\.assetLocalIdentifier)) == targets,
              matching.allSatisfy({ byID[$0.assetLocalIdentifier] == $0 }) else { throw ImportUndoError.changed }
    }

    // The injected operations allow tests to exercise the actual commit boundary.
    @discardableResult
    func commit(url: URL, lookup: (Set<String>) throws -> Set<String>,
                verify: ((Set<String>) async throws -> Set<String>)? = nil,
                delete: (Set<String>) async throws -> Bool) async throws -> Int {
        try ImportWriteGate.begin()
        defer { ImportWriteGate.end() }
        var manifest = try ImportSyncManifestStore.checkedLoad(from: url)
        try validate(manifest)
        let targets = ids
        guard try lookup(targets) == available else { throw ImportUndoError.changed }
        try Task.checkCancellation()
        if !available.isEmpty {
            guard try await delete(available) else { throw ImportUndoError.cancelled }
        }
        let remaining = try await verify?(targets) ?? []
        do { try ImportSyncManifestStore.recoverPending(manifest, at: url) }
        catch { throw ImportUndoError.saveFailed }
        let cleared = targets.subtracting(remaining)
        manifest.records = manifest.records.filter { _, record in
            record.batchID != batchID || !cleared.contains(record.assetLocalIdentifier)
        }
        // Do not abandon the commit after Photos has confirmed success.
        do { try ImportSyncManifestStore.save(manifest, to: url) }
        catch { throw ImportUndoError.saveFailed }
        return remaining.count
    }

    func execute() async throws -> Int {
        try await Task.detached {
            try await commit(url: ImportSyncManifestStore.defaultStorageURL(), lookup: { ids in
                try HistoryLibrary.requireFullAccess()
                let result = HistoryLibrary.visible(ids)
                try HistoryLibrary.requireFullAccess()
                return result
            }, verify: { ids in
                try HistoryLibrary.requireFullAccess()
                var remaining = HistoryLibrary.visible(ids)
                if !remaining.isEmpty {
                    try? await Task.sleep(nanoseconds: 400_000_000)
                    remaining = HistoryLibrary.visible(ids)
                }
                try HistoryLibrary.requireFullAccess()
                return remaining
            }, delete: { ids in
                let assets = HistoryLibrary.fetch(ids)
                try HistoryLibrary.requireFullAccess()
                guard assets.count == ids.count else { throw ImportUndoError.changed }
                return await withCheckedContinuation { continuation in
                    PHPhotoLibrary.shared().performChanges({
                        PHAssetChangeRequest.deleteAssets(assets)
                    }, completionHandler: { success, error in
                        continuation.resume(returning: success && error == nil)
                    })
                }
            })
        }.value
    }
}

enum HistoryLibrary {
    static func requireFullAccess() throws {
        guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else {
            throw ImportUndoError.permission
        }
    }

    static func fetch(_ ids: Set<String>) -> PHFetchResult<PHAsset> {
        let options = PHFetchOptions()
        options.includeHiddenAssets = true
        options.includeAllBurstAssets = true
        return PHAsset.fetchAssets(withLocalIdentifiers: Array(ids), options: options)
    }

    static func visible(_ ids: Set<String>) -> Set<String> {
        let list = Array(ids)
        var result = Set<String>()
        for start in stride(from: 0, to: list.count, by: 500) {
            autoreleasepool {
                let assets = fetch(Set(list[start..<min(start + 500, list.count)]))
                for index in 0..<assets.count { result.insert(assets.object(at: index).localIdentifier) }
            }
        }
        return result
    }
}
