import AVKit
import Photos
import SwiftUI
import UIKit

enum VideoConvertStrategy: String, CaseIterable, Identifiable {
    case smartAuto
    case forceH264

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .smartAuto:
            return "智能转换"
        case .forceH264:
            return "强制转为 H.264"
        }
    }

    var shortNote: String {
        switch self {
        case .smartAuto:
            return "已兼容的视频直接跳过；H.264/HEVC 封装（如 MKV/FLV/TS）秒级无损换壳，其他编码走苹果 VideoToolbox 硬编。"
        case .forceH264:
            return "无论原视频后缀或系统判定如何，强制用苹果 VideoToolbox 重新编码为高兼容 H.264 + AAC 的 MP4，解决黑屏、无声或进度条卡死问题。"
        }
    }
}

enum VideoConvertSaveTarget: String, CaseIterable, Identifiable {
    case photoLibrary
    case folder
    case both

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .photoLibrary:
            return "苹果相册"
        case .folder:
            return "指定文件夹（.mp4）"
        case .both:
            return "相册 + 文件夹"
        }
    }
}

struct VideoConvertQueueItem: Identifiable, Equatable {
    enum ItemStatus: Equatable {
        case probing
        case ready
        case converting
        case succeeded(summary: String, previewURL: URL?)
        case skippedAlreadyCompatible
        case failed(String)
    }

    let id: UUID
    let sourceURL: URL
    let fileName: String
    let fileSize: Int64
    let modificationDate: Date?
    var probedInfo: ProbedVideoInfo?
    var isNativelyPlayable: Bool?
    var status: ItemStatus

    var codecSummary: String {
        var parts: [String] = []
        let ext = sourceURL.pathExtension.uppercased()
        if !ext.isEmpty { parts.append(ext) }
        if let vc = probedInfo?.videoCodec?.uppercased(), !vc.isEmpty {
            if let pix = probedInfo?.videoPixelFormat, pix.contains("10") {
                parts.append("\(vc) 10-bit")
            } else {
                parts.append(vc)
            }
        }
        if let ac = probedInfo?.audioCodec?.uppercased(), !ac.isEmpty {
            parts.append(ac)
        }
        if let w = probedInfo?.width, let h = probedInfo?.height, w > 0, h > 0 {
            parts.append("\(w)×\(h)")
        }
        if let dur = probedInfo?.durationSeconds, dur > 0 {
            let total = Int(dur.rounded())
            parts.append(String(format: "%d:%02d", total / 60, total % 60))
        }
        return parts.isEmpty ? "等待分析编码…" : parts.joined(separator: " · ")
    }
}

private struct ConverterPreviewSheetItem: Identifiable {
    let id = UUID()
    let title: String
    let url: URL
}

struct VideoConverterView: View {
    @State private var items: [VideoConvertQueueItem] = []
    @State private var strategy: VideoConvertStrategy = .smartAuto
    @State private var saveTarget: VideoConvertSaveTarget = .photoLibrary
    @State private var destinationFolderURL: URL?

    @State private var showFilePicker = false
    @State private var showFolderPicker = false
    @State private var isConverting = false
    @State private var currentItemIndex: Int = 0
    @State private var currentFileName: String = ""
    @State private var liveProgress: VideoTranscodeProgress?
    @State private var convertTask: Task<Void, Never>?
    @State private var previewItem: ConverterPreviewSheetItem?
    @State private var conversionMood: DumplingMood?
    @State private var alertMessage: String?

    private let folderBookmarkStore = FolderBookmarkStore(
        bookmarkKey: "com.local.phototofolder.videoConverterOutputBookmark"
    )

    private var canStartConverting: Bool {
        guard !isConverting, !items.isEmpty else { return false }
        if saveTarget == .folder || saveTarget == .both {
            return destinationFolderURL != nil
        }
        return true
    }

