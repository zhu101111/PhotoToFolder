import Foundation

enum FolderVideoLibraryService {
    /// Scans a selected folder (and optionally all nested subfolders) for playable video files,
    /// covering both Apple-native containers (MP4/MOV/M4V) and extended containers (MKV/AVI/WebM/FLV/TS/RMVB).
    static func scanVideos(
        in rootFolderURL: URL,
        folderId: String? = nil,
        includeSubfolders: Bool = true,
        sortMode: VideoLibrarySortMode = .nameAscending,
        progressMap: [String: VideoPlaybackPositionRecord] = [:],
        fileManager: FileManager = .default
    ) -> [FolderVideoItem] {
        let didAccess = rootFolderURL.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                rootFolderURL.stopAccessingSecurityScopedResource()
            }
        }

        let resolvedRoot = rootFolderURL.resolvingSymlinksInPath()
        guard fileManager.fileExists(atPath: resolvedRoot.path) else {
            return []
        }

        let effectiveFolderId = folderId ?? resolvedRoot.path
        let keys: [URLResourceKey] = [
            .isRegularFileKey,
            .isDirectoryKey,
            .fileSizeKey,
            .contentModificationDateKey
        ]

        var options: FileManager.DirectoryEnumerationOptions = [.skipsHiddenFiles]
        if !includeSubfolders {
            options.insert(.skipsSubdirectoryDescendants)
        }

        guard let enumerator = fileManager.enumerator(
            at: resolvedRoot,
            includingPropertiesForKeys: keys,
            options: options
        ) else {
            return []
        }

        var items: [FolderVideoItem] = []

        for case let fileURL as URL in enumerator {
            let name = fileURL.lastPathComponent
            if MediaFileClassifier.shouldIgnoreFileName(name) || name == "__MACOSX" {
                if (try? fileURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    enumerator.skipDescendants()
                }
                continue
            }

            let values = try? fileURL.resourceValues(forKeys: Set(keys))
            guard values?.isRegularFile == true else { continue }
            guard MediaFileClassifier.classifyForFolderSync(fileURL: fileURL) == .video else { continue }

            let resolvedFile = fileURL.resolvingSymlinksInPath()
            let fileSize = Int64(values?.fileSize ?? 0)
            guard fileSize > 0 else { continue }

            let relPath = relativePathOf(resolvedFile, under: resolvedRoot)
            let parentDir = (relPath as NSString).deletingLastPathComponent
            let subfolderName = parentDir.isEmpty ? nil : parentDir

            items.append(
                FolderVideoItem(
                    id: "\(effectiveFolderId)::\(relPath)",
                    folderId: effectiveFolderId,
                    rootFolderURL: rootFolderURL,
                    fileURL: resolvedFile,
                    fileName: name,
                    relativePath: relPath,
                    subfolderName: subfolderName,
                    fileSize: fileSize,
                    modificationDate: values?.contentModificationDate,
                    isExtendedFormat: MediaFileClassifier.isExtendedVideoExtension(resolvedFile)
                )
            )
        }

        return sortVideos(items, by: sortMode, progressMap: progressMap)
    }

    static func sortVideos(
        _ items: [FolderVideoItem],
        by mode: VideoLibrarySortMode,
        progressMap: [String: VideoPlaybackPositionRecord] = [:]
    ) -> [FolderVideoItem] {
        items.sorted { lhs, rhs in
            switch mode {
            case .nameAscending:
                return lhs.relativePath.localizedStandardCompare(rhs.relativePath) == .orderedAscending
            case .dateDescending:
                let lDate = lhs.modificationDate ?? .distantPast
                let rDate = rhs.modificationDate ?? .distantPast
                if lDate != rDate {
                    return lDate > rDate
                }
                return lhs.relativePath.localizedStandardCompare(rhs.relativePath) == .orderedAscending
            case .sizeDescending:
                if lhs.fileSize != rhs.fileSize {
                    return lhs.fileSize > rhs.fileSize
                }
                return lhs.relativePath.localizedStandardCompare(rhs.relativePath) == .orderedAscending
            case .recentWatched:
                let lRecord = VideoPlaybackProgressStore.lookup(for: lhs, in: progressMap)
                let rRecord = VideoPlaybackProgressStore.lookup(for: rhs, in: progressMap)
                let lWatched = lRecord?.updatedAt ?? .distantPast
                let rWatched = rRecord?.updatedAt ?? .distantPast
                if lWatched != rWatched {
                    return lWatched > rWatched
                }
                return lhs.relativePath.localizedStandardCompare(rhs.relativePath) == .orderedAscending
            }
        }
    }

    /// Formats a playback position / duration as `m:ss` or `h:mm:ss`.
    static func formatDuration(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded(.down))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }

    private static func relativePathOf(_ fileURL: URL, under rootURL: URL) -> String {
        let rootPrefix = rootURL.path.hasSuffix("/") ? rootURL.path : rootURL.path + "/"
        if fileURL.path.hasPrefix(rootPrefix) {
            return String(fileURL.path.dropFirst(rootPrefix.count))
        }
        return fileURL.lastPathComponent
    }
}

