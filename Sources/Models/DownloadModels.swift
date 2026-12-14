import Foundation

enum DownloadSaveTarget: String, Codable, CaseIterable, Identifiable {
    case photosAlbum
    case folder
    case both

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .photosAlbum:
            return "保存到苹果相册"
        case .folder:
            return "保存到文件夹"
        case .both:
            return "同时保存到相册和文件夹"
        }
    }

    var shortDescription: String {
        switch self {
        case .photosAlbum:
            return "下载后直接写入苹果相册并自动归入指定相簿"
        case .folder:
            return "下载后直接存入「文件」App 或外接 U 盘指定目录"
        case .both:
            return "一份存入苹果相册，一份存入「文件」App 文件夹"
        }
    }
}

enum LiveDownloadFormat: String, Codable, Sendable {
    case livePhoto, video
}

struct DownloadOptions: Codable, Equatable {
    static let defaultMaxConcurrentDownloads = 2
    static let supportedConcurrencyRange = 1...3

    var liveFormat: LiveDownloadFormat = .livePhoto
    var saveTarget: DownloadSaveTarget = .photosAlbum
    var targetAlbumName: String = "链接下载"
    var organizeByPlatformSubfolder: Bool = false
    var customReferer: String = ""
    var customCookie: String = ""
    var experimentalBackgroundKeepAlive: Bool = true
    var maxConcurrentDownloads: Int = DownloadOptions.defaultMaxConcurrentDownloads

    var clampedMaxConcurrentDownloads: Int {
        min(Self.supportedConcurrencyRange.upperBound, max(Self.supportedConcurrencyRange.lowerBound, maxConcurrentDownloads))
    }

    init(
        saveTarget: DownloadSaveTarget = .photosAlbum,
        targetAlbumName: String = "链接下载",
        organizeByPlatformSubfolder: Bool = false,
        customReferer: String = "",
        customCookie: String = "",
        experimentalBackgroundKeepAlive: Bool = true,
        maxConcurrentDownloads: Int = DownloadOptions.defaultMaxConcurrentDownloads
    ) {
        self.saveTarget = saveTarget
        self.targetAlbumName = targetAlbumName
        self.organizeByPlatformSubfolder = organizeByPlatformSubfolder
        self.customReferer = customReferer
        self.customCookie = customCookie
        self.experimentalBackgroundKeepAlive = experimentalBackgroundKeepAlive
        self.maxConcurrentDownloads = min(
            Self.supportedConcurrencyRange.upperBound,
            max(Self.supportedConcurrencyRange.lowerBound, maxConcurrentDownloads)
        )
    }

    enum CodingKeys: String, CodingKey {
        case liveFormat
        case saveTarget
        case targetAlbumName
        case organizeByPlatformSubfolder
        case customReferer
        case customCookie
        case experimentalBackgroundKeepAlive
        case maxConcurrentDownloads
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.liveFormat = try c.decodeIfPresent(LiveDownloadFormat.self, forKey: .liveFormat) ?? .livePhoto
        self.saveTarget = try c.decodeIfPresent(DownloadSaveTarget.self, forKey: .saveTarget) ?? .photosAlbum
        self.targetAlbumName = try c.decodeIfPresent(String.self, forKey: .targetAlbumName) ?? "链接下载"
        self.organizeByPlatformSubfolder = try c.decodeIfPresent(Bool.self, forKey: .organizeByPlatformSubfolder) ?? false
        self.customReferer = try c.decodeIfPresent(String.self, forKey: .customReferer) ?? ""
        self.customCookie = try c.decodeIfPresent(String.self, forKey: .customCookie) ?? ""
        self.experimentalBackgroundKeepAlive = try c.decodeIfPresent(Bool.self, forKey: .experimentalBackgroundKeepAlive) ?? true
        let rawConcurrency = try c.decodeIfPresent(Int.self, forKey: .maxConcurrentDownloads)
            ?? Self.defaultMaxConcurrentDownloads
        self.maxConcurrentDownloads = min(
            Self.supportedConcurrencyRange.upperBound,
            max(Self.supportedConcurrencyRange.lowerBound, rawConcurrency)
        )
    }
}

