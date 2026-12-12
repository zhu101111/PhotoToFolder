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
                    destinationModeSection
                    sourceFolderSection
                    importSettingsSection

                    if !viewModel.filteredFolderGroups.isEmpty {
                        folderGroupsSection
                    }
                }
                .listStyle(.insetGrouped)
                .scrollDismissesKeyboard(.interactively)
                .searchable(
                    text: $viewModel.searchText,
                    placement: .navigationBarDrawer(displayMode: .automatic),
                    prompt: "搜索子文件夹"
                )

                bottomBar
            }
            .navigationTitle("文件夹导入")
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
                                 ? "选择要复制到的目标文件夹（我的 iPhone / iCloud / 硬盘）"
                                 : "自动对比目标已有文件，仅复制新增部分，不覆盖旧文件")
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
            Text("导入目标")
        } footer: {
            Text(viewModel.options.destinationMode.shortDescription)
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
                        Text(viewModel.sourceFolderURL == nil
                             ? "选择包含视频或图片的来源目录（支持 U 盘 / 本机 / iCloud）"
                             : (viewModel.isFolderSyncMode
                                ? viewModel.options.folderSyncLayout.shortDescription
                                : viewModel.options.albumMode.shortDescription))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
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
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        let stillPhotoCount = max(0, scan.photoCount - scan.livePhotoCount)
                        if stillPhotoCount > 0 || (scan.livePhotoCount == 0 && scan.videoCount == 0 && scan.otherFileCount == 0) {
                            statPill(icon: "photo", text: "\(stillPhotoCount) 图", color: Color.accentColor)
                        }
                        if scan.livePhotoCount > 0 {
                            statPill(icon: "livephoto", text: "\(scan.livePhotoCount) 实况", color: .orange)
                        }
                        if scan.videoCount > 0 {
                            statPill(icon: "video", text: "\(scan.videoCount) 视频", color: .indigo)
                        }
                        if scan.incompatibleVideoCount > 0 {
                            statPill(icon: "film.stack", text: "不兼容 \(scan.incompatibleVideoCount)", color: .indigo)
                        }
                        if scan.otherFileCount > 0 {
                            statPill(icon: "doc", text: "\(scan.otherFileCount) 其他", color: .teal)
                        }
                        Spacer()
                        Text(formattedBytes(scan.totalBytes))
                            .font(.footnote.weight(.medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    if viewModel.options.incrementalSkip && (!viewModel.isFolderSyncMode || viewModel.destinationFolderURL != nil) {
                        HStack(spacing: 8) {
                            if scan.pendingCount > 0 || scan.relocateCount == 0 {
                                statPill(
                                    icon: "sparkles",
                                    text: "新增 \(scan.pendingCount) 项",
                                    color: scan.pendingCount > 0 ? .green : .secondary
                                )
                            }
                            if scan.relocateCount > 0 {
                                statPill(
                                    icon: "arrow.triangle.swap",
                                    text: "归位 \(scan.relocateCount) 项",
                                    color: .purple
                                )
                            }
                            if scan.alreadyImportedCount > 0 {
                                statPill(
                                    icon: "checkmark.circle",
                                    text: "已有 \(scan.alreadyImportedCount) 项",
                                    color: .secondary
                                )
                            }
                            if scan.conflictCount > 0 {
                                statPill(
                                    icon: "exclamationmark.triangle",
                                    text: "同名差异 \(scan.conflictCount)",
                                    color: .orange
                                )
                            }
                            Spacer()
                            if scan.alreadyImportedCount > 0 || scan.relocateCount > 0 {
                                Text("待写 \(formattedBytes(scan.pendingBytes))")
                                    .font(.caption.weight(.medium).monospacedDigit())
                                    .foregroundStyle(.green)
                            }
                        }
                    }
                }
                .padding(.vertical, 2)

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
                                Text("预览与挑选全部文件")
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(.primary)
                                Text(scan.relocateCount > 0
                                     ? "已标出「原地归位」「新增」「已有」项，可预览并单选操作"
                                     : (scan.alreadyImportedCount > 0
                                        ? "已自动标出「已有」旧文件，可筛选仅看新增并单选操作"
                                        : "查看缩略图、全屏看图/播放视频或单选操作"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(scan.alreadyImportedCount > 0 || scan.relocateCount > 0
                                 ? "待处理 \(scan.actionableCount)/\(scan.totalCount)"
                                 : "\(scan.totalCount) 项")
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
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
                                    Text("查看手机播不了的视频")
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
            Text("来源文件夹")
        } footer: {
            if let scan = viewModel.scanResult {
                if scan.totalCount == 0 {
                    Text(viewModel.isFolderSyncMode
                         ? "该文件夹内未发现符合筛选条件的文件（可开启「包含非媒体文件」同步任意文件）。"
                         : "该文件夹内未发现受支持的图片或视频（支持 JPG / PNG / HEIC / RAW / GIF / MP4 / MOV，以及 MKV / WebM / AVI / FLV / WMV / TS / RMVB 等，内置 FFmpeg 自动转码兼容）。")
                } else if viewModel.isFolderSyncMode && viewModel.destinationFolderURL == nil {
                    Text("已扫描到 \(scan.totalCount) 项。请先在上方选择「目标文件夹」，系统会自动比对并标出哪些是新增文件。")
                } else if scan.alreadyImportedCount > 0 || scan.relocateCount > 0 {
                    if viewModel.isFolderSyncMode {
                        if scan.relocateCount > 0 {
                            Text("共 \(scan.totalCount) 项 · 其中 \(scan.relocateCount) 项在目标其他位置已存在游离原件（同盘瞬移归位、零重拷），新复制 \(scan.pendingCount) 项，跳过已有 \(scan.alreadyImportedCount) 项；未匹配的杂乱旧文件绝不删除。")
                        } else {
                            Text("共 \(scan.totalCount) 项 · 目标文件夹已存在 \(scan.alreadyImportedCount) 项（自动跳过），仅复制其余 \(scan.pendingCount) 项新增文件，不会覆盖原文件。")
                        }
                    } else if scan.matchedByDestinationCount > 0 {
                        Text("共 \(scan.totalCount) 项 · 已自动识别 \(scan.alreadyImportedCount) 项在相册中（含 \(scan.matchedByDestinationCount) 项直接比对相册原有文件），仅导入新增 \(scan.pendingCount) 项。")
                    } else {
                        Text("共 \(scan.totalCount) 项 · 其中 \(scan.alreadyImportedCount) 项已在相册中（增量跳过）。导入不会修改或删除来源文件夹内容。")
                    }
                } else {
                    Text("已按文件名自然排序，操作仅读取来源文件，绝不修改或删除 U 盘与原文件夹内容。")
                }
            } else {
                Text("选择 U 盘或本地目录后，自动扫描并识别目标里已有的旧文件，只导入/复制新增加的部分。")
            }
        }
    }

    private var importSettingsSection: some View {
        Section {
            if viewModel.isFolderSyncMode {
                Picker("目标目录结构", selection: $viewModel.options.folderSyncLayout) {
                    ForEach(FolderSyncLayoutMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }

                Picker("同名不同大小处理", selection: $viewModel.options.folderConflictPolicy) {
                    ForEach(FolderConflictPolicy.allCases) { policy in
                        Text(policy.displayName).tag(policy)
                    }
                }
            } else {
                Picker("相簿归类", selection: $viewModel.options.albumMode) {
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
                Toggle("增量跳过目标已存在文件（不覆盖）", isOn: $viewModel.options.incrementalSkip)
                if viewModel.options.incrementalSkip {
                    Picker("目标其他位置已有相同文件", selection: $viewModel.options.folderDuplicatePolicy) {
                        ForEach(FolderDuplicateMatchPolicy.allCases) { policy in
                            Text(policy.displayName).tag(policy)
                        }
                    }
                }
            } else {
                Toggle("自动配对实况照片（同名图 + 视频）", isOn: $viewModel.options.pairLivePhotos)
                Toggle("增量去重（跳过已导入相册的文件）", isOn: $viewModel.options.incrementalSkip)
                if viewModel.options.incrementalSkip {
                    Toggle("自动识别相册中原有的旧文件", isOn: $viewModel.options.smartMatchExistingDestination)
                }
            }

            Toggle("后台长时间运行（切后台不中断）", isOn: $viewModel.options.experimentalBackgroundKeepAlive)
        } header: {
            Text(viewModel.isFolderSyncMode ? "复制设置" : "导入设置")
        } footer: {
            if viewModel.isFolderSyncMode {
                Text(
                    viewModel.options.transcodeIncompatibleVideosToMP4
                        ? "已开启「不兼容视频自动转为兼容 MP4」：遇到手机播不了的视频（MKV / WebM / AVI / VP9 / AV1 等）会自动无损换壳或硬编转为 MP4 写入目标文件夹，源文件不受影响。\(viewModel.options.folderDuplicatePolicy.shortDescription)"
                        : "默认原样复制视频不转码；如需让目标文件夹中的视频可直接用 iPhone 播放，可开启上方「不兼容视频自动转为兼容 MP4」。\(viewModel.options.folderDuplicatePolicy.shortDescription)"
                )
            } else {
                Text("导入苹果相册时，手机不兼容的视频会自动由内置 FFmpeg 优先无损换壳、必要时硬件转码为 MP4（不改动源文件），也可点上方「查看手机播不了的视频」手动挑选转换。开启「自动识别相册中原有的旧文件」后，以前通过其他方式导入的旧文件也能自动跳过。")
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
                                        Text("可归位 \(group.relocateCount)")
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
            Text("可自由勾选要处理的子文件夹，点击任意行右侧「预览」即可看缩略图、区分新增/已有文件并播放视频。")
        }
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
                        Text("请在顶部「导入目标」中选择目标目录")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if viewModel.scanResult != nil {
                        if viewModel.options.incrementalSkip && (skippedCount > 0 || relocateCount > 0) {
                            Text(
                                relocateCount > 0
                                    ? "新增 \(pendingCount) · 归位 \(relocateCount) · 跳过 \(skippedCount)"
                                    : "新增 \(pendingCount) 项 · 跳过已有 \(skippedCount) 项"
                            )
                                .font(.subheadline.weight(.semibold))
                                .monospacedDigit()
                            Text(pendingCount > 0
                                 ? "预计写入 \(formattedBytes(viewModel.selectedPendingBytes))"
                                 : (relocateCount > 0
                                    ? "纯同盘原地归位（0 字节额外写入）"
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
                    viewModel.startImport()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: viewModel.isFolderSyncMode ? (viewModel.selectedRelocateCount > 0 ? "arrow.triangle.2.circlepath" : "doc.on.doc") : "square.and.arrow.down")
                            .font(.subheadline.weight(.semibold))
                        Text(viewModel.isFolderSyncMode ? (viewModel.selectedRelocateCount > 0 && viewModel.selectedPendingCount == 0 ? "原地归位" : (viewModel.selectedRelocateCount > 0 ? "同步整理" : "增量复制")) : "导入到相册")
                            .font(.headline)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                }
                .buttonStyle(SubtleProminentCapsuleStyle())
                .disabled(!viewModel.canStartImport)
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
            if group.relocateCount > 0 { parts.append("归位 \(group.relocateCount)") }
            if group.alreadyImportedCount > 0 { parts.append("已有 \(group.alreadyImportedCount)") }
        }
        if group.photoCount > 0 { parts.append("\(group.photoCount) 图") }
        if group.livePhotoCount > 0 { parts.append("\(group.livePhotoCount) 实况") }
        if group.videoCount > 0 { parts.append("\(group.videoCount) 视频") }
        if group.otherFileCount > 0 { parts.append("\(group.otherFileCount) 其他") }
        parts.append(formattedBytes((group.alreadyImportedCount > 0 || group.relocateCount > 0) ? group.pendingBytes : group.totalBytes))
        return parts.joined(separator: " · ")
    }

    private func statPill(icon: String, text: String, color: Color) -> some View {
        AppStatPill(icon: icon, text: text, tint: color)
    }

    private func formattedBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
