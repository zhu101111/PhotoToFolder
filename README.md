<div align="center">
  <img src="docs/assets/icon-squircle.png" width="88" height="88" alt="媒体魔盒图标">
  <h1>媒体魔盒 · PhotoToFolder</h1>
  <p>在 iPhone 和 iPad 上备份相簿、按文件夹导入照片，也能整理视频和实况照片。</p>
  <p>
    <a href="#安装">安装</a>　·　
    <a href="#从哪里开始">使用指南</a>　·　
    <a href="#工具箱">工具箱</a>　·　
    <a href="INDEX.md">源码与构建</a>
  </p>
</div>

<p align="center">
  <a href="docs/assets/export.png"><img src="docs/assets/export.png" width="24%" alt="相册导出，选择保存位置和相簿"></a>
  <a href="docs/assets/import.png"><img src="docs/assets/import.png" width="24%" alt="文件夹导入，选择来源和目标"></a>
  <a href="docs/assets/download.png"><img src="docs/assets/download.png" width="24%" alt="链接下载，粘贴分享内容或打开内置浏览器"></a>
  <a href="docs/assets/toolbox.png"><img src="docs/assets/toolbox.png" width="24%" alt="工具箱，置顶常用工具和管理导入记录"></a>
  <br>
  <sub>iPhone 模拟器截图 · 相簿使用示例数据 · 点图放大</sub>
</p>

<details>
  <summary>查看深色模式</summary>
  <p align="center">
    <a href="docs/assets/export-dark.png"><img src="docs/assets/export-dark.png" width="32%" alt="深色模式下的相册导出"></a>
    <a href="docs/assets/toolbox-dark.png"><img src="docs/assets/toolbox-dark.png" width="32%" alt="深色模式下的工具箱"></a>
  </p>
</details>

## 从哪里开始

| 想做什么 | 在应用里这样操作 |
| --- | --- |
| 把旅行相簿备份到 U 盘 | 在 **相册导出** 里选保存位置，勾选相簿，点「导出相簿」。只需要几张时，点「最近保存」或「从图库挑选」。 |
| 把电脑整理好的照片放回相册 | 在 **文件夹导入** 里选来源，保存位置选「苹果相册」。选「按文件夹分相簿」，预览后再导入。 |
| 在两个文件夹之间复制 | 在 **文件夹导入** 里选「另一文件夹」。核对同名文件的处理方式。若选「移动目标中的已有文件」，匹配的文件会离开原位置。 |
| 保存链接里的部分图片 | 在 **链接下载** 里粘贴分享内容，选好保存位置，点「预览内容」。勾选需要的项目后点「下载所选」。识别到实况时，可选「实况照片」或「普通视频」。 |

**想保留实况照片的动态部分？** 在导出设置中打开「同时导出实况照片短片 (.mov)」。静态图和短片要一起保留，导入时才能尝试按同名配对。

**边选边看**　在「最近保存」或文件夹导入的多选模式中，点缩略图左上角的眼睛或播放图标预览。关闭预览后会保留勾选。

**导错了怎么办？** 打开「工具箱 → 导入记录与撤销」，核对批次后再撤销。撤销会从系统相册删除这次导入的对应项目，来源文件夹保持原样。

## 工具箱

长按工具卡片可置顶。点右上角的上下箭头，拖动工具后点「完成」保存顺序。

- **本地播放器** 直接打开文件夹里的视频，支持连续播放和断点续播。
- **重复清理** 扫描后点「预览」查看照片或播放视频。文件夹中点文件名勾选副本，相册中点缩略图勾选。自动保护同名实况配对（照片 + MOV/MP4 短片），每组至少保留一份。相册项目会移到「最近删除」，文件夹中的副本会永久删除。
- **损坏媒体清理** 扫描无法打开、空文件、截断或伪装后缀的残缺图片与视频，预览核对后一键清理。
- **按时间整理** 按渐进顺序（1. 文件本身 EXIF / QuickTime 拍摄时间 → 2. 文件名日期时间戳 → 3. 文件下标时间）归档到各文件真实 `年份/月份` 或 `年份-月份`（支持实况配对保护与一键撤销）。
- **修正相册时间** 从文件名推算拍摄日期，对照原日期后选择要修正的项目。
- **视频转格式** 将视频转换为 MP4，也可以指定 H.264 编码。
- **实况工坊** 用视频制作实况照片，把实况拆成原图和短片，或截取片段制作 GIF。
- **图片混淆** 打开小番茄混淆图，点「解混淆」，轻点预览放大核对，再点「保存 PNG」存入相册或文件。也可从相册选图、打开文件或拖入图片，点「混淆」生成副本。

**小番茄混淆图怎么还原？** 混淆几次就解混淆几次。「还原原图」会回到本次载入的版本。图片在本机处理，保留原文件。请使用未裁剪、未缩放的 PNG，JPEG 压缩损失无法恢复。超过 800 万像素或单边 4000 像素会缩小，动图只处理第一帧。像素重排无法保护敏感信息。

<details>
  <summary>查看功能动画示例</summary>
  <p align="center"><img src="docs/assets/motion.gif" width="610" alt="模拟器渲染的 16 组功能动画"></p>
  <p>界面跟随系统切换浅色和深色。开启「减弱动态效果」后，功能插图会保持静止。</p>
</details>

## 安装

适用于 **iOS / iPadOS 16 及以上**。需要自行签名安装。

1. 登录 GitHub，打开 [Build iOS IPA](https://github.com/zhu101111/PhotoToFolder/actions/workflows/build-ipa.yml?query=branch%3Amain+status%3Asuccess)，选择一次成功的主干构建。
2. 在页面底部的 **Artifacts** 下载 `PhotoToFolder-unsigned-ipa`，解压得到 `PhotoToFolder-unsigned.ipa`。
3. 为 IPA 签名后安装到个人设备。要在锁屏或灵动岛查看任务进度，请在签名时保留并签署 `MediaTransferWidget.appex`，设备需运行 iOS 16.1 或更高版本。

首次打开时可只授权部分照片。要读取全部相簿，请允许完全访问。提取网页内容和读取云端原件需要联网，请只保存你有权使用的内容。

项目仅供个人学习和非商业研究，禁止商用或未经许可重新分发。详见[使用协议](LICENSE)。
