import AVFoundation
import Foundation
import Photos

struct PhotoLibraryAssetRecord: Equatable {
    let originalFilename: String
    let fileSize: Int64
    let isVideo: Bool
    let durationSeconds: TimeInterval?
    let pairedCombinedSize: Int64?

    init(
        originalFilename: String,
        fileSize: Int64,
        isVideo: Bool,
        durationSeconds: TimeInterval? = nil,
        pairedCombinedSize: Int64? = nil
    ) {
        self.originalFilename = originalFilename
        self.fileSize = fileSize
        self.isVideo = isVideo
        self.durationSeconds = durationSeconds
        self.pairedCombinedSize = pairedCombinedSize
    }
}

/// Lightweight in-memory index of existing Apple Photos assets for zero-history duplicate detection
/// (catches files imported previously via Files app, AirDrop, another tool, or a reinstalled build).
struct PhotoLibraryDuplicateIndex: Equatable {
    /// Minimum video size (256 KB) eligible for exact-byte-size + duration fallback matching
    /// when Apple Photos renamed the original filename on import.
    static let minDurationFallbackVideoBytes: Int64 = 256 * 1024
    static let durationToleranceSeconds: TimeInterval = 1.5

    private let nameSizeKeys: Set<String>
    private let videoDurationsBySize: [Int64: [TimeInterval]]

    init(records: [PhotoLibraryAssetRecord] = []) {
        var keys = Set<String>()
        keys.reserveCapacity(records.count)
        var durationsBySize: [Int64: [TimeInterval]] = [:]

        for record in records {
            let lowerName = record.originalFilename
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            guard !lowerName.isEmpty else { continue }

            if record.fileSize > 0 {
                keys.insert(Self.makeKey(isVideo: record.isVideo, lowerName: lowerName, fileSize: record.fileSize))
            }
            if let combined = record.pairedCombinedSize, combined > 0, !record.isVideo {
                keys.insert(Self.makeKey(isVideo: false, lowerName: lowerName, fileSize: combined))
            }
            if record.isVideo,
               record.fileSize >= Self.minDurationFallbackVideoBytes,
               let duration = record.durationSeconds,
               duration.isFinite,
               duration > 0 {
                durationsBySize[record.fileSize, default: []].append(duration)
            }
        }

        self.nameSizeKeys = keys
        self.videoDurationsBySize = durationsBySize
    }

    var isEmpty: Bool {
        nameSizeKeys.isEmpty && videoDurationsBySize.isEmpty
    }

    static func makeKey(isVideo: Bool, lowerName: String, fileSize: Int64) -> String {
        "\(isVideo ? "v" : "p")::\(lowerName)::\(fileSize)"
    }

    func containsMatch(
        for file: ScannedMediaFile,
        videoDurationProvider: (() -> TimeInterval?)? = nil
    ) -> Bool {
        guard !isEmpty, !file.isOtherFile else { return false }

        let lowerName = file.fileURL.lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        if file.fileSize > 0 {
            let primaryKey = Self.makeKey(isVideo: file.isVideo, lowerName: lowerName, fileSize: file.fileSize)
            if nameSizeKeys.contains(primaryKey) {
                return true
            }
        }

        if let stillSize = file.pairedStillFileSize, stillSize > 0, !file.isVideo {
            let stillKey = Self.makeKey(isVideo: false, lowerName: lowerName, fileSize: stillSize)
            if nameSizeKeys.contains(stillKey) {
                return true
            }
        }

        // Exact-byte-size + duration fallback for videos whose filename changed during a prior Photos import.
        if file.isVideo,
           file.fileSize >= Self.minDurationFallbackVideoBytes,
           let candidateDurations = videoDurationsBySize[file.fileSize],
           !candidateDurations.isEmpty,
           let localDuration = videoDurationProvider?(),
           localDuration.isFinite,
           localDuration > 0 {
            for assetDuration in candidateDurations {
                if abs(assetDuration - localDuration) <= Self.durationToleranceSeconds {
                    return true
                }
            }
        }

        return false
    }

    func containsMatchAsync(
        for file: ScannedMediaFile,
        videoDurationProvider: (@Sendable () async -> TimeInterval?)? = nil
    ) async -> Bool {
        if containsMatch(for: file, videoDurationProvider: nil) {
            return true
        }
        guard !isEmpty,
              !file.isOtherFile,
              file.isVideo,
              file.fileSize >= Self.minDurationFallbackVideoBytes,
              let candidateDurations = videoDurationsBySize[file.fileSize],
              !candidateDurations.isEmpty,
              let localDuration = await videoDurationProvider?(),
              localDuration.isFinite,
              localDuration > 0 else {
            return false
        }
        for assetDuration in candidateDurations {
            if abs(assetDuration - localDuration) <= Self.durationToleranceSeconds {
                return true
            }
        }
        return false
    }

    static func buildFromPhotoLibrary(mediaFilter: MediaFilterMode) -> PhotoLibraryDuplicateIndex {
        let auth = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard auth == .authorized || auth == .limited else {
            return PhotoLibraryDuplicateIndex()
        }

        let fetchOptions = PHFetchOptions()
        switch mediaFilter {
        case .all:
            break
        case .photosOnly:
            fetchOptions.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        case .videosOnly:
            fetchOptions.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.video.rawValue)
        }

        let assets = PHAsset.fetchAssets(with: fetchOptions)
        guard assets.count > 0 else { return PhotoLibraryDuplicateIndex() }

