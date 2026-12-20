import Foundation

enum FolderTimeStyle: String, Codable, CaseIterable, Identifiable {
    case yearSlashMonth
    case yearDashMonth

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .yearSlashMonth:
            return "年份/月份"
        case .yearDashMonth:
            return "年份-月份"
        }
    }

    var shortDescription: String {
        switch self {
        case .yearSlashMonth:
            return "按各文件真实年份建主目录、按月份建子目录（如 2025/8月、2026/10月）"
        case .yearDashMonth:
            return "按各文件真实「年份-月份」建一级目录（如 2025-08、2026-10）"
        }
    }

    func folderPath(for date: Date?, timeZone: TimeZone = .current) -> String {
        guard let date else { return "未知日期" }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let comps = calendar.dateComponents([.year, .month], from: date)
        guard let year = comps.year, let month = comps.month else { return "未知日期" }
        switch self {
        case .yearSlashMonth:
            return "\(year)/\(month)月"
        case .yearDashMonth:
            return String(format: "%04d-%02d", year, month)
        }
    }
}

enum FolderTimeOperationMode: String, Codable, CaseIterable, Identifiable {
    case moveInPlace
    case copyToDestination

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .moveInPlace:
            return "原地移动整理"
        case .copyToDestination:
            return "复制到新目录"
        }
    }
}

struct FolderTimeOrganizerOptions: Equatable {
    var style: FolderTimeStyle = .yearSlashMonth
    var operationMode: FolderTimeOperationMode = .moveInPlace
    var includeSubfolders: Bool = true
    var recognizeFilenameDate: Bool = true
    var useFileDateFallback: Bool = true
    var removeEmptySourceSubfolders: Bool = true
}

struct FolderTimePlannedItem: Identifiable, Equatable {
    enum Action: Equatable {
        case moveOrCopy
        case alreadyInPlace
    }

    let id: String
    let primaryURL: URL
    let primaryRelativePath: String
    let companionVideoURL: URL?
    let companionRelativePath: String?
    let targetFolder: String
    let resolvedDate: Date?
    let dateSource: MediaCreationDateResolver.Source
    let fileSize: Int64
    let action: Action

    var displayName: String {
        primaryURL.lastPathComponent
    }

    var isLivePhotoPair: Bool {
        companionVideoURL != nil
    }
}

struct FolderTimePlannedGroup: Identifiable, Equatable {
    var id: String { targetFolder }
    let targetFolder: String
    let sortKey: Int
    let items: [FolderTimePlannedItem]

    var actionableCount: Int {
        items.filter { $0.action == .moveOrCopy }.count
    }

    var alreadyInPlaceCount: Int {
        items.filter { $0.action == .alreadyInPlace }.count
    }

    var totalBytes: Int64 {
        items.reduce(0) { $0 + $1.fileSize }
    }
}

struct FolderTimeOrganizePlan: Equatable {
    let sourceFolderName: String
    let groups: [FolderTimePlannedGroup]
    let totalItems: Int
    let actionableItems: Int
    let alreadyInPlaceItems: Int
    let unknownDateItems: Int
    let totalBytes: Int64
}

struct FolderTimeMovedRecord: Equatable {
    let originalRelativePath: String
    let destinationRelativePath: String
}

struct FolderTimeOrganizeResult: Equatable {
    let processedCount: Int
    let movedOrCopiedCount: Int
    let skippedDuplicateCount: Int
    let alreadyInPlaceCount: Int
    let failedCount: Int
    let removedEmptyDirsCount: Int
    let movedRecords: [FolderTimeMovedRecord]
    let failureMessages: [String]
}

struct FolderTimeProgress: Equatable {
    var processed: Int = 0
    var total: Int = 0
    var currentFileName: String = ""

    var fraction: Double {
        guard total > 0 else { return 0 }
        return min(1, max(0, Double(processed) / Double(total)))
    }
}

