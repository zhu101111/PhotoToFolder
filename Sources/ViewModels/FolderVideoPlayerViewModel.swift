import Foundation

struct VideoBreadcrumbItem: Identifiable, Equatable {
    let id: String
    let title: String
    let subpath: String
}

@MainActor
final class FolderVideoPlayerViewModel: ObservableObject {
    @Published var folders: [VideoLibraryFolderEntry] = []
    /// `nil` means at the Media Library root (listing all added root folders).
    @Published var selectedFolderId: String? = nil
    /// Relative path inside `selectedFolderId` (e.g. `""`, `"番剧A"`, `"番剧A/Season 1"`).
    @Published var currentSubpath: String = ""

    @Published var videos: [FolderVideoItem] = []
    @Published var sortMode: VideoLibrarySortMode = .nameAscending
    @Published var layoutMode: VideoLibraryLayoutMode = .grid
    @Published var searchText: String = ""
    @Published var isScanning: Bool = false
    @Published var errorMessage: String?
    @Published var playbackProgressMap: [String: VideoPlaybackPositionRecord] = [:]
    @Published var previewCacheBytes: Int64 = 0

    @Published var activePlaybackSession: VideoPlayerLaunchSession?

    private let folderStore: VideoLibraryFolderStore
    private let progressStore: VideoPlaybackProgressStore
    private var hasRestoredOnce = false

    init(
        folderStore: VideoLibraryFolderStore? = nil,
        progressStore: VideoPlaybackProgressStore? = nil
    ) {
        self.folderStore = folderStore ?? VideoLibraryFolderStore()
        self.progressStore = progressStore ?? VideoPlaybackProgressStore(backgroundWrites: true)
    }

    var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var selectedFolderEntry: VideoLibraryFolderEntry? {
        guard let selectedFolderId else { return nil }
        return folders.first(where: { $0.id == selectedFolderId })
    }

    /// Breadcrumb trail when inside a folder: `[("番剧", ""), ("番剧A", "番剧A"), ...]`.
    var breadcrumbs: [VideoBreadcrumbItem] {
        guard let root = selectedFolderEntry else { return [] }
        var trail: [VideoBreadcrumbItem] = [
            VideoBreadcrumbItem(id: "::root", title: root.folderName, subpath: "")
        ]
        let normalized = FolderVideoLibraryService.normalizeSubpath(currentSubpath)
        if !normalized.isEmpty {
            var acc = ""
            for comp in normalized.split(separator: "/").map(String.init) {
                acc = acc.isEmpty ? comp : "\(acc)/\(comp)"
                trail.append(VideoBreadcrumbItem(id: acc, title: comp, subpath: acc))
            }
        }
        return trail
    }

    var currentDirectoryTitle: String {
        if let last = breadcrumbs.last {
            return last.title
        }
        return "媒体库"
    }

    /// All videos within the current folder/subpath subtree (used for Continue Watching, stats, and search).
    var scopedSubtreeVideos: [FolderVideoItem] {
        guard let selectedFolderId else { return videos }
        let normalized = FolderVideoLibraryService.normalizeSubpath(currentSubpath)
        let prefix = normalized.isEmpty ? "" : "\(normalized)/"
        return videos.filter { item in
            guard item.folderId == selectedFolderId else { return false }
            if normalized.isEmpty { return true }
            let dir = FolderVideoLibraryService.normalizeSubpath(item.subfolderName ?? "")
            return dir == normalized || dir.hasPrefix(prefix)
        }
    }

    /// Current single-level drill-down listing (ONLY immediate child folders + direct videos at this level).
    var currentLevelListing: VideoDirectoryLevelListing {
        guard let selectedFolderId else {
            return VideoDirectoryLevelListing(subdirectories: [], directVideos: [])
        }
        return FolderVideoLibraryService.directoryListing(
            from: videos,
            folderId: selectedFolderId,
            currentSubpath: currentSubpath,
            sortMode: sortMode,
            progressMap: playbackProgressMap
        )
    }

    /// Recursive search results inside the current folder/subtree when `searchText` is non-empty.
    var searchResults: [FolderVideoItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        let matched = scopedSubtreeVideos.filter {
            $0.fileName.localizedCaseInsensitiveContains(query)
                || $0.relativePath.localizedCaseInsensitiveContains(query)
        }
        return FolderVideoLibraryService.sortVideos(matched, by: sortMode, progressMap: playbackProgressMap)
    }

    var totalBytesInScope: Int64 {
        let list = isSearching ? searchResults : scopedSubtreeVideos
        return list.reduce(0) { $0 + $1.fileSize }
    }

