import Photos
import SwiftUI
import UIKit

struct ContentView: View {
    @StateObject private var viewModel = MainViewModel()
    @State private var showFolderPicker = false
    @State private var showRecentlySavedPicker = false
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
            .toolbar {
                if viewModel.authStatus == .authorized || viewModel.authStatus == .limited {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button {
                            AppHaptics.lightTap()
                            showOptionsSheet = true
                        } label: {
                            Image(systemName: "slider.horizontal.3")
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
            viewModel.onAppear()
        }
        .sheet(isPresented: $showFolderPicker) {
            FolderPicker { url in
                viewModel.handleSelectedFolder(url)
            }
        }
        .sheet(isPresented: $showRecentlySavedPicker) {
            RecentlySavedPickerView(
                initialFilter: viewModel.options.mediaFilter,
                loadItems: viewModel.fetchRecentlySavedAssets,
                loadThumbnail: viewModel.fetchThumbnail
            ) { assetIds in
                viewModel.startPickedAssetsExport(assetIds: assetIds, folderName: "最近保存")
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
        .alert(
            "提示",
            isPresented: Binding(
                get: { viewModel.errorMessage != nil },
                set: { if !$0 { viewModel.errorMessage = nil } }
            )
        ) {
            Button("确定", role: .cancel) {
                viewModel.errorMessage = nil
            }
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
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
                            ProgressView()
                            Text("正在读取相簿列表…")
                                .foregroundStyle(.secondary)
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
                                    onToggle: { viewModel.toggleAlbum(album) }
                                )
                            }
                        } header: {
                            HStack {
                                Text("我的相簿（\(viewModel.filteredUserAlbums.count)）")
                                Spacer()
                                Button("全选") {
                                    viewModel.selectAllUserAlbums()
                                }
                                .font(.footnote)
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
                                    onToggle: { viewModel.toggleAlbum(album) }
                                )
                            }
                        } header: {
                            HStack {
                                Text("系统相簿")
                                Spacer()
                                if !viewModel.selectedAlbumIds.isEmpty {
                                    Button("清空勾选") {
                                        viewModel.clearSelection()
                                    }
                                    .font(.footnote)
                                    .textCase(nil)
                                }
                            }
                        } footer: {
                            Text("提示：「最近项目」包含全部照片与视频；如果只按自定义相簿归档，仅勾选「我的相簿」可避免重复导出。")
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollDismissesKeyboard(.interactively)
            .searchable(
                text: $viewModel.searchText,
                placement: .navigationBarDrawer(displayMode: .automatic),
                prompt: "搜索相簿"
            )

            bottomActionBar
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
                HStack(spacing: 12) {
                    AppIconBadge(
                        systemName: viewModel.destinationURL == nil ? "folder.badge.plus" : "folder.fill",
                        tint: viewModel.destinationURL == nil ? .orange : Color.accentColor
                    )

                    VStack(alignment: .leading, spacing: 2) {
                        Text(viewModel.destinationDisplayName)
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(viewModel.destinationURL == nil
                             ? "支持「我的 iPhone」、iCloud Drive 或外接 U 盘"
                             : viewModel.options.organizationMode.shortDescription)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer()

                    Text(viewModel.destinationURL == nil ? "选择" : "更换")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color(.tertiaryLabel))
                }
                .padding(.vertical, 3)
                .contentShape(Rectangle())
            }
            .buttonStyle(SubtleRowButtonStyle())

            if let estimate = viewModel.preflightEstimate, estimate.hasLowDiskSpaceWarning {
                HStack(spacing: 8) {
                    Image(systemName: "externaldrive.badge.exclamationmark")
                        .foregroundStyle(.orange)
                    Text("目标可用空间（\(formattedBytes(estimate.availableDestinationBytes ?? 0))）可能小于预计导出体积（约 \(formattedBytes(estimate.estimatedPendingBytes))）。")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        } header: {
            Text("导出目标")
        } footer: {
            preflightFooterView
        }
    }

    @ViewBuilder
    private var preflightFooterView: some View {
        if viewModel.destinationURL == nil {
            Text("选定后将自动记住该目录，支持断电/中断后一键续传。")
        } else if viewModel.isEstimatingPreflight {
            Text("正在预估增量跳过与所需空间…")
        } else if let estimate = viewModel.preflightEstimate {
            Text(preflightSummaryText(estimate))
        } else {
            Text("请勾选下方相簿，或使用「自选照片或视频」快速导出。")
        }
    }

    private var quickToolsSection: some View {
        Section("方式与筛选") {
            Button {
                AppHaptics.lightTap()
                if viewModel.destinationURL == nil {
                    showFolderPicker = true
                } else {
                    showRecentlySavedPicker = true
                }
            } label: {
                HStack(spacing: 12) {
                    AppIconBadge(systemName: "clock.arrow.circlepath", tint: .green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("最近保存（按下载/保存顺序）")
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                        Text("刚下载的旧日期图片或视频排在最前，支持一键快选")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color(.tertiaryLabel))
                }
                .padding(.vertical, 3)
                .contentShape(Rectangle())
            }
            .buttonStyle(SubtleRowButtonStyle())

            Button {
                AppHaptics.lightTap()
                if viewModel.destinationURL == nil {
                    showFolderPicker = true
                } else {
                    showAssetPicker = true
                }
            } label: {
                HStack(spacing: 12) {
                    AppIconBadge(systemName: "photo.on.rectangle.angled", tint: .indigo)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("从系统图库自选照片或视频")
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                        Text("调用系统选择器自由挑选后直接导出")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color(.tertiaryLabel))
                }
                .padding(.vertical, 3)
                .contentShape(Rectangle())
            }
            .buttonStyle(SubtleRowButtonStyle())

            Picker("目录结构", selection: $viewModel.options.organizationMode) {
                ForEach(FolderOrganizationMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("导出内容")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Picker("导出内容", selection: $viewModel.options.mediaFilter) {
                    ForEach(MediaFilterMode.allCases) { filter in
                        Text(filter.displayName).tag(filter)
                    }
                }
                .pickerStyle(.segmented)
            }
            .padding(.vertical, 4)
        }
    }

    private var bottomActionBar: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("已选 \(viewModel.selectedAlbumIds.count) 个相簿")
                        .font(.subheadline.weight(.semibold))
                    if let estimate = viewModel.preflightEstimate {
                        Text("待新增 \(estimate.pendingAssets) 项 · 跳过 \(estimate.alreadyExportedAssets) 项")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    } else {
                        Text("共 \(viewModel.selectedAssetCount) 个项目")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }

                Spacer()

                Button {
                    AppHaptics.mediumAction()
                    viewModel.startAlbumExport()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.subheadline.weight(.semibold))
                        Text("开始导出")
                            .font(.headline)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                }
                .buttonStyle(SubtleProminentCapsuleStyle())
                .disabled(!viewModel.canStartExport)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .background(.ultraThinMaterial)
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
                    Toggle("增量去重（跳过已导出文件）", isOn: $viewModel.options.incrementalSkip)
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
                    Text("若经常导出刚下载的旧日期图/视频，可将「文件日期」设为「使用导出时间」，让新导出文件在「文件」App 排最前；原图与视频内部的 EXIF 拍摄时间仍会 100% 完整保留。")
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
            parts.append("增量跳过 \(estimate.alreadyExportedAssets) 项")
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
