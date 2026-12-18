import SwiftUI
import UIKit

struct DownloadRecordDetailSheet: View {
    let record: DownloadHistoryRecord
    let onOpenInBrowser: (URL) -> Void
    let onDelete: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var copiedKey: String?

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()

    private var itemSummaryText: String {
        if record.livePhotoCount == record.itemCount && record.livePhotoCount > 0 {
            return "\(record.itemCount) 项（全部实况）"
        }
        if record.livePhotoCount > 0 {
            return "\(record.itemCount) 项（含 \(record.livePhotoCount) 实况）"
        }
        return "\(record.itemCount) 项"
    }

    var body: some View {
        NavigationStack {
            List {
                Section("下载概览") {
                    detailRow(title: record.itemCount > 1 ? "标题" : "文件名", value: record.rowTitle)
                    detailRow(title: "包含数量", value: itemSummaryText)
                    detailRow(
                        title: record.itemCount > 1 ? "总大小" : "文件大小",
                        value: ByteCountFormatter.string(fromByteCount: record.fileSize, countStyle: .file)
                    )
                    detailRow(title: "保存位置", value: record.groupedDestinationSummary)
                    detailRow(title: "下载时间", value: Self.dateFormatter.string(from: record.downloadedAt))
                    detailRow(
                        title: "保留期限",
                        value: "剩余 \(record.remainingDays()) 天（\(Self.dateFormatter.string(from: record.expiresAt)) 自动删除）"
                    )
                }

                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(record.primaryCopyURL.absoluteString)
                            .font(.footnote.monospaced())
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        HStack(spacing: 10) {
                            Button {
                                copyToClipboard(record.primaryCopyURL.absoluteString, key: "primary")
                            } label: {
                                Label(
                                    copiedKey == "primary" ? "已复制链接" : "一键复制链接",
                                    systemImage: copiedKey == "primary" ? "checkmark.circle.fill" : "doc.on.doc"
                                )
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.regular)

                            if let sourcePageURL = record.sourcePageURL {
                                Button {
                                    dismiss()
                                    onOpenInBrowser(sourcePageURL)
                                } label: {
                                    Label("浏览器打开", systemImage: "safari.fill")
                                        .font(.subheadline.weight(.medium))
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.regular)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text(record.sourcePageURL != nil ? "来源链接（纯网址）" : "媒体下载直链")
                } footer: {
                    Text("默认一键复制纯网址，方便直接复查、重新下载或分享；长按上方文字也可自由选择。")
                }

                if record.sourcePageURL != nil || record.itemCount > 1 || record.pairedVideoURL != nil {
                    Section {
                        ForEach(Array(record.effectiveMediaItems.enumerated()), id: \.element.id) { idx, entry in
                            mediaEntryRow(entry, index: idx + 1)
                        }
                    } header: {
                        Text("本次下载明细（\(record.itemCount)）")
                    } footer: {
                        Text("部分平台的 CDN 直链存在时效签名，若直链过期请使用上方来源链接重新提取。")
                    }
                }

                Section {
                    Button(role: .destructive) {
                        dismiss()
                        onDelete()
                    } label: {
                        HStack {
                            Spacer()
                            Label("删除此条记录", systemImage: "trash")
                                .font(.subheadline.weight(.medium))
                            Spacer()
                        }
                    }
                } footer: {
                    Text("仅删除本条下载记录，不会删除已保存到相册或文件夹里的本地媒体文件。")
                }
            }
            .listStyle(.insetGrouped).mediaListBackground()
            .overlay(alignment: .top) {
                if let key = copiedKey {
                    PetCelebration(title: "链接已复制").id(key)
                }
            }
            .navigationTitle("下载记录详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        dismiss()
                    }
                }
            }
        }
    }

    private func mediaEntryRow(_ entry: DownloadHistoryMediaEntry, index: Int) -> some View {
        let imgCopyKey = "entry_img_\(entry.id.uuidString)"
        let vidCopyKey = "entry_vid_\(entry.id.uuidString)"

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("#\(index)")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                Text(entry.fileName)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                if entry.isLivePhoto {
                    Text("实况")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.12), in: Capsule())
                }
                Text(ByteCountFormatter.string(fromByteCount: entry.fileSize, countStyle: .file))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Text(entry.downloadURL.absoluteString)
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)

            HStack(spacing: 8) {
                Button {
                    copyToClipboard(entry.downloadURL.absoluteString, key: imgCopyKey)
                } label: {
                    Label(
                        copiedKey == imgCopyKey ? "已复制" : (entry.isLivePhoto ? "复制图片直链" : "复制直链"),
                        systemImage: copiedKey == imgCopyKey ? "checkmark" : "doc.on.doc"
                    )
                    .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)

                if let pairedVideoURL = entry.pairedVideoURL {
                    Button {
                        copyToClipboard(pairedVideoURL.absoluteString, key: vidCopyKey)
                    } label: {
                        Label(
                            copiedKey == vidCopyKey ? "已复制" : "复制实况视频链",
                            systemImage: copiedKey == vidCopyKey ? "checkmark" : "video"
                        )
                        .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func detailRow(title: String, value: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(title)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
        .font(.subheadline)
    }

    private func copyToClipboard(_ text: String, key: String) {
        UIPasteboard.general.string = text
        AppHaptics.success()
        copiedKey = key
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if copiedKey == key {
                copiedKey = nil
            }
        }
    }
}
