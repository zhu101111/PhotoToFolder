import Photos
import SwiftUI
import UIKit

struct ContentView: View {
    @Environment(\.dynamicTypeSize) private var type
    @StateObject private var viewModel = MainViewModel()
    private enum Shortcut { case recent, library }
    @State private var requestedShortcut: Shortcut?
    @State private var showFolderPicker = false
    @State private var showRecentlySavedPicker = false
    @State private var previewAlbum: AlbumItem?
    @State private var showAssetPicker = false
    @State private var showOptionsSheet = false

    var body: some View {
        NavigationStack {
            Group {
                if viewModel.authStatus == .authorized || viewModel.authStatus == .limited {
                    mainContent
                } else {
                    PermissionView(
                        status: viewModel.authStatus,
                        onRequestPermission: viewModel.requestPhotoPermission
                    )
                }
            }
            .navigationTitle("相册导出")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if viewModel.authStatus == .authorized || viewModel.authStatus == .limited {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button {
                            AppHaptics.lightTap()
                            showOptionsSheet = true
                        } label: {
                            Label("导出设置", systemImage: "slider.horizontal.3")
                        }
                        .accessibilityLabel("导出选项")
                    }

                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button {
                            AppHaptics.lightTap()
                            viewModel.loadAlbums()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .disabled(viewModel.isLoadingAlbums)
                        .accessibilityLabel("刷新相簿")
                    }
                }
            }
        }
        .onAppear {
            #if DEBUG && targetEnvironment(simulator)
            if SimulatorGallery.tab != nil {
                viewModel.authStatus = .authorized
                viewModel.albums = SimulatorGallery.albums
                if SimulatorGallery.shows("export-ready") {
                    viewModel.destinationURL = SimulatorGallery.folder
                    viewModel.selectedAlbumIds = ["trip"]
                }
                return
            }
            #endif
            viewModel.onAppear()
        }
        .sheet(isPresented: $showFolderPicker, onDismiss: {
            defer { requestedShortcut = nil }
            guard viewModel.destinationURL != nil, let next = requestedShortcut else { return }
            if next == .recent { showRecentlySavedPicker = true }
            else { showAssetPicker = true }
        }) {
            FolderPicker { url in
                viewModel.handleSelectedFolder(url)
            }
        }
        .sheet(isPresented: $showRecentlySavedPicker) {
            RecentlySavedPickerView(
                initialFilter: viewModel.options.mediaFilter,
                loadItems: viewModel.fetchRecentlySavedAssets,
                loadThumbnail: viewModel.fetchThumbnail,
                loadExportedAssetIds: { ids in
                    await viewModel.findExportedAssetIds(for: ids, folderName: "最近保存")
                }
            ) { assetIds in
                viewModel.startPickedAssetsExport(assetIds: assetIds, folderName: "最近保存")
            }
        }
        .sheet(item: $previewAlbum) { album in
            RecentlySavedPickerView(
                title: album.title,
                initialFilter: viewModel.options.mediaFilter,
                loadItems: { filter, limit in
                    await viewModel.fetchAlbumAssets(albumId: album.id, mediaFilter: filter, limit: limit)
                },
                loadThumbnail: viewModel.fetchThumbnail,
                loadExportedAssetIds: { ids in
                    await viewModel.findExportedAssetIds(for: ids, folderName: album.title)
                }
            ) { assetIds in
                viewModel.startPickedAssetsExport(assetIds: assetIds, folderName: album.title)
            }
        }
        .sheet(isPresented: $showAssetPicker) {
            AssetPicker(mediaFilter: viewModel.options.mediaFilter) { assetIds in
                viewModel.startPickedAssetsExport(assetIds: assetIds, folderName: "自选导出")
            }
        }
        .sheet(isPresented: $showOptionsSheet) {
            optionsSheet
        }
        .sheet(isPresented: $viewModel.showProgressSheet) {
            ExportProgressSheet(
                isExporting: viewModel.isExporting,
                experimentalKeepAliveEnabled: viewModel.options.experimentalBackgroundKeepAlive,
                progress: viewModel.exportProgress,
                summary: viewModel.exportSummary,
                onCancel: viewModel.cancelExport,
                onResume: viewModel.resumeFromCurrentSummary,
                onRetryFailures: viewModel.retryFailedItems,
                onDismiss: viewModel.dismissProgressSheet
            )
        }
        .petNotice($viewModel.errorMessage)
    }

    private var mainContent: some View {
        VStack(spacing: 0) {
            List {
                if let pending = viewModel.pendingSession, !viewModel.isExporting {
                    resumeBannerSection(pending)
                }

                if viewModel.authStatus == .limited {
                    limitedPermissionSection
                }

                destinationSection
                quickToolsSection

                if viewModel.isLoadingAlbums && viewModel.albums.isEmpty {
                    Section {
                        HStack(spacing: 12) {
                            Dumpling(mood: .working, size: 44)
                            MediaShimmerText(text: "正在读取相簿列表…", font: .subheadline)
                        }
                    }
                } else {
                    if !viewModel.filteredUserAlbums.isEmpty {
                        Section {
                            ForEach(viewModel.filteredUserAlbums) { album in
                                AlbumRowView(
                                    album: album,
                                    isSelected: viewModel.selectedAlbumIds.contains(album.id),
                                    loadThumbnail: viewModel.fetchThumbnail,
                                    onToggle: { viewModel.toggleAlbum(album) },
                                    onPreview: { previewAlbum = album }
                                )
                            }
                        } header: {
                            HStack(alignment: .firstTextBaseline) {
                                MediaSectionTitle("我的相簿（\(viewModel.filteredUserAlbums.count)）")
                                Spacer()
                                Button("全选") {
                                    AppHaptics.selection()
                                    viewModel.selectAllUserAlbums()
                                }
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(MediaTheme.teal)
                                .textCase(nil)
                            }
                        }
                    }

                    if !viewModel.filteredSmartAlbums.isEmpty {
                        Section {
                            ForEach(viewModel.filteredSmartAlbums) { album in
                                AlbumRowView(
                                    album: album,
                                    isSelected: viewModel.selectedAlbumIds.contains(album.id),
                                    loadThumbnail: viewModel.fetchThumbnail,
                                    onToggle: { viewModel.toggleAlbum(album) },
                                    onPreview: { previewAlbum = album }
                                )
                            }
                        } header: {
                            HStack(alignment: .firstTextBaseline) {
                                MediaSectionTitle("系统相簿")
                                Spacer()
                                if !viewModel.selectedAlbumIds.isEmpty {
                                    Button("清空勾选") {
                                        AppHaptics.selection()
                                        viewModel.clearSelection()
                                    }
                                    .font(.footnote.weight(.medium))
                                    .foregroundStyle(MediaTheme.teal)
                                    .textCase(nil)
                                }
                            }
                        } footer: {
                            Text("「最近项目」包含全部照片与视频。按自建相簿备份时，可跳过它以避免重复。")
                        }
                    }
                }
            }
            .listStyle(.insetGrouped).mediaListBackground()
            .scrollDismissesKeyboard(.interactively)
            .searchable(
                text: $viewModel.searchText,
                placement: .navigationBarDrawer(displayMode: .automatic),
                prompt: "搜索相簿"
            )

            if !viewModel.selectedAlbumIds.isEmpty {
                bottomActionBar
            }
        }
    }

    // MARK: - Sections

    private func resumeBannerSection(_ pending: PendingExportSession) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    settingsIcon("arrow.triangle.2.circlepath", background: .orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(pending.pauseReason)
                            .font(.subheadline.weight(.semibold))
                        Text("目标「\(pending.destinationName)」· 已处理 \(pending.processedAssets)/\(pending.totalAssets) · 新增 \(pending.exportedFiles)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }

                HStack(spacing: 10) {
                    Button {
                        viewModel.resumePendingSession()
                    } label: {
                        Text("一键继续")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    Button(role: .destructive) {
                        viewModel.dismissPendingSession()
                    } label: {
                        Text("忽略")
                            .font(.subheadline)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private var limitedPermissionSection: some View {
        Section {
            HStack(spacing: 10) {
                settingsIcon("exclamationmark.triangle.fill", background: .orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("当前仅允许访问部分照片")
                        .font(.subheadline.weight(.semibold))
                    Text("建议在「设置」中改为「完全访问」以读取全部相簿。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("设置") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    private var destinationSection: some View {
        Section {
            Button {
                AppHaptics.lightTap()
                showFolderPicker = true
            } label: {
                MediaBanner(kind: .export,
                            title: viewModel.destinationURL == nil ? "导出到文件夹" : viewModel.destinationDisplayName,
                            detail: viewModel.destinationURL == nil ? "本机、iCloud 云盘或 U 盘" : viewModel.options.organizationMode.shortDescription,
                            action: viewModel.destinationURL == nil ? "选择保存位置" : "更换保存位置")
            }
            .buttonStyle(SubtleRowButtonStyle())
            .mediaFeatureRow()

            if let estimate = viewModel.preflightEstimate, estimate.hasLowDiskSpaceWarning {
                HStack(spacing: 8) {
                    Image(systemName: "externaldrive.badge.exclamationmark")
                        .foregroundStyle(.orange)
                    Text("目标可用空间（\(formattedBytes(estimate.availableDestinationBytes ?? 0))）可能小于预计导出体积（约 \(formattedBytes(estimate.estimatedPendingBytes))）。")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        } footer: {
            preflightFooterView
        }
    }

    @ViewBuilder
    private var preflightFooterView: some View {
        if viewModel.destinationURL == nil {
            EmptyView()
        } else if viewModel.isEstimatingPreflight {
            Text("正在计算需要复制的文件大小…")
        } else if let estimate = viewModel.preflightEstimate {
            Text(preflightSummaryText(estimate))
        } else {
            EmptyView()
        }
    }

    @ViewBuilder
    private var quickToolsSection: some View {
        Section {
            let layout = type >= .xxLarge ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 12))
            layout {
                Button {
                    AppHaptics.lightTap()
                    if viewModel.destinationURL == nil { requestedShortcut = .recent; showFolderPicker = true }
                    else { showRecentlySavedPicker = true }
                } label: {
                    MediaShortcut(kind: .recent, title: "最近保存", detail: "按保存时间挑选")
                }
                Button {
                    AppHaptics.lightTap()
                    if viewModel.destinationURL == nil { requestedShortcut = .library; showFolderPicker = true }
                    else { showAssetPicker = true }
                } label: {
                    MediaShortcut(kind: .photos, title: "从图库挑选", detail: "自由选择照片和视频")
                }
            }
            .buttonStyle(SubtlePressButtonStyle())
            .fixedSize(horizontal: false, vertical: true)
            .mediaFeatureRow()
        } header: {
            MediaSectionTitle("快速挑选")
        }

        Section {
            DisclosureGroup {
                Picker("如何分文件夹", selection: $viewModel.options.organizationMode) {
                    ForEach(FolderOrganizationMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                Picker("导出内容", selection: $viewModel.options.mediaFilter) {
                    ForEach(MediaFilterMode.allCases) { filter in
                        Text(filter.displayName).tag(filter)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.vertical, 4)
            } label: {
                Label("目录与筛选", systemImage: "line.3.horizontal.decrease.circle")
                    .font(.subheadline.weight(.medium))
            }
        } header: {
            MediaSectionTitle("按相簿导出")
        } footer: {
            if !viewModel.isLoadingAlbums && viewModel.filteredUserAlbums.isEmpty && viewModel.filteredSmartAlbums.isEmpty {
                Text(viewModel.searchText.isEmpty ? "没有可读取的相簿，请检查相册访问权限。" : "没有匹配的相簿，试试其他关键词。")
            }
        }
    }

    private var bottomActionBar: some View {
        VStack(spacing: 0) {
            MediaHairlineDivider()
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("已选 \(viewModel.selectedAlbumIds.count) 个相簿")
                        .font(.subheadline.weight(.semibold))
                    if viewModel.isEstimatingPreflight {
                        HStack {
                            ProgressView().controlSize(.mini)
                            Text("正在核对已导出项目").font(.caption).foregroundStyle(.secondary)
                        }
                    } else if let estimate = viewModel.preflightEstimate {
                        if estimate.pendingAssets == 0 && estimate.alreadyExportedAssets > 0 {
                            Text("所选 \(estimate.alreadyExportedAssets) 项均已存在于目标中")
                                .font(.caption)
                                .foregroundStyle(MediaTheme.success)
                                .monospacedDigit()
                        } else {
                            Text("待新增 \(estimate.pendingAssets) 项 · 跳过 \(estimate.alreadyExportedAssets) 项")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    } else {
                        Text(viewModel.destinationURL == nil ? "请先选择保存位置" : "共 \(viewModel.selectedAssetCount) 项")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }

                Spacer()

                Button {
                    AppHaptics.mediumAction()
                    if viewModel.destinationURL == nil { showFolderPicker = true }
                    else { viewModel.startAlbumExport() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.subheadline.weight(.semibold))
                        Text(viewModel.destinationURL == nil ? "选保存位置" : "导出相簿")
                            .font(.headline)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                }
                .buttonStyle(MediaActionStyle())
                .disabled(viewModel.destinationURL != nil && !viewModel.canStartExport)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .actionBarSurface()
    }

    private var optionsSheet: some View {
        NavigationStack {
            Form {
                Section("目录与筛选") {
                    Picker("目录结构", selection: $viewModel.options.organizationMode) {
                        ForEach(FolderOrganizationMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }

                    Picker("导出内容", selection: $viewModel.options.mediaFilter) {
                        ForEach(MediaFilterMode.allCases) { filter in
                            Text(filter.displayName).tag(filter)
                        }
                    }
                }

                Section {
                    Toggle("跳过已导出的文件", isOn: $viewModel.options.incrementalSkip)
                    if viewModel.options.incrementalSkip {
                        Toggle("同时比对目标文件夹中已有文件", isOn: $viewModel.options.smartMatchExistingDestination)
                    }
                    Toggle("自动下载 iCloud 原件", isOn: $viewModel.options.allowNetworkAccess)
                    Picker("文件日期", selection: $viewModel.options.fileDateStrategy) {
                        ForEach(FileDateStrategy.allCases) { strategy in
                            Text(strategy.displayName).tag(strategy)
                        }
                    }
                    Toggle("文件名添加保存顺序编号（0001_）", isOn: $viewModel.options.preserveOrderWithNumberPrefix)
                } header: {
                    Text("核心设置")
                } footer: {
                    Text("开启「同时比对目标文件夹中已有文件」后，即使目标文件夹里的文件没有同步记录、带编号前缀或已改名，也会按文件名、大小与内容指纹自动识别并跳过重复项。若经常导出刚下载的旧日期图/视频，可将「文件日期」设为「使用导出时间」，原图 EXIF 拍摄时间仍会完整保留。")
                }

                Section {
                    Toggle("优先导出编辑后版本", isOn: $viewModel.options.preferEditedVersion)
                    Toggle("同时导出实况照片短片 (.mov)", isOn: $viewModel.options.includeLivePhotoVideo)
                } header: {
                    Text("原件策略")
                } footer: {
                    Text("所有图片与视频均采用无损分片流式直写，不做二次压缩，4K 大视频低内存运行且支持秒级取消。")
                }

                Section {
                    Toggle("后台长时间运行（切后台不中断）", isOn: $viewModel.options.experimentalBackgroundKeepAlive)
                } header: {
                    Text("后台运行")
                } footer: {
                    Text("默认开启：切后台或锁屏后通过静音混音持续维持导出（不打断音乐/语音，全部完成后自动释放不耗电）。关闭后仅在系统默认约 30 秒后台窗口内运行，超时前安全暂停并推通知。")
                }
            }
            .mediaListBackground()
            .navigationTitle("导出选项")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        showOptionsSheet = false
                    }
                }
            }
        }
    }

    // MARK: - Helpers

    private func settingsIcon(_ systemName: String, background: Color) -> some View {
        AppIconBadge(systemName: systemName, tint: background)
    }

    private func preflightSummaryText(_ estimate: ExportPreflightEstimate) -> String {
        var parts: [String] = []
        if estimate.pendingAssets > 0 {
            if estimate.estimatedPendingBytes > 0 {
                parts.append("预计新增 \(estimate.pendingAssets) 项（约 \(formattedBytes(estimate.estimatedPendingBytes))）")
            } else {
                parts.append("预计新增 \(estimate.pendingAssets) 项")
            }
        } else {
            parts.append("所选内容已全部同步")
        }
        if estimate.alreadyExportedAssets > 0 {
            if estimate.matchedByDestinationAssets > 0 {
                parts.append("已跳过 \(estimate.alreadyExportedAssets) 项（识别到目标已有 \(estimate.matchedByDestinationAssets) 项）")
            } else {
                parts.append("已跳过 \(estimate.alreadyExportedAssets) 项")
            }
        }
        if let avail = estimate.availableDestinationBytes {
            parts.append("目标可用 \(formattedBytes(avail))")
        }
        return parts.joined(separator: " · ")
    }

    private func formattedBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
