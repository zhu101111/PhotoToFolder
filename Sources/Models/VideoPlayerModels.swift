import Foundation

enum VideoLibrarySortMode: String, CaseIterable, Identifiable, Sendable {
    case nameAscending
    case dateDescending
    case sizeDescending
    case recentWatched

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .nameAscending:
            return "按名称顺序"
        case .dateDescending:
            return "按时间"
        case .sizeDescending:
            return "按体积从大到小"
        case .recentWatched:
            return "按最近观看"
        }
    }
}

enum VideoLibraryLayoutMode: String, CaseIterable, Identifiable, Sendable {
    case grid
    case list

    var id: String { rawValue }
}

struct VideoLibraryFolderEntry: Identifiable, Hashable, Sendable {
    let id: String
    let folderURL: URL
    let folderName: String
    let videoCount: Int
    let subfolderCount: Int
    let totalBytes: Int64

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
    }
}

/// Represents one immediate child directory inside the current folder level (drill-down browsing).
struct VideoDirectoryNode: Identifiable, Hashable, Sendable {
    let id: String
    let folderId: String
    let name: String
    /// Relative path from the root folder (e.g. `"番剧A"` or `"番剧A/Season 1"`).
    let relativeSubpath: String
    let videoCount: Int
    let directSubfolderCount: Int
    let totalBytes: Int64
    let watchedCount: Int

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
    }
}

/// Result of slicing a root folder's videos into one single directory level (immediate subfolders + direct videos).
struct VideoDirectoryLevelListing: Equatable, Sendable {
    let subdirectories: [VideoDirectoryNode]
    let directVideos: [FolderVideoItem]
}

struct FolderVideoItem: Identifiable, Hashable, Sendable {
    let id: String
    let folderId: String
    let rootFolderURL: URL
    let fileURL: URL
    let fileName: String
    let relativePath: String
    /// Normalized subfolder path relative to root folder (`nil` when directly in root folder).
    let subfolderName: String?
    let fileSize: Int64
    let modificationDate: Date?
    let isExtendedFormat: Bool

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
    }

    var fileExtensionBadge: String {
        let ext = fileURL.pathExtension.uppercased()
        return ext.isEmpty ? "VIDEO" : ext
    }

    /// Immediate parent folder name (e.g. `"Season 1"` or root folder name) for display & fallback progress matching.
    var immediateParentFolderName: String {
        if let sub = subfolderName, !sub.isEmpty {
            return (sub as NSString).lastPathComponent
        }
        return rootFolderURL.lastPathComponent
    }

    var asScannedMediaFile: ScannedMediaFile {
        ScannedMediaFile(
            fileURL: fileURL,
            relativePath: relativePath,
            subfolderName: subfolderName,
            isVideo: true,
            fileSize: fileSize,
            modificationDate: modificationDate,
            needsAppleTranscode: isExtendedFormat
        )
    }
}

struct VideoPlaybackPositionRecord: Codable, Equatable, Sendable {
    let positionSeconds: Double
    let durationSeconds: Double
    let isCompleted: Bool
    let updatedAt: Date
    let fileName: String?
    let parentFolderName: String?

    init(
        positionSeconds: Double,
        durationSeconds: Double,
        isCompleted: Bool = false,
        updatedAt: Date = Date(),
        fileName: String? = nil,
        parentFolderName: String? = nil
    ) {
        self.positionSeconds = positionSeconds
        self.durationSeconds = durationSeconds
        self.isCompleted = isCompleted
        self.updatedAt = updatedAt
        self.fileName = fileName
        self.parentFolderName = parentFolderName
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.positionSeconds = try container.decode(Double.self, forKey: .positionSeconds)
        self.durationSeconds = try container.decode(Double.self, forKey: .durationSeconds)
        self.isCompleted = try container.decodeIfPresent(Bool.self, forKey: .isCompleted) ?? false
        self.updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        self.fileName = try container.decodeIfPresent(String.self, forKey: .fileName)
        self.parentFolderName = try container.decodeIfPresent(String.self, forKey: .parentFolderName)
    }

    var percentWatched: Int {
        if isCompleted { return 100 }
        guard durationSeconds.isFinite && durationSeconds > 0 else { return 0 }
        let pct = Int(((positionSeconds / durationSeconds) * 100.0).rounded())
        return min(99, max(1, pct))
    }

    var shortProgressLabel: String {
        if isCompleted {
            return "已看完"
        }
        return "已看 \(percentWatched)%"
    }

    var progressFraction: Double {
        if isCompleted { return 1.0 }
        guard durationSeconds.isFinite && durationSeconds > 0 else { return 0 }
        return min(1.0, max(0.0, positionSeconds / durationSeconds))
    }
}
