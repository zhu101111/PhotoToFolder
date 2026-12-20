import Foundation
import SwiftUI
import UIKit

struct ImportFolderGroup: Identifiable, Equatable {
    let id: String
    let displayName: String
    let isRootFiles: Bool
    let files: [ScannedMediaFile]
    let alreadyImportedCount: Int
    let relocateCount: Int
    let conflictCount: Int
    let pendingBytes: Int64

    var photoCount: Int { files.filter { $0.isPhoto && !$0.isLivePhoto }.count }
    var livePhotoCount: Int { files.filter(\.isLivePhoto).count }
    var videoCount: Int { files.filter { $0.isVideo }.count }
    var incompatibleVideoCount: Int { files.filter { $0.isVideo && $0.needsAppleTranscode }.count }
    var otherFileCount: Int { files.filter(\.isOtherFile).count }
    var totalBytes: Int64 { files.reduce(0) { $0 + $1.fileSize } }
    var pendingCount: Int { max(0, files.count - alreadyImportedCount - relocateCount) }
    var actionableCount: Int { pendingCount + relocateCount }
}

@MainActor
final class FolderImportViewModel: ObservableObject {
    private let liveTransfer = LiveTransfer()
    @Published var sourceFolderURL: URL?
    @Published var destinationFolderURL: URL?
    @Published var searchText: String = ""
    @Published var selectedGroupIds: Set<String> = []
    @Published var options: ImportOptions = ImportOptions() {
        didSet {
            preferencesStore.saveImportOptions(options)
            if oldValue.destinationMode != options.destinationMode
                || oldValue.folderSyncLayout != options.folderSyncLayout
                || oldValue.folderConflictPolicy != options.folderConflictPolicy
                || oldValue.folderDuplicatePolicy != options.folderDuplicatePolicy
                || oldValue.mediaFilter != options.mediaFilter
                || oldValue.includeSubfolders != options.includeSubfolders
                || oldValue.includeNonMediaFiles != options.includeNonMediaFiles
                || oldValue.incrementalSkip != options.incrementalSkip
                || oldValue.smartMatchExistingDestination != options.smartMatchExistingDestination
                || oldValue.pairLivePhotos != options.pairLivePhotos {
                scheduleScan()
            }
        }
    }

    @Published var isScanning: Bool = false
    @Published var scanResult: FolderImportScanResult?

    @Published var isImporting: Bool = false
    @Published var showProgressSheet: Bool = false
    @Published var importProgress: ImportProgress = ImportProgress()
    @Published var importSummary: ImportSummary?
    @Published var errorMessage: String?

    private let importService: PhotoImportService
    private let folderSyncService: FolderSyncService
    private let sourceBookmarkStore: FolderBookmarkStore
    private let destinationBookmarkStore: FolderBookmarkStore
    private let preferencesStore: AppPreferencesStore
    private let backgroundManager: BackgroundExecutionManager
    private let notificationService: LocalNotificationService

    private var scanTask: Task<Void, Never>?
    private var importTask: Task<Void, Never>?
    private var activeControl: ExportControlHandle?
    private var lastImportFiles: [ScannedMediaFile] = []
    private var lastRunOptions: ImportOptions = ImportOptions()
    private var isAppInBackground = false
    private var observers: [NSObjectProtocol] = []

    init(
        importService: PhotoImportService = PhotoImportService(),
        folderSyncService: FolderSyncService = FolderSyncService(),
        bookmarkStore: FolderBookmarkStore = FolderBookmarkStore(
            bookmarkKey: "com.local.phototofolder.importSourceBookmark"
        ),
        destinationBookmarkStore: FolderBookmarkStore = FolderBookmarkStore(
            bookmarkKey: "com.local.phototofolder.importDestinationFolderBookmark"
        ),
        preferencesStore: AppPreferencesStore = AppPreferencesStore(),
        backgroundManager: BackgroundExecutionManager? = nil,
        notificationService: LocalNotificationService = LocalNotificationService()
    ) {
        self.importService = importService
        self.folderSyncService = folderSyncService
        self.sourceBookmarkStore = bookmarkStore
        self.destinationBookmarkStore = destinationBookmarkStore
        self.preferencesStore = preferencesStore
        self.backgroundManager = backgroundManager ?? BackgroundExecutionManager()
        self.notificationService = notificationService

        self._options = Published(initialValue: preferencesStore.loadImportOptions())

        registerLifecycleObservers()
        restoreFoldersAsync()
    }

