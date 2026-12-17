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
        .navigationTitle(viewModel.selectedFolderId == nil ? "本地视频播放器" : viewModel.currentDirectoryTitle)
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
            Text("仅从播放器列表中移除已添加的文件夹，不会删除「文件」App 或 U 盘中的原视频文件，历史播放进度也会永久保留。")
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
                selectedFolderId: viewModel.selectedFolderId,
                onSelectRoot: {
                    viewModel.enterRootLibrary()
                },
                onSelectFolder: { folderId in
                    viewModel.enterFolder(folderId)
                },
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

                    Text("无需导入苹果相册，可添加「文件」App、iCloud 或外接 U 盘中的多个文件夹，逐级展开多级目录清晰浏览，支持横屏真全屏播放、倍速连播并永久保留每部视频的观看进度。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }

                if let error = viewModel.errorMessage {
                    PetLine(mood: .failure, text: error)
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
            navigationHeaderBar

            if viewModel.isScanning && viewModel.videos.isEmpty {
                VStack(spacing: 12) {
                    Dumpling(mood: .working, size: 72, symbol: "film")
                    Text("正在扫描文件夹中的视频…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(.systemGroupedBackground))
            } else if viewModel.isSearching {
                searchResultsContent
            } else if viewModel.selectedFolderId == nil {
                rootFoldersContent
            } else {
                directoryLevelContent
            }
        }
        .searchable(text: $viewModel.searchText, prompt: "搜索当前目录下视频或文件夹")
    }

    // MARK: - Top Navigation & Breadcrumb Bar

    private var navigationHeaderBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                if viewModel.selectedFolderId != nil {
                    Button {
                        AppHaptics.lightTap()
                        withAnimation(.easeInOut(duration: 0.16)) {
                            viewModel.navigateUp()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left")
                                .font(.caption.weight(.bold))
                            Text("上一级")
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(.blue)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.blue.opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.plain)
                } else {
                    AppIconBadge(systemName: "folder.fill", tint: .blue, size: 30, iconSize: 13)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(viewModel.selectedFolderId == nil ? "媒体库根目录" : viewModel.currentDirectoryTitle)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text("\(viewModel.scopedSubtreeVideos.count) 个视频 · \(viewModel.formattedTotalBytesInScope)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    AppHaptics.lightTap()
                    showFolderManagerSheet = true
                } label: {
                    Label("管理", systemImage: "folder")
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

            if viewModel.selectedFolderId != nil {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        Button {
                            AppHaptics.selection()
                            withAnimation(.easeInOut(duration: 0.16)) {
                                viewModel.enterRootLibrary()
                            }
                        } label: {
                            Label("媒体库", systemImage: "tray.full.fill")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color(.tertiarySystemFill), in: Capsule())
                        }
                        .buttonStyle(.plain)

                        ForEach(Array(viewModel.breadcrumbs.enumerated()), id: \.element.id) { idx, crumb in
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.tertiary)

                            let isCurrent = (idx == viewModel.breadcrumbs.count - 1)
                            Button {
                                if !isCurrent {
                                    AppHaptics.selection()
                                    withAnimation(.easeInOut(duration: 0.16)) {
                                        viewModel.navigateToBreadcrumb(subpath: crumb.subpath)
                                    }
                                }
                            } label: {
                                Text(crumb.title)
                                    .font(.caption.weight(isCurrent ? .semibold : .medium))
                                    .foregroundStyle(isCurrent ? .white : .primary)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(
                                        isCurrent ? Color.blue : Color(.tertiarySystemFill),
                                        in: Capsule()
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(.secondarySystemGroupedBackground))
    }

    // MARK: - Root Library Level (Added Folders)

    private var rootFoldersContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let entry = viewModel.continueWatchingEntry {
                    ContinueWatchingBanner(
                        item: entry.item,
                        progressRecord: entry.record,
                        onPlay: {
                            AppHaptics.mediumAction()
                            viewModel.playVideo(entry.item)
                        }
                    )
                }

                HStack {
                    Text("已添加文件夹（\(viewModel.folders.count)）")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        AppHaptics.lightTap()
                        showFolderPicker = true
                    } label: {
                        Label("添加文件夹", systemImage: "plus")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(.blue)
                }

                LazyVStack(spacing: 10) {
                    ForEach(viewModel.folders) { folder in
                        let watched = viewModel.watchedCountInFolder(folder.id)
                        Button {
                            AppHaptics.lightTap()
                            withAnimation(.easeInOut(duration: 0.16)) {
                                viewModel.enterFolder(folder.id)
                            }
                        } label: {
                            DirectoryCardRow(
                                title: folder.folderName,
                                videoCount: folder.videoCount,
                                subfolderCount: folder.subfolderCount,
                                formattedSize: folder.formattedSize,
                                watchedCount: watched
                            )
                        }
                        .buttonStyle(SubtleRowButtonStyle())
                        .contextMenu {
                            Button(role: .destructive) {
                                viewModel.removeFolder(folder)
                            } label: {
                                Label("从媒体库移除此文件夹", systemImage: "trash")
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

    // MARK: - Single Directory Level (Subfolders + Direct Videos ONLY)

    private var directoryLevelContent: some View {
        let listing = viewModel.currentLevelListing
        return Group {
            if listing.subdirectories.isEmpty && listing.directVideos.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "folder.badge.questionmark")
                        .font(.system(size: 40))
                        .foregroundStyle(.secondary)
                    Text("此目录下没有视频或子文件夹")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                    Button("返回上一级") {
                        viewModel.navigateUp()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.blue)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(.systemGroupedBackground))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let entry = viewModel.continueWatchingEntry {
                            ContinueWatchingBanner(
                                item: entry.item,
                                progressRecord: entry.record,
                                onPlay: {
                                    AppHaptics.mediumAction()
                                    viewModel.playVideo(entry.item)
                                }
                            )
                        }

                        if !listing.subdirectories.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("文件夹（\(listing.subdirectories.count)）")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.secondary)

                                LazyVStack(spacing: 8) {
                                    ForEach(listing.subdirectories) { node in
                                        Button {
                                            AppHaptics.lightTap()
                                            withAnimation(.easeInOut(duration: 0.16)) {
                                                viewModel.enterSubdirectory(node)
                                            }
                                        } label: {
                                            DirectoryCardRow(
                                                title: node.name,
                                                videoCount: node.videoCount,
                                                subfolderCount: node.directSubfolderCount,
                                                formattedSize: node.formattedSize,
                                                watchedCount: node.watchedCount
                                            )
                                        }
                                        .buttonStyle(SubtleRowButtonStyle())
                                    }
                                }
                            }
                        }

                        if !listing.directVideos.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                videoListControlsHeader(title: "视频（\(listing.directVideos.count)）")
                                videoCollectionView(items: listing.directVideos, showSubfolderPath: false)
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
    }

    // MARK: - Search Results Content

    private var searchResultsContent: some View {
        let results = viewModel.searchResults
        return Group {
            if results.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 36))
                        .foregroundStyle(.secondary)
                    Text("没有匹配的视频")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(.systemGroupedBackground))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        videoListControlsHeader(title: "搜索结果（\(results.count)）")
                        videoCollectionView(items: results, showSubfolderPath: true)
                    }
                    .padding(14)
                }
                .background(Color(.systemGroupedBackground))
            }
        }
    }

    private func videoListControlsHeader(title: String) -> some View {
        HStack {
            Text(title)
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
    }

    @ViewBuilder
    private func videoCollectionView(items: [FolderVideoItem], showSubfolderPath: Bool) -> some View {
        if viewModel.layoutMode == .grid {
            LazyVGrid(columns: gridColumns, spacing: 12) {
                ForEach(items) { item in
                    Button {
                        AppHaptics.mediumAction()
                        viewModel.playVideo(item)
                    } label: {
                        FolderVideoGridCard(
                            item: item,
                            savedProgress: viewModel.savedProgress(for: item),
                            showSubfolderPath: showSubfolderPath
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
                ForEach(items) { item in
                    Button {
                        AppHaptics.mediumAction()
                        viewModel.playVideo(item)
                    } label: {
                        FolderVideoListRow(
                            item: item,
                            savedProgress: viewModel.savedProgress(for: item),
                            showSubfolderPath: showSubfolderPath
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
}

private struct DirectoryCardRow: View {
    let title: String
    let videoCount: Int
    let subfolderCount: Int
    let formattedSize: String
    let watchedCount: Int

    var body: some View {
        HStack(spacing: 12) {
            AppIconBadge(systemName: "folder.fill", tint: .blue, size: 40, iconSize: 18)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    if subfolderCount > 0 {
                        Text("\(subfolderCount) 个子目录")
                        Text("·")
                    }
                    Text("\(videoCount) 个视频")
                        .monospacedDigit()
                    Text("·")
                    Text(formattedSize)
                        .monospacedDigit()
                    if watchedCount > 0 {
                        Text("·")
                        Text(watchedCount >= videoCount && videoCount > 0 ? "已全部观看" : "已看 \(watchedCount)/\(videoCount)")
                            .foregroundStyle(watchedCount >= videoCount ? Color.green : Color.teal)
                            .fontWeight(.semibold)
                            .monospacedDigit()
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }

            Spacer(minLength: 4)

            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

private struct ContinueWatchingBanner: View {
    let item: FolderVideoItem
    let progressRecord: VideoPlaybackPositionRecord
    let onPlay: () -> Void

    @State private var thumbnail: UIImage?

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

                VStack(alignment: .leading, spacing: 4) {
                    Text(item.fileName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)

                    let posStr = FolderVideoLibraryService.formatDuration(progressRecord.positionSeconds)
                    let durStr = FolderVideoLibraryService.formatDuration(progressRecord.durationSeconds)
                    HStack(spacing: 5) {
                        Text(progressRecord.shortProgressLabel)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(progressRecord.isCompleted ? Color.green : Color.teal)
                        Text("·")
                        Text(progressRecord.isCompleted ? durStr : "\(posStr) / \(durStr)")
                            .monospacedDigit()
                        Text("·")
                        Text(item.immediateParentFolderName)
                            .lineLimit(1)
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }

                Spacer(minLength: 4)

                Button(action: onPlay) {
                    Text(progressRecord.isCompleted ? "重播" : "继续")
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
        }
    }
}

private struct FolderLibraryManagerSheet: View {
    let folders: [VideoLibraryFolderEntry]
    let selectedFolderId: String?
    let onSelectRoot: () -> Void
    let onSelectFolder: (String) -> Void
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
                        onSelectRoot()
                        dismiss()
                    } label: {
                        HStack {
                            Label("媒体库根目录（全部文件夹）", systemImage: "tray.full.fill")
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
                            onSelectFolder(folder.id)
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
                    Text("左滑可移除单个文件夹；移除或重新添加文件夹不会删除原文件，历史观看进度将持久保留。")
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

private struct FolderVideoGridCard: View {
    let item: FolderVideoItem
    let savedProgress: VideoPlaybackPositionRecord?
    let showSubfolderPath: Bool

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

                if showSubfolderPath, let sub = item.subfolderName {
                    Text(sub)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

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
    let showSubfolderPath: Bool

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
                    if showSubfolderPath, let sub = item.subfolderName {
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
