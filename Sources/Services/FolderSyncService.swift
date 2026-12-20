import CryptoKit
import Foundation

enum FolderSyncError: LocalizedError, Equatable {
    case sourceAccessDenied
    case destinationAccessDenied
    case destinationNotSelected
    case sameSourceAndDestination
    case destinationInsideSource

    var errorDescription: String? {
        switch self {
        case .sourceAccessDenied:
            return "无法读取来源文件夹（如刚重新插拔 U 盘，请重新选择该文件夹）。"
        case .destinationAccessDenied:
            return "无法读写目标文件夹（请重新选择目标目录）。"
        case .destinationNotSelected:
            return "请先选择一个目标文件夹。"
        case .sameSourceAndDestination:
            return "来源文件夹与目标文件夹相同，无需重复复制。"
        case .destinationInsideSource:
            return "目标文件夹不能位于来源文件夹内部，避免循环复制。"
        }
    }
}

/// Fast cryptographic content fingerprint (exact byte size + full SHA-256 for <=192 KB files,
/// or head/middle/tail 64 KB sampled SHA-256 for larger files). Prevents false-positive relocation
/// when two unrelated files happen to share a name or byte size, and safely matches renamed files.
enum FileQuickFingerprint {
    private static let sampleChunkSize = 65_536 // 64 KB

    static func compute(for fileURL: URL, fileSize: Int64) -> String? {
        guard fileSize > 0 else { return nil }
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return nil }
        defer { try? handle.close() }

        var hasher = SHA256()
        var bigEndianSize = fileSize.bigEndian
        withUnsafeBytes(of: &bigEndianSize) { raw in
            hasher.update(bufferPointer: raw)
        }

        do {
            if fileSize <= Int64(sampleChunkSize * 3) {
                while let chunk = try handle.read(upToCount: sampleChunkSize), !chunk.isEmpty {
                    hasher.update(data: chunk)
                }
            } else {
                let headOffset: UInt64 = 0
                let midOffset = UInt64((fileSize - Int64(sampleChunkSize)) / 2)
                let tailOffset = UInt64(fileSize - Int64(sampleChunkSize))

                for offset in [headOffset, midOffset, tailOffset] {
                    try handle.seek(toOffset: offset)
                    guard let chunk = try handle.read(upToCount: sampleChunkSize), !chunk.isEmpty else {
                        return nil
                    }
                    hasher.update(data: chunk)
                }
            }
        } catch {
            return nil
        }

        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

/// Fast lookup index of files already present inside the destination directory.
struct DestinationFolderIndex: Equatable {
    struct IndexedDestinationFile: Equatable {
        let url: URL
        let relativePath: String
        let lowerRelativePath: String
        let fileName: String
        let lowerFileName: String
        let fileSize: Int64
    }

    enum PlannedFileAction: Equatable {
        case pendingNew
        case alreadyImported
        case conflictDifferentSize
        case relocateExisting(IndexedDestinationFile)

        var syncStatus: ImportItemSyncStatus {
            switch self {
            case .pendingNew: return .pendingNew
            case .alreadyImported: return .alreadyImported
            case .conflictDifferentSize: return .conflictDifferentSize
            case .relocateExisting: return .relocateExisting
            }
        }
    }

    private var filesByLowerRelativePath: [String: IndexedDestinationFile]
    private var filesBySize: [Int64: [IndexedDestinationFile]]
    private var nameSizeKeys: Set<String>
    private var fingerprintCache: [String: String] = [:]

    init(
        files: [IndexedDestinationFile] = []
    ) {
        var byPath: [String: IndexedDestinationFile] = [:]
        var bySize: [Int64: [IndexedDestinationFile]] = [:]
        var keys = Set<String>()
        for entry in files {
            byPath[entry.lowerRelativePath] = entry
            if entry.fileSize > 0 {
                bySize[entry.fileSize, default: []].append(entry)
                keys.insert(Self.makeNameSizeKey(fileName: entry.fileName, fileSize: entry.fileSize))
            }
        }
        self.filesByLowerRelativePath = byPath
        self.filesBySize = bySize
        self.nameSizeKeys = keys
    }

    var fileCount: Int {
        filesByLowerRelativePath.count
    }

    static func makeNameSizeKey(fileName: String, fileSize: Int64) -> String {
        let lowerName = fileName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "\(lowerName)::\(fileSize)"
    }

