import SwiftUI
@preconcurrency import MultipeerConnectivity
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

private struct StudioPacket: Codable {
    let kind: String
    var text: String = ""
    var item: StudioItem?
}

final class StudioLink: NSObject, ObservableObject, MCSessionDelegate, MCNearbyServiceAdvertiserDelegate, MCNearbyServiceBrowserDelegate {
    static let service = "pd-studio-v1"
    let host: Bool
    @Published var pin = String(Int.random(in: 100000...999999))
    @Published var status = "等待连接"
    @Published var ready = false
    @Published var peers: [MCPeerID] = []
    @Published var items: [StudioItem] = []
    @Published var request: URL?
    @Published var pending: StudioItem?
    @Published var received: URL?
    @Published var progress: Progress?
    private var files: [UUID: URL] = [:]
    private var advertiser: MCNearbyServiceAdvertiser?
    private var browser: MCNearbyServiceBrowser?
    private var session: MCSession?
    private var partner: MCPeerID?
    private var entered = ""
    private var timeout: DispatchWorkItem?
    private var outgoing: Progress?
    init(host: Bool) { self.host = host; super.init() }

    func start() {
        guard session == nil else { return }
        let me = MCPeerID(displayName: (host ? "媒体魔盒 " : "私人邻域 ") + String(UUID().uuidString.prefix(4)))
        let channel = MCSession(peer: me, securityIdentity: nil, encryptionPreference: .required)
        channel.delegate = self
        session = channel
        if host {
            let a = MCNearbyServiceAdvertiser(peer: me, discoveryInfo: nil, serviceType: Self.service)
            advertiser = a; a.delegate = self; a.startAdvertisingPeer()
            status = "\(me.displayName) · 等待私人邻域"
        } else {
            let b = MCNearbyServiceBrowser(peer: me, serviceType: Self.service)
            browser = b; b.delegate = self; b.startBrowsingForPeers()
            status = "请在另一台设备打开媒体魔盒 → 工具箱 → 角色素材联动"
        }
    }
    func stop() {
        timeout?.cancel()
        progress?.cancel(); outgoing?.cancel()
        progress = nil; outgoing = nil
        browser?.stopBrowsingForPeers(); advertiser?.stopAdvertisingPeer()
        browser = nil; advertiser = nil
        session?.disconnect(); session = nil; partner = nil; ready = false
        pending = nil; peers = []; request = nil; entered = ""
        if !host { items = [] }
        pin = String(Int.random(in: 100000...999999))
        status = "已断开"
    }
    func invite(_ peer: MCPeerID, code: String) {
        guard let s = session, partner == nil, code.count == 6 else { return }
        partner = peer; entered = code; status = "正在配对…"
        browser?.invitePeer(peer, to: s, withContext: nil, timeout: 15)
        expire()
    }
    private func expire() {
        timeout?.cancel()
        let job = DispatchWorkItem { [weak self] in
            guard let self, !self.ready else { return }
            self.stop(); self.start(); self.status = "配对超时，请核对新配对码并重试"
        }
        timeout = job
        DispatchQueue.main.asyncAfter(deadline: .now() + 22, execute: job)
    }
    private func send(_ packet: StudioPacket) {
        guard let s = session, let p = partner else { return }
        do { try s.send(JSONEncoder().encode(packet), toPeers: [p], with: .reliable) }
        catch { status = "发送失败，请重新配对"; pending = nil }
    }
    func publish(_ item: StudioItem, url: URL) {
        guard host, item.valid, items.count < 40 else { status = "最多共享 40 项，每项不超过 96 MB"; return }
        files[item.id] = url; items.append(item)
        if ready { send(StudioPacket(kind: "item", item: item)) }
    }
    func clear() {
        for u in files.values { try? FileManager.default.removeItem(at: u) }
        files = [:]; items = []
        if ready { send(StudioPacket(kind: "clear")) }
    }
    func fetch(_ item: StudioItem) {
        guard ready, !host, pending == nil else { return }
        pending = item; status = "正在接收 \(item.name)"
        send(StudioPacket(kind: "get", text: item.id.uuidString))
    }
    func ask(_ url: URL) {
        guard ready, !host, StudioItem.web(url.absoluteString) != nil else { return }
        status = "请在媒体魔盒确认下载"
        send(StudioPacket(kind: "download", text: url.absoluteString))
    }
    func notify(_ text: String) { if ready { send(StudioPacket(kind: "notice", text: text)) } }
    private func handle(_ data: Data, from peer: MCPeerID) {
        guard partner == peer, data.count < 240000, let packet = try? JSONDecoder().decode(StudioPacket.self, from: data) else { return }
        if !ready {
            if host && packet.kind == "pin" && packet.text == pin {
                ready = true; advertiser?.stopAdvertisingPeer()
                send(StudioPacket(kind: "ok"))
                for item in items { send(StudioPacket(kind: "item", item: item)) }
            } else if !host && packet.kind == "ok" {
                ready = true; browser?.stopBrowsingForPeers()
            } else { stop(); start(); status = "配对失败，请核对新配对码"; return }
            timeout?.cancel(); status = "已连接 · \(peer.displayName)"
            return
        }
        switch packet.kind {
        case "item" where !host:
            if let item = packet.item, item.valid, items.count < 40, !items.contains(where: { $0.id == item.id }) {
                items.insert(item, at: 0); status = "收到素材 · 点选以传输原件"
            }
        case "clear" where !host: items = []; pending = nil
        case "notice" where !host: status = String(packet.text.prefix(120))
        case "download" where host:
            if request == nil { request = StudioItem.web(packet.text) }
            else { notify("魔盒中已有待确认链接") }
        case "failed" where !host: pending = nil; status = "传输失败，请重新选择"
        case "get" where host:
            guard let id = UUID(uuidString: packet.text), let url = files[id], outgoing == nil else {
                send(StudioPacket(kind: "failed")); return
            }
            outgoing = session?.sendResource(at: url, withName: id.uuidString, toPeer: peer) { [weak self] error in
                DispatchQueue.main.async {
                    guard let self, self.partner == peer else { return }
                    self.outgoing = nil
                    if error != nil { self.send(StudioPacket(kind: "failed")) }
                }
            }
            if outgoing == nil { send(StudioPacket(kind: "failed")) }
        default: break
        }
    }
    func advertiser(_ a: MCNearbyServiceAdvertiser, didReceiveInvitationFromPeer peer: MCPeerID, withContext context: Data?, invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        DispatchQueue.main.async {
            guard a === self.advertiser, self.partner == nil else { invitationHandler(false,nil); return }
            self.partner = peer; self.expire(); invitationHandler(true,self.session)
        }
    }
    func browser(_ b: MCNearbyServiceBrowser, foundPeer peer: MCPeerID, withDiscoveryInfo info: [String:String]?) {
        DispatchQueue.main.async {
            if b === self.browser && !self.peers.contains(peer) { self.peers.append(peer) }
        }
    }
    func browser(_ b: MCNearbyServiceBrowser, lostPeer peer: MCPeerID) {
        DispatchQueue.main.async { self.peers.removeAll { $0 == peer } }
    }
    func browser(_ browser: MCNearbyServiceBrowser, didNotStartBrowsingForPeers error: Error) {
        DispatchQueue.main.async { self.status = "无法发现设备，请检查本地网络权限后重试" }
    }
    func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didNotStartAdvertisingPeer error: Error) {
        DispatchQueue.main.async { self.status = "共享失败，请检查本地网络权限后重试" }
    }
    func session(_ s: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        DispatchQueue.main.async {
            guard s === self.session, self.partner == peerID else { return }
            if state == .connected && !self.host { self.send(StudioPacket(kind: "pin", text: self.entered)) }
            if state == .notConnected {
                self.stop(); self.start(); self.status = "连接断开，请使用魔盒当前配对码重连"
            }
        }
    }
    func session(_ s: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        DispatchQueue.main.async { if s === self.session { self.handle(data, from: peerID) } }
    }
    func session(_ s: MCSession, didReceive stream: InputStream, withName name: String, fromPeer peerID: MCPeerID) { stream.close() }
    func session(_ s: MCSession, didStartReceivingResourceWithName name: String, fromPeer peerID: MCPeerID, with p: Progress) {
        DispatchQueue.main.async {
            guard self.session === s, self.ready, self.partner == peerID, let item = self.pending,
                  item.id.uuidString == name, p.totalUnitCount <= 96 * 1024 * 1024 else { p.cancel(); return }
            self.progress = p
        }
    }
    func session(_ s: MCSession, didFinishReceivingResourceWithName name: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let moved = localURL.map { (try? FileManager.default.moveItem(at: $0, to: tmp)) != nil } ?? false
        DispatchQueue.main.async {
            defer { if moved { try? FileManager.default.removeItem(at: tmp) } }
            guard s === self.session, self.partner == peerID, self.ready, let item = self.pending, item.id.uuidString == name else { return }
            self.progress = nil; self.pending = nil
            let target = tmp.appendingPathExtension(item.ext)
            guard error == nil, moved, (try? tmp.resourceValues(forKeys: [.fileSizeKey]).fileSize) == item.bytes,
                  (try? FileManager.default.moveItem(at: tmp, to: target)) != nil else {
                self.status = "文件传输不完整，请重试"; return
            }
            self.received = target; self.status = "已接收 \(item.name)"
        }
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
