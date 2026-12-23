import CryptoKit
import Foundation
import ImageIO
import Photos
import UIKit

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
    var pixelHash: String? = nil
    var requiresReview = false
    var modificationDate: Date? = nil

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
    var differentFiles: Bool { items.contains { $0.contentHash != keepItem.contentHash } }
    var requiresReview: Bool { differentFiles || items.contains { $0.requiresReview || $0.isLivePhoto } }
    var suggestedIDs: [String] {
        guard !requiresReview else { return [] }
        return duplicateItems.filter { !$0.isFavorite }.map(\.id)
    }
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
    var groups: [DuplicateGroup]
    let uncheckedCount: Int
    var limitedAccess = false
    var albumUnavailable = false

    var suggestedIDs: Set<String> { Set(groups.flatMap(\.suggestedIDs)) }

    var totalDuplicateItemCount: Int {
        groups.reduce(0) { $0 + $1.duplicateItems.count }
    }

    var totalReclaimableBytes: Int64 {
        groups.reduce(0) { $0 + $1.reclaimableBytes }
    }
}

/// Size and thumbnail matches only nominate candidates. Decisions use the full resources
/// and the current image, or full-resolution pixels for ordinary stills under manual review.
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
        var seen = Set<String>()
        var byHash: [String: [DuplicateAssetDescriptor]] = [:]
        // If only some copies needed a pixel comparison, keep all exact copies together.
        var pixels: [String: String] = [:]
        for item in descriptors where !item.isVideo && !item.isLivePhoto && !item.requiresReview {
            if let key = item.pixelHash, !key.isEmpty { pixels[item.contentHash] = key }
        }
        for item in descriptors where !item.contentHash.isEmpty && seen.insert(item.id).inserted {
            let key = pixels[item.contentHash].map { "pixels|\($0)" } ?? item.contentHash
            byHash[key, default: []].append(item)
        }

        var groups: [DuplicateGroup] = []
        for (hash, rawItems) in byHash where rawItems.count >= 2 {
            let ranked = rawItems.sorted(by: shouldKeepFirst(_:_:))
            let mixed = ranked.contains { $0.contentHash != ranked[0].contentHash }
            groups.append(DuplicateGroup(contentHash: mixed ? hash : ranked[0].contentHash, items: ranked))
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

    private struct Candidate {
        let asset: PHAsset
        let resources: [PHAssetResource]
        let primary: PHAssetResource
        let isLive: Bool
        let size: Int64
        let pairedSize: Int64

        init?(_ asset: PHAsset) {
            let resources = PHAssetResource.assetResources(for: asset)
            let video = asset.mediaType == .video
            guard let primary = resources.first(where: { $0.type == (video ? .video : .photo) })
                    ?? resources.first(where: { $0.type == (video ? .fullSizeVideo : .fullSizePhoto) }) else { return nil }
            let pair = resources.first { $0.type == .pairedVideo || $0.type == .fullSizePairedVideo }
            guard !asset.mediaSubtypes.contains(.photoLive) || pair != nil else { return nil }
            self.asset = asset
            self.primary = primary
            self.resources = resources
            isLive = pair != nil
            size = Self.sizeHint(primary)
            pairedSize = pair.map(Self.sizeHint) ?? 0
        }

        static func sizeHint(_ resource: PHAssetResource) -> Int64 {
            // Some OS versions and cloud placeholders don't expose a size. This is only a hint.
            guard resource.responds(to: NSSelectorFromString("fileSize")) else { return 0 }
            return (resource.value(forKey: "fileSize") as? NSNumber)?.int64Value ?? 0
        }

        var canComparePixels: Bool {
            resources.count == 1 && primary.type == .photo && asset.burstIdentifier == nil &&
                !asset.mediaSubtypes.contains(.photoHDR) && !asset.mediaSubtypes.contains(.photoDepthEffect)
        }

        var family: String {
            "\(asset.mediaType.rawValue)|\(asset.pixelWidth)x\(asset.pixelHeight)|\(isLive)"
        }

        var sizeKey: String? {
            guard size > 0, !isLive || pairedSize > 0 else { return nil }
            return PhotoDuplicateScannerService.makePreFilterKey(
                mediaTypeRawValue: asset.mediaType.rawValue, pixelWidth: asset.pixelWidth,
                pixelHeight: asset.pixelHeight, fileSize: size, pairedVideoSize: pairedSize)
        }
    }

    // A missing size must also nominate known-size peers in the same resolution family.
    static func matchingSizeIndices(_ keys: [String?]) -> Set<Int> {
        guard keys.count > 1 else { return [] }
        if keys.contains(nil) { return Set(keys.indices) }
        let buckets = Dictionary(grouping: keys.indices, by: { keys[$0] })
        return Set(buckets.values.filter { $0.count >= 2 }.flatMap { $0 })
    }

    func scanExactDuplicates(
        scope: DuplicateScanScope,
        mediaScope: DuplicateMediaScope,
        includeICloudDownloads: Bool = false,
        comparePixels: Bool = true,
        onProgress: @escaping @Sendable (DuplicateScanProgress) -> Void
    ) async -> DuplicateScanResult {
        guard let assets = fetchAssets(scope: scope, mediaScope: mediaScope) else {
            return DuplicateScanResult(totalAssetsScanned: 0, candidateAssetsChecked: 0,
                                       groups: [], uncheckedCount: 0, albumUnavailable: true)
        }
        let total = assets.count
        var unchecked = 0
        var families = [String: [Candidate]]()
        var candidates = [(item: Candidate, pixels: Bool)]()
        var descriptors = [DuplicateAssetDescriptor]()
        var counted = Set<String>()
        var confirmed = Set<String>()
        func progress(_ title: String, _ count: Int, _ length: Int) {
            onProgress(DuplicateScanProgress(phaseTitle: title, processedCount: count, totalCount: max(1, length),
                                             candidateCount: candidates.count, foundGroupCount: confirmed.count))
        }
        for i in 0..<total {
            if Task.isCancelled { break }
            if i % 200 == 0 { progress("读取照片和视频", i, total) }
            if let item = autoreleasepool(invoking: { Candidate(assets.object(at: i)) }) {
                families[item.family, default: []].append(item)
            } else {
                unchecked += 1
            }
        }

        var processed = 0
        for family in families.values {
            if Task.isCancelled { break }
            let exact = Self.matchingSizeIndices(family.map(\.sizeKey))
            var pixelIndices = Set<Int>()
            let stills = family.indices.filter { family[$0].canComparePixels }
            if comparePixels && stills.count > 1 {
                var buckets = [UInt32: [Int]]()
                for i in stills {
                    if Task.isCancelled { break }
                    if processed % 20 == 0 { progress("查找重复保存的照片", processed, total) }
                    processed += 1
                    // These small previews only save I/O. A match can never authorize deletion.
                    let asset = family[i].asset
                    var keys = autoreleasepool { previewKeys(for: asset) }
                    if keys == nil, let (data, _) = await currentImage(asset, network: includeICloudDownloads) {
                        keys = autoreleasepool { DuplicateImageFingerprint.previewKeys(data) }
                    }
                    if let keys {
                        for key in keys { buckets[key, default: []].append(i) }
                    } else if !exact.contains(i) {
                        unchecked += 1
                    }
                }
                for peers in buckets.values where peers.count > 1 { pixelIndices.formUnion(peers) }
                processed += family.count - stills.count
            } else {
                processed += family.count
            }
            for i in family.indices where exact.contains(i) || pixelIndices.contains(i) {
                candidates.append((family[i], pixelIndices.contains(i)))
            }
        }
        families.removeAll()
        for (index, candidate) in candidates.enumerated() {
            if Task.isCancelled { break }
            if index % 3 == 0 { progress("核验完整原件和画面", index, candidates.count) }
            guard let item = await verify(candidate.item, comparePixels: candidate.pixels, network: includeICloudDownloads) else {
                unchecked += 1
                continue
            }
            descriptors.append(item)
            let key = item.pixelHash ?? item.contentHash
            if !counted.insert(key).inserted { confirmed.insert(key) }
        }
        return DuplicateScanResult(totalAssetsScanned: total, candidateAssetsChecked: candidates.count,
                                   groups: Self.buildExactDuplicateGroups(from: descriptors), uncheckedCount: unchecked,
                                   limitedAccess: PHPhotoLibrary.authorizationStatus(for: .readWrite) == .limited)
    }

    private func previewKeys(for asset: PHAsset) -> [UInt32]? {
        let options = PHImageRequestOptions()
        options.isSynchronous = true
        options.deliveryMode = .highQualityFormat
        options.version = .current
        options.isNetworkAccessAllowed = false
        var keys: [UInt32]?
        PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 96, height: 96),
                                              contentMode: .aspectFit, options: options) { image, _ in
            if let cgImage = image?.cgImage { keys = DuplicateImageFingerprint.previewKeys(cgImage) }
        }
        return keys
    }

    private func verify(_ candidate: Candidate, comparePixels: Bool, network: Bool) async -> DuplicateAssetDescriptor? {
        let asset = candidate.asset
        var resources = [DuplicateResourceDigest]()
        for resource in candidate.resources {
            guard !Task.isCancelled,
                  let digest = await computeResourceSHA256(resource: resource, allowNetwork: network) else { return nil }
            resources.append(digest)
        }
        var current: String?
        var pixels: String?
        if asset.mediaType == .image {
            guard !Task.isCancelled, let (data, orientation) = await currentImage(asset, network: network) else { return nil }
            let digest = DuplicateImageFingerprint.digest(data)
            current = "\(orientation.rawValue)|\(digest)"
            if comparePixels && candidate.canComparePixels && resources.first?.hash == digest {
                pixels = autoreleasepool { DuplicateImageFingerprint.pixels(data, orientation: orientation) }
            }
        }
        guard let signature = DuplicateResourceDigest.signature(resources, currentImage: current,
                isVideo: asset.mediaType == .video, isLive: candidate.isLive,
                width: asset.pixelWidth, height: asset.pixelHeight) else { return nil }
        return DuplicateAssetDescriptor(id: asset.localIdentifier, fileName: candidate.primary.originalFilename,
            fileSize: resources.reduce(0) { $0 + $1.byteCount }, pixelWidth: asset.pixelWidth,
            pixelHeight: asset.pixelHeight, isVideo: asset.mediaType == .video, isLivePhoto: candidate.isLive,
            isFavorite: asset.isFavorite, creationDate: asset.creationDate, contentHash: signature,
            pixelHash: pixels, requiresReview: resources.count > 1 || asset.burstIdentifier != nil,
            modificationDate: asset.modificationDate)
    }

    private func currentImage(_ asset: PHAsset, network: Bool) async -> (Data, CGImagePropertyOrientation)? {
        let options = PHImageRequestOptions()
        options.version = .current
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = network
        let request = DuplicateRequestIdBox()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let id = PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) {
                    data, _, orientation, info in
                    guard let data, !data.isEmpty, info?[PHImageErrorKey] == nil,
                          info?[PHImageCancelledKey] as? Bool != true,
                          info?[PHImageResultIsDegradedKey] as? Bool != true else {
                        continuation.resume(returning: nil)
                        return
                    }
                    continuation.resume(returning: (data, orientation))
                }
                request.set { PHImageManager.default().cancelImageRequest(id) }
            }
        } onCancel: { request.cancel() }
    }

    enum CleanupError: LocalizedError {
        case changed
        var errorDescription: String? { "照片已更改、无法读取或保留项已移除。本次未删除，请重新扫描。" }
    }

    static func itemsToVerify(groups: [DuplicateGroup], deleting ids: Set<String>) throws -> [DuplicateAssetDescriptor] {
        var verifiedIDs = Set<String>()
        var items = [DuplicateAssetDescriptor]()
        for group in groups where group.items.contains(where: { ids.contains($0.id) }) {
            guard group.items.contains(where: { !ids.contains($0.id) }) else { throw CleanupError.changed }
            for item in group.items {
                guard verifiedIDs.insert(item.id).inserted else { throw CleanupError.changed }
                items.append(item)
            }
        }
        guard !ids.isEmpty, ids.isSubset(of: verifiedIDs) else { throw CleanupError.changed }
        return items
    }

    // Re-read the selected originals AND retained peers before asking Photos to delete anything.
    func deleteAssets(groups: [DuplicateGroup], selected: Set<String>, network: Bool) async throws -> Int {
        let items = try Self.itemsToVerify(groups: groups, deleting: selected)
        let options = PHFetchOptions()
        options.includeAllBurstAssets = true
        let ids = items.map(\.id)
        let expected = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: options)
        guard fetched.count == items.count else { throw CleanupError.changed }
        for index in 0..<fetched.count {
            let asset = fetched.object(at: index)
            guard let old = expected[asset.localIdentifier], let candidate = Candidate(asset),
                  let new = await verify(candidate, comparePixels: false, network: network),
                  new.contentHash == old.contentHash, new.isFavorite == old.isFavorite,
                  new.modificationDate == old.modificationDate else { throw CleanupError.changed }
        }
        let refreshed = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: options)
        guard refreshed.count == items.count else { throw CleanupError.changed }
        var targets = [PHAsset]()
        for index in 0..<refreshed.count {
            let asset = refreshed.object(at: index)
            guard let old = expected[asset.localIdentifier], asset.modificationDate == old.modificationDate,
                  asset.isFavorite == old.isFavorite else { throw CleanupError.changed }
            if selected.contains(asset.localIdentifier) { targets.append(asset) }
        }
        guard targets.count == selected.count else { throw CleanupError.changed }
        try Task.checkCancellation()
        try await PHPhotoLibrary.shared().performChanges { [targets] in
            PHAssetChangeRequest.deleteAssets(targets as NSArray)
        }
        return targets.count
    }

    // MARK: - Private Helpers

    private func fetchAssets(
        scope: DuplicateScanScope,
        mediaScope: DuplicateMediaScope
    ) -> PHFetchResult<PHAsset>? {
        let options = PHFetchOptions()
        options.includeAllBurstAssets = true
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
            return nil
        }
    }

    private func computeResourceSHA256(
        resource: PHAssetResource,
        allowNetwork: Bool
    ) async -> DuplicateResourceDigest? {
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = allowNetwork
        let expected = Candidate.sizeHint(resource)
        let type = resource.type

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
                            continuation.resume(returning: state.finalize(type: type, expected: expected))
                        }
                    }
                )
                requestIdBox.set { PHAssetResourceManager.default().cancelDataRequest(reqId) }
            }
        } onCancel: { requestIdBox.cancel() }
    }
}

private final class DuplicateRequestIdBox: @unchecked Sendable {
    private let lock = NSLock()
    private var cancellation: (() -> Void)?
    private var cancelled = false

    func set(_ action: @escaping () -> Void) {
        lock.lock()
        let alreadyCancelled = cancelled
        if !alreadyCancelled { cancellation = action }
        lock.unlock()
        if alreadyCancelled { action() }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let action = cancellation
        cancellation = nil
        lock.unlock()
        action?()
    }
}

final class DuplicateHashStateBox: @unchecked Sendable {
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

    func finalize(type: PHAssetResourceType, expected: Int64) -> DuplicateResourceDigest? {
        lock.lock()
        defer { lock.unlock() }
        guard finished, byteCount > 0, expected <= 0 || byteCount == expected else { return nil }
        let digest = hasher.finalize()
        return DuplicateResourceDigest(type: type, byteCount: byteCount, hash: Data(digest).base64EncodedString())
    }
}
