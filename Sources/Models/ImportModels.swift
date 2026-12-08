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
            return "无损导入到苹果相册，自动跳过相册里已有的旧文件"
        case .destinationFolder:
            return "增量复制到另一文件夹（U 盘 / 本机 / iCloud），自动跳过已有文件不覆盖"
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
            return "全部平铺到目标目录"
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
            return "保留两者（自动编号重命名）"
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
            return "原地移动归位（同步整理，秒级不重复）"
        case .skipDuplicate:
            return "仅跳过不复制（保留原位置不动）"
        case .copyToNewPath:
            return "在新位置另存一份（保留目标原文件）"
        }
    }

    var shortDescription: String {
        switch self {
        case .relocateInPlace:
            return "若目标中存在游离的相同文件（含整理时改名），核验精确大小与头/中/尾内容哈希后直接同盘移入新子目录，不重拷、不留重复，且绝不删除未匹配文件。"
        case .skipDuplicate:
            return "跨子目录按文件名与精确大小识别已有旧文件并跳过，不改动目标现有目录结构。"
        case .copyToNewPath:
            return "仅当目标完全相同路径已有同大小文件时跳过，其他位置存在相同文件时仍照常复制到新目录。"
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
            return "按文件夹名自动建相簿"
        case .singleCustomAlbum:
            return "全部导入到指定相簿"
        case .recentsOnly:
            return "仅导入到最近项目（不建相簿）"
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
        relocateSourcesByFileId: [String: String] = [:]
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
            relocateSourcesByFileId: relocateSourcesByFileId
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