    private mutating func cachedFingerprint(for entry: IndexedDestinationFile) -> String? {
        if let existing = fingerprintCache[entry.lowerRelativePath] {
            return existing
        }
        guard let computed = FileQuickFingerprint.compute(for: entry.url, fileSize: entry.fileSize) else {
            return nil
        }
        fingerprintCache[entry.lowerRelativePath] = computed
        return computed
    }

    mutating func planAction(
        for file: ScannedMediaFile,
        targetRelativePath: String,
        options: ImportOptions,
        protectedLowerPaths: Set<String>,
        claimedLowerPaths: inout Set<String>
    ) -> PlannedFileAction {
        let targetLower = targetRelativePath.lowercased()

        if let existing = filesByLowerRelativePath[targetLower] {
            if options.incrementalSkip && existing.fileSize == file.fileSize {
                return .alreadyImported
            }
            return .conflictDifferentSize
        }

        guard options.incrementalSkip && file.fileSize > 0 else {
            return .pendingNew
        }

        switch options.folderDuplicatePolicy {
        case .copyToNewPath:
            return .pendingNew

        case .skipDuplicate:
            if options.smartMatchExistingDestination {
                let key = Self.makeNameSizeKey(
                    fileName: file.fileURL.lastPathComponent,
                    fileSize: file.fileSize
                )
                if nameSizeKeys.contains(key) {
                    return .alreadyImported
                }
            }
            return .pendingNew

        case .relocateInPlace:
            guard let sameSizeList = filesBySize[file.fileSize], !sameSizeList.isEmpty else {
                return .pendingNew
            }

            let fileLowerName = file.fileURL.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

            // Only consider stray destination files whose current relative path is NOT claimed
            // by any file in the source directory (prevents stealing files that belong in B/ or C/).
            let strayCandidates = sameSizeList.filter { candidate in
                candidate.lowerRelativePath != targetLower
                    && !protectedLowerPaths.contains(candidate.lowerRelativePath)
                    && !claimedLowerPaths.contains(candidate.lowerRelativePath)
            }.sorted { lhs, rhs in
                let lSameName = lhs.lowerFileName == fileLowerName
                let rSameName = rhs.lowerFileName == fileLowerName
                if lSameName != rSameName {
                    return lSameName && !rSameName
                }
                let lDepth = lhs.relativePath.split(separator: "/").count
                let rDepth = rhs.relativePath.split(separator: "/").count
                if lDepth != rDepth {
                    return lDepth < rDepth
                }
                return lhs.relativePath.localizedStandardCompare(rhs.relativePath) == .orderedAscending
            }

            guard !strayCandidates.isEmpty,
                  let sourceFP = FileQuickFingerprint.compute(for: file.fileURL, fileSize: file.fileSize) else {
                return .pendingNew
            }

            for candidate in strayCandidates {
                if let candidateFP = cachedFingerprint(for: candidate), candidateFP == sourceFP {
                    claimedLowerPaths.insert(candidate.lowerRelativePath)
                    return .relocateExisting(candidate)
                }
            }

            return .pendingNew
        }
    }

    mutating func recordWrittenFile(url: URL, relativePath: String, fileName: String, fileSize: Int64) {
        let lowerRel = relativePath.lowercased()
        let entry = IndexedDestinationFile(
            url: url,
            relativePath: relativePath,
            lowerRelativePath: lowerRel,
            fileName: fileName,
            lowerFileName: fileName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
            fileSize: fileSize
        )
        filesByLowerRelativePath[lowerRel] = entry
        if fileSize > 0 {
            filesBySize[fileSize, default: []].removeAll { $0.lowerRelativePath == lowerRel }
            filesBySize[fileSize, default: []].append(entry)
            nameSizeKeys.insert(Self.makeNameSizeKey(fileName: fileName, fileSize: fileSize))
        }
    }

    mutating func recordRelocatedFile(
        from oldEntry: IndexedDestinationFile,
        to newURL: URL,
        newRelativePath: String,
        newFileName: String
    ) {
        filesByLowerRelativePath.removeValue(forKey: oldEntry.lowerRelativePath)
        filesBySize[oldEntry.fileSize]?.removeAll { $0.lowerRelativePath == oldEntry.lowerRelativePath }
        let cachedFP = fingerprintCache.removeValue(forKey: oldEntry.lowerRelativePath)

        recordWrittenFile(
            url: newURL,
            relativePath: newRelativePath,
            fileName: newFileName,
            fileSize: oldEntry.fileSize
        )
        if let cachedFP {
            fingerprintCache[newRelativePath.lowercased()] = cachedFP
        }
    }

