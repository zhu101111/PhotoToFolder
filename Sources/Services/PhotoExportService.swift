import Foundation
import Photos
import UIKit
import UniformTypeIdentifiers

enum PhotoExportError: LocalizedError {
    case folderAccessDenied
    case noResourcesAvailable
    case outOfDiskSpace

    var errorDescription: String? {
        switch self {
        case .folderAccessDenied:
            return "无法获取目标文件夹的写入权限（如刚重新插拔 U 盘，请点击更换并重新选择该文件夹）。"
        case .noResourcesAvailable:
            return "该条目未找到可导出的原始文件资源。"
        case .outOfDiskSpace:
            return "目标位置可用空间不足，已安全暂停并保存进度。"
        }
    }
}

final class ExportControlHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var requestedStopReason: ExportStopReason?
    private var activeRequestID: PHAssetResourceDataRequestID?

    func requestStop(_ reason: ExportStopReason) {
        let idToCancel: PHAssetResourceDataRequestID?
        lock.lock()
        if requestedStopReason == nil {
            requestedStopReason = reason
        }
        idToCancel = activeRequestID
        lock.unlock()

        if let idToCancel {
            PHAssetResourceManager.default().cancelDataRequest(idToCancel)
        }
    }

    var stopReason: ExportStopReason? {
        lock.lock()
        defer { lock.unlock() }
        return requestedStopReason
    }

    func setActiveRequestID(_ id: PHAssetResourceDataRequestID?) {
        let shouldCancelImmediately: Bool
        lock.lock()
        activeRequestID = id
        shouldCancelImmediately = (id != nil && requestedStopReason != nil)
        lock.unlock()

        if shouldCancelImmediately, let id {
            PHAssetResourceManager.default().cancelDataRequest(id)
        }
    }
}

final class PhotoExportService {
    private let fileManager: FileManager

    init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    // MARK: - Preflight Estimate

    func estimatePreflight(
        source: ExportSource,
        destinationRootURL: URL,
        options: ExportOptions
    ) -> ExportPreflightEstimate? {
        let hasAccess = destinationRootURL.startAccessingSecurityScopedResource()
        guard hasAccess else { return nil }
        defer { destinationRootURL.stopAccessingSecurityScopedResource() }

        let manifest = SyncManifestStore.load(from: destinationRootURL, fileManager: fileManager)
        let workItems = resolveWorkItems(for: source, options: options, manifest: manifest)

        var alreadyExported = 0
        var pending = 0
        var estimatedBytes: Int64 = 0

        for item in workItems {
            let resources = Self.selectResources(for: item.asset, options: options)
            guard !resources.isEmpty else { continue }

            var allResourcesSynced = options.incrementalSkip
            var itemPendingBytes: Int64 = 0

            for resource in resources {
                let tag = Self.resourceTag(for: resource.type)
                let key = SyncManifest.recordKey(
                    scopeId: item.scopeId,
                    assetId: item.asset.localIdentifier,
                    resourceTag: tag
                )
                if options.incrementalSkip,
                   manifest.existingValidFileURL(forKey: key, in: destinationRootURL, fileManager: fileManager) != nil {
                    continue
                }
                allResourcesSynced = false
                itemPendingBytes += Self.estimatedFileSize(for: resource)
            }

            if allResourcesSynced {
                alreadyExported += 1
            } else {
                pending += 1
                estimatedBytes += itemPendingBytes
            }
        }

        let availableBytes = Self.availableDiskCapacity(for: destinationRootURL)
        return ExportPreflightEstimate(
            totalMatchingAssets: workItems.count,
            alreadyExportedAssets: alreadyExported,
            pendingAssets: pending,
            estimatedPendingBytes: estimatedBytes,
            availableDestinationBytes: availableBytes
        )
    }

    // MARK: - Export Execution

