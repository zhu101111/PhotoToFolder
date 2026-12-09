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
    let totalBytes: Int64

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
    }
}

struct FolderVideoItem: Identifiable, Hashable, Sendable {
    let id: String
    let folderId: String
    let rootFolderURL: URL
    let fileURL: URL
    let fileName: String
    let relativePath: String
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

    init(
        positionSeconds: Double,
        durationSeconds: Double,
        isCompleted: Bool = false,
        updatedAt: Date = Date()
    ) {
        self.positionSeconds = positionSeconds
        self.durationSeconds = durationSeconds
        self.isCompleted = isCompleted
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.positionSeconds = try container.decode(Double.self, forKey: .positionSeconds)
        self.durationSeconds = try container.decode(Double.self, forKey: .durationSeconds)
        self.isCompleted = try container.decodeIfPresent(Bool.self, forKey: .isCompleted) ?? false
        self.updatedAt = try container.decode(Date.self, forKey: .updatedAt)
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
