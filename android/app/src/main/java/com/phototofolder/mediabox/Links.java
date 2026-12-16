package com.phototofolder.mediabox;

import java.net.URI;
import java.util.Locale;
import java.util.regex.*;

final class Links {
    static final String[] DY = {"douyin.com","iesdouyin.com"};
    static final String[] XHS = {"xhslink.com","xhslink.cn","xiaohongshu.com","xhs.cn"};
    static final String[] CDN = {"xhscdn.com","douyinvod.com","douyinpic.com","douyinstatic.com",
        "douyinvideo.net","byteimg.com","bytedance.com","zjcdn.com","bytecdn.cn","pstatp.com",
        "snssdk.com","amemv.com","bytevcloudapi.com","bytedance.net","bytegoofy.com","douyinliving.com"};
    static boolean matches(String raw, String... roots) {
        if (raw == null || raw.length() > 16384) return false;
        try {
            URI u = URI.create(raw);
            if (!"https".equalsIgnoreCase(u.getScheme()) || u.getHost()==null || u.getRawUserInfo()!=null ||
                (u.getPort()!=-1 && u.getPort()!=443)) return false;
            String host = u.getHost().toLowerCase(Locale.ROOT);
            for (String root : roots) if (host.equals(root) || host.endsWith("."+root)) return true;
        } catch (IllegalArgumentException ignored) {}
        return false;
    }
    static boolean page(String s) { return matches(s,DY) || matches(s,XHS); }
    static boolean media(String s) { return page(s) || matches(s,CDN); }
    static String share(String text) {
        Matcher m = Pattern.compile("(?i)https?://[a-z0-9._~:/?#@!$&'()*+,;=%-]+").matcher(text);
        while (m.find()) {
            String url=m.group().replaceFirst("(?i)^http:", "https:").replaceFirst("[.,;!)']+$","");
            if (page(url)) return url;
        }
        return null;
    }
    static String type(byte[] b, int n) {
        if (n<12) return null;
        if ((b[0]&255)==255 && (b[1]&255)==216 && (b[2]&255)==255) return "image/jpeg";
        if ((b[0]&255)==137 && b[1]=='P' && b[2]=='N' && b[3]=='G') return "image/png";
        String header=new String(b,0,12,java.nio.charset.StandardCharsets.ISO_8859_1);
        if (header.startsWith("GIF8")) return "image/gif";
        if (header.startsWith("RIFF") && header.endsWith("WEBP")) return "image/webp";
        if (header.startsWith("ftyp",4)) {
            if (header.endsWith("avif") || header.endsWith("avis")) return "image/avif";
            if (header.endsWith("heic") || header.endsWith("mif1")) return "image/heic";
            if (header.endsWith("M4A ") || header.endsWith("M4B ")) return null;
            return "video/mp4";
        }
        return null;
    }
}
