import Foundation

struct FakeLinkAssessment: Equatable, Sendable {
    enum Verdict: Equatable, Sendable {
        case safe
        case suspicious(reason: String, isHighConfidence: Bool)
    }

    let verdict: Verdict

    var isFlagged: Bool {
        if case .suspicious = verdict { return true }
        return false
    }

    var isHighConfidenceFake: Bool {
        if case .suspicious(_, let high) = verdict { return high }
        return false
    }

    var reason: String? {
        if case .suspicious(let r, _) = verdict { return r }
        return nil
    }

    static let safe = FakeLinkAssessment(verdict: .safe)
}

/// Detects fake video / ad-cloaker / credential-phishing links that masquerade as `.mp4` / video URLs
/// (such as `ViralShortLink` / `videy.rest/xxx.mp4` ad redirectors, PropellerAds/Monetag `/4/...` traps,
/// and HTML credential-harvesting pages hidden behind `.mp4` paths).
enum FakeVideoLinkDetector {
    /// Confirmed fake-MP4 cloaker / ad-network / tracker redirector domains.
    private static let knownFakeOrAdHosts: Set<String> = [
        "videy.rest",
        "hai8g.com",
        "apiguinee.org",
        "my.rtmark.net",
        "rtmark.net",
        "propellerads.com",
        "monetag.com",
        "adsterra.com",
        "popads.net",
        "popcash.net",
        "clickadu.com",
        "hilltopads.com",
        "exoclick.com",
        "admaven.com",
        "juicyads.com",
        "evadav.com"
    ]

    /// Legitimate video/media domains that must never be flagged by generic spoofing heuristics.
    private static let trustedMediaHosts: Set<String> = [
        "videy.co", "cdn.videy.co",
        "x.com", "twitter.com", "t.co", "twimg.com", "fxtwitter.com", "vxtwitter.com",
        "douyin.com", "iesdouyin.com", "douyinvod.com", "douyinpic.com",
        "xiaohongshu.com", "xhslink.com", "xhslink.cn", "xhscdn.com",
        "aceimp.com", "catbox.moe", "streamable.com", "redgifs.com", "imgur.com",
        "youtube.com", "youtu.be", "bilibili.com", "vimeo.com"
    ]

    /// High-abuse cheap TLDs frequently used for fake `.mp4` look-alike cloakers.
    private static let highAbuseTLDs: Set<String> = [
        "rest", "cfd", "sbs", "cyou", "click", "buzz", "icu", "lol",
        "tk", "ml", "ga", "cf", "gq", "loan", "monster", "top", "xyz", "work", "cam", "lat"
    ]

    /// Popular video/social brands frequently impersonated on cheap TLDs (`videy.rest`, `twitter-video.cfd`, etc.).
    private static let impersonatedBrands: [String] = [
        "videy", "twitter", "tiktok", "douyin", "instagram", "youtube", "onlyfans", "telegram", "pornhub", "xvideo"
    ]

    // MARK: - Layer 1: Static URL Pre-Flight Assessment (instant, offline)