    func export(
        source: ExportSource,
        to destinationRootURL: URL,
        options: ExportOptions,
        control: ExportControlHandle,
        onProgress: @escaping @Sendable (ExportProgress) -> Void
    ) async throws -> ExportSummary {
        let startTime = Date()

        let hasAccess = destinationRootURL.startAccessingSecurityScopedResource()
        guard hasAccess else {
            throw PhotoExportError.folderAccessDenied
        }
        defer {
            destinationRootURL.stopAccessingSecurityScopedResource()
        }

        // Clean orphaned temp files left over from any previous interrupted run.
        let cleanedTempCount = FilenameSanitizer.cleanupOrphanedTempFiles(
            in: destinationRootURL,
            fileManager: fileManager
        )

        var manifest = SyncManifestStore.load(from: destinationRootURL, fileManager: fileManager)
        let workItems = resolveWorkItems(for: source, options: options, manifest: manifest)

        // Persist any newly resolved album->folder mappings for stable incremental sync across renames.
        for item in workItems {
            if let mapping = item.albumFolderMapping {
                manifest.albumFolderNames[mapping.albumId] = mapping.folderName
            }
        }

        var progress = ExportProgress()
        progress.totalAssets = workItems.count
        progress.cleanedTempFiles = cleanedTempCount
        onProgress(progress)

        var failures: [ExportFailure] = []
        var writesSinceCompact = 0
        var stopReason: ExportStopReason = .completed
        let totalPendingEstimatedBytes: Int64 = workItems.reduce(0) { acc, item in
            let res = Self.selectResources(for: item.asset, options: options)
            return acc + res.reduce(0) { $0 + Self.estimatedFileSize(for: $1) }
        }

        var lastProgressEmit = Date.distantPast
        let emitProgress: (ExportProgress, Bool) -> Void = { current, force in
            let now = Date()
            if force || now.timeIntervalSince(lastProgressEmit) >= 0.12 {
                lastProgressEmit = now
                onProgress(current)
            }
        }

        outerLoop: for (index, item) in workItems.enumerated() {
            if let requested = control.stopReason {
                stopReason = requested
                break outerLoop
            }

            let targetDirURL: URL
            if item.relativeFolder.isEmpty {
                targetDirURL = destinationRootURL
            } else {
                targetDirURL = destinationRootURL.appendingPathComponent(item.relativeFolder, isDirectory: true)
                do {
                    try fileManager.createDirectory(at: targetDirURL, withIntermediateDirectories: true)
                } catch {
                    if Self.isOutOfDiskSpaceError(error) {
                        stopReason = .outOfDiskSpace
                        break outerLoop
                    }
                    throw error
                }
            }

            progress.currentAlbumName = item.displayGroupName
            let resources = Self.selectResources(for: item.asset, options: options)

            if resources.isEmpty {
                progress.failedFiles += 1
                failures.append(ExportFailure(
                    albumId: item.scopeId,
                    albumName: item.displayGroupName,
                    assetId: item.asset.localIdentifier,
                    fileName: "条目 #\(index + 1)",
                    reason: PhotoExportError.noResourcesAvailable.localizedDescription
                ))
                progress.processedAssets += 1
                progress.currentFileFraction = 0
                emitProgress(progress, true)
                continue
            }

            for resource in resources {
                if let requested = control.stopReason {
                    stopReason = requested
                    break outerLoop
                }

                let resourceTag = Self.resourceTag(for: resource.type)
                let key = SyncManifest.recordKey(
                    scopeId: item.scopeId,
                    assetId: item.asset.localIdentifier,
                    resourceTag: resourceTag
                )

                let fallbackExt = Self.preferredExtension(for: resource, mediaType: item.asset.mediaType)
                let fallbackStem = "MEDIA_\(index + 1)"
                let sanitizedName = FilenameSanitizer.sanitizeFileName(
                    resource.originalFilename,
                    fallbackStem: fallbackStem,
                    fallbackExtension: fallbackExt
                )
                let preferredFileName = options.preserveOrderWithNumberPrefix
                    ? FilenameSanitizer.numberedFileName(
                        sanitizedName,
                        oneBasedIndex: index + 1,
                        totalCount: workItems.count
                    )
                    : sanitizedName

                progress.currentFileName = preferredFileName
                progress.currentFileFraction = 0
                progress.currentFileBytesWritten = 0
                progress.currentFileExpectedBytes = Self.estimatedFileSize(for: resource)

                if options.incrementalSkip,
                   manifest.existingValidFileURL(forKey: key, in: destinationRootURL, fileManager: fileManager) != nil {
                    progress.skippedFiles += 1
                    emitProgress(progress, false)
                    continue
                }

                emitProgress(progress, true)

                do {
                    let destinationURL = FilenameSanitizer.uniqueDestinationURL(
                        in: targetDirURL,
                        preferredFileName: preferredFileName,
                        fileManager: fileManager
                    )

                    let expectedBytes = Self.estimatedFileSize(for: resource)
                    let baseTotalBytes = progress.totalBytesWritten
                    let snapshotProgress = progress

                    let fileDateToApply: Date? = (options.fileDateStrategy == .originalCreationDate)
                        ? item.asset.creationDate
                        : nil

                    let bytesWritten = try await writeResourceStreaming(
                        resource,
                        to: destinationURL,
                        expectedBytes: expectedBytes,
                        creationDate: fileDateToApply,
                        allowNetworkAccess: options.allowNetworkAccess,
                        control: control
                    ) { fileFraction, fileWrittenBytes in
                        var live = snapshotProgress
                        live.currentFileFraction = fileFraction
                        live.currentFileBytesWritten = fileWrittenBytes
                        live.currentFileExpectedBytes = expectedBytes
                        let currentTotal = baseTotalBytes + fileWrittenBytes
                        live.totalBytesWritten = currentTotal

                        let elapsed = max(0.5, Date().timeIntervalSince(startTime))
                        let speed = Double(currentTotal) / elapsed
                        live.bytesPerSecond = speed
                        if speed > 10_000, totalPendingEstimatedBytes > currentTotal {
                            live.estimatedRemainingSeconds = Double(totalPendingEstimatedBytes - currentTotal) / speed
                        }
                        emitProgress(live, false)
                    }

                    let relativePath = item.relativeFolder.isEmpty
                        ? destinationURL.lastPathComponent
                        : "\(item.relativeFolder)/\(destinationURL.lastPathComponent)"

                    let record = SyncRecord(
                        albumId: item.scopeId,
                        assetId: item.asset.localIdentifier,
                        resourceTag: resourceTag,
                        relativePath: relativePath,
                        fileSize: bytesWritten,
                        exportedAt: Date()
                    )
                    manifest.upsert(record)
                    // Per-file WAL write ensures zero duplicate re-exports after any crash or kill.
                    try? SyncManifestStore.appendWALRecord(
                        record,
                        folderMapping: item.albumFolderMapping,
                        to: destinationRootURL,
                        fileManager: fileManager
                    )

                    progress.exportedFiles += 1
                    progress.totalBytesWritten = baseTotalBytes + bytesWritten
                    progress.currentFileFraction = 1.0
                    progress.currentFileBytesWritten = bytesWritten

                    let elapsed = max(0.5, Date().timeIntervalSince(startTime))
                    progress.bytesPerSecond = Double(progress.totalBytesWritten) / elapsed
                    if progress.bytesPerSecond > 10_000, totalPendingEstimatedBytes > progress.totalBytesWritten {
                        progress.estimatedRemainingSeconds = Double(totalPendingEstimatedBytes - progress.totalBytesWritten) / progress.bytesPerSecond
                    } else {
                        progress.estimatedRemainingSeconds = nil
                    }

                    writesSinceCompact += 1
                    if writesSinceCompact >= 50 {
                        try? SyncManifestStore.save(manifest, to: destinationRootURL, fileManager: fileManager)
                        writesSinceCompact = 0
                    }
                } catch is CancellationError {
                    stopReason = control.stopReason ?? .userCancelled
                    break outerLoop
                } catch PhotoExportError.outOfDiskSpace {
                    stopReason = .outOfDiskSpace
                    break outerLoop
                } catch {
                    if Self.isOutOfDiskSpaceError(error) {
                        stopReason = .outOfDiskSpace
                        break outerLoop
                    }
                    if let requested = control.stopReason {
                        stopReason = requested
                        break outerLoop
                    }
                    progress.failedFiles += 1
                    failures.append(ExportFailure(
                        albumId: item.scopeId,
                        albumName: item.displayGroupName,
                        assetId: item.asset.localIdentifier,
                        fileName: preferredFileName,
                        reason: Self.friendlyErrorReason(error)
                    ))
                }
            }

            progress.processedAssets += 1
            progress.currentFileFraction = 0
            emitProgress(progress, true)
        }

        // Compact WAL into the primary manifest with backup on every exit path.
        try? SyncManifestStore.save(manifest, to: destinationRootURL, fileManager: fileManager)

        return ExportSummary(
            totalAssets: progress.totalAssets,
            processedAssets: progress.processedAssets,
            exportedFiles: progress.exportedFiles,
            skippedFiles: progress.skippedFiles,
            failedFiles: progress.failedFiles,
            totalBytesWritten: progress.totalBytesWritten,
            durationSeconds: Date().timeIntervalSince(startTime),
            stopReason: stopReason,
            cleanedTempFiles: cleanedTempCount,
            failures: failures
        )
    }