/// Persists multiple selected video library folders via security-scoped bookmarks.
final class VideoLibraryFolderStore {
    private let defaults: UserDefaults
    private let storageKey: String
    private let legacySingleKey: String

    init(
        defaults: UserDefaults = .standard,
        storageKey: String = "com.local.phototofolder.videoLibraryFolders.v1",
        legacySingleKey: String = "com.local.phototofolder.videoPlayerFolderBookmark.v1"
    ) {
        self.defaults = defaults
        self.storageKey = storageKey
        self.legacySingleKey = legacySingleKey
    }

    func restoreFolders() -> [URL] {
        var bookmarkList = defaults.array(forKey: storageKey) as? [Data] ?? []
        if bookmarkList.isEmpty, let legacyData = defaults.data(forKey: legacySingleKey) {
            bookmarkList = [legacyData]
            defaults.set(bookmarkList, forKey: storageKey)
            defaults.removeObject(forKey: legacySingleKey)
        }

        var resolved: [URL] = []
        var refreshedBookmarks: [Data] = []
        var seenPaths = Set<String>()
        var didMutate = false

        for data in bookmarkList {
            var isStale = false
            guard let url = try? URL(
                resolvingBookmarkData: data,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) else {
                didMutate = true
                continue
            }

            let canonical = url.resolvingSymlinksInPath().path
            guard !seenPaths.contains(canonical) else {
                didMutate = true
                continue
            }
            seenPaths.insert(canonical)
            resolved.append(url)

            if isStale, let fresh = makeBookmarkData(for: url) {
                refreshedBookmarks.append(fresh)
                didMutate = true
            } else {
                refreshedBookmarks.append(data)
            }
        }

        if didMutate {
            defaults.set(refreshedBookmarks, forKey: storageKey)
        }
        return resolved
    }

    func addFolder(_ url: URL) throws {
        let canonicalNew = url.resolvingSymlinksInPath().path
        var current = restoreFolders()
        if let idx = current.firstIndex(where: { $0.resolvingSymlinksInPath().path == canonicalNew }) {
            current.remove(at: idx)
        }
        current.insert(url, at: 0)
        saveAllFolders(current)
    }

    func removeFolder(matchingPath path: String) {
        let target = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        let remaining = restoreFolders().filter { $0.resolvingSymlinksInPath().path != target }
        saveAllFolders(remaining)
    }

    func clearAll() {
        defaults.removeObject(forKey: storageKey)
        defaults.removeObject(forKey: legacySingleKey)
    }

    private func saveAllFolders(_ urls: [URL]) {
        let bookmarks = urls.compactMap { makeBookmarkData(for: $0) }
        defaults.set(bookmarks, forKey: storageKey)
    }

