import SwiftUI
import WebKit

struct WebBrowserLaunchRequest: Identifiable {
    let id = UUID()
    let initialURL: URL
    let platform: SupportedWebPlatform?
}

@MainActor
final class WebBrowserController: NSObject, ObservableObject {
    @Published var urlInput: String = ""
    @Published var pageTitle: String = "内置浏览器"
    @Published var isLoading: Bool = false
    @Published var estimatedProgress: Double = 0
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false
    @Published var isDesktopMode: Bool = false
    @Published var capturedItems: [CapturedMediaItem] = []
    @Published var activePlatform: SupportedWebPlatform?
    @Published var bannerMood: DumplingMood?
    @Published var statusBanner: String? {
        didSet { bannerMood = nil }
    }
    @Published var originalRequest: UUID?

    let webView: WKWebView
    private var pixivScan: Task<Void, Never>?
    private var pixivWork: String?
    private func trackPixiv(_ url: URL) {
        let next = PixivStudio.artwork(url)
        guard next != pixivWork else { return }
        originalRequest = nil
        pixivWork = next
        pixivScan?.cancel()
        guard let id = next else { return }
        pixivScan = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 650_000_000)
            guard !Task.isCancelled, let self, PixivStudio.artwork(self.webView.url) == id else { return }
            if self.webView.isLoading { self.pixivWork = nil; return }
            await self.loadPixivOriginals()
        }
    }

    private var observations: [NSKeyValueObservation] = []

    private static let desktopUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    override init() {
        let config = WKWebViewConfiguration()
        // Default persistent data store keeps X / Douyin / Xiaohongshu login cookies across restarts.
        config.websiteDataStore = .default()
        // Let iOS supply the authentic device WebKit version and OS version automatically for mobile mode.
        config.applicationNameForUserAgent = "Version/18.0 Mobile/15E148 Safari/604.1"
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = [.all]

        let userScript = WKUserScript(
            source: BrowserMediaSniffer.injectionScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
        config.userContentController.addUserScript(userScript)

        self.webView = WKWebView(frame: .zero, configuration: config)
        super.init()

        let proxy = WeakScriptMessageProxy(target: self)
        config.userContentController.add(proxy, name: BrowserMediaSniffer.messageHandlerName)

        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true

        setupObservers()
    }

    deinit {
        observations.forEach { $0.invalidate() }
    }

    func detachScriptHandler() {
        webView.configuration.userContentController.removeScriptMessageHandler(
            forName: BrowserMediaSniffer.messageHandlerName
        )
    }

    func load(url: URL, preferredPlatform: SupportedWebPlatform? = nil) {
        let platform = preferredPlatform ?? DirectLinkParser.detectPlatform(for: url)
        activePlatform = platform
        if let platform {
            // Xiaohongshu & Douyin share links and item pages redirect anonymous desktop UAs to login/captcha walls,
            // while mobile Safari UA opens lightweight share pages with full SSR/API data.
            let shouldUseDesktop: Bool = {
                if platform == .xiaohongshu && XiaohongshuPostResolver.isXiaohongshuNoteURL(url) {
                    return false
                }
                if platform == .douyin && DouyinPostResolver.isDouyinPostURL(url) {
                    return false
                }
                return platform.prefersDesktopMode
            }()
            applyDesktopMode(shouldUseDesktop, reload: false)
        }
        urlInput = url.absoluteString
        webView.load(URLRequest(url: url))
    }

    func loadFromInputText() {
        let trimmed = urlInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if let extracted = DirectLinkParser.extractURLs(from: trimmed).first {
            load(url: extracted)
            return
        }
        let withScheme = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        if let url = URL(string: withScheme) {
            load(url: url)
        }
    }

    func switchPlatform(_ platform: SupportedWebPlatform) {
        capturedItems.removeAll()
        load(url: platform.homeURL, preferredPlatform: platform)
    }

    func applyDesktopMode(_ enabled: Bool, reload: Bool = true) {
        isDesktopMode = enabled
        webView.configuration.defaultWebpagePreferences.preferredContentMode = enabled ? .desktop : .mobile
        webView.customUserAgent = enabled ? Self.desktopUA : nil
        if reload, let current = webView.url {
            webView.load(URLRequest(url: current))
        }
    }

    func triggerDOMScan() async {
        _ = try? await webView.evaluateJavaScript("window.__p2fScanDOM && window.__p2fScanDOM()")
    }

    func clearCapturedItems() {
        capturedItems.removeAll()
    }

    func clearLoginData(for platform: SupportedWebPlatform) {
        Task { @MainActor in
            await BrowserMediaSniffer.clearLoginData(for: platform)
            statusBanner = "已清除「\(platform.shortName)」的登录态，刷新页面可重新登录。"
        }
    }

    func importLoginCookies(rawInput: String, for platform: SupportedWebPlatform) async -> Result<String, Error> {
        let pairs = BrowserMediaSniffer.parseCookiePairs(from: rawInput, for: platform)
        guard !pairs.isEmpty else {
            return .failure(NSError(
                domain: "PhotoToFolder.CookieImport",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "未识别到有效的 Cookie（请粘贴 key=value; ...、Cookie-Editor JSON，或 X 的 auth_token）。"]
            ))
        }
        let written = await BrowserMediaSniffer.importLoginCookies(pairs: pairs, for: platform)
        guard written > 0 else {
            return .failure(NSError(
                domain: "PhotoToFolder.CookieImport",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "写入 Cookie 失败，请重试。"]
            ))
        }
        statusBanner = "已为「\(platform.shortName)」导入 \(pairs.count) 项 Cookie，正在打开首页…"
        load(url: platform.homeURL, preferredPlatform: platform)
        return .success("已导入 \(pairs.count) 项 Cookie")
    }

    func collectCookieHeader(for item: CapturedMediaItem, format: LiveDownloadFormat) async -> String? {
        let url = format == .video ? item.pairedVideoURL ?? item.primaryURL : item.primaryURL
        return await BrowserMediaSniffer.cookieHeader(for: url, platform: item.platform ?? activePlatform)
    }

    fileprivate func handleSnifferMessage(_ body: Any) {
        guard let jsonString = body as? String else { return }
        let decoded = BrowserMediaSniffer.decodeCapturedPayload(jsonString: jsonString)
        guard !decoded.isEmpty else { return }

        var existingKeys = Set(capturedItems.map { "\($0.kind.rawValue)::\($0.primaryURL.absoluteString)" })
        var added: [CapturedMediaItem] = []

        for item in decoded {
            let key = "\(item.kind.rawValue)::\(item.primaryURL.absoluteString)"
            if !existingKeys.contains(key) {
                existingKeys.insert(key)
                added.append(item)
            }
        }

        if !added.isEmpty {
            capturedItems.insert(contentsOf: added, at: 0)
            if capturedItems.count > 120 {
                capturedItems = Array(capturedItems.prefix(120))
            }
        }
    }

    private func setupObservers() {
        observations = [
            webView.observe(\.isLoading, options: [.new]) { [weak self] wv, _ in
                Task { @MainActor in self?.isLoading = wv.isLoading }
            },
            webView.observe(\.estimatedProgress, options: [.new]) { [weak self] wv, _ in
                Task { @MainActor in self?.estimatedProgress = wv.estimatedProgress }
            },
            webView.observe(\.canGoBack, options: [.new]) { [weak self] wv, _ in
                Task { @MainActor in self?.canGoBack = wv.canGoBack }
            },
            webView.observe(\.canGoForward, options: [.new]) { [weak self] wv, _ in
                Task { @MainActor in self?.canGoForward = wv.canGoForward }
            },
            webView.observe(\.title, options: [.new]) { [weak self] wv, _ in
                Task { @MainActor in
                    if let t = wv.title, !t.isEmpty {
                        self?.pageTitle = t
                    }
                }
            },
            webView.observe(\.url, options: [.new]) { [weak self] wv, _ in
                Task { @MainActor in
                    if let url = wv.url {
                        self?.urlInput = url.absoluteString
                        self?.trackPixiv(url)
                        if let detected = DirectLinkParser.detectPlatform(for: url) {
                            self?.activePlatform = detected
                        }
                        if url.path.lowercased().contains("/i/jf/") {
                            self?.statusBanner = "X 触发验证时，可点右上角「•••」→「导入登录态（Cookie）」一键免验证登录。"
                        }
                    }
                }
            }
        ]
    }
}

