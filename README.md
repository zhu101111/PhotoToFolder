<div align="center">

## 3.18.0 (60)

仅限同一台 iPhone。打开一次媒体魔盒，私人邻域 → 角色库 → 联网制卡，首次选择「我的 iPhone → 媒体魔盒 → 角色制卡」授权。URL Scheme 调起魔盒，选素材点「带回制卡页」。本机文件中转，单项 96 MB 以内。不会占用剪贴板，无需本地网络或配对。


## 3.17.1 (59)

在角色素材联动或内置浏览器菜单可按站点导入与清除本机 Cookie。支持 Pixiv、Pinterest、哔哩哔哩、抖音、小红书、X、Wikimedia。浏览器登录状态不随局域网联动发送。

## 3.17.0 (58)

Pixiv 打开作品详情提取原图，其他站点由内置浏览器选取可访问的媒体。DeepSeek 制卡需支持图片与联网工具的连接，可能产生 API 费用。


<img src="docs/assets/icon-squircle.png" width="124" height="124" alt="媒体魔盒 App Icon" />

# 媒体魔盒 · PhotoToFolder

**专为 iPhone / iPad 打造的原生离线全能媒体管家**

<p>
  <a href="https://github.com/zhu101111/PhotoToFolder/actions/workflows/build-ipa.yml">
    <img src="https://img.shields.io/github/actions/workflow/status/zhu101111/PhotoToFolder/build-ipa.yml?branch=main&style=flat-square&logo=githubactions&logoColor=white&label=Build%20IPA" alt="Build IPA" />
  </a>
  <img src="https://img.shields.io/badge/Version-v3.16.0%20(Build%2057)-006E71?style=flat-square" alt="Version v3.16.0" />
  <img src="https://img.shields.io/badge/iOS-16.0%2B-0EA5E9?style=flat-square&logo=apple&logoColor=white" alt="iOS 16.0+" />
  <img src="https://img.shields.io/badge/Swift-5%20%C2%B7%20SwiftUI-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 5 SwiftUI" />
  <a href="LICENSE">
    <img src="https://img.shields.io/badge/License-%E4%BB%85%E9%99%90%E4%B8%AA%E4%BA%BA%E5%AD%A6%E4%B9%A0%E7%A0%94%E7%A9%B6-64748B?style=flat-square" alt="Non-Commercial Personal Learning License" />
  </a>
</p>

<p>
  <a href="#功能概览">功能概览</a> ·
  <a href="#四大核心模块">四大核心模块</a> ·
  <a href="#全能工具箱">全能工具箱</a> ·
  <a href="#获取与安装-ipa">获取与安装 IPA</a> ·
  <a href="#版本更新日志">版本更新日志</a> ·
  <a href="#使用协议与免责声明">使用协议</a>
</p>

</div>

---

> [!WARNING]
> **仅供个人学习与技术研究使用（禁止商用 · 禁止二次分发）**
> 本项目及编译产物遵循 [LICENSE](LICENSE)（个人学习与非商业研究专用协议），**不属于**商业开源许可：仅限个人学习、代码研究与个人自有设备测试，严禁用于商业用途、收费代签/倒卖、上架 App Store 或公开二次打包分发。使用者须严格遵守所在地法律法规及第三方平台服务条款，一切使用风险与责任由使用者自行承担。

---

## 功能概览

<div align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/bento-dark.svg" />
    <source media="(prefers-color-scheme: light)" srcset="docs/assets/bento-light.svg" />
    <img alt="媒体魔盒四大核心模块概览" src="docs/assets/bento-light.svg" width="100%" />
  </picture>
</div>

**媒体魔盒（PhotoToFolder）** 是一款原生苹果风格（iOS 16+，适配 iPhone / iPad）的离线全能媒体工具，采用底部 **4 标签原生架构**（`相册导出` · `文件夹导入` · `链接下载` · `工具箱`），内置 **FFmpegKit** 全格式离线视音频引擎。所有处理、转码、查重与解析均在本地沙盒完成，零云端上传。

---

## 四大核心模块

### 1. 相册导出（苹果相册 → 文件 App / U 盘）