    private func makeBookmarkData(for url: URL) -> Data? {
        let didStart = url.startAccessingSecurityScopedResource()
        defer {
            if didStart {
                url.stopAccessingSecurityScopedResource()
            }
        }
        return try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    }
}

/// Persists recent video playback positions (bounded to 300 entries) in UserDefaults,
/// retaining both in-progress timestamps (`已看 XX%`) and completed markers (`已看完`).
final class VideoPlaybackProgressStore {
    private let defaults: UserDefaults
    private let storageKey: String
    private let maxEntries = 300

    init(
        defaults: UserDefaults = .standard,
        storageKey: String = "com.local.phototofolder.videoPlaybackProgress.v1"
    ) {
        self.defaults = defaults
        self.storageKey = storageKey
    }

    static func primaryKey(for item: FolderVideoItem) -> String {
        "\(item.fileName)::\(item.fileSize)"
    }

    static func legacyKey(for item: FolderVideoItem) -> String {
        "\(item.relativePath)::\(item.fileSize)"
    }

    static func lookup(
        for item: FolderVideoItem,
        in map: [String: VideoPlaybackPositionRecord]
    ) -> VideoPlaybackPositionRecord? {
        map[primaryKey(for: item)] ?? map[legacyKey(for: item)]
    }

    func loadAll() -> [String: VideoPlaybackPositionRecord] {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([String: VideoPlaybackPositionRecord].self, from: data) else {
            return [:]
        }
        return decoded
    }

    func position(for item: FolderVideoItem) -> VideoPlaybackPositionRecord? {
        Self.lookup(for: item, in: loadAll())
    }

    func savePosition(
        for item: FolderVideoItem,
        positionSeconds: Double,
        durationSeconds: Double,
        now: Date = Date()
    ) {
        guard durationSeconds.isFinite && durationSeconds > 5 else { return }
        guard positionSeconds.isFinite && positionSeconds >= 0 else { return }

        var all = loadAll()
        let key = Self.primaryKey(for: item)
        let altKey = Self.legacyKey(for: item)
        if altKey != key {
            all.removeValue(forKey: altKey)
        }

        let isCompleted = positionSeconds >= durationSeconds - 5 || (positionSeconds / durationSeconds) >= 0.96
        if isCompleted {
            all[key] = VideoPlaybackPositionRecord(
                positionSeconds: durationSeconds,
                durationSeconds: durationSeconds,
                isCompleted: true,
                updatedAt: now
            )
        } else if positionSeconds >= 3 {
            all[key] = VideoPlaybackPositionRecord(
                positionSeconds: min(positionSeconds, durationSeconds),
                durationSeconds: durationSeconds,
                isCompleted: false,
                updatedAt: now
            )
        } else {
            // Do not wipe an existing progress record on accidental <3s open/close.
            return
        }

        if all.count > maxEntries {
            let trimmed = all.sorted { $0.value.updatedAt > $1.value.updatedAt }.prefix(maxEntries)
            all = Dictionary(uniqueKeysWithValues: trimmed.map { ($0.key, $0.value) })
        }

        if let data = try? JSONEncoder().encode(all) {
            defaults.set(data, forKey: storageKey)
        }
    }

    func markCompleted(for item: FolderVideoItem, durationSeconds: Double, now: Date = Date()) {
        let safeDuration = max(10, durationSeconds.isFinite ? durationSeconds : 10)
        var all = loadAll()
        let key = Self.primaryKey(for: item)
        all[key] = VideoPlaybackPositionRecord(
            positionSeconds: safeDuration,
            durationSeconds: safeDuration,
            isCompleted: true,
            updatedAt: now
        )
        if let data = try? JSONEncoder().encode(all) {
            defaults.set(data, forKey: storageKey)
        }
    }

    func clearPosition(for item: FolderVideoItem) {
        var all = loadAll()
        all.removeValue(forKey: Self.primaryKey(for: item))
        all.removeValue(forKey: Self.legacyKey(for: item))
        if let data = try? JSONEncoder().encode(all) {
            defaults.set(data, forKey: storageKey)
        }
    }
}