    // MARK: - Streaming Write with Instant Cancel

    private func writeResourceStreaming(
        _ resource: PHAssetResource,
        to destinationURL: URL,
        expectedBytes: Int64,
        creationDate: Date?,
        allowNetworkAccess: Bool,
        control: ExportControlHandle,
        onFileProgress: @escaping @Sendable (Double, Int64) -> Void
    ) async throws -> Int64 {
        if control.stopReason != nil || Task.isCancelled {
            throw CancellationError()
        }

        let directory = destinationURL.deletingLastPathComponent()
        let tempURL = directory.appendingPathComponent(
            "\(FilenameSanitizer.tempFilePrefix)\(UUID().uuidString)_\(destinationURL.lastPathComponent)"
        )

        guard fileManager.createFile(atPath: tempURL.path, contents: nil) else {
            throw PhotoExportError.folderAccessDenied
        }

        let fileHandle: FileHandle
        do {
            fileHandle = try FileHandle(forWritingTo: tempURL)
        } catch {
            try? fileManager.removeItem(at: tempURL)
            throw error
        }

        let requestOptions = PHAssetResourceRequestOptions()
        requestOptions.isNetworkAccessAllowed = allowNetworkAccess

        let state = StreamWriteState(fileHandle: fileHandle, expectedBytes: expectedBytes)
        requestOptions.progressHandler = { cloudProgress in
            // Reflect iCloud download progress before local chunk streaming begins.
            if state.bytesWritten == 0 {
                onFileProgress(min(0.95, max(0.0, cloudProgress)), 0)
            }
        }

        let manager = PHAssetResourceManager.default()
        defer {
            control.setActiveRequestID(nil)
        }

        do {
            let writtenBytes: Int64 = try await withCheckedThrowingContinuation { continuation in
                let requestID = manager.requestData(
                    for: resource,
                    options: requestOptions,
                    dataReceivedHandler: { chunk in
                        if control.stopReason != nil {
                            if let id = state.requestID {
                                manager.cancelDataRequest(id)
                            }
                            return
                        }
                        do {
                            let (totalWritten, fraction) = try state.append(chunk)
                            onFileProgress(fraction, totalWritten)
                        } catch {
                            state.recordWriteError(error)
                            if let id = state.requestID {
                                manager.cancelDataRequest(id)
                            }
                        }
                    },
                    completionHandler: { error in
                        control.setActiveRequestID(nil)
                        let result = state.finish(photoKitError: error, stopReason: control.stopReason)
                        switch result {
                        case .success(let bytes):
                            continuation.resume(returning: bytes)
                        case .failure(let err):
                            continuation.resume(throwing: err)
                        }
                    }
                )
                state.setRequestID(requestID)
                control.setActiveRequestID(requestID)
            }

            if control.stopReason != nil || Task.isCancelled {
                try? fileManager.removeItem(at: tempURL)
                throw CancellationError()
            }

            try fileManager.moveItem(at: tempURL, to: destinationURL)

            if let date = creationDate {
                try? fileManager.setAttributes(
                    [.creationDate: date, .modificationDate: date],
                    ofItemAtPath: destinationURL.path
                )
            }

            return writtenBytes
        } catch {
            try? fileManager.removeItem(at: tempURL)
            if Self.isOutOfDiskSpaceError(error) {
                throw PhotoExportError.outOfDiskSpace
            }
            throw error
        }
    }