extension WebBrowserController: WKNavigationDelegate, WKUIDelegate {
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }
        let scheme = (url.scheme ?? "").lowercased()
        // Block custom app-jump schemes (douyin://, xhsdiscover://, twitter://) so browsing stays inside our WebView.
        if scheme == "http" || scheme == "https" || scheme == "about" || scheme == "blob" || scheme == "data" {
            decisionHandler(.allow)
        } else {
            decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let url = webView.url, !BrowserMediaSniffer.isSensitiveAuthURL(url) else { return }
        if PixivStudio.artwork(url) != nil {
            trackPixiv(url)
            return
        }
        let platform = DirectLinkParser.detectPlatform(for: url) ?? activePlatform
        guard platform == .xiaohongshu || platform == .douyin else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            await self?.triggerDOMScan()
        }
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
            webView.load(URLRequest(url: url))
        }
        return nil
    }
}

private final class WeakScriptMessageProxy: NSObject, WKScriptMessageHandler {
    private weak var target: WebBrowserController?

    init(target: WebBrowserController) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        Task { @MainActor [weak self] in
            self?.target?.handleSnifferMessage(message.body)
        }
    }
}

private struct WebViewContainer: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView {
        webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

// MARK: - Main Embedded Browser Sheet View

struct WebBrowserExtractorView: View {
    let initialURL: URL
    let initialPlatform: SupportedWebPlatform?
    @Binding var liveFormat: LiveDownloadFormat
    let onSubmitMediaForDownload: ([CapturedMediaItem], [String: String]) -> Void