    private func restoreFoldersAsync() {
        let srcStore = sourceBookmarkStore
        let dstStore = destinationBookmarkStore
        Task.detached(priority: .userInitiated) {
            let restoredSrc = srcStore.restoreFolderURL()
            let restoredDst = dstStore.restoreFolderURL()
            await MainActor.run { [restoredSrc, restoredDst] in
                if self.destinationFolderURL == nil, let restoredDst {
                    self.destinationFolderURL = restoredDst
                }
                if self.sourceFolderURL == nil, let restoredSrc {
                    self.sourceFolderURL = restoredSrc
                }
                if self.sourceFolderURL != nil && self.scanResult == nil && !self.isScanning {
                    self.scheduleScan()
                }
            }
        }
    }

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    var sourceDisplayName: String {
        sourceFolderURL?.lastPathComponent ?? "选择来源文件夹"
    }

    var destinationDisplayName: String {
        destinationFolderURL?.lastPathComponent ?? "选择目标文件夹"
    }

    var isFolderSyncMode: Bool {
        options.destinationMode == .destinationFolder
    }

    var alreadyImportedFileIds: Set<String> {
        guard let scan = scanResult else { return [] }
        return Set(scan.itemStatuses.compactMap { $0.value == .alreadyImported ? $0.key : nil })
    }

    var relocateFileIds: Set<String> {
        guard let scan = scanResult else { return [] }
        return Set(scan.itemStatuses.compactMap { $0.value == .relocateExisting ? $0.key : nil })
    }

    var relocateSourcesByFileId: [String: String] {
        scanResult?.relocateSourcesByFileId ?? [:]
    }

    var conflictFileIds: Set<String> {
        guard let scan = scanResult else { return [] }
        return Set(scan.itemStatuses.compactMap { $0.value == .conflictDifferentSize ? $0.key : nil })
    }

    var livePhotoCompanionsByFileId: [String: ScannedMediaFile] {
        scanResult?.livePhotoCompanionsByFileId ?? [:]
    }

    func enableLivePhotoAutoPairing() {
        var updated = options
        updated.mediaFilter = .all
        updated.pairLivePhotos = true
        options = updated
    }

    func livePhotoReminderForSelectedGroups() -> LivePhotoSelectionReminder? {
        let files = selectedFilesForImport
        guard !files.isEmpty else { return nil }
        return PhotoImportService.makeLivePhotoSelectionReminder(
            for: files,
            companionMap: livePhotoCompanionsByFileId,
            isFolderSyncMode: isFolderSyncMode
        )
    }

    func startImportResolvingLivePhotoReminder(
        _ reminder: LivePhotoSelectionReminder,
        includeCompanionsAndPair: Bool
    ) {
        let filesToRun: [ScannedMediaFile]
        if includeCompanionsAndPair {
            filesToRun = PhotoImportService.mergeWithLivePhotoCompanions(
                selectedFiles: reminder.selectedFiles,
                companionMap: livePhotoCompanionsByFileId,
                mergeIntoLivePhotos: !isFolderSyncMode
            )
        } else {
            filesToRun = reminder.selectedFiles
        }
        startImportSpecificFiles(filesToRun)
    }

