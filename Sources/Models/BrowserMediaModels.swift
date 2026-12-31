import Foundation

enum SupportedWebPlatform: String, CaseIterable, Identifiable, Codable {
    case x
    case douyin
    case xiaohongshu
    case pixiv
    case bilibili
    case pinterest
    case wallhaven

    var isArtworkSite: Bool {
        switch self {
        case .pixiv, .bilibili, .pinterest, .wallhaven: return true
        case .x, .douyin, .xiaohongshu: return false
        }
    }

    var id: String { rawValue }

    var displayName: String {
        self == .x ? "X (Twitter)" : (self == .bilibili ? "哔哩哔哩" : shortName)
    }

    var shortName: String {
        switch self {
        case .x: return "X"
        case .douyin: return "抖音"
        case .xiaohongshu: return "小红书"
        case .pixiv: return "Pixiv"
        case .bilibili: return "B站"
        case .pinterest: return "Pinterest"
        case .wallhaven: return "Wallhaven"
        }
    }

    var homeURL: URL {
        switch self {
        case .x: return URL(string: "https://x.com/home")!
        case .xiaohongshu: return URL(string: "https://www.xiaohongshu.com/explore")!
        default: return URL(string: defaultReferer)!
        }
    }

    var prefersDesktopMode: Bool {
        self == .douyin || self == .xiaohongshu || self == .bilibili
    }

    var defaultReferer: String {
        switch self {
        case .x: return "https://x.com/"
        case .douyin: return "https://www.douyin.com/"
        case .xiaohongshu: return "https://www.xiaohongshu.com/"
        case .pixiv: return "https://www.pixiv.net/"
        case .bilibili: return "https://www.bilibili.com/"
        case .pinterest: return "https://www.pinterest.com/"
        case .wallhaven: return "https://wallhaven.cc/"
        }
    }

    var cookieDomainSuffixes: [String] {
        switch self {
        case .pixiv: return ["pixiv.net"]
        case .bilibili: return ["bilibili.com"]
        case .pinterest: return ["pinterest.com"]
        case .wallhaven: return ["wallhaven.cc"]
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
        case .pixiv: return "paintbrush.pointed.fill"
        case .bilibili: return "tv.fill"
        case .pinterest: return "pin.fill"
        case .wallhaven: return "mountain.2.fill"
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