    @Environment(\.dismiss) private var dismiss
    @StateObject private var controller = WebBrowserController()
    @State private var showCapturedPicker = false
    @State private var scanTask: Task<Void, Never>?
    @State private var showCookieImportSheet = false
    @State private var searchTerm = ""
    @State private var searchSite = "Pixiv"
    @State private var showSearch = false
    @State private var showSiteLogin = false
    @State private var hasLoadedInitial = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                platformAndAddressHeader
                if PixivStudio.artwork(URL(string: controller.urlInput)) != nil {
                    Button("提取当前 Pixiv 作品原图（含多页）") {
                        Task { await controller.loadPixivOriginals() }
                    }.buttonStyle(.bordered)
                    .disabled(controller.originalRequest != nil || scanTask != nil)
                }

                if controller.isLoading {
                    ProgressView(value: controller.estimatedProgress)
                        .progressViewStyle(.linear)
                }

                if let banner = controller.statusBanner {
                    HStack(spacing: 8) {
                        if let mood = controller.bannerMood {
                            Dumpling(mood: mood, size: 48)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(mood.extractionLine).font(.subheadline.bold())
                                Text(banner).font(.caption)
                            }
                        } else {
                            Image(systemName: "info.circle.fill").foregroundStyle(Color.accentColor)
                            Text(banner).font(.caption)
                        }
                        Spacer()
                        Button("关闭") {
                            controller.statusBanner = nil
                        }
                        .font(.caption.weight(.medium))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(MediaTheme.surface)
                }

