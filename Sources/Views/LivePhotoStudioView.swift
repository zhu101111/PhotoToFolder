import AVFoundation
import ImageIO
import SwiftUI
import UIKit

private enum LiveStudioTab: String, CaseIterable, Identifiable {
    case videoToLive
    case splitLive
    case toGIF

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .videoToLive: return "视频转实况"
        case .splitLive: return "实况拆分"
        case .toGIF: return "转高清 GIF"
        }
    }
}

private enum StudioPickerSheet: String, Identifiable {
    case photoVideoForLive
    case fileVideoForLive
    case livePhotosForSplit
    case splitOutputFolder
    case photoMediaForGIF
    case fileVideoForGIF
    case gifOutputFolder

    var id: String { rawValue }
}

private struct LoadedStudioVideo: Equatable {
    let url: URL
    let fileName: String
    let durationSeconds: TimeInterval
    let creationDate: Date?
    let isTemporaryCopy: Bool
    let isSecurityScoped: Bool
    let isLivePhotoSource: Bool
}

struct LivePhotoStudioView: View {
    @State private var selectedTab: LiveStudioTab = .videoToLive
    @State private var activeSheet: StudioPickerSheet?
    @State private var noticeMood: DumplingMood = .failure
    @State private var alertMessage: String?

    // MARK: Mode 1 — Video -> Live Photo
    @State private var liveSource: LoadedStudioVideo?
    @State private var liveStartTime: Double = 0
    @State private var liveClipDuration: Double = 3.0
    @State private var liveCoverOffset: Double = 0.5
    @State private var liveCoverPreview: UIImage?
    @State private var liveMuteAudio: Bool = false
    @State private var isMakingLive: Bool = false
    @State private var liveProgress: VideoTranscodeProgress?
    @State private var coverRefreshTask: Task<Void, Never>?

    // MARK: Mode 2 — Live Photo Split
    @State private var splitAssetIds: [String] = []
    @State private var splitExtractMode: LivePhotoSplitExtractMode = .both
    @State private var splitSaveTarget: LivePhotoSplitSaveTarget = .photoLibrary
    @State private var splitFolderURL: URL?
    @State private var isSplitting: Bool = false
    @State private var splitDoneCount: Int = 0
    @State private var splitTotalCount: Int = 0

    // MARK: Mode 3 — Live Photo / Video -> GIF
    @State private var gifSource: LoadedStudioVideo?
    @State private var gifStartTime: Double = 0
    @State private var gifClipDuration: Double = 5.0
    @State private var gifFPS: Int = 15
    @State private var gifMaxWidth: Int = 480
    @State private var isGeneratingGIF: Bool = false
    @State private var gifProgress: VideoTranscodeProgress?
    @State private var generatedGIF: GeneratedGIFResult?

    private let folderBookmarkStore = FolderBookmarkStore(
        bookmarkKey: "com.local.phototofolder.liveStudioOutputBookmark"
    )

    private var isAnyJobRunning: Bool {
        isMakingLive || isSplitting || isGeneratingGIF
    }

