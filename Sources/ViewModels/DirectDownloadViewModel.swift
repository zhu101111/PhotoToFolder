import Foundation
import SwiftUI
import UIKit

@MainActor
final class DirectDownloadViewModel: ObservableObject {
    private let liveTransfer = LiveTransfer()
    @Published var inputText: String = ""
    @Published var destinationFolderURL: URL?
    @Published var options: DownloadOptions = DownloadOptions() {
        didSet {
            preferencesStore.saveDownloadOptions(options)
            if oldValue.clampedMaxConcurrentDownloads != options.clampedMaxConcurrentDownloads, isDownloading {
                pumpQueue()
            }
            if oldValue.experimentalBackgroundKeepAlive != options.experimentalBackgroundKeepAlive, isBackgroundSessionActive {
                backgroundManager.updateKeepAlive(options.experimentalBackgroundKeepAlive)
            }
        }
    }

    @Published var tasks: [DownloadTaskItem] = []
    @Published var historyRecords: [DownloadHistoryRecord] = []
    @Published var isDownloading: Bool = false
    @Published var activeDownloadCount: Int = 0
    @Published var queuedDownloadCount: Int = 0
    @Published var isResolvingXPosts: Bool = false
    @Published private(set) var extraction: ExtractionProgress?
    @Published var extractionFailure: String?
    @Published private(set) var missedPosts = 0
    private var extractionTask: Task<Void, Never>?
    @Published var isCheckingDuplicates: Bool = false
    @Published var pendingDuplicatePrompt: PendingDownloadDuplicatePrompt?
    @Published var previewLinks: [XResolvedMediaItem] = []
    private var previewRemainder = ""
    @Published var resolvedXPosts: [XResolvedPost] = []
    @Published var showXPreviewSheet: Bool = false {
        didSet {
            if oldValue && !showXPreviewSheet { cancelExtraction() }
        }
    }
    @Published private(set) var remainingLinks = 0
    @Published private(set) var checkingMotion = Set<String>()
    private var previewID: UUID?
    private var pendingURLs = ArraySlice<URL>()
    private var failedURLs: [URL] = []
    private var firstPreviewError: String?
    private var motionQueue: [DouyinPostResolver.Preview] = []
    private var motionTask: Task<Void, Never>?
    private var previewCache = DouyinPreviewCache()
    private var previewStarted = Date()
    private var previewInput = ""
    // Injectable for offline tests of first paint and cancellation.
    var previewLoader: ((URL) async throws -> DouyinPostResolver.Preview)?
    var motionLoader: ((DouyinPostResolver.Preview) async throws -> XResolvedPost)?
    @Published var browserLaunchRequest: WebBrowserLaunchRequest?
    @Published var errorMessage: String?

    private let downloadService: DirectMediaDownloadService
    private let xResolver: XPostResolver
    private let xhsResolver: XiaohongshuPostResolver
    private let douyinResolver: DouyinPostResolver
    private let downloadBookmarkStore: FolderBookmarkStore
    private let fallbackExportBookmarkStore: FolderBookmarkStore
    private let preferencesStore: AppPreferencesStore
    private let historyStore: DownloadHistoryStore
    private let backgroundManager: BackgroundExecutionManager
    private let notificationService: LocalNotificationService

    private var scheduler = DownloadQueueScheduler()
    private var activeControls: [UUID: DownloadControlHandle] = [:]
    private var activeWorkerTasks: [UUID: Task<Void, Never>] = [:]
    private var isBackgroundSessionActive = false
    private var cancelledCount = 0
    private var taskRates: [UUID: (fraction: Double, speed: Double)] = [:]
    private var batchSucceededCount = 0
    private var batchFailedCount = 0
    private var batchLatestFileName: String?
    private var batchLatestDestination: String?
    private var isAppInBackground = false
    private var observers: [NSObjectProtocol] = []

    init(
        downloadService: DirectMediaDownloadService = DirectMediaDownloadService(),
        xResolver: XPostResolver = XPostResolver(),
        xhsResolver: XiaohongshuPostResolver = XiaohongshuPostResolver(),
        douyinResolver: DouyinPostResolver = DouyinPostResolver(),
        downloadBookmarkStore: FolderBookmarkStore = FolderBookmarkStore(
            bookmarkKey: "com.local.phototofolder.downloadDestinationBookmark"
        ),
        fallbackExportBookmarkStore: FolderBookmarkStore = FolderBookmarkStore(),
        preferencesStore: AppPreferencesStore = AppPreferencesStore(),
        historyStore: DownloadHistoryStore = DownloadHistoryStore(),
        backgroundManager: BackgroundExecutionManager? = nil,
        notificationService: LocalNotificationService = LocalNotificationService()
    ) {
        self.downloadService = downloadService
        self.xResolver = xResolver
        self.xhsResolver = xhsResolver
        self.douyinResolver = douyinResolver
        self.downloadBookmarkStore = downloadBookmarkStore
        self.fallbackExportBookmarkStore = fallbackExportBookmarkStore
        self.preferencesStore = preferencesStore
        self.historyStore = historyStore
        self.backgroundManager = backgroundManager ?? BackgroundExecutionManager()
        self.notificationService = notificationService

        self._options = Published(initialValue: preferencesStore.loadDownloadOptions())

        registerLifecycleObservers()
        restoreInitialStateAsync()
    }

