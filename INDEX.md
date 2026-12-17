# 媒体魔盒（原「相册转文件夹」/ PhotoToFolder）

## iOS 3.24.0（68）· 抖音图文先预览

粘贴链接后最多并行提取两条，先展示已获取的图片，后台逐组核对实况。勾选未核对完的作品时，下载前可选择继续等待或保存当前结果。关闭预览会停止后续核对。缩略图优先使用小图，保存仍用原始链接。内存最多暂存 12 条抖音作品解析结果，有效期 45 秒。诊断日志记录预览和实况核对用时。

## iOS 3.23.1（67）· 小团子动作更新

提取时团子跟着图片左右追，成功后抱图庆祝，失败时委屈摊手，部分成功时保留图片并举手，暂停时闭眼打盹。支持系统「减弱动态效果」。模拟器单测使用应用内的绘制组件生成 24 帧预览。

## iOS 3.23.0（66）· 小团子

提取时小团子会伸手抓图片，成功后在预览页庆祝，失败时保留具体原因。导入、导出、下载、文件扫描、清理、时间修正、导入记录、实况工坊、转码、复制和工具排序共用团子反馈。系统确认框保留原样。开启「减弱动态效果」后显示静态表情。

## iOS 3.22.1（65）· 提取进度

链接预览时显示冰蓝扫描动画、多链接处理位置与等待时间。点「取消」保留输入，不影响下载队列。浏览器手动提取和多页原图读取也显示提取状态。开启「减弱动态效果」时使用系统进度指示器。

## iOS 3.22.0（64）· 冰蓝曜石

应用采用深色界面。竖屏使用悬浮导航，紧凑横屏或辅助功能大字号使用系统标签栏。长按工具卡片可置顶，排序点「完成」才保存。导入、导出勾选提供回弹反馈，开启「减弱动态效果」时取消缩放。停止全部下载前会请求确认。

网页提取和链接预览中，识别到实况时可选「实况照片」或「普通视频」。默认保留实况（相册中合成实况，文件夹中保留成对资源）；选视频时只下载动态部分，其余图片和视频不变。

内置浏览器支持 Pixiv 作品原图提取、七站独立登录配置和站内搜索。

v3.16.0 青绿色新图标和浅深色背景。工具箱支持拖动排序。导入、导出、文件夹复制和链接下载支持锁屏实时活动与灵动岛，iOS 16.1 起可用，安装时需保留并签名 MediaTransferWidget.appex。导入按项保存临时记录，继续或重试沿用原批次，撤销后复核残留。旧版本中已经缺失标识的照片不会自动删除。

v3.15.0 本地播放器全屏按实际画面选择横竖屏。上下滑动停稳后切换方向，预加载相邻视频，播放进度改为后台顺序写入。

v3.14.1 工具箱新增「修正相册时间」。选择相簿后，从原文件名查找日期比当前相册日期早至少 24 小时的项目，默认只看微信。核对后勾选并确认，可在当前页面撤销上一次修正。

v3.14.0 文件夹导入相册时优先读取 EXIF 和视频拍摄时间，缺失时默认尝试微信等文件名。只有日期时取本地中午。可选择使用文件修改时间，默认关闭。结果页显示通过文件名恢复时间的成功导入数。仅影响新导入项目。

v3.13.0 从导入结果或导入记录核对相册，支持撤销整批或所选项目。仅操作系统相册中本次创建的资产，来源文件保留。旧版合并记录与受限授权不开放撤销。

v3.12.0 重新排版相册导出、文件夹导入和链接下载。导出可按最近保存、图库或相簿选择，导入先核对来源，链接下载先预览再下载所选。

v3.11.0 链接快下和内置浏览器提取后先预览，勾选或全选后点「下载所选」。支持点击查重缩略图全屏预览。文件夹同步页左上角可按导入批次查看来源路径、筛选和集中到新相簿。旧记录按日期和来源文件夹名分组。