    var body: some View {
        List {
            switch selectedTab {
            case .videoToLive:
                ToolIntroduction(kind: .live, title: "视频转实况", detail: "截取一段视频，选择静止时的封面。", running: isMakingLive)
            case .splitLive:
                ToolIntroduction(kind: .split, title: "拆出原图与短片", detail: "将实况照片分成静态图片和 MOV 文件。", running: isSplitting)
            case .toGIF:
                ToolIntroduction(kind: .gif, title: "制作 GIF", detail: "调整片段、帧率和尺寸，再预览动图。", running: isGeneratingGIF)
            }
            Section {
                Picker("功能模式", selection: $selectedTab) {
                    ForEach(LiveStudioTab.allCases) { tab in
                        Text(tab.displayName).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(isAnyJobRunning)
                .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
                .listRowBackground(Color.clear)
            }

            switch selectedTab {
            case .videoToLive:
                videoToLiveSections
            case .splitLive:
                splitLiveSections
            case .toGIF:
                toGIFSections
            }
        }
        .listStyle(.insetGrouped).mediaListBackground()
        .navigationTitle("实况工坊")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .photoVideoForLive:
                StudioAssetPicker(filter: .videosOnly, selectionLimit: 1) { ids in
                    if let first = ids.first {
                        loadPhotoAssetVideo(assetId: first, forGIF: false)
                    }
                }
            case .fileVideoForLive:
                MultiAnyFilePicker { urls in
                    if let first = urls.first {
                        loadLocalFileVideo(url: first, forGIF: false)
                    }
                }
            case .livePhotosForSplit:
                StudioAssetPicker(filter: .livePhotosOnly, selectionLimit: 0) { ids in
                    splitAssetIds = ids
                }
            case .splitOutputFolder:
                FolderPicker { url in
                    saveStudioFolder(url)
                }
            case .photoMediaForGIF:
                StudioAssetPicker(filter: .livePhotosAndVideos, selectionLimit: 1) { ids in
                    if let first = ids.first {
                        loadPhotoAssetVideo(assetId: first, forGIF: true)
                    }
                }
            case .fileVideoForGIF:
                MultiAnyFilePicker { urls in
                    if let first = urls.first {
                        loadLocalFileVideo(url: first, forGIF: true)
                    }
                }
            case .gifOutputFolder:
                FolderPicker { url in
                    saveStudioFolder(url)
                    if let gif = generatedGIF {
                        exportGIFToFolder(gif, folderURL: url)
                    }
                }
            }
        }
        .petNotice($alertMessage, mood: noticeMood)
        .onAppear {
            if splitFolderURL == nil {
                splitFolderURL = folderBookmarkStore.restoreFolderURL()
            }
        }
        .onDisappear {
            coverRefreshTask?.cancel()
            cleanupLoadedVideo(liveSource)
            cleanupLoadedVideo(gifSource)
            if let gif = generatedGIF {
                try? FileManager.default.removeItem(at: gif.fileURL)
            }
        }
    }

    // MARK: - Mode 1: Video -> Live Photo

