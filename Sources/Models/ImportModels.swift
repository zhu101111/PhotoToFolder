import Foundation

enum ImportDestinationMode: String, Codable, CaseIterable, Identifiable {
    case photoLibrary
    case destinationFolder

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .photoLibrary:
            return "苹果相册"
        case .destinationFolder:
            return "另一文件夹"
        }
    }

    var shortDescription: String {
        switch self {
        case .photoLibrary:
            return "复制照片和视频到系统相册，保留来源文件。"
        case .destinationFolder:
            return "复制到本机、iCloud 云盘或 U 盘，保留来源文件。"
        }
    }
}

enum FolderSyncLayoutMode: String, Codable, CaseIterable, Identifiable {
    case preserveSubfolders
    case flatToRoot

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .preserveSubfolders:
            return "保持原文件夹结构"
        case .flatToRoot:
            return "放在同一文件夹"
        }
    }

    var shortDescription: String {
        switch self {
        case .preserveSubfolders:
            return "按来源子目录层次原样复制到目标位置"
        case .flatToRoot:
            return "忽略子文件夹，直接将新增文件复制到目标根目录"
        }
    }
}

enum FolderConflictPolicy: String, Codable, CaseIterable, Identifiable {
    case keepBothRename
    case skipSameName
    case overwriteExisting

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .keepBothRename:
            return "自动改名，保留两份"
        case .skipSameName:
            return "跳过同名文件"
        case .overwriteExisting:
            return "覆盖旧文件"
        }
    }
}

enum FolderDuplicateMatchPolicy: String, Codable, CaseIterable, Identifiable {
    case relocateInPlace
    case skipDuplicate
    case copyToNewPath

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .relocateInPlace:
            return "移动目标中的已有文件"
        case .skipDuplicate:
            return "跳过已有文件"
        case .copyToNewPath:
            return "在新位置再复制一份"
        }
    }

    var shortDescription: String {
        switch self {
        case .relocateInPlace:
            return "核对文件内容后，将目标文件夹里的匹配文件移到新位置。原位置不再保留。"
        case .skipDuplicate:
            return "目标文件夹里有同名、同大小的文件时跳过，保留原位置。"
        case .copyToNewPath:
            return "只跳过同一路径下同大小的文件。其他位置的副本会保留。"
        }
    }
}

enum ImportItemSyncStatus: String, Codable, Equatable {
    case pendingNew
    case relocateExisting
    case alreadyImported
    case conflictDifferentSize
}

enum ImportAlbumMode: String, Codable, CaseIterable, Identifiable {
    case bySubfolder
    case singleCustomAlbum
    case recentsOnly

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .bySubfolder:
            return "按文件夹分相簿"
        case .singleCustomAlbum:
            return "放进同一相簿"
        case .recentsOnly:
            return "仅存入图库"
        }
    }

    var shortDescription: String {
        switch self {
        case .bySubfolder:
            return "每个子文件夹自动对应同名相簿，已有相簿自动复用"
        case .singleCustomAlbum:
            return "所有照片和视频汇总到同一个相簿"
        case .recentsOnly:
            return "直接写入图库，不额外创建相簿"
        }
    }
}

struct ImportOptions: Codable, Equatable {
    var destinationMode: ImportDestinationMode = .photoLibrary
    var albumMode: ImportAlbumMode = .bySubfolder
    var customAlbumName: String = ""
    var folderSyncLayout: FolderSyncLayoutMode = .preserveSubfolders
    var folderConflictPolicy: FolderConflictPolicy = .keepBothRename
    var folderDuplicatePolicy: FolderDuplicateMatchPolicy = .relocateInPlace
    var mediaFilter: MediaFilterMode = .all
    var includeSubfolders: Bool = true
    var includeNonMediaFiles: Bool = false
    var incrementalSkip: Bool = true
    var smartMatchExistingDestination: Bool = true
    var pairLivePhotos: Bool = true
    var recognizeFilenameDate: Bool = true
    var useModificationDateFallback: Bool = false
    var transcodeIncompatibleVideosToMP4: Bool = false
    var experimentalBackgroundKeepAlive: Bool = true