v3.10.0 在文件夹清理中新增「视频首帧查重」。逐张核对后确认删除图片，视频保留。日志自动保存到「文件 → 我的 iPhone → 媒体魔盒 → 诊断日志 → 运行日志.txt」，也可在工具箱右上角分享或清空。

## 用途

iOS 16+ 原生 SwiftUI 全能离线媒体管家（v3.0，桌面名「媒体魔盒」，保留原 Bundle ID 无缝覆盖升级）：采用底部 4 标签布局（**相册导出 · 文件夹同步 · 链接快下 · 工具箱**），提供苹果相册与「文件」App 双向无损互转、**U 盘/文件夹智能增量同步与原地归位整理**、**X/抖音/小红书持久化登录嗅探与一键实况/无水印快下**、以及独立 **「工具箱」（含独立 FFmpeg 视频格式转换器与相册逐字节 SHA-256 完全重复照片清理）**。

v3.7.2 将工具箱按「视频」和「照片与实况」分组，统一入口排版并精简说明。

**v3.9.2 缩略图识别修复**：重写 `FolderPhotoAppearance` 为基于 `Accelerate` 的 16×16 归一化 RGB ZNCC + 梯度相关性匹配，消除亮度/对比度/Gamma/Display P3 与 HDR 转 SDR 色彩偏移及 `brightnessBand` 漏筛；支持 1:1 居中裁剪方形缩略图匹配原图、放宽同比例轻微裁边容差（`1.13`）、放开 GIF/多帧容器及元数据缺失图兜底读取，并在预览卡片补充文件大小显示。

**v3.9.1 缩略图查重**：文件夹模式增加「同图不同尺寸」，根据画面和宽高比匹配缩略图与高清图，并排显示预览和分辨率。每组保留最高分辨率的照片，用户逐张核对并勾选低分辨率副本。

**v3.9.0 重复媒体清理**：在工具箱中选择「相册」或「文件夹」。文件夹模式递归扫描照片和视频，按大小预筛并用 SHA-256 核验，保护疑似实况照片配对。确认永久删除前每组必须留一份，删除时会重新核验内容。

## 源码与构建入口

