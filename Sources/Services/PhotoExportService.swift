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

/// Lightweight disk index of files already present in the export destination folder.
/// Enables zero-history duplicate recognition and skipping even when `.photo-folder-sync.json`
/// is missing, files were copied/exported by another tool, or filenames carry order prefixes / suffixes.
struct ExportDestinationIndex: Equatable {
    struct IndexedExportFile: Equatable {
        let url: URL
        let relativePath: String
        let relativeFolder: String
        let fileName: String
        let fileSize: Int64
    }

    private var folderNameSizeMap: [String: IndexedExportFile] = [:]
    private var folderCanonicalNameSizeMap: [String: IndexedExportFile] = [:]
    private var globalNameSizeMap: [String: IndexedExportFile] = [:]
    private var globalCanonicalNameSizeMap: [String: IndexedExportFile] = [:]
    private var filesByFolderAndSize: [String: [IndexedExportFile]] = [:]
    private var filesByGlobalSize: [Int64: [IndexedExportFile]] = [:]
    private var fingerprintCache: [String: String] = [:]

    init(files: [IndexedExportFile] = []) {
        for entry in files {
            insert(entry)
        }
    }

    var isEmpty: Bool {
        globalNameSizeMap.isEmpty
    }

    static func build(in rootURL: URL, fileManager: FileManager = .default) -> ExportDestinationIndex {
        let standardizedRootPath = rootURL.standardizedFileURL.path
        let resourceKeys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .isDirectoryKey,
            .fileSizeKey
        ]
        guard let enumerator = fileManager.enumerator(
            at: rootURL,
            includingPropertiesForKeys: Array(resourceKeys),
            options: [.skipsHiddenFiles]
        ) else {
            return ExportDestinationIndex()
        }

        var entries: [IndexedExportFile] = []
        for case let url as URL in enumerator {
            let name = url.lastPathComponent
            if name.hasPrefix(".") || name == "__MACOSX" || FilenameSanitizer.isManagedTempFileName(name) {
                if let values = try? url.resourceValues(forKeys: [.isDirectoryKey]), values.isDirectory == true {
                    enumerator.skipDescendants()
                }
                continue
            }
            guard let values = try? url.resourceValues(forKeys: resourceKeys),
                  values.isRegularFile == true,
                  let rawSize = values.fileSize,
                  rawSize > 0 else {
                continue
            }

            let standardizedPath = url.standardizedFileURL.path
            let relativePath: String
            if standardizedPath.hasPrefix(standardizedRootPath + "/") {
                relativePath = String(standardizedPath.dropFirst(standardizedRootPath.count + 1))
            } else {
                relativePath = name
            }

            let relativeFolder: String
            if let slashIdx = relativePath.lastIndex(of: "/") {
                relativeFolder = String(relativePath[..<slashIdx])
            } else {
                relativeFolder = ""
            }

            entries.append(IndexedExportFile(
                url: url,
                relativePath: relativePath,
                relativeFolder: relativeFolder,
                fileName: name,
                fileSize: Int64(rawSize)
            ))
        }

