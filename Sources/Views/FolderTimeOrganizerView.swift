import SwiftUI

private enum OrganizerFolderPickerTarget: String, Identifiable {
    case source
    case destination

    var id: String { rawValue }
}

struct FolderTimeOrganizerView: View {
    @State private var sourceURL: URL?
    @State private var destinationURL: URL?
    @State private var options = FolderTimeOrganizerOptions()
    @State private var activePicker: OrganizerFolderPickerTarget?

    @State private var isScanning = false
    @State private var isRunning = false
    @State private var isUndoing = false
    @State private var progress = FolderTimeProgress()
    @State private var plan: FolderTimeOrganizePlan?
    @State private var lastResult: FolderTimeOrganizeResult?
    @State private var lastUndoRecords: [FolderTimeMovedRecord] = []
    @State private var lastUndoRootURL: URL?
    @State private var expandedFolders: Set<String> = []
    @State private var confirmExecute = false
    @State private var confirmUndo = false
    @State private var activeTask: Task<Void, Never>?

    @State private var noticeMood: DumplingMood = .failure
    @State private var noticeMessage: String?

    private var isBusy: Bool {
        isScanning || isRunning || isUndoing
    }

    private var canScan: Bool {
        guard let _ = sourceURL, !isBusy else { return false }
        if options.operationMode == .copyToDestination {
            return destinationURL != nil
        }
        return true
    }

    private var canExecute: Bool {
        guard let plan, plan.actionableItems > 0, !isBusy else { return false }
        if options.operationMode == .copyToDestination {
            return destinationURL != nil
        }
        return true
    }

