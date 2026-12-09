import SwiftUI

struct FolderVideoPlayerView: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var viewModel = FolderVideoPlayerViewModel()
    @State private var showFolderPicker = false
    @State private var showFilePicker = false
    @State private var showFolderManagerSheet = false
    @State private var showClearLibraryConfirm = false

    private let gridColumns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10)
    ]

    var body: some View {
        Group {
            if viewModel.folders.isEmpty && !viewModel.isScanning {
                emptyFolderState
            } else {
                libraryContent
            }
        }
        .navigationTitle("本地视频播放器")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button {
                    AppHaptics.lightTap()
                    showFolderPicker = true
                } label: {
                    Image(systemName: "folder.badge.plus")
                }

                Menu {
                    Button {
                        AppHaptics.lightTap()
                        showFolderPicker = true
                    } label: {
                        Label("添加文件夹", systemImage: "folder.badge.plus")
                    }

                    Button {
                        AppHaptics.lightTap()
                        showFilePicker = true
                    } label: {
                        Label("临时播放单个/多个视频", systemImage: "film")
                    }

                    if !viewModel.folders.isEmpty {
                        Divider()

                        Button {
                            showFolderManagerSheet = true
                        } label: {
                            Label("管理已添加文件夹（\(viewModel.folders.count)）", systemImage: "folder.fill")
                        }

                        Picker("排序方式", selection: $viewModel.sortMode) {
                            ForEach(VideoLibrarySortMode.allCases) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }

                        Toggle(isOn: $viewModel.includeSubfolders) {
                            Label("包含子文件夹", systemImage: "square.stack.3d.up")
                        }

                        Divider()

                        Button {
                            viewModel.rescanLibrary(showIndicator: true)
                        } label: {
                            Label("重新扫描全部文件夹", systemImage: "arrow.clockwise")
                        }

                        Button(role: .destructive) {
                            showClearLibraryConfirm = true
                        } label: {
                            Label("清空媒体库", systemImage: "trash")
                        }
                    }

                    if viewModel.previewCacheBytes > 0 {
                        Divider()
                        Button(role: .destructive) {
                            AppHaptics.lightTap()
                            viewModel.clearPreviewCache()
                        } label: {
                            let sizeText = ByteCountFormatter.string(fromByteCount: viewModel.previewCacheBytes, countStyle: .file)
                            Label("清理转码播放缓存（\(sizeText)）", systemImage: "internaldrive")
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
            if !viewModel.folders.isEmpty {
                viewModel.rescanLibrary(showIndicator: true)
            }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active, !viewModel.folders.isEmpty, viewModel.activePlaybackSession == nil {
                viewModel.rescanLibrary(showIndicator: false)
            }
        }
        .alert("确认清空媒体库？", isPresented: $showClearLibraryConfirm) {
            Button("取消", role: .cancel) {}
            Button("清空库", role: .destructive) {
                viewModel.clearLibrary()
            }
        } message: {
            Text("仅从播放器列表中移除已添加的文件夹，不会删除「文件」App 或 U 盘中的原视频文件，历史播放进度也会为您保留。")
        }
        .sheet(isPresented: $showFolderPicker) {
            FolderPicker { url in
                viewModel.addFolder(url)
            }
        }
        .sheet(isPresented: $showFilePicker) {
            MultiAnyFilePicker { urls in
                viewModel.openPickedVideoFiles(urls)
            }
        }
        .sheet(isPresented: $showFolderManagerSheet) {
            FolderLibraryManagerSheet(
                folders: viewModel.folders,
                selectedFolderId: $viewModel.selectedFolderId,
                onAddFolder: {
                    showFolderManagerSheet = false
                    showFolderPicker = true
                },
                onRemoveFolder: { folder in
                    viewModel.removeFolder(folder)
                },
                onClearAll: {
                    showFolderManagerSheet = false
                    viewModel.clearLibrary()
                }
            )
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
                },
                onMarkCompleted: { item, dur in
                    viewModel.markCompleted(for: item, durationSeconds: dur)
                },
                onClearProgress: { item in
                    viewModel.clearProgress(for: item)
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
                    Text("本地媒体库 · 视频播放器")
                        .font(.title3.weight(.bold))

                    Text("无需导入苹果相册，可同时添加「文件」App、iCloud 或外接 U 盘里的多个视频文件夹，自动扫描全部视频（MP4 / MOV / MKV / AVI / WebM / FLV / TS 等），保留每次观看进度并随时继续观看。")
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
                        Label("添加视频文件夹", systemImage: "folder.badge.plus")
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
                    Text(viewModel.scopedVideos.isEmpty ? "当前文件夹下未找到视频文件" : "没有符合筛选条件的视频")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        Button("添加文件夹") {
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
                    VStack(alignment: .leading, spacing: 14) {
                        if viewModel.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                           let hero = continueWatchingHeroItem {
                            ContinueWatchingBanner(
                                item: hero.item,
                                progressRecord: hero.record,
                                onPlay: {
                                    AppHaptics.mediumAction()
                                    viewModel.playVideo(hero.item)
                                }
                            )
                        }

                        HStack {
                            Text("全部视频（\(viewModel.filteredVideos.count)）")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.secondary)

                            Spacer()

                            Menu {
                                ForEach(VideoLibrarySortMode.allCases) { mode in
                                    Button {
                                        AppHaptics.selection()
                                        viewModel.sortMode = mode
                                    } label: {
                                        HStack {
                                            Text(mode.displayName)
                                            if viewModel.sortMode == mode {
                                                Image(systemName: "checkmark")
                                            }
                                        }
                                    }
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "arrow.up.arrow.down")
                                        .font(.caption2)
                                    Text(viewModel.sortMode.displayName)
                                        .font(.caption.weight(.medium))
                                }
                                .foregroundStyle(.blue)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Color.blue.opacity(0.12), in: Capsule())
                            }

                            Picker("视图", selection: $viewModel.layoutMode) {
                                Image(systemName: "square.grid.2x2").tag(VideoLibraryLayoutMode.grid)
                                Image(systemName: "list.bullet").tag(VideoLibraryLayoutMode.list)
                            }
                            .pickerStyle(.segmented)
                            .frame(width: 88)
                        }

                        if viewModel.layoutMode == .grid {
                            LazyVGrid(columns: gridColumns, spacing: 12) {
                                ForEach(viewModel.filteredVideos) { item in
                                    Button {
                                        AppHaptics.mediumAction()
                                        viewModel.playVideo(item)
                                    } label: {
                                        FolderVideoGridCard(
                                            item: item,
                                            savedProgress: viewModel.savedProgress(for: item)
                                        )
                                    }
                                    .buttonStyle(SubtlePressButtonStyle())
                                    .contextMenu {
                                        videoContextMenu(for: item)
                                    }
                                }
                            }
                        } else {
                            LazyVStack(spacing: 8) {
                                ForEach(viewModel.filteredVideos) { item in
                                    Button {
                                        AppHaptics.mediumAction()
                                        viewModel.playVideo(item)
                                    } label: {
                                        FolderVideoListRow(
                                            item: item,
                                            savedProgress: viewModel.savedProgress(for: item)
                                        )
                                    }
                                    .buttonStyle(SubtleRowButtonStyle())
                                    .contextMenu {
                                        videoContextMenu(for: item)
                                    }
                                }
                            }
                        }
                    }
                    .padding(14)
                }
                .background(Color(.systemGroupedBackground))
                .refreshable {
                    viewModel.rescanLibrary(showIndicator: true)
                }
            }
        }
        .searchable(text: $viewModel.searchText, prompt: "搜索视频文件名或文件夹")
    }

    private var continueWatchingHeroItem: (item: FolderVideoItem, record: VideoPlaybackPositionRecord?)? {
        if let entry = viewModel.continueWatchingEntry {
            return (entry.item, entry.record)
        }
        if let first = viewModel.filteredVideos.first {
            return (first, nil)
        }
        return nil
    }

    @ViewBuilder
    private func videoContextMenu(for item: FolderVideoItem) -> some View {
        Button {
            viewModel.playVideo(item)
        } label: {
            Label("播放", systemImage: "play.fill")
        }
        if viewModel.savedProgress(for: item) != nil {
            Button(role: .destructive) {
                viewModel.clearProgress(for: item)
            } label: {
                Label("清除此视频播放进度", systemImage: "arrow.counterclockwise")
            }
        }
    }

    private var headerBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                AppIconBadge(systemName: "folder.fill", tint: .blue, size: 32, iconSize: 14)

                VStack(alignment: .leading, spacing: 2) {
                    Text(viewModel.selectedFolderEntry?.folderName ?? "全部视频库")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text("\(viewModel.filteredVideos.count) 个视频 · \(viewModel.formattedTotalBytes) · \(viewModel.folders.count) 个文件夹")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    AppHaptics.lightTap()
                    showFolderManagerSheet = true
                } label: {
                    Label("按文件夹", systemImage: "folder")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(.blue)

                Button {
                    AppHaptics.lightTap()
                    viewModel.rescanLibrary(showIndicator: true)
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(.blue)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    FilterChip(
                        title: "全部文件夹 (\(viewModel.videos.count))",
                        isSelected: viewModel.selectedFolderId == nil
                    ) {
                        viewModel.selectedFolderId = nil
                        viewModel.selectedSubfolder = nil
                    }

                    ForEach(viewModel.folders) { folder in
                        FilterChip(
                            title: "\(folder.folderName) (\(folder.videoCount))",
                            isSelected: viewModel.selectedFolderId == folder.id
                        ) {
                            viewModel.selectedFolderId = (viewModel.selectedFolderId == folder.id) ? nil : folder.id
                            viewModel.selectedSubfolder = nil
                        }
                    }
                }
            }

            if viewModel.availableSubfolders.count >= 2 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        FilterChip(
                            title: "全部子目录",
                            isSelected: viewModel.selectedSubfolder == nil,
                            tint: .indigo
                        ) {
                            viewModel.selectedSubfolder = nil
                        }

                        ForEach(viewModel.availableSubfolders, id: \.self) { sub in
                            FilterChip(
                                title: sub,
                                isSelected: viewModel.selectedSubfolder == sub,
                                tint: .indigo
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

private struct ContinueWatchingBanner: View {
    let item: FolderVideoItem
    let progressRecord: VideoPlaybackPositionRecord?
    let onPlay: () -> Void

    @State private var thumbnail: UIImage?
    @State private var duration: TimeInterval?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("继续观看")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.black.opacity(0.88))

                    if let thumbnail {
                        Image(uiImage: thumbnail)
                            .resizable()
                            .scaledToFill()
                    } else {
                        Image(systemName: "play.circle.fill")
                            .font(.title2)
                            .foregroundStyle(.white.opacity(0.75))
                    }
                }
                .frame(width: 96, height: 60)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(alignment: .bottom) {
                    if let progressRecord {
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Rectangle().fill(Color.white.opacity(0.28))
                                Rectangle()
                                    .fill(progressRecord.isCompleted ? Color.green : Color.teal)
                                    .frame(width: geo.size.width * progressRecord.progressFraction)
                            }
                        }
                        .frame(height: 3)
                        .clipShape(Capsule())
                        .padding(.horizontal, 4)
                        .padding(.bottom, 3)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(item.fileName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)

                    if let progressRecord {
                        let posStr = FolderVideoLibraryService.formatDuration(progressRecord.positionSeconds)
                        let durStr = FolderVideoLibraryService.formatDuration(progressRecord.durationSeconds)
                        HStack(spacing: 6) {
                            Text(progressRecord.shortProgressLabel)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(progressRecord.isCompleted ? Color.green : Color.teal)
                            Text("·")
                            Text(progressRecord.isCompleted ? durStr : "\(posStr) / \(durStr)")
                                .monospacedDigit()
                            Text("·")
                            Text(item.formattedSize)
                                .monospacedDigit()
                        }
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    } else {
                        let durStr = duration.map { FolderVideoLibraryService.formatDuration($0) } ?? "--:--"
                        Text("0:00 / \(durStr) · \(item.formattedSize)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 4)

                Button(action: onPlay) {
                    Text(progressRecord == nil ? "开始播放" : (progressRecord?.isCompleted == true ? "重新播放" : "继续播放"))
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                }
                .buttonStyle(SubtleProminentCapsuleStyle(tint: .blue))
            }
            .padding(12)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .task(id: item.fileURL) {
            let meta = await LocalMediaThumbnailService.shared.loadThumbnail(
                for: item.asScannedMediaFile,
                rootFolderURL: item.rootFolderURL,
                maxPixelSize: 280
            )
            thumbnail = meta.thumbnail
            duration = meta.duration
        }
    }
}