    static func build(
        at destinationRootURL: URL,
        fileManager: FileManager = .default
    ) -> DestinationFolderIndex {
        let standardizedRoot = destinationRootURL.standardizedFileURL.path
        let resourceKeys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]

        var entries: [IndexedDestinationFile] = []

        guard let enumerator = fileManager.enumerator(
            at: destinationRootURL,
            includingPropertiesForKeys: Array(resourceKeys),
            options: [.skipsHiddenFiles]
        ) else {
            return DestinationFolderIndex()
        }

        for case let url as URL in enumerator {
            let name = url.lastPathComponent
            if name.hasPrefix(".") || name == "__MACOSX" || FilenameSanitizer.isManagedTempFileName(name) {
                enumerator.skipDescendants()
                continue
            }
            if MediaFileClassifier.shouldIgnoreFileName(name) {
                continue
            }
            guard let values = try? url.resourceValues(forKeys: resourceKeys),
                  values.isRegularFile == true else {
                continue
            }

            let standardizedPath = url.standardizedFileURL.path
            let relPath: String
            if standardizedPath.hasPrefix(standardizedRoot + "/") {
                relPath = String(standardizedPath.dropFirst(standardizedRoot.count + 1))
            } else {
                relPath = name
            }

            let size = Int64(values.fileSize ?? 0)
            entries.append(IndexedDestinationFile(
                url: url,
                relativePath: relPath,
                lowerRelativePath: relPath.lowercased(),
                fileName: name,
                lowerFileName: name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                fileSize: size
            ))
        }

        return DestinationFolderIndex(files: entries)
    }
}

/// Performs non-destructive incremental folder-to-folder synchronization (e.g. USB drive -> local/iCloud folder)
/// with 1 MB chunked streaming copies, instant cancellation, temp-file safety, and automatic duplicate skipping.
final class FolderSyncService {
    private static let copyChunkSize = 1_048_576 // 1 MB per streaming chunk

    private let fileManager: FileManager
    private let requireSecurityScope: Bool

    init(
        fileManager: FileManager = .default,
        requireSecurityScope: Bool = true
    ) {
        self.fileManager = fileManager
        self.requireSecurityScope = requireSecurityScope
    }

    // MARK: - Path Validation & Layout

    static func validateSourceAndDestination(sourceURL: URL, destinationURL: URL) throws {
        let src = normalizeDirectoryPath(sourceURL)
        let dst = normalizeDirectoryPath(destinationURL)
        if src == dst {
            throw FolderSyncError.sameSourceAndDestination
        }
        if dst.hasPrefix(src + "/") {
            throw FolderSyncError.destinationInsideSource
        }
    }

    static func resolveTargetRelativePath(
        for file: ScannedMediaFile,
        options: ImportOptions
    ) -> String {
        switch options.folderSyncLayout {
        case .preserveSubfolders:
            return file.relativePath
        case .flatToRoot:
            return file.fileURL.lastPathComponent
        }
    }

    private static func normalizeDirectoryPath(_ url: URL) -> String {
        var path = url.resolvingSymlinksInPath().standardizedFileURL.path
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }

    // MARK: - Scan & Diff

    func scanForFolderSync(
        sourceURL: URL,
        destinationURL: URL?,
        options: ImportOptions
    ) throws -> FolderImportScanResult {
        if let destinationURL {
            try Self.validateSourceAndDestination(sourceURL: sourceURL, destinationURL: destinationURL)
        }

        let srcAccess = sourceURL.startAccessingSecurityScopedResource()
        if requireSecurityScope && !srcAccess {
            throw FolderSyncError.sourceAccessDenied
        }
        defer {
            if srcAccess {
                sourceURL.stopAccessingSecurityScopedResource()
            }
        }

        var dstAccess = false
        if let destinationURL {
            dstAccess = destinationURL.startAccessingSecurityScopedResource()
            if requireSecurityScope && !dstAccess {
                throw FolderSyncError.destinationAccessDenied
            }
        }
        defer {
            if dstAccess, let destinationURL {
                destinationURL.stopAccessingSecurityScopedResource()
            }
        }

        let rootName = sourceURL.lastPathComponent
        let standardizedRootPath = sourceURL.standardizedFileURL.path
        let resourceKeys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .isDirectoryKey,
            .fileSizeKey,
            .contentModificationDateKey
        ]

        var allMediaForLivePhotoCheck: [ScannedMediaFile] = []
        var files: [ScannedMediaFile] = []
        var subfolderSet = Set<String>()

