import Foundation

enum VideoLibrarySortMode: String, CaseIterable, Identifiable, Sendable {
    case nameAscending
    case dateDescending
    case sizeDescending

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .nameAscending:
            return "按名称顺序"
        case .dateDescending:
            return "按最新修改"
        case .sizeDescending:
            return "按体积从大到小"
        }
    }
}

enum VideoLibraryLayoutMode: String, CaseIterable, Identifiable, Sendable {
    case grid
    case list

    var id: String { rawValue }
}

struct FolderVideoItem: Identifiable, Hashable, Sendable {
    let id: String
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
    let updatedAt: Date
}
