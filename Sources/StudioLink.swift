import SwiftUI
import ImageIO

enum StudioItem {
    static func image(_ url: URL, size: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: size
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }
    static func web(_ raw: String) -> URL? {
        guard raw.utf8.count <= 8192, let u = URL(string: raw), u.scheme == "https",
              let h = u.host?.lowercased(), h.contains("."), !h.hasSuffix(".local"),
              h.last?.isLetter == true, u.user == nil, u.password == nil,
              u.port == nil || u.port == 443 else { return nil }
        return u
    }
}

enum StudioSites {
    static let names = ["Pixiv", "抖音", "小红书", "哔哩哔哩", "X", "Pinterest", "Wikimedia"]
    static func search(_ name: String, _ term: String) -> URL? {
        let clean = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let q = clean.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { return nil }
        switch name {
        case "Pixiv": return URL(string: "https://www.pixiv.net/tags/\(q)/artworks")
        case "抖音": return URL(string: "https://www.douyin.com/search/\(q)")
        case "小红书": return URL(string: "https://www.xiaohongshu.com/search_result?keyword=\(q)")
        case "哔哩哔哩": return URL(string: "https://search.bilibili.com/all?keyword=\(q)")
        case "X": return URL(string: "https://x.com/search?q=\(q)&f=media")
        case "Pinterest": return URL(string: "https://www.pinterest.com/search/pins/?q=\(q)")
        case "Wikimedia": return URL(string: "https://commons.wikimedia.org/wiki/Special:MediaSearch?type=image&search=\(q)")
        default: return nil
        }
    }
}
