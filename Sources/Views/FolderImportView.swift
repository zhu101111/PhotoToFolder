import SwiftUI

private struct BrowserSheetTarget: Identifiable {
    let id = UUID()
    let title: String
    let files: [ScannedMediaFile]
    let initialShowOnlyIncompatible: Bool

    init(title: String, files: [ScannedMediaFile], initialShowOnlyIncompatible: Bool = false) {
        self.title = title
        self.files = files
        self.initialShowOnlyIncompatible = initialShowOnlyIncompatible
    }
}

private enum ActiveFolderPicker: String, Identifiable {
    case source
    case destination

    var id: String { rawValue }
}

struct FolderImportView: View {
    @StateObject private var viewModel = FolderImportViewModel()
    @FocusState private var isAlbumNameFocused: Bool
    @State private var activePicker: ActiveFolderPicker?
    @State private var browserTarget: BrowserSheetTarget?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                List {
                    sourceFolderSection
                    destinationModeSection
                    importSettingsSection

                    if !viewModel.filteredFolderGroups.isEmpty {
                        folderGroupsSection
                    }
                }
                .listStyle(.insetGrouped).mediaListBackground()
                .scrollDismissesKeyboard(.interactively)
                .searchable(
                    text: $viewModel.searchText,
                    placement: .navigationBarDrawer(displayMode: .automatic),
                    prompt: "搜索子文件夹"
                )

