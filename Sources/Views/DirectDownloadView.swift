import SwiftUI
import UIKit

struct LiveDownloadFormatPicker: View {
    @Binding var format: LiveDownloadFormat

    var body: some View {
        HStack {
            Text("实况保存为")
            Picker("实况保存为", selection: $format) {
                Text("实况照片").tag(LiveDownloadFormat.livePhoto)
                Text("普通视频").tag(LiveDownloadFormat.video)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
        }
    }
}

struct DirectDownloadView: View {
    private enum InputField: Hashable {
        case linkInput
        case albumName
        case customReferer
        case customCookie
    }

    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var type
    @StateObject private var viewModel = DirectDownloadViewModel()
    @FocusState private var focusedField: InputField?
    @State private var showFolderPicker = false
    @State private var showAdvancedHeaders = false
    @State private var selectedHistoryRecord: DownloadHistoryRecord?
    @State private var copiedRecordId: UUID?
    @State private var copiedTaskId: UUID?
    @State private var confirmStop = false
    @State private var showClearRecordsConfirm = false

    private static let historyDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter
    }()

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                List {
                    linkInputSection
                    if !viewModel.tasks.isEmpty { tasksSection }
                    saveTargetSection
                    embeddedBrowserSection

                    if !viewModel.historyRecords.isEmpty {
                        historySection
                    }
                }
                .listStyle(.insetGrouped).mediaListBackground()
                .scrollDismissesKeyboard(.interactively)

