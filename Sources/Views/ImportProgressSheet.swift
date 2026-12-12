import SwiftUI

struct ImportProgressSheet: View {
    let isImporting: Bool
    let destinationMode: ImportDestinationMode
    let experimentalKeepAliveEnabled: Bool
    let progress: ImportProgress
    let summary: ImportSummary?
    let onCancel: () -> Void
    let onResume: () -> Void
    let onRetryFailures: () -> Void
    let onDismiss: () -> Void

    init(
        isImporting: Bool,
        destinationMode: ImportDestinationMode = .photoLibrary,
        experimentalKeepAliveEnabled: Bool,
        progress: ImportProgress,
        summary: ImportSummary?,
        onCancel: @escaping () -> Void,
        onResume: @escaping () -> Void,
        onRetryFailures: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.isImporting = isImporting
        self.destinationMode = destinationMode
        self.experimentalKeepAliveEnabled = experimentalKeepAliveEnabled
        self.progress = progress
        self.summary = summary
        self.onCancel = onCancel
        self.onResume = onResume
        self.onRetryFailures = onRetryFailures
        self.onDismiss = onDismiss
    }

    @State private var isDarkPowerSaveMode = false

    private var isFolderSync: Bool {
        destinationMode == .destinationFolder
    }

    private var actionNoun: String {
        isFolderSync ? "复制" : "导入"
    }

