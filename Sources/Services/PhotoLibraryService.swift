import Foundation
import Photos
import UIKit

final class PhotoLibraryService {
    private let imageManager = PHCachingImageManager()

    func currentAuthorizationStatus() -> PHAuthorizationStatus {
        PHPhotoLibrary.authorizationStatus(for: .readWrite)
    }

    func requestAuthorization() async -> PHAuthorizationStatus {
        await PHPhotoLibrary.requestAuthorization(for: .readWrite)
    }

    func fetchAlbums() -> [AlbumItem] {
        var result: [AlbumItem] = []
        var seenIds = Set<String>()

        let smartSubtypes: [PHAssetCollectionSubtype] = [
            .smartAlbumUserLibrary,
            .smartAlbumFavorites,
            .smartAlbumVideos,
            .smartAlbumScreenshots,
            .smartAlbumSelfPortraits,
            .smartAlbumLivePhotos
        ]

        for subtype in smartSubtypes {
            let collections = PHAssetCollection.fetchAssetCollections(
                with: .smartAlbum,
                subtype: subtype,
                options: nil
            )
            collections.enumerateObjects { collection, _, _ in
                guard !seenIds.contains(collection.localIdentifier) else { return }
                if let item = self.buildAlbumItem(from: collection, category: .smart) {
                    seenIds.insert(collection.localIdentifier)
                    result.append(item)
                }
            }
        }

        let userCollections = PHAssetCollection.fetchAssetCollections(
            with: .album,
            subtype: .any,
            options: nil
        )
        var userItems: [AlbumItem] = []
        userCollections.enumerateObjects { collection, _, _ in
            guard !seenIds.contains(collection.localIdentifier) else { return }
            if let item = self.buildAlbumItem(from: collection, category: .user) {
                seenIds.insert(collection.localIdentifier)
                userItems.append(item)
            }
        }
        userItems.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }

        result.append(contentsOf: userItems)
        return result
    }

    /// Fetches items in Apple's native "Recently Saved / Added" order (newest saved first),
    /// regardless of EXIF creationDate so downloaded older photos/videos always appear at the top.
    func fetchRecentlySavedAssets(
        mediaFilter: MediaFilterMode,
        limit: Int
    ) -> (items: [RecentAssetItem], totalCount: Int) {
        let collections = PHAssetCollection.fetchAssetCollections(
            with: .smartAlbum,
            subtype: .smartAlbumUserLibrary,
            options: nil
        )
        guard let library = collections.firstObject else {
            return ([], 0)
        }
        return fetchRecentAssetItems(in: library, mediaFilter: mediaFilter, limit: limit)
    }

    func fetchAssets(
        inAlbumId albumId: String,
        mediaFilter: MediaFilterMode,
        limit: Int
    ) -> (items: [RecentAssetItem], totalCount: Int) {
        let collections = PHAssetCollection.fetchAssetCollections(
            withLocalIdentifiers: [albumId],
            options: nil
        )
        guard let collection = collections.firstObject else {
            return ([], 0)
        }
        return fetchRecentAssetItems(in: collection, mediaFilter: mediaFilter, limit: limit)
    }

    private func fetchRecentAssetItems(
        in collection: PHAssetCollection,
        mediaFilter: MediaFilterMode,
        limit: Int
    ) -> (items: [RecentAssetItem], totalCount: Int) {
        let fetchOptions = PHFetchOptions()
        // Intentionally leave sortDescriptors nil so PhotoKit preserves native insertion/saved order.
        switch mediaFilter {
        case .all:
            fetchOptions.predicate = NSPredicate(
                format: "mediaType == %d || mediaType == %d",
                PHAssetMediaType.image.rawValue,
                PHAssetMediaType.video.rawValue
            )
        case .photosOnly:
            fetchOptions.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        case .videosOnly:
            fetchOptions.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.video.rawValue)
        }

        let fetched = PHAsset.fetchAssets(in: collection, options: fetchOptions)
        let total = fetched.count
        guard total > 0 else { return ([], 0) }

        let countToRead = min(total, max(1, limit))
        var items: [RecentAssetItem] = []
        items.reserveCapacity(countToRead)

        // PhotoKit returns native saved order ascending (oldest saved -> newest saved), so iterate backwards.
        for offset in 0..<countToRead {
            let asset = fetched.object(at: total - 1 - offset)
            items.append(RecentAssetItem(
                id: asset.localIdentifier,
                isVideo: asset.mediaType == .video,
                duration: asset.duration,
                creationDate: asset.creationDate
            ))
        }

        return (items, total)
    }

    func fetchThumbnail(forAssetId assetId: String, targetSize: CGSize) async -> UIImage? {
        let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: [assetId], options: nil)
        guard let asset = fetchResult.firstObject else { return nil }

        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        options.isSynchronous = false

        return await withCheckedContinuation { continuation in
            var hasResumed = false
            imageManager.requestImage(
                for: asset,
                targetSize: targetSize,
                contentMode: .aspectFill,
                options: options
            ) { image, info in
                let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                let isCancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
                let hasError = info?[PHImageErrorKey] != nil

                if !hasResumed && (!isDegraded || isCancelled || hasError) {
                    hasResumed = true
                    continuation.resume(returning: image)
                }
            }
        }
    }

    private func buildAlbumItem(from collection: PHAssetCollection, category: AlbumCategory) -> AlbumItem? {
        let fetchOptions = PHFetchOptions()
        // Keep sortDescriptors nil so smartAlbumUserLibrary & user albums reflect native saved/custom order.
        fetchOptions.predicate = NSPredicate(
            format: "mediaType == %d || mediaType == %d",
            PHAssetMediaType.image.rawValue,
            PHAssetMediaType.video.rawValue
        )

        let assets = PHAsset.fetchAssets(in: collection, options: fetchOptions)
        guard assets.count > 0 else { return nil }

        let title = (collection.localizedTitle?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
            $0.isEmpty ? nil : $0
        } ?? "未命名相簿"

        // Use lastObject so the album cover shows the most recently saved item.
        return AlbumItem(
            id: collection.localIdentifier,
            title: title,
            assetCount: assets.count,
            category: category,
            coverAssetId: assets.lastObject?.localIdentifier
        )
    }
}