- **「最近保存」照片墙，旧图永不沉底**：首屏按「最近保存」、图库或相簿清晰选择。严格保持苹果相册原生保存/下载顺序（不按 EXIF 拍摄日期重排），刚保存的旧年份照片/视频永远排在第 1 格；支持 3 列网格自由勾选与「快选最新 10 / 30 / 50 项」。
- **灵活的目录与命名策略**：支持按 **原相簿分文件夹**、**按拍摄年月（`YYYY-MM`）** 或 **全部平铺**；支持全部 / 仅图片 / 仅视频筛选，并可选「保留原始拍摄时间」或「导出时间排序」、文件名自动加顺序编号（`0001_`），同时 100% 保留文件内部 EXIF 元数据。
- **分片流式直写与断点自愈**：基于 `PHAssetResourceManager.requestData` 分片直写（零二次压缩、4K 视频低内存），支持 **0.1 秒取消**、iCloud 下载进度、实时速度/ETA、空间预检与磁盘满自动熔断。通过逐文件 **WAL 记账**（`.photo-folder-sync.jsonl` + `.json` + `.bak`）与自动清理 `.tmp_p2f_*` 残片，断电或杀后台后首页一键续传、零重复，弱网失败项可一键重试。

### 2. 文件夹导入与增量同步（U 盘 / 文件夹 → 相册或另一文件夹）

- **双目标一键切换**：从「文件」App、iCloud 或外接 U 盘导入到 **苹果相册**，或增量同步到 **另一文件夹**，导入前先核对来源与新增/已有统计，彻底告别「文件」App 只能整目录覆盖的痛点。
- **无历史记录也能精准识别旧文件**：
  - **导入到苹果相册**：除本地去重索引外，直接比对相册内原文件名、精确字节大小与视频时长，隔空投送或重装前已导入的旧文件也能准确跳过；自动将同名静态图 + 视频配对还原为原生 **Live Photo**。
  - **同步到另一文件夹**：支持 **原地移动归位 / 仅跳过不复制 / 另存一份** 三种策略。当根目录杂乱文件被整理进新子目录或重命名后，借助精确字节大小 + 头/中/尾 64 KB `SHA-256` 快速指纹，在同盘秒级原地归位（零重拷、不留副本、保护其他已有目录）；纯新增文件走 1 MB 分片流式复制。
- **智能恢复拍摄时间**：导入相册时优先读取 EXIF 与视频拍摄时间；缺失时默认尝试从微信等原文件名中恢复日期（仅有日期时取本地中午），可选使用文件修改时间，结果页清晰统计通过文件名恢复的数量。
- **批次溯源与精准撤销**：文件夹同步页左上角可按导入批次查看来源路径、筛选并集中整理到新相簿；支持从导入结果或导入记录核对并撤销整批或所选项目（仅删除本次在系统相册中创建的资产，来源文件完整保留）。
- **不兼容视频自动识别与硬件转码**：自动标出 `.mkv` / `.webm` / `.avi` / `.flv` / `.wmv` / `.ts` / `.rmvb` 及封装在 `.mp4` 中的 VP9 / AV1 / 10-bit H.264 视频，提供一键筛选、无损换壳或 VideoToolbox 硬件转码，实时显示阶段、进度条与倍速。

### 3. 链接下载与内置浏览器嗅探

- **免登录直连解析 + 持久化内置浏览器**：
  - 支持直接粘贴 **X（Twitter）**、**抖音**、**小红书** 分享链接及各类外链视频页：X 走多级兜底解析并自动追踪推文外链视频；抖音内置无感手机版 WebKit 自动签名提取；小红书免登录拉取无水印原图/视频/实况；外链视频引擎支持最多 3 跳 HTML/JS/iframe/`atob()` 解包、文件头魔数嗅探、**FFmpeg HLS `.m3u8` 拉流无损封装 MP4** 与无头 `WKWebView` 兜底。
  - **内置持久化浏览器**：零脚本侵入登录页 + 原生 Safari UA，支持按平台一键导入 Cookie / JSON 登录态并长期保持；被动捕获页面多码率视频、原图与实况照片，下载时自动透传 `Cookie` / `Referer`。
