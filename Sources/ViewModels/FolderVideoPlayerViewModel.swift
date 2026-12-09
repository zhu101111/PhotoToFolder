import Foundation

@MainActor
final class FolderVideoPlayerViewModel: ObservableObject {
    @Published var selectedFolderURL: URL?
    @Published var selectedFolderName: String = ""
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

    private let bookmarkStore: FolderBookmarkStore
    private let progressStore: VideoPlaybackProgressStore
    private var hasRestoredOnce = false

    init(
        bookmarkStore: FolderBookmarkStore? = nil,
        progressStore: VideoPlaybackProgressStore? = nil
    ) {
        self.bookmarkStore = bookmarkStore ?? FolderBookmarkStore(
            bookmarkKey: "com.local.phototofolder.videoPlayerFolderBookmark.v1"
        )
        self.progressStore = progressStore ?? VideoPlaybackProgressStore()
    }

    var availableSubfolders: [String] {
        var seen = Set<String>()
        var list: [String] = []
        for item in videos {
            if let sub = item.subfolderName, !seen.contains(sub) {
                seen.insert(sub)
                list.append(sub)
            }
        }
        return list.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    var filteredVideos: [FolderVideoItem] {
        var result = videos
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
        return FolderVideoLibraryService.sortVideos(result, by: sortMode)
    }

    var totalBytes: Int64 {
        filteredVideos.reduce(0) { $0 + $1.fileSize }
    }

    var formattedTotalBytes: String {
        ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
    }

    func restoreIfNeeded() {
        guard !hasRestoredOnce else {
            reloadProgressOnly()
            return
        }
        hasRestoredOnce = true
        let bStore = bookmarkStore
        let pStore = progressStore
        let includeSub = includeSubfolders
        let sort = sortMode

        isScanning = true
        Task.detached(priority: .userInitiated) {
            let restoredURL = bStore.restoreFolderURL()
            let progress = pStore.loadAll()
            let cacheBytes = VideoTranscoderService.previewCacheSizeBytes()
            let scanned: [FolderVideoItem] = if let restoredURL {
                FolderVideoLibraryService.scanVideos(
                    in: restoredURL,
                    includeSubfolders: includeSub,
                    sortMode: sort
                )
            } else {
                []
            }

            await MainActor.run { [weak self, restoredURL, progress, cacheBytes, scanned] in
                guard let self else { return }
                self.playbackProgressMap = progress
                self.previewCacheBytes = cacheBytes
                if let restoredURL {
                    self.selectedFolderURL = restoredURL
                    self.selectedFolderName = restoredURL.lastPathComponent
                    self.videos = scanned
                }
                self.isScanning = false
            }
        }
    }

    func selectFolder(_ folderURL: URL) {
        errorMessage = nil
        selectedSubfolder = nil
        do {
            try bookmarkStore.saveFolderURL(folderURL)
        } catch {
            // Non-fatal: still scan current session even if bookmark persistence fails.
        }
        selectedFolderURL = folderURL
        selectedFolderName = folderURL.lastPathComponent
        rescanCurrentFolder()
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
            rootFolderURL: nil,
            isAdHocFileSelection: true
        )
    }

    func rescanCurrentFolder() {
        guard let folderURL = selectedFolderURL else { return }
        let includeSub = includeSubfolders
        let sort = sortMode
        let pStore = progressStore

        isScanning = true
        errorMessage = nil

        Task.detached(priority: .userInitiated) {
            let scanned = FolderVideoLibraryService.scanVideos(
                in: folderURL,
                includeSubfolders: includeSub,
                sortMode: sort
            )
            let progress = pStore.loadAll()
            let cacheBytes = VideoTranscoderService.previewCacheSizeBytes()

            await MainActor.run { [weak self, scanned, progress, cacheBytes] in
                guard let self else { return }
                self.videos = scanned
                self.playbackProgressMap = progress
                self.previewCacheBytes = cacheBytes
                if let sub = self.selectedSubfolder, !self.availableSubfolders.contains(sub) {
                    self.selectedSubfolder = nil
                }
                self.isScanning = false
            }
        }
    }

    func clearFolder() {
        bookmarkStore.clear()
        selectedFolderURL = nil
        selectedFolderName = ""
        selectedSubfolder = nil
        videos = []
        errorMessage = nil
    }

    func playVideo(_ item: FolderVideoItem) {
        let list = filteredVideos
        guard let idx = list.firstIndex(where: { $0.id == item.id }) else { return }
        reloadProgressOnly()
        activePlaybackSession = VideoPlayerLaunchSession(
            playlist: list,
            initialIndex: idx,
            rootFolderURL: selectedFolderURL,
            isAdHocFileSelection: false
        )
    }

    func playAllFromStart() {
        let list = filteredVideos
        guard !list.isEmpty else { return }
        reloadProgressOnly()
        activePlaybackSession = VideoPlayerLaunchSession(
            playlist: list,
            initialIndex: 0,
            rootFolderURL: selectedFolderURL,
            isAdHocFileSelection: false
        )
    }

    func savedProgress(for item: FolderVideoItem) -> VideoPlaybackPositionRecord? {
        playbackProgressMap[VideoPlaybackProgressStore.progressKey(for: item)]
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
    let rootFolderURL: URL?
    let isAdHocFileSelection: Bool
}