enum FolderTimeOrganizerService {
    static func scanPlan(
        sourceURL: URL,
        destinationURL: URL?,
        options: FolderTimeOrganizerOptions,
        fileManager: FileManager = .default,
        timeZone: TimeZone = .current,
        onProgress: @escaping @Sendable (FolderTimeProgress) -> Void = { _ in }
    ) async throws -> FolderTimeOrganizePlan {
        let srcAccess = sourceURL.startAccessingSecurityScopedResource()
        guard srcAccess || fileManager.isReadableFile(atPath: sourceURL.path) else {
            throw FolderSyncError.sourceAccessDenied
        }
        defer {
            if srcAccess { sourceURL.stopAccessingSecurityScopedResource() }
        }

        if options.operationMode == .copyToDestination {
            guard let destinationURL else { throw FolderSyncError.destinationNotSelected }
            try FolderSyncService.validateSourceAndDestination(sourceURL: sourceURL, destinationURL: destinationURL)
        }

        let canonicalSource = sourceURL.standardizedFileURL.resolvingSymlinksInPath()
        let sourcePrefix = canonicalSource.path.hasSuffix("/") ? canonicalSource.path : canonicalSource.path + "/"
        let resourceKeys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .isDirectoryKey,
            .isSymbolicLinkKey,
            .fileSizeKey,
            .creationDateKey,
            .contentModificationDateKey
        ]

        var rawFiles: [ScannedMediaFile] = []
        var creationDatesByPath: [String: Date] = [:]

        func appendIfMedia(_ url: URL) {
            let name = url.lastPathComponent
            guard !name.hasPrefix("."), name != "__MACOSX", !FilenameSanitizer.isManagedTempFileName(name) else {
                return
            }
            guard let kind = MediaFileClassifier.classifyForFolderSync(fileURL: url) else { return }
            guard let values = try? url.resourceValues(forKeys: resourceKeys),
                  values.isRegularFile == true,
                  values.isSymbolicLink != true else {
                return
            }
            let resolvedURL = url.standardizedFileURL.resolvingSymlinksInPath()
            let relPath: String
            if resolvedURL.path.hasPrefix(sourcePrefix) {
                relPath = String(resolvedURL.path.dropFirst(sourcePrefix.count))
            } else {
                relPath = name
            }
            guard !relPath.isEmpty else { return }
            let components = relPath.split(separator: "/").map(String.init)
            let subfolder = components.count >= 2 ? components[components.count - 2] : nil
            let modDate = values.contentModificationDate
            if let created = values.creationDate {
                creationDatesByPath[relPath] = created
            }
            rawFiles.append(ScannedMediaFile(
                fileURL: resolvedURL,
                relativePath: relPath,
                subfolderName: subfolder,
                isVideo: kind == .video,
                fileSize: Int64(values.fileSize ?? 0),
                modificationDate: modDate
            ))
        }

        if options.includeSubfolders {
            if let enumerator = fileManager.enumerator(
                at: canonicalSource,
                includingPropertiesForKeys: Array(resourceKeys),
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) {
                while let entry = enumerator.nextObject() {
                    try Task.checkCancellation()
                    guard let url = entry as? URL else { continue }
                    let name = url.lastPathComponent
                    if name.hasPrefix(".") || name == "__MACOSX" {
                        enumerator.skipDescendants()
                        continue
                    }
                    appendIfMedia(url)
                }
            }
        } else {
            let children = (try? fileManager.contentsOfDirectory(
                at: canonicalSource,
                includingPropertiesForKeys: Array(resourceKeys),
                options: [.skipsHiddenFiles]
            )) ?? []
            for url in children {
                try Task.checkCancellation()
                appendIfMedia(url)
            }
        }

        // Pair companion Live Photo files so still image + .mov/.mp4 stay together.
        let pairedFiles = PhotoImportService.pairLivePhotoFiles(rawFiles)
        let resolveOptions = ImportOptions(
            recognizeFilenameDate: options.recognizeFilenameDate,
            useModificationDateFallback: options.useFileDateFallback
        )

        var grouped: [String: [FolderTimePlannedItem]] = [:]
        var sortKeyByFolder: [String: Int] = [:]
        var actionableCount = 0
        var alreadyInPlaceCount = 0
        var unknownDateCount = 0
        var totalBytes: Int64 = 0

