import SwiftUI

struct ExportProgressSheet: View {
    let isExporting: Bool
    let experimentalKeepAliveEnabled: Bool
    let progress: ExportProgress
    let summary: ExportSummary?
    let onCancel: () -> Void
    let onResume: () -> Void
    let onRetryFailures: () -> Void
    let onDismiss: () -> Void

    @State private var isDarkPowerSaveMode = false

    var body: some View {
        ZStack {
            NavigationStack {
                Group {
                    if isExporting {
                        exportingBody
                    } else if let summary {
                        summaryBody(summary)
                    } else {
                        ProgressView("准备导出…")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Color(.systemGroupedBackground))
                    }
                }
                .navigationTitle(isExporting ? "正在导出" : "导出结果")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if isExporting {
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

            if isExporting && isDarkPowerSaveMode {
                darkPowerSaveOverlay
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: isDarkPowerSaveMode)
        .onChange(of: isExporting) { exporting in
            if !exporting {
                isDarkPowerSaveMode = false
            }
        }
        .interactiveDismissDisabled(isExporting)
    }

    // MARK: - Exporting Body

    private var exportingBody: some View {
        List {
            Section {
                VStack(spacing: 16) {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 44))
                        .foregroundStyle(Color.accentColor)
                        .symbolRenderingMode(.hierarchical)
                        .padding(.top, 6)

                    VStack(spacing: 6) {
                        HStack {
                            Text("总体进度")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("\(Int(progress.fractionCompleted * 100))% · \(progress.processedAssets) / \(progress.totalAssets)")
                                .font(.footnote.weight(.semibold).monospacedDigit())
                        }
                        ProgressView(value: progress.fractionCompleted)
                            .progressViewStyle(.linear)
                    }

                    if !progress.currentFileName.isEmpty {
                        VStack(spacing: 6) {
                            HStack(spacing: 8) {
                                Text(progress.currentFileName)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                Text(currentFileProgressLabel)
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            ProgressView(value: progress.currentFileFraction)
                                .progressViewStyle(.linear)
                                .tint(.secondary)
                        }
                    }

                    HStack(spacing: 16) {
                        if !progress.currentAlbumName.isEmpty {
                            Label(progress.currentAlbumName, systemImage: "folder")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        if progress.bytesPerSecond > 10_000 {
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
                    exported: progress.exportedFiles,
                    skipped: progress.skippedFiles,
                    failed: progress.failedFiles,
                    bytes: progress.totalBytesWritten
                )
                .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
                .listRowBackground(Color.clear)
            }

            Section {
                Button(role: .destructive, action: onCancel) {
                    HStack {
                        Spacer()
                        Text("取消导出")
                            .font(.headline)
                        Spacer()
                    }
                }
            } footer: {
                Text(backgroundHintText)
            }
        }
        .listStyle(.insetGrouped).mediaListBackground()
    }

    // MARK: - Dark OLED Power-Save Overlay

    private var darkPowerSaveOverlay: some View {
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
                    Text("\(progress.processedAssets) / \(progress.totalAssets) · 新增 \(progress.exportedFiles) · 跳过 \(progress.skippedFiles)")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(Color.white.opacity(0.45))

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

    // MARK: - Summary Body

    private func summaryBody(_ summary: ExportSummary) -> some View {
        List {
            Section {
                VStack(spacing: 10) {
                    Image(systemName: statusIconName(for: summary.stopReason))
                        .font(.system(size: 46))
                        .foregroundStyle(statusColor(for: summary.stopReason))
                        .symbolRenderingMode(.hierarchical)

                    Text(statusTitle(for: summary.stopReason))
                        .font(.title3.weight(.semibold))

                    Text("已处理 \(summary.processedAssets) / \(summary.totalAssets) 项 · 用时 \(formattedDuration(summary.durationSeconds))")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()

                    if summary.cleanedTempFiles > 0 {
                        Text("已自动清理 \(summary.cleanedTempFiles) 个上次中断残留的临时文件")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
            }

            Section("导出统计") {
                statsGrid(
                    exported: summary.exportedFiles,
                    skipped: summary.skippedFiles,
                    failed: summary.failedFiles,
                    bytes: summary.totalBytesWritten
                )
                .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
                .listRowBackground(Color.clear)
            }

            if summary.isIncomplete || !summary.retryTargets.isEmpty {
                Section("快速操作") {
                    if summary.isIncomplete {
                        Button(action: onResume) {
                            Label("继续未完成部分（已导文件自动跳过）", systemImage: "play.fill")
                        }
                    }
                    if !summary.retryTargets.isEmpty {
                        Button(action: onRetryFailures) {
                            Label("仅重试失败项（\(summary.retryTargets.count) 个）", systemImage: "arrow.clockwise")
                        }
                    }
                }
            }

            if !summary.failures.isEmpty {
                Section("失败明细（\(summary.failures.count)）") {
                    ForEach(summary.failures) { failure in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(failure.albumName) / \(failure.fileName)")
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
        .listStyle(.insetGrouped).mediaListBackground()
    }

    // MARK: - Helpers

    private func statsGrid(exported: Int, skipped: Int, failed: Int, bytes: Int64) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
            statCard(title: "新增导出", value: "\(exported)", color: .green)
            statCard(title: "增量跳过", value: "\(skipped)", color: Color.accentColor)
            statCard(title: "写入体积", value: formattedBytes(bytes), color: .primary)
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

    private var currentFileProgressLabel: String {
        if progress.currentFileExpectedBytes > 0 && progress.currentFileBytesWritten > 0 {
            return "\(formattedBytes(progress.currentFileBytesWritten)) / \(formattedBytes(progress.currentFileExpectedBytes))"
        }
        return "\(Int(progress.currentFileFraction * 100))%"
    }

    private var speedAndETAText: String {
        let speedMB = progress.bytesPerSecond / (1024 * 1024)
        let speedText = String(format: "%.1f MB/s", speedMB)
        if let eta = progress.estimatedRemainingSeconds, eta >= 1 {
            return "\(speedText) · 约剩 \(formattedDuration(eta))"
        }
        return speedText
    }

    private var backgroundHintText: String {
        if experimentalKeepAliveEnabled {
            return "已开启「后台长时间运行」，切后台或锁屏可持续导出且不打断其他声音，任务完成后自动释放；每写完 1 个文件均即时记账。"
        }
        return "短时切后台（约 30 秒内）可继续导出；超时将自动安全暂停并推送通知，回到 App 可一键续传。大批量导出建议点击右上角「暗屏挂机」。"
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
        case .completed: return "导出已完成"
        case .userCancelled: return "导出已暂停"
        case .backgroundExpired: return "后台时间到期，已安全暂停"
        case .outOfDiskSpace: return "目标空间不足，已安全暂停"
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