    var formattedTotalBytesInScope: String {
        ByteCountFormatter.string(fromByteCount: totalBytesInScope, countStyle: .file)
    }

    /// Most recently watched video inside the current folder/subtree (preferring incomplete ones).
    var continueWatchingEntry: (item: FolderVideoItem, record: VideoPlaybackPositionRecord)? {
        let candidates = scopedSubtreeVideos.compactMap { item -> (item: FolderVideoItem, record: VideoPlaybackPositionRecord)? in
            guard let rec = savedProgress(for: item) else { return nil }
            return (item, rec)
        }
        if let latestIncomplete = candidates
            .filter({ !$0.record.isCompleted && $0.record.positionSeconds >= 3 })
            .max(by: { $0.record.updatedAt < $1.record.updatedAt }) {
            return latestIncomplete
        }
        return candidates.max(by: { $0.record.updatedAt < $1.record.updatedAt })
    }

    // MARK: - Navigation

    func enterRootLibrary() {
        selectedFolderId = nil
        currentSubpath = ""
    }

    func enterFolder(_ folderId: String) {
        selectedFolderId = folderId
        currentSubpath = ""
    }

    func enterSubdirectory(_ node: VideoDirectoryNode) {
        selectedFolderId = node.folderId
        currentSubpath = node.relativeSubpath
    }

    func navigateToBreadcrumb(subpath: String) {
        currentSubpath = FolderVideoLibraryService.normalizeSubpath(subpath)
    }

    func navigateUp() {
        let normalized = FolderVideoLibraryService.normalizeSubpath(currentSubpath)
        if !normalized.isEmpty {
            let parts = normalized.split(separator: "/").map(String.init)
            if parts.count <= 1 {
                currentSubpath = ""
            } else {
                currentSubpath = parts.dropLast().joined(separator: "/")
            }
        } else {
            selectedFolderId = nil
        }
    }

    // MARK: - Library & Persistence

    func restoreIfNeeded() {
        guard !hasRestoredOnce else {
            reloadProgressOnly()
            return
        }
        hasRestoredOnce = true
        rescanLibrary(showIndicator: true, autoEnterSingleFolder: true)
    }

    func addFolder(_ folderURL: URL) {
        errorMessage = nil
        do {
            try folderStore.addFolder(folderURL)
        } catch {
            // Non-fatal
        }
        let newFolderId = folderURL.resolvingSymlinksInPath().path
        selectedFolderId = newFolderId
        currentSubpath = ""
        rescanLibrary(showIndicator: true)
    }

    func removeFolder(_ folder: VideoLibraryFolderEntry) {
        folderStore.removeFolder(matchingPath: folder.folderURL.path)
        if selectedFolderId == folder.id {
            selectedFolderId = nil
            currentSubpath = ""
        }
        rescanLibrary(showIndicator: false)
    }

    func clearLibrary() {
        folderStore.clearAll()
        folders = []
        videos = []
        selectedFolderId = nil
        currentSubpath = ""
        errorMessage = nil
    }

    func rescanLibrary(showIndicator: Bool = true, autoEnterSingleFolder: Bool = false) {
        let fStore = folderStore
        let pStore = progressStore
        let sort = sortMode

        if showIndicator {
            isScanning = true
        }
        errorMessage = nil

        Task.detached(priority: .userInitiated) {
            let folderURLs = fStore.restoreFolders()
            let progress = pStore.loadAll()
            let cacheBytes = VideoTranscoderService.previewCacheSizeBytes()

            var builtFolders: [VideoLibraryFolderEntry] = []
            var allVideos: [FolderVideoItem] = []

            for folderURL in folderURLs {
                let folderId = folderURL.resolvingSymlinksInPath().path
                let scanned = FolderVideoLibraryService.scanVideos(
                    in: folderURL,
                    folderId: folderId,
                    includeSubfolders: true,
                    sortMode: sort,
                    progressMap: progress
                )
                let folderBytes = scanned.reduce(0) { $0 + $1.fileSize }
                let topLevel = FolderVideoLibraryService.directoryListing(
                    from: scanned,
                    folderId: folderId,
                    currentSubpath: "",
                    sortMode: sort,
                    progressMap: progress
                )
                builtFolders.append(
                    VideoLibraryFolderEntry(
                        id: folderId,
                        folderURL: folderURL,
                        folderName: folderURL.lastPathComponent,
                        videoCount: scanned.count,
                        subfolderCount: topLevel.subdirectories.count,
                        totalBytes: folderBytes
                    )
                )
                allVideos.append(contentsOf: scanned)
            }

            let sortedAll = FolderVideoLibraryService.sortVideos(allVideos, by: sort, progressMap: progress)

            await MainActor.run { [weak self, builtFolders, sortedAll, progress, cacheBytes] in
                guard let self else { return }
                self.folders = builtFolders
                self.videos = sortedAll
                self.playbackProgressMap = progress
                self.previewCacheBytes = cacheBytes
                if let selId = self.selectedFolderId, !builtFolders.contains(where: { $0.id == selId }) {
                    self.selectedFolderId = nil
                    self.currentSubpath = ""
                } else if autoEnterSingleFolder, self.selectedFolderId == nil, builtFolders.count == 1 {
                    self.selectedFolderId = builtFolders[0].id
                    self.currentSubpath = ""
                }
                self.isScanning = false
            }
        }
    }

