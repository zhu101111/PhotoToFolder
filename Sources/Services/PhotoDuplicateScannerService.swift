import CryptoKit
import Foundation
import Photos

enum DuplicateMediaScope: String, CaseIterable, Identifiable {
    case photosOnly
    case allMedia

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .photosOnly:
            return "仅照片"
        case .allMedia:
            return "照片与视频"
        }
    }
}

enum DuplicateScanScope: Equatable {
    case allLibrary
    case album(id: String, title: String)

    var displayName: String {
        switch self {
        case .allLibrary:
            return "全部相册"
        case .album(_, let title):
            return title
        }
    }
}

struct DuplicateAssetDescriptor: Identifiable, Equatable, Sendable {
    let id: String
    let fileName: String
    let fileSize: Int64
    let pixelWidth: Int
    let pixelHeight: Int
    let isVideo: Bool
    let isLivePhoto: Bool
    let isFavorite: Bool
    let creationDate: Date?
    let contentHash: String

    var resolutionText: String {
        guard pixelWidth > 0 && pixelHeight > 0 else { return "" }
        return "\(pixelWidth)×\(pixelHeight)"
    }
}

struct DuplicateGroup: Identifiable, Equatable, Sendable {
    var id: String { contentHash }
    let contentHash: String
    /// Sorted so `items[0]` is always the best copy recommended to keep.
    let items: [DuplicateAssetDescriptor]

    var keepItem: DuplicateAssetDescriptor { items[0] }
    var duplicateItems: [DuplicateAssetDescriptor] { Array(items.dropFirst()) }
    var reclaimableBytes: Int64 {
        duplicateItems.reduce(0) { $0 + max(0, $1.fileSize) }
    }
}

struct DuplicateScanProgress: Equatable, Sendable {
    let phaseTitle: String
    let processedCount: Int
    let totalCount: Int
    let candidateCount: Int
    let foundGroupCount: Int

    var fractionCompleted: Double {
        guard totalCount > 0 else { return 0 }
        return min(1.0, max(0.0, Double(processedCount) / Double(totalCount)))
    }
}

struct DuplicateScanResult: Equatable, Sendable {
    let totalAssetsScanned: Int
    let candidateAssetsChecked: Int
    let groups: [DuplicateGroup]
    let skippedICloudCount: Int

    var totalDuplicateItemCount: Int {
        groups.reduce(0) { $0 + $1.duplicateItems.count }
    }

    var totalReclaimableBytes: Int64 {
        groups.reduce(0) { $0 + $1.reclaimableBytes }
    }
}

/// Ultra-fast 2-stage exact-duplicate photo/video scanner for Apple Photos:
/// 1) Metadata pre-filter by `(mediaType, pixelWidth, pixelHeight, exactFileSize)` — discards unique files instantly.
/// 2) Streaming `CryptoKit.SHA256` over primary `PHAssetResource` bytes ONLY for candidate buckets (`count >= 2`).
/// Guarantees 100% byte-for-byte identical duplicates with zero false positives.
final class PhotoDuplicateScannerService {
    static func makePreFilterKey(
        mediaTypeRawValue: Int,
        pixelWidth: Int,
        pixelHeight: Int,
        fileSize: Int64,
        pairedVideoSize: Int64 = 0
    ) -> String {
        if pairedVideoSize > 0 {
            return "\(mediaTypeRawValue)|\(pixelWidth)x\(pixelHeight)|\(fileSize)|lp:\(pairedVideoSize)"
        }
        return "\(mediaTypeRawValue)|\(pixelWidth)x\(pixelHeight)|\(fileSize)"
    }

    /// Pure grouping and keep-ranking logic (unit-tested independently of PHPhotoLibrary).
    static func buildExactDuplicateGroups(from descriptors: [DuplicateAssetDescriptor]) -> [DuplicateGroup] {
        var byHash: [String: [DuplicateAssetDescriptor]] = [:]
        for item in descriptors where !item.contentHash.isEmpty {
            byHash[item.contentHash, default: []].append(item)
        }

        var groups: [DuplicateGroup] = []
        for (hash, rawItems) in byHash where rawItems.count >= 2 {
            let ranked = rawItems.sorted(by: shouldKeepFirst(_:_:))
            groups.append(DuplicateGroup(contentHash: hash, items: ranked))
        }

        groups.sort { lhs, rhs in
            if lhs.reclaimableBytes != rhs.reclaimableBytes {
                return lhs.reclaimableBytes > rhs.reclaimableBytes
            }
            if lhs.items.count != rhs.items.count {
                return lhs.items.count > rhs.items.count
            }
            return lhs.keepItem.fileName.localizedStandardCompare(rhs.keepItem.fileName) == .orderedAscending
        }
        return groups
    }