                if viewModel.isResolvingXPosts && viewModel.extraction == nil {
                    ExtractionIndicator(title: "正在重新提取", detail: "提取完成后将重试下载")
                } else if viewModel.isCheckingDuplicates {
                    PetLine(mood: .working, text: "正在核对下载记录", symbol: "magnifyingglass")
                }
                if viewModel.isDownloading || viewModel.isCheckingDuplicates || viewModel.isResolvingXPosts || !viewModel.inputText.isEmpty {
                    bottomBar
                }
            }
            .alert(
                "检测到重复下载",
                isPresented: Binding(
                    get: { viewModel.pendingDuplicatePrompt != nil },
                    set: { if !$0 { viewModel.cancelPendingDuplicateDownload() } }
                ),
                presenting: viewModel.pendingDuplicatePrompt
            ) { prompt in
                if !prompt.nonDuplicateTasks.isEmpty {
                    Button("跳过重复，仅下新增（\(prompt.nonDuplicateTasks.count) 项）") {
                        viewModel.confirmDownloadSkippingDuplicates()
                    }
                }
                Button("仍然下载（共 \(prompt.allCandidateTasks.count) 项）") {
                    viewModel.confirmDownloadIncludingDuplicates()
                }
                Button("取消", role: .cancel) {
                    viewModel.cancelPendingDuplicateDownload()
                }
            } message: { prompt in
                Text(prompt.alertMessage)
            }
            .navigationTitle("链接下载")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if focusedField != nil {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button("收起键盘") {
                            dismissKeyboard()
                        }
                    }
                }

                if viewModel.hasClearableRecords && !viewModel.isDownloading {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button("清空记录") {
                            dismissKeyboard()
                            if !viewModel.historyRecords.isEmpty {
                                showClearRecordsConfirm = true
                            } else {
                                viewModel.clearFinishedTasks()
                            }
                        }
                    }
                }

                ToolbarItemGroup(placement: .keyboard) {
                    if focusedField == .linkInput {
                        Button {
                            AppHaptics.lightTap()
                            viewModel.pasteFromClipboard()
                            dismissKeyboard()
                        } label: {
                            Label("粘贴", systemImage: "doc.on.clipboard")
                        }
                    }
                    Spacer()
                    Button("完成") {
                        dismissKeyboard()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .overlay {
            if let progress = viewModel.extraction {
                ExtractionOverlay(progress: progress) {
                    AppHaptics.lightTap()
                    viewModel.cancelExtraction()
                }
                .id(progress.id)
            }
        }
        .onAppear {
            #if DEBUG && targetEnvironment(simulator)
            if SimulatorGallery.shows("download-ready") {
                viewModel.inputText = "https://example.org/trip.mp4"
                return
            }
            #endif
            viewModel.refreshHistoryRetention()
        }
        .sheet(isPresented: $showFolderPicker) {
            FolderPicker { url in
                viewModel.handleSelectedFolder(url)
            }
        }
        .sheet(isPresented: $viewModel.showXPreviewSheet) {
            XPostPreviewSheet(model: viewModel, liveFormat: $viewModel.options.liveFormat) { selectedMedia in
                viewModel.downloadResolvedXMedia(selectedMedia)
            }
        }
        .sheet(item: $viewModel.browserLaunchRequest) { req in
            WebBrowserExtractorView(
                initialURL: req.initialURL,
                initialPlatform: req.platform,
                liveFormat: $viewModel.options.liveFormat
            ) { capturedItems, cookiesByItemId in
                viewModel.enqueueCapturedMedia(capturedItems, cookiesByItemId: cookiesByItemId)
            }
        }
        .sheet(item: $selectedHistoryRecord) { record in
            DownloadRecordDetailSheet(
                record: record,
                onOpenInBrowser: { url in
                    viewModel.openEmbeddedBrowser(url: url)
                },
                onDelete: {
                    viewModel.deleteHistoryRecord(record)
                }
            )
        }
        .confirmationDialog(
            "清空全部已下载记录？",
            isPresented: $showClearRecordsConfirm,
            titleVisibility: .visible
        ) {
            Button("清空 \(viewModel.historyRecords.count) 条记录", role: .destructive) {
                viewModel.clearAllRecords()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("仅清空下载记录，不会删除已保存到相册或文件夹中的文件。")
        }
        .overlay(alignment: .top) {
            if let key = copiedRecordId ?? copiedTaskId {
                PetCelebration(title: "链接已复制").id(key)
            }
        }
        .petNotice($viewModel.errorMessage)
        .petNotice($viewModel.extractionFailure, title: DumplingMood.failure.extractionLine)
    }

    // MARK: - Sections

    private var embeddedBrowserSection: some View {
        Section {
            let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 10))
            layout {
                ForEach(SupportedWebPlatform.allCases) { platform in
                    Button {
                        AppHaptics.lightTap()
                        dismissKeyboard()
                        viewModel.openEmbeddedBrowser(for: platform)
                    } label: {
                        VStack(spacing: 6) {
                            AppPlatformBadge(platform: platform, size: 36)
                            Text(platform.shortName).font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .mediaSurface()
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(SubtlePressButtonStyle())
                }
            }
            .mediaFeatureRow()
        } header: {
            MediaSectionTitle("从网页提取")
        } footer: {
            Text("需要登录时，在内置浏览器里打开作品，再点「提取并预览」。")
        }
    }

    private var linkInputSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: MediaRadius.md, style: .continuous)
                            .fill(MediaTheme.violet.opacity(scheme == .dark ? 0.14 : 0.09))
                            .overlay(
                                RoundedRectangle(cornerRadius: MediaRadius.md, style: .continuous)
                                    .strokeBorder(MediaTheme.violet.opacity(scheme == .dark ? 0.24 : 0.14), lineWidth: 0.75)
                            )
                        MotionIcon(kind: .download, size: 48, running: viewModel.isDownloading)
                    }
                    .frame(width: 58, height: 58)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("粘贴链接")
                            .font(.title3.weight(.bold))
                            .foregroundStyle(MediaTheme.ink)
                        Text(viewModel.parsedURLs.isEmpty ? "可一次粘贴多条，预览后再保存" : recognizedSummaryText)
                            .font(.subheadline)
                            .foregroundStyle(viewModel.parsedURLs.isEmpty ? MediaTheme.muted : MediaTheme.teal)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                let editorShape = RoundedRectangle(cornerRadius: MediaRadius.md, style: .continuous)
                let isFocused = focusedField == .linkInput
                ZStack(alignment: .topLeading) {
                    if viewModel.inputText.isEmpty {
                        Text("输入分享内容、图片或视频网址")
                            .font(.body)
                            .foregroundStyle(MediaTheme.muted.opacity(0.85))
                            .padding(.top, 12)
                            .padding(.leading, 9)
                            .allowsHitTesting(false)
                    }
                    TextEditor(text: $viewModel.inputText)
                        .font(.body)
                        .foregroundStyle(MediaTheme.ink)
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 76, maxHeight: 144)
                        .padding(4)
                        .focused($focusedField, equals: .linkInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .accessibilityLabel("链接或分享内容")
                }
                .background(MediaTheme.secondary.opacity(scheme == .dark ? 0.72 : 0.58), in: editorShape)
                .overlay(
                    editorShape
                        .strokeBorder(isFocused ? MediaTheme.teal : MediaTheme.inputBorder, lineWidth: isFocused ? 1.25 : 0.85)
                        .allowsHitTesting(false)
                )
                .overlay(
                    editorShape
                        .stroke(isFocused ? MediaTheme.ring : .clear, lineWidth: 3)
                        .allowsHitTesting(false)
                )
                .animation(.easeOut(duration: 0.16), value: isFocused)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        Button {
                            AppHaptics.lightTap()
                            viewModel.pasteFromClipboard()
                            dismissKeyboard()
                        } label: {
                            Label("粘贴", systemImage: "doc.on.clipboard")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 17)
                        }
                        .buttonStyle(MediaActionStyle())

                        if !viewModel.parsedBrowserRequiredURLs.isEmpty || !viewModel.parsedResolvablePostURLs.isEmpty {
                            Button {
                                AppHaptics.lightTap()
                                dismissKeyboard()
                                viewModel.openFirstPastedLinkInBrowser()
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "safari.fill")
                                    Text("浏览器")
                                }
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 8)
                                .foregroundStyle(MediaTheme.ink)
                                .background(MediaTheme.secondary, in: Capsule())
                                .overlay(Capsule().strokeBorder(MediaTheme.border, lineWidth: 0.75))
                            }
                            .buttonStyle(SubtlePressButtonStyle())
                            .disabled(viewModel.isResolvingXPosts)
                        }

                        if !viewModel.inputText.isEmpty {
                            Button {
                                AppHaptics.lightTap()
                                dismissKeyboard()
                                withAnimation(.easeOut(duration: 0.16)) {
                                    viewModel.clearInput()
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "xmark.circle.fill")
                                    Text("清空")
                                }
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .foregroundStyle(MediaTheme.destructive)
                                .background(MediaTheme.destructive.opacity(0.10), in: Capsule())
                                .overlay(Capsule().strokeBorder(MediaTheme.destructive.opacity(0.20), lineWidth: 0.75))
                            }
                            .buttonStyle(SubtlePressButtonStyle())
                            .accessibilityLabel("清空输入")
                        }

                        if focusedField != nil {
                            Button {
                                AppHaptics.lightTap()
                                dismissKeyboard()
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "keyboard.chevron.compact.down")
                                    Text("收起")
                                }
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .foregroundStyle(MediaTheme.muted)
                                .background(MediaTheme.secondary, in: Capsule())
                                .overlay(Capsule().strokeBorder(MediaTheme.border, lineWidth: 0.75))
                            }
                            .buttonStyle(SubtlePressButtonStyle())
                            .accessibilityLabel("收起键盘")
                        }
                    }
                }
            }
            .padding(16)
            .background {
                ZStack {
                    MediaTheme.surface
                    LinearGradient(
                        colors: [MediaTheme.violet.opacity(scheme == .dark ? 0.10 : 0.055), .clear],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                }
                .clipShape(RoundedRectangle(cornerRadius: MediaRadius.xl, style: .continuous))
            }
            .overlay(
                RoundedRectangle(cornerRadius: MediaRadius.xl, style: .continuous)
                    .strokeBorder(MediaTheme.border, lineWidth: 0.75)
                    .allowsHitTesting(false)
            )
            .shadow(color: MediaTheme.shadow, radius: 8, y: 2)
            .mediaFeatureRow()

            if !viewModel.flaggedSuspiciousURLs.isEmpty {
                let flagged = viewModel.flaggedSuspiciousURLs
                let hasHighRisk = flagged.contains { $0.isHighConfidence }
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(hasHighRisk ? .red : .orange)
                        Text(hasHighRisk
                             ? "检测到 \(flagged.count) 条虚假/钓鱼视频链接（将自动拦截）"
                             : "检测到 \(flagged.count) 条可疑伪装视频短链")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(hasHighRisk ? .red : .orange)
                    }
                    ForEach(Array(flagged.prefix(2).enumerated()), id: \.offset) { _, item in
                        Text("• \(item.url.host ?? item.url.absoluteString)：\(item.reason)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text("提示：推特正文里的假 .mp4 短链通常是广告/钓鱼跳转，建议直接粘贴原推文链接提取真实视频。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    (hasHighRisk ? Color.red : Color.orange).opacity(0.1),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
            }
        }
    }

    private var saveTargetSection: some View {
        Section {
            Picker("保存位置", selection: $viewModel.options.saveTarget) {
                ForEach(DownloadSaveTarget.allCases) { target in
                    Text(target.displayName).tag(target)
                }
            }

            if viewModel.options.saveTarget == .photosAlbum || viewModel.options.saveTarget == .both {
                HStack {
                    Text("目标相簿")
                    Spacer()
                    TextField("链接下载（留空存最近项目）", text: $viewModel.options.targetAlbumName)
                        .focused($focusedField, equals: .albumName)
                        .submitLabel(.done)
                        .onSubmit { dismissKeyboard() }
                        .multilineTextAlignment(.trailing)
                        .foregroundStyle(.secondary)
                }
            }

            if viewModel.needsDestinationFolder {
                Button {
                    AppHaptics.lightTap()
                    dismissKeyboard()
                    showFolderPicker = true
                } label: {
                    HStack(spacing: 12) {
                        AppIconBadge(
                            systemName: viewModel.destinationFolderURL == nil ? "folder.badge.plus" : "folder.fill",
                            tint: Color.accentColor
                        )

                        VStack(alignment: .leading, spacing: 2) {
                            Text(viewModel.destinationFolderName)
                                .font(.body.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(viewModel.options.organizeByPlatformSubfolder
                                 ? "自动按 X / 抖音 / 小红书 在此目录下建子文件夹"
                                 : "直接保存到这里")
                                .font(.caption)
                                .foregroundStyle(.secondary)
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

                Toggle("按平台自动分文件夹（X / 抖音 / 小红书）", isOn: $viewModel.options.organizeByPlatformSubfolder)
                    .font(.subheadline)
            }

            DisclosureGroup("更多下载设置", isExpanded: $showAdvancedHeaders) {
                Picker("同时下载数", selection: $viewModel.options.maxConcurrentDownloads) {
                    Text("1 个（顺序排队）").tag(1)
                    Text("2 个（推荐）").tag(2)
                    Text("3 个").tag(3)
                }

                Toggle("尝试在后台继续下载", isOn: $viewModel.options.experimentalBackgroundKeepAlive)
                    .font(.subheadline)

                HStack {
                    Text("Referer")
                        .font(.subheadline)
                    Spacer()
                    TextField("可选，例如 https://x.com/", text: $viewModel.options.customReferer)
                        .font(.subheadline)
                        .focused($focusedField, equals: .customReferer)
                        .submitLabel(.done)
                        .onSubmit { dismissKeyboard() }
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .foregroundStyle(.secondary)
                }

                HStack {
                    Text("Cookie")
                        .font(.subheadline)
                    Spacer()
                    TextField("可选", text: $viewModel.options.customCookie)
                        .font(.subheadline)
                        .focused($focusedField, equals: .customCookie)
                        .submitLabel(.done)
                        .onSubmit { dismissKeyboard() }
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            MediaSectionTitle("保存设置")
        } footer: {
            Text("\(viewModel.options.saveTarget.shortDescription)。静态图片保存为 PNG。")
        }
    }

    private var tasksSection: some View {
        Section {
            ForEach(viewModel.tasks) { item in
                taskRow(item)
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        if item.status.isActive {
                            Button(role: .destructive) {
                                viewModel.cancelOrRemoveTask(item)
                            } label: {
                                Label("停止", systemImage: "stop.circle")
                            }
                        } else {
                            Button(role: .destructive) {
                                viewModel.cancelOrRemoveTask(item)
                            } label: {
                                Label(item.status.isQueued ? "移除排队" : "删除", systemImage: "trash")
                            }
                        }
                    }
            }
        } header: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                MediaSectionTitle(queueHeaderTitle)
                    .monospacedDigit()
                Spacer()
                if viewModel.isDownloading && viewModel.hasFinishedTasks {
                    Button("清理已停") {
                        viewModel.clearFinishedTasks()
                    }
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(MediaTheme.teal)
                    .textCase(nil)
                }
                if viewModel.hasFailedTasks {
                    Button("重试失败") {
                        viewModel.retryAllFailed()
                    }
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(MediaTheme.teal)
                    .textCase(nil)
                }
            }
        } footer: {
            if viewModel.isDownloading {
                Text("支持下载时随时继续粘贴新链接并预览；左滑单条任务可单独停止或移出排队。")
            }
        }
    }

    private var queueHeaderTitle: String {
        if viewModel.isDownloading {
            if viewModel.queuedDownloadCount > 0 {
                return "下载队列（进行中 \(viewModel.activeDownloadCount) · 排队 \(viewModel.queuedDownloadCount)）"
            }
            return "下载队列（进行中 \(viewModel.activeDownloadCount)）"
        }
        return "下载队列（\(viewModel.tasks.count)）"
    }

    private var historySection: some View {
        Section {
            ForEach(viewModel.historyRecords) { record in
                historyRow(record)
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) {
                            viewModel.deleteHistoryRecord(record)
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                    }
            }
        } header: {
            HStack(alignment: .firstTextBaseline) {
                MediaSectionTitle("已下载记录（\(viewModel.historyRecords.count)）")
                Spacer()
                Text("保留 30 天")
                    .font(.caption)
                    .foregroundStyle(MediaTheme.muted)
                    .textCase(nil)
            }
        } footer: {
            Text("同一条链接下的多图/实况自动合并为 1 条记录，本地保存 30 天；点右侧按钮一键复制纯网址，点按条目可查看本次全部文件与直链明细。")
        }
    }

    private func historyRow(_ record: DownloadHistoryRecord) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Button {
                AppHaptics.lightTap()
                selectedHistoryRecord = record
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(record.rowTitle)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)

                                if let countBadge = record.itemCountBadgeText {
                                    Text(countBadge)
                                        .font(.caption2.weight(.semibold).monospacedDigit())
                                        .foregroundStyle(Color.accentColor)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.accentColor.opacity(0.12), in: Capsule())
                                        .layoutPriority(1)
                                }
                            }

                            HStack(spacing: 4) {
                                Text(record.rowHostLabel)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text("· \(Self.historyDateFormatter.string(from: record.downloadedAt)) · 剩\(record.remainingDays())天")
                                    .lineLimit(1)
                                    .layoutPriority(1)
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    }

                    Text(
                        record.itemCount > 1
                            ? "\(formattedBytes(record.fileSize)) · 共 \(record.itemCount) 项 · 已存入 \(record.groupedDestinationSummary)"
                            : "\(formattedBytes(record.fileSize)) · 已存入 \(record.destinationSummary)"
                    )
                        .font(.caption)
                        .foregroundStyle(.green)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(SubtleRowButtonStyle())

            Button {
                copyHistoryURL(record)
            } label: {
                Label(
                    copiedRecordId == record.id ? "已复制" : "复制链接",
                    systemImage: copiedRecordId == record.id ? "checkmark" : "doc.on.doc"
                )
                .font(.caption.weight(.medium))
            }
            .buttonStyle(.bordered)
            .tint(copiedRecordId == record.id ? .green : Color.accentColor)
            .controlSize(.mini)
            .padding(.top, 2)
            .animation(.easeOut(duration: 0.16), value: copiedRecordId == record.id)
        }
        .padding(.vertical, 4)
        .contextMenu {
            Button {
                selectedHistoryRecord = record
            } label: {
                Label("查看完整链接与详情", systemImage: "info.circle")
            }

            Button {
                copyHistoryURL(record)
            } label: {
                Label("复制链接", systemImage: "doc.on.doc")
            }

            if let sourceURL = record.sourcePageURL {
                Button {
                    viewModel.openEmbeddedBrowser(url: sourceURL)
                } label: {
                    Label("在内置浏览器打开来源页", systemImage: "safari.fill")
                }
            }

            if record.itemCount == 1,
               let sourceURL = record.sourcePageURL,
               sourceURL.absoluteString != record.downloadURL.absoluteString {
                Button {
                    UIPasteboard.general.string = record.downloadURL.absoluteString
                } label: {
                    Label("复制媒体直链", systemImage: "link")
                }
            }

            Divider()

            Button(role: .destructive) {
                viewModel.deleteHistoryRecord(record)
            } label: {
                Label("删除此条记录", systemImage: "trash")
            }
        }
    }

    private func copyHistoryURL(_ record: DownloadHistoryRecord) {
        UIPasteboard.general.string = record.primaryCopyURL.absoluteString
        AppHaptics.success()
        copiedRecordId = record.id
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if copiedRecordId == record.id {
                copiedRecordId = nil
            }
        }
    }

    private func copyTaskURL(_ item: DownloadTaskItem) {
        let target = item.sourcePageURL ?? item.url
        UIPasteboard.general.string = target.absoluteString
        AppHaptics.success()
        copiedTaskId = item.id
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if copiedTaskId == item.id {
                copiedTaskId = nil
            }
        }
    }

    private func taskRow(_ item: DownloadTaskItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                statusBadgeIcon(item.status)

                VStack(alignment: .leading, spacing: 2) {
                    Text(taskTitle(for: item))
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(item.url.host ?? item.url.absoluteString)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                if item.status.isQueued {
                    HStack(spacing: 6) {
                        if let pos = viewModel.queuePosition(for: item), pos > 1 {
                            Button("优先") {
                                AppHaptics.lightTap()
                                viewModel.moveQueuedTaskToFront(item)
                            }
                            .buttonStyle(.bordered)
                            .tint(Color.accentColor)
                            .controlSize(.mini)
                        }
                        Button {
                            AppHaptics.lightTap()
                            viewModel.cancelOrRemoveTask(item)
                        } label: {
                            Image(systemName: "xmark")
                        }
                        .buttonStyle(.bordered)
                        .tint(.secondary)
                        .controlSize(.mini)
                        .accessibilityLabel("移出排队")
                    }
                } else if item.status.isActive {
                    Button {
                        AppHaptics.lightTap()
                        viewModel.cancelOrRemoveTask(item)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.body)
                            .foregroundStyle(.red.opacity(0.85))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("停止此任务")
                } else if item.status.isFailed || item.status == .cancelled {
                    HStack(spacing: 6) {
                        Button {
                            copyTaskURL(item)
                        } label: {
                            Text(copiedTaskId == item.id ? "已复制" : "复制")
                        }
                        .buttonStyle(.bordered)
                        .tint(copiedTaskId == item.id ? .green : Color.accentColor)
                        .controlSize(.mini)

                        if case .failed = item.status {
                            if DirectLinkParser.detectPlatform(for: item.url) != nil {
                                Button("浏览器") {
                                    viewModel.openEmbeddedBrowser(url: item.url)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                            Button("重试") {
                                viewModel.retryTask(item)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }
                }
            }

            switch item.status {
            case .queued:
                if let pos = viewModel.queuePosition(for: item) {
                    Text("排队中（第 \(pos) 位）")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                } else {
                    Text("等待下载…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

            case .downloading(let fraction, let written, let expected, let speed):
                VStack(alignment: .leading, spacing: 4) {
                    if expected > 0 {
                        ProgressView(value: fraction)
                            .progressViewStyle(.linear)
                    } else {
                        ProgressView()
                            .progressViewStyle(.linear)
                    }
                    HStack {
                        if expected > 0 {
                            Text("\(formattedBytes(written)) / \(formattedBytes(expected)) (\(Int(fraction * 100))%)")
                        } else {
                            Text("已下载 \(formattedBytes(written))")
                        }
                        Spacer()
                        if speed > 1024 {
                            Text(String(format: "%.1f MB/s", speed / (1024 * 1024)))
                        }
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                }

            case .saving:
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                    Text("下载完成，正在写入目标位置…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

            case .completed(_, let size, let summary):
                Text("\(formattedBytes(size)) · 已存入 \(summary)")
                    .font(.caption)
                    .foregroundStyle(.green)

            case .cancelled:
                Text("已取消")
                    .font(.caption)
                    .foregroundStyle(.orange)

            case .failed(let reason):
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(.vertical, 4)
        .contextMenu {
            Button {
                copyTaskURL(item)
            } label: {
                Label("复制链接", systemImage: "doc.on.doc")
            }
            if let sourceURL = item.sourcePageURL,
               sourceURL.absoluteString != item.url.absoluteString {
                Button {
                    UIPasteboard.general.string = item.url.absoluteString
                } label: {
                    Label("复制媒体直链", systemImage: "link")
                }
            }
        }
    }

    private var bottomBar: some View {
        VStack(spacing: 0) {
            MediaHairlineDivider()
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    if viewModel.isResolvingXPosts {
                        Text("正在读取作品…")
                            .font(.subheadline.weight(.semibold))
                        Text(viewModel.extraction == nil ? "正在重试" : "完成后自动打开预览")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if viewModel.isCheckingDuplicates {
                        Text("正在检查是否重复下载…")
                            .font(.subheadline.weight(.semibold))
                        Text("核对下载记录与当前保存位置")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if viewModel.isDownloading {
                        if !viewModel.parsedURLs.isEmpty {
                            Text("预览 \(recognizedSummaryText)")
                                .font(.subheadline.weight(.semibold))
                                .monospacedDigit()
                                .lineLimit(1)
                            Text("当前进行中 \(viewModel.activeDownloadCount) · 排队 \(viewModel.queuedDownloadCount)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        } else {
                            Text(
                                viewModel.queuedDownloadCount > 0
                                    ? "进行中 \(viewModel.activeDownloadCount) · 排队 \(viewModel.queuedDownloadCount)"
                                    : "正在下载 \(viewModel.activeDownloadCount) 项"
                            )
                            .font(.subheadline.weight(.semibold))
                            .monospacedDigit()
                            Text("可继续粘贴链接预览")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        let count = viewModel.parsedURLs.count
                        Text(count > 0 ? "准备处理 \(recognizedSummaryText)" : "未识别到网址")
                            .font(.subheadline.weight(.semibold))
                            .monospacedDigit()
                        Text("\(viewModel.options.saveTarget.displayName)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                if viewModel.isDownloading {
                    HStack(spacing: 8) {
                        Button(role: .destructive) {
                            AppHaptics.lightTap()
                            confirmStop = true
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "stop.fill")
                                    .font(.caption.weight(.bold))
                                if viewModel.parsedURLs.isEmpty {
                                    Text("全部停止")
                                        .font(.headline)
                                }
                            }
                            .padding(.horizontal, viewModel.parsedURLs.isEmpty ? 16 : 12)
                            .padding(.vertical, 10)
                        }
                        .buttonStyle(MediaActionStyle(tint: MediaTheme.destructive))
                        .accessibilityLabel("全部停止")
                        .confirmationDialog("停止所有下载？", isPresented: $confirmStop, titleVisibility: .visible) {
                            Button("全部停止", role: .destructive) { viewModel.cancelAllDownloads() }
                            Button("继续下载", role: .cancel) {}
                        } message: {
                            Text("正在下载和排队的任务都会停止。")
                        }

                        if !viewModel.parsedURLs.isEmpty {
                            Button {
                                AppHaptics.mediumAction()
                                dismissKeyboard()
                                viewModel.previewXPostsFromInput()
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: viewModel.isBrowserOnlyInput ? "safari.fill" : "plus.circle.fill")
                                        .font(.subheadline.weight(.semibold))
                                    Text(viewModel.isBrowserOnlyInput ? "打开网页" : "预览内容")
                                        .font(.headline)
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                            }
                            .buttonStyle(MediaActionStyle())
                            .disabled(!viewModel.canPreview)
                        }
                    }
                } else {
                    Button {
                        AppHaptics.mediumAction()
                        dismissKeyboard()
                        viewModel.previewXPostsFromInput()
                    } label: {
                        HStack(spacing: 6) {
                            if viewModel.isResolvingXPosts {
                                ProgressView().controlSize(.small).tint(MediaTheme.teal)
                            } else {
                                Image(systemName: viewModel.isBrowserOnlyInput ? "safari.fill" : "arrow.down.circle.fill")
                                    .font(.subheadline.weight(.semibold))
                            }
                            Text(viewModel.isResolvingXPosts ? "提取中" : (viewModel.isBrowserOnlyInput ? "打开网页" : "预览内容"))
                                .font(.headline)
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                    }
                    .buttonStyle(MediaActionStyle())
                    .disabled(!viewModel.canPreview)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .actionBarSurface()
    }

    // MARK: - Helpers

    private func dismissKeyboard() {
        focusedField = nil
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private var recognizedSummaryText: String {
        var parts: [String] = []
        let xCount = viewModel.parsedXPostURLs.count
        let dyCount = viewModel.parsedDouyinPostURLs.count
        let xhsCount = viewModel.parsedXhsNoteURLs.count
        let browserCount = viewModel.parsedBrowserRequiredURLs.count
        let directCount = viewModel.parsedDirectURLs.count
        if xCount > 0 {
            parts.append("\(xCount) 条 X")
        }
        if dyCount > 0 {
            parts.append("\(dyCount) 条抖音")
        }
        if xhsCount > 0 {
            parts.append("\(xhsCount) 条小红书")
        }
        if browserCount > 0 {
            parts.append("\(browserCount) 条网页")
        }
        if directCount > 0 {
            parts.append("\(directCount) 条直链")
        }
        return parts.joined(separator: " + ")
    }

    private func taskTitle(for item: DownloadTaskItem) -> String {
        if case .completed(let fileName, _, _) = item.status {
            return fileName
        }
        return item.displayHostAndName
    }

    @ViewBuilder
    private func statusBadgeIcon(_ status: DownloadItemStatus) -> some View {
        switch status {
        case .queued:
            Image(systemName: "clock")
                .foregroundStyle(.secondary)
        case .downloading, .saving:
            Dumpling(mood: .working, size: 36, symbol: "arrow.down.to.line")
        case .completed:
            Dumpling(mood: .success, size: 36, symbol: "checkmark")
        case .cancelled:
            Dumpling(mood: .paused, size: 36)
        case .failed:
            Dumpling(mood: .failure, size: 36)
        }
    }

    private func settingsIcon(_ systemName: String, background: Color) -> some View {
        AppIconBadge(systemName: systemName, tint: background)
    }

    private func formattedBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
