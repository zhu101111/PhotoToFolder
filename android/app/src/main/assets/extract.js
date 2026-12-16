(() => {
// Platform parsers adapted from Sources/Services/BrowserMediaSniffer.swift.
function safeHttpUrl(u) {
  if (!u || typeof u !== "string") return null;
  var s = u.trim();
  if (s.indexOf("//") === 0) s = "https:" + s;
  if (s.indexOf("http://") === 0 || s.indexOf("https://") === 0) return s;
  return null;
}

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
        thumbnailURL: topImgUrl,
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
        thumbnailURL: imgUrl,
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


const dy = /(^|\.)(iesdouyin|douyin)\.com$/.test(location.hostname);
const page = new URL(location.href);
const work = page.searchParams.get('modal_id') ||
  (page.pathname.match(/\/(?:video|note|slides|explore|discovery\/item)\/([a-z0-9]+)/i)||[])[1];
const raw = [], result = [], seen = new Set();
function inspect(data) {
  try { (dy ? extractFromDouyin : extractFromXhs)(data,raw,new Set()); } catch (_) {}
}
inspect(window.__INITIAL_STATE__);
inspect(window._ROUTER_DATA);
inspect(window.__NEXT_DATA__);
function parse(text) {
  if (!text || text.length > 5000000) return;
  try { inspect(JSON.parse(text)); } catch (_) {
    try { inspect(JSON.parse(decodeURIComponent(text))); } catch (_) {}
  }
}
for (const s of document.querySelectorAll('script[type="application/json"],script#RENDER_DATA,script#__NEXT_DATA__')) parse(s.textContent);
if (dy && Array.isArray(window.__pace_f)) for (const row of window.__pace_f) {
  const t = row && row[1];
  if (typeof t === 'string' && /aweme|douyinvod/.test(t)) parse(t.slice(t.indexOf('{'), t.lastIndexOf('}')+1));
}
function add(src, video, thumb) {
  if (typeof src !== 'string' || !/^(https?:)?\/\//i.test(src) || result.length >= 80) return;
  const url = new URL(src,location.href);
  if (/\.m3u8|\.m4s|audio_only|\.mp3|\.aac/i.test(url.pathname)) return;
  url.protocol='https:';
  const key = url.href.split('#')[0];
  if (seen.has(key)) return;
  seen.add(key);
  result.push({url:key,video,thumb:video ? (thumb||'') : key});
}
if (work) for (const item of raw) {
  if (!item.id.includes('_'+work+'_')) continue;
  add(item.primaryURL,item.kind==='video',item.thumbnailURL);
  if (item.pairedVideoURL) add(item.pairedVideoURL,true,item.primaryURL);
}
if (!result.length) {
  const visible = e => {const r=e.getBoundingClientRect();return r.width>=100 && r.height>=80 && r.bottom>0 && r.top<innerHeight && r.right>0 && r.left<innerWidth;};
  const v = Array.from(document.querySelectorAll('video')).filter(visible).sort((a,b)=>Number(a.paused)-Number(b.paused))[0];
  if (v) {
    add(v.currentSrc || v.src,true,v.poster);
    if (!result.length) for (const s of v.querySelectorAll('source')) add(s.src,true,v.poster);
    if (!result.length) {
      const entries = performance.getEntriesByType('resource').filter(e=>e.initiatorType==='video' && /douyinvod|xhscdn|\.mp4/i.test(e.name));
      if (entries.length) add(entries[entries.length-1].name,true,v.poster);
    }
  }
  if (!result.length && work) {
    const tag = property => document.querySelector('meta[property="og:'+property+'"]')?.content;
    add(tag('video'),true,tag('image'));
    if (!result.length) {
      for (const img of document.images) {
        if (visible(img) && img.naturalWidth>=300 && img.naturalHeight>=200 && !/avatar|emoji|logo/i.test(img.src))
          add(img.currentSrc||img.src,false);
      }
      if (!result.length) add(tag('image'),false);
    }
  }
}
return result;
})()