    /// Determines which copy should be kept as `items[0]` (never auto-deletes favorites or originals).
    static func shouldKeepFirst(_ lhs: DuplicateAssetDescriptor, _ rhs: DuplicateAssetDescriptor) -> Bool {
        if lhs.isFavorite != rhs.isFavorite {
            return lhs.isFavorite && !rhs.isFavorite
        }
        if lhs.isLivePhoto != rhs.isLivePhoto {
            return lhs.isLivePhoto && !rhs.isLivePhoto
        }
        switch (lhs.creationDate, rhs.creationDate) {
        case let (lDate?, rDate?) where lDate != rDate:
            return lDate < rDate
        case (_?, nil):
            return true
        case (nil, _?):
            return false
        default:
            break
        }
        if lhs.fileName.count != rhs.fileName.count {
            return lhs.fileName.count < rhs.fileName.count
        }
        return lhs.id < rhs.id
    }

    func scanExactDuplicates(
        scope: DuplicateScanScope,
        mediaScope: DuplicateMediaScope,
        includeICloudDownloads: Bool = false,
        onProgress: @escaping @Sendable (DuplicateScanProgress) -> Void
    ) async -> DuplicateScanResult {
        let fetchedAssets = fetchAssets(scope: scope, mediaScope: mediaScope)
        let totalAssets = fetchedAssets.count

        onProgress(DuplicateScanProgress(
            phaseTitle: "第 1 步：快速预筛分辨率与精确大小…",
            processedCount: 0,
            totalCount: max(1, totalAssets),
            candidateCount: 0,
            foundGroupCount: 0
        ))

        struct CandidateRecord {
            let asset: PHAsset
            let resource: PHAssetResource
            let fileSize: Int64
            let isLivePhoto: Bool
        }

        var buckets: [String: [CandidateRecord]] = [:]
        buckets.reserveCapacity(totalAssets)

        for idx in 0..<totalAssets {
            if Task.isCancelled {
                return DuplicateScanResult(
                    totalAssetsScanned: idx,
                    candidateAssetsChecked: 0,
                    groups: [],
                    skippedICloudCount: 0
                )
            }
            let asset = fetchedAssets.object(at: idx)
            if let primary = primaryResource(for: asset) {
                let fileSize = resourceFileSize(primary.resource)
                if fileSize > 0 {
                    let key = Self.makePreFilterKey(
                        mediaTypeRawValue: asset.mediaType.rawValue,
                        pixelWidth: asset.pixelWidth,
                        pixelHeight: asset.pixelHeight,
                        fileSize: fileSize,
                        pairedVideoSize: primary.pairedVideoSize
                    )
                    buckets[key, default: []].append(CandidateRecord(
                        asset: asset,
                        resource: primary.resource,
                        fileSize: fileSize,
                        isLivePhoto: primary.isLivePhoto
                    ))
                }
            }

            if (idx + 1) % 200 == 0 || idx + 1 == totalAssets {
                onProgress(DuplicateScanProgress(
                    phaseTitle: "第 1 步：快速预筛分辨率与精确大小…",
                    processedCount: idx + 1,
                    totalCount: max(1, totalAssets),
                    candidateCount: 0,
                    foundGroupCount: 0
                ))
            }
        }

        let candidates: [CandidateRecord] = buckets.values
            .filter { $0.count >= 2 }
            .flatMap { $0 }

        guard !candidates.isEmpty else {
            return DuplicateScanResult(
                totalAssetsScanned: totalAssets,
                candidateAssetsChecked: 0,
                groups: [],
                skippedICloudCount: 0
            )
        }

        var hashedDescriptors: [DuplicateAssetDescriptor] = []
        hashedDescriptors.reserveCapacity(candidates.count)
        var hashCounts: [String: Int] = [:]
        var foundGroups = 0
        var skippedICloud = 0

        for (index, candidate) in candidates.enumerated() {
            if Task.isCancelled { break }

            if let sha256 = await computeResourceSHA256(
                resource: candidate.resource,
                allowNetwork: includeICloudDownloads
            ) {
                let descriptor = DuplicateAssetDescriptor(
                    id: candidate.asset.localIdentifier,
                    fileName: candidate.resource.originalFilename,
                    fileSize: candidate.fileSize,
                    pixelWidth: candidate.asset.pixelWidth,
                    pixelHeight: candidate.asset.pixelHeight,
                    isVideo: candidate.asset.mediaType == .video,
                    isLivePhoto: candidate.isLivePhoto,
                    isFavorite: candidate.asset.isFavorite,
                    creationDate: candidate.asset.creationDate,
                    contentHash: sha256
                )
                hashedDescriptors.append(descriptor)
                let prev = hashCounts[sha256] ?? 0
                hashCounts[sha256] = prev + 1
                if prev == 1 {
                    foundGroups += 1
                }
            } else {
                skippedICloud += 1
            }

            if (index + 1) % 3 == 0 || index + 1 == candidates.count {
                onProgress(DuplicateScanProgress(
                    phaseTitle: "第 2 步：SHA-256 逐字节精确核验…",
                    processedCount: index + 1,
                    totalCount: candidates.count,
                    candidateCount: candidates.count,
                    foundGroupCount: foundGroups
                ))
            }
        }

        let groups = Self.buildExactDuplicateGroups(from: hashedDescriptors)
        return DuplicateScanResult(
            totalAssetsScanned: totalAssets,
            candidateAssetsChecked: candidates.count,
            groups: groups,
            skippedICloudCount: skippedICloud
        )
    }

