import Foundation

@MainActor
final class FolderVideoPlayerViewModel: ObservableObject {
    @Published var folders: [VideoLibraryFolderEntry] = []
    @Published var selectedFolderId: String? = nil
    @Published var videos: [FolderVideoItem] = []
    @Published var includeSubfolders: Bool = true
    @Published var sortMode: VideoLibrarySortMode = .nameAscending
    @Published var layoutMode: VideoLibraryLayoutMode = .grid
    @Published var searchText: String = ""
    @Published var selectedSubfolder: String? = nil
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
        self.progressStore = progressStore ?? VideoPlaybackProgressStore()
    }

    var scopedVideos: [FolderVideoItem] {
        guard let selectedFolderId else { return videos }
        return videos.filter { $0.folderId == selectedFolderId }
    }

    var availableSubfolders: [String] {
        var seen = Set<String>()
        var list: [String] = []
        for item in scopedVideos {
            if let sub = item.subfolderName, !seen.contains(sub) {
                seen.insert(sub)
                list.append(sub)
            }
        }
        return list.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    var filteredVideos: [FolderVideoItem] {
        var result = scopedVideos
        if let selectedSubfolder, !selectedSubfolder.isEmpty {
            result = result.filter { $0.subfolderName == selectedSubfolder }
        }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            result = result.filter {
                $0.fileName.localizedCaseInsensitiveContains(query)
                    || $0.relativePath.localizedCaseInsensitiveContains(query)
            }
        }
        return FolderVideoLibraryService.sortVideos(result, by: sortMode, progressMap: playbackProgressMap)
    }

    var totalBytes: Int64 {
        filteredVideos.reduce(0) { $0 + $1.fileSize }
    }

    var formattedTotalBytes: String {
        ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
    }

    var selectedFolderEntry: VideoLibraryFolderEntry? {
        guard let selectedFolderId else { return nil }
        return folders.first(where: { $0.id == selectedFolderId })
    }

    /// Picks the best "Continue Watching" hero item for the current library scope:
    /// 1) Most recently watched incomplete video
    /// 2) Otherwise most recently watched video
    /// 3) Otherwise nil (caller can optionally show first video as quick start)
    var continueWatchingEntry: (item: FolderVideoItem, record: VideoPlaybackPositionRecord)? {
        let candidates = scopedVideos.compactMap { item -> (item: FolderVideoItem, record: VideoPlaybackPositionRecord)? in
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

    func restoreIfNeeded() {
        guard !hasRestoredOnce else {
            reloadProgressOnly()
            return
        }
        hasRestoredOnce = true
        rescanLibrary(showIndicator: true)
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
        selectedSubfolder = nil
        rescanLibrary(showIndicator: true)
    }

    func removeFolder(_ folder: VideoLibraryFolderEntry) {
        folderStore.removeFolder(matchingPath: folder.folderURL.path)
        if selectedFolderId == folder.id {
            selectedFolderId = nil
            selectedSubfolder = nil
        }
        rescanLibrary(showIndicator: false)
    }

    func clearLibrary() {
        folderStore.clearAll()
        folders = []
        videos = []
        selectedFolderId = nil
        selectedSubfolder = nil
        errorMessage = nil
    }

    func rescanLibrary(showIndicator: Bool = true) {
        let fStore = folderStore
        let pStore = progressStore
        let includeSub = includeSubfolders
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
                    includeSubfolders: includeSub,
                    sortMode: sort,
                    progressMap: progress
                )
                let folderBytes = scanned.reduce(0) { $0 + $1.fileSize }
                builtFolders.append(
                    VideoLibraryFolderEntry(
                        id: folderId,
                        folderURL: folderURL,
                        folderName: folderURL.lastPathComponent,
                        videoCount: scanned.count,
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
                }
                if let sub = self.selectedSubfolder, !self.availableSubfolders.contains(sub) {
                    self.selectedSubfolder = nil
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

    func playVideo(_ item: FolderVideoItem) {
        let list = filteredVideos
        if let idx = list.firstIndex(where: { $0.id == item.id }) {
            reloadProgressOnly()
            activePlaybackSession = VideoPlayerLaunchSession(
                playlist: list,
                initialIndex: idx,
                isAdHocFileSelection: false
            )
            return
        }
        if let idx = scopedVideos.firstIndex(where: { $0.id == item.id }) {
            reloadProgressOnly()
            activePlaybackSession = VideoPlayerLaunchSession(
                playlist: scopedVideos,
                initialIndex: idx,
                isAdHocFileSelection: false
            )
        }
    }

    func playAllFromStart() {
        let list = filteredVideos
        guard !list.isEmpty else { return }
        reloadProgressOnly()
        activePlaybackSession = VideoPlayerLaunchSession(
            playlist: list,
            initialIndex: 0,
            isAdHocFileSelection: false
        )
    }

    func savedProgress(for item: FolderVideoItem) -> VideoPlaybackPositionRecord? {
        VideoPlaybackProgressStore.lookup(for: item, in: playbackProgressMap)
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
        playbackProgressMap = progressStore.loadAll()
    }

    func markCompleted(for item: FolderVideoItem, durationSeconds: Double) {
        progressStore.markCompleted(for: item, durationSeconds: durationSeconds)
        playbackProgressMap = progressStore.loadAll()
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
