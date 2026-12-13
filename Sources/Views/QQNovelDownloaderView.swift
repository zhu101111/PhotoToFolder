import SwiftUI
import WebKit

struct QQNovelDownloaderView: View {
    @State private var query = ""
    @State private var searching = false
    @State private var searchResults: [QQNovelBook] = []
    @State private var selectedBook: QQNovelBook?
    @State private var catalog: [QQNovelChapterItem] = []
    @State private var loadingCatalog = false

    @State private var rangeMode = 0 // 0: 全部, 1: 自定义起止
    @State private var startChapter = 1
    @State private var endChapter = 100
    @State private var format: QQNovelExportFormat = .both
    @State private var vipPolicy: QQNovelVIPPolicy = .skipUnauthorized

    @State private var downloading = false
    @State private var progress = QQNovelDownloadProgress()
    @State private var downloadTask: Task<Void, Never>?

    @State private var hasCookie = false
    @State private var showWebLogin = false
    @State private var showCookieSheet = false
    @State private var statusMessage = ""
    @State private var errorMessage = ""

    @State private var exportedBooks: [QQNovelExportedBook] = []
    @State private var shareFileURL: URL?

    var body: some View {
        Form {
            accountSection
            searchSection
            if !searchResults.isEmpty {
                searchResultsSection
            }
            if let book = selectedBook {
                selectedBookSection(book)
            }
            if downloading || progress.completed > 0 {
                progressSection
            }
            if !statusMessage.isEmpty || !errorMessage.isEmpty {
                Section {
                    if !statusMessage.isEmpty {
                        Text(statusMessage).font(.callout).foregroundColor(.accentColor)
                    }
                    if !errorMessage.isEmpty {
                        Text(errorMessage).font(.callout).foregroundColor(.red)
                    }
                }
            }
            shelfSection
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("QQ 阅读下载")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            refreshState()
        }
        .onDisappear {
            downloadTask?.cancel()
        }
        .sheet(isPresented: $showWebLogin, onDismiss: { refreshState() }) {
            QQReadingWebLoginSheet()
        }
        .sheet(isPresented: $showCookieSheet, onDismiss: { refreshState() }) {
            StudioLoginView(site: "QQ阅读")
        }
        .sheet(isPresented: Binding(
            get: { shareFileURL != nil },
            set: { if !$0 { shareFileURL = nil } }
        )) {
            if let url = shareFileURL {
                ShareSheetView(activityItems: [url])
            }
        }
    }

    private var accountSection: some View {
        Section {
            HStack {
                Label(
                    hasCookie ? "已检测到 QQ 阅读登录状态" : "未登录（可下载免费章节）",
                    systemImage: hasCookie ? "checkmark.seal.fill" : "person.crop.circle"
                )
                .foregroundColor(hasCookie ? .green : .secondary)
                Spacer()
            }
            HStack(spacing: 12) {
                Button("网页登录 QQ 阅读") {
                    AppHaptics.selection()
                    showWebLogin = true
                }
                .buttonStyle(.bordered)
                Button("导入 Cookie") {
                    AppHaptics.selection()
                    showCookieSheet = true
                }
                .buttonStyle(.bordered)
            }
        } header: {
            Text("账号与权限")
        } footer: {
            Text("未登录也可直接搜索并下载免费章节；如需下载已购或会员 VIP 章节，请先网页登录或导入 QQ 阅读 Cookie。")
        }
    }