    func openPickedVideoFiles(_ urls: [URL]) {
        let filtered = urls.filter { MediaFileClassifier.classifyForFolderSync(fileURL: $0) == .video }
        guard !filtered.isEmpty else {
            errorMessage = "所选文件中未包含受支持的视频格式。"
            return
        }
        errorMessage = nil
        let items: [FolderVideoItem] = filtered.map { url in
            let didAccess = url.startAccessingSecurityScopedResource()
            defer {
                if didAccess {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            return FolderVideoItem(
                id: url.path,
                folderId: url.deletingLastPathComponent().path,
                rootFolderURL: url,
                fileURL: url,
                fileName: url.lastPathComponent,
                relativePath: url.lastPathComponent,
                subfolderName: nil,
                fileSize: Int64(values?.fileSize ?? 0),
                modificationDate: values?.contentModificationDate,
                isExtendedFormat: MediaFileClassifier.isExtendedVideoExtension(url)
            )
        }
        reloadProgressOnly()
        activePlaybackSession = VideoPlayerLaunchSession(
            playlist: items,
            initialIndex: 0,
            isAdHocFileSelection: true
        )
    }

    /// Plays `item` with a playlist containing ONLY its sibling videos in the exact same directory
    /// (so episodes in `番剧A` don't mix with `番剧B`).
    func playVideo(_ item: FolderVideoItem) {
        let siblings = FolderVideoLibraryService.siblingPlaylist(
            for: item,
            in: videos,
            sortMode: sortMode,
            progressMap: playbackProgressMap
        )
        let startIndex = siblings.firstIndex(where: { $0.id == item.id }) ?? 0
        reloadProgressOnly()
        activePlaybackSession = VideoPlayerLaunchSession(
            playlist: siblings,
            initialIndex: startIndex,
            isAdHocFileSelection: false
        )
    }

    func watchedCountInFolder(_ folderId: String) -> Int {
        videos.filter { $0.folderId == folderId && savedProgress(for: $0) != nil }.count
    }

    func savedProgress(for item: FolderVideoItem) -> VideoPlaybackPositionRecord? {
        if activePlaybackSession != nil { return progressStore.position(for: item) }
        return VideoPlaybackProgressStore.lookup(for: item, in: playbackProgressMap)
    }

    func savePlaybackPosition(
        for item: FolderVideoItem,
        positionSeconds: Double,
        durationSeconds: Double
    ) {
        progressStore.savePosition(
            for: item,
            positionSeconds: positionSeconds,
            durationSeconds: durationSeconds
        )
        if activePlaybackSession == nil { playbackProgressMap = progressStore.loadAll() }
    }

    func markCompleted(for item: FolderVideoItem, durationSeconds: Double) {
        progressStore.markCompleted(for: item, durationSeconds: durationSeconds)
        if activePlaybackSession == nil { playbackProgressMap = progressStore.loadAll() }
    }

    func clearProgress(for item: FolderVideoItem) {
        progressStore.clearPosition(for: item)
        playbackProgressMap = progressStore.loadAll()
    }

    func reloadProgressOnly() {
        playbackProgressMap = progressStore.loadAll()
        Task.detached(priority: .utility) {
            let cacheBytes = VideoTranscoderService.previewCacheSizeBytes()
            await MainActor.run { [weak self, cacheBytes] in
                self?.previewCacheBytes = cacheBytes
            }
        }
    }

    func clearPreviewCache() {
        Task.detached(priority: .utility) {
            VideoTranscoderService.clearPreviewCache()
            await MainActor.run { [weak self] in
                self?.previewCacheBytes = 0
            }
        }
    }
}

struct VideoPlayerLaunchSession: Identifiable {
    let id = UUID()
    let playlist: [FolderVideoItem]
    let initialIndex: Int
    let isAdHocFileSelection: Bool
}