        if options.includeSubfolders {
            if let enumerator = fileManager.enumerator(
                at: sourceURL,
                includingPropertiesForKeys: Array(resourceKeys),
                options: [.skipsHiddenFiles]
            ) {
                for case let url as URL in enumerator {
                    let name = url.lastPathComponent
                    if name.hasPrefix(".") || name == "__MACOSX" || FilenameSanitizer.isManagedTempFileName(name) {
                        enumerator.skipDescendants()
                        continue
                    }
                    guard let values = try? url.resourceValues(forKeys: resourceKeys),
                          values.isRegularFile == true else {
                        continue
                    }
                    if let mediaOnly = buildMediaOnlyFileForCompanionCheck(
                        url: url,
                        standardizedRootPath: standardizedRootPath,
                        values: values
                    ) {
                        allMediaForLivePhotoCheck.append(mediaOnly)
                    }
                    if let scanned = buildScannedFile(
                        url: url,
                        standardizedRootPath: standardizedRootPath,
                        values: values,
                        options: options
                    ) {
                        files.append(scanned)
                        if let sub = scanned.subfolderName {
                            subfolderSet.insert(sub)
                        }
                    }
                }
            }
        } else {
            let children = (try? fileManager.contentsOfDirectory(
                at: sourceURL,
                includingPropertiesForKeys: Array(resourceKeys),
                options: [.skipsHiddenFiles]
            )) ?? []
            for url in children {
                let name = url.lastPathComponent
                if name.hasPrefix(".") || FilenameSanitizer.isManagedTempFileName(name) {
                    continue
                }
                guard let values = try? url.resourceValues(forKeys: resourceKeys),
                      values.isRegularFile == true else {
                    continue
                }
                if let mediaOnly = buildMediaOnlyFileForCompanionCheck(
                    url: url,
                    standardizedRootPath: standardizedRootPath,
                    values: values
                ) {
                    allMediaForLivePhotoCheck.append(mediaOnly)
                }
                if let scanned = buildScannedFile(
                    url: url,
                    standardizedRootPath: standardizedRootPath,
                    values: values,
                    options: options
                ) {
                    files.append(scanned)
                }
            }
        }

        let naturalSort: (ScannedMediaFile, ScannedMediaFile) -> Bool = { lhs, rhs in
            let lSub = lhs.subfolderName ?? ""
            let rSub = rhs.subfolderName ?? ""
            if lSub != rSub {
                return lSub.localizedStandardCompare(rSub) == .orderedAscending
            }
            return lhs.fileURL.lastPathComponent.localizedStandardCompare(rhs.fileURL.lastPathComponent) == .orderedAscending
        }
        allMediaForLivePhotoCheck.sort(by: naturalSort)
        files.sort(by: naturalSort)

        let livePhotoCompanions = PhotoImportService.buildLivePhotoCompanionMap(
            from: allMediaForLivePhotoCheck,
            visibleFiles: files
        )

        var destinationIndex: DestinationFolderIndex = destinationURL.map {
            DestinationFolderIndex.build(at: $0, fileManager: fileManager)
        } ?? DestinationFolderIndex()

        let protectedLowerPaths = Set(files.map {
            Self.resolveTargetRelativePath(for: $0, options: options).lowercased()
        })
        var claimedLowerPaths = Set<String>()

        var statuses: [String: ImportItemSyncStatus] = [:]
        statuses.reserveCapacity(files.count)
        var relocateSourcesByFileId: [String: String] = [:]
        var alreadyCount = 0
        var relocateCount = 0
        var conflictCount = 0
        var pendingBytes: Int64 = 0

        for file in files {
            let targetRelPath = Self.resolveTargetRelativePath(for: file, options: options)
            let action: DestinationFolderIndex.PlannedFileAction
            if destinationURL != nil {
                action = destinationIndex.planAction(
                    for: file,
                    targetRelativePath: targetRelPath,
                    options: options,
                    protectedLowerPaths: protectedLowerPaths,
                    claimedLowerPaths: &claimedLowerPaths
                )
            } else {
                action = .pendingNew
            }

            let status = action.syncStatus
            statuses[file.id] = status
            switch action {
            case .alreadyImported:
                alreadyCount += 1
            case .relocateExisting(let matchedDest):
                relocateCount += 1
                relocateSourcesByFileId[file.id] = matchedDest.relativePath
            case .conflictDifferentSize:
                conflictCount += 1
                if options.folderConflictPolicy != .skipSameName {
                    pendingBytes += file.fileSize
                }
            case .pendingNew:
                pendingBytes += file.fileSize
            }
        }