enum DownloadItemStatus: Equatable {
    case queued
    case downloading(fraction: Double, bytesWritten: Int64, expectedBytes: Int64, bytesPerSecond: Double)
    case saving
    case completed(fileName: String, fileSize: Int64, destinationSummary: String)
    case cancelled
    case failed(reason: String)

    var isTerminal: Bool {
        switch self {
        case .completed, .cancelled, .failed:
            return true
        case .queued, .downloading, .saving:
            return false
        }
    }

    var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }

    var isQueued: Bool {
        if case .queued = self { return true }
        return false
    }

    var isActive: Bool {
        switch self {
        case .downloading, .saving:
            return true
        case .queued, .completed, .cancelled, .failed:
            return false
        }
    }
}

struct DownloadTaskItem: Identifiable, Equatable {
    let id: UUID
    let url: URL
    let fallbackURL: URL?
    let pairedVideoURL: URL?
    var requiresMotionVideo = false
    let sourcePageURL: URL?
    let platform: SupportedWebPlatform?
    let batchKey: String?
    let batchTitle: String?
    let preferredFileName: String?
    let preferredCreationDate: Date?
    let overrideReferer: String?
    let overrideCookie: String?
    var saveOptionsSnapshot: DownloadOptions?
    var destinationFolderSnapshot: URL?
    var status: DownloadItemStatus
    let createdAt: Date

    init(
        id: UUID = UUID(),
        url: URL,
        fallbackURL: URL? = nil,
        pairedVideoURL: URL? = nil,
        sourcePageURL: URL? = nil,
        platform: SupportedWebPlatform? = nil,
        batchKey: String? = nil,
        batchTitle: String? = nil,
        preferredFileName: String? = nil,
        preferredCreationDate: Date? = nil,
        overrideReferer: String? = nil,
        overrideCookie: String? = nil,
        saveOptionsSnapshot: DownloadOptions? = nil,
        destinationFolderSnapshot: URL? = nil,
        status: DownloadItemStatus = .queued,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.url = url
        self.fallbackURL = fallbackURL
        self.pairedVideoURL = pairedVideoURL
        self.sourcePageURL = sourcePageURL
        self.platform = platform
        self.batchKey = batchKey
        self.batchTitle = batchTitle
        self.preferredFileName = preferredFileName
        self.preferredCreationDate = preferredCreationDate
        self.overrideReferer = overrideReferer
        self.overrideCookie = overrideCookie
        self.saveOptionsSnapshot = saveOptionsSnapshot
        self.destinationFolderSnapshot = destinationFolderSnapshot
        self.status = status
        self.createdAt = createdAt
    }

    /// Resolve before duplicate checks so retries and history describe the actual output.
    func resolvingLiveFormat(_ format: LiveDownloadFormat) -> Self {
        guard format == .video, let video = pairedVideoURL else { return self }
        let ext = video.pathExtension.lowercased() == "mov" ? "mov" : "mp4"
        let stem = ((preferredFileName ?? url.lastPathComponent) as NSString).deletingPathExtension
        var result = Self(
            id: id, url: video, sourcePageURL: sourcePageURL, platform: platform,
            batchKey: batchKey, batchTitle: batchTitle,
            preferredFileName: "\(stem.isEmpty ? "Live" : stem)_video.\(ext)",
            preferredCreationDate: preferredCreationDate, overrideReferer: overrideReferer,
            overrideCookie: overrideCookie, saveOptionsSnapshot: saveOptionsSnapshot,
            destinationFolderSnapshot: destinationFolderSnapshot, status: status, createdAt: createdAt
        )
        result.requiresMotionVideo = true
        return result
    }

    var isLivePhotoTask: Bool {
        pairedVideoURL != nil
    }

