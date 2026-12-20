import Foundation
import Photos

struct AlbumDateChange: Identifiable, Equatable {
    let id: String
    let name: String
    let previous: Date
    let proposed: Date
    let isVideo: Bool

    static func suggestion(id: String, name: String, previous: Date?, isVideo: Bool,
                           weChatOnly: Bool, now: Date = Date(), zone: TimeZone = .current) -> Self? {
        let lower = name.lowercased()
        let weChat = ["wx_camera_", "mmexport", "micromsg.", "微信图片", "微信视频",
                      "img-", "media_", "share_", "sd", "tg-"].contains {
            lower.hasPrefix($0)
        } || (lower.hasPrefix("img") && lower.dropFirst(3).first?.isNumber == true)
        guard !weChatOnly || weChat, let previous,
              let proposed = MediaCreationDateResolver.filenameDate(name, now: now, zone: zone),
              proposed <= now, previous.timeIntervalSince(proposed) >= 86_400 else { return nil }
        return Self(id: id, name: name, previous: previous, proposed: proposed, isVideo: isVideo)
    }

    func matches(_ date: Date?, undo: Bool) -> Bool {
        guard let date else { return false }
        return abs(date.timeIntervalSince(undo ? proposed : previous)) < 1
    }
}

enum AlbumDateRepair {
    enum Failure: Error { case changed, cancelled }

    struct Scan {
        var items: [AlbumDateChange] = []
        var checked = 0
    }

    private static func resources(_ asset: PHAsset) -> [PHAssetResource] {
        let primary: PHAssetResourceType = asset.mediaType == .video ? .video : .photo
        return PHAssetResource.assetResources(for: asset).filter { $0.type == primary }
    }

    static func scan(albumID: String, weChatOnly: Bool) async throws -> Scan {
        let work = Task.detached(priority: .utility) { () throws -> Scan in
            guard let album = PHAssetCollection.fetchAssetCollections(
                withLocalIdentifiers: [albumID], options: nil).firstObject else { throw Failure.changed }
            let assets = PHAsset.fetchAssets(in: album, options: nil)
            let now = Date()
            let zone = TimeZone.current
            var result = Scan()
            for index in 0..<assets.count {
                try Task.checkCancellation()
                autoreleasepool {
                    let asset = assets.object(at: index)
                    guard asset.mediaType == .image || asset.mediaType == .video else { return }
                    result.checked += 1
                    guard asset.canPerform(.properties),
                          let name = resources(asset).first?.originalFilename,
                          let item = AlbumDateChange.suggestion(id: asset.localIdentifier, name: name,
                              previous: asset.creationDate, isVideo: asset.mediaType == .video,
                              weChatOnly: weChatOnly, now: now, zone: zone) else { return }
                    result.items.append(item)
                }
            }
            result.items.sort { $0.previous > $1.previous }
            return result
        }
        return try await withTaskCancellationHandler(operation: {
            try await work.value
        }, onCancel: { work.cancel() })
    }

    static func apply(_ changes: [AlbumDateChange], undo: Bool) async throws {
        try await Task.detached {
            let ids = changes.map(\.id)
            guard !ids.isEmpty, Set(ids).count == ids.count else { throw Failure.changed }
            let fetched = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
            guard fetched.count == ids.count else { throw Failure.changed }
            let byID = Dictionary(uniqueKeysWithValues: changes.map { ($0.id, $0) })
            var validated: [(PHAsset, Date)] = []
            for i in 0..<fetched.count {
                let asset = fetched.object(at: i)
                guard let change = byID[asset.localIdentifier], asset.canPerform(.properties),
                      change.matches(asset.creationDate, undo: undo),
                      resources(asset).first?.originalFilename == change.name else { throw Failure.changed }
                validated.append((asset, undo ? change.previous : change.proposed))
            }
            let updates = validated
            let ok: Bool = await withCheckedContinuation { continuation in
                PHPhotoLibrary.shared().performChanges({
                    for (asset, date) in updates {
                        PHAssetChangeRequest(for: asset).creationDate = date
                    }
                }, completionHandler: { success, error in
                    continuation.resume(returning: success && error == nil)
                })
            }
            guard ok else { throw Failure.cancelled }
        }.value
    }
}