    init(
        destinationMode: ImportDestinationMode = .photoLibrary,
        albumMode: ImportAlbumMode = .bySubfolder,
        customAlbumName: String = "",
        folderSyncLayout: FolderSyncLayoutMode = .preserveSubfolders,
        folderConflictPolicy: FolderConflictPolicy = .keepBothRename,
        folderDuplicatePolicy: FolderDuplicateMatchPolicy = .relocateInPlace,
        mediaFilter: MediaFilterMode = .all,
        includeSubfolders: Bool = true,
        includeNonMediaFiles: Bool = false,
        incrementalSkip: Bool = true,
        smartMatchExistingDestination: Bool = true,
        pairLivePhotos: Bool = true,
        recognizeFilenameDate: Bool = true,
        useModificationDateFallback: Bool = false,
        transcodeIncompatibleVideosToMP4: Bool = false,
        experimentalBackgroundKeepAlive: Bool = true
    ) {
        self.destinationMode = destinationMode
        self.albumMode = albumMode
        self.customAlbumName = customAlbumName
        self.folderSyncLayout = folderSyncLayout
        self.folderConflictPolicy = folderConflictPolicy
        self.folderDuplicatePolicy = folderDuplicatePolicy
        self.mediaFilter = mediaFilter
        self.includeSubfolders = includeSubfolders
        self.includeNonMediaFiles = includeNonMediaFiles
        self.incrementalSkip = incrementalSkip
        self.smartMatchExistingDestination = smartMatchExistingDestination
        self.pairLivePhotos = pairLivePhotos
        self.recognizeFilenameDate = recognizeFilenameDate
        self.useModificationDateFallback = useModificationDateFallback
        self.transcodeIncompatibleVideosToMP4 = transcodeIncompatibleVideosToMP4
        self.experimentalBackgroundKeepAlive = experimentalBackgroundKeepAlive
    }

    enum CodingKeys: String, CodingKey {
        case destinationMode
        case albumMode
        case customAlbumName
        case folderSyncLayout
        case folderConflictPolicy
        case folderDuplicatePolicy
        case mediaFilter
        case includeSubfolders
        case includeNonMediaFiles
        case incrementalSkip
        case smartMatchExistingDestination
        case pairLivePhotos
        case recognizeFilenameDate
        case useModificationDateFallback
        case transcodeIncompatibleVideosToMP4
        case experimentalBackgroundKeepAlive
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.destinationMode = try c.decodeIfPresent(ImportDestinationMode.self, forKey: .destinationMode) ?? .photoLibrary
        self.albumMode = try c.decodeIfPresent(ImportAlbumMode.self, forKey: .albumMode) ?? .bySubfolder
        self.customAlbumName = try c.decodeIfPresent(String.self, forKey: .customAlbumName) ?? ""
        self.folderSyncLayout = try c.decodeIfPresent(FolderSyncLayoutMode.self, forKey: .folderSyncLayout) ?? .preserveSubfolders
        self.folderConflictPolicy = try c.decodeIfPresent(FolderConflictPolicy.self, forKey: .folderConflictPolicy) ?? .keepBothRename
        let smartMatch = try c.decodeIfPresent(Bool.self, forKey: .smartMatchExistingDestination) ?? true
        self.smartMatchExistingDestination = smartMatch
        self.folderDuplicatePolicy = try c.decodeIfPresent(FolderDuplicateMatchPolicy.self, forKey: .folderDuplicatePolicy)
            ?? (smartMatch ? .relocateInPlace : .copyToNewPath)
        self.mediaFilter = try c.decodeIfPresent(MediaFilterMode.self, forKey: .mediaFilter) ?? .all
        self.includeSubfolders = try c.decodeIfPresent(Bool.self, forKey: .includeSubfolders) ?? true
        self.includeNonMediaFiles = try c.decodeIfPresent(Bool.self, forKey: .includeNonMediaFiles) ?? false
        self.incrementalSkip = try c.decodeIfPresent(Bool.self, forKey: .incrementalSkip) ?? true
        self.pairLivePhotos = try c.decodeIfPresent(Bool.self, forKey: .pairLivePhotos) ?? true
        self.recognizeFilenameDate = try c.decodeIfPresent(Bool.self, forKey: .recognizeFilenameDate) ?? true
        self.useModificationDateFallback = try c.decodeIfPresent(Bool.self, forKey: .useModificationDateFallback) ?? false
        self.transcodeIncompatibleVideosToMP4 = try c.decodeIfPresent(Bool.self, forKey: .transcodeIncompatibleVideosToMP4) ?? false
        self.experimentalBackgroundKeepAlive = try c.decodeIfPresent(Bool.self, forKey: .experimentalBackgroundKeepAlive) ?? true
    }
}

