import Foundation
import WebKit

enum QQNovelError: LocalizedError {
    case emptyQuery
    case invalidURL
    case network(String)
    case bookNotFound
    case noChaptersAvailable
    case stoppedAtUnauthorizedVIP(chapterTitle: String)

    var errorDescription: String? {
        switch self {
        case .emptyQuery:
            return "请输入小说名称、书号或 QQ 阅读链接"
        case .invalidURL:
            return "无法识别的小说链接"
        case .network(let detail):
            return "网络请求失败：\(detail)"
        case .bookNotFound:
            return "未在 QQ 阅读找到匹配的小说"
        case .noChaptersAvailable:
            return "未获取到可下载的章节"
        case .stoppedAtUnauthorizedVIP(let title):
            return "已停止：遇到未订阅 VIP 章节「\(title)」，可先登录 QQ 阅读账号或切换为跳过未订阅章节"
        }
    }
}

enum QQNovelService {
    private static let desktopUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"

    static func loadQQCookies() async -> String {
        let store = await MainActor.run { WKWebsiteDataStore.default().httpCookieStore }
        let cookies = await store.allCookies()
        let matched = cookies.filter { cookie in
            let d = cookie.domain.lowercased()
            return d.contains("qq.com") || d.contains("yuewen.com")
        }
        return matched.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    static func hasLoginCookies() async -> Bool {
        let store = await MainActor.run { WKWebsiteDataStore.default().httpCookieStore }
        let cookies = await store.allCookies()
        return cookies.contains { cookie in
            let d = cookie.domain.lowercased()
            let n = cookie.name.lowercased()
            return (d.contains("qq.com") || d.contains("yuewen.com"))
                && ["ywguid", "ywkey", "skey", "uin", "p_skey", "qrsig"].contains(n)
                && !cookie.value.isEmpty
        }
    }

    static func extractBookID(from input: String) -> Int? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let direct = Int(trimmed), direct > 0 { return direct }
        let patterns = [
            #"book-detail/(\d+)"#,
            #"book-read/(\d+)"#,
            #"[?&]bid=(\d+)"#
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
               let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
               match.numberOfRanges > 1,
               let range = Range(match.range(at: 1), in: trimmed),
               let bid = Int(trimmed[range]) {
                return bid
            }
        }
        return nil
    }