private struct FolderLibraryManagerSheet: View {
    let folders: [VideoLibraryFolderEntry]
    @Binding var selectedFolderId: String?
    let onAddFolder: () -> Void
    let onRemoveFolder: (VideoLibraryFolderEntry) -> Void
    let onClearAll: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        AppHaptics.lightTap()
                        selectedFolderId = nil
                        dismiss()
                    } label: {
                        HStack {
                            Label("全部文件夹", systemImage: "tray.full.fill")
                                .foregroundStyle(.primary)
                            Spacer()
                            if selectedFolderId == nil {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(.blue)
                            }
                        }
                    }

                    ForEach(folders) { folder in
                        Button {
                            AppHaptics.lightTap()
                            selectedFolderId = folder.id
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "folder.fill")
                                    .foregroundStyle(.blue)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(folder.folderName)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text("\(folder.videoCount) 个视频 · \(folder.formattedSize)")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if selectedFolderId == folder.id {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(.blue)
                                }
                            }
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                onRemoveFolder(folder)
                            } label: {
                                Label("移除", systemImage: "trash")
                            }
                        }
                    }
                } header: {
                    Text("媒体库文件夹（\(folders.count)）")
                } footer: {
                    Text("左滑可移除单个文件夹；移除文件夹不会删除原文件，历史观看进度也会保留。")
                }

                Section {
                    Button {
                        onAddFolder()
                    } label: {
                        Label("添加文件夹", systemImage: "folder.badge.plus")
                    }

                    if !folders.isEmpty {
                        Button(role: .destructive) {
                            onClearAll()
                        } label: {
                            Label("清空媒体库", systemImage: "trash")
                        }
                    }
                }
            }
            .navigationTitle("媒体库文件夹")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") {
                        dismiss()
                    }
                }
            }
        }
    }
}