                WebViewContainer(webView: controller.webView)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    .overlay(alignment: .bottom) {
                        if scanTask != nil {
                            ExtractionIndicator(title: "正在提取网页内容", detail: "正在查找图片和视频") {
                                cancelScan()
                            }
                        } else if controller.originalRequest != nil {
                            ExtractionIndicator(title: "正在提取多页原图", detail: "读取完成后可预览并选取图片")
                                .allowsHitTesting(false)
                        }
                    }
                bottomToolbar
            }
            .navigationTitle(controller.activePlatform?.displayName ?? "内置浏览器")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        dismiss()
                    }
                }

                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button {
                            controller.applyDesktopMode(!controller.isDesktopMode)
                        } label: {
                            Label(
                                controller.isDesktopMode ? "切换为手机版网页" : "切换为桌面版网页（推荐抖音/小红书）",
                                systemImage: controller.isDesktopMode ? "iphone" : "desktopcomputer"
                            )
                        }

                        Button { showSearch = true } label: { Label("站内搜索", systemImage: "magnifyingglass") }
                        Button { showSiteLogin = true } label: {
                            Label("七站登录配置 · Cookie", systemImage: "lock.shield")
                        }
                        if controller.activePlatform?.isArtworkSite != true {
                            Button {
                                showCookieImportSheet = true
                            } label: {
                                Label("导入登录态（Cookie）", systemImage: "key.fill")
                            }
                        }

                        Divider()

                        Section("清除持久化登录态") {
                            ForEach(SupportedWebPlatform.allCases) { platform in
                                Button(role: .destructive) {
                                    controller.clearLoginData(for: platform)
                                } label: {
                                    Text("退出 \(platform.displayName)")
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
        }
        .onAppear {
            guard !hasLoadedInitial else { return }
            hasLoadedInitial = true
            controller.load(url: initialURL, preferredPlatform: initialPlatform)
        }
        .onDisappear {
            cancelScan()
            controller.originalRequest = nil
            controller.detachScriptHandler()
        }
        .sheet(isPresented: $showSearch) {
            NavigationStack {
                Form {
                    Picker("网站", selection: $searchSite) {
                        ForEach(StudioSites.names, id: \.self) { Text($0) }
                    }
                    TextField("关键词", text: $searchTerm)
                    Button("搜索") {
                        guard let url = StudioSites.search(searchSite, searchTerm) else { return }
                        showSearch = false
                        controller.load(url: url)
                    }.disabled(StudioSites.search(searchSite, searchTerm) == nil)
                }
                .mediaListBackground()
                .navigationTitle("站内搜索")
                .toolbar { Button("取消") { showSearch = false } }
            }
        }
        .sheet(isPresented: $showSiteLogin) {
            StudioLoginView(site: StudioSites.names.first {
                StudioLogin.matches(controller.webView.url?.host ?? "", site: $0)
            } ?? "Pixiv")
        }
        .sheet(isPresented: $showCookieImportSheet) {
            PlatformCookieImportSheet(initialPlatform: controller.activePlatform ?? .x) { rawInput, platform in
                await controller.importLoginCookies(rawInput: rawInput, for: platform)
            }
        }
        .sheet(isPresented: $showCapturedPicker) {
            CapturedMediaPickerSheet(
                items: controller.capturedItems,
                liveFormat: $liveFormat,
                onClear: { controller.clearCapturedItems() }
            ) { selectedItems in
                Task { @MainActor in
                    var cookiesByItemId: [String: String] = [:]
                    for item in selectedItems {
                        if let header = await controller.collectCookieHeader(for: item, format: liveFormat) {
                            cookiesByItemId[item.id] = header
                        }
                    }
                    let cookieSnapshot = cookiesByItemId
                    dismiss()
                    onSubmitMediaForDownload(selectedItems, cookieSnapshot)
                }
            }
            .overlay(alignment: .top) {
                if !controller.capturedItems.isEmpty { PetCelebration() }
            }
        }
    }

    private func cancelScan() {
        scanTask?.cancel()
        scanTask = nil
    }

    private var platformAndAddressHeader: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(SupportedWebPlatform.allCases) { platform in
                                let isActive = controller.activePlatform == platform
                                Button {
                                    controller.switchPlatform(platform)
                                } label: {
                                    HStack(spacing: 4) {
                                        AppPlatformBadge(platform: platform, size: 20)
                                        Text(platform.shortName)
                                            .font(.caption.weight(.semibold))
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .foregroundStyle(isActive ? Color.white : Color.primary)
                                    .background(
                                        isActive ? MediaTheme.action : Color(.tertiarySystemFill),
                                        in: Capsule()
                                    )
                                }
                                .buttonStyle(.plain)
                                .id(platform)
                            }
                        }
                    }
                    .onAppear {
                        if let site = controller.activePlatform { proxy.scrollTo(site, anchor: .center) }
                    }
                    .onChange(of: controller.activePlatform) { site in
                        if let site { proxy.scrollTo(site, anchor: .center) }
                    }
                }

                Spacer()

                MotionIcon(kind: .browser, size: 26, running: controller.isLoading)
                Text(controller.isDesktopMode ? "桌面版" : "手机版")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                TextField("粘贴链接或分享口令后按前往…", text: $controller.urlInput)
                    .font(.footnote)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .submitLabel(.go)
                    .onSubmit {
                        controller.loadFromInputText()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                Button("前往") {
                    controller.loadFromInputText()
                }
                .font(.footnote.weight(.semibold))
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(MediaTheme.canvas)
    }

    private var bottomToolbar: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 16) {
                Button {
                    controller.webView.goBack()
                } label: {
                    Image(systemName: "chevron.backward")
                        .font(.body.weight(.medium))
                }
                .disabled(!controller.canGoBack)

                Button {
                    controller.webView.goForward()
                } label: {
                    Image(systemName: "chevron.forward")
                        .font(.body.weight(.medium))
                }
                .disabled(!controller.canGoForward)

                Button {
                    if controller.isLoading {
                        controller.webView.stopLoading()
                    } else {
                        controller.webView.reload()
                    }
                } label: {
                    Image(systemName: controller.isLoading ? "xmark" : "arrow.clockwise")
                        .font(.body.weight(.medium))
                }

                Spacer()

                Button {
                    guard scanTask == nil else { return }
                    let page = controller.webView.url
                    AppHaptics.lightTap()
                    scanTask = Task { @MainActor in
                        await controller.triggerDOMScan()
                        do { try await Task.sleep(nanoseconds: 180_000_000) } catch { return }
                        guard !Task.isCancelled else { return }
                        scanTask = nil
                        guard controller.webView.url == page else { return }
                        showCapturedPicker = true
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.down.circle.fill")
                        Text(controller.capturedItems.isEmpty
                             ? "提取并预览"
                             : "预览 \(controller.capturedItems.count) 项")
                            .font(.subheadline.weight(.semibold))
                            .monospacedDigit()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                }
                .buttonStyle(MediaActionStyle())
                .disabled(scanTask != nil || controller.originalRequest != nil)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .actionBarSurface()
    }
}
