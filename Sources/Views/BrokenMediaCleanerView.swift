import SwiftUI

struct BrokenMediaCleanerView: View {
    @State private var folderURL: URL?
    @State private var includeSubfolders = true
    @State private var showFolderPicker = false

    @State private var isScanning = false
    @State private var isDeleting = false
    @State private var progress = BrokenMediaScanProgress()
    @State private var scanResult: BrokenMediaScanResult?
    @State private var selectedIds: Set<String> = []
    @State private var previewItem: BrokenMediaItem?
    @State private var previewAccess: URL?
    @State private var confirmDelete = false
    @State private var scanTask: Task<Void, Never>?

    @State private var noticeMood: DumplingMood = .failure
    @State private var noticeMessage: String?

    private var selectedItems: [BrokenMediaItem] {
        guard let result = scanResult else { return [] }
        return result.brokenItems.filter { selectedIds.contains($0.id) }
    }

    private var selectedBytes: Int64 {
        selectedItems.reduce(0) { $0 + max(0, $1.fileSize) }
    }

    var body: some View {
        VStack(spacing: 0) {
            List {
                ToolIntroduction(
                    kind: .diagnostics,
                    title: "检测损坏与残缺媒体",
                    detail: "找出后缀为图片或视频但实际为空、截断、损坏或网页错误页的文件，确认后再一键清理。",
                    running: isScanning || isDeleting
                )

                scanControlsSection

                if isScanning {
                    scanningProgressSection
                }

                if let result = scanResult, !isScanning {
                    resultSummarySection(result)
                    ForEach(BrokenMediaReason.allCases) { reason in
                        let groupItems = result.brokenItems.filter { $0.reason == reason }
                        if !groupItems.isEmpty {
                            brokenGroupSection(reason: reason, items: groupItems)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .mediaListBackground()

            if let result = scanResult, !result.brokenItems.isEmpty, !isScanning {
                bottomBar
            }
        }
        .navigationTitle("损坏媒体清理")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(isDeleting)
        .sheet(isPresented: $showFolderPicker) {
            FolderPicker { url in
                folderURL = url
                scanResult = nil
                selectedIds.removeAll()
                showFolderPicker = false
            }
        }
        .fullScreenCover(item: $previewItem, onDismiss: {
            previewAccess?.stopAccessingSecurityScopedResource()
            previewAccess = nil
        }) { item in
            if let folder = folderURL {
                NavigationStack {
                    ZStack {
                        Color.black.ignoresSafeArea()
                        if item.kind == .video {
                            LocalVideoPreviewPlayer(
                                fileURL: item.fileURL,
                                rootFolderURL: folder,
                                fileSize: item.fileSize,
                                needsTranscode: MediaFileClassifier.isExtendedVideoExtension(item.fileURL),
                                isActive: true
                            )
                        } else {
                            LocalZoomableImageView(fileURL: item.fileURL, rootFolderURL: folder)
                        }
                    }
                    .onAppear {
                        if previewAccess == nil && folder.startAccessingSecurityScopedResource() {
                            previewAccess = folder
                        }
                    }
                    .navigationTitle(item.fileURL.lastPathComponent)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") { previewItem = nil }
                        }
                    }
                }
            }
        }
        .confirmationDialog(
            "永久删除已选损坏文件？",
            isPresented: $confirmDelete,
            titleVisibility: .visible
        ) {
            Button("永久删除 \(selectedItems.count) 项", role: .destructive) {
                deleteSelected()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("删除后无法从「最近删除」恢复，仅删除勾选的损坏文件，正常照片和视频不会被触碰。")
        }
        .petNotice($noticeMessage, mood: noticeMood, title: "损坏媒体清理")
        .onDisappear {
            scanTask?.cancel()
        }
    }

    // MARK: - Sections

    private var scanControlsSection: some View {
        Section {
            Button {
                AppHaptics.lightTap()
                showFolderPicker = true
            } label: {
                HStack(spacing: 12) {
                    AppIconBadge(
                        systemName: folderURL == nil ? "folder.badge.plus" : "folder.fill",
                        tint: MediaTheme.violet,
                        size: 38,
                        iconSize: 17
                    )
                    VStack(alignment: .leading, spacing: 2) {
                        Text(folderURL?.lastPathComponent ?? "选择要检测的文件夹")
                            .font(.body.weight(.medium))
                            .foregroundStyle(MediaTheme.ink)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(folderURL == nil ? "支持本机、iCloud 云盘或 U 盘" : "点击可更换检测目录")
                            .font(.caption)
                            .foregroundStyle(MediaTheme.muted)
                    }
                    Spacer()
                    Text(folderURL == nil ? "选择" : "更换")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(MediaTheme.teal)
                }
                .padding(.vertical, 3)
                .contentShape(Rectangle())
            }
            .buttonStyle(SubtleRowButtonStyle())
            .disabled(isScanning || isDeleting)

            Toggle("包含子文件夹", isOn: $includeSubfolders)
                .disabled(isScanning || isDeleting)

            Button {
                AppHaptics.mediumAction()
                if isScanning {
                    scanTask?.cancel()
                    isScanning = false
                } else {
                    startScan()
                }
            } label: {
                HStack {
                    Spacer()
                    Label(
                        isScanning ? "停止检测" : (scanResult == nil ? "开始检测损坏文件" : "重新检测"),
                        systemImage: isScanning ? "stop.circle.fill" : "stethoscope"
                    )
                    .font(.headline)
                    Spacer()
                }
            }
            .foregroundStyle(isScanning ? MediaTheme.destructive : MediaTheme.teal)
            .disabled((!isScanning && folderURL == nil) || isDeleting)
        } header: {
            MediaSectionTitle("检测位置")
        } footer: {
            Text("逐项校验图片解码结构（含残缺 PNG/JPG）与视频音画轨（MKV/AVI/FLV 等格式通过内置解码器复核，不会误判正常视频）。")
        }
    }

    private var scanningProgressSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Dumpling(mood: .working, size: 46, symbol: "magnifyingglass")
                    VStack(alignment: .leading, spacing: 3) {
                        MediaShimmerText(text: "正在逐项校验图片与视频完整性…", font: .subheadline.weight(.medium))
                        if !progress.currentFileName.isEmpty {
                            Text(progress.currentFileName)
                                .font(.caption.monospaced())
                                .foregroundStyle(MediaTheme.muted)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    Spacer()
                    if progress.total > 0 {
                        Text("\(progress.processed) / \(progress.total)")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(MediaTheme.muted)
                    }
                }
                if progress.total > 0 {
                    ProgressView(value: progress.fraction)
                        .tint(MediaTheme.violet)
                }
                if progress.foundBrokenCount > 0 {
                    Text("已发现 \(progress.foundBrokenCount) 个疑似损坏文件")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(MediaTheme.orange)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func resultSummarySection(_ result: BrokenMediaScanResult) -> some View {
        Section {
            if result.brokenItems.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 38))
                        .foregroundStyle(MediaTheme.success)
                    Text("未发现损坏或无法打开的媒体文件")
                        .font(.headline)
                        .foregroundStyle(MediaTheme.ink)
                    Text("已校验 \(result.checkedCount) 个图片与视频文件，全部正常可打开。")
                        .font(.caption)
                        .foregroundStyle(MediaTheme.muted)
                        .monospacedDigit()
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("发现 \(result.brokenItems.count) 个损坏或无法打开的文件")
                            .font(.headline)
                            .foregroundStyle(MediaTheme.ink)
                        Text("共检查 \(result.checkedCount) 项 · 正常 \(result.healthyCount) 项 · 损坏占用 \(formattedBytes(result.totalBrokenBytes))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(MediaTheme.muted)
                    }

                    HStack(spacing: 10) {
                        Button {
                            AppHaptics.selection()
                            selectedIds = Set(result.brokenItems.map(\.id))
                        } label: {
                            Text("全选损坏项")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .foregroundStyle(.white)
                                .background(MediaTheme.action, in: Capsule())
                        }
                        .buttonStyle(.borderless)

                        if !selectedIds.isEmpty {
                            Button {
                                AppHaptics.selection()
                                selectedIds.removeAll()
                            } label: {
                                Text("取消勾选")
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .foregroundStyle(MediaTheme.muted)
                                    .background(MediaTheme.secondary, in: Capsule())
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    .disabled(isDeleting)

                    if result.skippedUnreadableCount > 0 {
                        Text("另有 \(result.skippedUnreadableCount) 项因系统权限限制跳过读取。")
                            .font(.caption2)
                            .foregroundStyle(MediaTheme.muted)
                    }
                }
                .padding(.vertical, 4)
            }
        } header: {
            MediaSectionTitle("检测结果")
        }
    }

    private func brokenGroupSection(reason: BrokenMediaReason, items: [BrokenMediaItem]) -> some View {
        Section {
            ForEach(items) { item in
                let marked = selectedIds.contains(item.id)
                HStack(spacing: 10) {
                    Button {
                        AppHaptics.selection()
                        if !selectedIds.insert(item.id).inserted {
                            selectedIds.remove(item.id)
                        }
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            MediaSelectionMark(selected: marked)
                                .padding(.top, 2)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.relativePath)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(MediaTheme.ink)
                                    .multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: true)
                                Text("\(formattedBytes(item.fileSize)) · \(item.detail)")
                                    .font(.caption)
                                    .foregroundStyle(MediaTheme.muted)
                                    .monospacedDigit()
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityAddTraits(marked ? .isSelected : [])

                    if item.fileSize > 0 {
                        Button {
                            AppHaptics.lightTap()
                            previewItem = item
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: item.kind == .video ? "play.circle.fill" : "eye")
                                Text("预览")
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(MediaTheme.teal)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(MediaTheme.teal.opacity(0.10), in: Capsule())
                            .overlay(Capsule().strokeBorder(MediaTheme.teal.opacity(0.22), lineWidth: 0.65))
                            .fixedSize()
                            .frame(minHeight: 40)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("尝试预览 \(item.relativePath)")
                    }
                }
                .disabled(isDeleting)
            }
        } header: {
            HStack(spacing: 6) {
                Image(systemName: reason.symbol)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(MediaTheme.destructive)
                MediaSectionTitle("\(reason.title)（\(items.count)）")
            }
        }
    }

    private var bottomBar: some View {
        VStack(spacing: 0) {
            MediaHairlineDivider()
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("已选 \(selectedItems.count) 项")
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                    Text(selectedItems.isEmpty ? "请勾选要清理的损坏文件" : "预计释放 \(formattedBytes(selectedBytes))")
                        .font(.caption)
                        .foregroundStyle(MediaTheme.muted)
                        .monospacedDigit()
                }
                Spacer()
                Button(role: .destructive) {
                    AppHaptics.mediumAction()
                    confirmDelete = true
                } label: {
                    Label(isDeleting ? "清理中…" : "清理选中项", systemImage: "trash")
                        .font(.headline)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                }
                .buttonStyle(MediaActionStyle(tint: MediaTheme.destructiveFill))
                .disabled(selectedItems.isEmpty || isDeleting)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .actionBarSurface()
    }

    // MARK: - Actions

    private func startScan() {
        guard let folder = folderURL else { return }
        scanTask?.cancel()
        isScanning = true
        scanResult = nil
        selectedIds.removeAll()
        progress = BrokenMediaScanProgress()
        let recursive = includeSubfolders

        scanTask = Task {
            do {
                let result = try await BrokenMediaCleanerService.scan(
                    folder: folder,
                    includeSubfolders: recursive
                ) { prog in
                    Task { @MainActor in
                        progress = prog
                    }
                }
                try Task.checkCancellation()
                await MainActor.run {
                    scanResult = result
                    selectedIds = Set(result.brokenItems.map(\.id))
                    isScanning = false
                    AppHaptics.success()
                }
            } catch is CancellationError {
                await MainActor.run {
                    isScanning = false
                }
            } catch {
                await MainActor.run {
                    isScanning = false
                    noticeMood = .failure
                    noticeMessage = "检测失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private func deleteSelected() {
        guard let folder = folderURL, let current = scanResult, !selectedItems.isEmpty, !isDeleting else { return }
        let targets = selectedItems
        isDeleting = true
        Task {
            let outcome = await Task.detached(priority: .userInitiated) {
                BrokenMediaCleanerService.delete(folder: folder, items: targets)
            }.value
            await MainActor.run {
                let remaining = current.brokenItems.filter { !outcome.removedIDs.contains($0.id) }
                scanResult = BrokenMediaScanResult(
                    checkedCount: current.checkedCount,
                    healthyCount: current.healthyCount,
                    brokenItems: remaining,
                    skippedUnreadableCount: current.skippedUnreadableCount
                )
                selectedIds.subtract(outcome.removedIDs)
                isDeleting = false
                noticeMood = .outcome(succeeded: outcome.removedCount, failed: outcome.failedCount)
                if outcome.failedCount == 0 {
                    noticeMessage = "已永久删除 \(outcome.removedCount) 个损坏文件。"
                } else {
                    var msg = "已删除 \(outcome.removedCount) 项，失败 \(outcome.failedCount) 项。"
                    if !outcome.failureMessages.isEmpty {
                        msg += "\n\n" + outcome.failureMessages.prefix(3).joined(separator: "\n")
                    }
                    noticeMessage = msg
                }
            }
        }
    }

    private func formattedBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
