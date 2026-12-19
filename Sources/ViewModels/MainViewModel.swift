import Foundation
import Photos
import SwiftUI
import UIKit

@MainActor
final class MainViewModel: ObservableObject {
    private let liveTransfer = LiveTransfer()
    @Published var authStatus: PHAuthorizationStatus = .notDetermined
    @Published var albums: [AlbumItem] = []
    @Published var selectedAlbumIds: Set<String> = []
    @Published var searchText: String = ""
    @Published var destinationURL: URL?
    @Published var options: ExportOptions = ExportOptions() {
        didSet {
            preferencesStore.saveOptions(options)
            schedulePreflightEstimate()
        }
    }

    @Published var isLoadingAlbums: Bool = false
    @Published var isEstimatingPreflight: Bool = false
    @Published var preflightEstimate: ExportPreflightEstimate?
    @Published var pendingSession: PendingExportSession?

    @Published var isExporting: Bool = false
    @Published var showProgressSheet: Bool = false
    @Published var exportProgress: ExportProgress = ExportProgress()
    @Published var exportSummary: ExportSummary?
    @Published var errorMessage: String?

    private let photoService: PhotoLibraryService
    private let exportService: PhotoExportService
    private let bookmarkStore: FolderBookmarkStore
    private let preferencesStore: AppPreferencesStore
    private let backgroundManager: BackgroundExecutionManager
    private let notificationService: LocalNotificationService

    private var exportTask: Task<Void, Never>?
    private var preflightTask: Task<Void, Never>?
    private var activeControl: ExportControlHandle?
    private var lastExportSource: ExportSource?
    private var isAppInBackground = false
    private var observers: [NSObjectProtocol] = []

    init(
        photoService: PhotoLibraryService = PhotoLibraryService(),
        exportService: PhotoExportService = PhotoExportService(),
        bookmarkStore: FolderBookmarkStore = FolderBookmarkStore(),
        preferencesStore: AppPreferencesStore = AppPreferencesStore(),
        backgroundManager: BackgroundExecutionManager? = nil,
        notificationService: LocalNotificationService = LocalNotificationService()
    ) {
        self.photoService = photoService
        self.exportService = exportService
        self.bookmarkStore = bookmarkStore
        self.preferencesStore = preferencesStore
        self.backgroundManager = backgroundManager ?? BackgroundExecutionManager()
        self.notificationService = notificationService

        self._options = Published(initialValue: preferencesStore.loadOptions())
        self.pendingSession = preferencesStore.loadPendingSession()
        self.authStatus = photoService.currentAuthorizationStatus()

        registerLifecycleObservers()
        restoreDestinationFolderAsync()
    }

    private func restoreDestinationFolderAsync() {
        let store = bookmarkStore
        Task.detached(priority: .userInitiated) {
            let restored = store.restoreFolderURL()
            await MainActor.run {
                guard self.destinationURL == nil, let restored else { return }
                self.destinationURL = restored
                self.schedulePreflightEstimate()
            }
        }
    }

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    var filteredUserAlbums: [AlbumItem] {
        filterAlbums(albums.filter { $0.category == .user })
    }

    var filteredSmartAlbums: [AlbumItem] {
        filterAlbums(albums.filter { $0.category == .smart })
    }

    var userAlbums: [AlbumItem] {
        albums.filter { $0.category == .user }
    }

    var selectedAlbums: [AlbumItem] {
        albums.filter { selectedAlbumIds.contains($0.id) }
    }

    var selectedAssetCount: Int {
        selectedAlbums.reduce(0) { $0 + $1.assetCount }
    }

    var canStartExport: Bool {
        destinationURL != nil && !selectedAlbumIds.isEmpty && !isExporting
    }

    var destinationDisplayName: String {
        destinationURL?.lastPathComponent ?? "选择目标文件夹"
    }

    func onAppear() {
        authStatus = photoService.currentAuthorizationStatus()
        if authStatus == .authorized || authStatus == .limited {
            loadAlbums()
        }
    }

