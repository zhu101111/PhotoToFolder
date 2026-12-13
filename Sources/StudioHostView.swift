import SwiftUI
import PhotosUI
import WebKit
import AVFoundation
import ImageIO

enum PixivStudio {
    static func artwork(_ url: URL?) -> String? {
        guard let url, url.scheme == "https", url.host == "www.pixiv.net",
              url.pathComponents.dropLast().last == "artworks",
              url.lastPathComponent.range(of: "^[0-9]{1,16}$", options: .regularExpression) != nil else { return nil }
        return url.lastPathComponent
    }
    static func original(_ raw: String) -> URL? {
        guard let u = StudioItem.web(raw), u.host?.hasSuffix(".pximg.net") == true else { return nil }
        return u
    }
}

extension WebBrowserController {
    func loadPixivOriginals() async {
        guard let page = webView.url, let id = PixivStudio.artwork(page) else {
            statusBanner = "请先打开 Pixiv 作品详情页"; return
        }
        statusBanner = "正在读取作品 \(id) 的原图…"
        do {
            let result = try await webView.callAsyncJavaScript("""
            if(location.origin !== 'https://www.pixiv.net') return [];
            const r = await fetch('/ajax/illust/' + work + '/pages', {credentials:'same-origin'});
            if(!r.ok) return [];
            const j = await r.json();
            if(j.error || !Array.isArray(j.body)) return [];
            return j.body.map(p => [p.urls.original, p.urls.small || p.urls.regular || p.urls.original]);
            """, arguments: ["work":id], in: nil, in: .defaultClient)
            guard PixivStudio.artwork(webView.url) == id else { return }
            let rows = result as? [[String]] ?? []
            var pages: [CapturedMediaItem] = []
            for (i,row) in rows.enumerated() where row.count == 2 {
                guard let u = PixivStudio.original(row[0]) else { continue }
                let key = "pixiv_\(id)_p\(i)"
                pages.append(CapturedMediaItem(id: key, platform: nil, kind: .image,
                    title: "Pixiv \(id) · 第 \(i+1) 页", author: nil, primaryURL: u, pairedVideoURL: nil,
                    thumbnailURL: PixivStudio.original(row[1]), qualityOptions: [],
                    suggestedFileName: key + "." + u.pathExtension, referer: "https://www.pixiv.net/",
                    sourcePageURL: page, capturedAt: Date()))
            }
            guard !pages.isEmpty else { statusBanner = "无可用原图，请检查作品权限或登录状态"; return }
            let keys = Set(pages.map(\.id))
            capturedItems = pages + capturedItems.filter { !keys.contains($0.id) }
            statusBanner = "已提取 \(pages.count) 张原图，请在素材列表勾选所需页"
        } catch { statusBanner = "读取失败，请打开可访问的作品后重试" }
    }
}

private struct StudioPicked: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { try copy($0.file) }
        FileRepresentation(importedContentType: .movie) { try copy($0.file) }
    }
    static func copy(_ url: URL) throws -> StudioPicked {
        let count = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard count > 0, count <= 96 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(url.pathExtension)
        try FileManager.default.copyItem(at: url, to: tmp)
        return StudioPicked(url: tmp)
    }
}

private final class StudioRedirect: NSObject, URLSessionDownloadDelegate {
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if max(totalBytesExpectedToWrite, totalBytesWritten) > 96 * 1024 * 1024 { downloadTask.cancel() }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(StudioItem.web(request.url?.absoluteString ?? "") == nil ? nil : request)
    }
}

struct StudioHostView: View {
    @ObservedObject var link: StudioOutbox
    init(link: StudioOutbox) { self.link = link }
    init() { self.link = StudioOutbox.shared }
    @State private var photos: [PhotosPickerItem] = []
    @State private var picking = false
    @State private var login = false
    @State private var browser: WebBrowserLaunchRequest?
    @State private var query = ""
    @State private var site = "Pixiv"
    @State private var note = ""
    @State private var busy = false
    @State private var current = true


