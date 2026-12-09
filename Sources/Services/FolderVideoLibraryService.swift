import Foundation

enum FolderVideoLibraryService {
    /// Scans a selected folder (and optionally all nested subfolders) for playable video files,
    /// covering both Apple-native containers (MP4/MOV/M4V) and extended containers (MKV/AVI/WebM/FLV/TS/RMVB).
    static func scanVideos(
        in rootFolderURL: URL,
        includeSubfolders: Bool = true,
        sortMode: VideoLibrarySortMode = .nameAscending,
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
                    id: relPath,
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

        return sortVideos(items, by: sortMode)
    }

    static func sortVideos(_ items: [FolderVideoItem], by mode: VideoLibrarySortMode) -> [FolderVideoItem] {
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

/// Persists recent video playback positions (bounded to 200 entries) in UserDefaults.
final class VideoPlaybackProgressStore {
    private let defaults: UserDefaults
    private let storageKey: String
    private let maxEntries = 200

    init(
        defaults: UserDefaults = .standard,
        storageKey: String = "com.local.phototofolder.videoPlaybackProgress.v1"
    ) {
        self.defaults = defaults
        self.storageKey = storageKey
    }

    static func progressKey(for item: FolderVideoItem) -> String {
        "\(item.relativePath)::\(item.fileSize)"
    }

    func loadAll() -> [String: VideoPlaybackPositionRecord] {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([String: VideoPlaybackPositionRecord].self, from: data) else {
            return [:]
        }
        return decoded
    }

    func position(for item: FolderVideoItem) -> VideoPlaybackPositionRecord? {
        loadAll()[Self.progressKey(for: item)]
    }

    func savePosition(
        for item: FolderVideoItem,
        positionSeconds: Double,
        durationSeconds: Double,
        now: Date = Date()
    ) {
        guard durationSeconds.isFinite && durationSeconds > 10 else { return }
        guard positionSeconds.isFinite && positionSeconds >= 0 else { return }

        var all = loadAll()
        let key = Self.progressKey(for: item)

        // If within first 3 seconds or already within last 5 seconds (96%+), clear resume marker.
        if positionSeconds < 3 || positionSeconds >= durationSeconds - 5 || (positionSeconds / durationSeconds) >= 0.96 {
            all.removeValue(forKey: key)
        } else {
            all[key] = VideoPlaybackPositionRecord(
                positionSeconds: positionSeconds,
                durationSeconds: durationSeconds,
                updatedAt: now
            )
        }

        if all.count > maxEntries {
            let trimmed = all.sorted { $0.value.updatedAt > $1.value.updatedAt }.prefix(maxEntries)
            all = Dictionary(uniqueKeysWithValues: trimmed.map { ($0.key, $0.value) })
        }

        if let data = try? JSONEncoder().encode(all) {
            defaults.set(data, forKey: storageKey)
        }
    }
}
