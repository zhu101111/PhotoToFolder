import Foundation
import Photos

struct DownloadDuplicateHit: Identifiable, Equatable, Sendable {
    var id: UUID { taskId }
    let taskId: UUID
    let displayName: String
    let historyDownloadedAt: Date?
    let destinationMatchLabel: String?
    let isAlreadyInQueue: Bool

    init(
        taskId: UUID,
        displayName: String,
        historyDownloadedAt: Date?,
        destinationMatchLabel: String?,
        isAlreadyInQueue: Bool = false
    ) {
        self.taskId = taskId
        self.displayName = displayName
        self.historyDownloadedAt = historyDownloadedAt
        self.destinationMatchLabel = destinationMatchLabel
        self.isAlreadyInQueue = isAlreadyInQueue
    }

    var reasonSummary: String {
        var parts: [String] = []
        if isAlreadyInQueue {
            parts.append("已在当前下载队列中")
        }
        if let date = historyDownloadedAt {
            let df = DateFormatter()
            df.locale = Locale(identifier: "zh_CN")
            df.dateFormat = "MM-dd HH:mm"
            parts.append("记录中于 \(df.string(from: date)) 已成功下载")
        }
        if let dest = destinationMatchLabel, !dest.isEmpty {
            parts.append(dest)
        }
        return parts.joined(separator: "；")
    }
}

struct PendingDownloadDuplicatePrompt: Identifiable, Equatable {
    let id = UUID()
    let allCandidateTasks: [DownloadTaskItem]
    let duplicateHits: [DownloadDuplicateHit]
    let clearInputTo: String?

    var duplicateTaskIds: Set<UUID> {
        Set(duplicateHits.map(\.taskId))
    }

    var nonDuplicateTasks: [DownloadTaskItem] {
        let dupIds = duplicateTaskIds
        return allCandidateTasks.filter { !dupIds.contains($0.id) }
    }

    var alertMessage: String {
        let totalDup = duplicateHits.count
        let header: String
        if nonDuplicateTasks.isEmpty {
            header = totalDup == 1
                ? "该文件此前已下载或已存在于目标位置："
                : "本次全部 \(totalDup) 项此前已下载或已存在于目标位置："
        } else {
            header = "本次共 \(allCandidateTasks.count) 项，其中 \(totalDup) 项疑似重复："
        }

        let previewLines = duplicateHits.prefix(3).map { hit in
            "• \(hit.displayName)（\(hit.reasonSummary)）"
        }
        var lines = [header] + previewLines
        if totalDup > 3 {
            lines.append("…等共 \(totalDup) 项重复。")
        }
        return lines.joined(separator: "\n")
    }
}

/// Checks candidate download tasks against TWO sources before starting downloads:
/// 1) Successful download history (`DownloadHistoryRecord` only records succeeded items; failed items are never flagged).
/// 2) The currently selected save destination (`options.saveTarget`: target folder and/or Apple Photos album/library).
enum DownloadDuplicateDetector {
    private static let genericPlaceholderStems: Set<String> = [
        "download", "video", "image", "photo", "media", "file", "raw", "index", "stream", "play", "watch", "upload"
    ]