    static func assessURL(_ url: URL) -> FakeLinkAssessment {
        guard let host = url.host?.lowercased(), !host.isEmpty else {
            return .safe
        }
        let lowerURL = url.absoluteString.lowercased()
        let pathExt = url.pathExtension.lowercased()

        // 0. Dangerous executable / iOS profile payload disguised as media link
        let dangerousExts: Set<String> = ["mobileconfig", "apk", "exe", "msi", "scr", "bat", "dmg", "pkg"]
        if dangerousExts.contains(pathExt) {
            return FakeLinkAssessment(verdict: .suspicious(
                reason: "链接指向危险安装/描述文件（.\(pathExt)），并非视频文件",
                isHighConfidence: true
            ))
        }

        // 1. Exact or subdomain match against known fake-MP4 cloakers / ad redirectors
        if matchesAnyDomain(host: host, domainSet: knownFakeOrAdHosts) {
            return FakeLinkAssessment(verdict: .suspicious(
                reason: "已知假 .mp4 广告跳转域名（\(host)），背后并无真实视频",
                isHighConfidence: true
            ))
        }

        // Never falsely flag trusted hosts
        if matchesAnyDomain(host: host, domainSet: trustedMediaHosts) {
            return .safe
        }

        // 2. Look-alike brand spoofing on high-abuse TLDs (e.g. `videy.vip`, `videy.cfd`, `tiktok-cdn.sbs`)
        let labels = host.split(separator: ".").map(String.init)
        if let tld = labels.last, highAbuseTLDs.contains(tld) {
            let sld = labels.count >= 2 ? labels[labels.count - 2] : host
            for brand in impersonatedBrands {
                if sld == brand || sld.contains(brand) {
                    return FakeLinkAssessment(verdict: .suspicious(
                        reason: "疑似仿冒「\(brand)」的虚假视频域名（\(host)），常见于推特钓鱼或广告短链",
                        isHighConfidence: true
                    ))
                }
            }
            // Short root-level `/Ab12Cd.mp4` on high-abuse TLD (classic ViralShortLink pattern)
            let isVideoLikeExt = ["mp4", "mov", "m4v", "webm", "avi", "mkv"].contains(pathExt)
            let pathComps = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
            if isVideoLikeExt && pathComps.count == 1 {
                let stem = (pathComps[0] as NSString).deletingPathExtension
                if stem.count >= 4 && stem.count <= 10 && stem.allSatisfy({ $0.isLetter || $0.isNumber }) {
                    return FakeLinkAssessment(verdict: .suspicious(
                        reason: "高危域名后缀（.\(tld)）上的伪装 .\(pathExt) 短链，极可能是广告或钓鱼跳转",
                        isHighConfidence: false
                    ))
                }
            }
        }

        // 3. Direct PropellerAds / Monetag `/4/<digits or hex>` pattern
        if matchesAdNetworkPath(lowerURL) {
            return FakeLinkAssessment(verdict: .suspicious(
                reason: "命中广告联盟跳转路径，并非视频资源",
                isHighConfidence: true
            ))
        }

        return .safe
    }

    // MARK: - Layer 2: Runtime Response Assessment (catches brand-new unknown phishing / cloaker domains)

