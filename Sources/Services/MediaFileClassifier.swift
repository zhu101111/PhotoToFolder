import Foundation
import UniformTypeIdentifiers

enum DetectedMediaKind: Equatable {
    case image
    case video
}

enum MediaFileClassifier {
    private static let imageExtensions: Set<String> = [
        "jpg", "jpeg", "png", "heic", "heif", "gif", "webp",
        "tif", "tiff", "bmp", "dng", "raw", "arw", "cr2", "cr3", "nef", "orf", "raf"
    ]

    private static let videoExtensions: Set<String> = [
        "mov", "mp4", "m4v", "3gp", "3g2"
    ]

    /// Additional video container extensions supported when syncing folder-to-folder
    /// (e.g. USB drive to local folder / third-party players like Infuse or nPlayer).
    private static let extendedVideoExtensions: Set<String> = [
        "mkv", "avi", "flv", "webm", "wmv", "ts", "m2ts", "mpg", "mpeg", "rmvb", "vob", "ogv"
    ]

    static func shouldIgnoreFileName(_ name: String) -> Bool {
        if name.isEmpty || name.hasPrefix(".") {
            return true
        }
        let lower = name.lowercased()
        if lower == "thumbs.db" || lower == "desktop.ini" {
            return true
        }
        return false
    }

    static func isExtendedVideoExtension(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return !ext.isEmpty && extendedVideoExtensions.contains(ext)
    }

    static func classify(fileURL: URL) -> DetectedMediaKind? {
        classify(fileURL: fileURL, includeExtendedVideoFormats: false)
    }

    static func classifyForFolderSync(fileURL: URL) -> DetectedMediaKind? {
        classify(fileURL: fileURL, includeExtendedVideoFormats: true)
    }

    private static func classify(fileURL: URL, includeExtendedVideoFormats: Bool) -> DetectedMediaKind? {
        let name = fileURL.lastPathComponent
        if shouldIgnoreFileName(name) {
            return nil
        }

        let ext = fileURL.pathExtension.lowercased()
        guard !ext.isEmpty else { return nil }

        if imageExtensions.contains(ext) {
            return .image
        }
        if videoExtensions.contains(ext) {
            return .video
        }
        if includeExtendedVideoFormats && extendedVideoExtensions.contains(ext) {
            return .video
        }

        if let utType = UTType(filenameExtension: ext) {
            if utType.conforms(to: .image) {
                return .image
            }
            if utType.conforms(to: .movie) || utType.conforms(to: .video) {
                if includeExtendedVideoFormats {
                    return .video
                }
                // Only admit Apple Photos-compatible movie containers via UTType fallback.
                if utType.conforms(to: .quickTimeMovie) || utType.conforms(to: .mpeg4Movie) || utType.conforms(to: .appleProtectedMPEG4Video) {
                    return .video
                }
            }
        }
        return nil
    }
}
