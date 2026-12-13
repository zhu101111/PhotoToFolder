import Foundation

struct QQNovelBook: Identifiable, Codable, Equatable {
    var id: Int { bid }
    let bid: Int
    var title: String
    var author: String
    var category: String
    var intro: String
    var coverURL: URL?
    var totalWords: Int
    var totalChapters: Int
    var isFinished: Bool
    var isFree: Bool

    var formattedWordCount: String {
        if totalWords >= 10_000 {
            return String(format: "%.1f 万字", Double(totalWords) / 10_000.0)
        }
        return "\(totalWords) 字"
    }

    var statusLabel: String {
        isFinished ? "已完结" : "连载中"
    }
}

struct QQNovelChapterItem: Identifiable, Codable, Equatable {
    var id: Int { cid }
    let cid: Int
    var title: String
    var isVIP: Bool = false
}

struct QQNovelChapterContent: Codable, Equatable {
    let cid: Int
    var title: String
    var content: String
    var wordCount: Int
    var updateTime: String
    var isVIP: Bool
    var authStatus: Int
    var fontEncrypted: Bool

    var isFullAuthorized: Bool {
        authStatus == 1 && !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

enum QQNovelVIPPolicy: String, CaseIterable, Identifiable, Codable {
    case skipUnauthorized = "skip"
    case keepPreview = "preview"
    case stopOnUnauthorized = "stop"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .skipUnauthorized: return "跳过未订阅 VIP 章"
        case .keepPreview: return "保留试读并标注"
        case .stopOnUnauthorized: return "遇到未订阅即停止"
        }
    }
}

enum QQNovelExportFormat: String, CaseIterable, Identifiable, Codable {
    case both = "both"
    case txt = "txt"
    case epub = "epub"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .both: return "TXT + EPUB"
        case .txt: return "仅 TXT"
        case .epub: return "仅 EPUB"
        }
    }
}

struct QQNovelDownloadProgress: Equatable {
    var total: Int = 0
    var completed: Int = 0
    var fullCount: Int = 0
    var previewCount: Int = 0
    var skippedCount: Int = 0
    var failedCount: Int = 0
    var downloadedWords: Int = 0
    var currentTitle: String = ""
    var phase: String = ""

    var fraction: Double {
        guard total > 0 else { return 0 }
        return min(1.0, Double(completed) / Double(total))
    }
}

struct QQNovelExportedBook: Identifiable, Equatable {
    var id: String { directoryURL.path }
    let folderName: String
    let directoryURL: URL
    let files: [URL]
    let updatedAt: Date
    let totalBytes: Int64
}