    var body: some View {
        ZStack {
            NavigationStack {
                Group {
                    if isImporting {
                        importingBody
                    } else if let summary {
                        summaryBody(summary)
                    } else {
                        ProgressView("准备\(actionNoun)…")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Color(.systemGroupedBackground))
                    }
                }
                .navigationTitle(isImporting ? (isFolderSync ? "正在增量复制" : "正在导入相册") : "\(actionNoun)结果")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if isImporting {
                        ToolbarItem(placement: .navigationBarTrailing) {
                            Button {
                                isDarkPowerSaveMode = true
                            } label: {
                                Label("暗屏挂机", systemImage: "moon.fill")
                            }
                        }
                    } else {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成", action: onDismiss)
                        }
                    }
                }
            }

            if isImporting && isDarkPowerSaveMode {
                darkOverlay
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: isDarkPowerSaveMode)
        .onChange(of: isImporting) { running in
            if !running {
                isDarkPowerSaveMode = false
            }
        }
        .interactiveDismissDisabled(isImporting)
    }

    private var importingBody: some View {
        List {
            Section {
                VStack(spacing: 16) {
                    Image(systemName: isFolderSync ? "doc.on.doc.fill" : "photo.badge.plus")
                        .font(.system(size: 44))
                        .foregroundStyle(Color.accentColor)
                        .symbolRenderingMode(.hierarchical)
                        .padding(.top, 6)

                    VStack(spacing: 6) {
                        HStack {
                            Text("\(actionNoun)进度")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("\(Int(progress.fractionCompleted * 100))% · \(progress.processedFiles) / \(progress.totalFiles)")
                                .font(.footnote.weight(.semibold).monospacedDigit())
                        }
                        ProgressView(value: progress.fractionCompleted)
                            .progressViewStyle(.linear)
                    }

                    if !progress.currentFileName.isEmpty {
                        HStack(spacing: 8) {
                            Label(progress.currentAlbumName, systemImage: isFolderSync ? "folder" : "rectangle.stack")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer()
                            Text(progress.currentFileName)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }

                    if let opDetail = progress.currentOperationDetail, !opDetail.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                if progress.currentFileProgress == nil {
                                    ProgressView()
                                        .controlSize(.small)
                                        .tint(.indigo)
                                } else {
                                    Image(systemName: "film.stack")
                                        .font(.caption)
                                        .foregroundStyle(.indigo)
                                }
                                Text(opDetail)
                                    .font(.caption.weight(.medium).monospacedDigit())
                                    .foregroundStyle(.indigo)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Spacer()
                            }
                            if let fileFrac = progress.currentFileProgress {
                                ProgressView(value: min(1.0, max(0.0, fileFrac)))
                                    .progressViewStyle(.linear)
                                    .tint(.indigo)
                            }
                        }
                        .padding(10)
                        .background(Color.indigo.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }

                    if let opDetail = progress.currentOperationDetail, !opDetail.isEmpty {
                        Text(opDetail)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(Color.indigo.opacity(0.85))
                            .lineLimit(1)
                    }

                    if progress.bytesPerSecond > 10_000 {
                        HStack {
                            Spacer()
                            Text(speedAndETAText)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.vertical, 6)
            }

            Section("实时统计") {
                statsGrid(
                    imported: progress.importedFiles,
                    relocated: progress.relocatedFiles,
                    skipped: progress.skippedFiles,
                    failed: progress.failedFiles,
                    bytes: progress.totalBytesImported
                )
                .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
                .listRowBackground(Color.clear)
            }

            Section {
                Button(role: .destructive, action: onCancel) {
                    HStack {
                        Spacer()
                        Text("取消\(actionNoun)")
                            .font(.headline)
                        Spacer()
                    }
                }
            } footer: {
                Text(experimentalKeepAliveEnabled
                     ? "已开启「后台长时间运行」，切后台或锁屏可持续\(actionNoun)并在完成后自动释放；源文件不会被修改或删除，仅无损\(isFolderSync ? "增量复制到目标文件夹" : "写入苹果相册")。"
                     : "短时切后台（约 30 秒内）可继续\(actionNoun)；超时将自动安全暂停并推送通知。源文件保持原样不删除。")
            }
        }
        .listStyle(.insetGrouped)
    }

    private var darkOverlay: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 24) {
                Spacer()

                Text("\(Int(progress.fractionCompleted * 100))%")
                    .font(.system(size: 56, weight: .light, design: .rounded).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.65))

                ProgressView(value: progress.fractionCompleted)
                    .progressViewStyle(.linear)
                    .tint(Color.white.opacity(0.45))
                    .padding(.horizontal, 48)

                VStack(spacing: 6) {
                    Text(
                        progress.relocatedFiles > 0
                            ? "\(progress.processedFiles) / \(progress.totalFiles) · 新\(actionNoun) \(progress.importedFiles) · 归位 \(progress.relocatedFiles) · 跳过 \(progress.skippedFiles)"
                            : "\(progress.processedFiles) / \(progress.totalFiles) · 新\(actionNoun) \(progress.importedFiles) · 跳过 \(progress.skippedFiles)"
                    )
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(Color.white.opacity(0.45))

                    if let opDetail = progress.currentOperationDetail, !opDetail.isEmpty {
                        Text(opDetail)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(Color.indigo.opacity(0.85))
                            .lineLimit(1)
                    }

                    if progress.bytesPerSecond > 10_000 {
                        Text(speedAndETAText)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(Color.white.opacity(0.35))
                    }
                }

                Spacer()

                Button {
                    isDarkPowerSaveMode = false
                } label: {
                    Text("退出暗屏挂机")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Color.white.opacity(0.75))
                        .padding(.horizontal, 24)
                        .padding(.vertical, 12)
                        .background(Color.white.opacity(0.12), in: Capsule())
                }
                .padding(.bottom, 40)
            }
        }
        .statusBarHidden(true)
    }

    private func summaryBody(_ summary: ImportSummary) -> some View {
        List {
            Section {
                VStack(spacing: 10) {
                    Image(systemName: statusIconName(for: summary.stopReason))
                        .font(.system(size: 46))
                        .foregroundStyle(statusColor(for: summary.stopReason))
                        .symbolRenderingMode(.hierarchical)

                    Text(statusTitle(for: summary.stopReason))
                        .font(.title3.weight(.semibold))

                    Text("已处理 \(summary.processedFiles) / \(summary.totalFiles) 项 · 用时 \(formattedDuration(summary.durationSeconds))")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
            }

            Section("\(actionNoun)统计") {
                statsGrid(
                    imported: summary.importedFiles,
                    relocated: summary.relocatedFiles,
                    skipped: summary.skippedFiles,
                    failed: summary.failedFiles,
                    bytes: summary.totalBytesImported
                )
                .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
                .listRowBackground(Color.clear)
            }

            if !isFolderSync {
                if summary.filenameDateCount > 0 {
                    Label("已从文件名恢复 \(summary.filenameDateCount) 项拍摄时间", systemImage: "clock.arrow.circlepath")
                        .font(.subheadline)
                }
                if summary.historyIncomplete {
                    Text("部分项目未能记录。撤销只处理已记录的项目，请在相册中核对其余内容。")
                        .foregroundStyle(.orange)
                }
                if let id = summary.batchID {
                    ImportResultActions(batchID: id).id(id)
                }
            }

            if summary.isIncomplete || !summary.failures.isEmpty {
                Section("快速操作") {
                    if summary.isIncomplete {
                        Button(action: onResume) {
                            Label("继续未完成部分（已\(actionNoun)自动跳过）", systemImage: "play.fill")
                        }
                    }
                    if !summary.failures.isEmpty {
                        Button(action: onRetryFailures) {
                            Label("仅重试失败项（\(summary.failures.count) 个）", systemImage: "arrow.clockwise")
                        }
                    }
                }
            }

            if !summary.failures.isEmpty {
                Section("失败明细（\(summary.failures.count)）") {
                    ForEach(summary.failures) { failure in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(failure.file.relativePath)
                                .font(.subheadline.weight(.medium))
                            Text(failure.reason)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    private func statsGrid(imported: Int, relocated: Int, skipped: Int, failed: Int, bytes: Int64) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
            statCard(title: "新\(actionNoun)", value: "\(imported)", color: .green)
            if isFolderSync && relocated > 0 {
                statCard(title: "原地归位", value: "\(relocated)", color: .purple)
            }
            statCard(title: "增量跳过", value: "\(skipped)", color: Color.accentColor)
            statCard(title: "\(actionNoun)体积", value: formattedBytes(bytes), color: .primary)
            statCard(title: "失败项", value: "\(failed)", color: failed > 0 ? .red : .secondary)
        }
    }

    private func statCard(title: String, value: String, color: Color) -> some View {
        VStack(spacing: 4) {
            Text(value)
                .font(.title3.weight(.semibold).monospacedDigit())
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var speedAndETAText: String {
        let speedMB = progress.bytesPerSecond / (1024 * 1024)
        let speedText = String(format: "%.1f MB/s", speedMB)
        if let eta = progress.estimatedRemainingSeconds, eta >= 1 {
            return "\(speedText) · 约剩 \(formattedDuration(eta))"
        }
        return speedText
    }

    private func statusIconName(for reason: ExportStopReason) -> String {
        switch reason {
        case .completed: return "checkmark.circle.fill"
        case .userCancelled: return "pause.circle.fill"
        case .backgroundExpired: return "clock.badge.exclamationmark.fill"
        case .outOfDiskSpace: return "externaldrive.badge.exclamationmark"
        }
    }

    private func statusColor(for reason: ExportStopReason) -> Color {
        switch reason {
        case .completed: return .green
        case .userCancelled: return .orange
        case .backgroundExpired: return .orange
        case .outOfDiskSpace: return .red
        }
    }

    private func statusTitle(for reason: ExportStopReason) -> String {
        switch reason {
        case .completed: return "\(actionNoun)已完成"
        case .userCancelled: return "\(actionNoun)已暂停"
        case .backgroundExpired: return "后台时间到期，已安全暂停"
        case .outOfDiskSpace: return isFolderSync ? "目标空间不足，已安全暂停" : "手机空间不足，已安全暂停"
        }
    }

    private func formattedBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func formattedDuration(_ seconds: TimeInterval) -> String {
        if seconds < 60 {
            return String(format: "%.1f 秒", seconds)
        }
        let mins = Int(seconds) / 60
        let secs = Int(seconds) % 60
        return "\(mins) 分 \(secs) 秒"
    }
}