        for (idx, file) in pairedFiles.enumerated() {
            try Task.checkCancellation()
            if idx % 20 == 0 || idx + 1 == pairedFiles.count {
                onProgress(FolderTimeProgress(
                    processed: idx + 1,
                    total: pairedFiles.count,
                    currentFileName: file.fileURL.lastPathComponent
                ))
            }

            let now = Date()
            let minValidFileDate = Date(timeIntervalSince1970: 946_684_800) // 2000-01-01T00:00:00Z
            let maxValidFileDate = now.addingTimeInterval(86_400)
            let validCandidates = [creationDatesByPath[file.relativePath], file.modificationDate]
                .compactMap { $0 }
                .filter { $0 >= minValidFileDate && $0 <= maxValidFileDate }
            let fallbackDate: Date? = validCandidates.min()

            let fileForResolve = ScannedMediaFile(
                fileURL: file.fileURL,
                relativePath: file.relativePath,
                subfolderName: file.subfolderName,
                isVideo: file.isVideo,
                fileSize: file.fileSize,
                modificationDate: fallbackDate,
                pairedVideoURL: file.pairedVideoURL,
                isOtherFile: false,
                pairedStillFileSize: file.pairedStillFileSize
            )

            let resolution = await MediaCreationDateResolver.resolve(fileForResolve, options: resolveOptions)
            let targetFolder = options.style.folderPath(for: resolution.date, timeZone: timeZone)
            let sortKey = Self.folderSortKey(for: resolution.date, timeZone: timeZone)
            sortKeyByFolder[targetFolder] = max(sortKeyByFolder[targetFolder] ?? Int.min, sortKey)

            let currentParentFolder = Self.parentRelativeFolder(of: file.relativePath)
            let isAlreadyInPlace = (options.operationMode == .moveInPlace)
                && (currentParentFolder.precomposedStringWithCanonicalMapping.lowercased()
                    == targetFolder.precomposedStringWithCanonicalMapping.lowercased())

            let companionRelPath: String? = file.pairedVideoURL.map { compURL in
                let resolved = compURL.standardizedFileURL.resolvingSymlinksInPath()
                if resolved.path.hasPrefix(sourcePrefix) {
                    return String(resolved.path.dropFirst(sourcePrefix.count))
                }
                return compURL.lastPathComponent
            }

            let action: FolderTimePlannedItem.Action = isAlreadyInPlace ? .alreadyInPlace : .moveOrCopy
            if action == .alreadyInPlace {
                alreadyInPlaceCount += 1
            } else {
                actionableCount += 1
            }
            if resolution.date == nil {
                unknownDateCount += 1
            }
            totalBytes += file.fileSize

            let planned = FolderTimePlannedItem(
                id: file.relativePath,
                primaryURL: file.fileURL,
                primaryRelativePath: file.relativePath,
                companionVideoURL: file.pairedVideoURL,
                companionRelativePath: companionRelPath,
                targetFolder: targetFolder,
                resolvedDate: resolution.date,
                dateSource: resolution.source,
                fileSize: file.fileSize,
                action: action
            )
            grouped[targetFolder, default: []].append(planned)
        }

        let groups = grouped.map { folder, items -> FolderTimePlannedGroup in
            let sortedItems = items.sorted { lhs, rhs in
                if let lDate = lhs.resolvedDate, let rDate = rhs.resolvedDate, lDate != rDate {
                    return lDate > rDate
                }
                return lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
            }
            return FolderTimePlannedGroup(
                targetFolder: folder,
                sortKey: sortKeyByFolder[folder] ?? Int.min,
                items: sortedItems
            )
        }.sorted { lhs, rhs in
            if lhs.sortKey != rhs.sortKey { return lhs.sortKey > rhs.sortKey }
            return lhs.targetFolder.localizedStandardCompare(rhs.targetFolder) == .orderedAscending
        }