    @ViewBuilder
    private var videoToLiveSections: some View {
        Section {
            HStack(spacing: 10) {
                Button {
                    AppHaptics.lightTap()
                    activeSheet = .photoVideoForLive
                } label: {
                    Label("从相册选视频", systemImage: "photo.on.rectangle")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .foregroundStyle(.white)
                        .background(MediaTheme.action, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(SubtlePressButtonStyle())
                .disabled(isMakingLive)

                Button {
                    AppHaptics.lightTap()
                    activeSheet = .fileVideoForLive
                } label: {
                    Label("从文件选视频", systemImage: "folder")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .foregroundStyle(MediaTheme.teal)
                        .background(MediaTheme.teal.opacity(0.13), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(SubtlePressButtonStyle())
                .disabled(isMakingLive)
            }
            .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
            .listRowBackground(Color.clear)
        } header: {
            MediaSectionTitle("选择视频")
        }

        if let src = liveSource {
            let effectiveClipDur = min(liveClipDuration, max(0.5, src.durationSeconds))
            let maxStart = max(0, src.durationSeconds - effectiveClipDur)

            Section {
                VStack(spacing: 10) {
                    ZStack(alignment: .topLeading) {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color(.tertiarySystemFill))
                            .frame(height: 210)
                            .overlay {
                                if let img = liveCoverPreview {
                                    Image(uiImage: img)
                                        .resizable()
                                        .scaledToFit()
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                } else {
                                    ProgressView()
                                }
                            }

                        HStack(spacing: 4) {
                            Image(systemName: "livephoto")
                                .font(.caption2)
                            Text("LIVE 封面预览")
                                .font(.caption2.weight(.bold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.black.opacity(0.62), in: Capsule())
                        .padding(10)
                    }

                    HStack {
                        Text(src.fileName)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Text("总长 \(formatSeconds(src.durationSeconds))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            } header: {
                Text("封面帧预览")
            }

            Section {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("实况片段时长")
                            .font(.subheadline)
                        Spacer()
                        Text("\(String(format: "%.1f", effectiveClipDur)) 秒")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(MediaTheme.teal)
                    }
                    Picker("片段时长", selection: $liveClipDuration) {
                        Text("3 秒").tag(3.0)
                        Text("5 秒").tag(5.0)
                        Text("8 秒").tag(8.0)
                        Text("15 秒").tag(15.0)
                    }
                    .pickerStyle(.segmented)
                    .disabled(isMakingLive)
                }
                .padding(.vertical, 2)

                if maxStart > 0.1 {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("截取起点")
                                .font(.subheadline)
                            Spacer()
                            Text("\(formatSeconds(liveStartTime)) → \(formatSeconds(min(src.durationSeconds, liveStartTime + effectiveClipDur)))")
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $liveStartTime, in: 0...maxStart)
                            .tint(MediaTheme.teal)
                            .disabled(isMakingLive)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("挑选封面帧位置")
                            .font(.subheadline)
                        Spacer()
                        Text("片段内第 \(String(format: "%.2f", min(liveCoverOffset, effectiveClipDur))) 秒")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(MediaTheme.teal)
                    }
                    Slider(value: $liveCoverOffset, in: 0...max(0.1, effectiveClipDur - 0.05))
                        .tint(MediaTheme.teal)
                        .disabled(isMakingLive)
                }

                Toggle("静音实况（去掉原视频声音）", isOn: $liveMuteAudio)
                    .disabled(isMakingLive)
            } header: {
                Text("片段与封面设置")
            } footer: {
                Text("制作完成后会自动写入苹果原生 ContentIdentifier 与精确的封面帧时间轨（still-image-time），保存进相册即可长按播放或设为锁屏实况壁纸。")
            }
            .onChange(of: liveStartTime) { _ in scheduleCoverPreviewRefresh() }
            .onChange(of: liveClipDuration) { _ in
                clampLiveSliders()
                scheduleCoverPreviewRefresh()
            }
            .onChange(of: liveCoverOffset) { _ in scheduleCoverPreviewRefresh() }

            if isMakingLive, let prog = liveProgress {
                transcodeProgressSection(prog, tint: .pink)
            }

            Section {
                Button {
                    AppHaptics.mediumAction()
                    generateAndSaveLivePhoto()
                } label: {
                    HStack {
                        Spacer()
                        if isMakingLive {
                            Dumpling(mood: .working, size: 40, symbol: "livephoto").padding(.trailing, 6)
                        }
                        Label(isMakingLive ? "正在生成苹果原生实况…" : "制作并保存到苹果相册", systemImage: "livephoto")
                            .font(.headline)
                        Spacer()
                    }
                }
                .foregroundStyle(MediaTheme.teal)
                .disabled(isMakingLive)
            }
        }
    }

    // MARK: - Mode 2: Live Photo Split

    @ViewBuilder
    private var splitLiveSections: some View {
        Section {
            Button {
                AppHaptics.lightTap()
                activeSheet = .livePhotosForSplit
            } label: {
                HStack(spacing: 12) {
                    AppIconBadge(systemName: "livephoto", tint: .orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(splitAssetIds.isEmpty ? "从苹果相册选择实况照片" : "已选 \(splitAssetIds.count) 张实况照片")
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                        Text("支持多选，原画质无损拆出静态原图与配对动态视频（不做二次压缩）")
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
            .disabled(isSplitting)
        } header: {
            Text("选择实况照片")
        }

        Section {
            Picker("拆分内容", selection: $splitExtractMode) {
                ForEach(LivePhotoSplitExtractMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .disabled(isSplitting)

            Picker("保存位置", selection: $splitSaveTarget) {
                ForEach(LivePhotoSplitSaveTarget.allCases) { target in
                    Text(target.displayName).tag(target)
                }
            }
            .disabled(isSplitting)

            if splitSaveTarget == .folder {
                Button {
                    AppHaptics.lightTap()
                    activeSheet = .splitOutputFolder
                } label: {
                    HStack(spacing: 12) {
                        AppIconBadge(systemName: "folder.fill", tint: .blue)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(splitFolderURL?.lastPathComponent ?? "选择输出文件夹")
                                .font(.body.weight(.medium))
                                .foregroundStyle(.primary)
                            Text(splitFolderURL == nil ? "拆出的原图和 .mov 视频将存到这里" : "点此更换保存文件夹")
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
                .disabled(isSplitting)
            }
        } header: {
            Text("拆分设置")
        } footer: {
            Text("「保存到苹果相册」时，拆出的视频会作为普通视频存入相册、拆出的照片会作为纯静态图存入相册，原始实况照片不会被删除。")
        }

        if isSplitting && splitTotalCount > 0 {
            Section("拆分进度") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        PetLine(mood: .working, text: "正在无损提取实况资源…", symbol: "livephoto")
                            .font(.subheadline)
                        Spacer()
                        Text("\(splitDoneCount) / \(splitTotalCount)")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    ProgressView(value: Double(splitDoneCount), total: Double(max(1, splitTotalCount)))
                        .progressViewStyle(.linear)
                        .tint(.orange)
                }
                .padding(.vertical, 4)
            }
        }

        Section {
            Button {
                AppHaptics.mediumAction()
                runLivePhotoSplit()
            } label: {
                HStack {
                    Spacer()
                    Label(isSplitting ? "正在拆分…" : "开始无损拆分", systemImage: "scissors")
                        .font(.headline)
                    Spacer()
                }
            }
            .foregroundStyle(.orange)
            .disabled(
                isSplitting
                    || splitAssetIds.isEmpty
                    || (splitSaveTarget == .folder && splitFolderURL == nil)
            )
        }
    }

    // MARK: - Mode 3: Live Photo / Video -> High-Quality GIF

    @ViewBuilder
    private var toGIFSections: some View {
        Section {
            HStack(spacing: 10) {
                Button {
                    AppHaptics.lightTap()
                    activeSheet = .photoMediaForGIF
                } label: {
                    Label("相册实况 / 视频", systemImage: "livephoto.play")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .foregroundStyle(.white)
                        .background(Color.purple, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(SubtlePressButtonStyle())
                .disabled(isGeneratingGIF)

                Button {
                    AppHaptics.lightTap()
                    activeSheet = .fileVideoForGIF
                } label: {
                    Label("从文件选视频", systemImage: "folder")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .foregroundStyle(.purple)
                        .background(Color.purple.opacity(0.13), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(SubtlePressButtonStyle())
                .disabled(isGeneratingGIF)
            }
            .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
            .listRowBackground(Color.clear)
        } header: {
            Text("选择实况照片或短视频")
        }

        if let src = gifSource {
            let effectiveDur = min(gifClipDuration, max(0.5, src.durationSeconds))
            let maxStart = max(0, src.durationSeconds - effectiveDur)

            Section {
                HStack {
                    Image(systemName: src.isLivePhotoSource ? "livephoto" : "film")
                        .foregroundStyle(.purple)
                    Text(src.fileName)
                        .font(.subheadline.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Text(formatSeconds(src.durationSeconds))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("帧率（越高越流畅，体积略增）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("帧率", selection: $gifFPS) {
                        Text("10 fps").tag(10)
                        Text("15 fps (推荐)").tag(15)
                        Text("24 fps").tag(24)
                    }
                    .pickerStyle(.segmented)
                    .disabled(isGeneratingGIF)
                }
                .padding(.vertical, 2)

                VStack(alignment: .leading, spacing: 6) {
                    Text("画面宽度（微信表情建议 360px / 480px）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("宽度", selection: $gifMaxWidth) {
                        Text("360px").tag(360)
                        Text("480px (推荐)").tag(480)
                        Text("720px 高清").tag(720)
                    }
                    .pickerStyle(.segmented)
                    .disabled(isGeneratingGIF)
                }
                .padding(.vertical, 2)

                if src.durationSeconds > 3.5 {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("GIF 截取时长")
                                .font(.subheadline)
                            Spacer()
                            Text("\(String(format: "%.1f", effectiveDur)) 秒")
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.purple)
                        }
                        Picker("GIF 时长", selection: $gifClipDuration) {
                            Text("3 秒").tag(3.0)
                            Text("5 秒").tag(5.0)
                            Text("8 秒").tag(8.0)
                            Text("10 秒").tag(10.0)
                        }
                        .pickerStyle(.segmented)
                        .disabled(isGeneratingGIF)
                    }
                    .padding(.vertical, 2)

                    if maxStart > 0.1 {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("起点位置")
                                    .font(.subheadline)
                                Spacer()
                                Text("\(formatSeconds(gifStartTime)) → \(formatSeconds(min(src.durationSeconds, gifStartTime + effectiveDur)))")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: $gifStartTime, in: 0...maxStart)
                                .tint(.purple)
                                .disabled(isGeneratingGIF)
                        }
                    }
                }
            } header: {
                Text("GIF 参数（FFmpeg 双通调色板高质量渲染）")
            }

            if isGeneratingGIF, let prog = gifProgress {
                transcodeProgressSection(prog, tint: .purple)
            }

            Section {
                Button {
                    AppHaptics.mediumAction()
                    runGIFGeneration()
                } label: {
                    HStack {
                        Spacer()
                        if isGeneratingGIF {
                            Dumpling(mood: .working, size: 40, symbol: "livephoto").padding(.trailing, 6)
                        }
                        Label(isGeneratingGIF ? "正在渲染高清 GIF…" : "生成高清 GIF 动图", systemImage: "sparkles")
                            .font(.headline)
                        Spacer()
                    }
                }
                .foregroundStyle(.purple)
                .disabled(isGeneratingGIF)
            }
        }

        if let gif = generatedGIF {
            Section {
                VStack(spacing: 12) {
                    AnimatedGIFPreviewView(fileURL: gif.fileURL)
                        .frame(height: 220)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                    HStack {
                        Text(gif.fileName)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: gif.fileSize, countStyle: .file))
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.purple)
                    }

                    HStack(spacing: 10) {
                        Button {
                            AppHaptics.mediumAction()
                            saveGeneratedGIFToPhotos(gif)
                        } label: {
                            Label("存相册", systemImage: "photo.badge.plus")
                                .font(.caption.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                                .foregroundStyle(.white)
                                .background(Color.purple, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                        .buttonStyle(SubtlePressButtonStyle())

                        Button {
                            AppHaptics.lightTap()
                            if let folder = splitFolderURL {
                                exportGIFToFolder(gif, folderURL: folder)
                            } else {
                                activeSheet = .gifOutputFolder
                            }
                        } label: {
                            Label("存文件夹", systemImage: "folder.badge.plus")
                                .font(.caption.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                                .foregroundStyle(.purple)
                                .background(Color.purple.opacity(0.13), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                        .buttonStyle(SubtlePressButtonStyle())

                        ShareLink(item: gif.fileURL) {
                            Label("分享", systemImage: "square.and.arrow.up")
                                .font(.caption.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                                .foregroundStyle(.blue)
                                .background(Color.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                        .buttonStyle(SubtlePressButtonStyle())
                    }
                }
                .padding(.vertical, 4)
            } header: {
                Text("动图预览与保存")
            }
        }
    }

    private func transcodeProgressSection(_ prog: VideoTranscodeProgress, tint: Color) -> some View {
        Section("实时处理进度") {
            VStack(alignment: .leading, spacing: 8) {
                if let frac = prog.fraction {
                    ProgressView(value: min(1.0, max(0.0, frac)))
                        .progressViewStyle(.linear)
                        .tint(tint)
                } else {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small).tint(tint)
                        Text(prog.phase.rawValue).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text(prog.formattedSummary)
                    .font(.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(tint)
            }
            .padding(.vertical, 4)
        }
    }

    // MARK: - Actions

    private func loadPhotoAssetVideo(assetId: String, forGIF: Bool) {
        Task {
            do {
                let exported = try await LivePhotoStudioService.exportPHAssetVideoToTemp(assetIdentifier: assetId)
                let duration = await resolveDuration(for: exported.fileURL)
                let loaded = LoadedStudioVideo(
                    url: exported.fileURL,
                    fileName: exported.fileName,
                    durationSeconds: max(0.5, duration),
                    creationDate: exported.creationDate,
                    isTemporaryCopy: true,
                    isSecurityScoped: false,
                    isLivePhotoSource: exported.isLivePhotoSource
                )
                await MainActor.run {
                    applyLoadedVideo(loaded, forGIF: forGIF)
                }
            } catch {
                await MainActor.run {
                    noticeMood = .failure
                    alertMessage = "读取相册素材失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private func loadLocalFileVideo(url: URL, forGIF: Bool) {
        Task {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            let duration = await resolveDuration(for: url)
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
            let loaded = LoadedStudioVideo(
                url: url,
                fileName: url.lastPathComponent,
                durationSeconds: max(0.5, duration),
                creationDate: values?.contentModificationDate,
                isTemporaryCopy: false,
                isSecurityScoped: true,
                isLivePhotoSource: false
            )
            await MainActor.run {
                applyLoadedVideo(loaded, forGIF: forGIF)
            }
        }
    }

    private func applyLoadedVideo(_ loaded: LoadedStudioVideo, forGIF: Bool) {
        if forGIF {
            cleanupLoadedVideo(gifSource)
            if let old = generatedGIF {
                try? FileManager.default.removeItem(at: old.fileURL)
                generatedGIF = nil
            }
            gifSource = loaded
            gifStartTime = 0
            gifClipDuration = min(5.0, max(0.5, loaded.durationSeconds))
        } else {
            cleanupLoadedVideo(liveSource)
            liveSource = loaded
            liveStartTime = 0
            liveClipDuration = min(3.0, max(0.5, loaded.durationSeconds))
            liveCoverOffset = min(0.5, max(0.0, liveClipDuration * 0.25))
            scheduleCoverPreviewRefresh()
        }
    }

    private func clampLiveSliders() {
        guard let src = liveSource else { return }
        let effectiveDur = min(liveClipDuration, max(0.5, src.durationSeconds))
        let maxStart = max(0, src.durationSeconds - effectiveDur)
        if liveStartTime > maxStart {
            liveStartTime = maxStart
        }
        let maxCover = max(0, effectiveDur - 0.05)
        if liveCoverOffset > maxCover {
            liveCoverOffset = maxCover
        }
    }

    private func scheduleCoverPreviewRefresh() {
        coverRefreshTask?.cancel()
        guard let src = liveSource else { return }
        let targetSec = liveStartTime + liveCoverOffset
        coverRefreshTask = Task {
            try? await Task.sleep(nanoseconds: 90_000_000)
            if Task.isCancelled { return }
            let accessed = src.isSecurityScoped ? src.url.startAccessingSecurityScopedResource() : false
            defer { if accessed { src.url.stopAccessingSecurityScopedResource() } }
            let img = await LivePhotoStudioService.extractCoverFrame(
                from: src.url,
                at: targetSec,
                maxPixelSize: 720
            )
            if Task.isCancelled { return }
            await MainActor.run {
                liveCoverPreview = img
            }
        }
    }

    private func generateAndSaveLivePhoto() {
        guard let src = liveSource else { return }
        let startSec = liveStartTime
        let clipDur = min(liveClipDuration, max(0.5, src.durationSeconds))
        let coverOff = min(liveCoverOffset, max(0, clipDur - 0.05))
        let mute = liveMuteAudio

        isMakingLive = true
        liveProgress = nil

        Task {
            let accessed = src.isSecurityScoped ? src.url.startAccessingSecurityScopedResource() : false
            defer { if accessed { src.url.stopAccessingSecurityScopedResource() } }

            do {
                let assembled = try await LivePhotoStudioService.createLivePhotoPair(
                    from: src.url,
                    startTime: startSec,
                    duration: clipDur,
                    coverOffsetWithinClip: coverOff,
                    muteAudio: mute,
                    creationDate: Date(),
                    onProgress: { tp in
                        Task { @MainActor in
                            liveProgress = tp
                        }
                    }
                )
                defer {
                    try? FileManager.default.removeItem(at: assembled.imageURL)
                    try? FileManager.default.removeItem(at: assembled.videoURL)
                }

                try await LivePhotoStudioService.saveAssembledLivePhotoToLibrary(
                    assembled,
                    baseFileName: src.fileName,
                    creationDate: Date()
                )

                await MainActor.run {
                    isMakingLive = false
                    liveProgress = nil
                    AppHaptics.success()
                    noticeMood = .success
                    alertMessage = "已成功制作苹果原生实况照片并保存到「最近项目」！现在去系统相册即可长按动起来，或直接设为实况锁屏壁纸。"
                }
            } catch {
                await MainActor.run {
                    isMakingLive = false
                    liveProgress = nil
                    noticeMood = .failure
                    alertMessage = "制作实况失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private func runLivePhotoSplit() {
        let ids = splitAssetIds
        guard !ids.isEmpty else { return }
        let mode = splitExtractMode
        let target = splitSaveTarget
        let folder = splitFolderURL

        isSplitting = true
        splitDoneCount = 0
        splitTotalCount = ids.count

        Task {
            do {
                let summary = try await LivePhotoStudioService.splitLivePhotoAssets(
                    assetIdentifiers: ids,
                    extractMode: mode,
                    saveTarget: target,
                    destinationFolderURL: folder,
                    onProgress: { done, total in
                        Task { @MainActor in
                            splitDoneCount = done
                            splitTotalCount = total
                        }
                    }
                )
                await MainActor.run {
                    isSplitting = false
                    AppHaptics.success()
                    var msg = "拆分完成：已保存 \(summary.savedPhotoCount) 张静态原图、\(summary.savedVideoCount) 个动态视频"
                    if summary.skippedNonLiveCount > 0 {
                        msg += "（跳过 \(summary.skippedNonLiveCount) 张非实况照片）"
                    }
                    if summary.failedCount > 0 {
                        msg += "，失败 \(summary.failedCount) 项"
                    }
                    msg += "。"
                    noticeMood = .outcome(succeeded: summary.savedPhotoCount + summary.savedVideoCount, failed: summary.failedCount)
                    alertMessage = msg
                }
            } catch {
                await MainActor.run {
                    isSplitting = false
                    noticeMood = .failure
                    alertMessage = "拆分失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private func runGIFGeneration() {
        guard let src = gifSource else { return }
        let startSec = src.durationSeconds > 3.5 ? gifStartTime : 0
        let clipDur: TimeInterval? = src.durationSeconds > 3.5 ? min(gifClipDuration, src.durationSeconds) : nil
        let fps = gifFPS
        let width = gifMaxWidth

        if let old = generatedGIF {
            try? FileManager.default.removeItem(at: old.fileURL)
            generatedGIF = nil
        }
        isGeneratingGIF = true
        gifProgress = nil

        Task {
            let accessed = src.isSecurityScoped ? src.url.startAccessingSecurityScopedResource() : false
            defer { if accessed { src.url.stopAccessingSecurityScopedResource() } }

            do {
                let result = try await LivePhotoStudioService.convertVideoToGIF(
                    sourceVideoURL: src.url,
                    startTime: startSec,
                    duration: clipDur,
                    fps: fps,
                    maxWidth: width,
                    onProgress: { tp in
                        Task { @MainActor in
                            gifProgress = tp
                        }
                    }
                )
                await MainActor.run {
                    isGeneratingGIF = false
                    gifProgress = nil
                    generatedGIF = result
                    AppHaptics.success()
                }
            } catch {
                await MainActor.run {
                    isGeneratingGIF = false
                    gifProgress = nil
                    noticeMood = .failure
                    alertMessage = "生成 GIF 失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private func saveGeneratedGIFToPhotos(_ gif: GeneratedGIFResult) {
        Task {
            do {
                try await LivePhotoStudioService.saveGIFToPhotos(gif.fileURL, fileName: gif.fileName)
                await MainActor.run {
                    AppHaptics.success()
                    noticeMood = .success
                    alertMessage = "已将高清 GIF 动图保存到苹果相册！"
                }
            } catch {
                await MainActor.run {
                    noticeMood = .failure
                    alertMessage = "保存到相册失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private func exportGIFToFolder(_ gif: GeneratedGIFResult, folderURL: URL) {
        let accessed = folderURL.startAccessingSecurityScopedResource()
        guard accessed else {
            noticeMood = .failure
            alertMessage = "无法访问所选文件夹，请重新选择。"
            return
        }
        defer { folderURL.stopAccessingSecurityScopedResource() }
        do {
            let dest = FilenameSanitizer.uniqueDestinationURL(
                in: folderURL,
                preferredFileName: gif.fileName
            )
            try FileManager.default.copyItem(at: gif.fileURL, to: dest)
            AppHaptics.success()
            noticeMood = .success
            alertMessage = "已保存 GIF 到「\(folderURL.lastPathComponent)/\(dest.lastPathComponent)」。"
        } catch {
            noticeMood = .failure
            alertMessage = "保存到文件夹失败：\(error.localizedDescription)"
        }
    }

    private func saveStudioFolder(_ url: URL) {
        do {
            try folderBookmarkStore.saveFolderURL(url)
            splitFolderURL = url
        } catch {
            noticeMood = .failure
            alertMessage = "记住文件夹失败：\(error.localizedDescription)"
        }
    }

    private func cleanupLoadedVideo(_ loaded: LoadedStudioVideo?) {
        guard let loaded, loaded.isTemporaryCopy else { return }
        try? FileManager.default.removeItem(at: loaded.url)
    }

    private func resolveDuration(for url: URL) async -> TimeInterval {
        let asset = AVURLAsset(url: url)
        if let dur = try? await asset.load(.duration) {
            let sec = CMTimeGetSeconds(dur)
            if sec.isFinite && sec > 0 { return sec }
        }
        return await VideoTranscoderService.probeDurationAsync(at: url) ?? 3.0
    }

    private func formatSeconds(_ seconds: TimeInterval) -> String {
        let total = max(0, seconds)
        if total >= 60 {
            let m = Int(total) / 60
            let s = Int(total) % 60
            return String(format: "%d:%02d", m, s)
        }
        return String(format: "%.1fs", total)
    }
}

// MARK: - Animated GIF Preview (ImageIO multi-frame UIImageView)

private struct AnimatedGIFPreviewView: UIViewRepresentable {
    let fileURL: URL

    final class Coordinator {
        var lastURL: URL?
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> UIImageView {
        let iv = UIImageView()
        iv.contentMode = .scaleAspectFit
        iv.clipsToBounds = true
        iv.backgroundColor = UIColor.tertiarySystemFill
        iv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        iv.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        return iv
    }

    func updateUIView(_ uiView: UIImageView, context: Context) {
        guard context.coordinator.lastURL != fileURL else { return }
        context.coordinator.lastURL = fileURL
        uiView.image = Self.decodeAnimatedGIF(at: fileURL)
    }

    private static func decodeAnimatedGIF(at url: URL) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { return nil }
        var images: [UIImage] = []
        images.reserveCapacity(count)
        var totalDuration: TimeInterval = 0

        for i in 0..<count {
            guard let cg = CGImageSourceCreateImageAtIndex(source, i, nil) else { continue }
            images.append(UIImage(cgImage: cg))
            var delay: TimeInterval = 0.08
            if let props = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any],
               let gifDict = props[kCGImagePropertyGIFDictionary] as? [CFString: Any] {
                if let unclamped = gifDict[kCGImagePropertyGIFUnclampedDelayTime] as? Double, unclamped > 0.01 {
                    delay = unclamped
                } else if let clamped = gifDict[kCGImagePropertyGIFDelayTime] as? Double, clamped > 0.01 {
                    delay = clamped
                }
            }
            totalDuration += delay
        }
        if images.count == 1 {
            return images.first
        }
        return UIImage.animatedImage(with: images, duration: max(0.2, totalDuration))
    }
}
