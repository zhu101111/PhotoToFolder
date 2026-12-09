import SwiftUI

struct FolderVideoPlayerView: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var viewModel = FolderVideoPlayerViewModel()
    @State private var showFolderPicker = false
    @State private var showFilePicker = false

    private let gridColumns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10)
    ]

    var body: some View {
        Group {
            if viewModel.selectedFolderURL == nil && !viewModel.isScanning {
                emptyFolderState
            } else {
                libraryContent
            }
        }
        .navigationTitle("本地视频播放器")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Menu {
                    Button {
                        AppHaptics.lightTap()
                        showFolderPicker = true
                    } label: {
                        Label("选择整个文件夹", systemImage: "folder.badge.plus")
                    }

                    Button {
                        AppHaptics.lightTap()
                        showFilePicker = true
                    } label: {
                        Label("临时播放单个/多个视频", systemImage: "film")
                    }

                    if viewModel.selectedFolderURL != nil {
                        Divider()

                        Picker("排序方式", selection: $viewModel.sortMode) {
                            ForEach(VideoLibrarySortMode.allCases) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }

                        Toggle(isOn: $viewModel.includeSubfolders) {
                            Label("包含子文件夹", systemImage: "folder.fill")
                        }

                        Divider()

                        Button {
                            viewModel.rescanCurrentFolder()
                        } label: {
                            Label("重新扫描文件夹", systemImage: "arrow.clockwise")
                        }

                        Button(role: .destructive) {
                            viewModel.clearFolder()
                        } label: {
                            Label("移除当前文件夹", systemImage: "xmark.circle")
                        }
                    }

                    if viewModel.previewCacheBytes > 0 {
                        Divider()
                        Button(role: .destructive) {
                            AppHaptics.lightTap()
                            viewModel.clearPreviewCache()
                        } label: {
                            let sizeText = ByteCountFormatter.string(fromByteCount: viewModel.previewCacheBytes, countStyle: .file)
                            Label("清理转码播放缓存（\(sizeText)）", systemImage: "trash")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .onAppear {
            viewModel.restoreIfNeeded()
        }
        .onChange(of: viewModel.includeSubfolders) { _ in
            viewModel.rescanCurrentFolder()
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active, viewModel.selectedFolderURL != nil, viewModel.activePlaybackSession == nil {
                viewModel.rescanCurrentFolder()
            }
        }
        .sheet(isPresented: $showFolderPicker) {
            FolderPicker { url in
                viewModel.selectFolder(url)
            }
        }
        .sheet(isPresented: $showFilePicker) {
            MultiAnyFilePicker { urls in
                viewModel.openPickedVideoFiles(urls)
            }
        }
        .fullScreenCover(
            item: $viewModel.activePlaybackSession,
            onDismiss: {
                viewModel.reloadProgressOnly()
            }
        ) { session in
            FolderVideoPlaybackSheet(
                session: session,
                savedProgressProvider: { item in
                    viewModel.savedProgress(for: item)
                },
                onSaveProgress: { item, pos, dur in
                    viewModel.savePlaybackPosition(for: item, positionSeconds: pos, durationSeconds: dur)
                }
            )
        }
    }

    private var emptyFolderState: some View {
        ScrollView {
            VStack(spacing: 18) {
                Spacer(minLength: 36)

                AppIconBadge(systemName: "play.rectangle.fill", tint: .blue, size: 68, iconSize: 30)

                VStack(spacing: 8) {
                    Text("直接播放「文件」里的视频")
                        .font(.title3.weight(.bold))

                    Text("无需导入苹果相册，直接选择「文件」App、iCloud 或外接 U 盘中的整个文件夹，自动扫描全部视频（MP4 / MOV / MKV / AVI / WebM / FLV / TS 等）并支持连播、倍速与断点续播。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }

                if let error = viewModel.errorMessage {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 24)
                }

                VStack(spacing: 12) {
                    Button {
                        AppHaptics.mediumAction()
                        showFolderPicker = true
                    } label: {
                        Label("选择整个视频文件夹", systemImage: "folder.fill")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    }
                    .buttonStyle(SubtleProminentCapsuleStyle(tint: .blue))
                    .padding(.horizontal, 36)

                    Button {
                        AppHaptics.lightTap()
                        showFilePicker = true
                    } label: {
                        Label("或直接挑选单个/多个视频文件", systemImage: "film")
                            .font(.subheadline.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .tint(.blue)
                }
                .padding(.top, 6)

                Spacer()
            }
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemGroupedBackground))
    }

    private var libraryContent: some View {
        VStack(spacing: 0) {
            headerBar

            if viewModel.isScanning && viewModel.videos.isEmpty {
                VStack(spacing: 12) {
                    ProgressView()
                        .scaleEffect(1.15)
                    Text("正在扫描文件夹中的视频…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(.systemGroupedBackground))
            } else if viewModel.filteredVideos.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "film.stack")
                        .font(.system(size: 40))
                        .foregroundStyle(.secondary)
                    Text(viewModel.videos.isEmpty ? "该文件夹下未找到视频文件" : "没有符合筛选条件的视频")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        Button("更换文件夹") {
                            AppHaptics.lightTap()
                            showFolderPicker = true
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.blue)

                        if !viewModel.includeSubfolders {
                            Button("包含子文件夹") {
                                viewModel.includeSubfolders = true
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(.systemGroupedBackground))
            } else {
                ScrollView {
                    if viewModel.layoutMode == .grid {
                        LazyVGrid(columns: gridColumns, spacing: 12) {
                            ForEach(viewModel.filteredVideos) { item in
                                Button {
                                    AppHaptics.mediumAction()
                                    viewModel.playVideo(item)
                                } label: {
                                    FolderVideoGridCard(
                                        item: item,
                                        rootFolderURL: viewModel.selectedFolderURL ?? item.fileURL,
                                        savedProgress: viewModel.savedProgress(for: item)
                                    )
                                }
                                .buttonStyle(SubtlePressButtonStyle())
                            }
                        }
                        .padding(14)
                    } else {
                        LazyVStack(spacing: 8) {
                            ForEach(viewModel.filteredVideos) { item in
                                Button {
                                    AppHaptics.mediumAction()
                                    viewModel.playVideo(item)
                                } label: {
                                    FolderVideoListRow(
                                        item: item,
                                        rootFolderURL: viewModel.selectedFolderURL ?? item.fileURL,
                                        savedProgress: viewModel.savedProgress(for: item)
                                    )
                                }
                                .buttonStyle(SubtleRowButtonStyle())
                            }
                        }
                        .padding(14)
                    }
                }
                .background(Color(.systemGroupedBackground))
                .refreshable {
                    viewModel.rescanCurrentFolder()
                }
            }
        }
        .searchable(text: $viewModel.searchText, prompt: "搜索视频文件名或子文件夹")
    }

    private var headerBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                AppIconBadge(systemName: "folder.fill", tint: .blue, size: 32, iconSize: 14)

                VStack(alignment: .leading, spacing: 2) {
                    Text(viewModel.selectedFolderName.isEmpty ? "已选文件夹" : viewModel.selectedFolderName)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text("共 \(viewModel.filteredVideos.count) 个视频 · \(viewModel.formattedTotalBytes)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    AppHaptics.lightTap()
                    showFolderPicker = true
                } label: {
                    Text("换文件夹")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(.blue)
            }

            HStack(spacing: 8) {
                if !viewModel.filteredVideos.isEmpty {
                    Button {
                        AppHaptics.mediumAction()
                        viewModel.playAllFromStart()
                    } label: {
                        Label("连播全部", systemImage: "play.fill")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(SubtleProminentCapsuleStyle(tint: .blue))
                }

                Spacer()

                Picker("视图", selection: $viewModel.layoutMode) {
                    Image(systemName: "square.grid.2x2").tag(VideoLibraryLayoutMode.grid)
                    Image(systemName: "list.bullet").tag(VideoLibraryLayoutMode.list)
                }
                .pickerStyle(.segmented)
                .frame(width: 96)
            }

            if viewModel.availableSubfolders.count >= 2 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        SubfolderChip(
                            title: "全部目录",
                            isSelected: viewModel.selectedSubfolder == nil
                        ) {
                            viewModel.selectedSubfolder = nil
                        }

                        ForEach(viewModel.availableSubfolders, id: \.self) { sub in
                            SubfolderChip(
                                title: sub,
                                isSelected: viewModel.selectedSubfolder == sub
                            ) {
                                viewModel.selectedSubfolder = (viewModel.selectedSubfolder == sub) ? nil : sub
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(.secondarySystemGroupedBackground))
    }
}

private struct SubfolderChip: View {
    let title: String
    let isSelected: Bool
    let onTap: () -> Void

    var body: some View {
        Button {
            AppHaptics.selection()
            onTap()
        } label: {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(isSelected ? .white : .primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    isSelected ? Color.blue : Color(.tertiarySystemFill),
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
    }
}

private struct FolderVideoGridCard: View {
    let item: FolderVideoItem
    let rootFolderURL: URL
    let savedProgress: VideoPlaybackPositionRecord?

    @State private var thumbnail: UIImage?
    @State private var duration: TimeInterval?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.black.opacity(0.88))

                if let thumbnail {
                    Image(uiImage: thumbnail)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(.white.opacity(0.65))
                }
            }
            .aspectRatio(16.0 / 10.0, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(alignment: .topLeading) {
                if item.isExtendedFormat {
                    Text(item.fileExtensionBadge)
                        .font(.system(size: 9, weight: .bold).monospaced())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.indigo.opacity(0.86), in: Capsule())
                        .padding(6)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if let duration {
                    Text(FolderVideoLibraryService.formatDuration(duration))
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.black.opacity(0.7), in: Capsule())
                        .padding(6)
                }
            }
            .overlay(alignment: .bottom) {
                if let saved = savedProgress, saved.durationSeconds > 0 {
                    GeometryReader { geo in
                        let ratio = min(1.0, max(0.0, saved.positionSeconds / saved.durationSeconds))
                        ZStack(alignment: .leading) {
                            Rectangle().fill(Color.white.opacity(0.28))
                            Rectangle().fill(Color.blue).frame(width: geo.size.width * ratio)
                        }
                    }
                    .frame(height: 3)
                    .clipShape(Capsule())
                    .padding(.horizontal, 6)
                    .padding(.bottom, 4)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(item.fileName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                HStack(spacing: 4) {
                    if let sub = item.subfolderName {
                        Text(sub)
                            .lineLimit(1)
                        Text("·")
                    }
                    Text(item.formattedSize)
                        .monospacedDigit()
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 2)
        }
        .padding(8)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .task(id: item.fileURL) {
            let meta = await LocalMediaThumbnailService.shared.loadThumbnail(
                for: item.asScannedMediaFile,
                rootFolderURL: rootFolderURL,
                maxPixelSize: 360
            )
            thumbnail = meta.thumbnail
            duration = meta.duration
        }
    }
}

private struct FolderVideoListRow: View {
    let item: FolderVideoItem
    let rootFolderURL: URL
    let savedProgress: VideoPlaybackPositionRecord?

    @State private var thumbnail: UIImage?
    @State private var duration: TimeInterval?

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.black.opacity(0.88))
                if let thumbnail {
                    Image(uiImage: thumbnail)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "play.fill")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.75))
                }
            }
            .frame(width: 84, height: 52)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(alignment: .bottomTrailing) {
                if let duration {
                    Text(FolderVideoLibraryService.formatDuration(duration))
                        .font(.system(size: 9, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Color.black.opacity(0.72), in: Capsule())
                        .padding(3)
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(item.fileName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    if item.isExtendedFormat {
                        Text(item.fileExtensionBadge)
                            .font(.caption2.weight(.bold).monospaced())
                            .foregroundStyle(.indigo)
                    }
                    if let sub = item.subfolderName {
                        Text(sub)
                            .lineLimit(1)
                    }
                    Text(item.formattedSize)
                        .monospacedDigit()
                    if let saved = savedProgress, saved.positionSeconds >= 3 {
                        Text("续播 \(FolderVideoLibraryService.formatDuration(saved.positionSeconds))")
                            .foregroundStyle(.blue)
                            .monospacedDigit()
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 4)

            Image(systemName: "play.circle.fill")
                .font(.title3)
                .foregroundStyle(.blue)
        }
        .padding(10)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .task(id: item.fileURL) {
            let meta = await LocalMediaThumbnailService.shared.loadThumbnail(
                for: item.asScannedMediaFile,
                rootFolderURL: rootFolderURL,
                maxPixelSize: 220
            )
            thumbnail = meta.thumbnail
            duration = meta.duration
        }
    }
}