    // MARK: - Work Item Resolution

    private struct ExportWorkItem {
        let scopeId: String
        let displayGroupName: String
        let relativeFolder: String
        let asset: PHAsset
        let albumFolderMapping: (albumId: String, folderName: String)?
    }

    private func resolveWorkItems(
        for source: ExportSource,
        options: ExportOptions,
        manifest: SyncManifest
    ) -> [ExportWorkItem] {
        var items: [ExportWorkItem] = []

        switch source {
        case .albums(let albumIds):
            var usedFolderNames = Set<String>()
            for albumId in albumIds {
                let fetch = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [albumId], options: nil)
                guard let collection = fetch.firstObject else { continue }

                let title = (collection.localizedTitle?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
                    $0.isEmpty ? nil : $0
                } ?? "未命名相簿"

                let albumFolderName: String = {
                    if let existing = manifest.albumFolderNames[albumId], !existing.isEmpty {
                        usedFolderNames.insert(existing.lowercased())
                        return existing
                    }
                    let base = FilenameSanitizer.sanitizeFolderName(title)
                    var candidate = base
                    var suffix = 2
                    while usedFolderNames.contains(candidate.lowercased()) {
                        candidate = "\(base)_\(suffix)"
                        suffix += 1
                    }
                    usedFolderNames.insert(candidate.lowercased())
                    return candidate
                }()

                let assets = fetchAssets(in: collection, mediaFilter: options.mediaFilter)
                for asset in assets {
                    let (scopeId, relativeFolder, mapping) = resolvedDestination(
                        mode: options.organizationMode,
                        albumId: albumId,
                        albumFolderName: albumFolderName,
                        creationDate: asset.creationDate
                    )
                    items.append(ExportWorkItem(
                        scopeId: scopeId,
                        displayGroupName: options.organizationMode == .byAlbum ? title : (relativeFolder.isEmpty ? "目标文件夹" : relativeFolder),
                        relativeFolder: relativeFolder,
                        asset: asset,
                        albumFolderMapping: mapping
                    ))
                }
            }

        case .pickedAssets(let assetIds, let folderName):
            let cleanFolder = FilenameSanitizer.sanitizeFolderName(folderName, fallback: "自选导出")
            let fetch = PHAsset.fetchAssets(withLocalIdentifiers: assetIds, options: nil)
            var assetMap: [String: PHAsset] = [:]
            fetch.enumerateObjects { asset, _, _ in
                if Self.matches(asset: asset, filter: options.mediaFilter) {
                    assetMap[asset.localIdentifier] = asset
                }
            }
            for id in assetIds {
                guard let asset = assetMap[id] else { continue }
                let (scopeId, relativeFolder, _) = resolvedDestination(
                    mode: options.organizationMode,
                    albumId: "picked::\(cleanFolder)",
                    albumFolderName: cleanFolder,
                    creationDate: asset.creationDate
                )
                items.append(ExportWorkItem(
                    scopeId: scopeId,
                    displayGroupName: relativeFolder.isEmpty ? "目标文件夹" : relativeFolder,
                    relativeFolder: relativeFolder,
                    asset: asset,
                    albumFolderMapping: nil
                ))
            }

        case .retryItems(let targets):
            let ids = targets.map(\.assetId)
            let fetch = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
            var assetMap: [String: PHAsset] = [:]
            fetch.enumerateObjects { asset, _, _ in
                assetMap[asset.localIdentifier] = asset
            }
            for target in targets {
                guard let asset = assetMap[target.assetId] else { continue }
                let folder: String
                if options.organizationMode == .flat {
                    folder = ""
                } else if options.organizationMode == .byYearMonth {
                    folder = FilenameSanitizer.yearMonthFolderName(for: asset.creationDate)
                } else {
                    folder = manifest.albumFolderNames[target.albumId]
                        ?? FilenameSanitizer.sanitizeFolderName(target.albumName)
                }
                items.append(ExportWorkItem(
                    scopeId: target.albumId,
                    displayGroupName: target.albumName,
                    relativeFolder: folder,
                    asset: asset,
                    albumFolderMapping: nil
                ))
            }
        }