- **先预览再勾选，原生实况自动合成**：链接快下与内置浏览器提取后均先进入预览网格，支持点击放大核对，勾选或全选后再「下载所选」；支持按平台自动分文件夹、非实况静态图无损转 `.png`、利用 `ImageIO` + `AVFoundation` 本地写入苹果 `ContentIdentifier` 直接合成 **原生 Live Photo**。
- **真多任务动态队列 + 双源防重 + 钓鱼拦截**：
  - **1 / 2 / 3 路可控并发**：下载中无需等待，随时继续粘贴或浏览器挑选追加进队列，支持单任务「优先」插队、独立停止与随时重试，底层串行锁杜绝并发重名相簿/文件冲突。
  - **双源重复下载提醒**：下载前同步核对「历史成功下载记录」与「当前目标文件夹/相册」，发现重复可一键「跳过重复，仅下新增」。
  - **虚假/钓鱼视频链接双层拦截**：离线静态层粘贴即预警伪装 `.mp4` 广告站与 `.mobileconfig`/`.apk` 危险文件；动态运行时层实时阻断跨站跳转广告联盟、历史劫持与钓鱼登录页。

---

## 全能工具箱

底部第四个标签 **「工具箱」** 按「视频」与「照片与实况」分组，右上角内置 **诊断日志** 入口：

| 分组 | 工具 | 核心能力 |
| :--- | :--- | :--- |
| **视频** | **本地视频播放器** | 无需导入相册，直接添加「文件」/ iCloud / U 盘多目录；逐级目录钻取与面包屑导航，同目录剧集隔离连播与中文剧集自然排序；采用 **3 实例温热 `AVPlayerLayer` 池** + 相邻视频预加载，全屏按实际画面自动切换横竖屏（上下滑停稳切向）；支持 `0.5x–3.0x` 倍速、512 MB 转码缓存 LRU，播放进度后台顺序双写持久化（最多 2,000 条，删加文件夹不丢失） |
| **视频** | **视频格式转换** | 基于内置 FFmpeg/FFprobe，多选任意格式视频（MKV / WebM / AVI / FLV / RMVB / TS / WMV 及异常 MP4），自动探测编码、分辨率与时长；支持「智能兼容（优先无损换壳）」与「强制重编通用 H.264 MP4」，可选存相册/文件夹/双存，实时展示进度与倍速 |
| **照片与实况** | **实况工坊** | ① **视频转实况**：任意视频截取 3–15 秒、滑动选封面帧、写入苹果原生 `ContentIdentifier` 与 `still-image-time`；② **实况无损拆分**：批量零压缩拆出静态原图与 `.mov`；③ **高清 GIF**：FFmpeg 双通调色板（`palettegen` + `paletteuse`）自选帧率与分辨率渲染 |
| **照片与实况** | **修正相册时间** | 选择相簿后从原文件名查找日期比当前相册早 ≥24 小时的项目（默认聚焦微信文件），核对后勾选批量修正，支持在当前页面一键撤销上一次修正 |
| **照片与实况** | **重复媒体清理** | 同时支持 **相册** 与 **文件夹** 模式：① 精确大小 + `CryptoKit.SHA256` 零误判去重；② 文件夹 **「同图不同尺寸」** 查重（Accelerate 16×16 归一化 RGB ZNCC + 空间梯度相关性，兼容 HDR/P3 色偏与 1:1 裁图）；③ 文件夹 **「视频首帧查重」**（核对后删重复图片保留视频）；支持点击缩略图全屏预览，保护收藏/实况/最高清原件，删除前二次复验 |
| **诊断** | **运行诊断日志** | 日志自动保存至 `文件 → 我的 iPhone → 媒体魔盒 → 诊断日志 → 运行日志.txt`，可在工具箱右上角随时查看、分享或清空 |

---

## 后台引擎与原生体验

- **跨标签真后台长时间运行**：内置引用计数后台保活引擎（默认开启，下载 / 文件夹同步 / 相册导出并发互不干扰，全部任务结束后自动释放零后台耗电）；采用纯零静音 PCM + `mixWithOthers` 混音会话，不打断音乐、视频或语音通话，具备 20 秒心跳自检与来电/蓝牙中断自动续保，同时提供纯黑低亮 **「暗屏挂机」** 模式。
- **锁屏与灵动岛进度** 支持相册导出、导入、文件夹复制与链接下载。iOS 16.1 起可用。签名时请保留并签署 MediaTransferWidget.appex，开启实时活动权限。灵动岛需要支持的机型，点击进度返回对应标签页。
- **新版分组本地通知**：带模块副标题（`媒体魔盒 · 链接快下 / 文件夹同步 / 相册导出`）、具体保存文件名与目标目录摘要，按模块自动折叠分组。
- **原生苹果交互与无损升级**：iOS 16+ 原生 `.insetGrouped` 列表、全屏双指缩放预览、分级轻触觉反馈与青绿相片盒图标；保留原 Bundle ID（`com.local.phototofolder.app`），旧版覆盖安装不丢失已登录 Cookie 与同步记录。

