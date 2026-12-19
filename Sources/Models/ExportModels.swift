import Foundation
import Photos

enum FolderOrganizationMode: String, Codable, CaseIterable, Identifiable {
    case byAlbum
    case byYearMonth
    case flat

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .byAlbum:
            return "按原相簿分文件夹"
        case .byYearMonth:
            return "按拍摄年月分文件夹"
        case .flat:
            return "全部平铺到目标文件夹"
        }
    }

    var shortDescription: String {
        switch self {
        case .byAlbum:
            return "每个相簿对应一个子文件夹"
        case .byYearMonth:
            return "按 YYYY-MM（如 2026-12）归类"
        case .flat:
            return "直接写入目标目录，不建子文件夹"
        }
    }
}

enum MediaFilterMode: String, Codable, CaseIterable, Identifiable {
    case all
    case photosOnly
    case videosOnly

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .all:
            return "全部"
        case .photosOnly:
            return "仅图片"
        case .videosOnly:
            return "仅视频"
        }
    }
}

enum FileDateStrategy: String, Codable, CaseIterable, Identifiable {
    case originalCreationDate
    case exportTime

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .originalCreationDate:
            return "保留原始拍摄时间"
        case .exportTime:
            return "使用导出时间（最新排最前）"
        }
    }
}

struct RecentAssetItem: Identifiable, Hashable {
    let id: String
    let isVideo: Bool
    let duration: TimeInterval
    let creationDate: Date?
}

struct ExportOptions: Codable, Equatable {
    var organizationMode: FolderOrganizationMode = .byAlbum
    var mediaFilter: MediaFilterMode = .all
    var incrementalSkip: Bool = true
    var smartMatchExistingDestination: Bool = true
    var allowNetworkAccess: Bool = true
    var includeLivePhotoVideo: Bool = false
    var preferEditedVersion: Bool = true
    var fileDateStrategy: FileDateStrategy = .originalCreationDate
    var preserveOrderWithNumberPrefix: Bool = false
    var experimentalBackgroundKeepAlive: Bool = true

    enum CodingKeys: String, CodingKey {
        case organizationMode
        case mediaFilter
        case incrementalSkip
        case smartMatchExistingDestination
        case allowNetworkAccess
        case includeLivePhotoVideo
        case preferEditedVersion
        case fileDateStrategy
        case preserveCreationDate
        case preserveOrderWithNumberPrefix
        case experimentalBackgroundKeepAlive
    }

    init(
        organizationMode: FolderOrganizationMode = .byAlbum,
        mediaFilter: MediaFilterMode = .all,
        incrementalSkip: Bool = true,
        smartMatchExistingDestination: Bool = true,
        allowNetworkAccess: Bool = true,
        includeLivePhotoVideo: Bool = false,
        preferEditedVersion: Bool = true,
        fileDateStrategy: FileDateStrategy = .originalCreationDate,
        preserveOrderWithNumberPrefix: Bool = false,
        experimentalBackgroundKeepAlive: Bool = true
    ) {
        self.organizationMode = organizationMode
        self.mediaFilter = mediaFilter
        self.incrementalSkip = incrementalSkip
        self.smartMatchExistingDestination = smartMatchExistingDestination
        self.allowNetworkAccess = allowNetworkAccess
        self.includeLivePhotoVideo = includeLivePhotoVideo
        self.preferEditedVersion = preferEditedVersion
        self.fileDateStrategy = fileDateStrategy
        self.preserveOrderWithNumberPrefix = preserveOrderWithNumberPrefix
        self.experimentalBackgroundKeepAlive = experimentalBackgroundKeepAlive
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.organizationMode = try c.decodeIfPresent(FolderOrganizationMode.self, forKey: .organizationMode) ?? .byAlbum
        self.mediaFilter = try c.decodeIfPresent(MediaFilterMode.self, forKey: .mediaFilter) ?? .all
        self.incrementalSkip = try c.decodeIfPresent(Bool.self, forKey: .incrementalSkip) ?? true
        self.smartMatchExistingDestination = try c.decodeIfPresent(Bool.self, forKey: .smartMatchExistingDestination) ?? true
        self.allowNetworkAccess = try c.decodeIfPresent(Bool.self, forKey: .allowNetworkAccess) ?? true
        self.includeLivePhotoVideo = try c.decodeIfPresent(Bool.self, forKey: .includeLivePhotoVideo) ?? false
        self.preferEditedVersion = try c.decodeIfPresent(Bool.self, forKey: .preferEditedVersion) ?? true
        if let strategy = try c.decodeIfPresent(FileDateStrategy.self, forKey: .fileDateStrategy) {
            self.fileDateStrategy = strategy
        } else if let legacyPreserve = try c.decodeIfPresent(Bool.self, forKey: .preserveCreationDate) {
            self.fileDateStrategy = legacyPreserve ? .originalCreationDate : .exportTime
        } else {
            self.fileDateStrategy = .originalCreationDate
        }
        self.preserveOrderWithNumberPrefix = try c.decodeIfPresent(Bool.self, forKey: .preserveOrderWithNumberPrefix) ?? false
        self.experimentalBackgroundKeepAlive = try c.decodeIfPresent(Bool.self, forKey: .experimentalBackgroundKeepAlive) ?? true
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(organizationMode, forKey: .organizationMode)
        try c.encode(mediaFilter, forKey: .mediaFilter)
        try c.encode(incrementalSkip, forKey: .incrementalSkip)
        try c.encode(smartMatchExistingDestination, forKey: .smartMatchExistingDestination)
        try c.encode(allowNetworkAccess, forKey: .allowNetworkAccess)
        try c.encode(includeLivePhotoVideo, forKey: .includeLivePhotoVideo)
        try c.encode(preferEditedVersion, forKey: .preferEditedVersion)
        try c.encode(fileDateStrategy, forKey: .fileDateStrategy)
        try c.encode(preserveOrderWithNumberPrefix, forKey: .preserveOrderWithNumberPrefix)
        try c.encode(experimentalBackgroundKeepAlive, forKey: .experimentalBackgroundKeepAlive)
    }
}