    var body: some View {
        VStack(spacing: 0) {
            List {
                ToolIntroduction(
                    kind: .copy,
                    title: "按时间整理文件夹",
                    detail: "自动识别每张照片与视频的真实年份和月份（如 2025/8月、2026/10月），先预览分组再执行。",
                    running: isBusy
                )

                folderSelectionSection
                optionsSection

                if isScanning || isRunning {
                    progressSection
                }

                if let lastResult, !isRunning {
                    resultSection(lastResult)
                }

                if let plan, !isScanning {
                    planPreviewSection(plan)
                }
            }
            .listStyle(.insetGrouped)
            .mediaListBackground()

            if let plan, plan.totalItems > 0, !isScanning {
                bottomBar(plan)
            }
        }
        .navigationTitle("按时间整理")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(isRunning || isUndoing)
        .sheet(item: $activePicker) { target in
            FolderPicker { url in
                switch target {
                case .source:
                    sourceURL = url
                case .destination:
                    destinationURL = url
                }
                resetPlan()
            }
        }
        .confirmationDialog(
            options.operationMode == .moveInPlace ? "确认原地按时间整理？" : "确认按时间复制到目标文件夹？",
            isPresented: $confirmExecute,
            titleVisibility: .visible
        ) {
            if let plan {
                Button(options.operationMode == .moveInPlace ? "整理 \(plan.actionableItems) 项" : "复制 \(plan.actionableItems) 项") {
                    runOrganize()
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            if options.operationMode == .moveInPlace {
                Text("将把文件移动到「\(options.style.displayName)」对应目录下，实况照片与配对视频会一起移动，执行后支持一键撤销。")
            } else {
                Text("源文件保持原样不动，按「\(options.style.displayName)」目录结构复制到目标文件夹，重复文件会自动跳过。")
            }
        }
        .confirmationDialog(
            "撤销上次整理？",
            isPresented: $confirmUndo,
            titleVisibility: .visible
        ) {
            Button("恢复原位置（\(lastUndoRecords.count) 个文件）") {
                runUndo()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将把上一次原地整理移动的文件放回原来的目录，并清理变空的年月文件夹。")
        }
        .petNotice($noticeMessage, mood: noticeMood, title: "按时间整理")
        .onChange(of: options) { _ in
            resetPlan()
        }
        .onDisappear {
            activeTask?.cancel()
        }
    }

    // MARK: - Sections

    private var folderSelectionSection: some View {
        Section {
            Button {
                AppHaptics.lightTap()
                activePicker = .source
            } label: {
                HStack(spacing: 12) {
                    AppIconBadge(
                        systemName: sourceURL == nil ? "folder.badge.plus" : "folder.fill",
                        tint: MediaTheme.teal,
                        size: 38,
                        iconSize: 17
                    )
                    VStack(alignment: .leading, spacing: 2) {
                        Text(sourceURL?.lastPathComponent ?? "选择要整理的文件夹")
                            .font(.body.weight(.medium))
                            .foregroundStyle(MediaTheme.ink)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(sourceURL == nil ? "支持本机、iCloud 云盘或 U 盘" : "点击可更换来源文件夹")
                            .font(.caption)
                            .foregroundStyle(MediaTheme.muted)
                    }
                    Spacer()
                    Text(sourceURL == nil ? "选择" : "更换")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(MediaTheme.teal)
                }
                .padding(.vertical, 3)
                .contentShape(Rectangle())
            }
            .buttonStyle(SubtleRowButtonStyle())
            .disabled(isBusy)

            Picker("整理方式", selection: $options.operationMode) {
                ForEach(FolderTimeOperationMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .padding(.vertical, 2)
            .disabled(isBusy)

            if options.operationMode == .copyToDestination {
                Button {
                    AppHaptics.lightTap()
                    activePicker = .destination
                } label: {
                    HStack(spacing: 12) {
                        AppIconBadge(
                            systemName: destinationURL == nil ? "folder.badge.plus" : "folder.fill",
                            tint: MediaTheme.blue,
                            size: 38,
                            iconSize: 17
                        )
                        VStack(alignment: .leading, spacing: 2) {
                            Text(destinationURL?.lastPathComponent ?? "选择目标文件夹")
                                .font(.body.weight(.medium))
                                .foregroundStyle(MediaTheme.ink)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text("整理后的年月目录将创建在此处")
                                .font(.caption)
                                .foregroundStyle(MediaTheme.muted)
                        }
                        Spacer()
                        Text(destinationURL == nil ? "选择" : "更换")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(MediaTheme.teal)
                    }
                    .padding(.vertical, 3)
                    .contentShape(Rectangle())
                }
                .buttonStyle(SubtleRowButtonStyle())
                .disabled(isBusy)
            }
        } header: {
            MediaSectionTitle("整理位置")
        }
    }

    private var optionsSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Text("目录命名格式")
                    .font(.footnote)
                    .foregroundStyle(MediaTheme.muted)
                Picker("目录命名格式", selection: $options.style) {
                    ForEach(FolderTimeStyle.allCases) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(isBusy)
            }
            .padding(.vertical, 3)

            Toggle("包含子文件夹", isOn: $options.includeSubfolders)
                .disabled(isBusy)
            Toggle("无内嵌时间时识别文件名日期", isOn: $options.recognizeFilenameDate)
                .disabled(isBusy)
            Toggle("仍无日期时使用文件下标时间", isOn: $options.useFileDateFallback)
                .disabled(isBusy)
            if options.operationMode == .moveInPlace {
                Toggle("整理后清理空的旧子文件夹", isOn: $options.removeEmptySourceSubfolders)
                    .disabled(isBusy)
            }

            Button {
                AppHaptics.mediumAction()
                if isScanning {
                    activeTask?.cancel()
                    isScanning = false
                } else {
                    startScan()
                }
            } label: {
                HStack {
                    Spacer()
                    Label(
                        isScanning ? "停止扫描" : (plan == nil ? "扫描并预览分组" : "重新扫描"),
                        systemImage: isScanning ? "stop.circle.fill" : "magnifyingglass"
                    )
                    .font(.headline)
                    Spacer()
                }
            }
            .foregroundStyle(isScanning ? MediaTheme.destructive : MediaTheme.teal)
            .disabled(!isScanning && !canScan)
        } header: {
            MediaSectionTitle("整理规则")
        } footer: {
            Text("\(options.style.shortDescription)。按渐进顺序取时间：1. 文件本身拍摄时间（EXIF / QuickTime）→ 2. 文件名日期 → 3. 文件下标时间（修改/创建日期）；同名实况照片与配对短片会始终归入同一月份，不会拆散。")
        }
    }

    private var progressSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Dumpling(mood: .working, size: 46, symbol: "folder.fill")
                    VStack(alignment: .leading, spacing: 3) {
                        MediaShimmerText(
                            text: isScanning ? "正在读取文件拍摄时间并规划目录…" : "正在整理文件…",
                            font: .subheadline.weight(.medium)
                        )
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
                        .tint(MediaTheme.teal)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func resultSection(_ result: FolderTimeOrganizeResult) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Dumpling(
                        mood: .outcome(succeeded: result.movedOrCopiedCount, failed: result.failedCount),
                        size: 46,
                        symbol: "checkmark"
                    )
                    VStack(alignment: .leading, spacing: 3) {
                        Text(result.failedCount == 0 ? "整理完成" : "整理完成（有部分失败）")
                            .font(.headline)
                            .foregroundStyle(MediaTheme.ink)
                        Text(resultSummaryLine(result))
                            .font(.caption)
                            .foregroundStyle(MediaTheme.muted)
                            .monospacedDigit()
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                if !lastUndoRecords.isEmpty && !isUndoing {
                    Button {
                        AppHaptics.lightTap()
                        confirmUndo = true
                    } label: {
                        Label("撤销本次整理（恢复 \(lastUndoRecords.count) 个文件）", systemImage: "arrow.uturn.backward")
                            .font(.subheadline.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .tint(MediaTheme.teal)
                }
            }
            .padding(.vertical, 4)
        } header: {
            MediaSectionTitle("上次结果")
        }
    }

    private func planPreviewSection(_ plan: FolderTimeOrganizePlan) -> some View {
        Section {
            if plan.totalItems == 0 {
                HStack(spacing: 10) {
                    Image(systemName: "folder")
                        .foregroundStyle(MediaTheme.muted)
                    Text("所选文件夹中没有可整理的照片或视频。")
                        .font(.subheadline)
                        .foregroundStyle(MediaTheme.muted)
                }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text("共 \(plan.totalItems) 项 · 预计归入 \(plan.groups.count) 个目录")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(MediaTheme.ink)
                        .monospacedDigit()
                    Text("待整理 \(plan.actionableItems) 项 · 已在目标位置 \(plan.alreadyInPlaceItems) 项 · 总计 \(formattedBytes(plan.totalBytes))")
                        .font(.caption)
                        .foregroundStyle(MediaTheme.muted)
                        .monospacedDigit()
                    if plan.unknownDateItems > 0 {
                        Text("其中 \(plan.unknownDateItems) 项未识别到拍摄时间，将归入「未知日期」。")
                            .font(.caption)
                            .foregroundStyle(MediaTheme.orange)
                    }
                }
                .padding(.vertical, 2)

                ForEach(plan.groups) { group in
                    let isExpanded = expandedFolders.contains(group.targetFolder)
                    VStack(alignment: .leading, spacing: 6) {
                        Button {
                            AppHaptics.selection()
                            if isExpanded {
                                expandedFolders.remove(group.targetFolder)
                            } else {
                                expandedFolders.insert(group.targetFolder)
                            }
                        } label: {
                            HStack(spacing: 10) {
                                AppIconBadge(
                                    systemName: group.targetFolder == "未知日期" ? "questionmark.folder.fill" : "folder.fill",
                                    tint: group.targetFolder == "未知日期" ? MediaTheme.orange : MediaTheme.teal,
                                    size: 32,
                                    iconSize: 14
                                )
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(group.targetFolder)
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(MediaTheme.ink)
                                    Text(groupSubtitle(group))
                                        .font(.caption)
                                        .foregroundStyle(MediaTheme.muted)
                                        .monospacedDigit()
                                }
                                Spacer()
                                Text("\(group.items.count) 项")
                                    .font(.caption.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(MediaTheme.teal)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(MediaTheme.teal.opacity(0.10), in: Capsule())
                                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(MediaTheme.muted)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)

                        if isExpanded {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(group.items.prefix(8)) { item in
                                    HStack(spacing: 6) {
                                        Text(item.primaryRelativePath)
                                            .font(.caption.monospaced())
                                            .foregroundStyle(MediaTheme.muted)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer()
                                        if item.isLivePhotoPair {
                                            Text("实况")
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(MediaTheme.orange)
                                        }
                                        Text(item.action == .alreadyInPlace ? "已就位" : dateSourceLabel(item.dateSource))
                                            .font(.caption2)
                                            .foregroundStyle(item.action == .alreadyInPlace ? MediaTheme.success : MediaTheme.teal)
                                    }
                                }
                                if group.items.count > 8 {
                                    Text("还有 \(group.items.count - 8) 项…")
                                        .font(.caption2)
                                        .foregroundStyle(MediaTheme.muted)
                                }
                            }
                            .padding(.leading, 42)
                            .padding(.top, 2)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        } header: {
            MediaSectionTitle("目录预览（\(options.style.displayName)）")
        }
    }

    private func bottomBar(_ plan: FolderTimeOrganizePlan) -> some View {
        VStack(spacing: 0) {
            MediaHairlineDivider()
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    if plan.actionableItems == 0 {
                        Text("目录已是最新状态")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(MediaTheme.success)
                        Text("全部 \(plan.totalItems) 项均已在正确月份目录中")
                            .font(.caption)
                            .foregroundStyle(MediaTheme.muted)
                            .monospacedDigit()
                    } else {
                        Text("待整理 \(plan.actionableItems) 项 · \(plan.groups.count) 个目录")
                            .font(.subheadline.weight(.semibold))
                            .monospacedDigit()
                        Text("格式：\(options.style.displayName)")
                            .font(.caption)
                            .foregroundStyle(MediaTheme.muted)
                    }
                }

                Spacer()

                Button {
                    AppHaptics.mediumAction()
                    confirmExecute = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: options.operationMode == .moveInPlace ? "folder.badge.gearshape" : "doc.on.doc")
                            .font(.subheadline.weight(.semibold))
                        Text(isRunning ? "整理中…" : (options.operationMode == .moveInPlace ? "开始整理" : "开始复制"))
                            .font(.headline)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                }
                .buttonStyle(MediaActionStyle())
                .disabled(!canExecute)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .actionBarSurface()
    }

    // MARK: - Actions

    private func resetPlan() {
        plan = nil
        expandedFolders.removeAll()
    }

    private func startScan() {
        guard let src = sourceURL else { return }
        activeTask?.cancel()
        isScanning = true
        plan = nil
        progress = FolderTimeProgress()
        let dst = destinationURL
        let opts = options

        activeTask = Task {
            do {
                let scanned = try await FolderTimeOrganizerService.scanPlan(
                    sourceURL: src,
                    destinationURL: dst,
                    options: opts
                ) { prog in
                    Task { @MainActor in
                        progress = prog
                    }
                }
                try Task.checkCancellation()
                await MainActor.run {
                    plan = scanned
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
                    noticeMessage = "扫描失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private func runOrganize() {
        guard let src = sourceURL, let currentPlan = plan, !isRunning else { return }
        activeTask?.cancel()
        isRunning = true
        progress = FolderTimeProgress(processed: 0, total: currentPlan.actionableItems, currentFileName: "")
        let dst = destinationURL
        let opts = options

        activeTask = Task {
            do {
                let result = try await FolderTimeOrganizerService.execute(
                    plan: currentPlan,
                    sourceURL: src,
                    destinationURL: dst,
                    options: opts
                ) { prog in
                    Task { @MainActor in
                        progress = prog
                    }
                }
                await MainActor.run {
                    isRunning = false
                    lastResult = result
                    if opts.operationMode == .moveInPlace && !result.movedRecords.isEmpty {
                        lastUndoRecords = result.movedRecords
                        lastUndoRootURL = src
                    } else if opts.operationMode == .moveInPlace {
                        lastUndoRecords = []
                        lastUndoRootURL = nil
                    }
                    plan = nil
                    AppHaptics.success()
                    noticeMood = .outcome(succeeded: result.movedOrCopiedCount, failed: result.failedCount)
                    var summary = resultSummaryLine(result)
                    if !result.failureMessages.isEmpty {
                        summary += "\n\n" + result.failureMessages.prefix(3).joined(separator: "\n")
                    }
                    noticeMessage = summary
                }
            } catch is CancellationError {
                await MainActor.run {
                    isRunning = false
                }
            } catch {
                await MainActor.run {
                    isRunning = false
                    noticeMood = .failure
                    noticeMessage = "整理失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private func runUndo() {
        guard let root = lastUndoRootURL, !lastUndoRecords.isEmpty, !isUndoing else { return }
        isUndoing = true
        let records = lastUndoRecords
        Task {
            do {
                let restored = try await Task.detached(priority: .userInitiated) {
                    try FolderTimeOrganizerService.undoMove(records: records, rootURL: root)
                }.value
                await MainActor.run {
                    isUndoing = false
                    lastUndoRecords = []
                    lastUndoRootURL = nil
                    lastResult = nil
                    plan = nil
                    AppHaptics.success()
                    noticeMood = .success
                    noticeMessage = "已恢复 \(restored) 个文件到原来的位置。"
                }
            } catch {
                await MainActor.run {
                    isUndoing = false
                    noticeMood = .failure
                    noticeMessage = "撤销失败：\(error.localizedDescription)"
                }
            }
        }
    }

    // MARK: - Formatting

    private func groupSubtitle(_ group: FolderTimePlannedGroup) -> String {
        var parts: [String] = []
        if group.actionableCount > 0 { parts.append("待整理 \(group.actionableCount)") }
        if group.alreadyInPlaceCount > 0 { parts.append("已就位 \(group.alreadyInPlaceCount)") }
        parts.append(formattedBytes(group.totalBytes))
        return parts.joined(separator: " · ")
    }

    private func dateSourceLabel(_ source: MediaCreationDateResolver.Source) -> String {
        switch source {
        case .embedded: return "拍摄时间"
        case .filename: return "文件名"
        case .modification: return "文件日期"
        case .system: return "未知"
        }
    }

    private func resultSummaryLine(_ result: FolderTimeOrganizeResult) -> String {
        let verb = options.operationMode == .moveInPlace ? "已移动" : "已复制"
        var parts = ["\(verb) \(result.movedOrCopiedCount) 项"]
        if result.alreadyInPlaceCount > 0 { parts.append("原位保留 \(result.alreadyInPlaceCount) 项") }
        if result.skippedDuplicateCount > 0 { parts.append("跳过重复 \(result.skippedDuplicateCount) 项") }
        if result.removedEmptyDirsCount > 0 { parts.append("清理空目录 \(result.removedEmptyDirsCount) 个") }
        if result.failedCount > 0 { parts.append("失败 \(result.failedCount) 项") }
        return parts.joined(separator: " · ")
    }

    private func formattedBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
