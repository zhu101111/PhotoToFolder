import SwiftUI
import WebKit

enum StudioLogin {
    static let sites = ["Pixiv":"pixiv.net", "Pinterest":"pinterest.com", "哔哩哔哩":"bilibili.com",
                        "抖音":"douyin.com", "小红书":"xiaohongshu.com", "X":"x.com", "Wikimedia":"commons.wikimedia.org"]
    static let siteNames = StudioSites.names
    static func baseDomain(for site: String) -> String? {
        return sites[site]
    }
    static func matches(_ domain: String, site: String) -> Bool {
        let normalized = domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard let base = baseDomain(for: site) else { return false }
        return normalized == base || normalized.hasSuffix("." + base)
    }
    static func parse(_ raw: String, site: String) -> [HTTPCookie] {
        guard let base = baseDomain(for: site), raw.utf8.count <= 131072 else { return [] }
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var output: [HTTPCookie] = []
        func add(_ key: String, _ value: String, _ domain: String, _ path: String, _ expiry: Double?) {
            guard matches(domain, site: site), path.hasPrefix("/"), !key.isEmpty, !value.isEmpty,
                  key.range(of: #"^[A-Za-z0-9_.-]+$"#, options: .regularExpression) != nil,
                  !["path","domain","expires","max-age","samesite","secure","httponly"].contains(key.lowercased()),
                  value.rangeOfCharacter(from: .controlCharacters) == nil else { return }
            let maxDate = Date().addingTimeInterval(30 * 86400)
            let date = min(expiry.map { Date(timeIntervalSince1970: $0) } ?? maxDate, maxDate)
            guard date > Date() else { return }
            if let c = HTTPCookie(properties: [.name:key,.value:value,.domain:domain,.path:path,
                                              .secure:"TRUE",.expires:date]) { output.append(c) }
        }
        if clean.hasPrefix("[") {
            guard let rows = try? JSONSerialization.jsonObject(with: Data(clean.utf8)) as? [[String:Any]] else { return [] }
            for row in rows.prefix(200) {
                guard let k = row["name"] as? String, let v = row["value"] as? String else { continue }
                add(k, v, row["domain"] as? String ?? "." + base, row["path"] as? String ?? "/", row["expirationDate"] as? Double)
            }
        } else {
            for pair in BrowserMediaSniffer.parseCookiePairs(from: clean, for: site == "X" ? .x : .douyin).prefix(200) {
                add(pair.name, pair.value, "." + base, "/", nil)
            }
        }
        return output
    }
}

struct StudioLoginView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var site: String
    @State private var input = ""
    @State private var status = ""
    @State private var busy = false
    @State private var confirmClear = false
    @State private var confirmWrite = false
    init(site: String) { _site = State(initialValue: site) }
    var body: some View {
        NavigationStack {
            Form {
                Section("站点") {
                    Picker("目标网站", selection: $site) {
                        ForEach(StudioLogin.siteNames, id: \.self) { Text($0) }
                    }.onChange(of: site) { _ in input = ""; status = "" }
                    Text(StudioLogin.baseDomain(for: site) ?? "").font(.caption).foregroundColor(.secondary)
                }
                Section {
                    SecureField("粘贴自己的 Cookie 或 JSON 数组", text: $input)
                        .privacySensitive().textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("导入到 \(site)") { confirmWrite = true }.disabled(input.isEmpty)
                    Button("清除本站 Cookie", role: .destructive) { confirmClear = true }
                } footer: {
                    Text("仅写入本机内置浏览器。支持 Cookie 请求头和带域名的 Cookie-Editor JSON，最多保留 30 天。请勿混合不同网站的内容。导入后刷新网页确认是否生效。")
                }
                if !status.isEmpty { Text(status) }
            }
            .disabled(busy)
            .navigationTitle("站点登录配置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { input = ""; dismiss() }.disabled(busy) }
            .confirmationDialog("确认将登录信息写入 \(StudioLogin.baseDomain(for: site) ?? "")？", isPresented: $confirmWrite, titleVisibility: .visible) {
                Button("确认导入") { change(clear: false) }
            }
            .confirmationDialog("清除 \(site) 的 Cookie？可能需要重新登录。", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("确认清除", role: .destructive) { change(clear: true) }
            }
        }
    }
    private func change(clear: Bool) {
        busy = true
        Task { @MainActor in
            defer { busy = false; input = "" }
            let jar = WKWebsiteDataStore.default().httpCookieStore
            if clear {
                for c in await jar.allCookies() where StudioLogin.matches(c.domain, site: site) {
                    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                        jar.delete(c) { continuation.resume() }
                    }
                }
                status = "已清除本站 Cookie"
            } else {
                let list = StudioLogin.parse(input, site: site)
                guard !list.isEmpty else { status = "没有可用条目，请检查域名、格式或有效期"; return }
                for cookie in list { await jar.setCookie(cookie) }
                status = "已写入 \(list.count) 项，请打开网页检查登录状态"
            }
        }
    }
}
