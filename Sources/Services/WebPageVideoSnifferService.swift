import Foundation
import WebKit

struct SniffedWebVideo: Equatable, Sendable {
    let mediaURL: URL
    let refererURL: URL
    let cookieHeader: String?
    let isHLS: Bool
}

/// Lightweight offscreen WKWebView sniffer used ONLY as a fallback when static HTML parsing
/// finds no video URL (e.g. pure client-side JS players like videy/streamable/API-hydrated video pages).
/// Read-only passive observation: never solves or bypasses CAPTCHAs or login walls.
enum WebPageVideoSnifferService {
    private static let mobileSafariUA =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    static func sniffVideo(
        at pageURL: URL,
        timeoutSeconds: TimeInterval = 10.0
    ) async -> SniffedWebVideo? {
        let session = await MainActor.run { HeadlessVideoSniffSession(pageURL: pageURL) }
        return await session.run(timeoutSeconds: timeoutSeconds)
    }

    /// Passive observer script injected at document start to capture dynamically loaded video URLs
    /// from `<video>`/`<source>`, `fetch`, `XHR`, and Performance Resource Timing.
    private static let snifferScript = #"""
    (function() {
      if (window.__p2fVideoSnifferInstalled) return;
      window.__p2fVideoSnifferInstalled = true;

      var reported = {};
      function post(kind, url) {
        if (!url || typeof url !== 'string') return;
        url = url.trim();
        if (!url || url.indexOf('blob:') === 0 || url.indexOf('data:') === 0) return;
        try { url = new URL(url, window.location.href).href; } catch (e) { return; }
        if (url.indexOf('http://') !== 0 && url.indexOf('https://') !== 0) return;
        var lower = url.toLowerCase();
        var isHls = lower.indexOf('.m3u8') !== -1;
        var isVid = isHls || lower.indexOf('.mp4') !== -1 || lower.indexOf('.mov') !== -1
          || lower.indexOf('.m4v') !== -1 || lower.indexOf('.webm') !== -1
          || lower.indexOf('/raw/?f=') !== -1 || lower.indexOf('mime=video') !== -1;
        if (!isVid) return;
        if (lower.indexOf('.mp3') !== -1 || lower.indexOf('.jpg') !== -1 || lower.indexOf('.png') !== -1 || lower.indexOf('.webp') !== -1) return;
        if (reported[url]) return;
        reported[url] = true;
        try {
          window.webkit.messageHandlers.p2fVideo.postMessage({ kind: kind, url: url, isHLS: isHls });
        } catch (e) {}
      }

      function scanTextForVideos(text) {
        if (!text || typeof text !== 'string' || text.length > 500000) return;
        var cleaned = text.replace(/\\\//g, '/').replace(/\\u002F/gi, '/').replace(/\\u0026/gi, '&');
        var re = /https?:\/\/[^\s"'<>\\`]+?(?:\.mp4|\.m3u8|\.mov|\.webm)(?:\?[^\s"'<>\\`]*)?/gi;
        var m;
        while ((m = re.exec(cleaned)) !== null) {
          post('json', m[0]);
        }
      }

      function scanDOM() {
        try {
          var bodyText = (document.documentElement && document.documentElement.innerHTML || '').slice(0, 4000).toLowerCase();
          if (bodyText.indexOf('cf-turnstile') !== -1 || bodyText.indexOf('challenges.cloudflare.com') !== -1
              || bodyText.indexOf('g-recaptcha') !== -1 || bodyText.indexOf('h-captcha') !== -1) {
            window.webkit.messageHandlers.p2fVideo.postMessage({ kind: 'challenge' });
            return;
          }
          var vids = document.querySelectorAll('video, source');
          for (var i = 0; i < vids.length; i++) {
            var el = vids[i];
            post('dom', el.currentSrc || el.src || el.getAttribute('src') || el.getAttribute('data-src'));
          }
          if (window.performance && performance.getEntriesByType) {
            var entries = performance.getEntriesByType('resource');
            for (var j = 0; j < entries.length; j++) {
              post('perf', entries[j].name);
            }
          }
        } catch (e) {}
      }

      // Hook fetch
      if (window.fetch) {
        var origFetch = window.fetch;
        window.fetch = function(input, init) {
          try {
            var reqUrl = (typeof input === 'string') ? input : (input && input.url);
            post('fetch', reqUrl);
          } catch (e) {}
          return origFetch.apply(this, arguments).then(function(resp) {
            try {
              post('fetchResp', resp.url);
              var ct = (resp.headers && resp.headers.get('content-type') || '').toLowerCase();
              if (ct.indexOf('video/') === 0 || ct.indexOf('mpegurl') !== -1) {
                post('fetchMime', resp.url);
              } else if (ct.indexOf('json') !== -1 || ct.indexOf('text/') !== -1) {
                resp.clone().text().then(scanTextForVideos).catch(function(){});
              }
            } catch (e) {}
            return resp;
          });
        };
      }

      // Hook XMLHttpRequest
      var origOpen = XMLHttpRequest.prototype.open;
      XMLHttpRequest.prototype.open = function(method, url) {
        this.__p2fUrl = url;
        post('xhr', url);
        return origOpen.apply(this, arguments);
      };
      var origSend = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.send = function() {
        this.addEventListener('load', function() {
          try {
            post('xhrLoad', this.responseURL || this.__p2fUrl);
            if (typeof this.responseText === 'string') {
              scanTextForVideos(this.responseText);
            }
          } catch (e) {}
        });
        return origSend.apply(this, arguments);
      };

      // Hook HTMLMediaElement.src setter
      try {
        var desc = Object.getOwnPropertyDescriptor(HTMLMediaElement.prototype, 'src');
        if (desc && desc.set) {
          Object.defineProperty(HTMLMediaElement.prototype, 'src', {
            configurable: true,
            get: desc.get,
            set: function(v) {
              post('mediaSrc', v);
              return desc.set.call(this, v);
            }
          });
        }
      } catch (e) {}

      document.addEventListener('DOMContentLoaded', scanDOM);
      window.addEventListener('load', scanDOM);
      setInterval(scanDOM, 900);
    })();
    """#

    @MainActor
    private final class HeadlessVideoSniffSession: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        private let pageURL: URL
        private var webView: WKWebView?
        private var continuation: CheckedContinuation<(url: URL, isHLS: Bool, referer: URL)?, Never>?
        private var timeoutTask: Task<Void, Never>?
        private var bestHLSFallback: URL?
        private var isFinished = false

        init(pageURL: URL) {
            self.pageURL = pageURL
            super.init()
        }

        func run(timeoutSeconds: TimeInterval) async -> SniffedWebVideo? {
            let captured: (url: URL, isHLS: Bool, referer: URL)? = await withCheckedContinuation { cont in
                self.continuation = cont

                let config = WKWebViewConfiguration()
                config.websiteDataStore = .default()
                config.allowsInlineMediaPlayback = true
                config.mediaTypesRequiringUserActionForPlayback = []

                let ucc = WKUserContentController()
                let script = WKUserScript(
                    source: WebPageVideoSnifferService.snifferScript,
                    injectionTime: .atDocumentStart,
                    forMainFrameOnly: false
                )
                ucc.addUserScript(script)
                ucc.add(self, name: "p2fVideo")
                config.userContentController = ucc

                let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
                wv.customUserAgent = WebPageVideoSnifferService.mobileSafariUA
                wv.navigationDelegate = self
                self.webView = wv

                var req = URLRequest(url: pageURL)
                req.timeoutInterval = timeoutSeconds
                wv.load(req)

                self.timeoutTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                    guard let self, !self.isFinished else { return }
                    if let hls = self.bestHLSFallback {
                        self.complete(with: (hls, true, self.webView?.url ?? self.pageURL))
                    } else {
                        self.complete(with: nil)
                    }
                }
            }

            guard let captured else { return nil }
            let cookieHeader = await Self.readCookies(for: [captured.url, captured.referer])
            return SniffedWebVideo(
                mediaURL: captured.url,
                refererURL: captured.referer,
                cookieHeader: cookieHeader,
                isHLS: captured.isHLS
            )
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard !isFinished, let dict = message.body as? [String: Any] else { return }
            if let kind = dict["kind"] as? String, kind == "challenge" {
                // Respect anti-bot / CAPTCHA pages immediately without attempting any bypass.
                complete(with: nil)
                return
            }
            guard let urlStr = dict["url"] as? String,
                  let url = URL(string: urlStr),
                  let scheme = url.scheme?.lowercased(),
                  (scheme == "http" || scheme == "https") else {
                return
            }
            let isHLS = (dict["isHLS"] as? Bool) ?? DirectLinkParser.isHLSURL(url)
            let currentReferer = webView?.url ?? pageURL

            if !isHLS {
                // Direct MP4/MOV/WebM wins immediately!
                complete(with: (url, false, currentReferer))
            } else if bestHLSFallback == nil {
                bestHLSFallback = url
                // Give direct MP4 2.5s to appear; otherwise resolve with the captured HLS stream.
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 2_500_000_000)
                    guard let self, !self.isFinished, let hls = self.bestHLSFallback else { return }
                    self.complete(with: (hls, true, self.webView?.url ?? self.pageURL))
                }
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if !isFinished && bestHLSFallback == nil {
                complete(with: nil)
            }
        }

        private func complete(with result: (url: URL, isHLS: Bool, referer: URL)?) {
            guard !isFinished else { return }
            isFinished = true
            timeoutTask?.cancel()
            timeoutTask = nil
            webView?.stopLoading()
            webView?.configuration.userContentController.removeScriptMessageHandler(forName: "p2fVideo")
            webView?.navigationDelegate = nil
            webView = nil
            continuation?.resume(returning: result)
            continuation = nil
        }

        private static func readCookies(for urls: [URL]) async -> String? {
            let allCookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
            let hosts = Set(urls.compactMap { $0.host?.lowercased() })
            guard !hosts.isEmpty else { return nil }
            let matched = allCookies.filter { cookie in
                let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
                return hosts.contains { host in
                    host == domain || host.hasSuffix("." + domain)
                }
            }
            guard !matched.isEmpty else { return nil }
            return matched.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
        }
    }
}
