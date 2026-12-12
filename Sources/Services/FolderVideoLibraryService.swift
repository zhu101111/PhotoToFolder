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
            let subfolderName = (parentDir.isEmpty || parentDir == ".") ? nil : parentDir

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

    /// Slices a flat list of scanned videos under one root folder into a single directory level:
    /// - `subdirectories`: ONLY immediate child folders at `currentSubpath` (with recursive counts & sizes)
    /// - `directVideos`: ONLY video files directly inside `currentSubpath` (not deeper nested videos)
    static func directoryListing(
        from folderVideos: [FolderVideoItem],
        folderId: String,
        currentSubpath: String,
        sortMode: VideoLibrarySortMode = .nameAscending,
        progressMap: [String: VideoPlaybackPositionRecord] = [:]
    ) -> VideoDirectoryLevelListing {
        let normalizedCurrent = normalizeSubpath(currentSubpath)
        let prefixComponents = normalizedCurrent.isEmpty ? [] : normalizedCurrent.split(separator: "/").map(String.init)

        var directVideos: [FolderVideoItem] = []
        var childBuckets: [String: [FolderVideoItem]] = [:]
        var childNestedSubfolderNames: [String: Set<String>] = [:]

        for item in folderVideos where item.folderId == folderId {
            let itemDir = normalizeSubpath(item.subfolderName ?? "")
            let itemComponents = itemDir.isEmpty ? [] : itemDir.split(separator: "/").map(String.init)

            guard itemComponents.count >= prefixComponents.count else { continue }
            if !prefixComponents.isEmpty {
                let matchesPrefix = zip(prefixComponents, itemComponents).allSatisfy { $0 == $1 }
                guard matchesPrefix else { continue }
            }

            if itemComponents.count == prefixComponents.count {
                directVideos.append(item)
            } else {
                let nextComponent = itemComponents[prefixComponents.count]
                childBuckets[nextComponent, default: []].append(item)
                if itemComponents.count > prefixComponents.count + 1 {
                    let grandChild = itemComponents[prefixComponents.count + 1]
                    childNestedSubfolderNames[nextComponent, default: []].insert(grandChild)
                }
            }
        }

        let subdirectories: [VideoDirectoryNode] = childBuckets.keys
            .sorted { compareNaturalWithChineseNumerals($0, $1) }
            .map { childName in
                let bucket = childBuckets[childName] ?? []
                let childSubpath = normalizedCurrent.isEmpty ? childName : "\(normalizedCurrent)/\(childName)"
                let totalBytes = bucket.reduce(0) { $0 + $1.fileSize }
                let watchedCount = bucket.filter { VideoPlaybackProgressStore.lookup(for: $0, in: progressMap) != nil }.count
                return VideoDirectoryNode(
                    id: "\(folderId)::\(childSubpath)",
                    folderId: folderId,
                    name: childName,
                    relativeSubpath: childSubpath,
                    videoCount: bucket.count,
                    directSubfolderCount: childNestedSubfolderNames[childName]?.count ?? 0,
                    totalBytes: totalBytes,
                    watchedCount: watchedCount
                )
            }

        let sortedDirect = sortVideos(directVideos, by: sortMode, progressMap: progressMap)
        return VideoDirectoryLevelListing(
            subdirectories: subdirectories,
            directVideos: sortedDirect
        )
    }

    /// Returns all videos that sit inside the exact same directory as `targetItem`,
    /// so episode playback (`上一集` / `下一集`) stays cleanly within that series/folder.
    static func siblingPlaylist(
        for targetItem: FolderVideoItem,
        in allVideos: [FolderVideoItem],
        sortMode: VideoLibrarySortMode = .nameAscending,
        progressMap: [String: VideoPlaybackPositionRecord] = [:]
    ) -> [FolderVideoItem] {
        let targetDir = normalizeSubpath(targetItem.subfolderName ?? "")
        let siblings = allVideos.filter {
            $0.folderId == targetItem.folderId && normalizeSubpath($0.subfolderName ?? "") == targetDir
        }
        let sorted = sortVideos(siblings, by: sortMode, progressMap: progressMap)
        return sorted.isEmpty ? [targetItem] : sorted
    }

    static func normalizeSubpath(_ raw: String) -> String {
        raw.split(separator: "/")
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0 != "." }
            .joined(separator: "/")
    }

    static func sortVideos(
        _ items: [FolderVideoItem],
        by mode: VideoLibrarySortMode,
        progressMap: [String: VideoPlaybackPositionRecord] = [:]
    ) -> [FolderVideoItem] {
        items.sorted { lhs, rhs in
            switch mode {
            case .nameAscending:
                return compareNaturalWithChineseNumerals(lhs.relativePath, rhs.relativePath)
            case .dateDescending:
                let lDate = lhs.modificationDate ?? .distantPast
                let rDate = rhs.modificationDate ?? .distantPast
                if lDate != rDate {
                    return lDate > rDate
                }
                return compareNaturalWithChineseNumerals(lhs.relativePath, rhs.relativePath)
            case .sizeDescending:
                if lhs.fileSize != rhs.fileSize {
                    return lhs.fileSize > rhs.fileSize
                }
                return compareNaturalWithChineseNumerals(lhs.relativePath, rhs.relativePath)
            case .recentWatched:
                let lRecord = VideoPlaybackProgressStore.lookup(for: lhs, in: progressMap)
                let rRecord = VideoPlaybackProgressStore.lookup(for: rhs, in: progressMap)
                let lWatched = lRecord?.updatedAt ?? .distantPast
                let rWatched = rRecord?.updatedAt ?? .distantPast
                if lWatched != rWatched {
                    return lWatched > rWatched
                }
                return compareNaturalWithChineseNumerals(lhs.relativePath, rhs.relativePath)
            }
        }
    }

    /// Natural comparison that understands Chinese episode/season/chapter numerals (`第一集`, `第二集`, `第十一集`,
    /// `第一季`, `上/中/下`) in addition to Arabic numbers (`ep1`, `ep2`, `ep10`).
    static func compareNaturalWithChineseNumerals(_ lhs: String, _ rhs: String) -> Bool {
        let normL = normalizeChineseNumeralsForSorting(lhs)
        let normR = normalizeChineseNumeralsForSorting(rhs)
        let cmp = normL.localizedStandardCompare(normR)
        if cmp != .orderedSame {
            return cmp == .orderedAscending
        }
        return lhs.localizedStandardCompare(rhs) == .orderedAscending
    }

    static func normalizeChineseNumeralsForSorting(_ text: String) -> String {
        var result = text

        // 1. Replace `第<ChineseNumeral>` (e.g. `第一集`, `第十一话`, `第二季`, `第10集` already Arabic)
        let diPattern = #"第([零〇一二两三四五六七八九十百千]+)"#
        if let regex = try? NSRegularExpression(pattern: diPattern) {
            let matches = regex.matches(in: result, range: NSRange(result.startIndex..., in: result))
            for match in matches.reversed() {
                guard match.numberOfRanges >= 2,
                      let numRange = Range(match.range(at: 1), in: result),
                      let fullRange = Range(match.range(at: 0), in: result),
                      let value = parseChineseNumber(String(result[numRange])) else {
                    continue
                }
                result.replaceSubrange(fullRange, with: String(format: "第%06d", value))
            }
        }

        // 2. Replace `([集话話回季卷章篇])<ChineseNumeral>` or `(<ChineseNumeral>)` / `（<ChineseNumeral>）`
        let parenPattern = #"([(\[（【])([零〇一二两三四五六七八九十百千]+)([)\]）】])"#
        if let regex = try? NSRegularExpression(pattern: parenPattern) {
            let matches = regex.matches(in: result, range: NSRange(result.startIndex..., in: result))
            for match in matches.reversed() {
                guard match.numberOfRanges >= 4,
                      let openRange = Range(match.range(at: 1), in: result),
                      let numRange = Range(match.range(at: 2), in: result),
                      let closeRange = Range(match.range(at: 3), in: result),
                      let fullRange = Range(match.range(at: 0), in: result),
                      let value = parseChineseNumber(String(result[numRange])) else {
                    continue
                }
                let open = String(result[openRange])
                let close = String(result[closeRange])
                result.replaceSubrange(fullRange, with: "\(open)\(String(format: "%06d", value))\(close)")
            }
        }

        // 3. Replace part markers `上集/中集/下集` and `（上）/（中）/（下）` so 上 < 中 < 下
        let partReplacements: [(String, String)] = [
            ("上集", "000001集"), ("中集", "000002集"), ("下集", "000003集"),
            ("（上）", "（000001）"), ("（中）", "（000002）"), ("（下）", "（000003）"),
            ("(上)", "(000001)"), ("(中)", "(000002)"), ("(下)", "(000003)")
        ]
        for (src, dst) in partReplacements {
            result = result.replacingOccurrences(of: src, with: dst)
        }

        return result
    }

    static func parseChineseNumber(_ text: String) -> Int? {
        let digits: [Character: Int] = [
            "零": 0, "〇": 0,
            "一": 1, "二": 2, "两": 2, "三": 3, "四": 4,
            "五": 5, "六": 6, "七": 7, "八": 8, "九": 9
        ]
        let units: [Character: Int] = [
            "十": 10, "百": 100, "千": 1000
        ]

        guard !text.isEmpty else { return nil }
        let chars = Array(text)

        // Pure positional digits without units (e.g. `零一` -> 1, `一二` -> 12)
        if !chars.contains(where: { units[$0] != nil }) {
            var value = 0
            for ch in chars {
                guard let d = digits[ch] else { return nil }
                value = value * 10 + d
            }
            return value
        }

        var total = 0
        var currentDigit: Int? = nil

        for ch in chars {
            if let d = digits[ch] {
                currentDigit = d
            } else if let unit = units[ch] {
                let factor = currentDigit ?? 1
                total += factor * unit
                currentDigit = nil
            } else {
                return nil
            }
        }

        if let trailing = currentDigit {
            total += trailing
        }
        return total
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

private struct StoredFolderBookmarkRecord: Codable {
    let canonicalPath: String
    let folderName: String
    let bookmarkData: Data
    let addedAt: Date
}

/// Persists multiple selected video library folders via security-scoped bookmarks WITHOUT re-encoding
/// existing bookmarks when a new folder is added (prevents iOS from dropping prior folder permissions).
final class VideoLibraryFolderStore {
    private let defaults: UserDefaults
    private let recordsKey: String
    private let legacyArrayKey: String
    private let legacySingleKey: String

    init(
        defaults: UserDefaults = .standard,
        storageKey: String = "com.local.phototofolder.videoLibraryFolders.v2",
        legacyArrayKey: String = "com.local.phototofolder.videoLibraryFolders.v1",
        legacySingleKey: String = "com.local.phototofolder.videoPlayerFolderBookmark.v1"
    ) {
        self.defaults = defaults
        self.recordsKey = storageKey
        self.legacyArrayKey = legacyArrayKey
        self.legacySingleKey = legacySingleKey
    }

    func restoreFolders() -> [URL] {
        let records = loadRecords()
        var resolved: [URL] = []
        var updatedRecords: [StoredFolderBookmarkRecord] = []
        var seenPaths = Set<String>()
        var didMutate = false

        for record in records {
            var isStale = false
            guard let url = try? URL(
                resolvingBookmarkData: record.bookmarkData,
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
                updatedRecords.append(
                    StoredFolderBookmarkRecord(
                        canonicalPath: canonical,
                        folderName: url.lastPathComponent,
                        bookmarkData: fresh,
                        addedAt: record.addedAt
                    )
                )
                didMutate = true
            } else {
                updatedRecords.append(record)
            }
        }

        if didMutate {
            saveRecords(updatedRecords)
        }
        return resolved
    }

    func addFolder(_ url: URL) throws {
        guard let newData = makeBookmarkData(for: url) else {
            return
        }
        let canonicalNew = url.resolvingSymlinksInPath().path
        var records = loadRecords()
        records.removeAll { record in
            if record.canonicalPath == canonicalNew {
                return true
            }
            var isStale = false
            if let existingURL = try? URL(
                resolvingBookmarkData: record.bookmarkData,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) {
                return existingURL.resolvingSymlinksInPath().path == canonicalNew
            }
            return false
        }
        records.insert(
            StoredFolderBookmarkRecord(
                canonicalPath: canonicalNew,
                folderName: url.lastPathComponent,
                bookmarkData: newData,
                addedAt: Date()
            ),
            at: 0
        )
        saveRecords(records)
    }

    func removeFolder(matchingPath path: String) {
        let target = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        let remaining = loadRecords().filter { record in
            if record.canonicalPath == target {
                return false
            }
            var isStale = false
            if let existingURL = try? URL(
                resolvingBookmarkData: record.bookmarkData,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) {
                return existingURL.resolvingSymlinksInPath().path != target
            }
            return true
        }
        saveRecords(remaining)
    }

    func clearAll() {
        defaults.removeObject(forKey: recordsKey)
        defaults.removeObject(forKey: legacyArrayKey)
        defaults.removeObject(forKey: legacySingleKey)
    }

    private func loadRecords() -> [StoredFolderBookmarkRecord] {
        if let data = defaults.data(forKey: recordsKey),
           let decoded = try? JSONDecoder().decode([StoredFolderBookmarkRecord].self, from: data) {
            return decoded
        }

        // Migrate legacy v1 array or single bookmark without losing folders.
        var rawBookmarks = defaults.array(forKey: legacyArrayKey) as? [Data] ?? []
        if rawBookmarks.isEmpty, let legacySingle = defaults.data(forKey: legacySingleKey) {
            rawBookmarks = [legacySingle]
        }
        guard !rawBookmarks.isEmpty else { return [] }

        var migrated: [StoredFolderBookmarkRecord] = []
        for data in rawBookmarks {
            var isStale = false
            if let url = try? URL(
                resolvingBookmarkData: data,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) {
                migrated.append(
                    StoredFolderBookmarkRecord(
                        canonicalPath: url.resolvingSymlinksInPath().path,
                        folderName: url.lastPathComponent,
                        bookmarkData: data,
                        addedAt: Date()
                    )
                )
            }
        }
        if !migrated.isEmpty {
            saveRecords(migrated)
            defaults.removeObject(forKey: legacyArrayKey)
            defaults.removeObject(forKey: legacySingleKey)
        }
        return migrated
    }

    private func saveRecords(_ records: [StoredFolderBookmarkRecord]) {
        if let data = try? JSONEncoder().encode(records) {
            defaults.set(data, forKey: recordsKey)
        }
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

/// Persists video playback positions durably to BOTH an atomic JSON file in Application Support
/// and UserDefaults (bounded to 2,000 entries), keyed by Unicode-normalized filename + byte size
/// and immediate parent folder so removing and re-adding a folder NEVER loses watch progress.
final class VideoPlaybackProgressStore {
    private let defaults: UserDefaults
    private let storageKey: String
    private let fileURL: URL?
    private let fileManager: FileManager
    private let maxEntries = 2_000
    private let backgroundWrites: Bool
    private let writer = DispatchQueue(label: "PhotoToFolder.playback.progress", qos: .utility)
    private let cacheLock = NSLock()
    private var snapshot: [String: VideoPlaybackPositionRecord]?

    init(
        defaults: UserDefaults = .standard,
        storageKey: String = "com.local.phototofolder.videoPlaybackProgress.v1",
        fileURL: URL? = nil,
        fileManager: FileManager = .default,
        backgroundWrites: Bool = false
    ) {
        self.backgroundWrites = backgroundWrites
        self.defaults = defaults
        self.storageKey = storageKey
        self.fileManager = fileManager
        if let fileURL {
            self.fileURL = fileURL
        } else if let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            self.fileURL = appSupport
                .appendingPathComponent("PhotoToFolder", isDirectory: true)
                .appendingPathComponent("video-playback-progress.json")
        } else {
            self.fileURL = nil
        }
    }

    private static func normalizedName(_ raw: String) -> String {
        raw.precomposedStringWithCanonicalMapping
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    /// Primary stable key: normalized `parentFolder/fileName::fileSize` (distinguishes `番剧A/第四集.mp4` vs `番剧B/第四集.mp4`
    /// while remaining 100% identical when removing & re-adding either parent or root folder!).
    static func scopedKey(for item: FolderVideoItem) -> String {
        let parent = normalizedName(item.immediateParentFolderName)
        let name = normalizedName(item.fileName)
        return "p::\(parent)/\(name)::\(item.fileSize)"
    }

    /// Fallback key independent of parent folder (e.g., if user moved the file to another folder).
    static func fileSizeKey(for item: FolderVideoItem) -> String {
        "\(normalizedName(item.fileName))::\(item.fileSize)"
    }

    /// Legacy v3.7.0 exact-case key.
    static func legacyExactKey(for item: FolderVideoItem) -> String {
        "\(item.fileName)::\(item.fileSize)"
    }

    /// Legacy relativePath key.
    static func legacyRelativeKey(for item: FolderVideoItem) -> String {
        "\(item.relativePath)::\(item.fileSize)"
    }

    /// Fallback key if FileProvider temporarily reports a slightly different size, matched strictly by `parent/fileName`.
    static func parentNameOnlyKey(for item: FolderVideoItem) -> String {
        "pn::\(normalizedName(item.immediateParentFolderName))/\(normalizedName(item.fileName))"
    }

    static func lookup(
        for item: FolderVideoItem,
        in map: [String: VideoPlaybackPositionRecord]
    ) -> VideoPlaybackPositionRecord? {
        if let rec = map[scopedKey(for: item)] { return rec }
        if let rec = map[fileSizeKey(for: item)] { return rec }
        if let rec = map[legacyExactKey(for: item)] { return rec }
        if let rec = map[legacyRelativeKey(for: item)] { return rec }
        if let rec = map[parentNameOnlyKey(for: item)] { return rec }
        return nil
    }

    func loadAll() -> [String: VideoPlaybackPositionRecord] {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if backgroundWrites, let snapshot { return snapshot }
        var merged: [String: VideoPlaybackPositionRecord] = [:]

        if let data = defaults.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode([String: VideoPlaybackPositionRecord].self, from: data) {
            merged = decoded
        }

        if let fileURL,
           let fileData = try? Data(contentsOf: fileURL),
           let fileDecoded = try? JSONDecoder().decode([String: VideoPlaybackPositionRecord].self, from: fileData) {
            for (k, v) in fileDecoded {
                if let existing = merged[k] {
                    if v.updatedAt > existing.updatedAt {
                        merged[k] = v
                    }
                } else {
                    merged[k] = v
                }
            }
        }

        if backgroundWrites { snapshot = merged }
        return merged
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
        let sKey = Self.scopedKey(for: item)
        let fKey = Self.fileSizeKey(for: item)
        let pnKey = Self.parentNameOnlyKey(for: item)

        let isCompleted = positionSeconds >= durationSeconds - 5 || (positionSeconds / durationSeconds) >= 0.96
        let record: VideoPlaybackPositionRecord
        if isCompleted {
            record = VideoPlaybackPositionRecord(
                positionSeconds: durationSeconds,
                durationSeconds: durationSeconds,
                isCompleted: true,
                updatedAt: now,
                fileName: item.fileName,
                parentFolderName: item.immediateParentFolderName
            )
        } else if positionSeconds >= 3 {
            record = VideoPlaybackPositionRecord(
                positionSeconds: min(positionSeconds, durationSeconds),
                durationSeconds: durationSeconds,
                isCompleted: false,
                updatedAt: now,
                fileName: item.fileName,
                parentFolderName: item.immediateParentFolderName
            )
        } else {
            // Do not wipe an existing progress record on accidental <3s open/close.
            return
        }

        all[sKey] = record
        all[fKey] = record
        all[pnKey] = record
        persist(all)
    }

    func markCompleted(for item: FolderVideoItem, durationSeconds: Double, now: Date = Date()) {
        let safeDuration = max(10, durationSeconds.isFinite ? durationSeconds : 10)
        var all = loadAll()
        let record = VideoPlaybackPositionRecord(
            positionSeconds: safeDuration,
            durationSeconds: safeDuration,
            isCompleted: true,
            updatedAt: now,
            fileName: item.fileName,
            parentFolderName: item.immediateParentFolderName
        )
        all[Self.scopedKey(for: item)] = record
        all[Self.fileSizeKey(for: item)] = record
        all[Self.parentNameOnlyKey(for: item)] = record
        persist(all)
    }

    func clearPosition(for item: FolderVideoItem) {
        var all = loadAll()
        all.removeValue(forKey: Self.scopedKey(for: item))
        all.removeValue(forKey: Self.fileSizeKey(for: item))
        all.removeValue(forKey: Self.legacyExactKey(for: item))
        all.removeValue(forKey: Self.legacyRelativeKey(for: item))
        all.removeValue(forKey: Self.parentNameOnlyKey(for: item))
        persist(all)
    }

    private func persist(_ map: [String: VideoPlaybackPositionRecord]) {
        var bounded = map
        if bounded.count > maxEntries {
            let trimmed = bounded.sorted { $0.value.updatedAt > $1.value.updatedAt }.prefix(maxEntries)
            bounded = Dictionary(uniqueKeysWithValues: trimmed.map { ($0.key, $0.value) })
        }
        if backgroundWrites {
            // Keep resume reads synchronous while serializing both disk copies in order.
            let next = bounded
            cacheLock.lock()
            snapshot = next
            writer.async { self.writeSnapshot(next) }
            cacheLock.unlock()
        } else {
            writeSnapshot(bounded)
        }
    }

    func flushPendingWrites() {
        if backgroundWrites { writer.sync {} }
    }

    private func writeSnapshot(_ bounded: [String: VideoPlaybackPositionRecord]) {
        guard let data = try? JSONEncoder().encode(bounded) else { return }

        defaults.set(data, forKey: storageKey)
        if let fileURL {
            let parent = fileURL.deletingLastPathComponent()
            try? fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