    var displayHostAndName: String {
        if let preferredFileName, !preferredFileName.isEmpty {
            return isLivePhotoTask ? "[实况] \(preferredFileName)" : preferredFileName
        }
        let last = url.lastPathComponent
        if !last.isEmpty && last != "/" {
            return isLivePhotoTask ? "[实况] \(last)" : last
        }
        return url.host ?? url.absoluteString
    }
}

struct DownloadHistoryMediaEntry: Identifiable, Codable, Equatable {
    let id: UUID
    let fileName: String
    let downloadURL: URL
    let pairedVideoURL: URL?
    let fileSize: Int64
    let destinationSummary: String

    init(
        id: UUID = UUID(),
        fileName: String,
        downloadURL: URL,
        pairedVideoURL: URL? = nil,
        fileSize: Int64,
        destinationSummary: String
    ) {
        self.id = id
        self.fileName = fileName
        self.downloadURL = downloadURL
        self.pairedVideoURL = pairedVideoURL
        self.fileSize = fileSize
        self.destinationSummary = destinationSummary
    }

    var isLivePhoto: Bool {
        pairedVideoURL != nil
    }
}

struct DownloadHistoryRecord: Identifiable, Codable, Equatable {
    let id: UUID
    let fileName: String
    let downloadURL: URL
    let pairedVideoURL: URL?
    let sourcePageURL: URL?
    let fileSize: Int64
    let destinationSummary: String
    let downloadedAt: Date
    let batchKey: String?
    let displayTitle: String?
    let mediaItems: [DownloadHistoryMediaEntry]

    init(
        id: UUID = UUID(),
        fileName: String,
        downloadURL: URL,
        pairedVideoURL: URL? = nil,
        sourcePageURL: URL? = nil,
        fileSize: Int64,
        destinationSummary: String,
        downloadedAt: Date = Date(),
        batchKey: String? = nil,
        displayTitle: String? = nil,
        mediaItems: [DownloadHistoryMediaEntry] = []
    ) {
        self.id = id
        self.fileName = fileName
        self.downloadURL = downloadURL
        self.pairedVideoURL = pairedVideoURL
        self.sourcePageURL = sourcePageURL
        self.fileSize = fileSize
        self.destinationSummary = destinationSummary
        self.downloadedAt = downloadedAt
        self.batchKey = batchKey
        self.displayTitle = displayTitle
        self.mediaItems = mediaItems
    }

    enum CodingKeys: String, CodingKey {
        case id
        case fileName
        case downloadURL
        case pairedVideoURL
        case sourcePageURL
        case fileSize
        case destinationSummary
        case downloadedAt
        case batchKey
        case displayTitle
        case mediaItems
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.fileName = try c.decode(String.self, forKey: .fileName)
        self.downloadURL = try c.decode(URL.self, forKey: .downloadURL)
        self.pairedVideoURL = try c.decodeIfPresent(URL.self, forKey: .pairedVideoURL)
        self.sourcePageURL = try c.decodeIfPresent(URL.self, forKey: .sourcePageURL)
        self.fileSize = try c.decode(Int64.self, forKey: .fileSize)
        self.destinationSummary = try c.decode(String.self, forKey: .destinationSummary)
        self.downloadedAt = try c.decode(Date.self, forKey: .downloadedAt)
        self.batchKey = try c.decodeIfPresent(String.self, forKey: .batchKey)
        self.displayTitle = try c.decodeIfPresent(String.self, forKey: .displayTitle)
        self.mediaItems = try c.decodeIfPresent([DownloadHistoryMediaEntry].self, forKey: .mediaItems) ?? []
    }

    /// Pure URL to copy by default: original post/note link when available, otherwise direct media URL.
    var primaryCopyURL: URL {
        sourcePageURL ?? downloadURL
    }

    var effectiveMediaItems: [DownloadHistoryMediaEntry] {
        if !mediaItems.isEmpty {
            return mediaItems
        }
        return [
            DownloadHistoryMediaEntry(
                id: id,
                fileName: fileName,
                downloadURL: downloadURL,
                pairedVideoURL: pairedVideoURL,
                fileSize: fileSize,
                destinationSummary: destinationSummary
            )
        ]
    }