private struct FilterChip: View {
    let title: String
    let isSelected: Bool
    var tint: Color = .blue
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
                    isSelected ? tint : Color(.tertiarySystemFill),
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
    }
}

private struct FolderVideoGridCard: View {
    let item: FolderVideoItem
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
                if let saved = savedProgress {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(Color.white.opacity(0.28))
                            Rectangle()
                                .fill(saved.isCompleted ? Color.green : Color.teal)
                                .frame(width: geo.size.width * saved.progressFraction)
                        }
                    }
                    .frame(height: 3)
                    .clipShape(Capsule())
                    .padding(.horizontal, 6)
                    .padding(.bottom, 4)
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(item.fileName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                HStack(spacing: 4) {
                    Text(item.fileExtensionBadge)
                        .font(.system(size: 9, weight: .bold).monospaced())
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 3))
                    Text(item.formattedSize)
                        .monospacedDigit()
                    if let saved = savedProgress {
                        Text(saved.shortProgressLabel)
                            .fontWeight(.semibold)
                            .foregroundStyle(saved.isCompleted ? Color.green : Color.teal)
                            .monospacedDigit()
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            .padding(.horizontal, 2)
        }
        .padding(8)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .task(id: item.fileURL) {
            let meta = await LocalMediaThumbnailService.shared.loadThumbnail(
                for: item.asScannedMediaFile,
                rootFolderURL: item.rootFolderURL,
                maxPixelSize: 360
            )
            thumbnail = meta.thumbnail
            duration = meta.duration
        }
    }
}

private struct FolderVideoListRow: View {
    let item: FolderVideoItem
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
                    Text(item.fileExtensionBadge)
                        .font(.caption2.weight(.bold).monospaced())
                        .foregroundStyle(item.isExtendedFormat ? Color.indigo : Color.secondary)
                    if let sub = item.subfolderName {
                        Text(sub)
                            .lineLimit(1)
                    }
                    Text(item.formattedSize)
                        .monospacedDigit()
                    if let saved = savedProgress {
                        Text(
                            saved.isCompleted
                                ? "已看完"
                                : "\(saved.shortProgressLabel) · \(FolderVideoLibraryService.formatDuration(saved.positionSeconds))"
                        )
                        .foregroundStyle(saved.isCompleted ? Color.green : Color.teal)
                        .fontWeight(.semibold)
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
                rootFolderURL: item.rootFolderURL,
                maxPixelSize: 220
            )
            thumbnail = meta.thumbnail
            duration = meta.duration
        }
    }
}