---

## 获取与安装 IPA

### 方式一：下载 GitHub Actions 云编译无签名 `.ipa`（推荐）

本项目已配置全自动 macOS 云构建流水线（[`.github/workflows/build-ipa.yml`](.github/workflows/build-ipa.yml)）：
1. 前往 [**Actions → Build iOS IPA**](https://github.com/zhu101111/PhotoToFolder/actions/workflows/build-ipa.yml) 打开最新一次成功构建（或查看 [Releases](https://github.com/zhu101111/PhotoToFolder/releases)）。
2. 在页面底部 **Artifacts** 中下载 `PhotoToFolder-unsigned-ipa`，解压得到 `PhotoToFolder-unsigned.ipa`。
3. 使用以下任意侧载工具安装到 iPhone / iPad：
   - **TrollStore**（巨魔商店，永久免签，推荐）
   - **SideStore** / **AltStore** / **Sideloadly**

> [!NOTE]
> **CI 自动化质量门禁**：每次推送至 `main` 会在 `macos-15` Runner 自动执行 **124 项单元测试**（覆盖相册导出、文件名日期恢复、导入撤销、播放器三路温热池与中文剧集排序、后台保活、多任务并发队列、钓鱼拦截、实况工坊、查重算法与真实 FFmpeg 转换），并强制校验内嵌 `Info.plist` 权限键、`arm64` 框架瘦身与 `@rpath` 零未解析依赖。

### 方式二：本地源码编译（需 macOS + Xcode 16+）

```bash
git clone https://github.com/zhu101111/PhotoToFolder.git
cd PhotoToFolder
brew install xcodegen
xcodegen generate
open PhotoToFolder.xcodeproj
```

在 Xcode 中选择您的个人开发证书（Signing & Capabilities）后即可直接编译运行至真机。

---

## 版本更新日志

> **最新版本 v3.16.0（Build 57）** 更新青绿相片盒图标和深浅色背景，支持工具排序、锁屏和灵动岛进度。导入中断后继续或重试沿用同一批次，撤销后重新核对相册。

<details>
<summary><b>展开查看完整历史更新记录（v3.7.2 – v3.16.0）</b></summary>

| 版本 | 更新内容 |
| :--- | :--- |
| **v3.16.0** | 工具箱排序、按压反馈和实时活动。新增导入记录临时保存与撤销后核对。 |
| **v3.15.0** | 本地播放器全屏按实际画面选择横竖屏；上下滑动停稳后切换方向，预加载相邻视频，播放进度改为后台顺序写入。 |
| **v3.14.1** | 工具箱新增「修正相册时间」：选择相簿后从原文件名查找早于当前相册日期 ≥24 小时的项目（默认只看微信），核对勾选后批量修正，支持当前页撤销上一次修正。 |
| **v3.14.0** | 文件夹导入相册时优先读取 EXIF 与视频拍摄时间，缺失时默认尝试微信等文件名（仅有日期时取本地中午），可选使用文件修改时间（默认关闭）；结果页显示通过文件名恢复时间的成功导入数（仅影响新导入项目）。 |
| **v3.13.0** | 支持从导入结果或导入记录核对相册，并撤销整批或所选项目（仅操作系统相册中本次创建的资产，保留源文件；旧版合并记录与受限授权不开放撤销）。 |
| **v3.12.0** | 重新排版相册导出、文件夹导入与链接下载首屏：导出可按最近保存、图库或相簿选择，导入先核对来源，链接下载先预览再下载所选。 |
| **v3.11.0** | 链接快下与内置浏览器提取后先预览，勾选或全选后点击「下载所选」；支持点击查重缩略图全屏预览；文件夹同步页左上角可按导入批次查看来源路径、筛选并集中到新相簿（旧记录按日期与来源文件夹名分组）。 |
| **v3.10.0** | 文件夹清理新增「视频首帧查重」（逐张核对确认后删除重复图片、保留视频）；诊断日志自动保存至 `文件 → 我的 iPhone → 媒体魔盒 → 诊断日志 → 运行日志.txt`，支持在工具箱右上角分享或清空。 |
| **v3.9.2** | 升级「同图不同尺寸」缩略图查重算法为归一化 RGB 相关性 + 空间梯度相关性匹配，支持 HDR/Display P3 色偏、1:1 居中裁剪方形缩略图、轻微裁边容差及 GIF/多帧图像读取，对照预览卡补全分辨率与文件大小显示。 |
| **v3.9.1** | 文件夹查重增加「同图不同尺寸」，按画面与宽高比匹配缩略图与高清图，并排预览分辨率并自动保留最高清原件。 |
| **v3.9.0** | 重复媒体清理新增「相册 / 文件夹」双模式：文件夹模式递归扫描照片和视频，按大小预筛并用 SHA-256 核验，保护疑似实况照片配对；确认永久删除前每组必留一份并在删除时二次复验。 |
| **v3.8.x** | 升级本地播放器为抖音同款 3 实例温热 `AVPlayerLayer` 池与纵向分页直出，消除切页闪屏与卡顿。 |
| **v3.7.2** | 将工具箱按「视频」与「照片与实况」分组，统一入口排版并精简说明。 |
| **v3.7.0** | 新增独立本地视频播放器、跨标签后台长时间运行保活、新版分组通知、链接快下多任务动态排队与虚假/钓鱼视频链接双层拦截。 |

</details>

---

## 技术栈与项目结构

| 维度 | 说明 |
| :--- | :--- |
| **开发语言与界面** | Swift 5 · SwiftUI（iOS 16.0+，支持 iPhone & iPad） |
| **系统框架** | `Photos` · `PhotosUI` · `AVFoundation` · `AVKit` · `Accelerate` · `CryptoKit` · `WebKit` · `ImageIO` · `UserNotifications` |
| **媒体引擎依赖** | [`jaywcjlove/ffmpeg-kit`](https://github.com/jaywcjlove/ffmpeg-kit) `v1.7.0`（离线 FFmpeg / FFprobe 换壳、硬编与调色板渲染） |
| **工程管理与 CI** | XcodeGen (`project.yml`) · GitHub Actions `macos-15` · 124 项 `XCTest` 单元测试 |

<details>
<summary><b>展开查看源码目录结构</b></summary>

```text
PhotoToFolder/
├── Widget/                             # 锁屏和灵动岛实时活动扩展
├── project.yml                         # XcodeGen 工程配置（iOS 16.0 / v3.16.0）
├── .github/workflows/build-ipa.yml     # macOS-15 云单测、Info.plist 门禁与 IPA 打包
├── Sources/
│   ├── PhotoToFolderApp.swift          # 应用入口
│   ├── Info.plist                      # 权限说明、后台模式与桌面名「媒体魔盒」
│   ├── Models/                         # 相册、导出/导入清单、WAL 索引、下载队列与播放器模型
│   ├── Services/                       # 导出/同步/导入撤销、日期恢复、FFmpeg 转码、实况工坊、查重、链接解析与后台保活
│   ├── ViewModels/                     # 四大模块状态管理
│   ├── Views/                          # 四标签主界面、工具箱、全屏播放器、预览与诊断视图
│   └── Resources/Assets.xcassets/      # 1024×1024 青绿相片盒 AppIcon 与主题色
└── Tests/
    ├── PhotoToFolderTests.swift        # 105 项核心功能、播放器、FFmpeg 与解析单测
    ├── MediaCreationDateResolverTests.swift # 11 项拍摄时间与微信文件名解析单测
    └── ImportUndoTests.swift           # 8 项导入批次核对与撤销单测
```

</details>

---

## 使用协议与免责声明

本项目采用 **[个人学习与非商业研究专用协议](LICENSE)** 发布：

1. **仅限学习研究**：仅允许个人下载、阅读、编译并在本人自有设备上做非商业性学习测试。
2. **严禁商用与倒卖**：禁止用于任何商业产品、企业生产、引流变现、收费代签、付费群分发或打包出售。
3. **严禁上架与二次分发**：禁止提交至 Apple App Store / 第三方商店，或未经书面许可公开二次打包分发。
4. **合规与风险自担**：请勿用于未授权批量抓取、绕过访问控制或侵犯他人版权/隐私；软件按“现状”提供，一切数据、设备、账号及法律风险均由使用者自行承担（`ffmpeg-kit` 等第三方组件仍遵循其各自开源协议）。

<div align="center">
  <sub>Copyright © 2026 zhu101111 · 媒体魔盒（PhotoToFolder）</sub>
</div>