        let photoCount = files.filter(\.isPhoto).count
        let videoCount = files.filter(\.isVideo).count
        let otherCount = files.filter(\.isOtherFile).count
        let totalBytes = files.reduce(Int64(0)) { $0 + $1.fileSize }
        let sortedSubfolders = subfolderSet.sorted { $0.localizedStandardCompare($1) == .orderedAscending }

        return FolderImportScanResult(
            rootFolderName: rootName,
            files: files,
            photoCount: photoCount,
            videoCount: videoCount,
            totalBytes: totalBytes,
            subfolderNames: sortedSubfolders,
            alreadyImportedCount: alreadyCount,
            relocateCount: relocateCount,
            otherFileCount: otherCount,
            matchedByDestinationCount: alreadyCount + relocateCount,
            conflictCount: conflictCount,
            pendingBytes: pendingBytes,
            itemStatuses: statuses,
            relocateSourcesByFileId: relocateSourcesByFileId,
            livePhotoCompanionsByFileId: livePhotoCompanions
        )
    }

    func annotateIncompatibleVideos(
        in scan: FolderImportScanResult,
        sourceURL: URL
    ) async -> FolderImportScanResult {
        let srcAccess = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if srcAccess {
                sourceURL.stopAccessingSecurityScopedResource()
            }
        }
        let annotated = await VideoTranscoderService.annotateIncompatibleVideos(scan.files)
        return scan.withAnnotatedFiles(annotated)
    }

    // MARK: - Incremental Streaming Copy Execution

    func syncFiles(
        _ files: [ScannedMediaFile],
        from sourceURL: URL,
        to destinationURL: URL,
        options: ImportOptions,
        control: ExportControlHandle,
        onProgress: @escaping @Sendable (ImportProgress) -> Void
    ) async throws -> ImportSummary {
        try Self.validateSourceAndDestination(sourceURL: sourceURL, destinationURL: destinationURL)
        let startTime = Date()

        let srcAccess = sourceURL.startAccessingSecurityScopedResource()
        if requireSecurityScope && !srcAccess {
            throw FolderSyncError.sourceAccessDenied
        }
        defer {
            if srcAccess {
                sourceURL.stopAccessingSecurityScopedResource()
            }
        }

        let dstAccess = destinationURL.startAccessingSecurityScopedResource()
        if requireSecurityScope && !dstAccess {
            throw FolderSyncError.destinationAccessDenied
        }
        defer {
            if dstAccess {
                destinationURL.stopAccessingSecurityScopedResource()
            }
        }

        _ = FilenameSanitizer.cleanupOrphanedTempFiles(in: destinationURL, fileManager: fileManager)
        var destinationIndex = DestinationFolderIndex.build(at: destinationURL, fileManager: fileManager)
        // Protect ALL relative paths that exist anywhere in sourceURL (even unselected groups like B/ and C/)
        // so relocating stray files into D/ can never steal a file belonging to another source subfolder.
        var protectedLowerPaths = collectAllSourceTargetRelativePaths(in: sourceURL, options: options)
        for file in files {
            protectedLowerPaths.insert(Self.resolveTargetRelativePath(for: file, options: options).lowercased())
        }
        var claimedLowerPaths = Set<String>()

        var progress = ImportProgress()
        progress.totalFiles = files.count
        onProgress(progress)

        let totalExpectedBytes = files.reduce(Int64(0)) { $0 + $1.fileSize }
        var failures: [ImportFailure] = []
        var stopReason: ExportStopReason = .completed

        for file in files {
            if let requested = control.stopReason {
                stopReason = requested
                break
            }

            let targetRelPath = Self.resolveTargetRelativePath(for: file, options: options)
            let targetDirLabel: String = {
                let nsPath = targetRelPath as NSString
                let dirPart = nsPath.deletingLastPathComponent
                return dirPart.isEmpty ? destinationURL.lastPathComponent : dirPart
            }()

            progress.currentAlbumName = targetDirLabel
            progress.currentFileName = file.fileURL.lastPathComponent
            progress.currentOperationDetail = nil
            progress.currentFileProgress = nil
            onProgress(progress)

            let action = destinationIndex.planAction(
                for: file,
                targetRelativePath: targetRelPath,
                options: options,
                protectedLowerPaths: protectedLowerPaths,
                claimedLowerPaths: &claimedLowerPaths
            )

            switch action {
            case .alreadyImported:
                progress.skippedFiles += 1
                progress.processedFiles += 1
                onProgress(progress)
                continue

            case .conflictDifferentSize where options.folderConflictPolicy == .skipSameName:
                progress.skippedFiles += 1
                progress.processedFiles += 1
                onProgress(progress)
                continue

            case .relocateExisting(let matchedDest):
                do {
                    let relocated = try relocateExistingFile(
                        matchedDest,
                        toTargetRelativePath: targetRelPath,
                        destinationRootURL: destinationURL,
                        desiredModificationDate: file.modificationDate
                    )
                    destinationIndex.recordRelocatedFile(
                        from: matchedDest,
                        to: relocated.finalURL,
                        newRelativePath: relocated.relativePath,
                        newFileName: relocated.finalURL.lastPathComponent
                    )
                    progress.relocatedFiles += 1
                    progress.processedFiles += 1
                    onProgress(progress)
                    continue
                } catch {
                    // If same-volume move fails (e.g. cross-mount edge case), safely fall back to
                    // streaming copy without removing the original destination file.
                }

            case .pendingNew, .conflictDifferentSize:
                break
            }

            do {
                var tempTranscodedURL: URL?
                defer {
                    if let tempTranscodedURL {
                        try? fileManager.removeItem(at: tempTranscodedURL)
                    }
                }

                var effectiveTargetRelPath = targetRelPath
                if options.transcodeIncompatibleVideosToMP4 && file.isVideo {
                    let progressSnapshot = progress
                    let transcoded = try await VideoTranscoderService.makeAppleCompatibleMP4IfNeeded(
                        sourceURL: file.fileURL,
                        creationDate: file.modificationDate,
                        fileManager: fileManager,
                        onProgress: { tp in
                            var updated = progressSnapshot
                            updated.currentOperationDetail = tp.formattedSummary
                            updated.currentFileProgress = tp.fraction
                            onProgress(updated)
                        }
                    )
                    progress.currentOperationDetail = nil
                    progress.currentFileProgress = nil
                    if let transcoded {
                        tempTranscodedURL = transcoded
                        let nsRel = effectiveTargetRelPath as NSString
                        let stemPath = nsRel.deletingPathExtension
                        effectiveTargetRelPath = "\(stemPath).mp4"
                    }
                }

                let written = try copySingleFileStreaming(
                    file,
                    sourceURLOverride: tempTranscodedURL,
                    targetRelativePath: effectiveTargetRelPath,
                    destinationRootURL: destinationURL,
                    conflictPolicy: options.folderConflictPolicy,
                    control: control
                )

                if let requested = control.stopReason {
                    stopReason = requested
                    break
                }

                let writtenSize: Int64 = {
                    if let tempTranscodedURL,
                       let attrs = try? fileManager.attributesOfItem(atPath: tempTranscodedURL.path),
                       let s = (attrs[.size] as? NSNumber)?.int64Value, s > 0 {
                        return s
                    }
                    return file.fileSize
                }()

                destinationIndex.recordWrittenFile(
                    url: written.finalURL,
                    relativePath: written.relativePath,
                    fileName: written.finalURL.lastPathComponent,
                    fileSize: writtenSize
                )

                progress.importedFiles += 1
                progress.totalBytesImported += writtenSize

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
                    targetAlbumName: targetDirLabel,
                    reason: error.localizedDescription
                ))
            }

            progress.processedFiles += 1
            onProgress(progress)
        }

        return ImportSummary(
            totalFiles: progress.totalFiles,
            processedFiles: progress.processedFiles,
            importedFiles: progress.importedFiles,
            relocatedFiles: progress.relocatedFiles,
            skippedFiles: progress.skippedFiles,
            failedFiles: progress.failedFiles,
            totalBytesImported: progress.totalBytesImported,
            durationSeconds: Date().timeIntervalSince(startTime),
            stopReason: stopReason,
            failures: failures
        )
    }

    // MARK: - Private Helpers

    private func buildMediaOnlyFileForCompanionCheck(
        url: URL,
        standardizedRootPath: String,
        values: URLResourceValues
    ) -> ScannedMediaFile? {
        let name = url.lastPathComponent
        if MediaFileClassifier.shouldIgnoreFileName(name) {
            return nil
        }
        guard let mediaKind = MediaFileClassifier.classifyForFolderSync(fileURL: url) else {
            return nil
        }
        let standardizedPath = url.standardizedFileURL.path
        let relativePath: String
        if standardizedPath.hasPrefix(standardizedRootPath + "/") {
            relativePath = String(standardizedPath.dropFirst(standardizedRootPath.count + 1))
        } else {
            relativePath = name
        }
        let components = relativePath.split(separator: "/").map(String.init)
        let subfolderName: String? = components.count >= 2 ? components[components.count - 2] : nil
        return ScannedMediaFile(
            fileURL: url,
            relativePath: relativePath,
            subfolderName: subfolderName,
            isVideo: mediaKind == .video,
            fileSize: Int64(values.fileSize ?? 0),
            modificationDate: values.contentModificationDate
        )
    }

    private func buildScannedFile(
        url: URL,
        standardizedRootPath: String,
        values: URLResourceValues,
        options: ImportOptions
    ) -> ScannedMediaFile? {
        let name = url.lastPathComponent
        if MediaFileClassifier.shouldIgnoreFileName(name) {
            return nil
        }

        let mediaKind = MediaFileClassifier.classifyForFolderSync(fileURL: url)
        let isVideo: Bool
        let isOtherFile: Bool

        if let mediaKind {
            switch options.mediaFilter {
            case .all:
                isVideo = (mediaKind == .video)
                isOtherFile = false
            case .photosOnly:
                guard mediaKind == .image else { return nil }
                isVideo = false
                isOtherFile = false
            case .videosOnly:
                guard mediaKind == .video else { return nil }
                isVideo = true
                isOtherFile = false
            }
        } else {
            guard options.includeNonMediaFiles && options.mediaFilter == .all else {
                return nil
            }
            isVideo = false
            isOtherFile = true
        }

        let standardizedPath = url.standardizedFileURL.path
        let relativePath: String
        if standardizedPath.hasPrefix(standardizedRootPath + "/") {
            relativePath = String(standardizedPath.dropFirst(standardizedRootPath.count + 1))
        } else {
            relativePath = name
        }

        let components = relativePath.split(separator: "/").map(String.init)
        let subfolderName: String? = components.count >= 2 ? components[components.count - 2] : nil

        let size = Int64(values.fileSize ?? 0)
        return ScannedMediaFile(
            fileURL: url,
            relativePath: relativePath,
            subfolderName: subfolderName,
            isVideo: isVideo,
            fileSize: size,
            modificationDate: values.contentModificationDate,
            pairedVideoURL: nil,
            isOtherFile: isOtherFile
        )
    }

    private func collectAllSourceTargetRelativePaths(
        in sourceURL: URL,
        options: ImportOptions
    ) -> Set<String> {
        let standardizedRoot = sourceURL.standardizedFileURL.path
        let resourceKeys: Set<URLResourceKey> = [.isRegularFileKey]
        var paths = Set<String>()

        guard let enumerator = fileManager.enumerator(
            at: sourceURL,
            includingPropertiesForKeys: Array(resourceKeys),
            options: [.skipsHiddenFiles]
        ) else {
            return paths
        }

        for case let url as URL in enumerator {
            let name = url.lastPathComponent
            if name.hasPrefix(".") || name == "__MACOSX" || FilenameSanitizer.isManagedTempFileName(name) {
                enumerator.skipDescendants()
                continue
            }
            if MediaFileClassifier.shouldIgnoreFileName(name) {
                continue
            }
            guard let values = try? url.resourceValues(forKeys: resourceKeys),
                  values.isRegularFile == true else {
                continue
            }
            let standardizedPath = url.standardizedFileURL.path
            let relPath: String
            if standardizedPath.hasPrefix(standardizedRoot + "/") {
                relPath = String(standardizedPath.dropFirst(standardizedRoot.count + 1))
            } else {
                relPath = name
            }
            let mappedPath = options.folderSyncLayout == .flatToRoot ? name : relPath
            paths.insert(mappedPath.lowercased())
        }
        return paths
    }

    private func relocateExistingFile(
        _ existing: DestinationFolderIndex.IndexedDestinationFile,
        toTargetRelativePath targetRelativePath: String,
        destinationRootURL: URL,
        desiredModificationDate: Date?
    ) throws -> (finalURL: URL, relativePath: String) {
        let pathComponents = targetRelativePath.split(separator: "/").map(String.init)
        let rawFileName = pathComponents.last ?? existing.fileName
        let dirComponents = pathComponents.dropLast()

        var targetDirURL = destinationRootURL
        var cleanDirParts: [String] = []
        for comp in dirComponents {
            let safeComp = FilenameSanitizer.sanitizeFolderName(comp, fallback: "文件夹")
            targetDirURL = targetDirURL.appendingPathComponent(safeComp, isDirectory: true)
            cleanDirParts.append(safeComp)
        }

        if !fileManager.fileExists(atPath: targetDirURL.path) {
            try fileManager.createDirectory(at: targetDirURL, withIntermediateDirectories: true)
        }

        let destinationURL = targetDirURL.appendingPathComponent(rawFileName)
        guard !fileManager.fileExists(atPath: destinationURL.path) else {
            throw CocoaError(.fileWriteFileExists)
        }

        try fileManager.moveItem(at: existing.url, to: destinationURL)
        if let modDate = desiredModificationDate {
            try? fileManager.setAttributes([.modificationDate: modDate], ofItemAtPath: destinationURL.path)
        }

        let finalFileName = destinationURL.lastPathComponent
        let finalRelPath = cleanDirParts.isEmpty
            ? finalFileName
            : (cleanDirParts + [finalFileName]).joined(separator: "/")
        return (destinationURL, finalRelPath)
    }

    private func copySingleFileStreaming(
        _ file: ScannedMediaFile,
        sourceURLOverride: URL? = nil,
        targetRelativePath: String,
        destinationRootURL: URL,
        conflictPolicy: FolderConflictPolicy,
        control: ExportControlHandle
    ) throws -> (finalURL: URL, relativePath: String) {
        let pathComponents = targetRelativePath.split(separator: "/").map(String.init)
        let rawFileName = pathComponents.last ?? file.fileURL.lastPathComponent
        let dirComponents = pathComponents.dropLast()

        var targetDirURL = destinationRootURL
        var cleanDirParts: [String] = []
        for comp in dirComponents {
            let safeComp = FilenameSanitizer.sanitizeFolderName(comp, fallback: "文件夹")
            targetDirURL = targetDirURL.appendingPathComponent(safeComp, isDirectory: true)
            cleanDirParts.append(safeComp)
        }

        if !fileManager.fileExists(atPath: targetDirURL.path) {
            try fileManager.createDirectory(at: targetDirURL, withIntermediateDirectories: true)
        }

        let preferredURL = targetDirURL.appendingPathComponent(rawFileName)
        let tempName = "\(FilenameSanitizer.tempFilePrefix)\(UUID().uuidString)_\(rawFileName)"
        let tempURL = targetDirURL.appendingPathComponent(tempName)

        fileManager.createFile(atPath: tempURL.path, contents: nil)
        var didFinalize = false
        defer {
            if !didFinalize {
                try? fileManager.removeItem(at: tempURL)
            }
        }

        let reader = try FileHandle(forReadingFrom: sourceURLOverride ?? file.fileURL)
        defer { try? reader.close() }

        let writer = try FileHandle(forWritingTo: tempURL)
        defer { try? writer.close() }

        while true {
            if control.stopReason != nil {
                return (preferredURL, targetRelativePath)
            }
            let chunk: Data? = try autoreleasepool {
                try reader.read(upToCount: Self.copyChunkSize)
            }
            guard let data = chunk, !data.isEmpty else {
                break
            }
            try writer.write(contentsOf: data)
        }

        try writer.synchronize()
        try writer.close()
        try reader.close()

        if let modDate = file.modificationDate {
            try? fileManager.setAttributes([.modificationDate: modDate], ofItemAtPath: tempURL.path)
        }

        let finalURL: URL
        if fileManager.fileExists(atPath: preferredURL.path) {
            switch conflictPolicy {
            case .keepBothRename:
                finalURL = FilenameSanitizer.uniqueDestinationURL(
                    in: targetDirURL,
                    preferredFileName: rawFileName,
                    fileManager: fileManager
                )
                try fileManager.moveItem(at: tempURL, to: finalURL)
            case .overwriteExisting:
                _ = try fileManager.replaceItemAt(preferredURL, withItemAt: tempURL)
                finalURL = preferredURL
            case .skipSameName:
                return (preferredURL, targetRelativePath)
            }
        } else {
            try fileManager.moveItem(at: tempURL, to: preferredURL)
            finalURL = preferredURL
        }

        didFinalize = true
        let finalFileName = finalURL.lastPathComponent
        let finalRelPath = cleanDirParts.isEmpty
            ? finalFileName
            : (cleanDirParts + [finalFileName]).joined(separator: "/")
        return (finalURL, finalRelPath)
    }
}