struct RetryExportTarget: Codable, Equatable, Hashable {
    let albumId: String
    let albumName: String
    let assetId: String
}

enum ExportSource: Codable, Equatable {
    case albums(albumIds: [String])
    case pickedAssets(assetIds: [String], folderName: String)
    case retryItems([RetryExportTarget])

    var descriptionText: String {
        switch self {
        case .albums(let ids):
            return "\(ids.count) 个相簿"
        case .pickedAssets(let ids, let folderName):
            return "\(folderName)（\(ids.count) 项）"
        case .retryItems(let targets):
            return "重试 \(targets.count) 个失败项"
        }
    }
}

enum ExportStopReason: String, Codable, Equatable {
    case completed
    case userCancelled
    case backgroundExpired
    case outOfDiskSpace
}

struct ExportProgress: Equatable {
    var totalAssets: Int = 0
    var processedAssets: Int = 0
    var exportedFiles: Int = 0
    var skippedFiles: Int = 0
    var failedFiles: Int = 0
    var totalBytesWritten: Int64 = 0
    var currentAlbumName: String = ""
    var currentFileName: String = ""
    var currentFileFraction: Double = 0
    var currentFileBytesWritten: Int64 = 0
    var currentFileExpectedBytes: Int64 = 0
    var bytesPerSecond: Double = 0
    var estimatedRemainingSeconds: TimeInterval?
    var cleanedTempFiles: Int = 0
    var isRunningInBackground: Bool = false

    var fractionCompleted: Double {
        guard totalAssets > 0 else { return 0 }
        let base = Double(processedAssets)
        let partial = processedAssets < totalAssets ? min(0.99, max(0.0, currentFileFraction)) : 0
        return min(1.0, max(0.0, (base + partial) / Double(totalAssets)))
    }
}

struct ExportFailure: Identifiable, Equatable {
    let id = UUID()
    let albumId: String
    let albumName: String
    let assetId: String
    let fileName: String
    let reason: String

    var retryTarget: RetryExportTarget {
        RetryExportTarget(albumId: albumId, albumName: albumName, assetId: assetId)
    }
}

struct ExportSummary: Equatable {
    let totalAssets: Int
    let processedAssets: Int
    let exportedFiles: Int
    let skippedFiles: Int
    let failedFiles: Int
    let totalBytesWritten: Int64
    let durationSeconds: TimeInterval
    let stopReason: ExportStopReason
    let cleanedTempFiles: Int
    let failures: [ExportFailure]

    var wasCancelled: Bool {
        stopReason == .userCancelled
    }

    var isIncomplete: Bool {
        stopReason != .completed
    }

    var retryTargets: [RetryExportTarget] {
        var seen = Set<RetryExportTarget>()
        var result: [RetryExportTarget] = []
        for failure in failures {
            let target = failure.retryTarget
            if !seen.contains(target) {
                seen.insert(target)
                result.append(target)
            }
        }
        return result
    }
}

struct ExportPreflightEstimate: Equatable {
    let totalMatchingAssets: Int
    let alreadyExportedAssets: Int
    let pendingAssets: Int
    let estimatedPendingBytes: Int64
    let availableDestinationBytes: Int64?
    let matchedByDestinationAssets: Int

    init(
        totalMatchingAssets: Int,
        alreadyExportedAssets: Int,
        pendingAssets: Int,
        estimatedPendingBytes: Int64,
        availableDestinationBytes: Int64?,
        matchedByDestinationAssets: Int = 0
    ) {
        self.totalMatchingAssets = totalMatchingAssets
        self.alreadyExportedAssets = alreadyExportedAssets
        self.pendingAssets = pendingAssets
        self.estimatedPendingBytes = estimatedPendingBytes
        self.availableDestinationBytes = availableDestinationBytes
        self.matchedByDestinationAssets = matchedByDestinationAssets
    }

    var hasLowDiskSpaceWarning: Bool {
        guard let available = availableDestinationBytes, estimatedPendingBytes > 0 else {
            return false
        }
        // Warn when available capacity is smaller than estimated bytes plus a 100 MB safety buffer.
        return available < estimatedPendingBytes + 100 * 1024 * 1024
    }
}

struct PendingExportSession: Codable, Equatable {
    let id: UUID
    let createdAt: Date
    var updatedAt: Date
    let destinationName: String
    let source: ExportSource
    let options: ExportOptions
    var totalAssets: Int
    var processedAssets: Int
    var exportedFiles: Int
    var skippedFiles: Int
    var failedFiles: Int
    var pauseReason: String

    var remainingAssets: Int {
        max(0, totalAssets - processedAssets)
    }
}