        var records: [PhotoLibraryAssetRecord] = []
        records.reserveCapacity(assets.count)

        let fileSizeSelector = NSSelectorFromString("fileSize")

        assets.enumerateObjects { asset, _, _ in
            autoreleasepool {
                let resources = PHAssetResource.assetResources(for: asset)
                guard !resources.isEmpty else { return }

                let isVideo = asset.mediaType == .video
                let duration: TimeInterval? = isVideo ? asset.duration : nil

                var pairedVideoSize: Int64 = 0
                if !isVideo {
                    for res in resources where res.type == .pairedVideo || res.type == .fullSizePairedVideo {
                        let size = extractResourceFileSize(res, selector: fileSizeSelector)
                        if size > pairedVideoSize {
                            pairedVideoSize = size
                        }
                    }
                }

                for res in resources {
                    let matchesKind: Bool
                    if isVideo {
                        matchesKind = (res.type == .video || res.type == .fullSizeVideo)
                    } else {
                        matchesKind = (res.type == .photo || res.type == .fullSizePhoto || res.type == .alternatePhoto)
                    }
                    guard matchesKind else { continue }

                    let size = extractResourceFileSize(res, selector: fileSizeSelector)
                    let combined: Int64? = (!isVideo && pairedVideoSize > 0 && size > 0) ? (size + pairedVideoSize) : nil
                    records.append(PhotoLibraryAssetRecord(
                        originalFilename: res.originalFilename,
                        fileSize: size,
                        isVideo: isVideo,
                        durationSeconds: duration,
                        pairedCombinedSize: combined
                    ))
                }
            }
        }

        return PhotoLibraryDuplicateIndex(records: records)
    }

    private static func extractResourceFileSize(_ resource: PHAssetResource, selector: Selector) -> Int64 {
        guard resource.responds(to: selector),
              let number = resource.value(forKey: "fileSize") as? NSNumber else {
            return 0
        }
        return number.int64Value
    }
}

enum PhotoImportError: LocalizedError {
    case folderAccessDenied
    case albumCreationFailed(String)

    var errorDescription: String? {
        switch self {
        case .folderAccessDenied:
            return "无法读取所选文件夹（如刚重新插拔 U 盘，请重新选择该文件夹）。"
        case .albumCreationFailed(let name):
            return "无法在相册中创建相簿「\(name)」。"
        }
    }
}

final class PhotoImportService {
    private let fileManager: FileManager

    init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    // MARK: - Folder Scan

    func scanFolder(
        _ rootURL: URL,
        options: ImportOptions
    ) async throws -> FolderImportScanResult {
        let hasAccess = rootURL.startAccessingSecurityScopedResource()
        guard hasAccess else {
            throw PhotoImportError.folderAccessDenied
        }
        defer {
            rootURL.stopAccessingSecurityScopedResource()
        }

        let rootName = rootURL.lastPathComponent
        let standardizedRootPath = rootURL.standardizedFileURL.path
        let resourceKeys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .isDirectoryKey,
            .fileSizeKey,
            .contentModificationDateKey
        ]

        var allRawMediaFiles: [ScannedMediaFile] = []
        var files: [ScannedMediaFile] = []
        var subfolderSet = Set<String>()

        if options.includeSubfolders {
            if let enumerator = fileManager.enumerator(
                at: rootURL,
                includingPropertiesForKeys: Array(resourceKeys),
                options: [.skipsHiddenFiles]
            ) {
                while let entry = enumerator.nextObject() {
                    guard let url = entry as? URL else { continue }
                    let name = url.lastPathComponent
                    if name.hasPrefix(".") || name == "__MACOSX" {
                        enumerator.skipDescendants()
                        continue
                    }
                    guard let values = try? url.resourceValues(forKeys: resourceKeys),
                          values.isRegularFile == true else {
                        continue
                    }
                    if let fullScanned = buildScannedFile(
                        url: url,
                        standardizedRootPath: standardizedRootPath,
                        values: values,
                        mediaFilter: .all
                    ) {
                        allRawMediaFiles.append(fullScanned)
                        let matchesFilter: Bool = {
                            switch options.mediaFilter {
                            case .all: return true
                            case .photosOnly: return fullScanned.isPhoto
                            case .videosOnly: return fullScanned.isVideo
                            }
                        }()
                        if matchesFilter {
                            files.append(fullScanned)
                            if let sub = fullScanned.subfolderName {
                                subfolderSet.insert(sub)
                            }
                        }
                    }
                }
            }
        } else {
            let children = (try? fileManager.contentsOfDirectory(
                at: rootURL,
                includingPropertiesForKeys: Array(resourceKeys),
                options: [.skipsHiddenFiles]
            )) ?? []
            for url in children {
                guard let values = try? url.resourceValues(forKeys: resourceKeys),
                      values.isRegularFile == true else {
                    continue
                }
                if let fullScanned = buildScannedFile(
                    url: url,
                    standardizedRootPath: standardizedRootPath,
                    values: values,
                    mediaFilter: .all
                ) {
                    allRawMediaFiles.append(fullScanned)
                    let matchesFilter: Bool = {
                        switch options.mediaFilter {
                        case .all: return true
                        case .photosOnly: return fullScanned.isPhoto
                        case .videosOnly: return fullScanned.isVideo
                        }
                    }()
                    if matchesFilter {
                        files.append(fullScanned)
                    }
                }
            }
        }