    private func restoreInitialStateAsync() {
        let primaryBookmark = downloadBookmarkStore
        let fallbackBookmark = fallbackExportBookmarkStore
        let histStore = historyStore
        Task.detached(priority: .userInitiated) {
            let restoredFolder = primaryBookmark.restoreFolderURL() ?? fallbackBookmark.restoreFolderURL()
            let loadedHistory = histStore.loadRecords()
            await MainActor.run {
                if self.destinationFolderURL == nil, let restoredFolder {
                    self.destinationFolderURL = restoredFolder
                }
                if self.historyRecords.isEmpty && !loadedHistory.isEmpty {
                    self.historyRecords = loadedHistory
                }
            }
        }
    }

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    var parsedURLs: [URL] {
        DirectLinkParser.extractURLs(from: inputText)
    }

    var parsedXPostURLs: [URL] {
        parsedURLs.filter { XPostResolver.isXPostURL($0) }
    }

    var parsedXhsNoteURLs: [URL] {
        parsedURLs.filter { XiaohongshuPostResolver.isXiaohongshuNoteURL($0) }
    }

    var parsedDouyinPostURLs: [URL] {
        parsedURLs.filter { DouyinPostResolver.isDouyinPostURL($0) }
    }

    var parsedResolvablePostURLs: [URL] {
        parsedURLs.filter {
            XPostResolver.isXPostURL($0)
                || XiaohongshuPostResolver.isXiaohongshuNoteURL($0)
                || DouyinPostResolver.isDouyinPostURL($0)
        }
    }

    var parsedBrowserRequiredURLs: [URL] {
        parsedURLs.filter {
            DirectLinkParser.requiresEmbeddedBrowser($0)
                && !XiaohongshuPostResolver.isXiaohongshuNoteURL($0)
                && !DouyinPostResolver.isDouyinPostURL($0)
        }
    }

    var parsedDirectURLs: [URL] {
        parsedURLs.filter {
            !XPostResolver.isXPostURL($0)
                && !XiaohongshuPostResolver.isXiaohongshuNoteURL($0)
                && !DouyinPostResolver.isDouyinPostURL($0)
                && !DirectLinkParser.requiresEmbeddedBrowser($0)
        }
    }

    var flaggedSuspiciousURLs: [(url: URL, reason: String, isHighConfidence: Bool)] {
        parsedURLs.compactMap { url in
            let assessment = FakeVideoLinkDetector.assessURL(url)
            if case .suspicious(let reason, let high) = assessment.verdict {
                return (url, reason, high)
            }
            return nil
        }
    }

    var isBrowserOnlyInput: Bool {
        !parsedBrowserRequiredURLs.isEmpty && parsedDirectURLs.isEmpty && parsedResolvablePostURLs.isEmpty
    }

    var needsDestinationFolder: Bool {
        options.saveTarget == .folder || options.saveTarget == .both
    }

    var destinationFolderName: String {
        destinationFolderURL?.lastPathComponent ?? "选择保存文件夹"
    }

    var canPreview: Bool {
        !isResolvingXPosts && !isCheckingDuplicates && !parsedURLs.isEmpty
    }

    func queuePosition(for item: DownloadTaskItem) -> Int? {
        scheduler.queuePosition(of: item.id)
    }

    var hasFailedTasks: Bool {
        tasks.contains { $0.status.isFailed }
    }

    var hasFinishedTasks: Bool {
        tasks.contains { $0.status.isTerminal }
    }

    var hasClearableRecords: Bool {
        !historyRecords.isEmpty || hasFinishedTasks
    }

