import Foundation

enum SupportedWebPlatform: String, CaseIterable, Identifiable, Codable {
    case x
    case douyin
    case xiaohongshu

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .x: return "X (Twitter)"
        case .douyin: return "抖音"
        case .xiaohongshu: return "小红书"
        }
    }

    var shortName: String {
        switch self {
        case .x: return "X"
        case .douyin: return "抖音"
        case .xiaohongshu: return "小红书"
        }
    }

    var homeURL: URL {
        switch self {
        case .x: return URL(string: "https://x.com/home")!
        case .douyin: return URL(string: "https://www.douyin.com/")!
        case .xiaohongshu: return URL(string: "https://www.xiaohongshu.com/explore")!
        }
    }

    var prefersDesktopMode: Bool {
        switch self {
        case .x: return false
        case .douyin: return true
        case .xiaohongshu: return true
        }
    }

    var defaultReferer: String {
        switch self {
        case .x: return "https://x.com/"
        case .douyin: return "https://www.douyin.com/"
        case .xiaohongshu: return "https://www.xiaohongshu.com/"
        }
    }

    var cookieDomainSuffixes: [String] {
        switch self {
        case .x: return ["x.com", "twitter.com", "twimg.com"]
        case .douyin: return ["douyin.com", "iesdouyin.com", "douyinvod.com", "bytedance.com", "byteimg.com"]
        case .xiaohongshu: return ["xiaohongshu.com", "xhscdn.com", "xhslink.com", "xhslink.cn", "xhs.cn"]
        }
    }

    var iconSystemName: String {
        switch self {
        case .x: return "bird.fill"
        case .douyin: return "music.note"
        case .xiaohongshu: return "book.closed.fill"
        }
    }
}

enum CapturedMediaKind: String, Codable, Equatable {
    case image
    case video
    case livePhoto
}

struct CapturedMediaItem: Identifiable, Equatable, Hashable {
    let id: String
    let platform: SupportedWebPlatform?
    let kind: CapturedMediaKind
    let title: String
    let author: String?
    let primaryURL: URL
    let pairedVideoURL: URL?
    let thumbnailURL: URL?
    let qualityOptions: [XMediaQualityOption]
    let suggestedFileName: String
    let referer: String?
    let sourcePageURL: URL?
    let publishedAt: Date?
    let capturedAt: Date

    init(
        id: String,
        platform: SupportedWebPlatform?,
        kind: CapturedMediaKind,
        title: String,
        author: String?,
        primaryURL: URL,
        pairedVideoURL: URL?,
        thumbnailURL: URL?,
        qualityOptions: [XMediaQualityOption],
        suggestedFileName: String,
        referer: String?,
        sourcePageURL: URL?,
        publishedAt: Date? = nil,
        capturedAt: Date
    ) {
        self.id = id
        self.platform = platform
        self.kind = kind
        self.title = title
        self.author = author
        self.primaryURL = primaryURL
        self.pairedVideoURL = pairedVideoURL
        self.thumbnailURL = thumbnailURL
        self.qualityOptions = qualityOptions
        self.suggestedFileName = suggestedFileName
        self.referer = referer
        self.sourcePageURL = sourcePageURL
        self.publishedAt = publishedAt
        self.capturedAt = capturedAt
    }

    var isVideo: Bool { kind == .video }
    var isLivePhoto: Bool { kind == .livePhoto && pairedVideoURL != nil }

    func withSelectedQuality(_ option: XMediaQualityOption) -> CapturedMediaItem {
        CapturedMediaItem(
            id: id,
            platform: platform,
            kind: kind,
            title: title,
            author: author,
            primaryURL: option.url,
            pairedVideoURL: pairedVideoURL,
            thumbnailURL: thumbnailURL,
            qualityOptions: qualityOptions,
            suggestedFileName: suggestedFileName,
            referer: referer,
            sourcePageURL: sourcePageURL,
            publishedAt: publishedAt,
            capturedAt: capturedAt
        )
    }
}