        // Natural sort so numbered files (0001_, 0002_ or 1.jpg, 2.jpg, 10.jpg) import in exact order
        // and Live Photo companion tie-breaking is deterministic.
        let naturalSort: (ScannedMediaFile, ScannedMediaFile) -> Bool = { lhs, rhs in
            let lSub = lhs.subfolderName ?? ""
            let rSub = rhs.subfolderName ?? ""
            if lSub != rSub {
                return lSub.localizedStandardCompare(rSub) == .orderedAscending
            }
            return lhs.fileURL.lastPathComponent.localizedStandardCompare(rhs.fileURL.lastPathComponent) == .orderedAscending
        }
        allRawMediaFiles.sort(by: naturalSort)

        // Pair companion Live Photo files (same folder + same filename stem: still image + short .mov/.mp4)
        if options.pairLivePhotos && options.mediaFilter == .all {
            files = Self.pairLivePhotoFiles(files)
        }

        files.sort(by: naturalSort)

        let livePhotoCompanions = Self.buildLivePhotoCompanionMap(
            from: allRawMediaFiles,
            visibleFiles: files
        )

        // Detect which videos iOS cannot play natively (MKV/WebM/AVI/FLV/TS/RMVB or VP9/AV1/10-bit MP4).
        files = await VideoTranscoderService.annotateIncompatibleVideos(files)

        let photoCount = files.filter(\.isPhoto).count
        let videoCount = files.filter { $0.isVideo }.count
        let totalBytes = files.reduce(Int64(0)) { $0 + $1.fileSize }
        let sortedSubfolders = subfolderSet.sorted { $0.localizedStandardCompare($1) == .orderedAscending }

        let diffSummary = await evaluateImportedStatuses(
            files: files,
            rootFolderName: rootName,
            options: options
        )