        return ExportDestinationIndex(files: entries)
    }

    /// Normalizes a filename for duplicate matching by lowercasing and stripping leading
    /// order prefixes (e.g. `0001_IMG_1234.HEIC`) and trailing duplicate suffixes
    /// (e.g. `IMG_1234_2.HEIC` or `IMG_1234 (2).HEIC`) without touching normal 4-digit camera IDs.
    static func canonicalFileName(_ fileName: String) -> String {
        var normalized = fileName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        // Strip leading 4+ digit order prefix added by FilenameSanitizer.numberedFileName (e.g. "0001_")
        if let underscoreIdx = normalized.firstIndex(of: "_") {
            let prefix = normalized[..<underscoreIdx]
            let restStart = normalized.index(after: underscoreIdx)
            if prefix.count >= 4, prefix.allSatisfy(\.isASCII), prefix.allSatisfy(\.isNumber), restStart < normalized.endIndex {
                normalized = String(normalized[restStart...])
            }
        }

        let nsName = normalized as NSString
        let ext = nsName.pathExtension
        var stem = ext.isEmpty ? normalized : nsName.deletingPathExtension

        // Strip trailing " (N)" duplicate suffix (e.g. "img_1234 (2)")
        if stem.hasSuffix(")"), let openIdx = stem.lastIndex(of: "(") {
            let insideStart = stem.index(after: openIdx)
            let insideEnd = stem.index(before: stem.endIndex)
            let numStr = stem[insideStart..<insideEnd]
            if !numStr.isEmpty, !numStr.hasPrefix("0"), let num = Int(numStr), num >= 2, num <= 999 {
                let candidateStem = stem[..<openIdx].trimmingCharacters(in: .whitespaces)
                if !candidateStem.isEmpty {
                    stem = candidateStem
                }
            }
        }

        // Strip trailing "_N" collision suffix produced by FilenameSanitizer.uniqueDestinationURL (N >= 2, no leading zero)
        if let underscoreIdx = stem.lastIndex(of: "_") {
            let suffixStart = stem.index(after: underscoreIdx)
            let numStr = stem[suffixStart...]
            if !numStr.isEmpty, numStr.count <= 3, !numStr.hasPrefix("0"),
               let num = Int(numStr), num >= 2 {
                let candidateStem = String(stem[..<underscoreIdx])
                if !candidateStem.isEmpty {
                    stem = candidateStem
                }
            }
        }

        return ext.isEmpty ? stem : "\(stem).\(ext)"
    }

    func findMetadataMatch(
        inRelativeFolder relativeFolder: String,
        sanitizedFileName: String,
        preferredFileName: String,
        expectedSize: Int64,
        matchAcrossFolders: Bool
    ) -> IndexedExportFile? {
        guard expectedSize > 0, !isEmpty else { return nil }

        let folderKey = Self.normalizeFolder(relativeFolder)
        let lowerPreferred = preferredFileName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lowerSanitized = sanitizedFileName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let canonical = Self.canonicalFileName(sanitizedFileName)

        if let hit = folderNameSizeMap[Self.folderKey(folder: folderKey, name: lowerPreferred, size: expectedSize)] {
            return hit
        }
        if lowerSanitized != lowerPreferred,
           let hit = folderNameSizeMap[Self.folderKey(folder: folderKey, name: lowerSanitized, size: expectedSize)] {
            return hit
        }
        if let hit = folderCanonicalNameSizeMap[Self.folderKey(folder: folderKey, name: canonical, size: expectedSize)] {
            return hit
        }

        guard matchAcrossFolders else { return nil }

        if let hit = globalNameSizeMap[Self.globalKey(name: lowerSanitized, size: expectedSize)] {
            return hit
        }
        if lowerPreferred != lowerSanitized,
           let hit = globalNameSizeMap[Self.globalKey(name: lowerPreferred, size: expectedSize)] {
            return hit
        }
        if let hit = globalCanonicalNameSizeMap[Self.globalKey(name: canonical, size: expectedSize)] {
            return hit
        }

        return nil
    }

    mutating func findContentMatch(
        forTempFile tempURL: URL,
        fileSize: Int64,
        inRelativeFolder relativeFolder: String,
        matchAcrossFolders: Bool
    ) -> IndexedExportFile? {
        guard fileSize > 0 else { return nil }

        let folderKey = Self.normalizeFolder(relativeFolder)
        let sameFolderCandidates = filesByFolderAndSize["\(folderKey)::\(fileSize)"] ?? []
        let globalCandidates = matchAcrossFolders ? (filesByGlobalSize[fileSize] ?? []) : []
        guard !sameFolderCandidates.isEmpty || !globalCandidates.isEmpty else {
            return nil
        }

        guard let tempFingerprint = FileQuickFingerprint.compute(for: tempURL, fileSize: fileSize) else {
            return nil
        }

        var checkedPaths = Set<String>()
        for candidate in sameFolderCandidates {
            let pathKey = candidate.relativePath.lowercased()
            checkedPaths.insert(pathKey)
            if cachedFingerprint(for: candidate) == tempFingerprint {
                return candidate
            }
        }

        if matchAcrossFolders {
            for candidate in globalCandidates {
                let pathKey = candidate.relativePath.lowercased()
                if checkedPaths.contains(pathKey) { continue }
                if cachedFingerprint(for: candidate) == tempFingerprint {
                    return candidate
                }
            }
        }

        return nil
    }

    mutating func recordExportedFile(
        url: URL,
        relativePath: String,
        relativeFolder: String,
        fileSize: Int64
    ) {
        guard fileSize > 0 else { return }
        let entry = IndexedExportFile(
            url: url,
            relativePath: relativePath,
            relativeFolder: relativeFolder,
            fileName: url.lastPathComponent,
            fileSize: fileSize
        )
        insert(entry)
    }

    private mutating func insert(_ entry: IndexedExportFile) {
        guard entry.fileSize > 0 else { return }
        let folderKey = Self.normalizeFolder(entry.relativeFolder)
        let lowerName = entry.fileName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let canonical = Self.canonicalFileName(entry.fileName)

        let fKey = Self.folderKey(folder: folderKey, name: lowerName, size: entry.fileSize)
        if folderNameSizeMap[fKey] == nil {
            folderNameSizeMap[fKey] = entry
        }
        let fcKey = Self.folderKey(folder: folderKey, name: canonical, size: entry.fileSize)
        if folderCanonicalNameSizeMap[fcKey] == nil {
            folderCanonicalNameSizeMap[fcKey] = entry
        }
        let gKey = Self.globalKey(name: lowerName, size: entry.fileSize)
        if globalNameSizeMap[gKey] == nil {
            globalNameSizeMap[gKey] = entry
        }
        let gcKey = Self.globalKey(name: canonical, size: entry.fileSize)
        if globalCanonicalNameSizeMap[gcKey] == nil {
            globalCanonicalNameSizeMap[gcKey] = entry
        }

        filesByFolderAndSize["\(folderKey)::\(entry.fileSize)", default: []].append(entry)
        filesByGlobalSize[entry.fileSize, default: []].append(entry)
    }

    private mutating func cachedFingerprint(for entry: IndexedExportFile) -> String? {
        let key = entry.relativePath.lowercased()
        if let cached = fingerprintCache[key] {
            return cached
        }
        guard let computed = FileQuickFingerprint.compute(for: entry.url, fileSize: entry.fileSize) else {
            return nil
        }
        fingerprintCache[key] = computed
        return computed
    }

    private static func normalizeFolder(_ folder: String) -> String {
        folder.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
    }

    private static func folderKey(folder: String, name: String, size: Int64) -> String {
        "\(folder)::\(name)::\(size)"
    }

    private static func globalKey(name: String, size: Int64) -> String {
        "\(name)::\(size)"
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
        guard hasAccess || fileManager.isReadableFile(atPath: destinationRootURL.path) else { return nil }
        defer {
            if hasAccess {
                destinationRootURL.stopAccessingSecurityScopedResource()
            }
        }

        let manifest = SyncManifestStore.load(from: destinationRootURL, fileManager: fileManager)
        let destinationIndex: ExportDestinationIndex = options.incrementalSkip
            ? ExportDestinationIndex.build(in: destinationRootURL, fileManager: fileManager)
            : ExportDestinationIndex()
        let workItems = resolveWorkItems(for: source, options: options, manifest: manifest)

        var alreadyExported = 0
        var matchedByDestination = 0
        var pending = 0
        var estimatedBytes: Int64 = 0

        for (index, item) in workItems.enumerated() {
            let resources = Self.selectResources(for: item.asset, options: options)
            guard !resources.isEmpty else { continue }

            var allResourcesSynced = options.incrementalSkip
            var matchedAnyByDisk = false
            var itemPendingBytes: Int64 = 0

            for resource in resources {
                let expectedBytes = Self.estimatedFileSize(for: resource)
                if options.incrementalSkip {
                    let match = findExistingExportMatch(
                        for: resource,
                        item: item,
                        index: index,
                        totalCount: workItems.count,
                        expectedBytes: expectedBytes,
                        options: options,
                        manifest: manifest,
                        destinationIndex: destinationIndex,
                        destinationRootURL: destinationRootURL
                    )
                    if let match {
                        if match.fromDiskIndex {
                            matchedAnyByDisk = true
                        }
                        continue
                    }
                }
                allResourcesSynced = false
                itemPendingBytes += expectedBytes
            }

            if allResourcesSynced {
                alreadyExported += 1
                if matchedAnyByDisk {
                    matchedByDestination += 1
                }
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
            availableDestinationBytes: availableBytes,
            matchedByDestinationAssets: matchedByDestination
        )
    }

    /// Returns the subset of `assetIds` that are already present in `destinationRootURL`
    /// (via sync manifest or matching files on disk) so pickers like "最近保存" can badge them.
    func findAlreadyExportedAssetIds(
        assetIds: [String],
        destinationRootURL: URL,
        options: ExportOptions,
        folderName: String = "最近保存"
    ) -> Set<String> {
        guard !assetIds.isEmpty, options.incrementalSkip else { return [] }
        let hasAccess = destinationRootURL.startAccessingSecurityScopedResource()
        guard hasAccess || fileManager.isReadableFile(atPath: destinationRootURL.path) else { return [] }
        defer {
            if hasAccess {
                destinationRootURL.stopAccessingSecurityScopedResource()
            }
        }

        let manifest = SyncManifestStore.load(from: destinationRootURL, fileManager: fileManager)
        let destinationIndex = ExportDestinationIndex.build(in: destinationRootURL, fileManager: fileManager)
        let workItems = resolveWorkItems(
            for: .pickedAssets(assetIds: assetIds, folderName: folderName),
            options: options,
            manifest: manifest
        )

        var exportedIds = Set<String>()
        for (index, item) in workItems.enumerated() {
            let resources = Self.selectResources(for: item.asset, options: options)
            guard !resources.isEmpty else { continue }
            var allMatched = true
            for resource in resources {
                let expectedBytes = Self.estimatedFileSize(for: resource)
                if findExistingExportMatch(
                    for: resource,
                    item: item,
                    index: index,
                    totalCount: workItems.count,
                    expectedBytes: expectedBytes,
                    options: options,
                    manifest: manifest,
                    destinationIndex: destinationIndex,
                    destinationRootURL: destinationRootURL
                ) == nil {
                    allMatched = false
                    break
                }
            }
            if allMatched {
                exportedIds.insert(item.asset.localIdentifier)
            }
        }
        return exportedIds
    }

    private struct ExistingExportMatch {
        let relativePath: String
        let fileSize: Int64
        let fromDiskIndex: Bool
    }

    private func findExistingExportMatch(
        for resource: PHAssetResource,
        item: ExportWorkItem,
        index: Int,
        totalCount: Int,
        expectedBytes: Int64,
        options: ExportOptions,
        manifest: SyncManifest,
        destinationIndex: ExportDestinationIndex,
        destinationRootURL: URL
    ) -> ExistingExportMatch? {
        let tag = Self.resourceTag(for: resource.type)
        let exactKey = SyncManifest.recordKey(
            scopeId: item.scopeId,
            assetId: item.asset.localIdentifier,
            resourceTag: tag
        )
        if let record = manifest.records[exactKey],
           manifest.existingValidFileURL(forKey: exactKey, in: destinationRootURL, fileManager: fileManager) != nil {
            return ExistingExportMatch(relativePath: record.relativePath, fileSize: record.fileSize, fromDiskIndex: false)
        }

        if let crossRecord = manifest.existingValidFileURL(
            matchingAssetId: item.asset.localIdentifier,
            resourceTag: tag,
            preferredRelativeFolder: item.relativeFolder,
            allowAnyFolder: options.smartMatchExistingDestination,
            in: destinationRootURL,
            fileManager: fileManager
        ) {
            return ExistingExportMatch(relativePath: crossRecord.relativePath, fileSize: crossRecord.fileSize, fromDiskIndex: false)
        }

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
                totalCount: totalCount
            )
            : sanitizedName

        if let diskHit = destinationIndex.findMetadataMatch(
            inRelativeFolder: item.relativeFolder,
            sanitizedFileName: sanitizedName,
            preferredFileName: preferredFileName,
            expectedSize: expectedBytes,
            matchAcrossFolders: options.smartMatchExistingDestination
        ) {
            return ExistingExportMatch(relativePath: diskHit.relativePath, fileSize: diskHit.fileSize, fromDiskIndex: true)
        }

        return nil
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
        guard hasAccess || fileManager.isWritableFile(atPath: destinationRootURL.path) else {
            throw PhotoExportError.folderAccessDenied
        }
        defer {
            if hasAccess {
                destinationRootURL.stopAccessingSecurityScopedResource()
            }
        }

        // Clean orphaned temp files left over from any previous interrupted run.
        let cleanedTempCount = FilenameSanitizer.cleanupOrphanedTempFiles(
            in: destinationRootURL,
            fileManager: fileManager
        )

        var manifest = SyncManifestStore.load(from: destinationRootURL, fileManager: fileManager)
        var destinationIndex: ExportDestinationIndex = options.incrementalSkip
            ? ExportDestinationIndex.build(in: destinationRootURL, fileManager: fileManager)
            : ExportDestinationIndex()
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
            if options.organizationMode == .byYearMonth || item.relativeFolder.isEmpty {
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
            var assetResolvedYearMonth: (folderName: String, effectiveDate: Date?)?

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

                let expectedBytes = Self.estimatedFileSize(for: resource)
                progress.currentFileName = preferredFileName
                progress.currentFileFraction = 0
                progress.currentFileBytesWritten = 0
                progress.currentFileExpectedBytes = expectedBytes

                if options.incrementalSkip,
                   let existingMatch = findExistingExportMatch(
                        for: resource,
                        item: item,
                        index: index,
                        totalCount: workItems.count,
                        expectedBytes: expectedBytes,
                        options: options,
                        manifest: manifest,
                        destinationIndex: destinationIndex,
                        destinationRootURL: destinationRootURL
                   ) {
                    if existingMatch.fromDiskIndex {
                        let backfilled = SyncRecord(
                            albumId: item.scopeId,
                            assetId: item.asset.localIdentifier,
                            resourceTag: resourceTag,
                            relativePath: existingMatch.relativePath,
                            fileSize: existingMatch.fileSize,
                            exportedAt: Date()
                        )
                        manifest.upsert(backfilled)
                        try? SyncManifestStore.appendWALRecord(
                            backfilled,
                            folderMapping: item.albumFolderMapping,
                            to: destinationRootURL,
                            fileManager: fileManager
                        )
                    }
                    progress.skippedFiles += 1
                    emitProgress(progress, false)
                    continue
                }

                emitProgress(progress, true)

                do {
                    let baseTotalBytes = progress.totalBytesWritten
                    let snapshotProgress = progress

                    let streamed = try await streamResourceToTempFile(
                        resource,
                        in: targetDirURL,
                        preferredFileName: preferredFileName,
                        expectedBytes: expectedBytes,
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

                    let effectiveRelativeFolder: String
                    let effectiveScopeId: String
                    let effectiveTargetDirURL: URL
                    let fileDateToApply: Date?

                    if options.organizationMode == .byYearMonth {
                        let resolvedYM: (folderName: String, effectiveDate: Date?)
                        if let cached = assetResolvedYearMonth {
                            resolvedYM = cached
                        } else {
                            let resourceIsVideo = (resource.type == .video
                                || resource.type == .fullSizeVideo
                                || resource.type == .pairedVideo
                                || resource.type == .fullSizePairedVideo)
                            let computed = await Self.resolveYearMonthExportDestination(
                                tempFileURL: streamed.tempURL,
                                originalFilename: resource.originalFilename,
                                isVideo: resourceIsVideo,
                                fallbackAssetDate: item.asset.creationDate
                            )
                            assetResolvedYearMonth = computed
                            resolvedYM = computed
                        }
                        effectiveRelativeFolder = resolvedYM.folderName
                        effectiveScopeId = "ym::\(resolvedYM.folderName)"
                        effectiveTargetDirURL = effectiveRelativeFolder.isEmpty
                            ? destinationRootURL
                            : destinationRootURL.appendingPathComponent(effectiveRelativeFolder, isDirectory: true)
                        fileDateToApply = (options.fileDateStrategy == .originalCreationDate)
                            ? (resolvedYM.effectiveDate ?? item.asset.creationDate)
                            : nil
                    } else {
                        effectiveRelativeFolder = item.relativeFolder
                        effectiveScopeId = item.scopeId
                        effectiveTargetDirURL = targetDirURL
                        fileDateToApply = (options.fileDateStrategy == .originalCreationDate)
                            ? item.asset.creationDate
                            : nil
                    }

                    // If byYearMonth resolved to a real earlier month, verify manifest & disk dedup in that real folder.
                    if options.incrementalSkip && options.organizationMode == .byYearMonth && effectiveScopeId != item.scopeId {
                        let correctedKey = SyncManifest.recordKey(
                            albumId: effectiveScopeId,
                            assetId: item.asset.localIdentifier,
                            resourceTag: resourceTag
                        )
                        if manifest.records[correctedKey] != nil,
                           manifest.existingValidFileURL(forKey: correctedKey, in: destinationRootURL, fileManager: fileManager) != nil {
                            try? fileManager.removeItem(at: streamed.tempURL)
                            progress.skippedFiles += 1
                            progress.totalBytesWritten = baseTotalBytes
                            progress.currentFileFraction = 1.0
                            emitProgress(progress, false)
                            continue
                        }
                    }

                    // Zero-false-positive cryptographic content check before committing to disk:
                    // catches renamed existing files and assets whose PhotoKit fileSize was 0.
                    if options.incrementalSkip,
                       let contentMatch = destinationIndex.findContentMatch(
                            forTempFile: streamed.tempURL,
                            fileSize: streamed.bytesWritten,
                            inRelativeFolder: effectiveRelativeFolder,
                            matchAcrossFolders: options.smartMatchExistingDestination
                       ) {
                        try? fileManager.removeItem(at: streamed.tempURL)
                        let backfilled = SyncRecord(
                            albumId: effectiveScopeId,
                            assetId: item.asset.localIdentifier,
                            resourceTag: resourceTag,
                            relativePath: contentMatch.relativePath,
                            fileSize: contentMatch.fileSize,
                            exportedAt: Date()
                        )
                        manifest.upsert(backfilled)
                        try? SyncManifestStore.appendWALRecord(
                            backfilled,
                            folderMapping: item.albumFolderMapping,
                            to: destinationRootURL,
                            fileManager: fileManager
                        )
                        progress.skippedFiles += 1
                        progress.totalBytesWritten = baseTotalBytes
                        progress.currentFileFraction = 1.0
                        emitProgress(progress, false)
                        continue
                    }

                    if !effectiveRelativeFolder.isEmpty {
                        do {
                            try fileManager.createDirectory(at: effectiveTargetDirURL, withIntermediateDirectories: true)
                        } catch {
                            try? fileManager.removeItem(at: streamed.tempURL)
                            if Self.isOutOfDiskSpaceError(error) {
                                stopReason = .outOfDiskSpace
                                break outerLoop
                            }
                            throw error
                        }
                    }

                    let destinationURL = FilenameSanitizer.uniqueDestinationURL(
                        in: effectiveTargetDirURL,
                        preferredFileName: preferredFileName,
                        fileManager: fileManager
                    )

                    do {
                        try fileManager.moveItem(at: streamed.tempURL, to: destinationURL)
                    } catch {
                        try? fileManager.removeItem(at: streamed.tempURL)
                        throw error
                    }

                    if let date = fileDateToApply {
                        try? fileManager.setAttributes(
                            [.creationDate: date, .modificationDate: date],
                            ofItemAtPath: destinationURL.path
                        )
                    }

                    let bytesWritten = streamed.bytesWritten
                    let relativePath = effectiveRelativeFolder.isEmpty
                        ? destinationURL.lastPathComponent
                        : "\(effectiveRelativeFolder)/\(destinationURL.lastPathComponent)"

                    let record = SyncRecord(
                        albumId: effectiveScopeId,
                        assetId: item.asset.localIdentifier,
                        resourceTag: resourceTag,
                        relativePath: relativePath,
                        fileSize: bytesWritten,
                        exportedAt: Date()
                    )
                    manifest.upsert(record)
                    destinationIndex.recordExportedFile(
                        url: destinationURL,
                        relativePath: relativePath,
                        relativeFolder: effectiveRelativeFolder,
                        fileSize: bytesWritten
                    )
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

    private func streamResourceToTempFile(
        _ resource: PHAssetResource,
        in directory: URL,
        preferredFileName: String,
        expectedBytes: Int64,
        allowNetworkAccess: Bool,
        control: ExportControlHandle,
        onFileProgress: @escaping @Sendable (Double, Int64) -> Void
    ) async throws -> (tempURL: URL, bytesWritten: Int64) {
        if control.stopReason != nil || Task.isCancelled {
            throw CancellationError()
        }

        let tempURL = directory.appendingPathComponent(
            "\(FilenameSanitizer.tempFilePrefix)\(UUID().uuidString)_\(preferredFileName)"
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

            return (tempURL, writtenBytes)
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

    /// Verifies the actual EXIF / QuickTime capture date (and earlier filename timestamp) of a streamed
    /// export temp file before committing it into its final `YYYY-MM` folder, falling back to `PHAsset.creationDate`
    /// only when neither yields a real capture time.
    static func resolveYearMonthExportDestination(
        tempFileURL: URL,
        originalFilename: String,
        isVideo: Bool,
        fallbackAssetDate: Date?,
        now: Date = Date(),
        zone: TimeZone = .current
    ) async -> (folderName: String, effectiveDate: Date?) {
        let effectiveDate = await MediaCreationDateResolver.resolveExportedMediaDate(
            fileURL: tempFileURL,
            originalFilename: originalFilename,
            isVideo: isVideo,
            fallbackAssetDate: fallbackAssetDate,
            now: now,
            zone: zone
        )
        let folderName = FilenameSanitizer.yearMonthFolderName(for: effectiveDate, timeZone: zone)
        return (folderName, effectiveDate)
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