struct ScannedMediaFile: Identifiable, Equatable {
    var id: String { relativePath }
    let fileURL: URL
    let relativePath: String
    let subfolderName: String?
    let isVideo: Bool
    let isOtherFile: Bool
    let fileSize: Int64
    let modificationDate: Date?
    let pairedVideoURL: URL?
    let pairedStillFileSize: Int64?
    let needsAppleTranscode: Bool

    init(
        fileURL: URL,
        relativePath: String,
        subfolderName: String?,
        isVideo: Bool,
        fileSize: Int64,
        modificationDate: Date?,
        pairedVideoURL: URL? = nil,
        isOtherFile: Bool = false,
        pairedStillFileSize: Int64? = nil,
        needsAppleTranscode: Bool = false
    ) {
        self.fileURL = fileURL
        self.relativePath = relativePath
        self.subfolderName = subfolderName
        self.isVideo = isVideo
        self.isOtherFile = isOtherFile
        self.fileSize = fileSize
        self.modificationDate = modificationDate
        self.pairedVideoURL = pairedVideoURL
        self.pairedStillFileSize = pairedStillFileSize
        self.needsAppleTranscode = needsAppleTranscode
    }

    func withNeedsAppleTranscode(_ value: Bool) -> ScannedMediaFile {
        ScannedMediaFile(
            fileURL: fileURL,
            relativePath: relativePath,
            subfolderName: subfolderName,
            isVideo: isVideo,
            fileSize: fileSize,
            modificationDate: modificationDate,
            pairedVideoURL: pairedVideoURL,
            isOtherFile: isOtherFile,
            pairedStillFileSize: pairedStillFileSize,
            needsAppleTranscode: value
        )
    }

    var isPhoto: Bool {
        !isVideo && !isOtherFile
    }

    var isLivePhoto: Bool {
        isPhoto && pairedVideoURL != nil
    }
}

struct LivePhotoCompanionHint: Equatable {
    let selectedFile: ScannedMediaFile
    let companionFile: ScannedMediaFile

    var stillFile: ScannedMediaFile {
        selectedFile.isVideo ? companionFile : selectedFile
    }

    var videoFile: ScannedMediaFile {
        selectedFile.isVideo ? selectedFile : companionFile
    }
}

struct LivePhotoSelectionReminder: Identifiable, Equatable {
    let id = UUID()
    let selectedFiles: [ScannedMediaFile]
    let missingCompanions: [LivePhotoCompanionHint]
    let unpairedCompletePairCount: Int
    let isFolderSyncMode: Bool

    var affectedPairCount: Int {
        missingCompanions.count + unpairedCompletePairCount
    }

    var title: String {
        if !missingCompanions.isEmpty {
            return "检测到 \(affectedPairCount) 组可合成实况的文件"
        }
        return "所选文件中有 \(unpairedCompletePairCount) 组可合成实况"
    }