    func requestPhotoPermission() {
        Task {
            let status = await photoService.requestAuthorization()
            authStatus = status
            if status == .authorized || status == .limited {
                loadAlbums()
            }
        }
    }

    func loadAlbums() {
        guard !isLoadingAlbums else { return }
        isLoadingAlbums = true
        let service = photoService
        let savedIds = preferencesStore.loadSelectedAlbumIds()

        Task.detached(priority: .userInitiated) {
            let fetched = service.fetchAlbums()
            await MainActor.run {
                self.albums = fetched
                let validIds = Set(fetched.map(\.id))

                if !self.selectedAlbumIds.isEmpty {
                    self.selectedAlbumIds = self.selectedAlbumIds.intersection(validIds)
                } else if let savedIds {
                    self.selectedAlbumIds = savedIds.intersection(validIds)
                } else {
                    let defaultSelection = fetched.filter { $0.category == .user }.map(\.id)
                    if !defaultSelection.isEmpty {
                        self.selectedAlbumIds = Set(defaultSelection)
                    } else if let firstSmart = fetched.first?.id {
                        self.selectedAlbumIds = [firstSmart]
                    }
                }

                self.preferencesStore.saveSelectedAlbumIds(self.selectedAlbumIds)
                self.isLoadingAlbums = false
                self.schedulePreflightEstimate()
            }
        }
    }

    func toggleAlbum(_ album: AlbumItem) {
        if selectedAlbumIds.contains(album.id) {
            selectedAlbumIds.remove(album.id)
        } else {
            selectedAlbumIds.insert(album.id)
        }
        preferencesStore.saveSelectedAlbumIds(selectedAlbumIds)
        schedulePreflightEstimate()
    }

    func selectAllUserAlbums() {
        let userIds = userAlbums.map(\.id)
        if userIds.isEmpty {
            selectedAlbumIds = Set(albums.map(\.id))
        } else {
            selectedAlbumIds = Set(userIds)
        }
        preferencesStore.saveSelectedAlbumIds(selectedAlbumIds)
        schedulePreflightEstimate()
    }

    func clearSelection() {
        selectedAlbumIds.removeAll()
        preferencesStore.saveSelectedAlbumIds(selectedAlbumIds)
        preflightEstimate = nil
    }

    func handleSelectedFolder(_ url: URL) {
        do {
            try bookmarkStore.saveFolderURL(url)
            destinationURL = url
            schedulePreflightEstimate()
        } catch {
            errorMessage = "保存目标文件夹授权失败：\(error.localizedDescription)"
        }
    }

    func fetchThumbnail(forAssetId assetId: String, targetSize: CGSize) async -> UIImage? {
        await photoService.fetchThumbnail(forAssetId: assetId, targetSize: targetSize)
    }

    func fetchRecentlySavedAssets(
        mediaFilter: MediaFilterMode,
        limit: Int
    ) async -> (items: [RecentAssetItem], totalCount: Int) {
        let service = photoService
        return await Task.detached(priority: .userInitiated) {
            service.fetchRecentlySavedAssets(mediaFilter: mediaFilter, limit: limit)
        }.value
    }

    func fetchAlbumAssets(
        albumId: String,
        mediaFilter: MediaFilterMode,
        limit: Int
    ) async -> (items: [RecentAssetItem], totalCount: Int) {
        let service = photoService
        return await Task.detached(priority: .userInitiated) {
            service.fetchAssets(inAlbumId: albumId, mediaFilter: mediaFilter, limit: limit)
        }.value
    }

    func findExportedAssetIds(for assetIds: [String], folderName: String = "最近保存") async -> Set<String> {
        guard let targetURL = destinationURL, !assetIds.isEmpty, options.incrementalSkip else {
            return []
        }
        let service = exportService
        let currentOptions = options
        return await Task.detached(priority: .utility) {
            service.findAlreadyExportedAssetIds(
                assetIds: assetIds,
                destinationRootURL: targetURL,
                options: currentOptions,
                folderName: folderName
            )
        }.value
    }

    // MARK: - Preflight Estimation