    private var searchSection: some View {
        Section {
            TextField("输入小说名称、书号或 QQ 阅读链接", text: $query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { performSearch() }
                .disabled(downloading)

            Button {
                performSearch()
            } label: {
                HStack {
                    if searching {
                        ProgressView().padding(.trailing, 6)
                    }
                    Text(searching ? "正在搜索…" : "搜索小说")
                }
            }
            .disabled(searching || downloading || query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } header: {
            Text("按书名搜索")
        }
    }

    private var searchResultsSection: some View {
        Section("搜索结果（点击选中）") {
            ForEach(searchResults) { book in
                Button {
                    AppHaptics.selection()
                    selectBook(book)
                } label: {
                    HStack(alignment: .top, spacing: 12) {
                        AsyncImage(url: book.coverURL) { phase in
                            if case .success(let img) = phase {
                                img.resizable().scaledToFill()
                            } else {
                                Color.secondary.opacity(0.18)
                                    .overlay(Image(systemName: "book.closed").foregroundColor(.secondary))
                            }
                        }
                        .frame(width: 50, height: 68)
                        .clipShape(RoundedRectangle(cornerRadius: 8))

                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(book.title)
                                    .font(.headline)
                                    .foregroundColor(.primary)
                                    .lineLimit(1)
                                Spacer()
                                if selectedBook?.bid == book.bid {
                                    Image(systemName: "checkmark.circle.fill").foregroundColor(.accentColor)
                                }
                            }
                            Text("\(book.author.isEmpty ? "未知作者" : book.author) · \(book.statusLabel) · \(book.formattedWordCount)")
                                .font(.caption)
                                .foregroundColor(.secondary)
                            if !book.intro.isEmpty {
                                Text(book.intro)
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                    .lineLimit(2)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
                .disabled(downloading)
            }
        }
    }

    @ViewBuilder
    private func selectedBookSection(_ book: QQNovelBook) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text(book.title).font(.headline)
                Text("作者：\(book.author.isEmpty ? "未知" : book.author) · \(book.category) · \(book.statusLabel)")
                    .font(.caption).foregroundColor(.secondary)
                if loadingCatalog {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("正在获取完整目录…").font(.caption)
                    }
                } else {
                    Text("已加载目录：共 \(catalog.count) 章（书号 \(book.bid)）")
                        .font(.caption).foregroundColor(.secondary)
                }
            }

            Picker("下载范围", selection: $rangeMode) {
                Text("全部章节").tag(0)
                Text("自定义范围").tag(1)
            }
            .pickerStyle(.segmented)
            .disabled(downloading)

            if rangeMode == 1 && !catalog.isEmpty {
                Stepper("起始：第 \(startChapter) 章", value: $startChapter, in: 1...max(1, catalog.count))
                    .disabled(downloading)
                Stepper("结束：第 \(endChapter) 章", value: $endChapter, in: startChapter...max(startChapter, catalog.count))
                    .disabled(downloading)
            }

            Picker("导出格式", selection: $format) {
                ForEach(QQNovelExportFormat.allCases) { item in
                    Text(item.label).tag(item)
                }
            }
            .disabled(downloading)

            Picker("未订阅 VIP 章", selection: $vipPolicy) {
                ForEach(QQNovelVIPPolicy.allCases) { policy in
                    Text(policy.label).tag(policy)
                }
            }
            .disabled(downloading)

            if downloading {
                Button("暂停 / 取消下载", role: .destructive) {
                    downloadTask?.cancel()
                    downloading = false
                    statusMessage = "已暂停下载，已获取章节已缓存，可随时继续"
                }
            } else {
                Button("开始下载并导出") {
                    startDownload(book)
                }
                .disabled(loadingCatalog || catalog.isEmpty)
            }
        } header: {
            Text("下载配置")
        }
    }