    var primaryButtonTitle: String {
        if isFolderSyncMode {
            return "连同配对文件一起复制"
        }
        if !missingCompanions.isEmpty {
            return "补齐配对并合成为实况"
        }
        return "合成为实况照片导入"
    }

    var secondaryButtonTitle: String {
        let verb = isFolderSyncMode ? "复制" : "导入"
        return selectedFiles.count == 1 ? "仅\(verb)这 1 个文件" : "仅\(verb)当前所选"
    }

    var message: String {
        var lines: [String] = []
        if !missingCompanions.isEmpty {
            let previewItems = missingCompanions.prefix(3).map { hint -> String in
                let selectedName = hint.selectedFile.fileURL.lastPathComponent
                let companionName = hint.companionFile.fileURL.lastPathComponent
                let companionKind = hint.companionFile.isVideo ? "配对短片" : "配对照片"
                return "·「\(selectedName)」同目录有\(companionKind)「\(companionName)」"
            }
            lines.append(contentsOf: previewItems)
            if missingCompanions.count > 3 {
                lines.append("· 以及另外 \(missingCompanions.count - 3) 组同名配对文件")
            }
            if isFolderSyncMode {
                lines.append("只复制其中一个会拆散实况配对，建议将同名照片与短片一起复制。")
            } else {
                lines.append("只导入其中一个会变成普通照片或视频；补齐配对后将合成为实况照片导入相册。")
            }
        } else if unpairedCompletePairCount > 0 {
            lines.append("已同时选中同名照片与短片，但当前未开启自动合成实况。合并导入后可在苹果相册中保留实况效果。")
        }
        return lines.joined(separator: "\n")
    }
}

struct FolderImportScanResult: Equatable {
    let rootFolderName: String
    let files: [ScannedMediaFile]
    let photoCount: Int
    let videoCount: Int
    let otherFileCount: Int
    let totalBytes: Int64
    let subfolderNames: [String]
    let alreadyImportedCount: Int
    let relocateCount: Int
    let matchedByDestinationCount: Int
    let conflictCount: Int
    let pendingBytes: Int64
    let itemStatuses: [String: ImportItemSyncStatus]
    let relocateSourcesByFileId: [String: String]
    let livePhotoCompanionsByFileId: [String: ScannedMediaFile]

    init(
        rootFolderName: String,
        files: [ScannedMediaFile],
        photoCount: Int,
        videoCount: Int,
        totalBytes: Int64,
        subfolderNames: [String],
        alreadyImportedCount: Int,
        relocateCount: Int = 0,
        otherFileCount: Int = 0,
        matchedByDestinationCount: Int = 0,
        conflictCount: Int = 0,
        pendingBytes: Int64? = nil,
        itemStatuses: [String: ImportItemSyncStatus] = [:],
        relocateSourcesByFileId: [String: String] = [:],
        livePhotoCompanionsByFileId: [String: ScannedMediaFile] = [:]
    ) {
        self.rootFolderName = rootFolderName
        self.files = files
        self.photoCount = photoCount
        self.videoCount = videoCount
        self.otherFileCount = otherFileCount
        self.totalBytes = totalBytes
        self.subfolderNames = subfolderNames
        self.alreadyImportedCount = alreadyImportedCount
        self.relocateCount = relocateCount
        self.matchedByDestinationCount = matchedByDestinationCount
        self.conflictCount = conflictCount
        self.itemStatuses = itemStatuses
        self.relocateSourcesByFileId = relocateSourcesByFileId
        self.livePhotoCompanionsByFileId = livePhotoCompanionsByFileId
        if let pendingBytes {
            self.pendingBytes = pendingBytes
        } else {
            self.pendingBytes = files.reduce(Int64(0)) { partial, file in
                let st = itemStatuses[file.id] ?? .pendingNew
                return (st == .alreadyImported || st == .relocateExisting) ? partial : partial + file.fileSize
            }
        }
    }