        // Deduplicate by (scopeId, assetId) when using byYearMonth or flat across overlapping albums.
        if options.organizationMode != .byAlbum {
            var seen = Set<String>()
            items = items.filter { item in
                let dedupKey = "\(item.scopeId)::\(item.asset.localIdentifier)"
                if seen.contains(dedupKey) { return false }
                seen.insert(dedupKey)
                return true
            }
        }

        return items
    }

    private func resolvedDestination(
        mode: FolderOrganizationMode,
        albumId: String,
        albumFolderName: String,
        creationDate: Date?
    ) -> (scopeId: String, relativeFolder: String, mapping: (albumId: String, folderName: String)?) {
        switch mode {
        case .byAlbum:
            let mapping: (String, String)? = albumId.hasPrefix("picked::") ? nil : (albumId, albumFolderName)
            return (albumId, albumFolderName, mapping)
        case .byYearMonth:
            let ym = FilenameSanitizer.yearMonthFolderName(for: creationDate)
            return ("ym::\(ym)", ym, nil)
        case .flat:
            return ("flat", "", nil)
        }
    }

    private func fetchAssets(in collection: PHAssetCollection, mediaFilter: MediaFilterMode) -> [PHAsset] {
        let fetchOptions = PHFetchOptions()
        // Keep sortDescriptors nil to preserve Apple's native saved/added order (Recents / custom album order).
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

        let assetFetch = PHAsset.fetchAssets(in: collection, options: fetchOptions)
        var assets: [PHAsset] = []
        assets.reserveCapacity(assetFetch.count)
        assetFetch.enumerateObjects { asset, _, _ in
            assets.append(asset)
        }
        return assets
    }

    private static func matches(asset: PHAsset, filter: MediaFilterMode) -> Bool {
        switch filter {
        case .all:
            return asset.mediaType == .image || asset.mediaType == .video
        case .photosOnly:
            return asset.mediaType == .image
        case .videosOnly:
            return asset.mediaType == .video
        }
    }

    // MARK: - Resource Helpers

    static func selectResources(for asset: PHAsset, options: ExportOptions) -> [PHAssetResource] {
        let allResources = PHAssetResource.assetResources(for: asset)
        guard !allResources.isEmpty else { return [] }

        switch asset.mediaType {
        case .image:
            var selected: [PHAssetResource] = []
            let primaryPhoto: PHAssetResource? = {
                if options.preferEditedVersion,
                   let edited = allResources.first(where: { $0.type == .fullSizePhoto }) {
                    return edited
                }
                return allResources.first(where: { $0.type == .photo })
                    ?? allResources.first(where: { $0.type == .fullSizePhoto })
                    ?? allResources.first(where: { $0.type == .alternatePhoto })
            }()

            if let primaryPhoto {
                selected.append(primaryPhoto)
            }

            if options.includeLivePhotoVideo {
                let pairedVideo: PHAssetResource? = {
                    if options.preferEditedVersion,
                       let editedVideo = allResources.first(where: { $0.type == .fullSizePairedVideo }) {
                        return editedVideo
                    }
                    return allResources.first(where: { $0.type == .pairedVideo })
                        ?? allResources.first(where: { $0.type == .fullSizePairedVideo })
                }()
                if let pairedVideo {
                    selected.append(pairedVideo)
                }
            }
            return selected

        case .video:
            let primaryVideo: PHAssetResource? = {
                if options.preferEditedVersion,
                   let edited = allResources.first(where: { $0.type == .fullSizeVideo }) {
                    return edited
                }
                return allResources.first(where: { $0.type == .video })
                    ?? allResources.first(where: { $0.type == .fullSizeVideo })
            }()
            return primaryVideo.map { [$0] } ?? []

        default:
            return []
        }
    }

    static func estimatedFileSize(for resource: PHAssetResource) -> Int64 {
        if let value = resource.value(forKey: "fileSize") as? NSNumber {
            return max(0, value.int64Value)
        }
        return 0
    }

    static func availableDiskCapacity(for url: URL) -> Int64? {
        if let values = try? url.resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]
        ) {
            if let important = values.volumeAvailableCapacityForImportantUsage, important > 0 {
                return important
            }
            if let standard = values.volumeAvailableCapacity, standard > 0 {
                return Int64(standard)
            }
        }
        return nil
    }

    static func isOutOfDiskSpaceError(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(POSIXErrorCode.ENOSPC.rawValue) {
            return true
        }
        if nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileWriteOutOfSpaceError {
            return true
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error {
            return isOutOfDiskSpaceError(underlying)
        }
        return false
    }

    private static func resourceTag(for type: PHAssetResourceType) -> String {
        switch type {
        case .photo: return "photo"
        case .fullSizePhoto: return "fullSizePhoto"
        case .alternatePhoto: return "alternatePhoto"
        case .video: return "video"
        case .fullSizeVideo: return "fullSizeVideo"
        case .pairedVideo: return "pairedVideo"
        case .fullSizePairedVideo: return "fullSizePairedVideo"
        default: return "res_\(type.rawValue)"
        }
    }

    private static func preferredExtension(for resource: PHAssetResource, mediaType: PHAssetMediaType) -> String {
        if let utType = UTType(resource.uniformTypeIdentifier),
           let ext = utType.preferredFilenameExtension,
           !ext.isEmpty {
            return ext
        }
        return mediaType == .video ? "mov" : "heic"
    }

    private static func friendlyErrorReason(_ error: Error) -> String {
        if isOutOfDiskSpaceError(error) {
            return PhotoExportError.outOfDiskSpace.localizedDescription
        }
        let nsError = error as NSError
        if nsError.domain == PHPhotosErrorDomain && nsError.code == PHPhotosError.networkAccessRequired.rawValue {
            return "原件保存在 iCloud 中，请开启「自动下载 iCloud 原件」或检查网络。"
        }
        return error.localizedDescription
    }
}

