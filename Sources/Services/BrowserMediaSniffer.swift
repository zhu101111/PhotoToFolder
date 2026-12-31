import Foundation
import WebKit

enum BrowserMediaSniffer {
    static let messageHandlerName = "p2fMedia"

    /// Injected at document start on the main frame. Passively clones JSON responses
    /// from X, Douyin, and Xiaohongshu official web APIs and exposes window.__p2fScanDOM().
    static let injectionScript: String = #"""
    (function() {
      var _h = (location.hostname || "").toLowerCase();
      var _p = (location.pathname || "").toLowerCase();
      // Keep login / auth / verification pages 100% untouched so native fetch/XHR stay pristine.
      if (_h.indexOf("accounts.google.") !== -1 ||
          _h.indexOf("appleid.apple.com") !== -1 ||
          _p.indexOf("/i/flow/") !== -1 ||
          _p.indexOf("/i/jf/") !== -1 ||
          _p === "/login" ||
          _p.indexOf("/login/") === 0 ||
          _p.indexOf("/account/") === 0 ||
          _p.indexOf("/oauth") === 0) {
        return;
      }
      if (window.__p2fSnifferInstalled) return;
      window.__p2fSnifferInstalled = true;

      function postBatch(items, notice) {
        if ((!items || !items.length) && !notice) return;
        try {
          if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.p2fMedia) {
            window.webkit.messageHandlers.p2fMedia.postMessage(JSON.stringify({
              pageURL: location.href,
              pageTitle: document.title || "",
              items: items || [],
              notice: notice || null
            }));
          }
        } catch (e) {}
      }

      function safeHttpUrl(u) {
        if (!u || typeof u !== "string") return null;
        var s = u.trim();
        if (s.indexOf("//") === 0) s = "https:" + s;
        if (s.indexOf("http://") === 0 || s.indexOf("https://") === 0) return s;
        return null;
      }

      // 1) X / Twitter GraphQL extractor (primary)
      function extractFromX(obj, out, visited) {
        if (!obj || typeof obj !== "object") return;
        if (visited.has(obj)) return;
        visited.add(obj);

        if (Array.isArray(obj)) {
          for (var i = 0; i < obj.length; i++) extractFromX(obj[i], out, visited);
          return;
        }

        var legacy = obj.legacy;
        if (legacy && typeof legacy === "object") {
          var mediaList = (legacy.extended_entities && legacy.extended_entities.media) ||
                          (legacy.entities && legacy.entities.media);
          if (Array.isArray(mediaList) && mediaList.length > 0) {
            var tweetId = legacy.id_str || obj.rest_id || "";
            var author = "";
            try {
              author = (obj.core && obj.core.user_results && obj.core.user_results.result &&
                        obj.core.user_results.result.legacy && obj.core.user_results.result.legacy.screen_name) || "";
            } catch (e) {}
            var text = (legacy.full_text || "").slice(0, 80);
            var createdTs = 0;
            if (legacy.created_at) {
              var parsedMs = Date.parse(legacy.created_at);
              if (!isNaN(parsedMs) && parsedMs > 946684800000) createdTs = Math.floor(parsedMs / 1000);
            }

            for (var m = 0; m < mediaList.length; m++) {
              var media = mediaList[m];
              if (!media) continue;
              var mType = (media.type || "").toLowerCase();
              var thumb = safeHttpUrl(media.media_url_https || media.media_url);
              if (mType === "video" || mType === "animated_gif") {
                var variants = [];
                var rawVars = (media.video_info && media.video_info.variants) || [];
                for (var v = 0; v < rawVars.length; v++) {
                  var vr = rawVars[v];
                  if (vr && vr.url && (!vr.content_type || vr.content_type.indexOf("mp4") !== -1)) {
                    var vu = safeHttpUrl(vr.url);
                    if (vu) variants.push({ url: vu, bitrate: vr.bitrate || 0 });
                  }
                }
                if (variants.length > 0) {
                  variants.sort(function(a, b) { return (b.bitrate || 0) - (a.bitrate || 0); });
                  out.push({
                    platform: "x",
                    kind: "video",
                    id: "x_" + tweetId + "_" + m,
                    title: text || ("X 视频 " + tweetId),
                    author: author,
                    primaryURL: variants[0].url,
                    thumbnailURL: thumb,
                    variants: variants,
                    createdAt: createdTs
                  });
                }
              } else if (thumb) {
                out.push({
                  platform: "x",
                  kind: "image",
                  id: "x_" + tweetId + "_" + m,
                  title: text || ("X 图片 " + tweetId),
                  author: author,
                  primaryURL: thumb,
                  thumbnailURL: thumb,
                  variants: [],
                  createdAt: createdTs
                });
              }
            }
          }
        }

        var keys = Object.keys(obj);
        for (var k = 0; k < keys.length; k++) {
          var val = obj[keys[k]];
          if (val && typeof val === "object") extractFromX(val, out, visited);
        }
      }

      // 2) Douyin web JSON & Live Photo extractor
      function isAudioOnlyMediaUrl(u) {
        if (!u) return false;
        return /\.(?:mp3|m4a|aac|ogg|wav)(?:$|\?)/i.test(u) || u.indexOf("ies-music") !== -1;
      }

      function douyinResourceKey(u) {
        if (!u) return null;
        try {
          var parsed = new URL(u, location.href);
          return parsed.pathname.split("~")[0] || null;
        } catch (e) {
          var noQuery = String(u).split("?")[0].split("#")[0];
          var idx = noQuery.indexOf("://");
          if (idx !== -1) {
            var slash = noQuery.indexOf("/", idx + 3);
            if (slash !== -1) noQuery = noQuery.slice(slash);
          }
          return noQuery.split("~")[0] || null;
        }
      }

      function isDouyinVideoHostUrl(u) {
        if (!u || isAudioOnlyMediaUrl(u)) return false;
        try {
          var parsed = new URL(u, location.href);
          if (parsed.protocol !== "https:" && parsed.protocol !== "http:") return false;
          var h = parsed.hostname.toLowerCase();
          return /(^|\.)(douyinvod\.com|bytecdn\.cn|douyin\.com|douyinvideo\.net|zjcdn\.com|snssdk\.com|iesdouyin\.com|amemv\.com|bytedance\.com|bytevcloudapi\.com)$/.test(h);
        } catch (e) {
          return false;
        }
      }

      function pickFirstValidUrl(list) {
        if (!Array.isArray(list)) return null;
        for (var i = 0; i < list.length; i++) {
          var u = safeHttpUrl(list[i]);
          if (u) return u.replace("playwm", "play");
        }
        return null;
      }

      function pickBestDouyinVideoUrl(rawList) {
        if (!Array.isArray(rawList) || rawList.length === 0) return null;
        var seen = new Set();
        var cleaned = [];
        for (var i = 0; i < rawList.length; i++) {
          var u = safeHttpUrl(rawList[i]);
          if (!u || isAudioOnlyMediaUrl(u)) continue;
          u = u.replace("playwm", "play");
          if (!seen.has(u)) {
            seen.add(u);
            cleaned.push(u);
          }
        }
        if (cleaned.length === 0) return null;
        for (var j = 0; j < cleaned.length; j++) {
          if (/(douyinvod\.com|bytecdn\.cn|zjcdn\.com|douyinvideo\.net)/i.test(cleaned[j])) {
            return cleaned[j];
          }
        }
        return cleaned[0];
      }

      function collectVideoUrlsFromNode(node, outList, budgetRef) {
        if (!node || budgetRef.n <= 0) return;
        budgetRef.n -= 1;
        if (typeof node === "string") {
          var u = safeHttpUrl(node);
          if (u && !isAudioOnlyMediaUrl(u)) outList.push(u);
          return;
        }
        if (Array.isArray(node)) {
          for (var i = 0; i < node.length; i++) collectVideoUrlsFromNode(node[i], outList, budgetRef);
          return;
        }
        if (typeof node === "object") {
          if (node.url_list) collectVideoUrlsFromNode(node.url_list, outList, budgetRef);
          if (node.urlList) collectVideoUrlsFromNode(node.urlList, outList, budgetRef);
          if (node.src) collectVideoUrlsFromNode(node.src, outList, budgetRef);
          if (node.url) collectVideoUrlsFromNode(node.url, outList, budgetRef);
        }
      }

      function collectDouyinVodUrlsDeep(node, outList, budgetRef) {
        if (!node || budgetRef.n <= 0) return;
        budgetRef.n -= 1;
        if (typeof node === "string") {
          var u = safeHttpUrl(node);
          if (u && !isAudioOnlyMediaUrl(u) && /(douyinvod\.com|bytecdn\.cn|douyinvideo\.net|zjcdn\.com)/i.test(u)) {
            outList.push(u);
          }
          return;
        }
        if (Array.isArray(node)) {
          for (var i = 0; i < node.length; i++) collectDouyinVodUrlsDeep(node[i], outList, budgetRef);
          return;
        }
        if (typeof node === "object") {
          var keys = Object.keys(node);
          for (var k = 0; k < keys.length; k++) {
            var key = keys[k];
            if (key === "cover" || key === "origin_cover" || key === "dynamic_cover") continue;
            collectDouyinVodUrlsDeep(node[key], outList, budgetRef);
          }
        }
      }

      function extractDouyinLiveVideoUrl(record) {
        if (!record || typeof record !== "object") return null;
        var candidates = [];
        var budget = { n: 260 };
        var v = record.video || (record.live_photo_info && record.live_photo_info.video) || (record.livePhotoInfo && record.livePhotoInfo.video);
        if (v && typeof v === "object") {
          var brList = Array.isArray(v.bit_rate) ? v.bit_rate : (Array.isArray(v.bitRate) ? v.bitRate : (Array.isArray(v.bitRateList) ? v.bitRateList : null));
          if (brList && brList.length > 0) {
            var sortedBr = brList.slice().sort(function(a, b) {
              return ((b && (b.bit_rate || b.bitRate)) || 0) - ((a && (a.bit_rate || a.bitRate)) || 0);
            });
            for (var b = 0; b < sortedBr.length; b++) {
              var br = sortedBr[b];
              if (br && typeof br === "object") {
                collectVideoUrlsFromNode(br.play_addr || br.playAddr, candidates, budget);
              }
            }
          }
          collectVideoUrlsFromNode(v.play_addr, candidates, budget);
          collectVideoUrlsFromNode(v.playAddr, candidates, budget);
          collectVideoUrlsFromNode(v.play_addr_h264, candidates, budget);
          collectVideoUrlsFromNode(v.play_addr_265, candidates, budget);
          collectVideoUrlsFromNode(v.play_addr_lowbr, candidates, budget);
          collectVideoUrlsFromNode(v.download_addr, candidates, budget);
          collectVideoUrlsFromNode(v.downloadAddr, candidates, budget);
          if (candidates.length === 0) {
            collectDouyinVodUrlsDeep(v, candidates, { n: 180 });
          }
        }
        collectVideoUrlsFromNode(record.live_photo_url || record.livePhotoUrl || record.video_url || record.videoUrl || record.live_url_list || record.live_url, candidates, budget);
        return pickBestDouyinVideoUrl(candidates);
      }

      function extractDouyinImageUrlList(img) {
        if (!img || typeof img !== "object") return [];
        var sources = [
          img.url_list,
          img.urlList,
          img.download_url_list,
          img.downloadUrlList,
          img.display_image && (img.display_image.url_list || img.display_image.urlList),
          img.displayImage && (img.displayImage.urlList || img.displayImage.url_list),
          img.imageUrl ? [img.imageUrl] : null,
          img.originUrl ? [img.originUrl] : null
        ];
        var out = [];
        for (var i = 0; i < sources.length; i++) {
          if (Array.isArray(sources[i])) {
            for (var j = 0; j < sources[i].length; j++) {
              if (typeof sources[i][j] === "string") out.push(sources[i][j]);
            }
          }
        }
        return out;
      }

      function douyinPreviewURL(img, fallback) {
        var thumb = img.thumbnail || img.thumb_image || img.thumbImage || img.display_image || img.displayImage;
        return (thumb && pickFirstValidUrl(extractDouyinImageUrlList(thumb))) || fallback;
      }

      function extractDouyinAweme(aweme, out) {
        if (!aweme || typeof aweme !== "object") return;
        var awemeId = String(aweme.aweme_id || aweme.awemeId || "");
        var desc = (aweme.desc || "").slice(0, 80);
        var author = (aweme.author && (aweme.author.nickname || aweme.author.nickName)) || "";
        var dyCreated = Number(aweme.create_time || aweme.createTime || 0) || 0;
        if (dyCreated > 1000000000000) dyCreated = Math.floor(dyCreated / 1000);

        // Single-image Live Photo format: aweme.image_info.live_photo
        var imageInfo = aweme.image_info || aweme.imageInfo;
        var topLive = imageInfo && (imageInfo.live_photo || imageInfo.livePhoto);
        if (topLive && typeof topLive === "object") {
          var topImgObj = topLive.image || (Array.isArray(aweme.images) ? aweme.images[0] : null);
          var topImgUrl = topImgObj ? pickFirstValidUrl(extractDouyinImageUrlList(topImgObj)) : null;
          var topLiveUrl = extractDouyinLiveVideoUrl(topLive);
          if (topImgUrl && topLiveUrl) {
            out.push({
              platform: "douyin",
              kind: "livePhoto",
              id: "dy_" + awemeId + "_img_0",
              title: desc || "抖音实况 1",
              author: author,
              primaryURL: topImgUrl,
              pairedVideoURL: topLiveUrl,
              thumbnailURL: douyinPreviewURL(topImgObj, topImgUrl),
              variants: [],
              createdAt: dyCreated
            });
            return;
          }
        }

        // Image / LivePhoto post (image_post_info.images or images or imageList)
        var postInfo = aweme.image_post_info || aweme.imagePostInfo;
        var imgs = (postInfo && Array.isArray(postInfo.images) && postInfo.images.length > 0)
          ? postInfo.images
          : (Array.isArray(aweme.images) ? aweme.images : (Array.isArray(aweme.imageList) ? aweme.imageList : null));
        if (imgs && imgs.length > 0) {
          for (var i = 0; i < imgs.length; i++) {
            var img = imgs[i];
            if (!img) continue;
            var imgUrl = pickFirstValidUrl(extractDouyinImageUrlList(img));
            if (!imgUrl) continue;
            var liveUrl = extractDouyinLiveVideoUrl(img);
            out.push({
              platform: "douyin",
              kind: liveUrl ? "livePhoto" : "image",
              id: "dy_" + awemeId + "_img_" + i,
              title: desc || ("抖音图文 " + (i + 1)),
              author: author,
              primaryURL: imgUrl,
              pairedVideoURL: liveUrl,
              thumbnailURL: douyinPreviewURL(img, imgUrl),
              variants: [],
              createdAt: dyCreated
            });
          }
          return;
        }

        // Video post
        var video = aweme.video;
        if (video && typeof video === "object") {
          var thumb = pickFirstValidUrl((video.cover && (video.cover.url_list || video.cover.urlList)) || (video.origin_cover && (video.origin_cover.url_list || video.origin_cover.urlList)));
          var variants = [];
          var bitRates = Array.isArray(video.bit_rate) ? video.bit_rate : (Array.isArray(video.bitRate) ? video.bitRate : null);
          if (bitRates) {
            for (var b = 0; b < bitRates.length; b++) {
              var br = bitRates[b];
              var playObj = br && (br.play_addr || br.playAddr);
              var u = playObj ? pickBestDouyinVideoUrl(playObj.url_list || playObj.urlList || []) : null;
              if (u) {
                variants.push({
                  url: u,
                  bitrate: br.bit_rate || br.bitRate || 0,
                  label: br.gear_name || br.gearName || ""
                });
              }
            }
          }
          var fallbackPlay = video.play_addr || video.playAddr;
          var fallbackUrl = fallbackPlay ? pickBestDouyinVideoUrl(fallbackPlay.url_list || fallbackPlay.urlList || []) : null;
          if (variants.length === 0 && fallbackUrl) {
            variants.push({ url: fallbackUrl, bitrate: 0, label: "" });
          }
          if (variants.length > 0) {
            variants.sort(function(a, b) { return (b.bitrate || 0) - (a.bitrate || 0); });
            out.push({
              platform: "douyin",
              kind: "video",
              id: "dy_" + awemeId + "_vid",
              title: desc || ("抖音视频 " + awemeId),
              author: author,
              primaryURL: variants[0].url,
              thumbnailURL: thumb,
              variants: variants,
              createdAt: dyCreated
            });
          }
        }
      }

      function extractFromDouyin(obj, out, visited) {
        if (!obj || typeof obj !== "object") return;
        if (visited.has(obj)) return;
        visited.add(obj);

        if (Array.isArray(obj)) {
          for (var i = 0; i < obj.length; i++) extractFromDouyin(obj[i], out, visited);
          return;
        }
        if ((obj.aweme_id || obj.awemeId) && (obj.video || obj.images || obj.imageList || obj.image_post_info || obj.image_info)) {
          extractDouyinAweme(obj, out);
          return;
        }
        var keys = Object.keys(obj);
        for (var k = 0; k < keys.length; k++) {
          var v = obj[keys[k]];
          if (v && typeof v === "object") extractFromDouyin(v, out, visited);
        }
      }

      // 3) Xiaohongshu web JSON & __INITIAL_STATE__ extractor
      function normalizeXhsUrl(u) {
        var s = safeHttpUrl(u);
        if (!s) return null;
        if (s.indexOf("http://") === 0 && (s.indexOf("xhscdn.com") !== -1 || s.indexOf("xiaohongshu.com") !== -1)) {
          return "https://" + s.slice(7);
        }
        return s;
      }

      function pickXhsStreamUrl(stream) {
        if (!stream || typeof stream !== "object") return [];
        var list = [];
        var groups = [stream.h264, stream.h265, stream.av1];
        for (var g = 0; g < groups.length; g++) {
          var arr = groups[g];
          if (!Array.isArray(arr)) continue;
          for (var i = 0; i < arr.length; i++) {
            var s = arr[i];
            if (!s) continue;
            var u = normalizeXhsUrl(s.masterUrl || s.master_url || (Array.isArray(s.backupUrls) ? s.backupUrls[0] : null));
            if (u) {
              list.push({
                url: u,
                bitrate: s.videoBitrate || s.avgBitrate || 0,
                label: (s.width && s.height) ? (Math.min(s.width, s.height) + "p") : ""
              });
            }
          }
        }
        list.sort(function(a, b) { return (b.bitrate || 0) - (a.bitrate || 0); });
        return list;
      }

      function extractXhsNote(note, out) {
        if (!note || typeof note !== "object") return;
        var noteId = note.noteId || note.note_id || note.id || "";
        var title = (note.title || note.desc || "").slice(0, 80);
        var author = (note.user && (note.user.nickname || note.user.nickName)) || "";
        var xhsCreated = Number(note.time || note.lastUpdateTime || 0) || 0;
        if (xhsCreated > 1000000000000) xhsCreated = Math.floor(xhsCreated / 1000);
        var foundVideo = false;

        // Video note
        if (note.video && note.video.media && note.video.media.stream) {
          var vList = pickXhsStreamUrl(note.video.media.stream);
          var cover = null;
          var rawImgs = note.imageList || note.image_list;
          if (Array.isArray(rawImgs) && rawImgs.length > 0) {
            cover = normalizeXhsUrl(rawImgs[0].urlDefault || rawImgs[0].url_default || rawImgs[0].url);
          }
          if (vList.length > 0) {
            foundVideo = true;
            out.push({
              platform: "xiaohongshu",
              kind: "video",
              id: "xhs_" + noteId + "_vid",
              title: title || ("小红书视频 " + noteId),
              author: author,
              primaryURL: vList[0].url,
              thumbnailURL: cover,
              variants: vList,
              createdAt: xhsCreated
            });
          }
        }

        // Image & Live Photo note (skip cover-only imageList on pure video notes)
        var noteType = (note.type || "").toLowerCase();
        var imgList = note.imageList || note.image_list || note.imagesList;
        if (!(noteType === "video" && foundVideo) && Array.isArray(imgList) && imgList.length > 0) {
          for (var i = 0; i < imgList.length; i++) {
            var img = imgList[i];
            if (!img) continue;
            var imgUrl = normalizeXhsUrl(img.urlDefault || img.url_default || img.url || img.urlSizeLarge);
            if (!imgUrl && Array.isArray(img.infoList) && img.infoList.length > 0) {
              var lastInfo = img.infoList[img.infoList.length - 1];
              imgUrl = normalizeXhsUrl(lastInfo && lastInfo.url);
            }
            if (!imgUrl) continue;

            var liveStreamUrl = null;
            if ((img.livePhoto || img.live_photo) && img.stream) {
              var ls = pickXhsStreamUrl(img.stream);
              if (ls.length > 0) liveStreamUrl = ls[0].url;
            }

            out.push({
              platform: "xiaohongshu",
              kind: liveStreamUrl ? "livePhoto" : "image",
              id: "xhs_" + noteId + "_img_" + i,
              title: title || ("小红书图文 " + (i + 1)),
              author: author,
              primaryURL: imgUrl,
              pairedVideoURL: liveStreamUrl,
              thumbnailURL: imgUrl,
              variants: [],
              createdAt: xhsCreated
            });
          }
        }
      }

      function extractFromXhs(obj, out, visited) {
        if (!obj || typeof obj !== "object") return;
        if (visited.has(obj)) return;
        visited.add(obj);

        if (Array.isArray(obj)) {
          for (var i = 0; i < obj.length; i++) extractFromXhs(obj[i], out, visited);
          return;
        }
        if (obj.noteCard && typeof obj.noteCard === "object") {
          extractXhsNote(obj.noteCard, out);
        } else if (obj.note_card && typeof obj.note_card === "object") {
          extractXhsNote(obj.note_card, out);
        } else if ((obj.noteId || obj.note_id || obj.id) && (obj.imageList || obj.image_list || obj.video)) {
          extractXhsNote(obj, out);
          return;
        }
        var keys = Object.keys(obj);
        for (var k = 0; k < keys.length; k++) {
          var v = obj[keys[k]];
          if (v && typeof v === "object") extractFromXhs(v, out, visited);
        }
      }

      function extractDouyinFilterNotice(json) {
        if (!json || typeof json !== "object") return null;
        var hasItems = (Array.isArray(json.item_list) && json.item_list.length > 0) || (Array.isArray(json.aweme_details) && json.aweme_details.length > 0);
        if (Array.isArray(json.filter_list) && json.filter_list.length > 0 && !hasItems) {
          var first = json.filter_list[0] || {};
          var reason = first.filter_reason || first.notice || first.detail_msg || "";
          return reason ? ("抖音服务端过滤该作品：" + reason) : "抖音服务端限制该作品（如日常/隐私/仅 App 可见），网页端不返回视频";
        }
        if (json.filter_detail && (!json.aweme_detail || typeof json.aweme_detail !== "object")) {
          var msg = json.filter_detail.notice || json.filter_detail.detail_msg || json.filter_detail.filter_reason || "";
          return msg ? ("抖音服务端过滤该作品：" + msg) : "抖音服务端限制该作品（如日常/隐私/仅 App 可见），网页端不返回视频";
        }
        if (Array.isArray(json.item_list) && json.item_list.length === 0 && typeof json.status_code === "number" && json.status_code === 0) {
          return "抖音网页接口未返回该作品（常见于「日常」限时动态或隐私/仅 App 可见视频）";
        }
        return null;
      }

      function inspectJsonObjectByHost(url, json) {
        if (!json || typeof json !== "object") return;
        var host = (location.hostname || "").toLowerCase();
        var lowerUrl = (url || "").toLowerCase();
        try {
          var out = [];
          var visited = new Set();
          var notice = null;
          if (host.indexOf("x.com") !== -1 || host.indexOf("twitter.com") !== -1) {
            if (lowerUrl.indexOf("graphql") !== -1 || lowerUrl.indexOf("tweet") !== -1 || lowerUrl.indexOf("timeline") !== -1) {
              extractFromX(json, out, visited);
            }
          } else if (host.indexOf("douyin.com") !== -1 || host.indexOf("iesdouyin.com") !== -1) {
            if (lowerUrl.indexOf("aweme") !== -1 || lowerUrl.indexOf("feed") !== -1 || lowerUrl.indexOf("detail") !== -1 || lowerUrl.indexOf("iteminfo") !== -1 || lowerUrl.indexOf("slides") !== -1 || lowerUrl.indexOf("reflow") !== -1) {
              extractFromDouyin(json, out, visited);
              if (out.length === 0 && (lowerUrl.indexOf("iteminfo") !== -1 || lowerUrl.indexOf("aweme/detail") !== -1 || lowerUrl.indexOf("slidesinfo") !== -1)) {
                notice = extractDouyinFilterNotice(json);
              }
            }
          } else if (host.indexOf("xiaohongshu.com") !== -1) {
            if (lowerUrl.indexOf("feed") !== -1 || lowerUrl.indexOf("note") !== -1) {
              extractFromXhs(json, out, visited);
            }
          }
          if (out.length > 0 || notice) postBatch(out, notice);
        } catch (e) {}
      }

      function inspectJsonByHost(url, text) {
        if (!text || text.length < 20) return;
        try {
          var json = JSON.parse(text);
          inspectJsonObjectByHost(url, json);
        } catch (e) {}
      }

      // Hook fetch passively
      var origFetch = window.fetch;
      if (typeof origFetch === "function") {
        window.fetch = function(input, init) {
          var reqUrl = (typeof input === "string") ? input : (input && input.url) || "";
          return origFetch.apply(this, arguments).then(function(resp) {
            try {
              var ct = (resp.headers && resp.headers.get("content-type")) || "";
              if (ct.indexOf("json") !== -1) {
                resp.clone().text().then(function(txt) {
                  inspectJsonByHost(reqUrl, txt);
                }).catch(function() {});
              }
            } catch (e) {}
            return resp;
          });
        };
      }

      // Hook XMLHttpRequest passively
      var origOpen = XMLHttpRequest.prototype.open;
      var origSend = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.open = function(method, url) {
        this.__p2fUrl = url || "";
        return origOpen.apply(this, arguments);
      };
      XMLHttpRequest.prototype.send = function() {
        this.addEventListener("load", function() {
          try {
            if (this.responseType === "" || this.responseType === "text") {
              var ct = this.getResponseHeader("content-type") || "";
              if (ct.indexOf("json") !== -1 || (this.responseText && this.responseText.charAt(0) === "{")) {
                inspectJsonByHost(this.__p2fUrl || "", this.responseText);
              }
            } else if (this.responseType === "json" && this.response) {
              inspectJsonObjectByHost(this.__p2fUrl || "", this.response);
            }
          } catch (e) {}
        });
        return origSend.apply(this, arguments);
      };

      // Manual DOM + SSR State scanner invoked when user taps "Extract"
      window.__p2fScanDOM = function() {
        var out = [];
        var host = (location.hostname || "").toLowerCase();

        // Check Xiaohongshu SSR state
        try {
          if (host.indexOf("xiaohongshu.com") !== -1 && window.__INITIAL_STATE__) {
            extractFromXhs(window.__INITIAL_STATE__, out, new Set());
          }
        } catch (e) {}

        // Check Douyin RENDER_DATA, _ROUTER_DATA, application/json SSR scripts & Live Photo slide pairing
        var pairedDomImages = new Set();
        var pairedDomVideos = new Set();
        try {
          if (host.indexOf("douyin.com") !== -1 || host.indexOf("iesdouyin.com") !== -1) {
            var currentWorkId = "";
            try {
              var locUrl = new URL(location.href);
              currentWorkId = locUrl.searchParams.get("modal_id") || "";
              if (!currentWorkId) {
                var pathMatch = locUrl.pathname.match(/\/(?:note|video|slides)\/(\d+)/);
                if (pathMatch) currentWorkId = pathMatch[1];
              }
            } catch (e) {}

            var liveMap = Object.create(null);
            function registerLiveUrlsInObject(rootObj) {
              if (!rootObj || typeof rootObj !== "object") return;
              var queue = [rootObj];
              var budget = 30000;
              var seenObjs = new Set();
              while (queue.length > 0 && budget-- > 0) {
                var node = queue.pop();
                if (!node || typeof node !== "object" || seenObjs.has(node)) continue;
                seenObjs.add(node);
                var nid = node.aweme_id || node.awemeId;
                if (currentWorkId && nid && String(nid) !== currentWorkId) continue;
                var liveUrl = extractDouyinLiveVideoUrl(node);
                if (liveUrl) {
                  var imgUrls = extractDouyinImageUrlList(node);
                  for (var ui = 0; ui < imgUrls.length; ui++) {
                    var rk = douyinResourceKey(imgUrls[ui]);
                    if (rk && !liveMap[rk]) liveMap[rk] = liveUrl;
                  }
                }
                if (Array.isArray(node)) {
                  for (var ai = 0; ai < node.length; ai++) {
                    if (node[ai] && typeof node[ai] === "object") queue.push(node[ai]);
                  }
                } else {
                  var nkeys = Object.keys(node);
                  for (var ki = 0; ki < nkeys.length; ki++) {
                    var nv = node[nkeys[ki]];
                    if (nv && typeof nv === "object") queue.push(nv);
                  }
                }
              }
            }

            var jsonScripts = document.querySelectorAll('script[type="application/json"], script#RENDER_DATA, script#__NEXT_DATA__');
            for (var si = 0; si < jsonScripts.length; si++) {
              var txt = jsonScripts[si].textContent || "";
              if (!txt || txt.length > 5000000) continue;
              var parsedScript = null;
              try { parsedScript = JSON.parse(txt); } catch (e1) {
                try { parsedScript = JSON.parse(decodeURIComponent(txt)); } catch (e2) {}
              }
              if (parsedScript && typeof parsedScript === "object") {
                extractFromDouyin(parsedScript, out, new Set());
                registerLiveUrlsInObject(parsedScript);
              }
            }
            if (window._ROUTER_DATA && typeof window._ROUTER_DATA === "object") {
              extractFromDouyin(window._ROUTER_DATA, out, new Set());
              registerLiveUrlsInObject(window._ROUTER_DATA);
            }
            // Scan Next.js/Modern.js React flight payloads (self.__pace_f) used by desktop douyin.com/note/ SSR
            if (Array.isArray(window.__pace_f)) {
              for (var pf = 0; pf < window.__pace_f.length; pf++) {
                var entry = window.__pace_f[pf];
                if (!Array.isArray(entry) || typeof entry[1] !== "string") continue;
                var chunk = entry[1];
                if (chunk.indexOf("douyinvod") === -1 && chunk.indexOf("aweme_detail") === -1 && chunk.indexOf("aweme_images") === -1) continue;
                var startBrace = chunk.indexOf("{");
                var endBrace = chunk.lastIndexOf("}");
                if (startBrace !== -1 && endBrace > startBrace) {
                  try {
                    var parsedFlight = JSON.parse(chunk.slice(startBrace, endBrace + 1));
                    extractFromDouyin(parsedFlight, out, new Set());
                    registerLiveUrlsInObject(parsedFlight);
                  } catch (e3) {}
                }
              }
            }

            function collectVideoCandidates(videoEl) {
              var list = [];
              if (!videoEl) return list;
              if (videoEl.currentSrc) list.push(videoEl.currentSrc);
              if (videoEl.src) list.push(videoEl.src);
              var sources = videoEl.querySelectorAll("source[src]");
              for (var s = 0; s < sources.length; s++) {
                var su = sources[s].getAttribute("src") || sources[s].src;
                if (su) list.push(su);
              }
              var filtered = [];
              for (var fi = 0; fi < list.length; fi++) {
                var clean = safeHttpUrl(list[fi]);
                if (clean && clean.indexOf("blob:") !== 0 && isDouyinVideoHostUrl(clean)) {
                  filtered.push(clean);
                }
              }
              return filtered;
            }

            function isDouyinGalleryImageUrl(u) {
              if (!u) return false;
              if (/avatar|aweme-avatar|pcweb_cover|emoji|emoticon/i.test(u)) return false;
              return u.indexOf("biz_tag=aweme_images") !== -1 || u.indexOf("tplv-dy-aweme-images") !== -1;
            }

            // Pick active scope for Douyin note/feed so we don't mix recommended sidebar items
            var dyScope = document;
            if (currentWorkId) {
              var activeFeeds = document.querySelectorAll('[data-e2e="feed-active-video"][data-e2e-vid]');
              for (var af = 0; af < activeFeeds.length; af++) {
                if (activeFeeds[af].getAttribute("data-e2e-vid") === currentWorkId) {
                  dyScope = activeFeeds[af];
                  break;
                }
              }
            }

            // Pair video[poster] matches
            var posterVideos = dyScope.querySelectorAll("video[poster]");
            for (var pv = 0; pv < posterVideos.length; pv++) {
              var pk = douyinResourceKey(posterVideos[pv].poster);
              var pUrls = collectVideoCandidates(posterVideos[pv]);
              var pBest = pickBestDouyinVideoUrl(pUrls);
              if (pk && pBest && !liveMap[pk]) liveMap[pk] = pBest;
            }

            // Pair carousel slides (.dySwiperSlide / .swiper-slide) with exact 1 gallery image + 1 video
            var slides = dyScope.querySelectorAll(".dySwiperSlide, .swiper-slide");
            for (var sl = 0; sl < slides.length; sl++) {
              var slideImgs = slides[sl].querySelectorAll("img");
              var slideImgKeys = [];
              var slideImgKeySet = new Set();
              for (var sim = 0; sim < slideImgs.length; sim++) {
                var simUrl = safeHttpUrl(slideImgs[sim].currentSrc || slideImgs[sim].src);
                if (!simUrl || !isDouyinGalleryImageUrl(simUrl)) continue;
                var sk = douyinResourceKey(simUrl);
                if (sk && !slideImgKeySet.has(sk)) {
                  slideImgKeySet.add(sk);
                  slideImgKeys.push(sk);
                }
              }
              var slideVideos = slides[sl].querySelectorAll("video");
              if (slideImgKeys.length === 1 && slideVideos.length === 1) {
                var svUrls = collectVideoCandidates(slideVideos[0]);
                var svBest = pickBestDouyinVideoUrl(svUrls);
                if (svBest) {
                  liveMap[slideImgKeys[0]] = svBest;
                  for (var svu = 0; svu < svUrls.length; svu++) pairedDomVideos.add(svUrls[svu]);
                }
              }
            }

            // Collect all unique gallery images inside active scope (or full /note/ /slides/ page)
            var isNoteOrSlidesPage = /\/(?:note|slides)\//i.test(location.pathname || "");
            var galleryByKey = Object.create(null);
            var galleryOrder = [];
            var scopeImgs = dyScope.querySelectorAll("img");
            for (var gi = 0; gi < scopeImgs.length; gi++) {
              var gim = scopeImgs[gi];
              var gUrl = safeHttpUrl(gim.currentSrc || gim.src);
              if (!gUrl || !isDouyinGalleryImageUrl(gUrl)) continue;
              var gk = douyinResourceKey(gUrl);
              if (!gk) continue;
              var area = (gim.naturalWidth || gim.width || 0) * (gim.naturalHeight || gim.height || 0);
              if (!galleryByKey[gk]) {
                galleryOrder.push(gk);
                galleryByKey[gk] = { url: gUrl, area: area };
              } else if (area > galleryByKey[gk].area) {
                galleryByKey[gk] = { url: gUrl, area: area };
              }
            }

            // Single-slide fallback on /note/ or /slides/ when player DOM omits .dySwiperSlide wrapper
            if (isNoteOrSlidesPage && galleryOrder.length === 1 && !liveMap[galleryOrder[0]]) {
              var scopeVideos = dyScope.querySelectorAll("video");
              var uniqueVidUrls = [];
              var uniqueVidKeySet = new Set();
              var allFoundCandidates = [];
              for (var sv = 0; sv < scopeVideos.length; sv++) {
                var cands = collectVideoCandidates(scopeVideos[sv]);
                var best = pickBestDouyinVideoUrl(cands);
                if (best) {
                  var vk = douyinResourceKey(best) || best;
                  if (!uniqueVidKeySet.has(vk)) {
                    uniqueVidKeySet.add(vk);
                    uniqueVidUrls.push(best);
                  }
                  for (var ci = 0; ci < cands.length; ci++) allFoundCandidates.push(cands[ci]);
                }
              }
              if (uniqueVidUrls.length === 1) {
                liveMap[galleryOrder[0]] = uniqueVidUrls[0];
                for (var ac = 0; ac < allFoundCandidates.length; ac++) pairedDomVideos.add(allFoundCandidates[ac]);
              }
            }

            // Emit paired Live Photo / gallery items for Douyin note/slides
            var pageCleanTitle = (document.title || "").replace(/\s*-\s*抖音.*$/, "").trim();
            for (var go = 0; go < galleryOrder.length; go++) {
              var gKey = galleryOrder[go];
              var gEntry = galleryByKey[gKey];
              var pairedVid = liveMap[gKey] || null;
              if (!pairedVid && !isNoteOrSlidesPage) continue;
              pairedDomImages.add(gEntry.url);
              if (pairedVid) pairedDomVideos.add(pairedVid);
              out.push({
                platform: "douyin",
                kind: pairedVid ? "livePhoto" : "image",
                id: currentWorkId ? ("dy_" + currentWorkId + "_slide_" + go) : ("dom_live_" + go),
                title: pageCleanTitle || (pairedVid ? ("抖音实况 " + (go + 1)) : ("抖音图文 " + (go + 1))),
                author: "",
                primaryURL: gEntry.url,
                pairedVideoURL: pairedVid,
                thumbnailURL: gEntry.url,
                variants: []
              });
            }
          }
        } catch (e) {}

        // Fallback DOM <video> & large <img> scan
        try {
          var videos = document.querySelectorAll("video");
          for (var i = 0; i < videos.length; i++) {
            var v = videos[i];
            var vCandidates = [];
            if (v.currentSrc) vCandidates.push(v.currentSrc);
            if (v.src) vCandidates.push(v.src);
            var sourceEls = v.querySelectorAll("source[src]");
            for (var se = 0; se < sourceEls.length; se++) {
              var sAttr = sourceEls[se].getAttribute("src") || sourceEls[se].src;
              if (sAttr) vCandidates.push(sAttr);
            }
            var src = pickBestDouyinVideoUrl(vCandidates);
            if (src && src.indexOf("blob:") !== 0 && !pairedDomVideos.has(src)) {
              out.push({
                platform: "",
                kind: "video",
                id: "dom_vid_" + src,
                title: document.title || "页面视频",
                author: "",
                primaryURL: src,
                thumbnailURL: safeHttpUrl(v.poster),
                variants: []
              });
            }
          }

          document.querySelectorAll('meta[property="og:image"],meta[name="twitter:image"],video[poster]').forEach(function(el) {
            try {
              var cover = safeHttpUrl(new URL(el.content || el.poster, document.baseURI).href);
              if (!cover || pairedDomImages.has(cover)) return;
              pairedDomImages.add(cover);
              out.push({platform:"",kind:"image",id:"dom_img_"+cover,title:"网页封面",author:"",primaryURL:cover,thumbnailURL:cover,variants:[]});
            } catch(e) {}
          });
          var imgs = document.querySelectorAll("img");
          for (var j = 0; j < imgs.length; j++) {
            var im = imgs[j];
            var w = im.naturalWidth || im.width || 0;
            var h = im.naturalHeight || im.height || 0;
            if (w < 240 && h < 240) continue;
            var iu = safeHttpUrl(im.currentSrc || im.src);
            // Prefer the largest explicitly published srcset candidate, retaining signed URLs.
            if (iu && (iu.indexOf(".pinimg.com/") >= 0 || iu.indexOf(".hdslb.com/") >= 0)) {
              try {
                var best = 0;
                (im.srcset || "").split(",").forEach(function(part) {
                  var bits = part.trim().split(/ +/);
                  var rank = parseFloat(bits[1]);
                  var full = new URL(bits[0], document.baseURI);
                  if (rank > best && full.protocol === "https:" && (full.hostname.endsWith(".pinimg.com") || full.hostname.endsWith(".hdslb.com"))) {
                    best = rank; iu = full.href;
                  }
                });
              } catch(e) {}
            }
            if (!iu || pairedDomImages.has(iu)) continue;
            if (iu.indexOf("profile_images") !== -1 || iu.indexOf("emoji") !== -1 || iu.indexOf("avatar") !== -1 || iu.indexOf("pcweb_cover") !== -1) continue;
            out.push({
              platform: "",
              kind: "image",
              id: "dom_img_" + iu,
              title: document.title || "页面图片",
              author: "",
              primaryURL: iu,
              thumbnailURL: iu,
              variants: []
            });
          }
        } catch (e) {}

        if (out.length > 0) postBatch(out);
        return out.length;
      };

      // In-page authenticated detail fetch signed natively by Douyin's own bdms/secsdk runtime
      window.__p2fFetchDouyinDetail = function(awemeId) {
        try {
          if (!awemeId || window.__p2fDetailFetchedId === awemeId) return false;
          var host = (location.hostname || "").toLowerCase();
          if (host.indexOf("douyin.com") === -1) return false;
          window.__p2fDetailFetchedId = awemeId;
          var detailUrl = "/aweme/v1/web/aweme/detail/?device_platform=webapp&aid=6383&channel=channel_pc_web&pc_client_type=1&publish_video_strategy_type=2&aweme_id=" + encodeURIComponent(awemeId);
          window.fetch(detailUrl, { credentials: "include" }).then(function(resp) {
            return resp.text();
          }).then(function(txt) {
            inspectJsonByHost(detailUrl, txt);
          }).catch(function() {});
          return true;
        } catch (e) {
          return false;
        }
      };
    })();
    """#

    // MARK: - Swift Payload Decoder (pure static for unit testing)

    static func decodeCapturedNotice(jsonString: String) -> String? {
        guard let data = jsonString.data(using: .utf8),
              let envelope = try? JSONDecoder().decode(RawSnifferEnvelope.self, from: data),
              let notice = envelope.notice?.trimmingCharacters(in: .whitespacesAndNewlines),
              !notice.isEmpty else {
            return nil
        }
        return notice
    }

    static func decodeCapturedPayload(jsonString: String) -> [CapturedMediaItem] {
        guard let data = jsonString.data(using: .utf8),
              let envelope = try? JSONDecoder().decode(RawSnifferEnvelope.self, from: data) else {
            return []
        }

        let pageURL = envelope.pageURL.flatMap(URL.init(string:))
        let inferredPlatform = pageURL.flatMap { DirectLinkParser.detectPlatform(for: $0) }
        let pageReferer = pageURL?.absoluteString

        var results: [CapturedMediaItem] = []
        var seenPrimary = Set<String>()

        for (idx, raw) in envelope.items.enumerated() {
            guard let rawPrimaryURL = URL(string: raw.primaryURL),
                  let scheme = rawPrimaryURL.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else {
                continue
            }

            let platform = SupportedWebPlatform(rawValue: raw.platform ?? "") ?? inferredPlatform
            let pairedURL = raw.pairedVideoURL.flatMap(URL.init(string:))
            let kind: CapturedMediaKind
            if raw.kind == "livePhoto", pairedURL != nil {
                kind = .livePhoto
            } else if raw.kind == "video" {
                kind = .video
            } else {
                kind = .image
            }

            let qualityOptions: [XMediaQualityOption]
            let finalPrimaryURL: URL

            if kind == .video {
                let rawVariants: [(URL, Int?)] = (raw.variants ?? []).compactMap { v in
                    guard let u = URL(string: v.url) else { return nil }
                    return (u, v.bitrate > 0 ? v.bitrate : nil)
                }
                qualityOptions = XPostResolver.buildVideoQualityOptions(
                    variants: rawVariants,
                    fallbackURL: rawPrimaryURL,
                    fallbackWidth: nil,
                    fallbackHeight: nil
                )
                finalPrimaryURL = qualityOptions.first?.url ?? rawPrimaryURL
            } else if platform == .x || rawPrimaryURL.host?.lowercased() == "pbs.twimg.com" {
                qualityOptions = XPostResolver.imageQualityOptions(for: rawPrimaryURL)
                finalPrimaryURL = qualityOptions.first?.url ?? XPostResolver.upgradeImageToOrigQuality(rawPrimaryURL)
            } else {
                qualityOptions = [XMediaQualityOption(label: kind == .livePhoto ? "实况原件" : "原图", url: rawPrimaryURL, bitrate: nil)]
                finalPrimaryURL = rawPrimaryURL
            }

            let dedupKey = "\(kind.rawValue)::\(finalPrimaryURL.absoluteString)::\(pairedURL?.absoluteString ?? "")"
            guard !seenPrimary.contains(dedupKey) else { continue }
            seenPrimary.insert(dedupKey)

            let resolvedName = DirectLinkParser.resolveFileName(
                url: finalPrimaryURL,
                suggestedFilename: nil,
                mimeType: kind == .video ? "video/mp4" : "image/jpeg"
            ).fileName

            let prefix = platform?.rawValue ?? "web"
            let cleanAuthor = raw.author.flatMap { a -> String? in
                let c = FilenameSanitizer.sanitizeFolderName(a, fallback: "")
                return c.isEmpty ? nil : String(c.prefix(20))
            }
            let ext = (resolvedName as NSString).pathExtension
            let finalExt = ext.isEmpty ? (kind == .video ? "mp4" : "jpg") : ext
            let stem = [prefix, cleanAuthor, String(format: "%02d", idx + 1)].compactMap { $0 }.joined(separator: "_")
            let suggestedFileName = FilenameSanitizer.sanitizeFileName(
                "\(stem).\(finalExt)",
                fallbackStem: "\(prefix)_\(idx + 1)",
                fallbackExtension: finalExt
            )

            let thumbURL = raw.thumbnailURL.flatMap(URL.init(string:)) ?? (kind == .video ? nil : rawPrimaryURL)
            let referer = platform?.defaultReferer ?? pageReferer

            let publishedAt: Date? = raw.createdAt.flatMap { ts in
                let sec = ts > 1_000_000_000_000 ? ts / 1000.0 : ts
                return sec >= 946_684_800 ? Date(timeIntervalSince1970: sec) : nil
            }

            results.append(CapturedMediaItem(
                id: raw.id.isEmpty ? dedupKey : raw.id,
                platform: platform,
                kind: kind,
                title: raw.title.isEmpty ? (envelope.pageTitle ?? suggestedFileName) : raw.title,
                author: raw.author?.isEmpty == true ? nil : raw.author,
                primaryURL: finalPrimaryURL,
                pairedVideoURL: pairedURL,
                thumbnailURL: thumbURL,
                qualityOptions: qualityOptions,
                suggestedFileName: suggestedFileName,
                referer: referer,
                sourcePageURL: pageURL,
                publishedAt: publishedAt,
                capturedAt: Date()
            ))
        }

        return results
    }

    // MARK: - Cookie Extraction & Management

    @MainActor
    static func cookieHeader(for url: URL, platform: SupportedWebPlatform?) async -> String? {
        let store = WKWebsiteDataStore.default().httpCookieStore
        let allCookies = await store.allCookies()
        let host = (url.host ?? "").lowercased()
        guard url.scheme == "https", !host.isEmpty else { return nil }
        let matched = allCookies.filter { cookie in
            let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            guard !domain.isEmpty, host == domain || (cookie.domain.hasPrefix(".") && host.hasSuffix("." + domain)) else { return false }
            let path = url.path.isEmpty ? "/" : url.path
            return path == cookie.path || path.hasPrefix(cookie.path.hasSuffix("/") ? cookie.path : cookie.path + "/")
        }
        guard !matched.isEmpty else { return nil }
        return matched.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    @MainActor
    static func clearLoginData(for platform: SupportedWebPlatform) async {
        let dataStore = WKWebsiteDataStore.default()
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        let records = await dataStore.dataRecords(ofTypes: types)
        let matching = records.filter { record in
            let name = record.displayName.lowercased()
            return platform.cookieDomainSuffixes.contains { suffix in
                name == suffix || name.hasSuffix("." + suffix) || suffix.contains(name)
            }
        }
        if !matching.isEmpty {
            await dataStore.removeData(ofTypes: types, for: matching)
        }
    }

    static func isSensitiveAuthURL(_ url: URL) -> Bool {
        let host = (url.host ?? "").lowercased()
        let path = url.path.lowercased()
        if host.contains("accounts.google.") || host.contains("appleid.apple.com") {
            return true
        }
        return path.contains("/i/flow/")
            || path.contains("/i/jf/")
            || path == "/login"
            || path.hasPrefix("/login/")
            || path.hasPrefix("/account/")
            || path.hasPrefix("/oauth")
    }

    /// Parses cookies from:
    /// 1) Raw X auth_token (for X platform when no '=' present)
    /// 2) Standard "Cookie: k1=v1; k2=v2" header or multi-line "k=v" pairs (e.g. douyin-cookie.txt)
    /// 3) JSON array exported by browser extensions like Cookie-Editor ([{"name":"...","value":"..."}])
    static func parseCookiePairs(
        from rawInput: String,
        for platform: SupportedWebPlatform
    ) -> [(name: String, value: String)] {
        var trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        // Strip optional "Cookie:" header prefix
        if trimmed.lowercased().hasPrefix("cookie:") {
            trimmed = String(trimmed.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // Format 1: JSON array [{"name": "...", "value": "..."}]
        if trimmed.hasPrefix("["), let data = trimmed.data(using: .utf8),
           let jsonItems = try? JSONDecoder().decode([RawImportedCookieJSON].self, from: data) {
            var orderedKeys: [String] = []
            var map: [String: String] = [:]
            for item in jsonItems {
                let k = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
                let v = item.value.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !k.isEmpty, !v.isEmpty else { continue }
                if map[k] == nil { orderedKeys.append(k) }
                map[k] = v
            }
            return orderedKeys.compactMap { k in map[k].map { (k, $0) } }
        }

        // Format 2: "k1=v1; k2=v2" or newline-separated pairs
        if trimmed.contains("=") {
            var orderedKeys: [String] = []
            var map: [String: String] = [:]
            let tokens = trimmed.split(whereSeparator: { $0 == ";" || $0 == "\n" || $0 == "\r" })
            for token in tokens {
                let parts = token.split(separator: "=", maxSplits: 1).map {
                    String($0).trimmingCharacters(in: .whitespacesAndNewlines)
                }
                guard parts.count == 2 else { continue }
                let k = parts[0]
                let v = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                guard !k.isEmpty, !v.isEmpty, !k.contains(" ") else { continue }
                if map[k] == nil { orderedKeys.append(k) }
                map[k] = v
            }
            return orderedKeys.compactMap { k in map[k].map { (k, $0) } }
        }

        // Format 3: Raw X auth_token value
        if platform == .x {
            let clean = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            if clean.count >= 20 && !clean.contains(" ") {
                return [("auth_token", clean)]
            }
        }

        return []
    }

    static func primaryCookieDomains(for platform: SupportedWebPlatform) -> [String] {
        switch platform {
        case .x:
            return [".x.com", ".twitter.com"]
        case .douyin:
            return [".douyin.com", ".iesdouyin.com"]
        case .xiaohongshu:
            return [".xiaohongshu.com"]
        case .pixiv, .pinterest, .bilibili, .wallhaven:
            return [] // These sites use the built-in browser for sign-in.
        }
    }

    @MainActor
    static func importLoginCookies(
        pairs: [(name: String, value: String)],
        for platform: SupportedWebPlatform
    ) async -> Int {
        guard !pairs.isEmpty else { return 0 }
        let store = WKWebsiteDataStore.default().httpCookieStore
        let expires = Date().addingTimeInterval(365 * 24 * 3600)
        let domains = primaryCookieDomains(for: platform)
        var written = 0

        for domain in domains {
            for (name, value) in pairs {
                if let cookie = HTTPCookie(properties: [
                    .domain: domain,
                    .path: "/",
                    .name: name,
                    .value: value,
                    .secure: "TRUE",
                    .expires: expires
                ]) {
                    await store.setCookie(cookie)
                    written += 1
                }
            }
        }
        return written
    }
}

private struct RawImportedCookieJSON: Decodable {
    let name: String
    let value: String
}

// MARK: - Raw Sniffer JSON Models

private struct RawSnifferEnvelope: Decodable {
    let pageURL: String?
    let pageTitle: String?
    let items: [RawSnifferItem]
    let notice: String?
}

private struct RawSnifferItem: Decodable {
    let platform: String?
    let kind: String
    let id: String
    let title: String
    let author: String?
    let primaryURL: String
    let pairedVideoURL: String?
    let thumbnailURL: String?
    let variants: [RawSnifferVariant]?
    let createdAt: Double?
}

private struct RawSnifferVariant: Decodable {
    let url: String
    let bitrate: Int
    let label: String?
}