    private var progressSection: some View {
        Section("下载进度") {
            ProgressView(value: progress.fraction)
            if !progress.phase.isEmpty {
                Text(progress.phase).font(.subheadline.weight(.medium))
            }
            if !progress.currentTitle.isEmpty {
                Text("当前：\(progress.currentTitle)").font(.caption).foregroundColor(.secondary).lineLimit(1)
            }
            Text("进度 \(progress.completed)/\(progress.total) · 完整 \(progress.fullCount) 章 · 试读 \(progress.previewCount) · 跳过 \(progress.skippedCount) · 失败 \(progress.failedCount)")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    private var shelfSection: some View {
        Section {
            if exportedBooks.isEmpty {
                Text("暂无已导出小说。下载后会保存在「我的 iPhone → 媒体魔盒 → QQ阅读小说」。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                ForEach(exportedBooks) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.folderName).font(.headline)
                        Text("共 \(item.files.count) 个文件 · \(ByteCountFormatter.string(fromByteCount: item.totalBytes, countStyle: .file))")
                            .font(.caption).foregroundColor(.secondary)
                        HStack(spacing: 10) {
                            ForEach(item.files, id: \.path) { file in
                                Button("分享/打开 \(file.pathExtension.uppercased())") {
                                    shareFileURL = file
                                }
                                .buttonStyle(.bordered)
                                .font(.caption)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
                .onDelete(perform: deleteExportedBooks)
            }
        } header: {
            Text("已导出小说（文件 App 可见）")
        }
    }

    private func refreshState() {
        exportedBooks = QQNovelExporter.listExportedBooks()
        Task {
            hasCookie = await QQNovelService.hasLoginCookies()
        }
    }

    private func performSearch() {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !searching else { return }
        searching = true
        errorMessage = ""
        statusMessage = ""
        Task {
            defer { searching = false }
            do {
                let cookies = await QQNovelService.loadQQCookies()
                let books = try await QQNovelService.searchBooks(query: q, cookieHeader: cookies)
                searchResults = books
                if let first = books.first, books.count == 1 {
                    selectBook(first)
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func selectBook(_ book: QQNovelBook) {
        selectedBook = book
        catalog = []
        loadingCatalog = true
        errorMessage = ""
        statusMessage = ""
        Task {
            defer { loadingCatalog = false }
            do {
                let cookies = await QQNovelService.loadQQCookies()
                let items = try await QQNovelService.fetchCatalog(
                    bid: book.bid,
                    expectedTotalChapters: book.totalChapters,
                    cookieHeader: cookies
                )
                catalog = items
                startChapter = 1
                endChapter = max(1, items.count)
            } catch {
                errorMessage = "获取目录失败：\(error.localizedDescription)"
            }
        }
    }

    private func startDownload(_ book: QQNovelBook) {
        guard !downloading else { return }
        let targetChapters: [QQNovelChapterItem]
        if rangeMode == 1 {
            let low = max(0, startChapter - 1)
            let high = min(catalog.count, endChapter)
            targetChapters = low < high ? Array(catalog[low..<high]) : []
        } else {
            targetChapters = catalog
        }
        guard !targetChapters.isEmpty else {
            errorMessage = "当前选中的章节范围为空"
            return
        }

        downloading = true
        errorMessage = ""
        statusMessage = ""
        progress = QQNovelDownloadProgress(total: targetChapters.count, phase: "准备启动下载…")

        downloadTask = Task {
            defer {
                downloading = false
                refreshState()
            }
            do {
                let cookies = await QQNovelService.loadQQCookies()
                let (result, finalProgress) = try await QQNovelService.downloadBook(
                    book,
                    chapters: targetChapters,
                    vipPolicy: vipPolicy,
                    format: format,
                    cookieHeader: cookies
                ) { next in
                    progress = next
                }
                AppHaptics.success()
                let fileNames = result.exportedFiles.map(\.lastPathComponent).joined(separator: "、")
                statusMessage = "导出成功（共 \(finalProgress.fullCount + finalProgress.previewCount) 章）：\(fileNames)"
            } catch is CancellationError {
                statusMessage = "下载已暂停，已完成章节已缓存在本地"
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func deleteExportedBooks(at offsets: IndexSet) {
        for idx in offsets {
            let item = exportedBooks[idx]
            try? FileManager.default.removeItem(at: item.directoryURL)
        }
        exportedBooks = QQNovelExporter.listExportedBooks()
    }
}

private struct QQReadingWebLoginSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            QQReadingWebView()
                .navigationTitle("登录 QQ 阅读")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button("完成") { dismiss() }
                    }
                }
        }
    }
}

private struct QQReadingWebView: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: config)
        if let url = URL(string: "https://book.qq.com") {
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

private struct ShareSheetView: UIViewControllerRepresentable {
    let activityItems: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