    /// Normalizes a media or page URL for comparison (strips fragments and ephemeral tracking params).
    static func normalizedURLKey(_ url: URL) -> String {
        if let xRef = XPostResolver.parsePostReference(from: url) {
            return "x_post::\(xRef.tweetId)"
        }
        guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url.absoluteString.lowercased()
        }
        comps.fragment = nil
        if let host = comps.host?.lowercased() {
            comps.host = host
        }
        if let items = comps.queryItems, !items.isEmpty {
            let trackingKeys: Set<String> = [
                "s", "t", "a", "utm_source", "utm_medium", "utm_campaign", "utm_content", "utm_term",
                "xsec_token", "xsec_source", "share_token", "app_version"
            ]
            let filtered = items
                .filter { !trackingKeys.contains($0.name.lowercased()) }
                .sorted { ($0.name.lowercased(), $0.value ?? "") < ($1.name.lowercased(), $1.value ?? "") }
            comps.queryItems = filtered.isEmpty ? nil : filtered
        }
        let result = comps.string ?? url.absoluteString
        return result.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
    }

    /// Strips path + host-only URL key (without query params) for matching CDN URLs with rotating signed tokens.
    static func normalizedBaseURLKey(_ url: URL) -> String {
        guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url.absoluteString.lowercased()
        }
        comps.query = nil
        comps.fragment = nil
        if let host = comps.host?.lowercased() {
            comps.host = host
        }
        // Preserve `?f=filename.mp4` style query keys when the path itself is generic (e.g. /upload/?f=sample01.mp4)
        if let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
           let fileParam = queryItems.first(where: {
               ["f", "file", "filename", "name", "download", "id"].contains($0.name.lowercased())
           }),
           let val = fileParam.value, !val.isEmpty {
            comps.queryItems = [URLQueryItem(name: fileParam.name.lowercased(), value: val)]
        }
        return (comps.string ?? url.absoluteString)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .lowercased()
    }

    /// Computes a meaningful normalized filename stem (lowercased, without extension),
    /// returning nil for generic/auto-generated placeholder names so unrelated files are never false-matched.
    static func meaningfulFilenameStem(from fileName: String) -> String? {
        let trimmed = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let stem = (trimmed as NSString).deletingPathExtension
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard stem.count >= 4 else { return nil }
        if genericPlaceholderStems.contains(stem) || stem.hasPrefix("download_") {
            return nil
        }
        return stem
    }

    /// Predicts candidate filename stems for a task before downloading (covers preferredFileName & URL-derived name).
    static func predictedFilenameStems(for task: DownloadTaskItem) -> Set<String> {
        var stems = Set<String>()
        if let preferred = task.preferredFileName, let s = meaningfulFilenameStem(from: preferred) {
            stems.insert(s)
        }
        let resolved = DirectLinkParser.resolveFileName(
            url: task.url,
            suggestedFilename: task.preferredFileName,
            mimeType: nil
        )
        if let s = meaningfulFilenameStem(from: resolved.fileName) {
            stems.insert(s)
        }
        return stems
    }

    // MARK: - Source 1: Successful Download History Match (pure, unit-testable)

    static func findHistoryMatchDate(
        for task: DownloadTaskItem,
        in historyRecords: [DownloadHistoryRecord]
    ) -> Date? {
        guard !historyRecords.isEmpty else { return nil }

        let taskURLKey = normalizedURLKey(task.url)
        let taskBaseKey = normalizedBaseURLKey(task.url)
        let taskSourceKey = task.sourcePageURL.map(normalizedURLKey)
        let taskStems = predictedFilenameStems(for: task)

        for record in historyRecords {
            // 1a. Exact or base media URL match against any succeeded media item in the record.
            for entry in record.effectiveMediaItems {
                let entryURLKey = normalizedURLKey(entry.downloadURL)
                let entryBaseKey = normalizedBaseURLKey(entry.downloadURL)
                if entryURLKey == taskURLKey || (entryBaseKey == taskBaseKey && !entryBaseKey.isEmpty) {
                    return record.downloadedAt
                }
                if let entryStem = meaningfulFilenameStem(from: entry.fileName),
                   taskStems.contains(entryStem) {
                    return record.downloadedAt
                }
            }

            // 1b. Direct URL matches record's sourcePageURL (e.g. re-pasting the same HTML wrapper page).
            if let recSource = record.sourcePageURL {
                let recSourceKey = normalizedURLKey(recSource)
                if recSourceKey == taskURLKey {
                    return record.downloadedAt
                }
                // Same post page AND either single-item post or task has no distinct item filename stem.
                if let taskSourceKey, taskSourceKey == recSourceKey {
                    if taskStems.isEmpty && record.itemCount == 1 {
                        return record.downloadedAt
                    }
                }
            }
        }
        return nil
    }

    // MARK: - Source 2a: Folder Destination Match (pure index, unit-testable)

    struct FolderFileLookup: Sendable {
        /// Maps lowercased filename stem -> `(displayFileName, folderDisplayLabel)`
        let stemToFileInfo: [String: (fileName: String, folderLabel: String)]

        func match(stems: Set<String>) -> String? {
            for stem in stems {
                if let info = stemToFileInfo[stem] {
                    return "文件夹「\(info.folderLabel)」中已有 \(info.fileName)"
                }
            }
            return nil
        }

        static func build(
            rootFolderURL: URL,
            includePlatformSubfolders: Bool,
            requireSecurityScope: Bool = true,
            fileManager: FileManager = .default
        ) -> FolderFileLookup {
            let accessed = requireSecurityScope ? rootFolderURL.startAccessingSecurityScopedResource() : false
            defer {
                if accessed {
                    rootFolderURL.stopAccessingSecurityScopedResource()
                }
            }

            var map: [String: (fileName: String, folderLabel: String)] = [:]
            let rootName = rootFolderURL.lastPathComponent

            func scanDirectory(_ dirURL: URL, label: String) {
                guard let children = try? fileManager.contentsOfDirectory(
                    at: dirURL,
                    includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
                    options: [.skipsHiddenFiles]
                ) else { return }

                for child in children {
                    let name = child.lastPathComponent
                    if MediaFileClassifier.shouldIgnoreFileName(name) || FilenameSanitizer.isManagedTempFileName(name) {
                        continue
                    }
                    guard let vals = try? child.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey]) else {
                        continue
                    }
                    if vals.isRegularFile == true {
                        if let stem = DownloadDuplicateDetector.meaningfulFilenameStem(from: name) {
                            if map[stem] == nil {
                                map[stem] = (name, label)
                            }
                        }
                    } else if vals.isDirectory == true && includePlatformSubfolders && dirURL == rootFolderURL {
                        scanDirectory(child, label: "\(rootName)/\(name)")
                    }
                }
            }

            scanDirectory(rootFolderURL, label: rootName)
            return FolderFileLookup(stemToFileInfo: map)
        }
    }

    // MARK: - Source 2b: Apple Photos Destination Match

    struct PhotosLibraryLookup: Sendable {
        let targetAlbumName: String?
        let targetAlbumStems: [String: String]
        let allLibraryStems: [String: String]

        func match(stems: Set<String>) -> String? {
            for stem in stems {
                if let fileName = targetAlbumStems[stem], let album = targetAlbumName, !album.isEmpty {
                    return "相册「\(album)」中已有 \(fileName)"
                }
            }
            for stem in stems {
                if let fileName = allLibraryStems[stem] {
                    return "苹果相册中已有 \(fileName)"
                }
            }
            return nil
        }

        static func build(targetAlbumName: String?) -> PhotosLibraryLookup {
            let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
            guard status == .authorized || status == .limited else {
                return PhotosLibraryLookup(targetAlbumName: targetAlbumName, targetAlbumStems: [:], allLibraryStems: [:])
            }

            var albumMap: [String: String] = [:]
            let trimmedAlbum = targetAlbumName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

            if !trimmedAlbum.isEmpty {
                let collections = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
                var matchedCollection: PHAssetCollection?
                collections.enumerateObjects { col, _, stop in
                    if col.localizedTitle == trimmedAlbum {
                        matchedCollection = col
                        stop.pointee = true
                    }
                }
                if let col = matchedCollection {
                    let assets = PHAsset.fetchAssets(in: col, options: nil)
                    assets.enumerateObjects { asset, _, _ in
                        for res in PHAssetResource.assetResources(for: asset) {
                            if let stem = DownloadDuplicateDetector.meaningfulFilenameStem(from: res.originalFilename) {
                                if albumMap[stem] == nil {
                                    albumMap[stem] = res.originalFilename
                                }
                            }
                        }
                    }
                }
            }

            var libraryMap: [String: String] = [:]
            let allAssets = PHAsset.fetchAssets(with: nil)
            allAssets.enumerateObjects { asset, _, _ in
                for res in PHAssetResource.assetResources(for: asset) {
                    if let stem = DownloadDuplicateDetector.meaningfulFilenameStem(from: res.originalFilename) {
                        if libraryMap[stem] == nil {
                            libraryMap[stem] = res.originalFilename
                        }
                    }
                }
            }

            return PhotosLibraryLookup(
                targetAlbumName: trimmedAlbum.isEmpty ? nil : trimmedAlbum,
                targetAlbumStems: albumMap,
                allLibraryStems: libraryMap
            )
        }
    }

    /// Checks whether a candidate task matches an already active/queued task in the live download queue.
    static func isAlreadyInActiveQueue(
        _ candidate: DownloadTaskItem,
        activeOrQueuedTasks: [DownloadTaskItem]
    ) -> Bool {
        guard !activeOrQueuedTasks.isEmpty else { return false }
        let candidateURLKey = normalizedURLKey(candidate.url)
        let candidateBaseKey = normalizedBaseURLKey(candidate.url)
        let candidateStems = predictedFilenameStems(for: candidate)

        for existing in activeOrQueuedTasks where !existing.status.isTerminal && existing.id != candidate.id {
            let existingURLKey = normalizedURLKey(existing.url)
            let existingBaseKey = normalizedBaseURLKey(existing.url)
            if existingURLKey == candidateURLKey || (!candidateBaseKey.isEmpty && existingBaseKey == candidateBaseKey) {
                return true
            }
            if !candidateStems.isEmpty {
                let existingStems = predictedFilenameStems(for: existing)
                if !candidateStems.isDisjoint(with: existingStems) {
                    return true
                }
            }
        }
        return false
    }

    // MARK: - Unified Two-Source + Active Queue Detection Entry

    /// Checks candidate tasks against:
    /// 0) Currently downloading / queued tasks in the active download queue,
    /// 1) Successful download history (`historyRecords`), AND
    /// 2) Selected destination (`options.saveTarget`: folder and/or Apple Photos).
    static func detectDuplicates(
        tasks: [DownloadTaskItem],
        historyRecords: [DownloadHistoryRecord],
        options: DownloadOptions,
        destinationFolderURL: URL?,
        activeOrQueuedTasks: [DownloadTaskItem] = [],
        requireFolderSecurityScope: Bool = true,
        checkPhotosLibrary: Bool = true,
        fileManager: FileManager = .default
    ) -> [DownloadDuplicateHit] {
        guard !tasks.isEmpty else { return [] }

        let needsFolderCheck = (options.saveTarget == .folder || options.saveTarget == .both) && destinationFolderURL != nil
        let needsPhotosCheck = checkPhotosLibrary && (options.saveTarget == .photosAlbum || options.saveTarget == .both)

        let folderLookup: FolderFileLookup? = needsFolderCheck ? destinationFolderURL.map {
            FolderFileLookup.build(
                rootFolderURL: $0,
                includePlatformSubfolders: true,
                requireSecurityScope: requireFolderSecurityScope,
                fileManager: fileManager
            )
        } : nil

        let photosLookup: PhotosLibraryLookup? = needsPhotosCheck
            ? PhotosLibraryLookup.build(targetAlbumName: options.targetAlbumName)
            : nil

        var hits: [DownloadDuplicateHit] = []
        for task in tasks {
            let inQueue = isAlreadyInActiveQueue(task, activeOrQueuedTasks: activeOrQueuedTasks)
            let historyDate = findHistoryMatchDate(for: task, in: historyRecords)
            let stems = predictedFilenameStems(for: task)

            var destLabels: [String] = []
            if let folderMatch = folderLookup?.match(stems: stems) {
                destLabels.append(folderMatch)
            }
            if let photosMatch = photosLookup?.match(stems: stems) {
                destLabels.append(photosMatch)
            }
            let combinedDest = destLabels.isEmpty ? nil : destLabels.joined(separator: "，")

            if inQueue || historyDate != nil || combinedDest != nil {
                hits.append(DownloadDuplicateHit(
                    taskId: task.id,
                    displayName: task.displayHostAndName,
                    historyDownloadedAt: historyDate,
                    destinationMatchLabel: combinedDest,
                    isAlreadyInQueue: inQueue
                ))
            }
        }
        return hits
    }
}