        return FolderImportScanResult(
            rootFolderName: rootName,
            files: files,
            photoCount: photoCount,
            videoCount: videoCount,
            totalBytes: totalBytes,
            subfolderNames: sortedSubfolders,
            alreadyImportedCount: diffSummary.alreadyImportedCount,
            otherFileCount: 0,
            matchedByDestinationCount: diffSummary.matchedByPhotoLibraryCount,
            conflictCount: 0,
            pendingBytes: diffSummary.pendingBytes,
            itemStatuses: diffSummary.statuses,
            livePhotoCompanionsByFileId: livePhotoCompanions
        )
    }

    // MARK: - Import Execution

    func importFiles(
        _ files: [ScannedMediaFile],
        continuingBatch: UUID? = nil,
        from rootURL: URL,
        options: ImportOptions,
        control: ExportControlHandle,
        onProgress: @escaping @Sendable (ImportProgress) -> Void
    ) async throws -> ImportSummary {
        let startTime = Date()

        let hasAccess = rootURL.startAccessingSecurityScopedResource()
        guard hasAccess else {
            throw PhotoImportError.folderAccessDenied
        }
        defer {
            rootURL.stopAccessingSecurityScopedResource()
        }

        try ImportWriteGate.begin()
        defer { ImportWriteGate.end() }
        let batchID = continuingBatch ?? UUID()
        let rootFolderName = rootURL.lastPathComponent
        let location = ImportSyncManifestStore.defaultStorageURL(fileManager: fileManager)
        var manifest = try ImportSyncManifestStore.checkedLoad(from: location)
        try ImportSyncManifestStore.recoverPending(manifest, at: location)
        let earlier = manifest.records.values.filter { $0.batchID == batchID }.count
        let existingAssetIds = batchVerifyExistingAssets(in: manifest)
        let activeManifestNameSizes = manifest.activeNameSizeKeys(existingAssetIds: existingAssetIds)
        let effectiveIndexFilter: MediaFilterMode = files.contains(where: \.isLivePhoto)
            ? .all
            : options.mediaFilter
        let photoLibraryIndex: PhotoLibraryDuplicateIndex = (options.incrementalSkip && options.smartMatchExistingDestination)
            ? PhotoLibraryDuplicateIndex.buildFromPhotoLibrary(mediaFilter: effectiveIndexFilter)
            : PhotoLibraryDuplicateIndex()

        var progress = ImportProgress()
        progress.totalFiles = files.count
        onProgress(progress)

        let totalExpectedBytes = files.reduce(Int64(0)) { $0 + $1.fileSize }
        var albumCache: [String: PHAssetCollection] = [:]
        var failures: [ImportFailure] = []
        var stopReason: ExportStopReason = .completed
        var pending: [ImportSyncRecord] = []
        var filenameDateCount = 0
        var tracked = 0
        var saved = 0

        for file in files {
            if let requested = control.stopReason {
                stopReason = requested
                break
            }

            let targetAlbumName = Self.resolveTargetAlbumName(
                for: file,
                rootFolderName: rootFolderName,
                options: options
            )

            progress.currentAlbumName = targetAlbumName ?? "最近项目"
            progress.currentFileName = file.fileURL.lastPathComponent
            progress.currentOperationDetail = nil
            progress.currentFileProgress = nil
            onProgress(progress)

            let fpKey = ImportSyncManifest.fingerprintKey(
                rootFolderName: rootFolderName,
                relativePath: file.relativePath,
                fileSize: file.fileSize,
                modificationDate: file.modificationDate
            )

            if options.incrementalSkip {
                let matchedExactManifest: Bool = {
                    guard let record = manifest.records[fpKey] else { return false }
                    return existingAssetIds.contains(record.assetLocalIdentifier)
                }()
                let matchedManifestNameSize: Bool = file.fileSize > 0
                    && activeManifestNameSizes.contains(
                        ImportSyncManifest.normalizedFileNameSizeKey(
                            fileName: file.fileURL.lastPathComponent,
                            fileSize: file.fileSize
                        )
                    )
                var matchedLibrary = false
                if !matchedExactManifest && !matchedManifestNameSize && !photoLibraryIndex.isEmpty {
                    let fileURL = file.fileURL
                    matchedLibrary = await photoLibraryIndex.containsMatchAsync(for: file) {
                        await Self.loadLocalVideoDuration(at: fileURL)
                    }
                }

                if matchedExactManifest || matchedManifestNameSize || matchedLibrary {
                    progress.skippedFiles += 1
                    progress.processedFiles += 1
                    onProgress(progress)
                    continue
                }
            }

            do {
                let targetCollection: PHAssetCollection?
                if let albumName = targetAlbumName {
                    if let cached = albumCache[albumName] {
                        targetCollection = cached
                    } else {
                        let resolved = try await findOrCreateAlbum(named: albumName)
                        albumCache[albumName] = resolved
                        targetCollection = resolved
                    }
                } else {
                    targetCollection = nil
                }

                let time = await MediaCreationDateResolver.resolve(file, options: options)
                let progressSnapshot = progress
                let createdAssetId = try await importSingleFile(
                    file,
                    into: targetCollection,
                    creationDate: time.date,
                    onTranscodeProgress: { tp in
                        var updated = progressSnapshot
                        updated.currentOperationDetail = tp.formattedSummary
                        updated.currentFileProgress = tp.fraction
                        onProgress(updated)
                    }
                )
                progress.currentOperationDetail = nil
                progress.currentFileProgress = nil

                if let createdAssetId {
                    let record = ImportSyncRecord(
                        fingerprintKey: fpKey,
                        assetLocalIdentifier: createdAssetId,
                        relativePath: file.relativePath,
                        fileSize: file.fileSize,
                        importedAt: Date(),
                        batchID: batchID,
                        sourceFolder: rootFolderName
                    )
                    manifest.upsert(record)
                    tracked += 1
                    pending.append(record)
                    do {
                        try ImportSyncManifestStore.stage(pending, at: location)
                        saved = tracked
                        if pending.count >= 32 {
                            try ImportSyncManifestStore.checkpoint(manifest, at: location)
                            pending.removeAll(keepingCapacity: true)
                        }
                    } catch {
                        Diagnostics.record("导入记录写入失败，尝试完整保存")
                        do {
                            try ImportSyncManifestStore.checkpoint(manifest, at: location)
                            saved = tracked
                            pending.removeAll(keepingCapacity: true)
                        } catch {
                            stopReason = .outOfDiskSpace
                        }
                    }
                }

                if time.source == .filename { filenameDateCount += 1 }
                progress.importedFiles += 1
                progress.totalBytesImported += file.fileSize

                let elapsed = max(0.5, Date().timeIntervalSince(startTime))
                progress.bytesPerSecond = Double(progress.totalBytesImported) / elapsed
                if progress.bytesPerSecond > 10_000, totalExpectedBytes > progress.totalBytesImported {
                    progress.estimatedRemainingSeconds = Double(totalExpectedBytes - progress.totalBytesImported) / progress.bytesPerSecond
                } else {
                    progress.estimatedRemainingSeconds = nil
                }
            } catch {
                if PhotoExportService.isOutOfDiskSpaceError(error) {
                    stopReason = .outOfDiskSpace
                    break
                }
                if let requested = control.stopReason {
                    stopReason = requested
                    break
                }
                progress.failedFiles += 1
                failures.append(ImportFailure(
                    file: file,
                    targetAlbumName: targetAlbumName,
                    reason: Self.friendlyImportError(error, isVideo: file.isVideo)
                ))
            }

            progress.processedFiles += 1
            onProgress(progress)
            if stopReason == .outOfDiskSpace { break }
        }

        if !pending.isEmpty {
            do {
                try ImportSyncManifestStore.checkpoint(manifest, at: location)
                saved = tracked
            } catch {
                Diagnostics.record("导入记录保存失败")
            }
        }

        var summary = ImportSummary(
            totalFiles: progress.totalFiles,
            processedFiles: progress.processedFiles,
            importedFiles: progress.importedFiles,
            skippedFiles: progress.skippedFiles,
            failedFiles: progress.failedFiles,
            totalBytesImported: progress.totalBytesImported,
            durationSeconds: Date().timeIntervalSince(startTime),
            stopReason: stopReason,
            failures: failures
        )
        summary.batchID = saved + earlier > 0 ? batchID : nil
        summary.filenameDateCount = filenameDateCount
        summary.historyIncomplete = saved != progress.importedFiles
        return summary
    }

    // MARK: - Live Photo Pairing Helper (Pure Static for Unit Testing)

    static let maxLivePhotoVideoBytes: Int64 = 40 * 1024 * 1024

    /// Pairs still images with companion `.mov`/`.mp4` files sharing the exact same directory and stem
    /// (e.g. `IMG_001.HEIC` + `IMG_001.MOV` or `xhs_01.jpg` + `xhs_01.mov`) so they import as native Live Photos.
    static func pairLivePhotoFiles(_ rawFiles: [ScannedMediaFile]) -> [ScannedMediaFile] {
        var videoCandidatesByStem: [String: ScannedMediaFile] = [:]
        for file in rawFiles where file.isVideo {
            let ext = file.fileURL.pathExtension.lowercased()
            guard (ext == "mov" || ext == "mp4"), file.fileSize <= maxLivePhotoVideoBytes else { continue }
            let key = livePhotoStemKey(for: file.relativePath)
            if let existing = videoCandidatesByStem[key] {
                // Prefer .mov over .mp4 when both exist for the same stem.
                if existing.fileURL.pathExtension.lowercased() != "mov" && ext == "mov" {
                    videoCandidatesByStem[key] = file
                }
            } else {
                videoCandidatesByStem[key] = file
            }
        }

        var consumedVideoPaths = Set<String>()
        var result: [ScannedMediaFile] = []
        result.reserveCapacity(rawFiles.count)

        for file in rawFiles where !file.isVideo {
            let key = livePhotoStemKey(for: file.relativePath)
            if let video = videoCandidatesByStem[key], !consumedVideoPaths.contains(video.relativePath) {
                consumedVideoPaths.insert(video.relativePath)
                result.append(ScannedMediaFile(
                    fileURL: file.fileURL,
                    relativePath: file.relativePath,
                    subfolderName: file.subfolderName,
                    isVideo: false,
                    fileSize: file.fileSize + video.fileSize,
                    modificationDate: file.modificationDate ?? video.modificationDate,
                    pairedVideoURL: video.fileURL,
                    isOtherFile: false,
                    pairedStillFileSize: file.fileSize
                ))
            } else {
                result.append(file)
            }
        }

        for file in rawFiles where file.isVideo {
            if !consumedVideoPaths.contains(file.relativePath) {
                result.append(file)
            }
        }

        return result
    }

    private static func livePhotoStemKey(for relativePath: String) -> String {
        (relativePath as NSString).deletingPathExtension.lowercased()
    }

    /// Maps every unpaired visible file (`isLivePhoto == false`) that has a same-directory same-stem
    /// Live Photo companion (`still image <-> .mov/.mp4 <= 40 MB`) in `allMediaFiles` to its partner.
    static func buildLivePhotoCompanionMap(
        from allMediaFiles: [ScannedMediaFile],
        visibleFiles: [ScannedMediaFile]
    ) -> [String: ScannedMediaFile] {
        guard !allMediaFiles.isEmpty, !visibleFiles.isEmpty else { return [:] }

        var videoCandidatesByStem: [String: ScannedMediaFile] = [:]
        for file in allMediaFiles where file.isVideo && !file.isOtherFile {
            let ext = file.fileURL.pathExtension.lowercased()
            guard (ext == "mov" || ext == "mp4"), file.fileSize <= maxLivePhotoVideoBytes else { continue }
            let key = livePhotoStemKey(for: file.relativePath)
            if let existing = videoCandidatesByStem[key] {
                if existing.fileURL.pathExtension.lowercased() != "mov" && ext == "mov" {
                    videoCandidatesByStem[key] = file
                }
            } else {
                videoCandidatesByStem[key] = file
            }
        }

        let visibleById = Dictionary(uniqueKeysWithValues: visibleFiles.map { ($0.id, $0) })
        var consumedVideoPaths = Set<String>()
        var companions: [String: ScannedMediaFile] = [:]

        for file in allMediaFiles where file.isPhoto {
            let key = livePhotoStemKey(for: file.relativePath)
            guard let video = videoCandidatesByStem[key],
                  !consumedVideoPaths.contains(video.relativePath) else {
                continue
            }
            consumedVideoPaths.insert(video.relativePath)

            if let visibleStill = visibleById[file.id], !visibleStill.isLivePhoto {
                companions[file.id] = video
            }
            if visibleById[video.id] != nil {
                companions[video.id] = file
            }
        }

        return companions
    }

    /// Finds every selected file whose Live Photo partner exists in `companionMap` but was NOT included in `selectedFiles`.
    static func findMissingLivePhotoCompanions(
        in selectedFiles: [ScannedMediaFile],
        companionMap: [String: ScannedMediaFile]
    ) -> [LivePhotoCompanionHint] {
        guard !selectedFiles.isEmpty, !companionMap.isEmpty else { return [] }
        let selectedIds = Set(selectedFiles.map(\.id))
        var hints: [LivePhotoCompanionHint] = []
        var seenPairs = Set<String>()

        for file in selectedFiles where !file.isLivePhoto {
            guard let companion = companionMap[file.id],
                  !selectedIds.contains(companion.id) else {
                continue
            }
            let pairKey = livePhotoStemKey(for: file.relativePath)
            if seenPairs.insert(pairKey).inserted {
                hints.append(LivePhotoCompanionHint(selectedFile: file, companionFile: companion))
            }
        }
        return hints
    }

    /// Counts how many complete still+video pairs are both present in `selectedFiles` as separate unpaired entries.
    static func countUnpairedCompleteLivePhotoPairs(
        in selectedFiles: [ScannedMediaFile],
        companionMap: [String: ScannedMediaFile]
    ) -> Int {
        guard !selectedFiles.isEmpty, !companionMap.isEmpty else { return 0 }
        let selectedIds = Set(selectedFiles.map(\.id))
        var seenPairs = Set<String>()
        for file in selectedFiles where !file.isLivePhoto {
            guard let companion = companionMap[file.id],
                  selectedIds.contains(companion.id) else {
                continue
            }
            seenPairs.insert(livePhotoStemKey(for: file.relativePath))
        }
        return seenPairs.count
    }

    /// Builds a user reminder if the user selected only one half of any Live Photo pair, OR (in Apple Photos mode)
    /// selected both unpaired halves while Live Photo auto-pairing was turned off.
    static func makeLivePhotoSelectionReminder(
        for selectedFiles: [ScannedMediaFile],
        companionMap: [String: ScannedMediaFile],
        isFolderSyncMode: Bool
    ) -> LivePhotoSelectionReminder? {
        let missing = findMissingLivePhotoCompanions(in: selectedFiles, companionMap: companionMap)
        let unpairedComplete = isFolderSyncMode
            ? 0
            : countUnpairedCompleteLivePhotoPairs(in: selectedFiles, companionMap: companionMap)
        guard !missing.isEmpty || unpairedComplete > 0 else { return nil }
        return LivePhotoSelectionReminder(
            selectedFiles: selectedFiles,
            missingCompanions: missing,
            unpairedCompletePairCount: unpairedComplete,
            isFolderSyncMode: isFolderSyncMode
        )
    }

    /// Expands `selectedFiles` with any missing Live Photo companions from `companionMap`.
    /// When `mergeIntoLivePhotos` is true (Apple Photos import), pairs matching still + video into Live Photos.
    static func mergeWithLivePhotoCompanions(
        selectedFiles: [ScannedMediaFile],
        companionMap: [String: ScannedMediaFile],
        mergeIntoLivePhotos: Bool
    ) -> [ScannedMediaFile] {
        var seenIds = Set<String>()
        var expanded: [ScannedMediaFile] = []
        expanded.reserveCapacity(selectedFiles.count * 2)

        for file in selectedFiles {
            if seenIds.insert(file.id).inserted {
                expanded.append(file)
            }
            if !file.isLivePhoto, let companion = companionMap[file.id], seenIds.insert(companion.id).inserted {
                expanded.append(companion)
            }
        }

        guard mergeIntoLivePhotos else {
            return expanded
        }

        let alreadyPaired = expanded.filter(\.isLivePhoto)
        let unpaired = expanded.filter { !$0.isLivePhoto }
        let newlyPaired = pairLivePhotoFiles(unpaired)
        return alreadyPaired + newlyPaired
    }

    // MARK: - PhotoKit Helpers

    static func resolveTargetAlbumName(
        for file: ScannedMediaFile,
        rootFolderName: String,
        options: ImportOptions
    ) -> String? {
        switch options.albumMode {
        case .bySubfolder:
            if let sub = file.subfolderName, !sub.isEmpty {
                return sub
            }
            return rootFolderName.isEmpty ? "文件夹导入" : rootFolderName
        case .singleCustomAlbum:
            let trimmed = options.customAlbumName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
            return rootFolderName.isEmpty ? "文件夹导入" : rootFolderName
        case .recentsOnly:
            return nil
        }
    }

    private func findOrCreateAlbum(named title: String) async throws -> PHAssetCollection {
        if let existing = findExistingAlbum(named: title) {
            return existing
        }

        let createdIdBox = LockedValueBox<String?>(nil)
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title)
            createdIdBox.set(request.placeholderForCreatedAssetCollection.localIdentifier)
        }

        if let id = createdIdBox.get(),
           let created = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject {
            return created
        }
        if let fallback = findExistingAlbum(named: title) {
            return fallback
        }
        throw PhotoImportError.albumCreationFailed(title)
    }

    private func findExistingAlbum(named title: String) -> PHAssetCollection? {
        let collections = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
        var match: PHAssetCollection?
        collections.enumerateObjects { collection, _, stop in
            if collection.localizedTitle == title {
                match = collection
                stop.pointee = true
            }
        }
        return match
    }

    private func importSingleFile(
        _ file: ScannedMediaFile,
        into collection: PHAssetCollection?,
        creationDate: Date?,
        onTranscodeProgress: (@Sendable (VideoTranscodeProgress) -> Void)? = nil
    ) async throws -> String? {
        if let pairedVideoURL = file.pairedVideoURL, !file.isVideo {
            return try await importLivePhotoPair(
                stillFile: file,
                pairedVideoURL: pairedVideoURL,
                resolvedDate: creationDate,
                into: collection
            )
        }

        let createdIdBox = LockedValueBox<String?>(nil)
        let fileURL = file.fileURL
        let isVideo = file.isVideo

        // Convert non-Apple videos (MKV/WebM/AVI/FLV/WMV/TS/RMVB or unsupported codecs) via built-in FFmpeg,
        // and convert WebP / unsupported still formats to JPEG when importing to Apple Photos.
        var tempConvertedURL: URL?
        defer {
            if let tempConvertedURL {
                try? fileManager.removeItem(at: tempConvertedURL)
            }
        }

        let importURL: URL
        let importFilename: String

        if isVideo {
            let transcodedURL = try await VideoTranscoderService.makeAppleCompatibleMP4IfNeeded(
                sourceURL: fileURL,
                creationDate: creationDate,
                fileManager: fileManager,
                onProgress: onTranscodeProgress
            )
            tempConvertedURL = transcodedURL
            importURL = transcodedURL ?? fileURL
            if transcodedURL != nil {
                let stem = (fileURL.lastPathComponent as NSString).deletingPathExtension
                importFilename = "\(stem).mp4"
            } else {
                importFilename = fileURL.lastPathComponent
            }
        } else {
            let convertedImageURL = try LivePhotoAssembler.convertToPhotosCompatibleJPEGIfNeeded(
                sourceURL: fileURL,
                fallbackCreationDate: creationDate,
                fileManager: fileManager
            )
            tempConvertedURL = convertedImageURL
            importURL = convertedImageURL ?? fileURL
            if let convertedImageURL {
                let stem = (fileURL.lastPathComponent as NSString).deletingPathExtension
                let ext = convertedImageURL.pathExtension.isEmpty ? "jpg" : convertedImageURL.pathExtension.lowercased()
                importFilename = "\(stem).\(ext)"
            } else {
                importFilename = fileURL.lastPathComponent
            }
        }


        try await PHPhotoLibrary.shared().performChanges {
            let creationRequest = PHAssetCreationRequest.forAsset()
            if let creationDate {
                creationRequest.creationDate = creationDate
            }
            let resourceOptions = PHAssetResourceCreationOptions()
            resourceOptions.originalFilename = importFilename
            // Keep source files intact inside the user's folder.
            resourceOptions.shouldMoveFile = false

            let resourceType: PHAssetResourceType = isVideo ? .video : .photo
            creationRequest.addResource(with: resourceType, fileURL: importURL, options: resourceOptions)

            if let placeholder = creationRequest.placeholderForCreatedAsset {
                createdIdBox.set(placeholder.localIdentifier)
                if let collection,
                   let albumChangeRequest = PHAssetCollectionChangeRequest(for: collection) {
                    albumChangeRequest.addAssets([placeholder] as NSArray)
                }
            }
        }

        return createdIdBox.get()
    }

    private func importLivePhotoPair(
        stillFile: ScannedMediaFile,
        pairedVideoURL: URL,
        resolvedDate: Date?,
        into collection: PHAssetCollection?
    ) async throws -> String? {
        let stillURL = stillFile.fileURL
        let stem = (stillURL.lastPathComponent as NSString).deletingPathExtension

        // Fast lossless path: if files already share matching Apple Live Photo identifiers (e.g. exported HEIC+MOV),
        // import directly without re-encoding a single pixel.
        let alreadyPaired = await LivePhotoAssembler.hasMatchingLivePhotoIdentifiers(
            imageURL: stillURL,
            videoURL: pairedVideoURL
        )
        if alreadyPaired {
            do {
                return try await performLivePhotoCreation(
                    photoURL: stillURL,
                    photoFilename: stillURL.lastPathComponent,
                    videoURL: pairedVideoURL,
                    videoFilename: pairedVideoURL.lastPathComponent,
                    creationDate: resolvedDate,
                    into: collection
                )
            } catch {
                // Fall through to re-assembly if Photos rejected direct pairing metadata.
            }
        }

        let assembled = try await LivePhotoAssembler.assemble(
            stillImageURL: stillURL,
            pairedVideoURL: pairedVideoURL,
            creationDate: resolvedDate,
            fileManager: fileManager
        )
        defer {
            try? fileManager.removeItem(at: assembled.imageURL)
            try? fileManager.removeItem(at: assembled.videoURL)
        }

        return try await performLivePhotoCreation(
            photoURL: assembled.imageURL,
            photoFilename: "\(stem).jpg",
            videoURL: assembled.videoURL,
            videoFilename: "\(stem).mov",
            creationDate: resolvedDate,
            into: collection
        )
    }

    private func performLivePhotoCreation(
        photoURL: URL,
        photoFilename: String,
        videoURL: URL,
        videoFilename: String,
        creationDate: Date?,
        into collection: PHAssetCollection?
    ) async throws -> String? {
        let createdIdBox = LockedValueBox<String?>(nil)
        try await PHPhotoLibrary.shared().performChanges {
            let creationRequest = PHAssetCreationRequest.forAsset()
            if let creationDate {
                creationRequest.creationDate = creationDate
            }

            let photoOptions = PHAssetResourceCreationOptions()
            photoOptions.originalFilename = photoFilename
            photoOptions.shouldMoveFile = false
            creationRequest.addResource(with: .photo, fileURL: photoURL, options: photoOptions)

            let videoOptions = PHAssetResourceCreationOptions()
            videoOptions.originalFilename = videoFilename
            videoOptions.shouldMoveFile = false
            creationRequest.addResource(with: .pairedVideo, fileURL: videoURL, options: videoOptions)

            if let placeholder = creationRequest.placeholderForCreatedAsset {
                createdIdBox.set(placeholder.localIdentifier)
                if let collection,
                   let albumChangeRequest = PHAssetCollectionChangeRequest(for: collection) {
                    albumChangeRequest.addAssets([placeholder] as NSArray)
                }
            }
        }
        return createdIdBox.get()
    }

    // MARK: - Scan Helpers

    private func buildScannedFile(
        url: URL,
        standardizedRootPath: String,
        values: URLResourceValues,
        mediaFilter: MediaFilterMode
    ) -> ScannedMediaFile? {
        guard let kind = MediaFileClassifier.classifyForFolderSync(fileURL: url) else {
            return nil
        }

        switch mediaFilter {
        case .all:
            break
        case .photosOnly:
            if kind != .image { return nil }
        case .videosOnly:
            if kind != .video { return nil }
        }

        let standardizedPath = url.standardizedFileURL.path
        let relativePath: String
        if standardizedPath.hasPrefix(standardizedRootPath + "/") {
            relativePath = String(standardizedPath.dropFirst(standardizedRootPath.count + 1))
        } else {
            relativePath = url.lastPathComponent
        }

        let components = relativePath.split(separator: "/").map(String.init)
        let subfolderName: String? = components.count >= 2 ? components[components.count - 2] : nil

        let size = Int64(values.fileSize ?? 0)
        return ScannedMediaFile(
            fileURL: url,
            relativePath: relativePath,
            subfolderName: subfolderName,
            isVideo: kind == .video,
            fileSize: size,
            modificationDate: values.contentModificationDate
        )
    }

    private struct PhotoImportDiffSummary {
        let statuses: [String: ImportItemSyncStatus]
        let alreadyImportedCount: Int
        let matchedByPhotoLibraryCount: Int
        let pendingBytes: Int64
    }

    private func evaluateImportedStatuses(
        files: [ScannedMediaFile],
        rootFolderName: String,
        options: ImportOptions
    ) async -> PhotoImportDiffSummary {
        guard !files.isEmpty else {
            return PhotoImportDiffSummary(
                statuses: [:],
                alreadyImportedCount: 0,
                matchedByPhotoLibraryCount: 0,
                pendingBytes: 0
            )
        }

        if !options.incrementalSkip {
            var statuses: [String: ImportItemSyncStatus] = [:]
            statuses.reserveCapacity(files.count)
            var pendingBytes: Int64 = 0
            for file in files {
                statuses[file.id] = .pendingNew
                pendingBytes += file.fileSize
            }
            return PhotoImportDiffSummary(
                statuses: statuses,
                alreadyImportedCount: 0,
                matchedByPhotoLibraryCount: 0,
                pendingBytes: pendingBytes
            )
        }

        let manifest = ImportSyncManifestStore.load(fileManager: fileManager)
        let existingIds = batchVerifyExistingAssets(in: manifest)
        let activeNameSizeKeys = manifest.activeNameSizeKeys(existingAssetIds: existingIds)
        let libraryIndex: PhotoLibraryDuplicateIndex = options.smartMatchExistingDestination
            ? PhotoLibraryDuplicateIndex.buildFromPhotoLibrary(mediaFilter: options.mediaFilter)
            : PhotoLibraryDuplicateIndex()

        var statuses: [String: ImportItemSyncStatus] = [:]
        statuses.reserveCapacity(files.count)
        var alreadyCount = 0
        var matchedByLibrary = 0
        var pendingBytes: Int64 = 0

        for file in files {
            let key = ImportSyncManifest.fingerprintKey(
                rootFolderName: rootFolderName,
                relativePath: file.relativePath,
                fileSize: file.fileSize,
                modificationDate: file.modificationDate
            )
            let matchedExactManifest: Bool = {
                guard let record = manifest.records[key] else { return false }
                return existingIds.contains(record.assetLocalIdentifier)
            }()
            let matchedManifestNameSize: Bool = file.fileSize > 0
                && activeNameSizeKeys.contains(
                    ImportSyncManifest.normalizedFileNameSizeKey(
                        fileName: file.fileURL.lastPathComponent,
                        fileSize: file.fileSize
                    )
                )

            if matchedExactManifest || matchedManifestNameSize {
                statuses[file.id] = .alreadyImported
                alreadyCount += 1
            } else if !libraryIndex.isEmpty {
                let fileURL = file.fileURL
                let matched = await libraryIndex.containsMatchAsync(for: file) {
                    await Self.loadLocalVideoDuration(at: fileURL)
                }
                if matched {
                    statuses[file.id] = .alreadyImported
                    alreadyCount += 1
                    matchedByLibrary += 1
                } else {
                    statuses[file.id] = .pendingNew
                    pendingBytes += file.fileSize
                }
            } else {
                statuses[file.id] = .pendingNew
                pendingBytes += file.fileSize
            }
        }

        return PhotoImportDiffSummary(
            statuses: statuses,
            alreadyImportedCount: alreadyCount,
            matchedByPhotoLibraryCount: matchedByLibrary,
            pendingBytes: pendingBytes
        )
    }

    private static func loadLocalVideoDuration(at url: URL) async -> TimeInterval? {
        if !MediaFileClassifier.isExtendedVideoExtension(url) {
            let asset = AVURLAsset(url: url)
            if let duration = try? await asset.load(.duration) {
                let seconds = CMTimeGetSeconds(duration)
                if seconds.isFinite && seconds > 0 {
                    return seconds
                }
            }
        }
        return await VideoTranscoderService.probeDurationAsync(at: url)
    }

    private func batchVerifyExistingAssets(in manifest: ImportSyncManifest) -> Set<String> {
        let allIds = Array(Set(manifest.records.values.map(\.assetLocalIdentifier)))
        guard !allIds.isEmpty else { return [] }
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: allIds, options: nil)
        var existing = Set<String>()
        existing.reserveCapacity(fetched.count)
        fetched.enumerateObjects { asset, _, _ in
            existing.insert(asset.localIdentifier)
        }
        return existing
    }

    private static func friendlyImportError(_ error: Error, isVideo: Bool) -> String {
        if PhotoExportService.isOutOfDiskSpaceError(error) {
            return "手机可用空间不足，无法继续写入相册。"
        }
        let nsError = error as NSError
        if nsError.domain == PHPhotosErrorDomain && nsError.code == 3302 {
            return isVideo
                ? "iOS 相册拒绝导入该视频（已尝试内置 FFmpeg 转换，原文件可能已损坏）。"
                : "iOS 相册不支持该图片格式或文件已损坏。"
        }
        return error.localizedDescription
    }
}

private final class LockedValueBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T

    init(_ initial: T) {
        self.value = initial
    }

    func set(_ newValue: T) {
        lock.lock()
        value = newValue
        lock.unlock()
    }

    func get() -> T {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}