    static func assessRuntimeResponse(
        originalURL: URL,
        finalURL: URL,
        mimeType: String?,
        htmlSample: String?
    ) -> FakeLinkAssessment {
        // Check final redirected URL itself against static rules first!
        let finalCheck = assessURL(finalURL)
        if finalCheck.isHighConfidenceFake {
            return finalCheck
        }

        let origHost = originalURL.host?.lowercased() ?? ""
        let finalHost = finalURL.host?.lowercased() ?? ""
        let origExt = originalURL.pathExtension.lowercased()
        let origLookedLikeVideo = ["mp4", "mov", "m4v", "webm", "mkv", "avi", "flv", "ts"].contains(origExt)
        let crossDomainRedirect = !origHost.isEmpty && !finalHost.isEmpty
            && rootDomain(of: origHost) != rootDomain(of: finalHost)

        let lowerHTML = (htmlSample ?? "").lowercased()

        // 1. Cross-domain redirect to ad-network path (`/4/12345678` or `/partitial/...`)
        if crossDomainRedirect && matchesAdNetworkPath(finalURL.absoluteString.lowercased()) {
            return FakeLinkAssessment(verdict: .suspicious(
                reason: "伪装视频链接跨站跳转至广告引流域名（\(finalHost)），不含真实视频",
                isHighConfidence: true
            ))
        }

        guard !lowerHTML.isEmpty else {
            return .safe
        }

        // 2. Credential phishing page pretending to be a video (`<input type="password">`)
        let hasPasswordInput = lowerHTML.contains("type=\"password\"")
            || lowerHTML.contains("type='password'")
            || lowerHTML.contains("type=password")
        if origLookedLikeVideo && hasPasswordInput {
            return FakeLinkAssessment(verdict: .suspicious(
                reason: "伪装 .\(origExt) 链接实际打开了含密码输入框的钓鱼/登录网页（\(finalHost)），已自动拦截",
                isHighConfidence: true
            ))
        }

        // 3. Ad-cloaker / ViralShortLink / history-hijack signatures
        let cloakerSignatures = [
            "viralshortlink",
            "anti-ban cloaked",
            "my.rtmark.net",
            "rtmark.net/img.gif",
            "/partitial/",
            "propellerads",
            "monetag",
            "adsterra",
            "popads"
        ]
        if let hit = cloakerSignatures.first(where: { lowerHTML.contains($0) }) {
            return FakeLinkAssessment(verdict: .suspicious(
                reason: "页面命中已知广告伪装/劫持特征（\(hit)），背后无真实视频",
                isHighConfidence: true
            ))
        }

        // 4. Scareware / fake iOS profile / credit-card phishing lures
        let phishingKeywords = [
            ".mobileconfig",
            "your iphone is infected",
            "your device is infected",
            "您的手机已中毒",
            "输入apple id密码",
            "输入 apple id 密码",
            "输入银行卡",
            "credit card to verify",
            "verify your age with credit card"
        ]
        if let hit = phishingKeywords.first(where: { lowerHTML.contains($0) }) {
            return FakeLinkAssessment(verdict: .suspicious(
                reason: "页面包含高危钓鱼/诱导下载特征（\(hit)），已自动拦截",
                isHighConfidence: true
            ))
        }

        // 5. History hijacking (`history.pushState`) combined with decoy redirect to search engine (`google.com` / `bing.com`)
        let hasHistoryHijack = lowerHTML.contains("history.pushstate")
        let hasDecoySearchRedirect = lowerHTML.contains("www.google.com") || lowerHTML.contains("www.bing.com")
        let hasLocationRedirect = lowerHTML.contains("window.location") || lowerHTML.contains("http-equiv=\"refresh\"")
        if hasHistoryHijack && hasDecoySearchRedirect && hasLocationRedirect {
            return FakeLinkAssessment(verdict: .suspicious(
                reason: "检测到浏览器历史劫持与空跳广告壳（跳往 \(finalHost) 后导向搜索引擎），并非真实视频",
                isHighConfidence: true
            ))
        }

        // 6. Video-named URL (`.mp4`/`.mov`...) cross-domain redirected to an unrelated HTML page with decoy search redirect
        if origLookedLikeVideo && crossDomainRedirect && hasDecoySearchRedirect && hasLocationRedirect {
            return FakeLinkAssessment(verdict: .suspicious(
                reason: "伪装 .\(origExt) 链接跨站跳转到无关重定向页（\(finalHost)），不含真实视频",
                isHighConfidence: true
            ))
        }

        return .safe
    }

    // MARK: - Helpers

    private static func matchesAnyDomain(host: String, domainSet: Set<String>) -> Bool {
        if domainSet.contains(host) { return true }
        for d in domainSet {
            if host.hasSuffix("." + d) { return true }
        }
        return false
    }

    private static func rootDomain(of host: String) -> String {
        let parts = host.split(separator: ".").map(String.init)
        guard parts.count >= 2 else { return host }
        return parts.suffix(2).joined(separator: ".")
    }

    private static func matchesAdNetworkPath(_ lowerURL: String) -> Bool {
        // Matches classic PropellerAds/Monetag redirect paths like `https://example-ad.com/4/12345678` or `/4/<32-hex>`
        let pattern = #"https?://[^/]+/4/(?:\d{6,12}|[0-9a-f]{24,40})(?:[/?#]|$)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return false
        }
        let range = NSRange(location: 0, length: (lowerURL as NSString).length)
        return regex.firstMatch(in: lowerURL, range: range) != nil
    }
}