    var body: some View {
        VStack(spacing: 0) {
            List {
                ToolIntroduction(kind: .converter, title: "转换为 MP4", detail: "优先保留原始画质，也可指定 H.264 编码。", running: isConverting)
                if isConverting {
                    liveProgressSection
                } else if let mood = conversionMood, !items.isEmpty {
                    PetLine(mood: mood, text: mood == .success ? "转换完成" : mood == .paused ? "已停止转换" :
                        mood == .partial ? "部分视频转换失败" : "转换失败", symbol: "film")
                }

                pickSourceSection
                convertOptionsSection

                if !items.isEmpty {
                    queueListSection
                }
            }
            .listStyle(.insetGrouped).mediaListBackground()

            bottomActionBar
        }
        .navigationTitle("视频格式转换")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !items.isEmpty && !isConverting {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("清空") {
                        cleanupPreviewFiles()
                        items.removeAll()
                    }
                }
            }
        }
        .sheet(isPresented: $showFilePicker) {
            MultiAnyFilePicker { urls in
                addPickedFiles(urls)
            }
        }
        .sheet(isPresented: $showFolderPicker) {
            FolderPicker { url in
                do {
                    try folderBookmarkStore.saveFolderURL(url)
                    destinationFolderURL = url
                } catch {
                    alertMessage = "保存输出文件夹失败：\(error.localizedDescription)"
                }
            }
        }
        .sheet(item: $previewItem) { preview in
            ConverterVideoPreviewSheet(title: preview.title, url: preview.url)
        }
        .petNotice($alertMessage)
        .onAppear {
            #if DEBUG && targetEnvironment(simulator)
            if SimulatorGallery.shows("convert-ready") {
                let url = SimulatorGallery.folder.appendingPathComponent("海边.mkv")
                items = [VideoConvertQueueItem(id: UUID(), sourceURL: url, fileName: url.lastPathComponent,
                    fileSize: 15_900_000, modificationDate: nil, probedInfo: nil, isNativelyPlayable: false, status: .ready)]
                return
            }
            #endif
            if destinationFolderURL == nil {
                destinationFolderURL = folderBookmarkStore.restoreFolderURL()
            }
        }
        .onDisappear {
            if !isConverting {
                cleanupPreviewFiles()
            }
        }
    }

    private var liveProgressSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Dumpling(mood: .working, size: 44, symbol: "film")
                    Label("正在转换第 \(currentItemIndex + 1) / \(items.count) 个视频", systemImage: "film.stack.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(MediaTheme.violet)
                    Spacer()
                    Button("取消", role: .destructive) {
                        cancelConversion()
                    }
                    .font(.caption.weight(.semibold))
                }

                Text(currentFileName)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                if let lp = liveProgress {
                    if let frac = lp.fraction {
                        ProgressView(value: min(1.0, max(0.0, frac)))
                            .progressViewStyle(.linear)
                            .tint(MediaTheme.violet)
                    } else {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                                .tint(MediaTheme.violet)
                            Text(lp.phase.rawValue)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text(lp.formattedSummary)
                        .font(.caption.weight(.medium).monospacedDigit())
                        .foregroundStyle(MediaTheme.violet)
                } else {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                            .tint(MediaTheme.violet)
                        Text("正在准备 FFmpeg 引擎…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.vertical, 4)
        } header: {
            Text("实时转码进程")
        }
    }

    private var pickSourceSection: some View {
        Section {
            Button {
                AppHaptics.lightTap()
                showFilePicker = true
            } label: {
                HStack(spacing: 12) {
                    AppIconBadge(systemName: "plus.rectangle.on.folder.fill", tint: .indigo)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(items.isEmpty ? "选择要转换的视频文件" : "继续添加更多视频")
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                        Text("可从本机、云盘或 U 盘多选视频")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color(.tertiaryLabel))
                }
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(SubtleRowButtonStyle())
            .disabled(isConverting)
        } header: {
            Text("待转换视频")
        }
    }

    private var convertOptionsSection: some View {
        Section {
            Picker("转换方式", selection: $strategy) {
                ForEach(VideoConvertStrategy.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .disabled(isConverting)

            Picker("输出保存位置", selection: $saveTarget) {
                ForEach(VideoConvertSaveTarget.allCases) { target in
                    Text(target.displayName).tag(target)
                }
            }
            .disabled(isConverting)

            if saveTarget == .folder || saveTarget == .both {
                Button {
                    AppHaptics.lightTap()
                    showFolderPicker = true
                } label: {
                    HStack(spacing: 12) {
                        AppIconBadge(systemName: "folder.fill", tint: .blue)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(destinationFolderURL?.lastPathComponent ?? "选择输出文件夹")
                                .font(.body.weight(.medium))
                                .foregroundStyle(.primary)
                            Text(destinationFolderURL == nil ? "转换后的 .mp4 将保存到这里" : "点此更换保存文件夹")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color(.tertiaryLabel))
                    }
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(SubtleRowButtonStyle())
                .disabled(isConverting)
            }
        } header: {
            Text("转换设置")
        } footer: {
            Text(strategy.shortNote)
        }
    }

    private var queueListSection: some View {
        Section {
            ForEach(items) { item in
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(item.fileName)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            statusBadge(for: item)
                        }

                        Text("\(ByteCountFormatter.string(fromByteCount: item.fileSize, countStyle: .file)) · \(item.codecSummary)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(2)

                        if case .succeeded(let summary, _) = item.status {
                            Text(summary)
                                .font(.caption2)
                                .foregroundStyle(.green)
                        } else if case .failed(let reason) = item.status {
                            Text(reason)
                                .font(.caption2)
                                .foregroundStyle(.red)
                                .lineLimit(2)
                        }
                    }

                    Spacer(minLength: 6)

                    if case .succeeded(_, let previewURL) = item.status, let previewURL {
                        Button {
                            AppHaptics.lightTap()
                            previewItem = ConverterPreviewSheetItem(title: item.fileName, url: previewURL)
                        } label: {
                            Label("播放", systemImage: "play.fill")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .foregroundStyle(.white)
                                .background(Color.indigo, in: Capsule())
                        }
                        .buttonStyle(SubtlePressButtonStyle())
                    }
                }
                .padding(.vertical, 2)
            }
            .onDelete { offsets in
                guard !isConverting else { return }
                items.remove(atOffsets: offsets)
            }
        } header: {
            Text("已选列表（\(items.count)）")
        }
    }

    @ViewBuilder
    private func statusBadge(for item: VideoConvertQueueItem) -> some View {
        switch item.status {
        case .probing:
            Text("分析中")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.secondary.opacity(0.14), in: Capsule())
        case .ready:
            if item.isNativelyPlayable == false {
                Text("需转码")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.indigo, in: Capsule())
            } else if item.isNativelyPlayable == true {
                Text("原生兼容")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.green)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.green.opacity(0.14), in: Capsule())
            }
        case .converting:
            Text("转码中")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.orange, in: Capsule())
        case .succeeded:
            Text("已完成")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.green, in: Capsule())
        case .skippedAlreadyCompatible:
            Text("已兼容跳过")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.secondary.opacity(0.14), in: Capsule())
        case .failed:
            Text("失败")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.red, in: Capsule())
        }
    }

    private var bottomActionBar: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    if items.isEmpty {
                        Text("未选择视频")
                            .font(.subheadline.weight(.semibold))
                        Text("点上方添加手机播不了的视频")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        let needCount = items.filter { $0.isNativelyPlayable == false }.count
                        Text("共 \(items.count) 个视频")
                            .font(.subheadline.weight(.semibold))
                            .monospacedDigit()
                        Text(strategy == .forceH264
                             ? "将全部强制重编码为通用 H.264 MP4"
                             : (needCount > 0 ? "其中 \(needCount) 个手机不兼容，将自动转换" : "可切换「强制重编码」修复异常 MP4"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                Button {
                    AppHaptics.mediumAction()
                    startConversion()
                } label: {
                    Text(isConverting ? "转换中…" : "开始转换")
                        .font(.headline)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 10)
                }
                .buttonStyle(MediaActionStyle())
                .disabled(!canStartConverting)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .actionBarSurface()
    }

    // MARK: - Actions

    private func addPickedFiles(_ urls: [URL]) {
        let existingPaths = Set(items.map { $0.sourceURL.standardizedFileURL.path })
        var newlyAdded: [VideoConvertQueueItem] = []

        for url in urls {
            let stdPath = url.standardizedFileURL.path
            guard !existingPaths.contains(stdPath) else { continue }

            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }

            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = Int64(values?.fileSize ?? 0)
            let item = VideoConvertQueueItem(
                id: UUID(),
                sourceURL: url,
                fileName: url.lastPathComponent,
                fileSize: size,
                modificationDate: values?.contentModificationDate,
                probedInfo: nil,
                isNativelyPlayable: nil,
                status: .probing
            )
            newlyAdded.append(item)
        }

        items.append(contentsOf: newlyAdded)

        for added in newlyAdded {
            Task.detached(priority: .userInitiated) {
                let accessed = added.sourceURL.startAccessingSecurityScopedResource()
                defer { if accessed { added.sourceURL.stopAccessingSecurityScopedResource() } }

                let playable = await VideoTranscoderService.isNativeApplePlayable(url: added.sourceURL)
                let probed = await VideoTranscoderService.probeVideoInfoAsync(at: added.sourceURL)

                await MainActor.run {
                    if let idx = items.firstIndex(where: { $0.id == added.id }) {
                        items[idx].probedInfo = probed
                        items[idx].isNativelyPlayable = playable
                        if items[idx].status == .probing {
                            items[idx].status = .ready
                        }
                    }
                }
            }
        }
    }

    private func startConversion() {
        let currentItems = items
        let currentStrategy = strategy
        let currentTarget = saveTarget
        let outputFolder = destinationFolderURL

        conversionMood = nil
        isConverting = true
        currentItemIndex = 0
        liveProgress = nil

        convertTask = Task {
            let fm = FileManager.default
            let previewDir = fm.temporaryDirectory.appendingPathComponent("PhotoToFolderConverterPreviews", isDirectory: true)
            try? fm.createDirectory(at: previewDir, withIntermediateDirectories: true)

            var successCount = 0
            var failCount = 0

            for (index, item) in currentItems.enumerated() {
                if Task.isCancelled { break }

                await MainActor.run {
                    currentItemIndex = index
                    currentFileName = item.fileName
                    liveProgress = nil
                    if let idx = items.firstIndex(where: { $0.id == item.id }) {
                        items[idx].status = .converting
                    }
                }

                let srcAccessed = item.sourceURL.startAccessingSecurityScopedResource()
                defer { if srcAccessed { item.sourceURL.stopAccessingSecurityScopedResource() } }

                do {
                    let convertedURL = try await VideoTranscoderService.makeAppleCompatibleMP4IfNeeded(
                        sourceURL: item.sourceURL,
                        creationDate: item.modificationDate,
                        forceReencodeToH264: currentStrategy == .forceH264,
                        fileManager: fm,
                        onProgress: { tp in
                            Task { @MainActor in
                                liveProgress = tp
                            }
                        }
                    )

                    if Task.isCancelled {
                        if let convertedURL { try? fm.removeItem(at: convertedURL) }
                        break
                    }

                    guard let convertedURL else {
                        await MainActor.run {
                            if let idx = items.firstIndex(where: { $0.id == item.id }) {
                                items[idx].status = .skippedAlreadyCompatible
                            }
                        }
                        continue
                    }

                    let stem = (item.fileName as NSString).deletingPathExtension
                    let mp4FileName = FilenameSanitizer.sanitizeFileName(
                        "\(stem).mp4",
                        fallbackStem: "converted_video",
                        fallbackExtension: "mp4"
                    )
                    var savedLabels: [String] = []

                    if currentTarget == .photoLibrary || currentTarget == .both {
                        try await Self.saveMP4ToPhotos(
                            fileURL: convertedURL,
                            originalFileName: mp4FileName,
                            creationDate: item.modificationDate
                        )
                        savedLabels.append("已保存到苹果相册")
                    }

                    if (currentTarget == .folder || currentTarget == .both), let folderURL = outputFolder {
                        let dstAccessed = folderURL.startAccessingSecurityScopedResource()
                        defer { if dstAccessed { folderURL.stopAccessingSecurityScopedResource() } }
                        let destURL = FilenameSanitizer.uniqueDestinationURL(
                            in: folderURL,
                            preferredFileName: mp4FileName,
                            fileManager: fm
                        )
                        try fm.copyItem(at: convertedURL, to: destURL)
                        if let modDate = item.modificationDate {
                            try? fm.setAttributes([.creationDate: modDate, .modificationDate: modDate], ofItemAtPath: destURL.path)
                        }
                        savedLabels.append("已保存到「\(folderURL.lastPathComponent)/\(destURL.lastPathComponent)」")
                    }

                    // Keep a local preview copy in temp directory so user can immediately tap Play.
                    let previewCopyURL = previewDir.appendingPathComponent("\(UUID().uuidString)_\(mp4FileName)")
                    try? fm.removeItem(at: previewCopyURL)
                    let finalPreviewURL: URL?
                    if (try? fm.moveItem(at: convertedURL, to: previewCopyURL)) != nil {
                        finalPreviewURL = previewCopyURL
                    } else {
                        try? fm.removeItem(at: convertedURL)
                        finalPreviewURL = nil
                    }

                    successCount += 1
                    let summaryText = savedLabels.joined(separator: " · ")
                    await MainActor.run {
                        if let idx = items.firstIndex(where: { $0.id == item.id }) {
                            items[idx].status = .succeeded(summary: summaryText, previewURL: finalPreviewURL)
                        }
                    }
                } catch {
                    failCount += 1
                    let msg = error.localizedDescription
                    await MainActor.run {
                        if let idx = items.firstIndex(where: { $0.id == item.id }) {
                            items[idx].status = .failed(msg)
                        }
                    }
                }
            }

            await MainActor.run {
                isConverting = false
                liveProgress = nil
                guard !Task.isCancelled else { return }
                conversionMood = .outcome(succeeded: successCount, failed: failCount)
                if successCount > 0 && failCount == 0 {
                    AppHaptics.success()
                }
            }
        }
    }

    private func cancelConversion() {
        conversionMood = .paused
        convertTask?.cancel()
        VideoTranscoderService.cancelActiveTranscode()
        isConverting = false
        liveProgress = nil
    }

    private func cleanupPreviewFiles() {
        let previewDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PhotoToFolderConverterPreviews", isDirectory: true)
        try? FileManager.default.removeItem(at: previewDir)
    }

    private static func saveMP4ToPhotos(
        fileURL: URL,
        originalFileName: String,
        creationDate: Date?
    ) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            let req = PHAssetCreationRequest.forAsset()
            if let creationDate {
                req.creationDate = creationDate
            }
            let opts = PHAssetResourceCreationOptions()
            opts.originalFilename = originalFileName
            opts.shouldMoveFile = false
            req.addResource(with: .video, fileURL: fileURL, options: opts)
        }
    }
}

private struct ConverterVideoPreviewSheet: View {
    let title: String
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                if let player {
                    VideoPlayer(player: player)
                        .ignoresSafeArea(edges: .horizontal)
                } else {
                    ProgressView().tint(.white)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear {
                let p = AVPlayer(url: url)
                player = p
                p.play()
            }
            .onDisappear {
                player?.pause()
                player = nil
            }
        }
    }
}