    var folderGroups: [ImportFolderGroup] {
        guard let scan = scanResult, !scan.files.isEmpty else { return [] }

        var rootFiles: [ScannedMediaFile] = []
        var grouped: [String: [ScannedMediaFile]] = [:]

        for file in scan.files {
            if let sub = file.subfolderName, !sub.isEmpty {
                grouped[sub, default: []].append(file)
            } else {
                rootFiles.append(file)
            }
        }

        func makeGroup(id: String, displayName: String, isRootFiles: Bool, items: [ScannedMediaFile]) -> ImportFolderGroup {
            var already = 0
            var relocates = 0
            var conflicts = 0
            var pendingBytes: Int64 = 0
            for file in items {
                switch scan.status(for: file) {
                case .alreadyImported:
                    already += 1
                case .relocateExisting:
                    relocates += 1
                case .conflictDifferentSize:
                    conflicts += 1
                    if options.folderConflictPolicy != .skipSameName {
                        pendingBytes += file.fileSize
                    }
                case .pendingNew:
                    pendingBytes += file.fileSize
                }
            }
            return ImportFolderGroup(
                id: id,
                displayName: displayName,
                isRootFiles: isRootFiles,
                files: items,
                alreadyImportedCount: already,
                relocateCount: relocates,
                conflictCount: conflicts,
                pendingBytes: pendingBytes
            )
        }

        var result: [ImportFolderGroup] = []
        if !rootFiles.isEmpty {
            result.append(makeGroup(
                id: "__root__",
                displayName: "\(scan.rootFolderName)（根目录）",
                isRootFiles: true,
                items: rootFiles
            ))
        }

        let sortedKeys = grouped.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        for key in sortedKeys {
            if let items = grouped[key] {
                result.append(makeGroup(
                    id: "sub::\(key)",
                    displayName: key,
                    isRootFiles: false,
                    items: items
                ))
            }
        }
        return result
    }