    func pasteFromClipboard() {
        guard let text = UIPasteboard.general.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            errorMessage = "剪贴板为空，请先复制媒体直链或 X / 抖音 / 小红书链接。"
            return
        }
        let existing = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        if existing.isEmpty {
            inputText = text
        } else {
            inputText = existing + "\n" + text
        }
    }

    func clearInput() {
        inputText = ""
    }

    func handleSelectedFolder(_ url: URL) {
        do {
            try downloadBookmarkStore.saveFolderURL(url)
            destinationFolderURL = url
        } catch {
            errorMessage = "保存文件夹授权失败：\(error.localizedDescription)"
        }
    }

    // MARK: - X, Douyin & Xiaohongshu Post Preview & Selective Download

    func cancelExtraction() {
        guard previewID != nil else { return }
        previewID = nil
        pendingURLs = []
        motionQueue.removeAll()
        motionTask?.cancel()
        motionTask = nil
        checkingMotion.removeAll()
        remainingLinks = 0
        extractionTask?.cancel()
        extractionTask = nil
        extraction = nil
        isResolvingXPosts = false
    }

    func previewXPostsFromInput() {
        let postURLs = parsedResolvablePostURLs
        guard !isResolvingXPosts, !isCheckingDuplicates, !showXPreviewSheet else { return }
        previewInput = inputText
        missedPosts = 0
        extractionFailure = nil
        let links = parsedDirectURLs
        let browserLinks = parsedBrowserRequiredURLs
        if postURLs.isEmpty && links.isEmpty {
            if let url = browserLinks.first { openEmbeddedBrowser(url: url) }
            return
        }
        let safe = links.filter { !FakeVideoLinkDetector.assessURL($0).isHighConfidenceFake }
        let blocked = links.filter { !safe.contains($0) }
        previewLinks = safe.map { url in
            let image = MediaFileClassifier.classifyForFolderSync(fileURL: url) == .image
            return XResolvedMediaItem(id: "direct:" + url.absoluteString, mediaURL: url,
                thumbnailURL: image ? url : nil, isVideo: !image, width: nil, height: nil,
                durationSeconds: nil, suggestedFileName: url.lastPathComponent, qualityOptions: [])
        }
        resolvedXPosts = []
        previewRemainder = (browserLinks + blocked).map(\.absoluteString).joined(separator: "\n")
        if postURLs.isEmpty {
            if safe.isEmpty { errorMessage = "已拦截疑似虚假链接，请检查输入。" }
            else { showXPreviewSheet = true }
            return
        }

        isResolvingXPosts = true
        let progress = ExtractionProgress(total: postURLs.count)
        extraction = progress
        previewID = progress.id
        previewStarted = progress.started
        pendingURLs = postURLs[...]
        remainingLinks = postURLs.count
        failedURLs = []
        firstPreviewError = nil
        if !previewLinks.isEmpty { revealPreview() }
        extractionTask = Task { @MainActor in
            async let first: Void = self.previewWorker(progress.id)
            async let second: Void = self.previewWorker(progress.id)
            _ = await (first, second)
            guard self.previewID == progress.id, !Task.isCancelled else { return }
            self.extractionTask = nil
            self.extraction = nil
            self.isResolvingXPosts = false
            if self.resolvedXPosts.isEmpty && self.previewLinks.isEmpty {
                self.previewID = nil
                self.extractionFailure = self.firstPreviewError ?? "未能从帖子中解析出可下载的视频或图片。"
            }
        }
    }

    private func revealPreview() {
        guard !showXPreviewSheet else { return }
        extraction = nil
        showXPreviewSheet = true
        let ms = Int(Date().timeIntervalSince(previewStarted) * 1000)
        Diagnostics.record("链接首次预览 \(ms) 毫秒，剩余 \(remainingLinks) 条")
    }

    private func loadPreview(_ url: URL) async throws -> DouyinPostResolver.Preview {
        if let cached = previewCache.value(for: url) { return cached }
        if let previewLoader { return try await previewLoader(url) }
        if DouyinPostResolver.isDouyinPostURL(url) {
            return try await douyinResolver.resolvePreview(url: url)
        }
        if XPostResolver.isXPostURL(url) {
            return .init(post: try await xResolver.resolve(url: url))
        }
        return .init(post: try await xhsResolver.resolve(url: url))
    }

    private func previewWorker(_ id: UUID) async {
        while previewID == id, !Task.isCancelled, let url = pendingURLs.popFirst() {
            let start = Date()
            do {
                let seed = try await loadPreview(url)
                guard previewID == id, !Task.isCancelled else { return }
                let post = seed.post
                guard !post.mediaItems.isEmpty else { throw DouyinPostResolveError.noMediaInPost }
                if !resolvedXPosts.contains(where: { $0.id == post.id }) {
                    resolvedXPosts.append(post)
                    if post.platform == .douyin {
                        if previewCache.value(for: url) == nil { previewCache.insert(seed, for: url) }
                        if seed.needsMotionCheck {
                            checkingMotion.insert(post.id)
                            motionQueue.append(seed)
                            startMotionWorker(id)
                        }
                        let ms = Int(Date().timeIntervalSince(start) * 1000)
                        Diagnostics.record("抖音预览 \(post.mediaItems.count) 项，耗时 \(ms) 毫秒")
                    }
                }
                revealPreview()
            } catch {
                guard previewID == id, !Task.isCancelled else { return }
                failedURLs.append(url)
                missedPosts = failedURLs.count
                firstPreviewError = firstPreviewError ?? error.localizedDescription
                previewRemainder = [previewRemainder, url.absoluteString].filter { !$0.isEmpty }.joined(separator: "\n")
            }
            remainingLinks -= 1
            if let progress = extraction {
                extraction?.advance(to: progress.total - remainingLinks + 1)
            }
        }
    }

    private func startMotionWorker(_ id: UUID) {
        guard motionTask == nil else { return }
        motionTask = Task { @MainActor in
            while self.previewID == id, !Task.isCancelled, !self.motionQueue.isEmpty {
                let seed = self.motionQueue.removeFirst()
                let start = Date()
                let result: XResolvedPost?
                if let loader = self.motionLoader {
                    result = try? await loader(seed)
                } else {
                    result = try? await self.douyinResolver.enrich(seed)
                }
                guard self.previewID == id, !Task.isCancelled else { return }
                if let result, result.id == seed.post.id,
                   let index = self.resolvedXPosts.firstIndex(where: { $0.id == result.id }) {
                    self.resolvedXPosts[index] = result
                    if result.mediaItems.contains(where: { $0.isLivePhoto }) {
                        self.previewCache.insert(.init(post: result), for: seed.post.originalURL)
                    }
                    let ms = Int(Date().timeIntervalSince(start) * 1000)
                    let count = result.mediaItems.filter { $0.isLivePhoto }.count
                    Diagnostics.record("抖音实况核对 \(count) 项，耗时 \(ms) 毫秒")
                }
                self.checkingMotion.remove(seed.post.id)
            }
            if self.previewID == id { self.motionTask = nil }
        }
    }

    func downloadResolvedXMedia(_ items: [XResolvedMediaItem]) {
        guard !items.isEmpty else { return }
        if needsDestinationFolder && destinationFolderURL == nil {
            errorMessage = "请先选择一个用于保存文件的目标文件夹。"
            return
        }
        let runBatchId = UUID().uuidString
        let newTasks = items.map { media -> DownloadTaskItem in
            if media.id.hasPrefix("direct:") { return DownloadTaskItem(url: media.mediaURL, status: .queued) }
            let ownerPost = resolvedXPosts.first { post in
                post.mediaItems.contains { $0.id == media.id }
            }
            let batchKey = ownerPost.map { "\(runBatchId)::\($0.originalURL.absoluteString)" }
            let batchTitle = ownerPost.map {
                Self.makeBatchTitle(text: $0.text, author: $0.authorName, fallback: $0.platform.shortName)
            }
            return DownloadTaskItem(
                url: media.mediaURL,
                fallbackURL: media.fallbackURL,
                pairedVideoURL: media.pairedVideoURL,
                sourcePageURL: ownerPost?.originalURL,
                platform: ownerPost?.platform,
                batchKey: batchKey,
                batchTitle: batchTitle,
                preferredFileName: media.suggestedFileName,
                preferredCreationDate: ownerPost?.publishedAt,
                overrideReferer: media.overrideReferer,
                status: .queued
            )
        }
        prepareAndEnqueueTasks(newTasks, clearInputTo: remainingLinks == 0 && inputText == previewInput ? previewRemainder : nil)
    }

    // MARK: - Embedded Persistent Browser (X / Douyin / Xiaohongshu)

    func openEmbeddedBrowser(for platform: SupportedWebPlatform) {
        previewCache = DouyinPreviewCache()
        browserLaunchRequest = WebBrowserLaunchRequest(
            initialURL: platform.homeURL,
            platform: platform
        )
    }

    func openEmbeddedBrowser(url: URL, platform: SupportedWebPlatform? = nil) {
        previewCache = DouyinPreviewCache()
        browserLaunchRequest = WebBrowserLaunchRequest(
            initialURL: url,
            platform: platform ?? DirectLinkParser.detectPlatform(for: url)
        )
    }

    func openFirstPastedLinkInBrowser() {
        if let firstBrowserURL = parsedBrowserRequiredURLs.first {
            openEmbeddedBrowser(url: firstBrowserURL)
        } else if let firstDyURL = parsedDouyinPostURLs.first {
            openEmbeddedBrowser(url: firstDyURL, platform: .douyin)
        } else if let firstXhsURL = parsedXhsNoteURLs.first {
            openEmbeddedBrowser(url: firstXhsURL, platform: .xiaohongshu)
        } else if let firstXURL = parsedXPostURLs.first {
            openEmbeddedBrowser(url: firstXURL, platform: .x)
        } else if let firstAny = parsedURLs.first {
            openEmbeddedBrowser(url: firstAny)
        } else {
            openEmbeddedBrowser(for: .x)
        }
    }

    func enqueueCapturedMedia(_ items: [CapturedMediaItem], cookiesByItemId: [String: String]) {
        guard !items.isEmpty else { return }
        if needsDestinationFolder && destinationFolderURL == nil {
            errorMessage = "请先选择一个用于保存文件的目标文件夹。"
            return
        }
        let runBatchId = UUID().uuidString
        let newTasks = items.map { item in
            let batchKey = item.sourcePageURL.map { "\(runBatchId)::\($0.absoluteString)" }
            let batchTitle = Self.makeBatchTitle(
                text: item.title,
                author: item.author,
                fallback: item.platform?.shortName ?? "网页媒体"
            )
            return DownloadTaskItem(
                url: item.primaryURL,
                pairedVideoURL: item.pairedVideoURL,
                sourcePageURL: item.sourcePageURL,
                platform: item.platform,
                batchKey: batchKey,
                batchTitle: batchTitle,
                preferredFileName: item.suggestedFileName,
                preferredCreationDate: item.publishedAt,
                overrideReferer: item.referer ?? item.platform?.defaultReferer,
                overrideCookie: cookiesByItemId[item.id],
                status: .queued
            )
        }
        prepareAndEnqueueTasks(newTasks, clearInputTo: nil)
    }

    // MARK: - One-Tap Download (Auto-expands X & Xiaohongshu Posts + Direct Links)

    private func resolveAndEnqueuePosts(
        _ resolvablePostURLs: [URL],
        directURLs: [URL],
        preBlockedTasks: [DownloadTaskItem],
        clearInputTo: String?
    ) {
        isResolvingXPosts = true
        let xPostResolver = xResolver
        let xhsPostResolver = xhsResolver
        let dyPostResolver = douyinResolver
        let runBatchId = UUID().uuidString
        let directSnapshot = directURLs
        let preBlockedSnapshot = preBlockedTasks

        Task.detached(priority: .userInitiated) {
            var expandedItems: [DownloadTaskItem] = directSnapshot.map {
                DownloadTaskItem(url: $0, status: .queued)
            }
            var failedResolveItems: [DownloadTaskItem] = preBlockedSnapshot

            for postURL in resolvablePostURLs {
                do {
                    let post: XResolvedPost
                    if XPostResolver.isXPostURL(postURL) {
                        post = try await xPostResolver.resolve(url: postURL)
                    } else if DouyinPostResolver.isDouyinPostURL(postURL) {
                        post = try await dyPostResolver.resolve(url: postURL)
                    } else {
                        post = try await xhsPostResolver.resolve(url: postURL)
                    }
                    let postBatchKey = "\(runBatchId)::\(post.originalURL.absoluteString)"
                    let postBatchTitle = DirectDownloadViewModel.makeBatchTitle(
                        text: post.text,
                        author: post.authorName,
                        fallback: post.platform.shortName
                    )
                    for media in post.mediaItems {
                        expandedItems.append(DownloadTaskItem(
                            url: media.mediaURL,
                            fallbackURL: media.fallbackURL,
                            pairedVideoURL: media.pairedVideoURL,
                            sourcePageURL: post.originalURL,
                            platform: post.platform,
                            batchKey: postBatchKey,
                            batchTitle: postBatchTitle,
                            preferredFileName: media.suggestedFileName,
                            preferredCreationDate: post.publishedAt,
                            overrideReferer: media.overrideReferer,
                            status: .queued
                        ))
                    }
                } catch {
                    failedResolveItems.append(DownloadTaskItem(
                        url: postURL,
                        status: .failed(reason: error.localizedDescription)
                    ))
                }
            }

            let toQueue = expandedItems
            let failedResolved = failedResolveItems
            await MainActor.run {
                self.isResolvingXPosts = false
                if !failedResolved.isEmpty {
                    self.tasks.append(contentsOf: failedResolved)
                }
                if !toQueue.isEmpty {
                    self.prepareAndEnqueueTasks(toQueue, clearInputTo: clearInputTo)
                } else if failedResolved.count == 1, case .failed(let reason) = failedResolved[0].status {
                    self.errorMessage = reason
                }
            }
        }
    }

    func retryTask(_ item: DownloadTaskItem) {
        if XPostResolver.isXPostURL(item.url)
            || XiaohongshuPostResolver.isXiaohongshuNoteURL(item.url)
            || DouyinPostResolver.isDouyinPostURL(item.url) {
            guard !isResolvingXPosts else { return }
            tasks.removeAll { $0.id == item.id }
            resolveAndEnqueuePosts([item.url], directURLs: [], preBlockedTasks: [], clearInputTo: nil)
            return
        }
        guard let idx = tasks.firstIndex(where: { $0.id == item.id }) else { return }
        var retryItem = tasks.remove(at: idx)
        retryItem.status = .queued
        if retryItem.saveOptionsSnapshot == nil {
            retryItem.saveOptionsSnapshot = options
        }
        if retryItem.destinationFolderSnapshot == nil {
            retryItem.destinationFolderSnapshot = destinationFolderURL
        }
        insertQueuedTasksInOrder([retryItem])
        scheduler.enqueue([retryItem.id])
        pumpQueue()
    }

    func retryAllFailed() {
        var retriedItems: [DownloadTaskItem] = []
        var keptTasks: [DownloadTaskItem] = []
        for task in tasks {
            if task.status.isFailed
                && !XPostResolver.isXPostURL(task.url)
                && !XiaohongshuPostResolver.isXiaohongshuNoteURL(task.url)
                && !DouyinPostResolver.isDouyinPostURL(task.url) {
                var updated = task
                updated.status = .queued
                if updated.saveOptionsSnapshot == nil {
                    updated.saveOptionsSnapshot = options
                }
                if updated.destinationFolderSnapshot == nil {
                    updated.destinationFolderSnapshot = destinationFolderURL
                }
                retriedItems.append(updated)
            } else {
                keptTasks.append(task)
            }
        }
        guard !retriedItems.isEmpty else { return }
        tasks = keptTasks
        insertQueuedTasksInOrder(retriedItems)
        scheduler.enqueue(retriedItems.map(\.id))
        pumpQueue()
    }

    func moveQueuedTaskToFront(_ item: DownloadTaskItem) {
        guard scheduler.moveToFront(item.id) else { return }
        guard let currentIdx = tasks.firstIndex(where: { $0.id == item.id }) else { return }
        let moved = tasks.remove(at: currentIdx)
        if let firstQueuedIdx = tasks.firstIndex(where: { $0.status.isQueued }) {
            tasks.insert(moved, at: firstQueuedIdx)
        } else {
            insertQueuedTasksInOrder([moved])
        }
        syncQueueCountsAndSession()
    }

    func cancelOrRemoveTask(_ item: DownloadTaskItem) {
        if scheduler.removeQueued(item.id) {
            cancelledCount += 1
            tasks.removeAll { $0.id == item.id }
            syncQueueCountsAndSession()
            return
        }
        if let control = activeControls[item.id] {
            control.cancel()
            return
        }
        if item.status.isTerminal {
            tasks.removeAll { $0.id == item.id }
        }
    }

    func clearFinishedTasks() {
        tasks.removeAll { $0.status.isTerminal }
    }

    func clearAllRecords() {
        tasks.removeAll { $0.status.isTerminal }
        historyStore.clearAll()
        historyRecords.removeAll()
    }

    func deleteHistoryRecord(_ record: DownloadHistoryRecord) {
        historyRecords = historyStore.delete(id: record.id)
    }

    func refreshHistoryRetention() {
        historyRecords = historyStore.loadRecords()
    }

    func cancelAllDownloads() {
        let drainedPending = scheduler.clearPending()
        cancelledCount += drainedPending.count
        for pendingId in drainedPending {
            updateTaskStatus(id: pendingId, status: .cancelled)
        }
        for control in activeControls.values {
            control.cancel()
        }
        syncQueueCountsAndSession()
    }

    // MARK: - Two-Source + Active Queue Duplicate Pre-Flight Check

    private func prepareAndEnqueueTasks(_ items: [DownloadTaskItem], clearInputTo: String?) {
        let format = options.liveFormat
        let candidateTasks = items.map { $0.resolvingLiveFormat(format) }
        guard !candidateTasks.isEmpty else { return }
        if isCheckingDuplicates {
            commitAndRunTasks(candidateTasks, clearInputTo: clearInputTo)
            return
        }

        isCheckingDuplicates = true
        let historySnapshot = historyRecords
        let optionsSnapshot = options
        let folderSnapshot = destinationFolderURL
        let activeQueueSnapshot = tasks.filter { !$0.status.isTerminal }

        Task.detached(priority: .userInitiated) {
            let hits = DownloadDuplicateDetector.detectDuplicates(
                tasks: candidateTasks,
                historyRecords: historySnapshot,
                options: optionsSnapshot,
                destinationFolderURL: folderSnapshot,
                activeOrQueuedTasks: activeQueueSnapshot
            )
            await MainActor.run {
                self.isCheckingDuplicates = false
                if hits.isEmpty {
                    self.commitAndRunTasks(candidateTasks, clearInputTo: clearInputTo)
                } else {
                    self.pendingDuplicatePrompt = PendingDownloadDuplicatePrompt(
                        allCandidateTasks: candidateTasks,
                        duplicateHits: hits,
                        clearInputTo: clearInputTo
                    )
                }
            }
        }
    }

    func confirmDownloadSkippingDuplicates() {
        guard let prompt = pendingDuplicatePrompt else { return }
        pendingDuplicatePrompt = nil
        let remaining = prompt.nonDuplicateTasks
        if !remaining.isEmpty {
            commitAndRunTasks(remaining, clearInputTo: prompt.clearInputTo)
        } else if let nextInput = prompt.clearInputTo {
            inputText = nextInput
        }
    }

    func confirmDownloadIncludingDuplicates() {
        guard let prompt = pendingDuplicatePrompt else { return }
        pendingDuplicatePrompt = nil
        commitAndRunTasks(prompt.allCandidateTasks, clearInputTo: prompt.clearInputTo)
    }

    func cancelPendingDuplicateDownload() {
        pendingDuplicatePrompt = nil
    }

    private func insertQueuedTasksInOrder(_ newItems: [DownloadTaskItem]) {
        if let firstTerminalIdx = tasks.firstIndex(where: { $0.status.isTerminal }) {
            tasks.insert(contentsOf: newItems, at: firstTerminalIdx)
        } else {
            tasks.append(contentsOf: newItems)
        }
    }

    private func commitAndRunTasks(_ itemsToRun: [DownloadTaskItem], clearInputTo: String?) {
        guard !itemsToRun.isEmpty else { return }
        let capturedOptions = options
        let capturedFolder = destinationFolderURL
        let stampedItems = itemsToRun.map { item -> DownloadTaskItem in
            var copy = item
            if copy.saveOptionsSnapshot == nil {
                copy.saveOptionsSnapshot = capturedOptions
            }
            if copy.destinationFolderSnapshot == nil {
                copy.destinationFolderSnapshot = capturedFolder
            }
            copy.status = .queued
            return copy
        }
        insertQueuedTasksInOrder(stampedItems)
        if let clearInputTo {
            inputText = clearInputTo
        }
        scheduler.enqueue(stampedItems.map(\.id))
        pumpQueue()
    }

    // MARK: - Live Multi-Task Queue Runner

    private func pumpQueue() {
        let toStartIds = scheduler.dequeueNextBatch(maxConcurrent: options.clampedMaxConcurrentDownloads)
        for taskId in toStartIds {
            guard let item = tasks.first(where: { $0.id == taskId }), item.status == .queued else {
                scheduler.markFinished(taskId)
                continue
            }
            startWorker(for: item)
        }
        syncQueueCountsAndSession()
    }

    private func syncQueueCountsAndSession() {
        activeDownloadCount = scheduler.activeCount
        queuedDownloadCount = scheduler.queuedCount
        let hasWork = scheduler.hasWork
        isDownloading = hasWork
        if hasWork { publishQueueProgress() }

        if hasWork && !isBackgroundSessionActive {
            isBackgroundSessionActive = true
            liveTransfer.start(.download, total: activeDownloadCount + queuedDownloadCount)
            notificationService.requestPermissionIfNeeded()
            backgroundManager.beginExportSession(
                experimentalKeepAlive: options.experimentalBackgroundKeepAlive
            ) { [weak self] in
                Task { @MainActor in
                    self?.cancelAllDownloads()
                }
            }
        } else if !hasWork && isBackgroundSessionActive {
            isBackgroundSessionActive = false
            backgroundManager.endExportSession()
            let succeeded = batchSucceededCount
            let failed = batchFailedCount
            let status = cancelledCount > 0 ? "取消 \(cancelledCount) 项" : failed > 0 ? "失败 \(failed) 项" : "已完成"
            liveTransfer.finish(status, done: succeeded + failed, total: succeeded + failed + cancelledCount)
            cancelledCount = 0
            taskRates.removeAll()
            let latestName = batchLatestFileName
            let latestDest = batchLatestDestination
            batchSucceededCount = 0
            batchFailedCount = 0
            batchLatestFileName = nil
            batchLatestDestination = nil
            if isAppInBackground && (succeeded > 0 || failed > 0) {
                notificationService.notifyDirectDownloadCompleted(
                    succeeded: succeeded,
                    failed: failed,
                    latestFileName: latestName,
                    latestDestination: latestDest
                )
            }
        }
    }

    private func publishQueueProgress() {
        let done = batchSucceededCount + batchFailedCount
        let total = done + activeDownloadCount + queuedDownloadCount + cancelledCount
        let partial = taskRates.values.reduce(0.0) { $0 + $1.fraction }
        liveTransfer.update(done: done, total: total, fraction: (Double(done) + partial) / Double(max(1, total)),
                            speed: taskRates.values.reduce(0.0) { $0 + $1.speed })
    }

    private func startWorker(for item: DownloadTaskItem) {
        let taskId = item.id
        let control = DownloadControlHandle()
        activeControls[taskId] = control

        let runOptions = item.saveOptionsSnapshot ?? options
        let folderURL = item.destinationFolderSnapshot ?? destinationFolderURL
        let service = downloadService

        updateTaskStatus(
            id: taskId,
            status: .downloading(fraction: 0, bytesWritten: 0, expectedBytes: 0, bytesPerSecond: 0)
        )

        let worker = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                let result = try await service.downloadAndSave(
                    url: item.url,
                    fallbackURL: item.fallbackURL,
                    pairedVideoURL: item.pairedVideoURL,
                    requiresMotionVideo: item.requiresMotionVideo,
                    sourcePageURL: item.sourcePageURL,
                    platform: item.platform,
                    preferredFileName: item.preferredFileName,
                    preferredCreationDate: item.preferredCreationDate,
                    overrideReferer: item.overrideReferer,
                    overrideCookie: item.overrideCookie,
                    options: runOptions,
                    destinationFolderURL: folderURL,
                    control: control,
                    onProgress: { fraction, written, expected, speed in
                        guard !control.isCancelled else { return }
                        Task { @MainActor [weak self] in
                            guard let self, self.activeControls[taskId] === control else { return }
                            self.taskRates[taskId] = (min(0.99, max(0, fraction)), max(0, speed))
                            self.publishQueueProgress()
                            self.updateTaskStatus(
                                id: taskId,
                                status: .downloading(
                                    fraction: fraction,
                                    bytesWritten: written,
                                    expectedBytes: expected,
                                    bytesPerSecond: speed
                                )
                            )
                        }
                    },
                    onSaving: {
                        guard !control.isCancelled else { return }
                        Task { @MainActor [weak self] in
                            guard let self, self.activeControls[taskId] === control else { return }
                            self.updateTaskStatus(id: taskId, status: .saving)
                        }
                    }
                )

                let mediaEntry = DownloadHistoryMediaEntry(
                    fileName: result.fileName,
                    downloadURL: item.url,
                    pairedVideoURL: item.pairedVideoURL,
                    fileSize: result.fileSize,
                    destinationSummary: result.destinationSummary
                )
                let completedRecord = DownloadHistoryRecord(
                    fileName: result.fileName,
                    downloadURL: item.url,
                    pairedVideoURL: item.pairedVideoURL,
                    sourcePageURL: item.sourcePageURL,
                    fileSize: result.fileSize,
                    destinationSummary: result.destinationSummary,
                    downloadedAt: Date(),
                    batchKey: item.batchKey,
                    displayTitle: item.batchTitle,
                    mediaItems: [mediaEntry]
                )
                await MainActor.run {
                    self.batchSucceededCount += 1
                    self.batchLatestFileName = result.fileName
                    self.batchLatestDestination = result.destinationSummary
                    self.activeControls.removeValue(forKey: taskId)
                    self.activeWorkerTasks.removeValue(forKey: taskId)
                    self.taskRates[taskId] = nil
                    self.scheduler.markFinished(taskId)
                    self.recordCompletedDownload(completedRecord, removingTaskId: taskId)
                    self.pumpQueue()
                }
            } catch DirectDownloadError.cancelled {
                await MainActor.run {
                    self.activeControls.removeValue(forKey: taskId)
                    self.activeWorkerTasks.removeValue(forKey: taskId)
                    self.taskRates[taskId] = nil
                    self.scheduler.markFinished(taskId)
                    self.cancelledCount += 1
                    self.updateTaskStatus(id: taskId, status: .cancelled)
                    self.pumpQueue()
                }
            } catch {
                let msg = error.localizedDescription
                await MainActor.run {
                    self.batchFailedCount += 1
                    self.activeControls.removeValue(forKey: taskId)
                    self.activeWorkerTasks.removeValue(forKey: taskId)
                    self.taskRates[taskId] = nil
                    self.scheduler.markFinished(taskId)
                    self.updateTaskStatus(id: taskId, status: .failed(reason: msg))
                    self.pumpQueue()
                }
            }
        }
        activeWorkerTasks[taskId] = worker
    }

    private func updateTaskStatus(id: UUID, status: DownloadItemStatus) {
        guard let idx = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[idx].status = status
    }

    private func recordCompletedDownload(_ record: DownloadHistoryRecord, removingTaskId taskId: UUID) {
        tasks.removeAll { $0.id == taskId }
        historyRecords = historyStore.appendOrMerge(record)
    }

    nonisolated static func makeBatchTitle(text: String?, author: String?, fallback: String) -> String {
        if let raw = text {
            let firstLine = raw
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty } ?? ""
            if !firstLine.isEmpty {
                return firstLine.count > 42 ? String(firstLine.prefix(42)) + "…" : firstLine
            }
        }
        if let author = author?.trimmingCharacters(in: .whitespacesAndNewlines), !author.isEmpty {
            return author
        }
        return fallback
    }

    private func registerLifecycleObservers() {
        let bg = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.isAppInBackground = true
                self?.previewCache = DouyinPreviewCache()
            }
        }
        let fg = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.isAppInBackground = false
                self?.refreshHistoryRetention()
            }
        }
        observers = [bg, fg]
    }
}

struct DouyinPreviewCache {
    private var entries: [URL: (date: Date, seed: DouyinPostResolver.Preview)] = [:]

    mutating func insert(_ seed: DouyinPostResolver.Preview, for url: URL, now: Date = Date()) {
        guard seed.post.platform == .douyin, !seed.post.mediaItems.isEmpty else { return }
        entries[url] = (now, seed)
        if entries.count > 12, let oldest = entries.min(by: { $0.value.date < $1.value.date }) {
            entries.removeValue(forKey: oldest.key)
        }
    }

    mutating func value(for url: URL, now: Date = Date()) -> DouyinPostResolver.Preview? {
        guard let entry = entries[url] else { return nil }
        let age = now.timeIntervalSince(entry.date)
        guard age >= 0 && age < 45 else {
            entries.removeValue(forKey: url)
            return nil
        }
        return entry.seed
    }
}
