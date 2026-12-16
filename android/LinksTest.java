package com.phototofolder.mediabox;

public final class LinksTest {
    public static void main(String[] args) {
        assert "https://v.douyin.com/Ab12/".equals(Links.share("复制打开抖音 https://v.douyin.com/Ab12/ 看看"));
        assert "https://xhslink.com/a/12".equals(Links.share("笔记 http://xhslink.com/a/12。"));
        assert Links.share("https://douyin.com.example.org/xyz") == null;
        assert Links.share("https://foo@xiaohongshu.com") == null;
        assert !Links.media("https://example.org/evil.mp4");
        assert Links.media("https://sns-video.xhscdn.com/a.mp4");
        assert Links.type("<html>failed".getBytes(),12)==null;
        assert "video/mp4".equals(Links.type("0000ftypmp42".getBytes(),12));
        assert "image/webp".equals(Links.type("RIFF0000WEBP".getBytes(),12));
        System.out.println("Link and file tests passed");
    }
}