- 工程配置：`project.yml`（XcodeGen 配置，当前版本 `3.21.0` / Build `63`，桌面显示名「媒体魔盒」，集成 Swift Package `jaywcjlove/ffmpeg-kit` `v1.7.0`，含全新青绿相片盒 1024×1024 `AppIcon.png`）
- 云编译工作流：`.github/workflows/build-ipa.yml`（GitHub Actions `macos-15` 跑 103 项单测、强制校验 `Info.plist` 显示名与内嵌框架 `@rpath` 依赖并产出 `PhotoToFolder-unsigned.ipa`）
- 应用入口：`Sources/PhotoToFolderApp.swift`、`Sources/Info.plist`
- 数据与索引：`Sources/Models/AlbumItem.swift`、`Sources/Models/ExportModels.swift`、`Sources/Models/SyncManifest.swift`（正向主索引 + `.bak` + 逐文件 `.jsonl` WAL）、`Sources/Models/ImportModels.swift`（导入目标双模式、目录布局、同名冲突策略与逐项增量状态）、`Sources/Models/ImportSyncManifest.swift`（反向导入沙盒去重索引 + 文件名/大小抗漂移查重）、`Sources/Models/DownloadModels.swift`（直链/实况下载队列与选项）、`Sources/Models/BrowserMediaModels.swift`（内置浏览器平台与嗅探媒体模型）、`Sources/Models/VideoPlayerModels.swift`（本地文件夹视频播放器条目、排序/布局与断点续播记录）
- 核心服务：
  - `Sources/Services/FolderDuplicateScanner.swift`、`Sources/Views/FolderDuplicateCleanerView.swift`（文件夹递归查重、选中副本清理与删除前复验）
  - `Sources/Services/PhotoExportService.swift`（正向：`requestData` 分片流式直写、秒级取消、单文件进度、速度/ETA、预扫描、磁盘满熔断）
  - `Sources/Services/LivePhotoStudioService.swift`（实况工坊核心引擎：任意视频截取片段+自定义封面帧制作苹果原生 Live Photo（写入 `still-image-time` 封面时间轨）、实况照片无损批量拆出静态原图与 `.mov` 视频、FFmpeg 双通调色板 `palettegen/paletteuse` 高质量 GIF 生成）
  - `Sources/Services/PhotoDuplicateScannerService.swift`（相册完全重复照片/视频极速扫描与安全清理：第 1 步按媒体类型+分辨率+精确字节大小预筛，第 2 步对疑似候选流式计算 `CryptoKit.SHA256` 逐字节核验，智能保护收藏项与最早原件，调用系统原生 `PHAssetChangeRequest.deleteAssets` 移入最近删除保留 30 天）
  - `Sources/Services/VideoTranscoderService.swift`（内置 FFmpeg/FFprobe 全格式视频引擎：串行任务队列防并发内存峰值、FFprobe 编码与 10-bit 探测、三级转换管道「无损 `-c:v copy` 换壳 → VideoToolbox `h264_videotoolbox` 硬编 → 软件 `mpeg4` 兜底」、强制重编码通用 H.264 模式、实时统计回调进度、本地预览缓存与非原生视频缩略图/时长提取）
  - `Sources/Services/PhotoImportService.swift`、`Sources/Services/FolderSyncService.swift`、`Sources/Services/MediaFileClassifier.swift`、`Sources/Services/LocalMediaThumbnailService.swift`（反向导入与文件夹增量同步：支持「苹果相册」与「另一文件夹」双目标；相册模式内置 `PhotoLibraryDuplicateIndex` 直接比对相册原文件名/精确字节大小及视频时长，无历史记录也能自动识别旧文件，并自动扫描与转码 MKV/WebM/AVI/FLV/WMV/TS/RMVB 等扩展视频；文件夹同步模式内置 `DestinationFolderIndex` 与 1 MB 分片流式复制，自动跳过已有文件、支持游离杂乱文件指纹原地归位、防循环嵌套与防意外覆盖；支持 3 列缩略图与「已有/归位/新增」角标及仅看新增筛选）
  - `Sources/Services/DirectMediaDownloadService.swift`、`Sources/Services/DownloadQueueScheduler.swift`、`Sources/Services/DirectLinkParser.swift`、`Sources/Services/DownloadDuplicateDetector.swift`、`Sources/Services/FakeVideoLinkDetector.swift`、`Sources/Services/WebPageVideoSnifferService.swift`、`Sources/Services/XPostResolver.swift`、`Sources/Services/XiaohongshuPostResolver.swift`、`Sources/Services/DouyinPostResolver.swift`、`Sources/Services/BrowserMediaSniffer.swift`、`Sources/Services/LivePhotoAssembler.swift`、`Sources/Services/DownloadHistoryStore.swift`（链接快下与内置浏览器：支持多任务并发 1–3 与下载中随时动态排队/优先插队/单任务独立停止与重试、多跳 HTML/JS/iframe/meta-refresh 外链视频包装页解包、JSON-LD/播放器配置与 `atob()` 质量评分提取、文件头魔数嗅探、FFmpeg 原生 HLS `.m3u8` 拉流无损封装 MP4、纯前端 JS 渲染页无头 `WKWebView` 被动嗅探兜底、X 推文外链视频自动追踪、X/抖音/小红书免登录与持久化登录提取、原生 Live Photo 合成与 30 天下载历史）
  - `Sources/Services/BackgroundExecutionManager.swift`（跨标签引用计数后台保活协调器：默认开启真后台长时间运行，静音混音不打断音乐/语音、修复 30 秒到期回调误掐断、支持来电/耳机中断自动续保与心跳自检，全部任务结束后自动释放不耗电）
  - `Sources/Services/LocalNotificationService.swift`（新版「媒体魔盒」分组富文本通知：带模块副标题、具体已保存文件名/目标位置摘要与线程分组）
  - `Sources/Services/AppPreferencesStore.swift`（偏好记忆与 `PendingExportSession` 断点持久化）
  - `Sources/Services/FilenameSanitizer.swift`（路径清洗、年月目录、编号命名、`.tmp_p2f_*` 残片清扫）
  - `Sources/Services/PhotoLibraryService.swift`、`Sources/Services/FolderBookmarkStore.swift`
  - `Sources/Services/FolderVideoLibraryService.swift`（本地视频播放器核心：无损多文件夹书签持久化、逐级目录树切片、同目录选集隔离、自然剧集/时间/体积/最近观看排序与 `Application Support` JSON + `UserDefaults` 双写 2,000 条断点/已看完进度持久化）