    static func searchBooks(query: String, cookieHeader: String = "") async throws -> [QQNovelBook] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw QQNovelError.emptyQuery }

        if let bid = extractBookID(from: trimmed) {
            let book = try await fetchBookDetail(bid: bid, cookieHeader: cookieHeader)
            return [book]
        }

        let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? trimmed
        guard let url = URL(string: "https://book.qq.com/book-search/\(encoded)") else {
            throw QQNovelError.invalidURL
        }
        let html = try await fetchText(url: url, cookieHeader: cookieHeader)
        let bids = parseSearchBookIDs(from: html)
        guard !bids.isEmpty else { throw QQNovelError.bookNotFound }

        let limitedBids = Array(bids.prefix(15))
        var books: [QQNovelBook] = []
        await withTaskGroup(of: (Int, QQNovelBook?).self) { group in
            for (idx, bid) in limitedBids.enumerated() {
                group.addTask {
                    let detail = try? await fetchBookDetail(bid: bid, cookieHeader: cookieHeader)
                    return (idx, detail)
                }
            }
            var ordered: [(Int, QQNovelBook)] = []
            for await (idx, book) in group {
                if let book { ordered.append((idx, book)) }
            }
            books = ordered.sorted { $0.0 < $1.0 }.map(\.1)
        }
        guard !books.isEmpty else { throw QQNovelError.bookNotFound }
        return books
    }

    static func parseSearchBookIDs(from html: String) -> [Int] {
        guard let regex = try? NSRegularExpression(pattern: #"book-detail/(\d+)"#, options: [.caseInsensitive]) else {
            return []
        }
        let ns = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: ns.length))
        var seen = Set<Int>()
        var result: [Int] = []
        for match in matches {
            guard match.numberOfRanges > 1 else { continue }
            let raw = ns.substring(with: match.range(at: 1))
            if let bid = Int(raw), bid > 0, !seen.contains(bid) {
                seen.insert(bid)
                result.append(bid)
            }
        }
        return result
    }

    static func fetchBookDetail(bid: Int, cookieHeader: String = "") async throws -> QQNovelBook {
        guard let url = URL(string: "https://book.qq.com/api/book/detail?bid=\(bid)") else {
            throw QQNovelError.invalidURL
        }
        let data = try await fetchData(url: url, cookieHeader: cookieHeader)
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (root["code"] as? Int) == 0,
              let d = root["data"] as? [String: Any],
              let title = d["title"] as? String, !title.isEmpty else {
            throw QQNovelError.bookNotFound
        }

        let author = d["author"] as? String ?? ""
        let cat2 = d["category2Name"] as? String ?? ""
        let cat3 = d["category3Name"] as? String ?? ""
        let category = [cat2, cat3].filter { !$0.isEmpty }.joined(separator: "·")
        let intro = (d["intro"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let totalWords = d["totalWords"] as? Int ?? 0
        let totalChapters = d["totalChapters"] as? Int ?? 0
        let finished = (d["finished"] as? Int ?? 0) == 1
        let isFree = (d["free"] as? Int ?? 0) == 1

        let rawCover = (d["cover"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let coverStr: String
        if rawCover.hasPrefix("http") {
            coverStr = rawCover
        } else if rawCover.hasPrefix("//") {
            coverStr = "https:" + rawCover
        } else {
            coverStr = "https://wfqqreader-1252317822.image.myqcloud.com/cover/\(bid % 1000)/\(bid)/t5_\(bid).jpg"
        }

        return QQNovelBook(
            bid: bid,
            title: title,
            author: author,
            category: category,
            intro: intro,
            coverURL: URL(string: coverStr),
            totalWords: totalWords,
            totalChapters: totalChapters,
            isFinished: finished,
            isFree: isFree
        )
    }

    static func fetchCatalog(bid: Int, expectedTotalChapters: Int = 0, cookieHeader: String = "") async throws -> [QQNovelChapterItem] {
        guard let url = URL(string: "https://book.qq.com/book-detail/\(bid)") else {
            throw QQNovelError.invalidURL
        }
        let html = try await fetchText(url: url, cookieHeader: cookieHeader)
        var parsed = parseCatalogHTML(html, bid: bid)

        if expectedTotalChapters > 0 && parsed.count < expectedTotalChapters {
            var existing = Set(parsed.map(\.cid))
            for cid in 1...expectedTotalChapters where !existing.contains(cid) {
                existing.insert(cid)
                parsed.append(QQNovelChapterItem(cid: cid, title: "第\(cid)章", isVIP: false))
            }
            parsed.sort { $0.cid < $1.cid }
        }
        return parsed
    }

    static func parseCatalogHTML(_ html: String, bid: Int) -> [QQNovelChapterItem] {
        let cleanPattern = "book-read/\(bid)/(\\d+)([^>]*)>(.*?)</a>"
        guard let regex = try? NSRegularExpression(pattern: cleanPattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
            return []
        }
        let ns = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: ns.length))
        let ignoredTitles: Set<String> = ["开始阅读", "立即阅读", "继续阅读", "免费试读"]
        var byCID: [Int: QQNovelChapterItem] = [:]

        for match in matches {
            guard match.numberOfRanges >= 4 else { continue }
            let cidRaw = ns.substring(with: match.range(at: 1))
            guard let cid = Int(cidRaw), cid > 0 else { continue }
            let attrs = ns.substring(with: match.range(at: 2))
            let innerHTML = ns.substring(with: match.range(at: 3))
            let stripped = stripHTMLTags(innerHTML)
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !stripped.isEmpty,
                  !ignoredTitles.contains(stripped),
                  !stripped.contains("const url ="),
                  !stripped.contains("QQ阅读小说网"),
                  stripped.count <= 120 else { continue }
            let isVIP = attrs.localizedCaseInsensitiveContains("vip")
                || innerHTML.localizedCaseInsensitiveContains("vip")
                || stripped.contains("VIP")
            if let old = byCID[cid] {
                if stripped.count < old.title.count && !stripped.hasPrefix("第") {
                    continue
                }
                if old.title.contains("更新时间") && !stripped.contains("更新时间") {
                    byCID[cid] = QQNovelChapterItem(cid: cid, title: stripped, isVIP: isVIP)
                }
            } else {
                byCID[cid] = QQNovelChapterItem(cid: cid, title: stripped, isVIP: isVIP)
            }
        }
        return byCID.values.sorted { $0.cid < $1.cid }
    }

    static func fetchChapterContent(bid: Int, item: QQNovelChapterItem, cookieHeader: String = "") async throws -> QQNovelChapterContent {
        guard let url = URL(string: "https://book.qq.com/api/book/read?bid=\(bid)&cid=\(item.cid)") else {
            throw QQNovelError.invalidURL
        }
        var lastError: Error?
        for attempt in 0..<3 {
            try Task.checkCancellation()
            do {
                let data = try await fetchData(url: url, cookieHeader: cookieHeader)
                if let parsed = parseReadAPIResponse(data: data, fallbackItem: item) {
                    return parsed
                }
                throw QQNovelError.network("章节 \(item.cid) 返回格式异常")
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
                if attempt < 2 {
                    try await Task.sleep(nanoseconds: UInt64(300_000_000 * (attempt + 1)))
                }
            }
        }
        throw lastError ?? QQNovelError.network("章节 \(item.cid) 下载失败")
    }

    static func parseReadAPIResponse(data: Data, fallbackItem: QQNovelChapterItem) -> QQNovelChapterContent? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (root["code"] as? Int) == 0,
              let d = root["data"] as? [String: Any] else {
            return nil
        }
        let title = (d["chapterTitle"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = (title?.isEmpty == false) ? title! : fallbackItem.title
        let rawContent = d["content"] as? String ?? ""
        let wordCount = d["totalWords"] as? Int ?? rawContent.count
        let updateTime = d["updateTime"] as? String ?? ""
        let isVIP = (d["chapterVipFlag"] as? Int ?? (fallbackItem.isVIP ? 1 : 0)) == 1
        let authStatus = d["authStatus"] as? Int ?? 0
        let fontEncrypted = (d["fontEncrypt"] as? Int ?? 0) == 1 || (d["fontEncrypt"] as? Bool ?? false)

        return QQNovelChapterContent(
            cid: fallbackItem.cid,
            title: resolvedTitle,
            content: rawContent,
            wordCount: wordCount,
            updateTime: updateTime,
            isVIP: isVIP,
            authStatus: authStatus,
            fontEncrypted: fontEncrypted
        )
    }

    static func downloadBook(
        _ book: QQNovelBook,
        chapters: [QQNovelChapterItem],
        vipPolicy: QQNovelVIPPolicy,
        format: QQNovelExportFormat,
        cookieHeader: String,
        onProgress: @escaping @MainActor (QQNovelDownloadProgress) -> Void
    ) async throws -> (QQNovelExporter.ExportResult, QQNovelDownloadProgress) {
        guard !chapters.isEmpty else { throw QQNovelError.noChaptersAvailable }

        let cacheDir = QQNovelExporter.cacheDirectory(for: book.bid)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        var progress = QQNovelDownloadProgress(
            total: chapters.count,
            completed: 0,
            fullCount: 0,
            previewCount: 0,
            skippedCount: 0,
            failedCount: 0,
            downloadedWords: 0,
            currentTitle: "准备下载…",
            phase: "正在读取本地缓存并拉取章节"
        )
        await onProgress(progress)

        var collected: [QQNovelChapterContent] = []
        var pending: [QQNovelChapterItem] = []

        for item in chapters {
            let cacheFile = cacheDir.appendingPathComponent("\(item.cid).json")
            if let data = try? Data(contentsOf: cacheFile),
               let cached = try? JSONDecoder().decode(QQNovelChapterContent.self, from: data),
               cached.isFullAuthorized {
                collected.append(cached)
                progress.completed += 1
                progress.fullCount += 1
                progress.downloadedWords += cached.content.count
                progress.currentTitle = cached.title
            } else {
                pending.append(item)
            }
        }
        await onProgress(progress)

        // Download remaining chapters in bounded batches (concurrency = 3)
        let batchSize = 3
        var cursor = 0
        while cursor < pending.count {
            try Task.checkCancellation()
            let end = min(cursor + batchSize, pending.count)
            let slice = Array(pending[cursor..<end])
            cursor = end

            let batchResults: [(QQNovelChapterItem, QQNovelChapterContent?)] = await withTaskGroup(of: (QQNovelChapterItem, QQNovelChapterContent?).self) { group in
                for item in slice {
                    group.addTask {
                        let content = try? await fetchChapterContent(bid: book.bid, item: item, cookieHeader: cookieHeader)
                        return (item, content)
                    }
                }
                var out: [(QQNovelChapterItem, QQNovelChapterContent?)] = []
                for await pair in group {
                    out.append(pair)
                }
                return out.sorted { $0.0.cid < $1.0.cid }
            }

            for (item, content) in batchResults {
                progress.completed += 1
                if let ch = content {
                    progress.currentTitle = ch.title
                    if ch.isFullAuthorized {
                        progress.fullCount += 1
                        progress.downloadedWords += ch.content.count
                        let cacheFile = cacheDir.appendingPathComponent("\(item.cid).json")
                        if let encoded = try? JSONEncoder().encode(ch) {
                            try? encoded.write(to: cacheFile, options: .atomic)
                        }
                        collected.append(ch)
                    } else {
                        if vipPolicy == .stopOnUnauthorized {
                            throw QQNovelError.stoppedAtUnauthorizedVIP(chapterTitle: ch.title)
                        } else if vipPolicy == .keepPreview {
                            progress.previewCount += 1
                            progress.downloadedWords += ch.content.count
                            collected.append(ch)
                        } else {
                            progress.skippedCount += 1
                        }
                    }
                } else {
                    progress.failedCount += 1
                    progress.currentTitle = item.title
                }
            }

            await onProgress(progress)
            if cursor < pending.count {
                try await Task.sleep(nanoseconds: 100_000_000)
            }
        }

        let prepared = QQNovelExporter.prepareChapters(collected, vipPolicy: vipPolicy)
        guard !prepared.isEmpty else {
            throw QQNovelError.noChaptersAvailable
        }

        progress.phase = "正在打包生成 \(format.label) 文件…"
        await onProgress(progress)

        let exportResult = try QQNovelExporter.exportBook(book, chapters: collected, format: format, vipPolicy: vipPolicy)
        progress.phase = "导出完成"
        await onProgress(progress)
        return (exportResult, progress)
    }

    private static func fetchText(url: URL, cookieHeader: String) async throws -> String {
        let data = try await fetchData(url: url, cookieHeader: cookieHeader)
        return String(decoding: data, as: UTF8.self)
    }

    private static func fetchData(url: URL, cookieHeader: String) async throws -> Data {
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.setValue(desktopUA, forHTTPHeaderField: "User-Agent")
        req.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")
        req.setValue("https://book.qq.com/", forHTTPHeaderField: "Referer")
        if !cookieHeader.isEmpty {
            req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw QQNovelError.network("HTTP \(code)")
        }
        return data
    }

    private static func stripHTMLTags(_ raw: String) -> String {
        raw.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
    }
}