    var body: some View {
        List {
            Section {
                Label("私人邻域 · 本机联动", systemImage: "iphone")
                Text("选择素材后点「带回制卡页」。首次请在私人邻域选择「我的 iPhone → 媒体魔盒 → 角色制卡」。").font(.caption)
                if !link.status.isEmpty { Text(link.status).font(.caption) }
            }
            Button("返回私人邻域") {
                if let url = URL(string: "privatedomain://studio") {
                    UIApplication.shared.open(url, options: [:]) { ok in
                        if !ok { link.status = "请在本机安装私人邻域" }
                    }
                }
            }
            if let u = link.request {
                Section("来自私人邻域") {
                    Text(u.absoluteString).font(.caption).lineLimit(4)
                    Button("在魔盒网页中打开") { link.request = nil; open(u) }
                    Button("下载直链到素材列表") { link.request = nil; download([u]) }.disabled(busy)
                    Button("忽略", role: .cancel) { link.request = nil }
                }
            }
            Section("找图与视频") {
                TextField("角色名或 HTTPS 链接", text: $query).autocorrectionDisabled()
                Picker("搜索站点", selection: $site) {
                    ForEach(StudioSites.names, id: \.self) { Text($0) }
                }
                Button { login = true } label: { Label("站点登录配置 · Cookie", systemImage: "key") }
                Button("打开网页选素材") {
                    if let url = StudioItem.web(query) ?? StudioSites.search(site, query) { open(url) }
                }
                if let direct = StudioItem.web(query) {
                    Button("直接下载到素材列表") { download([direct]) }.disabled(busy)
                }
                PhotosPicker(selection: $photos, maxSelectionCount: 20, matching: .any(of: [.images,.videos]), preferredItemEncoding: .current) {
                    Label("选择照片或视频", systemImage: "photo.stack")
                }
                Button("从文件选择图片、视频或角色卡") { picking = true }
                if busy { ProgressView() }
                if !note.isEmpty { Text(note).font(.caption) }
            }
            Section("待选素材 \(link.items.count) / 40") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 124))]) {
                    ForEach(link.items) { item in
                        VStack {
                            StudioTile(item: item)
                            Button("带回制卡页") { link.send(item) }.buttonStyle(.borderedProminent).disabled(link.saving)
                            if let u = link.files[item.id] { ShareLink(item: u) { Label("另存", systemImage: "square.and.arrow.up") }.buttonStyle(.borderless) }
                        }
                    }
                }
                Button("清空待选列表（保留已带回文件）", role: .destructive) { link.clear() }.disabled(busy)
            }
        }
        .navigationTitle("角色素材联动")
        .onAppear { current = true }
        .onChange(of: link.request) { value in if value != nil { browser = nil; login = false } }
        .onDisappear { current = false }
        .sheet(isPresented: $login) { StudioLoginView(site: site) }
        .sheet(item: $browser) { req in
            WebBrowserExtractorView(initialURL: req.initialURL, initialPlatform: req.platform) { items, _ in
                download(items.map(\.primaryURL))
            }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.image,.movie,.json], allowsMultipleSelection: true) { result in
            guard case let .success(urls) = result else { return }
            Task {
                for url in urls.prefix(40) {
                    do {
                        let copy = try await Task.detached {
                            let access = url.startAccessingSecurityScopedResource()
                            defer { if access { url.stopAccessingSecurityScopedResource() } }
                            return try StudioPicked.copy(url)
                        }.value
                        try await add(copy.url, label: url.lastPathComponent)
                    } catch { note = "文件不可用或超过 96 MB" }
                }
            }
        }
        .onChange(of: photos) { picked in
            guard !picked.isEmpty else { return }
            photos = []
            Task {
                for p in picked {
                    do {
                        if let file = try await p.loadTransferable(type: StudioPicked.self) {
                            try await add(file.url, label: "相册素材 \(link.items.count+1)")
                        } else { note = "无法读取相册素材" }
                    } catch { note = "读取失败，请选择 96 MB 以内的图片或视频" }
                }
            }
        }
    }

    private func open(_ u: URL) { browser = WebBrowserLaunchRequest(initialURL: u, platform: DirectLinkParser.detectPlatform(for: u)) }

    @MainActor private func add(_ file: URL, label: String) async throws {
        var keep = false
        defer { if !keep { try? FileManager.default.removeItem(at: file) } }
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        var item = StudioItem(name: String(label.prefix(120)), ext: file.pathExtension.lowercased(), bytes: size, thumb: nil)
        guard item.valid else { throw CocoaError(.fileReadCorruptFile) }
        let thumb: UIImage?
        if item.video { thumb = try await StudioItem.frame(file, at: 0, size: 240) }
        else if item.ext == "json" { thumb = nil }
        else {
            thumb = await Task.detached { StudioItem.image(file, size: 240) }.value
            guard thumb != nil else { throw CocoaError(.fileReadCorruptFile) }
        }
        item = StudioItem(name: item.name, ext: item.ext, bytes: size, thumb: thumb?.jpegData(compressionQuality: 0.7))
        guard current, link.items.count < 40, item.valid else { throw CocoaError(.fileWriteOutOfSpace) }
        link.files[item.id] = file; link.items.insert(item, at: 0); keep = true
    }

    private func download(_ urls: [URL]) {
        guard !busy else { note = "上一批仍在下载，请稍后重试"; return }
        busy = true
        Task {
            defer { busy = false }
            let delegate = StudioRedirect()
            let client = URLSession(configuration: .ephemeral)
            defer { client.invalidateAndCancel() }
            var count = 0
            for u in urls.prefix(40) {
                guard current, link.items.count < 40 else { break }
                guard StudioItem.web(u.absoluteString) != nil else { continue }
                do {
                    note = "正在下载 \(u.host ?? "")"
                    var req = URLRequest(url: u, timeoutInterval: 45)
                    if PixivStudio.original(u.absoluteString) != nil { req.setValue("https://www.pixiv.net/", forHTTPHeaderField: "Referer") }
                    let (tmp, response) = try await client.download(for: req, delegate: delegate)
                    defer { try? FileManager.default.removeItem(at: tmp) }
                    guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else { continue }
                    let ext: String
                    if let src = CGImageSourceCreateWithURL(tmp as CFURL, nil), let type = CGImageSourceGetType(src),
                       let suffix = UTType(type as String)?.preferredFilenameExtension { ext = suffix }
                    else if response.mimeType == "video/mp4" { ext = "mp4" }
                    else if response.mimeType == "video/quicktime" { ext = "mov" }
                    else { continue }
                    let url = tmp.appendingPathExtension(ext)
                    try FileManager.default.moveItem(at: tmp, to: url)
                    try await add(url, label: u.lastPathComponent.isEmpty ? "下载素材" : u.lastPathComponent)
                    count += 1
                } catch { continue }
            }
            note = "成功 \(count) / \(urls.count)。下载暂存在本页，点带回或另存可永久保留。" + (count < urls.count ? " 请检查访问权限、格式和 96 MB 上限，网页请用浏览器选取。" : "")

        }
    }
}