- 界面与状态：
  - `Sources/ViewModels/MainViewModel.swift`、`Sources/ViewModels/FolderImportViewModel.swift`、`Sources/ViewModels/DirectDownloadViewModel.swift`、`Sources/ViewModels/FolderVideoPlayerViewModel.swift`
  - `Sources/Views/RootTabView.swift`、`Sources/Views/ToolboxView.swift`、`Sources/Views/FolderVideoPlayerView.swift`、`Sources/Views/FolderVideoPlaybackSheet.swift`、`Sources/Views/LivePhotoStudioView.swift`、`Sources/Views/VideoConverterView.swift`、`Sources/Views/DuplicatePhotosCleanerView.swift`、`Sources/Views/UIStyleComponents.swift`、`Sources/Views/ContentView.swift`、`Sources/Views/FolderImportView.swift`、`Sources/Views/FolderMediaBrowserView.swift`、`Sources/Views/DirectDownloadView.swift`、`Sources/Views/DownloadRecordDetailSheet.swift`、`Sources/Views/XPostPreviewSheet.swift`、`Sources/Views/WebBrowserExtractorView.swift`、`Sources/Views/PlatformCookieImportSheet.swift`、`Sources/Views/CapturedMediaPickerSheet.swift`、`Sources/Views/RecentlySavedPickerView.swift`、`Sources/Views/ExportProgressSheet.swift`、`Sources/Views/ImportProgressSheet.swift`、`Sources/Views/AlbumRowView.swift`、`Sources/Views/FolderPicker.swift`、`Sources/Views/AssetPicker.swift`、`Sources/Views/PermissionView.swift`
- 单元测试：`Tests/PhotoToFolderTests.swift`（103 项核心逻辑、上下滑动切集判定/中文数字剧集自然排序/多级目录逐级钻取/同目录选集隔离/删加文件夹进度不丢/排序/筛选与转码缓存清理单测、跨标签引用计数后台保活与升级迁移、新版通知摘要、多任务动态队列/并发/插队/单任务取消、虚假/钓鱼视频链接静态与运行时拦截、双源+队列重复下载提醒、实况工坊、外链视频多模式提取/魔数嗅探、重复照片分组策略与真实 FFmpeg 换壳/强制重编/实时进度/缩略图单测）

## 原件与不可改名文件

- `project.yml`、`Sources/Info.plist`、`.github/workflows/build-ipa.yml`、`Sources/Resources/Assets.xcassets/`。

## 可重新生成的产物与缓存

- `PhotoToFolder.xcodeproj/`、`build/`、`DerivedData/`、`*.ipa`（已写入 `.gitignore`）。

## 依赖关系

- 苹果系统框架：`SwiftUI`、`Photos`、`PhotosUI`、`UIKit`、`WebKit`、`ImageIO`、`AVFoundation`、`AVKit`、`CryptoKit`、`UserNotifications`、`UniformTypeIdentifiers`。
- Swift Package 依赖：`jaywcjlove/ffmpeg-kit`（`1.7.0`，LGPL 静态/二进制 XCFramework，提供离线 FFmpeg/FFprobe 全格式视频解码、无损换壳与 VideoToolbox 硬编转码能力）。