private final class StreamWriteState: @unchecked Sendable {
    private let lock = NSLock()
    private let fileHandle: FileHandle
    private let expectedBytes: Int64
    private var _bytesWritten: Int64 = 0
    private var _requestID: PHAssetResourceDataRequestID?
    private var writeError: Error?
    private var isClosed = false

    init(fileHandle: FileHandle, expectedBytes: Int64) {
        self.fileHandle = fileHandle
        self.expectedBytes = expectedBytes
    }

    var bytesWritten: Int64 {
        lock.lock()
        defer { lock.unlock() }
        return _bytesWritten
    }

    var requestID: PHAssetResourceDataRequestID? {
        lock.lock()
        defer { lock.unlock() }
        return _requestID
    }

    func setRequestID(_ id: PHAssetResourceDataRequestID) {
        lock.lock()
        _requestID = id
        lock.unlock()
    }

    func append(_ chunk: Data) throws -> (Int64, Double) {
        lock.lock()
        defer { lock.unlock() }
        guard !isClosed else { return (_bytesWritten, 0) }
        try fileHandle.write(contentsOf: chunk)
        _bytesWritten += Int64(chunk.count)
        let fraction: Double
        if expectedBytes > 0 {
            fraction = min(0.99, Double(_bytesWritten) / Double(expectedBytes))
        } else {
            fraction = 0.5
        }
        return (_bytesWritten, fraction)
    }

    func recordWriteError(_ error: Error) {
        lock.lock()
        if writeError == nil {
            writeError = error
        }
        lock.unlock()
    }

    func finish(photoKitError: Error?, stopReason: ExportStopReason?) -> Result<Int64, Error> {
        lock.lock()
        defer { lock.unlock() }

        if !isClosed {
            try? fileHandle.close()
            isClosed = true
        }

        if let writeError {
            return .failure(writeError)
        }
        if stopReason != nil {
            return .failure(CancellationError())
        }
        if let photoKitError {
            return .failure(photoKitError)
        }
        return .success(_bytesWritten)
    }
}