    var totalCount: Int { files.count }
    var livePhotoCount: Int { files.filter(\.isLivePhoto).count }
    var unpairedLivePhotoPairCount: Int {
        guard !livePhotoCompanionsByFileId.isEmpty else { return 0 }
        let stems = Set(livePhotoCompanionsByFileId.keys.map { ($0 as NSString).deletingPathExtension.lowercased() })
        return stems.count
    }
    var incompatibleVideoCount: Int { files.filter { $0.isVideo && $0.needsAppleTranscode }.count }
    var pendingCount: Int { max(0, files.count - alreadyImportedCount - relocateCount) }
    var actionableCount: Int { pendingCount + relocateCount }

    func withAnnotatedFiles(_ updatedFiles: [ScannedMediaFile]) -> FolderImportScanResult {
        FolderImportScanResult(
            rootFolderName: rootFolderName,
            files: updatedFiles,
            photoCount: photoCount,
            videoCount: videoCount,
            totalBytes: totalBytes,
            subfolderNames: subfolderNames,
            alreadyImportedCount: alreadyImportedCount,
            relocateCount: relocateCount,
            otherFileCount: otherFileCount,
            matchedByDestinationCount: matchedByDestinationCount,
            conflictCount: conflictCount,
            pendingBytes: pendingBytes,
            itemStatuses: itemStatuses,
            relocateSourcesByFileId: relocateSourcesByFileId,
            livePhotoCompanionsByFileId: livePhotoCompanionsByFileId
        )
    }

    func status(for file: ScannedMediaFile) -> ImportItemSyncStatus {
        itemStatuses[file.id] ?? .pendingNew
    }

    func isAlreadyImported(_ file: ScannedMediaFile) -> Bool {
        status(for: file) == .alreadyImported
    }

    func isRelocateExisting(_ file: ScannedMediaFile) -> Bool {
        status(for: file) == .relocateExisting
    }
}

struct ImportProgress: Equatable {
    var totalFiles: Int = 0
    var processedFiles: Int = 0
    var importedFiles: Int = 0
    var relocatedFiles: Int = 0
    var skippedFiles: Int = 0
    var failedFiles: Int = 0
    var totalBytesImported: Int64 = 0
    var currentAlbumName: String = ""
    var currentFileName: String = ""
    var currentOperationDetail: String?
    var currentFileProgress: Double?
    var bytesPerSecond: Double = 0
    var estimatedRemainingSeconds: TimeInterval?

    var fractionCompleted: Double {
        guard totalFiles > 0 else { return 0 }
        return min(1.0, max(0.0, Double(processedFiles) / Double(totalFiles)))
    }
}

struct ImportFailure: Identifiable, Equatable {
    let id = UUID()
    let file: ScannedMediaFile
    let targetAlbumName: String?
    let reason: String
}

struct ImportSummary: Equatable {
    var batchID: UUID? = nil
    var historyIncomplete = false
    var filenameDateCount = 0
    let totalFiles: Int
    let processedFiles: Int
    let importedFiles: Int
    let relocatedFiles: Int
    let skippedFiles: Int
    let failedFiles: Int
    let totalBytesImported: Int64
    let durationSeconds: TimeInterval
    let stopReason: ExportStopReason
    let failures: [ImportFailure]

    init(
        totalFiles: Int,
        processedFiles: Int,
        importedFiles: Int,
        relocatedFiles: Int = 0,
        skippedFiles: Int,
        failedFiles: Int,
        totalBytesImported: Int64,
        durationSeconds: TimeInterval,
        stopReason: ExportStopReason,
        failures: [ImportFailure]
    ) {
        self.totalFiles = totalFiles
        self.processedFiles = processedFiles
        self.importedFiles = importedFiles
        self.relocatedFiles = relocatedFiles
        self.skippedFiles = skippedFiles
        self.failedFiles = failedFiles
        self.totalBytesImported = totalBytesImported
        self.durationSeconds = durationSeconds
        self.stopReason = stopReason
        self.failures = failures
    }

    var isIncomplete: Bool {
        stopReason != .completed
    }
}
