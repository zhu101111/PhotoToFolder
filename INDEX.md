# 媒体魔盒开发索引

[使用与安装](README.md) · [工程配置](project.yml) · [编译工作流](.github/workflows/build-ipa.yml) · [许可范围](LICENSE)

PhotoToFolder 是面向 iPhone 和 iPad 的 SwiftUI 媒体管理工具。主干维护 iOS 应用及其实时活动扩展。应用显示名为「媒体魔盒」，保留原工程名和 Bundle ID。

## 从哪里开始

| 工作 | 界面 | 状态与服务 |
| --- | --- | --- |
| 启动、导航与授权 | [应用入口](Sources/PhotoToFolderApp.swift)、[标签栏](Sources/Views/RootTabView.swift)、[相册权限](Sources/Views/PermissionView.swift) | [相册访问](Sources/Services/PhotoLibraryService.swift) |
| 相册导出 | [导出主页](Sources/Views/ContentView.swift)、[进度与结果](Sources/Views/ExportProgressSheet.swift) | [导出状态](Sources/ViewModels/MainViewModel.swift)、[写入原件](Sources/Services/PhotoExportService.swift)、[导出索引](Sources/Models/SyncManifest.swift)、[日期解析](Sources/Services/MediaCreationDateResolver.swift) |
| 文件夹导入与复制 | [导入主页](Sources/Views/FolderImportView.swift)、[媒体预览](Sources/Views/FolderMediaBrowserView.swift)、[记录和撤销](Sources/Views/ImportHistoryView.swift) | [导入状态](Sources/ViewModels/FolderImportViewModel.swift)、[导入相册](Sources/Services/PhotoImportService.swift)、[复制文件夹](Sources/Services/FolderSyncService.swift) |
| 链接与网页 | [链接下载](Sources/Views/DirectDownloadView.swift)、[内置浏览器](Sources/Views/WebBrowserExtractorView.swift)、[内容预览](Sources/Views/XPostPreviewSheet.swift) | [下载状态](Sources/ViewModels/DirectDownloadViewModel.swift)、[队列调度](Sources/Services/DownloadQueueScheduler.swift)、[媒体保存](Sources/Services/DirectMediaDownloadService.swift) |
| 媒体处理 | [工具箱](Sources/Views/ToolboxView.swift)、[播放器](Sources/Views/FolderVideoPlayerView.swift)、[相册查重](Sources/Views/DuplicatePhotosCleanerView.swift)、[文件夹查重](Sources/Views/FolderDuplicateCleanerView.swift)、[损坏媒体清理](Sources/Views/BrokenMediaCleanerView.swift)、[按时间整理](Sources/Views/FolderTimeOrganizerView.swift)、[时间修正](Sources/Views/AlbumDateRepairView.swift)、[视频转换](Sources/Views/VideoConverterView.swift)、[实况工坊](Sources/Views/LivePhotoStudioView.swift) | [视频转码](Sources/Services/VideoTranscoderService.swift)、[实况处理](Sources/Services/LivePhotoStudioService.swift)、[文件夹查重](Sources/Services/FolderDuplicateScanner.swift)、[损坏检测](Sources/Services/BrokenMediaCleanerService.swift)、[按时间归档](Sources/Services/FolderTimeOrganizerService.swift) |
| 实时活动 | [锁屏和灵动岛](Widget/MediaTransferWidget.swift) | [共享数据](Sources/Models/TransferActivity.swift) |

## 作品链接下载

