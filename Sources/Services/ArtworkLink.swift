import Foundation

/// Only individual works go to the resolver. Feed, search and profile pages stay in WebKit.
enum ArtworkLink: Equatable {
    case pixiv(String)
    case pin(String)
    case opus(String)
    case wallpaper(String)
    case share(SupportedWebPlatform, URL)

    var platform: SupportedWebPlatform {
        switch self {
        case .pixiv: return .pixiv
        case .pin: return .pinterest
        case .opus: return .bilibili
        case .wallpaper: return .wallhaven
        case .share(let site, _): return site
        }
    }

    var page: URL {
        switch self {
        case .pixiv(let id): return URL(string: "https://www.pixiv.net/artworks/\(id)")!
        case .pin(let id): return URL(string: "https://www.pinterest.com/pin/\(id)/")!
        case .opus(let id): return URL(string: "https://www.bilibili.com/opus/\(id)")!
        case .wallpaper(let id): return URL(string: "https://wallhaven.cc/w/\(id)")!
        case .share(_, let url): return url
        }
    }

    static func site(_ url: URL) -> SupportedWebPlatform? {
        guard let host = url.host?.lowercased() else { return nil }
        switch host {
        case "www.pixiv.net", "pixiv.net", "touch.pixiv.net": return .pixiv
        case "bilibili.com", "www.bilibili.com", "m.bilibili.com", "t.bilibili.com", "b23.tv": return .bilibili
        case "wallhaven.cc", "www.wallhaven.cc", "whvn.cc": return .wallhaven
        case "pin.it", "pinterest.com": return .pinterest
        default: return host.hasSuffix(".pinterest.com") ? .pinterest : nil
        }
    }

    init?(_ url: URL) {
        guard let site = Self.site(url), let host = url.host?.lowercased(),
              ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
        guard let last = parts.last else { return nil }
        func matches(_ value: String, _ pattern: String) -> Bool {
            value.range(of: pattern, options: .regularExpression) != nil
        }
        if host == "pin.it" || host == "b23.tv" {
            guard parts.count == 1, matches(last, "^[a-zA-Z0-9_-]{1,64}$"),
                  let share = URL(string: "https://\(host)/\(last)") else { return nil }
            self = .share(site, share)
            return
        }
        switch site {
        case .pixiv:
            let id: String
            if parts == ["member_illust.php"],
               let queryID = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "illust_id" })?.value {
                id = queryID
            } else if (parts.count == 2 && ["i", "artworks"].contains(parts[0])) ||
                        (parts.count == 3 && parts[1] == "artworks" && matches(parts[0], "^[a-zA-Z]{2}(-[a-zA-Z]{2})?$")) {
                id = last
            } else { return nil }
            guard matches(id, "^[0-9]{1,16}$") else { return nil }
            self = .pixiv(id)
        case .bilibili:
            if parts.count == 2, parts[0] == "read", matches(last, "^cv[0-9]{1,16}$") {
                self = .share(site, URL(string: "https://www.bilibili.com/read/\(last)/")!)
                return
            }
            guard (host == "t.bilibili.com" && parts.count == 1) ||
                  (parts.count == 2 && ["opus", "dynamic"].contains(parts[0])),
                  matches(last, "^[0-9]{1,20}$") else { return nil }
            self = .opus(last)
        case .pinterest:
            guard parts.count >= 2, parts[0] == "pin",
                  let id = parts[1].components(separatedBy: "--").last,
                  matches(id, "^[0-9]{1,24}$") else { return nil }
            self = .pin(id)
        case .wallhaven:
            guard (parts.count == 2 && parts[0] == "w") || (host == "whvn.cc" && parts.count == 1),
                  matches(last, "^[a-zA-Z0-9]{6}$") else { return nil }
            self = .wallpaper(last.lowercased())
        default: return nil
        }
    }

    static func mediaSite(_ url: URL) -> SupportedWebPlatform? {
        guard let host = url.host?.lowercased() else { return nil }
        if host.hasSuffix(".pximg.net") { return .pixiv }
        if host.hasSuffix(".hdslb.com") { return .bilibili }
        if host == "i.pinimg.com" { return .pinterest }
        if host == "w.wallhaven.cc" || host == "th.wallhaven.cc" { return .wallhaven }
        return nil
    }
}

enum PixivStudio {
    static func artwork(_ url: URL?) -> String? {
        guard let url, url.scheme == "https", case let .pixiv(id)? = ArtworkLink(url) else { return nil }
        return id
    }

    static func original(_ raw: String) -> URL? {
        guard let url = StudioItem.web(raw), ArtworkLink.mediaSite(url) == .pixiv else { return nil }
        return url
    }
}