    var filteredFolderGroups: [ImportFolderGroup] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return folderGroups }
        return folderGroups.filter { $0.displayName.localizedCaseInsensitiveContains(query) }
    }

    var selectedFilesForImport: [ScannedMediaFile] {
        let groups = folderGroups
        if groups.isEmpty { return [] }
        return groups
            .filter { selectedGroupIds.contains($0.id) }
            .flatMap(\.files)
    }

    var selectedTotalBytes: Int64 {
        selectedFilesForImport.reduce(0) { $0 + $1.fileSize }
    }

    var selectedAlreadyImportedCount: Int {
        guard let scan = scanResult else { return 0 }
        return selectedFilesForImport.reduce(0) { partial, file in
            partial + (scan.isAlreadyImported(file) ? 1 : 0)
        }
    }

    var selectedRelocateCount: Int {
        guard let scan = scanResult else { return 0 }
        return selectedFilesForImport.reduce(0) { partial, file in
            partial + (scan.isRelocateExisting(file) ? 1 : 0)
        }
    }

    var selectedPendingCount: Int {
        max(0, selectedFilesForImport.count - selectedAlreadyImportedCount - selectedRelocateCount)
    }

    var selectedPendingBytes: Int64 {
        guard let scan = scanResult else { return selectedTotalBytes }
        return selectedFilesForImport.reduce(Int64(0)) { partial, file in
            switch scan.status(for: file) {
            case .alreadyImported, .relocateExisting:
                return partial
            case .conflictDifferentSize:
                return options.folderConflictPolicy == .skipSameName ? partial : partial + file.fileSize
            case .pendingNew:
                return partial + file.fileSize
            }
        }
    }

    var canStartImport: Bool {
        guard sourceFolderURL != nil, !isImporting, !isScanning, !selectedFilesForImport.isEmpty else {
            return false
        }
        if isFolderSyncMode {
            return destinationFolderURL != nil
        }
        return true
    }

    func onAppear() {
        if sourceFolderURL != nil && scanResult == nil && !isScanning {
            scheduleScan()
        }
    }

    func handleSelectedFolder(_ url: URL) {
        do {
            if isFolderSyncMode, let dest = destinationFolderURL {
                try FolderSyncService.validateSourceAndDestination(sourceURL: url, destinationURL: dest)
            }
            try sourceBookmarkStore.saveFolderURL(url)
            sourceFolderURL = url
            selectedGroupIds.removeAll()
            scheduleScan()
        } catch {
            errorMessage = "设置来源文件夹失败：\(error.localizedDescription)"
        }
    }

    func handleSelectedDestinationFolder(_ url: URL) {
        do {
            if let src = sourceFolderURL {
                try FolderSyncService.validateSourceAndDestination(sourceURL: src, destinationURL: url)
            }
            try destinationBookmarkStore.saveFolderURL(url)
            destinationFolderURL = url
            scheduleScan()
        } catch {
            errorMessage = "设置目标文件夹失败：\(error.localizedDescription)"
        }
    }

    func refreshScan() {
        scheduleScan()
    }

    func toggleGroup(_ group: ImportFolderGroup) {
        if selectedGroupIds.contains(group.id) {
            selectedGroupIds.remove(group.id)
        } else {
            selectedGroupIds.insert(group.id)
        }
    }

    func selectAllGroups() {
        selectedGroupIds = Set(folderGroups.map(\.id))
    }

    func selectGroupsWithPendingFiles() {
        let pendingIds = Set(folderGroups.filter { $0.actionableCount > 0 }.map(\.id))
        selectedGroupIds = pendingIds
    }

    func clearGroupSelection() {
        selectedGroupIds.removeAll()
    }

    func scheduleScan() {
        scanTask?.cancel()
        guard let folderURL = sourceFolderURL, !isImporting else {
            scanResult = nil
            selectedGroupIds.removeAll()
            isScanning = false
            return
        }

        isScanning = true
        let currentOptions = options
        let destURL = destinationFolderURL
        let service = importService
        let syncService = folderSyncService

        scanTask = Task.detached(priority: .userInitiated) {
            do {
                let result: FolderImportScanResult
                switch currentOptions.destinationMode {
                case .photoLibrary:
                    result = try await service.scanFolder(folderURL, options: currentOptions)
                case .destinationFolder:
                    let rawResult = try syncService.scanForFolderSync(
                        sourceURL: folderURL,
                        destinationURL: destURL,
                        options: currentOptions
                    )
                    result = await syncService.annotateIncompatibleVideos(
                        in: rawResult,
                        sourceURL: folderURL
                    )
                }
                if Task.isCancelled { return }
                await MainActor.run { [result] in
                    self.scanResult = result
                    let allGroupIds = Set(self.folderGroups.map(\.id))
                    let preserved = self.selectedGroupIds.intersection(allGroupIds)
                    self.selectedGroupIds = preserved.isEmpty ? allGroupIds : preserved
                    self.isScanning = false
                }
            } catch {
                if Task.isCancelled { return }
                let msg = error.localizedDescription
                await MainActor.run { [msg] in
                    self.scanResult = nil
                    self.selectedGroupIds.removeAll()
                    self.isScanning = false
                    self.errorMessage = msg
                }
            }
        }
    }

    func startImport() {
        let files = selectedFilesForImport
        guard !files.isEmpty else {
            errorMessage = "请至少勾选一个包含文件的文件夹。"
            return
        }
        runImport(files: files, runOptions: options)
    }

    func startImportSpecificFiles(_ files: [ScannedMediaFile]) {
        guard !files.isEmpty else { return }
        runImport(files: files, runOptions: options)
    }

    func retryFailedItems() {
        guard let summary = importSummary, !summary.failures.isEmpty else { return }
        let retryFiles = summary.failures.map(\.file)
        var retryOptions = lastRunOptions
        retryOptions.incrementalSkip = true
        runImport(files: retryFiles, runOptions: retryOptions, continuingBatch: summary.batchID)
    }

    func resumeLastImport() {
        guard !lastImportFiles.isEmpty else { return }
        var resumeOptions = lastRunOptions
        resumeOptions.incrementalSkip = true
        runImport(files: lastImportFiles, runOptions: resumeOptions, continuingBatch: importSummary?.batchID)
    }

    func cancelImport() {
        activeControl?.requestStop(.userCancelled)
    }

    func dismissProgressSheet() {
        guard !isImporting else { return }
        showProgressSheet = false
        scheduleScan()
    }

    private func runImport(files: [ScannedMediaFile], runOptions: ImportOptions, continuingBatch: UUID? = nil) {
        guard let rootURL = sourceFolderURL else {
            errorMessage = "请先选择一个来源文件夹。"
            return
        }
        let destURL = destinationFolderURL
        if runOptions.destinationMode == .destinationFolder {
            guard let destURL else {
                errorMessage = "请先选择一个目标文件夹。"
                return
            }
            do {
                try FolderSyncService.validateSourceAndDestination(sourceURL: rootURL, destinationURL: destURL)
            } catch {
                errorMessage = error.localizedDescription
                return
            }
        }
        guard !isImporting else { return }

        scanTask?.cancel()
        notificationService.requestPermissionIfNeeded()

        let control = ExportControlHandle()
        activeControl = control
        lastImportFiles = files
        lastRunOptions = runOptions
        importSummary = nil
        importProgress = ImportProgress(totalFiles: files.count)
        isImporting = true
        liveTransfer.start(runOptions.destinationMode == .photoLibrary ? .album : .folder, total: files.count)
        showProgressSheet = true

        backgroundManager.beginExportSession(
            experimentalKeepAlive: runOptions.experimentalBackgroundKeepAlive
        ) {
            control.requestStop(.backgroundExpired)
        }

        let service = importService
        let syncService = folderSyncService
        let notif = notificationService

        importTask = Task.detached(priority: .userInitiated) {
            do {
                let summary: ImportSummary
                switch runOptions.destinationMode {
                case .photoLibrary:
                    summary = try await service.importFiles(
                        files,
                        continuingBatch: continuingBatch,
                        from: rootURL,
                        options: runOptions,
                        control: control
                    ) { progress in
                        Task { @MainActor in
                            guard self.activeControl === control else { return }
                            self.importProgress = progress
                            let partial = min(0.99, max(0, progress.currentFileProgress ?? 0))
                            self.liveTransfer.update(done: progress.processedFiles, total: progress.totalFiles,
                                fraction: (Double(progress.processedFiles) + partial) / Double(max(1, progress.totalFiles)),
                                speed: progress.bytesPerSecond)
                        }
                    }
                case .destinationFolder:
                    guard let targetDestURL = destURL else {
                        throw FolderSyncError.destinationNotSelected
                    }
                    summary = try await syncService.syncFiles(
                        files,
                        from: rootURL,
                        to: targetDestURL,
                        options: runOptions,
                        control: control
                    ) { progress in
                        Task { @MainActor in
                            guard self.activeControl === control else { return }
                            self.importProgress = progress
                            let partial = min(0.99, max(0, progress.currentFileProgress ?? 0))
                            self.liveTransfer.update(done: progress.processedFiles, total: progress.totalFiles,
                                fraction: (Double(progress.processedFiles) + partial) / Double(max(1, progress.totalFiles)),
                                speed: progress.bytesPerSecond)
                        }
                    }
                }

                await MainActor.run { [summary, runOptions] in
                    self.backgroundManager.endExportSession()
                    self.liveTransfer.finish(summary.stopReason, done: summary.processedFiles,
                                             total: summary.totalFiles, failed: summary.failedFiles)
                    self.importSummary = summary
                    self.isImporting = false
                    self.activeControl = nil
                    self.importTask = nil

                    let isFolderSync = (runOptions.destinationMode == .destinationFolder)
                    switch summary.stopReason {
                    case .completed:
                        if self.isAppInBackground {
                            if isFolderSync {
                                notif.notifyFolderSyncCompleted(
                                    copied: summary.importedFiles,
                                    relocated: summary.relocatedFiles,
                                    skipped: summary.skippedFiles,
                                    failed: summary.failedFiles
                                )
                            } else {
                                notif.notifyImportCompleted(
                                    imported: summary.importedFiles,
                                    skipped: summary.skippedFiles,
                                    failed: summary.failedFiles
                                )
                            }
                        }
                    case .backgroundExpired:
                        if isFolderSync {
                            notif.notifyFolderSyncPausedInBackground(
                                processed: summary.processedFiles,
                                total: summary.totalFiles
                            )
                        } else {
                            notif.notifyImportPausedInBackground(
                                processed: summary.processedFiles,
                                total: summary.totalFiles
                            )
                        }
                    case .outOfDiskSpace:
                        if self.isAppInBackground {
                            notif.notifyOutOfDiskSpace(exported: summary.importedFiles)
                        }
                    case .userCancelled:
                        break
                    }
                }
            } catch {
                let msg = error.localizedDescription
                await MainActor.run { [msg] in
                    self.backgroundManager.endExportSession()
                    self.liveTransfer.finish("任务失败")
                    self.isImporting = false
                    self.showProgressSheet = false
                    self.activeControl = nil
                    self.importTask = nil
                    self.errorMessage = msg
                }
            }
        }
    }

    private func registerLifecycleObservers() {
        let bg = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.isAppInBackground = true
            }
        }
        let fg = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.isAppInBackground = false
            }
        }
        observers = [bg, fg]
    }
}
