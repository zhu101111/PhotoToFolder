# 媒体魔盒 · Android 10 及以上

从抖音或小红书分享文字给媒体魔盒，或粘贴分享内容，点「提取并预览」。每次打开第一条支持的链接。也可通过两个平台入口浏览，进入作品详情后点「提取当前作品」。如需登录，在平台页面完成。

点缩略图核对内容，勾选后点「下载所选」。实况的照片和视频分开保存。图片在 Pictures/媒体魔盒/平台名，视频在 Movies/媒体魔盒/平台名。请保持应用运行直至保存完成。仅保存有权下载的内容。

每页最多返回 80 项。页面未提供可用资源时会尝试读取屏幕可见媒体，可能包含推荐内容，请核对。网页布局、登录限制、过期地址、分段流或设备不支持的编码都可能影响提取和播放。

## 本地构建

在仓库根目录运行。需要 Python 3.10+、JDK 17+、Android SDK Platform 35、Build Tools 35.0.0。ANDROID_HOME 指向 SDK，默认使用 build/android-sdk。

```
python android/build.py
```

输出 build/android-apk/MediaBox-1.0.0.apk。首次自动生成本机签名，请安全备份 android/.signing 整个目录，勿提交或分享。覆盖安装需沿用原签名。

## 离线测试

```
node android/test.js
javac -encoding UTF-8 -d build/android-apk/tests android/app/src/main/java/com/phototofolder/mediabox/Links.java android/LinksTest.java
java -ea -cp build/android-apk/tests com.phototofolder.mediabox.LinksTest
```

真机另测两个平台的短链接跳转、登录、图文多选、视频播放、取消全选、断网重试及相册文件完整性。