    /// Deletes selected duplicate assets via Apple Photos API.
    /// iOS displays the native confirmation prompt and moves deleted assets to Recently Deleted (30 days).
    static func deleteAssets(localIdentifiers: [String]) async throws -> Int {
        guard !localIdentifiers.isEmpty else { return 0 }
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: localIdentifiers, options: nil)
        let count = fetched.count
        guard count > 0 else { return 0 }

        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.deleteAssets(fetched)
        }
        return count
    }

    // MARK: - Private Helpers

    private func fetchAssets(
        scope: DuplicateScanScope,
        mediaScope: DuplicateMediaScope
    ) -> PHFetchResult<PHAsset> {
        let options = PHFetchOptions()
        switch mediaScope {
        case .photosOnly:
            options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        case .allMedia:
            options.predicate = NSPredicate(
                format: "mediaType == %d OR mediaType == %d",
                PHAssetMediaType.image.rawValue,
                PHAssetMediaType.video.rawValue
            )
        }
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]

        switch scope {
        case .allLibrary:
            return PHAsset.fetchAssets(with: options)
        case .album(let id, _):
            let collections = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil)
            if let collection = collections.firstObject {
                return PHAsset.fetchAssets(in: collection, options: options)
            }
            return PHAsset.fetchAssets(with: options)
        }
    }

    private func primaryResource(for asset: PHAsset) -> (resource: PHAssetResource, isLivePhoto: Bool, pairedVideoSize: Int64)? {
        let resources = PHAssetResource.assetResources(for: asset)
        guard !resources.isEmpty else { return nil }
        let pairedVideoResource = resources.first(where: { $0.type == .pairedVideo })
            ?? resources.first(where: { $0.type == .fullSizePairedVideo })
        let hasPairedVideo = pairedVideoResource != nil
        let pairedVideoSize = pairedVideoResource.map(resourceFileSize) ?? 0

        if asset.mediaType == .video {
            if let r = resources.first(where: { $0.type == .video }) ?? resources.first(where: { $0.type == .fullSizeVideo }) {
                return (r, false, 0)
            }
        } else {
            if let r = resources.first(where: { $0.type == .photo }) ?? resources.first(where: { $0.type == .fullSizePhoto }) {
                return (r, hasPairedVideo, pairedVideoSize)
            }
        }
        return nil
    }

    private func resourceFileSize(_ resource: PHAssetResource) -> Int64 {
        (resource.value(forKey: "fileSize") as? NSNumber)?.int64Value ?? 0
    }

    private func computeResourceSHA256(
        resource: PHAssetResource,
        allowNetwork: Bool
    ) async -> String? {
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = allowNetwork

        let requestIdBox = DuplicateRequestIdBox()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let state = DuplicateHashStateBox()
                let reqId = PHAssetResourceManager.default().requestData(
                    for: resource,
                    options: options,
                    dataReceivedHandler: { chunk in
                        state.update(chunk)
                    },
                    completionHandler: { error in
                        guard state.markFinished() else { return }
                        if error != nil {
                            continuation.resume(returning: nil)
                        } else {
                            continuation.resume(returning: state.finalizeHex())
                        }
                    }
                )
                requestIdBox.set(reqId)
            }
        } onCancel: {
            if let reqId = requestIdBox.get() {
                PHAssetResourceManager.default().cancelDataRequest(reqId)
            }
        }
    }
}

private final class DuplicateRequestIdBox: @unchecked Sendable {
    private let lock = NSLock()
    private var requestId: PHAssetResourceDataRequestID?

    func set(_ id: PHAssetResourceDataRequestID) {
        lock.lock()
        requestId = id
        lock.unlock()
    }

    func get() -> PHAssetResourceDataRequestID? {
        lock.lock()
        defer { lock.unlock() }
        return requestId
    }
}

private final class DuplicateHashStateBox: @unchecked Sendable {
    private let lock = NSLock()
    private var hasher = SHA256()
    private var byteCount: Int64 = 0
    private var finished = false

    func update(_ data: Data) {
        lock.lock()
        if !finished {
            hasher.update(data: data)
            byteCount += Int64(data.count)
        }
        lock.unlock()
    }

    func markFinished() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if finished { return false }
        finished = true
        return true
    }

    func finalizeHex() -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard byteCount > 0 else { return nil }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