    var itemCount: Int {
        effectiveMediaItems.count
    }

    var livePhotoCount: Int {
        effectiveMediaItems.filter(\.isLivePhoto).count
    }

    var isLivePhoto: Bool {
        pairedVideoURL != nil || livePhotoCount > 0
    }

    var rowTitle: String {
        if let title = displayTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return title
        }
        if itemCount > 1 {
            return "\(fileName) 等 \(itemCount) 项"
        }
        return fileName
    }

    var rowHostLabel: String {
        primaryCopyURL.host ?? primaryCopyURL.absoluteString
    }

    var itemCountBadgeText: String? {
        guard itemCount > 1 else { return nil }
        if livePhotoCount == itemCount {
            return "\(itemCount) 实况"
        }
        if livePhotoCount > 0 {
            return "\(itemCount) 项 · 含实况"
        }
        return "\(itemCount) 项"
    }

    var groupedDestinationSummary: String {
        guard itemCount > 1 else { return destinationSummary }
        return Self.compactBatchDestinationSummary(destinationSummary)
    }

    var expiresAt: Date {
        downloadedAt.addingTimeInterval(DownloadHistoryStore.retentionInterval)
    }

    func remainingDays(referenceDate: Date = Date()) -> Int {
        let remaining = expiresAt.timeIntervalSince(referenceDate)
        guard remaining > 0 else { return 0 }
        return max(1, Int(ceil(remaining / (24 * 60 * 60))))
    }

    func merging(_ incoming: DownloadHistoryRecord) -> DownloadHistoryRecord {
        var combinedItems = effectiveMediaItems
        for entry in incoming.effectiveMediaItems {
            let alreadyExists = combinedItems.contains { existing in
                existing.fileName == entry.fileName
                    && existing.downloadURL == entry.downloadURL
                    && existing.pairedVideoURL == entry.pairedVideoURL
            }
            if !alreadyExists {
                combinedItems.append(entry)
            }
        }
        let totalSize = combinedItems.reduce(Int64(0)) { $0 + $1.fileSize }
        let preferredTitle: String? = {
            if let existingTitle = displayTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !existingTitle.isEmpty {
                return existingTitle
            }
            if let newTitle = incoming.displayTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !newTitle.isEmpty {
                return newTitle
            }
            return nil
        }()
        let compactSummary = Self.compactBatchDestinationSummary(
            destinationSummary.isEmpty ? incoming.destinationSummary : destinationSummary
        )
        return DownloadHistoryRecord(
            id: id,
            fileName: fileName,
            downloadURL: downloadURL,
            pairedVideoURL: pairedVideoURL ?? incoming.pairedVideoURL,
            sourcePageURL: sourcePageURL ?? incoming.sourcePageURL,
            fileSize: totalSize,
            destinationSummary: compactSummary,
            downloadedAt: max(downloadedAt, incoming.downloadedAt),
            batchKey: batchKey ?? incoming.batchKey,
            displayTitle: preferredTitle,
            mediaItems: combinedItems
        )
    }

    private static func compactBatchDestinationSummary(_ raw: String) -> String {
        // Turn "文件夹「媒体下载/小红书/xhs_01.png」" into "文件夹「媒体下载/小红书」" when representing a multi-file batch.
        let parts = raw.components(separatedBy: " + ")
        var normalized: [String] = []
        for part in parts {
            if part.hasPrefix("文件夹「"), let slashIdx = part.lastIndex(of: "/") {
                let prefix = String(part[..<slashIdx])
                let candidate = prefix + "」"
                if !normalized.contains(candidate) {
                    normalized.append(candidate)
                }
            } else if part == ".mov」" {
                continue
            } else if !normalized.contains(part) {
                normalized.append(part)
            }
        }
        return normalized.isEmpty ? raw : normalized.joined(separator: " + ")
    }
}