    func schedulePreflightEstimate() {
        preflightTask?.cancel()
        guard !isExporting,
              let targetURL = destinationURL,
              !selectedAlbumIds.isEmpty else {
            preflightEstimate = nil
            isEstimatingPreflight = false
            return
        }

        let orderedAlbumIds = selectedAlbums.map(\.id)
        let currentOptions = options
        let service = exportService
        isEstimatingPreflight = true

        preflightTask = Task.detached(priority: .utility) {
            try? await Task.sleep(nanoseconds: 250_000_000)
            if Task.isCancelled { return }
            let estimate = service.estimatePreflight(
                source: .albums(albumIds: orderedAlbumIds),
                destinationRootURL: targetURL,
                options: currentOptions
            )
            if Task.isCancelled { return }
            await MainActor.run {
                self.preflightEstimate = estimate
                self.isEstimatingPreflight = false
            }
        }
    }

    // MARK: - Export Entry Points

    func startAlbumExport() {
        let ids = selectedAlbums.map(\.id)
        guard !ids.isEmpty else {
            errorMessage = "请至少勾选一个相簿。"
            return
        }
        runExport(source: .albums(albumIds: ids), options: options)
    }

    func startPickedAssetsExport(assetIds: [String], folderName: String = "自选导出") {
        guard !assetIds.isEmpty else { return }
        guard destinationURL != nil else {
            errorMessage = "请先在上方选择一个目标文件夹，再自选照片或视频导出。"
            return
        }
        runExport(source: .pickedAssets(assetIds: assetIds, folderName: folderName), options: options)
    }

    func resumePendingSession() {
        guard let session = pendingSession else { return }
        guard destinationURL != nil else {
            errorMessage = "请先重新选择目标文件夹，再继续上次导出。"
            return
        }
        var resumeOptions = session.options
        // Always enable incremental skip during resume so completed items are skipped cleanly.
        resumeOptions.incrementalSkip = true
        runExport(source: session.source, options: resumeOptions)
    }

    func dismissPendingSession() {
        preferencesStore.clearPendingSession()
        pendingSession = nil
    }

    func retryFailedItems() {
        guard let summary = exportSummary, !summary.retryTargets.isEmpty else { return }
        var retryOptions = options
        retryOptions.incrementalSkip = true
        runExport(source: .retryItems(summary.retryTargets), options: retryOptions)
    }

    func resumeFromCurrentSummary() {
        guard let source = lastExportSource else { return }
        var resumeOptions = options
        resumeOptions.incrementalSkip = true
        runExport(source: source, options: resumeOptions)
    }

    func cancelExport() {
        activeControl?.requestStop(.userCancelled)
    }

    func dismissProgressSheet() {
        guard !isExporting else { return }
        showProgressSheet = false
        schedulePreflightEstimate()
    }

    // MARK: - Core Export Orchestration