                bottomBar
            }
            .navigationTitle(viewModel.isFolderSyncMode ? "复制到文件夹" : "导入到相册")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    NavigationLink("导入记录") { ImportHistoryView() }
                }

                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        viewModel.refreshScan()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(viewModel.sourceFolderURL == nil || viewModel.isScanning)
                    .accessibilityLabel("重新扫描文件夹")
                }

                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") {
                        isAlbumNameFocused = false
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .onAppear {
            viewModel.onAppear()
        }
        .onReceive(NotificationCenter.default.publisher(for: .importHistoryChanged)) { _ in
            if !viewModel.isFolderSyncMode && !viewModel.showProgressSheet {
                viewModel.refreshScan()
            }
        }
        .sheet(item: $activePicker) { picker in
            FolderPicker { url in
                switch picker {
                case .source:
                    viewModel.handleSelectedFolder(url)
                case .destination:
                    viewModel.handleSelectedDestinationFolder(url)
                }
            }
        }
        .sheet(item: $browserTarget) { target in
            if let rootURL = viewModel.sourceFolderURL {
                FolderMediaBrowserView(
                    title: target.title,
                    rootFolderURL: rootURL,
                    files: target.files,
                    importedFileIds: viewModel.alreadyImportedFileIds,
                    relocateFileIds: viewModel.relocateFileIds,
                    relocateSourcesByFileId: viewModel.relocateSourcesByFileId,
                    conflictFileIds: viewModel.conflictFileIds,
                    destinationMode: viewModel.options.destinationMode,
                    initialShowOnlyIncompatible: target.initialShowOnlyIncompatible
                ) { chosenFiles in
                    viewModel.startImportSpecificFiles(chosenFiles)
                }
            }
        }
        .sheet(isPresented: $viewModel.showProgressSheet) {
            ImportProgressSheet(
                isImporting: viewModel.isImporting,
                destinationMode: viewModel.options.destinationMode,
                experimentalKeepAliveEnabled: viewModel.options.experimentalBackgroundKeepAlive,
                progress: viewModel.importProgress,
                summary: viewModel.importSummary,
                onCancel: viewModel.cancelImport,
                onResume: viewModel.resumeLastImport,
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

    private var destinationModeSection: some View {
        Section {
            Picker("导入目标", selection: $viewModel.options.destinationMode) {
                ForEach(ImportDestinationMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .padding(.vertical, 2)

            if viewModel.isFolderSyncMode {
                Button {
                    AppHaptics.lightTap()
                    activePicker = .destination
                } label: {
                    HStack(spacing: 12) {
                        AppIconBadge(
                            systemName: viewModel.destinationFolderURL == nil ? "folder.badge.plus" : "externaldrive.fill.badge.checkmark",
                            tint: viewModel.destinationFolderURL == nil ? .orange : .blue
                        )

                        VStack(alignment: .leading, spacing: 2) {
                            Text(viewModel.destinationDisplayName)
                                .font(.body.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(viewModel.destinationFolderURL == nil
                                 ? "选择接收文件的位置"
                                 : "文件将复制到这里")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        Spacer()

                        Text(viewModel.destinationFolderURL == nil ? "选择" : "更换")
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
            }
        } header: {
            MediaSectionTitle("保存到哪里")
        }
    }

    private var sourceFolderSection: some View {
        Section {
            Button {
                AppHaptics.lightTap()
                activePicker = .source
            } label: {
                HStack(spacing: 12) {
                    AppIconBadge(
                        systemName: viewModel.sourceFolderURL == nil ? "folder.badge.questionmark" : "folder.fill",
                        tint: viewModel.sourceFolderURL == nil ? .orange : .green
                    )

                    VStack(alignment: .leading, spacing: 2) {
                        Text(viewModel.sourceDisplayName)
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if let scan = viewModel.scanResult {
                            Text("\(scan.totalCount) 项 · \(formattedBytes(scan.totalBytes))")
                                .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                        } else {
                            Text("本机、iCloud 云盘或 U 盘").font(.caption).foregroundStyle(.secondary)
                        }
                    }

                    Spacer()

                    Text(viewModel.sourceFolderURL == nil ? "选择" : "更换")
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

            if viewModel.isScanning {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(viewModel.isFolderSyncMode
                         ? "正在扫描来源并比对目标文件夹已有文件…"
                         : "正在扫描文件夹并比对相册已有文件…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } else if let scan = viewModel.scanResult {
                if scan.totalCount > 0 {
                    let stills = max(0, scan.photoCount - scan.livePhotoCount)
                    let counts = [(stills, "张照片"), (scan.livePhotoCount, "张实况照片"),
                                  (scan.videoCount, "个视频"), (scan.otherFileCount, "个其他文件")]
                    Text(counts.filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: "  ·  "))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                    if scan.conflictCount > 0 {
                        Label("\(scan.conflictCount) 个同名文件大小不同，请检查处理方式", systemImage: "exclamationmark.triangle")
                            .font(.footnote).foregroundStyle(.orange)
                    }
                }

                if !scan.files.isEmpty {
                    Button {
                        AppHaptics.lightTap()
                        browserTarget = BrowserSheetTarget(
                            title: scan.rootFolderName,
                            files: scan.files
                        )
                    } label: {
                        HStack(spacing: 12) {
                            AppIconBadge(systemName: "photo.on.rectangle", tint: Color.accentColor)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("查看照片和视频").font(.body.weight(.medium)).foregroundStyle(.primary)
                                Text("可只看新增，也可单独挑选").font(.caption).foregroundStyle(.secondary)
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

                    if scan.incompatibleVideoCount > 0 {
                        Button {
                            AppHaptics.lightTap()
                            browserTarget = BrowserSheetTarget(
                                title: "不兼容视频（需转码）",
                                files: scan.files,
                                initialShowOnlyIncompatible: true
                            )
                        } label: {
                            HStack(spacing: 12) {
                                AppIconBadge(systemName: "film.stack.fill", tint: .indigo)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("需要转换的视频")
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(.primary)
                                    Text("已自动检测出 \(scan.incompatibleVideoCount) 个不兼容视频，可点开带进度预览或手动挑选转码")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text("\(scan.incompatibleVideoCount) 项")
                                    .font(.subheadline.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(.indigo)
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color(.tertiaryLabel))
                            }
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(SubtleRowButtonStyle())
                    }
                }
            }
        } header: {
            MediaSectionTitle("从哪个文件夹导入")
        } footer: {
            if viewModel.scanResult?.totalCount == 0 {
                Text("没有符合条件的文件，请检查文件类型和子文件夹设置。")
            }
        }
    }

    @ViewBuilder
    private var importSettingsSection: some View {
        Section {
            if viewModel.isFolderSyncMode {
                Picker("目标目录结构", selection: $viewModel.options.folderSyncLayout) {
                    ForEach(FolderSyncLayoutMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }

                Picker("同名但大小不同", selection: $viewModel.options.folderConflictPolicy) {
                    ForEach(FolderConflictPolicy.allCases) { policy in
                        Text(policy.displayName).tag(policy)
                    }
                }
            } else {
                Picker("存入相簿", selection: $viewModel.options.albumMode) {
                    ForEach(ImportAlbumMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }

                if viewModel.options.albumMode == .singleCustomAlbum {
                    HStack {
                        Text("目标相簿名")
                        Spacer()
                        TextField(
                            viewModel.sourceFolderURL?.lastPathComponent ?? "例如：旅行素材",
                            text: $viewModel.options.customAlbumName
                        )
                        .focused($isAlbumNameFocused)
                        .submitLabel(.done)
                        .onSubmit { isAlbumNameFocused = false }
                        .multilineTextAlignment(.trailing)
                        .foregroundStyle(.secondary)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text(viewModel.isFolderSyncMode ? "同步内容" : "导入内容")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Picker("筛选内容", selection: $viewModel.options.mediaFilter) {
                    ForEach(MediaFilterMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            }
            .padding(.vertical, 4)

            Toggle("包含子文件夹", isOn: $viewModel.options.includeSubfolders)

            if viewModel.isFolderSyncMode {
                if viewModel.options.mediaFilter == .all {
                    Toggle("包含非媒体文件（字幕 / 文档等）", isOn: $viewModel.options.includeNonMediaFiles)
                }
                Toggle("不兼容视频自动转为兼容 MP4", isOn: $viewModel.options.transcodeIncompatibleVideosToMP4)
                Toggle("跳过已有文件", isOn: $viewModel.options.incrementalSkip)
                if viewModel.options.incrementalSkip {
                    Picker("目标其他位置已有相同文件", selection: $viewModel.options.folderDuplicatePolicy) {
                        ForEach(FolderDuplicateMatchPolicy.allCases) { policy in
                            Text(policy.displayName).tag(policy)
                        }
                    }
                }
            } else {
                Toggle("将同名照片和视频合成实况照片", isOn: $viewModel.options.pairLivePhotos)
                Toggle("跳过已导入的文件", isOn: $viewModel.options.incrementalSkip)
                if viewModel.options.incrementalSkip {
                    Toggle("也检查通过其他方式保存的照片和视频", isOn: $viewModel.options.smartMatchExistingDestination)
                }
            }

            Toggle("切换应用后继续处理", isOn: $viewModel.options.experimentalBackgroundKeepAlive)
        } header: {
            MediaSectionTitle(viewModel.isFolderSyncMode ? "复制方式" : "如何整理照片")
        } footer: {
            if viewModel.isFolderSyncMode {
                if viewModel.options.incrementalSkip { Text(viewModel.options.folderDuplicatePolicy.shortDescription) }
            } else {
                Text("不兼容的视频将转为 MP4。来源文件保留在原处。")
            }
        }
        if !viewModel.isFolderSyncMode {
            Section {
                Toggle("自动从文件名识别时间（适配微信图片/视频）", isOn: $viewModel.options.recognizeFilenameDate)
                Toggle("无时间信息时回退使用文件修改时间", isOn: $viewModel.options.useModificationDateFallback)
            } header: {
                MediaSectionTitle("相册中的拍摄时间")
            } footer: {
                Text("优先保留原始拍摄时间。文件名只有日期时，按当天中午 12 点保存。转存可能改变文件修改时间。")
            }
        }
    }

    private var folderGroupsSection: some View {
        Section {
            ForEach(viewModel.filteredFolderGroups) { group in
                HStack(spacing: 12) {
                    Button {
                        AppHaptics.selection()
                        withAnimation(.spring(response: 0.22, dampingFraction: 0.76)) {
                            viewModel.toggleGroup(group)
                        }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: viewModel.selectedGroupIds.contains(group.id) ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 22))
                                .foregroundStyle(
                                    viewModel.selectedGroupIds.contains(group.id)
                                        ? Color.accentColor
                                        : Color(.tertiaryLabel)
                                )
                                .scaleEffect(viewModel.selectedGroupIds.contains(group.id) ? 1.04 : 1.0)
                                .animation(.spring(response: 0.22, dampingFraction: 0.72), value: viewModel.selectedGroupIds.contains(group.id))

                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(group.displayName)
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    if group.actionableCount == 0 && group.alreadyImportedCount > 0 {
                                        Text("已全有")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(.green)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.green.opacity(0.14), in: Capsule())
                                    } else if group.relocateCount > 0 {
                                        Text("可移动 \(group.relocateCount)")
                                            .font(.caption2.weight(.semibold).monospacedDigit())
                                            .foregroundStyle(.purple)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.purple.opacity(0.13), in: Capsule())
                                    }
                                    if group.incompatibleVideoCount > 0 {
                                        Text("需转码 \(group.incompatibleVideoCount)")
                                            .font(.caption2.weight(.semibold).monospacedDigit())
                                            .foregroundStyle(.indigo)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.indigo.opacity(0.13), in: Capsule())
                                    }
                                }
                                Text(groupSubtitle(group))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }

                            Spacer(minLength: 4)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(SubtleRowButtonStyle())

                    Button {
                        AppHaptics.lightTap()
                        browserTarget = BrowserSheetTarget(
                            title: group.displayName,
                            files: group.files
                        )
                    } label: {
                        Label("预览", systemImage: "eye")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .foregroundStyle(Color.accentColor)
                            .background(Color.accentColor.opacity(0.11), in: Capsule())
                    }
                    .buttonStyle(SubtlePressButtonStyle())
                }
                .padding(.vertical, 2)
            }
        } header: {
            HStack {
                Text("文件夹列表（\(viewModel.filteredFolderGroups.count)）")
                Spacer()
                let hasMixedPending = viewModel.folderGroups.contains { $0.actionableCount > 0 }
                    && viewModel.folderGroups.contains { $0.actionableCount == 0 }
                if hasMixedPending {
                    Button("仅选待处理") {
                        viewModel.selectGroupsWithPendingFiles()
                    }
                    .font(.footnote)
                    .textCase(nil)
                }
                if viewModel.selectedGroupIds.count == viewModel.folderGroups.count && !viewModel.folderGroups.isEmpty {
                    Button("清空勾选") {
                        viewModel.clearGroupSelection()
                    }
                    .font(.footnote)
                    .textCase(nil)
                } else {
                    Button("全选") {
                        viewModel.selectAllGroups()
                    }
                    .font(.footnote)
                    .textCase(nil)
                }
            }
        } footer: {
            Text("勾选要处理的文件夹。点「预览」查看内容。")
        }
    }

    private var primaryActionTitle: String {
        guard viewModel.sourceFolderURL != nil else { return "选来源" }
        guard viewModel.isFolderSyncMode else { return "导入到相册" }
        guard viewModel.destinationFolderURL != nil else { return "选目标" }
        guard viewModel.selectedRelocateCount > 0 else { return "开始复制" }
        return viewModel.selectedPendingCount == 0 ? "移动已有文件" : "复制并移动"
    }

    private var bottomBar: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    let selectedCount = viewModel.selectedFilesForImport.count
                    let pendingCount = viewModel.selectedPendingCount
                    let relocateCount = viewModel.selectedRelocateCount
                    let skippedCount = viewModel.selectedAlreadyImportedCount

                    if viewModel.sourceFolderURL == nil {
                        Text("尚未选择来源文件夹")
                            .font(.subheadline.weight(.semibold))
                        Text("请选择 U 盘或本地素材目录")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if viewModel.isFolderSyncMode && viewModel.destinationFolderURL == nil {
                        Text("尚未选择目标文件夹")
                            .font(.subheadline.weight(.semibold))
                        Text("在「保存到哪里」中选择文件夹")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if viewModel.scanResult != nil {
                        if viewModel.options.incrementalSkip && (skippedCount > 0 || relocateCount > 0) {
                            Text(
                                relocateCount > 0
                                    ? "新增 \(pendingCount) · 移动 \(relocateCount) · 跳过 \(skippedCount)"
                                    : "新增 \(pendingCount) 项 · 跳过 \(skippedCount) 项"
                            )
                                .font(.subheadline.weight(.semibold))
                                .monospacedDigit()
                            Text(pendingCount > 0
                                 ? "需要空间 \(formattedBytes(viewModel.selectedPendingBytes))"
                                 : (relocateCount > 0
                                    ? "只移动已有文件"
                                    : "所选文件均已存在于目标中"))
                                .font(.caption)
                                .foregroundStyle((pendingCount > 0 || relocateCount > 0) ? Color.secondary : Color.green)
                                .monospacedDigit()
                        } else {
                            Text("已选 \(viewModel.selectedGroupIds.count) 组 · \(selectedCount) 个文件")
                                .font(.subheadline.weight(.semibold))
                                .monospacedDigit()
                            Text("预计体积 \(formattedBytes(viewModel.selectedTotalBytes))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    } else {
                        Text("等待扫描结果")
                            .font(.subheadline.weight(.semibold))
                        Text("正在读取文件夹信息…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                Button {
                    AppHaptics.mediumAction()
                    if viewModel.sourceFolderURL == nil { activePicker = .source }
                    else if viewModel.isFolderSyncMode && viewModel.destinationFolderURL == nil { activePicker = .destination }
                    else { viewModel.startImport() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: viewModel.isFolderSyncMode ? (viewModel.selectedRelocateCount > 0 ? "arrow.triangle.2.circlepath" : "doc.on.doc") : "square.and.arrow.down")
                            .font(.subheadline.weight(.semibold))
                        Text(primaryActionTitle)
                            .font(.headline)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                }
                .buttonStyle(SubtleProminentCapsuleStyle())
                .disabled(!viewModel.canStartImport && viewModel.sourceFolderURL != nil && (!viewModel.isFolderSyncMode || viewModel.destinationFolderURL != nil))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .background(.ultraThinMaterial)
    }

    private func groupSubtitle(_ group: ImportFolderGroup) -> String {
        var parts: [String] = []
        if group.alreadyImportedCount > 0 || group.relocateCount > 0 {
            if group.pendingCount > 0 { parts.append("新增 \(group.pendingCount)") }
            if group.relocateCount > 0 { parts.append("移动 \(group.relocateCount)") }
            if group.alreadyImportedCount > 0 { parts.append("已有 \(group.alreadyImportedCount)") }
        }
        if group.photoCount > 0 { parts.append("\(group.photoCount) 图") }
        if group.livePhotoCount > 0 { parts.append("\(group.livePhotoCount) 实况") }
        if group.videoCount > 0 { parts.append("\(group.videoCount) 视频") }
        if group.otherFileCount > 0 { parts.append("\(group.otherFileCount) 其他") }
        parts.append(formattedBytes((group.alreadyImportedCount > 0 || group.relocateCount > 0) ? group.pendingBytes : group.totalBytes))
        return parts.joined(separator: " · ")
    }

    private func formattedBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
