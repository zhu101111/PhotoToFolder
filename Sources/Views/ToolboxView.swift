import SwiftUI

struct ToolboxView: View {
    var body: some View {
        NavigationStack {
            List {
                Section("视频") {
                    NavigationLink {
                        FolderVideoPlayerView()
                    } label: {
                        ToolRow(
                            title: "本地视频播放器",
                            subtitle: "从文件夹播放，自动记住进度",
                            symbol: "play.rectangle",
                            color: .blue
                        )
                    }

                    NavigationLink {
                        VideoConverterView()
                    } label: {
                        ToolRow(
                            title: "视频格式转换",
                            subtitle: "转换 MKV、WebM 等视频",
                            symbol: "film",
                            color: .blue
                        )
                    }
                }

                Section("照片与实况") {
                    NavigationLink {
                        LivePhotoStudioView()
                    } label: {
                        ToolRow(
                            title: "实况工坊",
                            subtitle: "制作或拆分实况照片，导出 GIF",
                            symbol: "livephoto",
                            color: .teal
                        )
                    }

                    NavigationLink {
                        AlbumDateRepairView()
                    } label: {
                        ToolRow(
                            title: "修正相册时间",
                            subtitle: "从微信等文件名找回日期，核对后批量调整",
                            symbol: "calendar.badge.clock",
                            color: .indigo
                        )
                    }

                    NavigationLink {
                        DuplicatePhotosCleanerView()
                    } label: {
                        ToolRow(
                            title: "重复媒体清理",
                            subtitle: "清理相册和文件夹里的重复照片、视频",
                            symbol: "photo.on.rectangle",
                            color: .teal
                        )
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("工具箱")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    NavigationLink("诊断日志") { DiagnosticsView() }
                }
            }
        }
    }
}

private struct ToolRow: View {
    let title: String
    let subtitle: String
    let symbol: String
    let color: Color

    @ScaledMetric(relativeTo: .body) private var iconSize = 38.0

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(color)
                .frame(width: iconSize, height: iconSize)
                .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}