    private func runExport(source: ExportSource, options runOptions: ExportOptions) {
        guard let targetURL = destinationURL else {
            errorMessage = "请先在上方选择一个目标文件夹。"
            return
        }
        guard !isExporting else { return }

        preflightTask?.cancel()
        notificationService.requestPermissionIfNeeded()

        let control = ExportControlHandle()
        activeControl = control
        lastExportSource = source
        exportSummary = nil
        exportProgress = ExportProgress()
        isExporting = true
        liveTransfer.start(.export)
        showProgressSheet = true

        let sessionId = UUID()
        let initialSession = PendingExportSession(
            id: sessionId,
            createdAt: Date(),
            updatedAt: Date(),
            destinationName: targetURL.lastPathComponent,
            source: source,
            options: runOptions,
            totalAssets: 0,
            processedAssets: 0,
            exportedFiles: 0,
            skippedFiles: 0,
            failedFiles: 0,
            pauseReason: "上次导出意外中断"
        )
        preferencesStore.savePendingSession(initialSession)
        pendingSession = initialSession

        backgroundManager.beginExportSession(
            experimentalKeepAlive: runOptions.experimentalBackgroundKeepAlive
        ) {
            control.requestStop(.backgroundExpired)
        }

        let service = exportService
        let notif = notificationService

        exportTask = Task.detached(priority: .userInitiated) {
            do {
                let summary = try await service.export(
                    source: source,
                    to: targetURL,
                    options: runOptions,
                    control: control
                ) { progress in
                    Task { @MainActor in
                        var updated = progress
                        updated.isRunningInBackground = self.isAppInBackground
                        guard self.activeControl === control else { return }
                        self.exportProgress = updated
                        self.liveTransfer.update(done: progress.processedAssets, total: progress.totalAssets,
                                                 fraction: progress.fractionCompleted, speed: progress.bytesPerSecond)

                        if var session = self.pendingSession, session.id == sessionId {
                            session.updatedAt = Date()
                            session.totalAssets = progress.totalAssets
                            session.processedAssets = progress.processedAssets
                            session.exportedFiles = progress.exportedFiles
                            session.skippedFiles = progress.skippedFiles
                            session.failedFiles = progress.failedFiles
                            self.pendingSession = session
                            self.preferencesStore.savePendingSession(session)
                        }
                    }
                }

                await MainActor.run {
                    self.backgroundManager.endExportSession()
                    self.liveTransfer.finish(summary.stopReason, done: summary.processedAssets,
                                             total: summary.totalAssets, failed: summary.failedFiles)
                    self.exportSummary = summary
                    self.isExporting = false
                    self.activeControl = nil
                    self.exportTask = nil

                    switch summary.stopReason {
                    case .completed:
                        self.preferencesStore.clearPendingSession()
                        self.pendingSession = nil
                        if self.isAppInBackground {
                            notif.notifyExportCompleted(
                                exported: summary.exportedFiles,
                                skipped: summary.skippedFiles,
                                failed: summary.failedFiles
                            )
                        }
                    case .backgroundExpired:
                        self.updateSessionPauseReason(sessionId: sessionId, summary: summary, reason: "后台时间到期，已安全暂停")
                        notif.notifyExportPausedInBackground(
                            processed: summary.processedAssets,
                            total: summary.totalAssets
                        )
                    case .outOfDiskSpace:
                        self.updateSessionPauseReason(sessionId: sessionId, summary: summary, reason: "目标空间不足，已安全暂停")
                        if self.isAppInBackground {
                            notif.notifyOutOfDiskSpace(exported: summary.exportedFiles)
                        }
                    case .userCancelled:
                        if summary.processedAssets < summary.totalAssets {
                            self.updateSessionPauseReason(sessionId: sessionId, summary: summary, reason: "上次导出已手动暂停")
                        } else {
                            self.preferencesStore.clearPendingSession()
                            self.pendingSession = nil
                        }
                    }
                }
            } catch {
                await MainActor.run {
                    self.backgroundManager.endExportSession()
                    self.liveTransfer.finish("导出失败")
                    self.isExporting = false
                    self.showProgressSheet = false
                    self.activeControl = nil
                    self.exportTask = nil
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func updateSessionPauseReason(sessionId: UUID, summary: ExportSummary, reason: String) {
        guard var session = pendingSession, session.id == sessionId else { return }
        session.updatedAt = Date()
        session.totalAssets = summary.totalAssets
        session.processedAssets = summary.processedAssets
        session.exportedFiles = summary.exportedFiles
        session.skippedFiles = summary.skippedFiles
        session.failedFiles = summary.failedFiles
        session.pauseReason = reason
        pendingSession = session
        preferencesStore.savePendingSession(session)
    }

    private func filterAlbums(_ list: [AlbumItem]) -> [AlbumItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return list }
        return list.filter { $0.title.localizedCaseInsensitiveContains(query) }
    }

    private func registerLifecycleObservers() {
        let bg = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.isAppInBackground = true
                self?.exportProgress.isRunningInBackground = true
            }
        }
        let fg = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.isAppInBackground = false
                self?.exportProgress.isRunningInBackground = false
            }
        }
        observers = [bg, fg]
    }
}