        return FolderTimeOrganizePlan(
            sourceFolderName: sourceURL.lastPathComponent,
            groups: groups,
            totalItems: pairedFiles.count,
            actionableItems: actionableCount,
            alreadyInPlaceItems: alreadyInPlaceCount,
            unknownDateItems: unknownDateCount,
            totalBytes: totalBytes
        )
    }

    static func execute(
        plan: FolderTimeOrganizePlan,
        sourceURL: URL,
        destinationURL: URL?,
        options: FolderTimeOrganizerOptions,
        fileManager: FileManager = .default,
        onProgress: @escaping @Sendable (FolderTimeProgress) -> Void = { _ in }
    ) async throws -> FolderTimeOrganizeResult {
        let srcAccess = sourceURL.startAccessingSecurityScopedResource()
        guard srcAccess || fileManager.isReadableFile(atPath: sourceURL.path) else {
            throw FolderSyncError.sourceAccessDenied
        }
        defer {
            if srcAccess { sourceURL.stopAccessingSecurityScopedResource() }
        }

        let targetRoot: URL
        var dstAccess = false
        switch options.operationMode {
        case .moveInPlace:
            targetRoot = sourceURL
        case .copyToDestination:
            guard let destinationURL else { throw FolderSyncError.destinationNotSelected }
            try FolderSyncService.validateSourceAndDestination(sourceURL: sourceURL, destinationURL: destinationURL)
            dstAccess = destinationURL.startAccessingSecurityScopedResource()
            guard dstAccess || fileManager.isWritableFile(atPath: destinationURL.path) else {
                throw FolderSyncError.destinationAccessDenied
            }
            targetRoot = destinationURL
        }
        defer {
            if dstAccess, let destinationURL {
                destinationURL.stopAccessingSecurityScopedResource()
            }
        }

        let canonicalTargetRoot = targetRoot.standardizedFileURL.resolvingSymlinksInPath()
        let canonicalSourceRoot = sourceURL.standardizedFileURL.resolvingSymlinksInPath()
        let targetPrefix = canonicalTargetRoot.path.hasSuffix("/") ? canonicalTargetRoot.path : canonicalTargetRoot.path + "/"

        let allItems = plan.groups.flatMap(\.items)
        let actionable = allItems.filter { $0.action == .moveOrCopy }
        let alreadyInPlaceCount = allItems.count - actionable.count

        var movedOrCopied = 0
        var skippedDuplicate = 0
        var failed = 0
        var movedRecords: [FolderTimeMovedRecord] = []
        var failureMessages: [String] = []
        var touchedSourceDirs = Set<URL>()

        for (idx, item) in actionable.enumerated() {
            try Task.checkCancellation()
            onProgress(FolderTimeProgress(
                processed: idx + 1,
                total: actionable.count,
                currentFileName: item.displayName
            ))

            let destDir = canonicalTargetRoot.appendingPathComponent(item.targetFolder, isDirectory: true)
            do {
                try fileManager.createDirectory(at: destDir, withIntermediateDirectories: true)

                if let companionURL = item.companionVideoURL,
                   let companionRelPath = item.companionRelativePath {
                    let outcome = try transferPair(
                        stillURL: item.primaryURL,
                        stillRelativePath: item.primaryRelativePath,
                        videoURL: companionURL,
                        videoRelativePath: companionRelPath,
                        to: destDir,
                        targetPrefix: targetPrefix,
                        mode: options.operationMode,
                        fileManager: fileManager
                    )
                    switch outcome {
                    case .transferred(let records):
                        movedOrCopied += 1
                        movedRecords.append(contentsOf: records)
                        if options.operationMode == .moveInPlace {
                            touchedSourceDirs.insert(item.primaryURL.deletingLastPathComponent())
                        }
                    case .skippedDuplicate:
                        skippedDuplicate += 1
                    }
                } else {
                    let outcome = try transferSingle(
                        sourceFileURL: item.primaryURL,
                        sourceRelativePath: item.primaryRelativePath,
                        to: destDir,
                        targetPrefix: targetPrefix,
                        mode: options.operationMode,
                        fileManager: fileManager
                    )
                    switch outcome {
                    case .transferred(let record):
                        movedOrCopied += 1
                        if let record { movedRecords.append(record) }
                        if options.operationMode == .moveInPlace {
                            touchedSourceDirs.insert(item.primaryURL.deletingLastPathComponent())
                        }
                    case .skippedDuplicate:
                        skippedDuplicate += 1
                    }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failed += 1
                if failureMessages.count < 20 {
                    failureMessages.append("\(item.displayName)：\(error.localizedDescription)")
                }
            }
        }

        var removedEmptyDirs = 0
        if options.operationMode == .moveInPlace && options.removeEmptySourceSubfolders && !touchedSourceDirs.isEmpty {
            removedEmptyDirs = cleanupEmptySubdirectories(
                startingFrom: touchedSourceDirs,
                rootURL: canonicalSourceRoot,
                fileManager: fileManager
            )
        }

        Diagnostics.record("按时间整理完成：整理 \(movedOrCopied) 项，跳过重复 \(skippedDuplicate) 项，失败 \(failed) 项")
        return FolderTimeOrganizeResult(
            processedCount: actionable.count,
            movedOrCopiedCount: movedOrCopied,
            skippedDuplicateCount: skippedDuplicate,
            alreadyInPlaceCount: alreadyInPlaceCount,
            failedCount: failed,
            removedEmptyDirsCount: removedEmptyDirs,
            movedRecords: movedRecords,
            failureMessages: failureMessages
        )
    }

    static func undoMove(
        records: [FolderTimeMovedRecord],
        rootURL: URL,
        fileManager: FileManager = .default
    ) throws -> Int {
        guard !records.isEmpty else { return 0 }
        let access = rootURL.startAccessingSecurityScopedResource()
        guard access || fileManager.isWritableFile(atPath: rootURL.path) else {
            throw FolderSyncError.sourceAccessDenied
        }
        defer {
            if access { rootURL.stopAccessingSecurityScopedResource() }
        }

        let canonicalRoot = rootURL.standardizedFileURL.resolvingSymlinksInPath()
        var restored = 0
        var emptiedDirs = Set<URL>()

        for record in records.reversed() {
            let currentURL = canonicalRoot.appendingPathComponent(record.destinationRelativePath)
            let originalURL = canonicalRoot.appendingPathComponent(record.originalRelativePath)
            guard fileManager.fileExists(atPath: currentURL.path),
                  !fileManager.fileExists(atPath: originalURL.path) else {
                continue
            }
            let originalDir = originalURL.deletingLastPathComponent()
            try fileManager.createDirectory(at: originalDir, withIntermediateDirectories: true)
            try fileManager.moveItem(at: currentURL, to: originalURL)
            restored += 1
            emptiedDirs.insert(currentURL.deletingLastPathComponent())
        }

        _ = cleanupEmptySubdirectories(startingFrom: emptiedDirs, rootURL: canonicalRoot, fileManager: fileManager)
        Diagnostics.record("撤销按时间整理：已恢复 \(restored) 个文件")
        return restored
    }

    // MARK: - Transfer Helpers

    private enum SingleTransferOutcome {
        case transferred(FolderTimeMovedRecord?)
        case skippedDuplicate
    }

    private enum PairTransferOutcome {
        case transferred([FolderTimeMovedRecord])
        case skippedDuplicate
    }

    private static func transferSingle(
        sourceFileURL: URL,
        sourceRelativePath: String,
        to destDir: URL,
        targetPrefix: String,
        mode: FolderTimeOperationMode,
        fileManager: FileManager
    ) throws -> SingleTransferOutcome {
        let preferredName = sourceFileURL.lastPathComponent
        if hasIdenticalFile(matching: sourceFileURL, in: destDir, preferredName: preferredName, fileManager: fileManager) {
            return .skippedDuplicate
        }

        let destURL = FilenameSanitizer.uniqueDestinationURL(
            in: destDir,
            preferredFileName: preferredName,
            fileManager: fileManager
        )

        switch mode {
        case .moveInPlace:
            try fileManager.moveItem(at: sourceFileURL, to: destURL)
            let destRel = relativePath(of: destURL, prefix: targetPrefix)
            return .transferred(FolderTimeMovedRecord(
                originalRelativePath: sourceRelativePath,
                destinationRelativePath: destRel
            ))
        case .copyToDestination:
            try fileManager.copyItem(at: sourceFileURL, to: destURL)
            return .transferred(nil)
        }
    }

    private static func transferPair(
        stillURL: URL,
        stillRelativePath: String,
        videoURL: URL,
        videoRelativePath: String,
        to destDir: URL,
        targetPrefix: String,
        mode: FolderTimeOperationMode,
        fileManager: FileManager
    ) throws -> PairTransferOutcome {
        let stillName = stillURL.lastPathComponent
        let videoName = videoURL.lastPathComponent

        if hasIdenticalFile(matching: stillURL, in: destDir, preferredName: stillName, fileManager: fileManager)
            && hasIdenticalFile(matching: videoURL, in: destDir, preferredName: videoName, fileManager: fileManager) {
            return .skippedDuplicate
        }

        let (destStillURL, destVideoURL) = uniquePairedDestinationURLs(
            in: destDir,
            stillName: stillName,
            videoName: videoName,
            fileManager: fileManager
        )

        switch mode {
        case .moveInPlace:
            try fileManager.moveItem(at: stillURL, to: destStillURL)
            do {
                try fileManager.moveItem(at: videoURL, to: destVideoURL)
            } catch {
                // Roll back still image move if companion video move fails.
                try? fileManager.moveItem(at: destStillURL, to: stillURL)
                throw error
            }
            return .transferred([
                FolderTimeMovedRecord(
                    originalRelativePath: stillRelativePath,
                    destinationRelativePath: relativePath(of: destStillURL, prefix: targetPrefix)
                ),
                FolderTimeMovedRecord(
                    originalRelativePath: videoRelativePath,
                    destinationRelativePath: relativePath(of: destVideoURL, prefix: targetPrefix)
                )
            ])
        case .copyToDestination:
            try fileManager.copyItem(at: stillURL, to: destStillURL)
            do {
                try fileManager.copyItem(at: videoURL, to: destVideoURL)
            } catch {
                try? fileManager.removeItem(at: destStillURL)
                throw error
            }
            return .transferred([])
        }
    }

    private static func uniquePairedDestinationURLs(
        in directory: URL,
        stillName: String,
        videoName: String,
        fileManager: FileManager
    ) -> (URL, URL) {
        let stillNS = stillName as NSString
        let stillExt = stillNS.pathExtension
        let stem = stillExt.isEmpty ? stillName : stillNS.deletingPathExtension
        let videoExt = (videoName as NSString).pathExtension

        var suffix = 1
        while true {
            let candidateStem = suffix == 1 ? stem : "\(stem)_\(suffix)"
            let sName = stillExt.isEmpty ? candidateStem : "\(candidateStem).\(stillExt)"
            let vName = videoExt.isEmpty ? candidateStem : "\(candidateStem).\(videoExt)"
            let sURL = directory.appendingPathComponent(sName)
            let vURL = directory.appendingPathComponent(vName)
            if !fileManager.fileExists(atPath: sURL.path) && !fileManager.fileExists(atPath: vURL.path) {
                return (sURL, vURL)
            }
            suffix += 1
        }
    }

    private static func hasIdenticalFile(
        matching sourceURL: URL,
        in destDir: URL,
        preferredName: String,
        fileManager: FileManager
    ) -> Bool {
        let candidate = destDir.appendingPathComponent(preferredName)
        guard fileManager.fileExists(atPath: candidate.path),
              let srcSize = (try? sourceURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init),
              let dstSize = (try? candidate.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init),
              srcSize > 0,
              srcSize == dstSize else {
            return false
        }
        guard let srcFP = FileQuickFingerprint.compute(for: sourceURL, fileSize: srcSize),
              let dstFP = FileQuickFingerprint.compute(for: candidate, fileSize: dstSize) else {
            return false
        }
        return srcFP == dstFP
    }

    private static func cleanupEmptySubdirectories(
        startingFrom dirs: Set<URL>,
        rootURL: URL,
        fileManager: FileManager
    ) -> Int {
        let rootPath = rootURL.standardizedFileURL.resolvingSymlinksInPath().path
        var removedCount = 0
        let sorted = dirs
            .map { $0.standardizedFileURL.resolvingSymlinksInPath() }
            .sorted { $0.pathComponents.count > $1.pathComponents.count }

        for startDir in sorted {
            var cursor = startDir
            while cursor.path != rootPath && cursor.path.hasPrefix(rootPath + "/") {
                let contents = (try? fileManager.contentsOfDirectory(atPath: cursor.path)) ?? []
                guard contents.isEmpty else { break }
                do {
                    try fileManager.removeItem(at: cursor)
                    removedCount += 1
                    cursor = cursor.deletingLastPathComponent()
                } catch {
                    break
                }
            }
        }
        return removedCount
    }

    private static func relativePath(of url: URL, prefix: String) -> String {
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath().path
        if resolved.hasPrefix(prefix) {
            return String(resolved.dropFirst(prefix.count))
        }
        return url.lastPathComponent
    }

    private static func parentRelativeFolder(of relativePath: String) -> String {
        let trimmed = relativePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let slashIdx = trimmed.lastIndex(of: "/") else { return "" }
        return String(trimmed[..<slashIdx])
    }

    private static func folderSortKey(for date: Date?, timeZone: TimeZone) -> Int {
        guard let date else { return Int.min }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let comps = calendar.dateComponents([.year, .month], from: date)
        return (comps.year ?? 0) * 100 + (comps.month ?? 0)
    }
}
