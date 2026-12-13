import SwiftUI
import UniformTypeIdentifiers
import AVFoundation
import ImageIO

struct StudioItem: Codable, Identifiable {
    var id = UUID()
    let name: String
    let ext: String
    let bytes: Int
    let thumb: Data?
    var video: Bool { ["mp4","mov","m4v"].contains(ext) }
    var valid: Bool {
        bytes > 0 && bytes <= 96 * 1024 * 1024 && name.count <= 256 &&
        (thumb?.count ?? 0) < 160000 &&
        ["png","jpg","jpeg","heic","heif","gif","webp","avif","json","mp4","mov","m4v"].contains(ext)
    }
    static func image(_ url: URL, size: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: size
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }
    static func frame(_ url: URL, at seconds: Double, size: Int) async throws -> UIImage {
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: size, height: size)
        let (frame, _) = try await gen.image(at: CMTime(seconds: seconds, preferredTimescale: 600))
        return UIImage(cgImage: frame)
    }
    static func web(_ raw: String) -> URL? {
        guard raw.utf8.count <= 8192, let u = URL(string: raw), u.scheme == "https",
              let h = u.host?.lowercased(), h.contains("."), !h.hasSuffix(".local"),
              h.last?.isLetter == true, u.user == nil, u.password == nil,
              u.port == nil || u.port == 443 else { return nil }
        return u
    }
}

struct StudioTile: View {
    let item: StudioItem
    var body: some View {
        VStack(alignment: .leading) {
            ZStack {
                Color.secondary.opacity(0.12)
                if let data = item.thumb, let image = UIImage(data: data) {
                    Image(uiImage: image).resizable().scaledToFit()
                } else { Image(systemName: "doc.text") }
                if item.video { Image(systemName: "play.circle.fill").font(.title).foregroundColor(.white).shadow(radius: 3) }
            }.frame(height: 110).clipShape(RoundedRectangle(cornerRadius: 12))
            Text(item.name).lineLimit(1).font(.caption)
            Text(ByteCountFormatter.string(fromByteCount: Int64(item.bytes), countStyle: .file)).font(.caption2).foregroundColor(.secondary)
        }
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

enum StudioBridge {
    static let folderName = "角色制卡"
    static let marker = ".studio-v1"
    static let incoming = "studio.incoming.v1"
    static func file(_ name: String) -> Bool {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, UUID(uuidString: String(parts[0])) != nil else { return false }
        return StudioItem(name: name, ext: String(parts[1]), bytes: 1, thumb: nil).valid
    }
    static func handoff(_ target: URL? = nil) -> URL? {
        var parts = URLComponents()
        parts.scheme = "phototofolder"; parts.host = "studio"
        if let target {
            guard StudioItem.web(target.absoluteString) != nil else { return nil }
            parts.queryItems = [URLQueryItem(name: "target", value: target.absoluteString)]
        }
        return parts.url
    }
    static func target(_ url: URL) -> URL? {
        guard url.scheme == "phototofolder", url.host == "studio",
              let raw = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "target" })?.value else { return nil }
        return StudioItem.web(raw)
    }
    static func callback(_ name: String) -> URL? {
        guard file(name) else { return nil }
        return URL(string: "privatedomain://studio/" + name)
    }
    static func incomingName(_ url: URL) -> String? {
        guard url.scheme == "privatedomain", url.host == "studio", url.pathComponents.count == 2, file(url.lastPathComponent) else { return nil }
        return url.lastPathComponent
    }
}