- [作品链接](Sources/Services/ArtworkLink.swift) 规范化 Pixiv、哔哩哔哩、Pinterest 和 Wallhaven 的作品地址。主页、搜索页等交给内置浏览器。解析时只接受对应站点的 HTTPS 图片地址，Pixiv 登录信息仅用于本站作品接口。
- [作品提取](Sources/Services/ArtworkResolver.swift) 使用 Pixiv 多页数据、B站图文中的相册和正文图片、Pinterest 主图以及 Wallhaven 单图接口。预览、队列、按平台分目录和下载记录沿用已有流程，新增站点的静态图保留下载格式。[预览组件](Sources/Views/MediaPreviewImage.swift) 按需带上来源地址并对大图降采样。
- Pinterest 的页面解析使用 [SwiftSoup 2.15.1](https://github.com/scinfu/SwiftSoup/tree/2.15.1)，包内随附 [MIT 许可](Sources/Resources/SwiftSoup-LICENSE.txt)。[离线解析测试](Tests/ArtworkResolverTests.swift) 覆盖混合输入、异常响应、页序及图片域名。
- 本地 build 目录下的各版界面截图和无签名安装包都是可重新构建的产物。新增版本通过 GitHub Actions 生成。

## 界面与动效

- [导航](Sources/Views/RootTabView.swift)与[双选控件](Sources/Views/UIStyleComponents.swift)用 SwiftUI 共享选中背景的动画位置，按实际绑定切换。动效节奏参考夏夏的 AI 灵感的[导航](https://xiaxia-motion.github.io/xiaxia-motion-library/#item=16-geo-nav)、[按压反馈](https://xiaxia-motion.github.io/xiaxia-motion-library/#item=16-geo-button)、[分段选择](https://xiaxia-motion.github.io/xiaxia-motion-library/#item=17-ice-tabs)与[分段进度](https://xiaxia-motion.github.io/xiaxia-motion-library/#item=17-ice-progress)。应用使用自己的插画与原生控件，无网页运行依赖。
- [工具箱](Sources/Views/ToolboxView.swift)依照已保存的顺序排列，紧凑宽度双栏、常规宽度三栏、大字单栏。末行单项占满整行。导入、导出及下载用同一操作栏，查重清理栏单独显示删除去向。

- [相册查重服务](Sources/Services/PhotoDuplicateScannerService.swift)按资源类型、完整内容及当前画面分组。[静态照片像素比对](Sources/Services/DuplicateImageFingerprint.swift)只对候选普通单帧图启用，限 2500 万像素以内的 8 位 RGB JPEG、PNG、HEIC 和 HEIF。超过限制或含辅助数据时只做原件核验。小图只用于筛选候选。[单元测试](Tests/AlbumDuplicateTests.swift)覆盖眼睛局部差异、重复保存、实况、编辑和清理保护。[模拟器样本](Sources/Services/SimulatorAlbumFixture.swift)仅在 Debug 模拟器中按测试参数写入独立相簿，可在独立测试设备上设置 `CI_ALBUM_CHECK=1` 检查真实 PhotoKit 扫描结果。

- [图片混淆](Sources/Views/ImageScramblerView.swift)在本机载入、预览和保存静态 PNG。[像素处理](Sources/Services/GilbertImage.swift)适配 [Jakub Červený 的 Gilbert 曲线](https://github.com/jakubcerveny/gilbert)，随包保留 [BSD-2-Clause 许可](Sources/Resources/Gilbert-LICENSE.txt)。[兼容性测试](Tests/GilbertImageTests.swift)使用网页实测像素顺序，并输出可供网页解混淆的 Gilbert-sample。[界面测试](Tests/UI/ImageScramblerUITests.swift)检查双向操作、预览、重置与保存入口。

- [MediaTheme.swift](Sources/Views/MediaTheme.swift) 管理亮/暗中性层级、发丝边框、微阴影、`MediaShimmerText`、任务入口与进度展示。[UIStyleComponents.swift](Sources/Views/UIStyleComponents.swift) 提供主/轮廓操作按钮、触感、选择标记和大图预览。
- [MediaMotion.swift](Sources/Views/MediaMotion.swift) 定义各功能的图形与时间轴。[DumplingFeedback.swift](Sources/Views/DumplingFeedback.swift) 负责任务结果与提示。动效需支持减弱动态效果。
- [MediaMotionTests.swift](Tests/MediaMotionTests.swift) 验证静态帧和动态帧，并输出功能动画的预览帧。模拟器的页面截图与动画帧仅供检查，发布到文档前需确认没有个人内容。
- 底部导航在 [RootTabView](Sources/Views/RootTabView.swift) 中独立占位。相册和文件夹共用[清理栏](Sources/Views/DuplicateCleanupBar.swift)。[选择保护测试](Tests/DuplicateCleanupTests.swift)检查每组保留项和容量统计，[界面测试](Tests/UI/DuplicateCleanupUITests.swift)在模拟器中打开临时图片、关闭预览并取消删除确认。构建产物 `App-screens` 中的 `Controls-*` 是单元测试渲染的组件图。模拟器能独立启动时，另有全屏示例截图和独立的界面检查步骤。检查该步骤的日志确认是否通过。
- [最近保存](Sources/Views/RecentlySavedPickerView.swift)、相册查重和导入详情共用 PhotoLibraryPreview。[文件夹浏览](Sources/Views/FolderMediaBrowserView.swift)将多选和预览分开，界面测试会验证预览返回后仍可导入已选项。

## 构建与测试

1. 在安装了 Xcode 和 XcodeGen 的 macOS 上，从仓库根目录运行 `xcodegen generate`。打开 `PhotoToFolder.xcodeproj`，选择 `PhotoToFolder` 方案和 iPhone 模拟器。
2. 等待 Swift Package Manager 解析 [FFmpegKit](https://github.com/jaywcjlove/ffmpeg-kit) 和 [SwiftSoup](https://github.com/scinfu/SwiftSoup)，按 ⌘U 运行 [Tests](Tests) 下的单元测试。部署目标、软件版本和包依赖以 [project.yml](project.yml) 为准。
3. [GitHub Actions](https://github.com/zhu101111/PhotoToFolder/actions/workflows/build-ipa.yml) 在主干代码推送后运行测试、编译设备版、校验权限声明、扩展和动态库依赖，再打包未签名 IPA。

## 文件边界

- 保留 `project.yml`、`Sources/Info.plist`、`Widget/Info.plist`、`Sources/Resources/Assets.xcassets/`、`Tests/LegacyMPEG4.avi` 和 `.github/workflows/build-ipa.yml` 的名称与路径。生成工程时不得覆盖权限声明。
- `docs/assets/` 保存自述文件引用的图标和预览图。原始素材与测试样本随源码维护。
- `PhotoToFolder.xcodeproj/`、`DerivedData/`、`build/` 内的模拟器截图、测试帧和未签名 IPA 均可按对应提交重新生成。安装时如需实时活动，保留并签名 `MediaTransferWidget.appex`。
