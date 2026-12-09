import SwiftUI

struct ToolboxView: View {
    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        FolderVideoPlayerView()
                    } label: {
                        HStack(spacing: 14) {
                            AppIconBadge(systemName: "play.rectangle.fill", tint: .blue)
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text("本地视频播放器")
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text("选文件夹连播")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.blue)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.blue.opacity(0.14), in: Capsule())
                                }
                                Text("添加「文件」App 或 U 盘里的整个文件夹组建媒体库，展示继续观看与每部视频的历史播放进度（已看 % / 已看完），支持全格式转码播放、倍速与自动连播")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(.vertical, 6)
                    }

                    NavigationLink {
                        LivePhotoStudioView()
                    } label: {
                        HStack(spacing: 14) {
                            AppIconBadge(systemName: "livephoto", tint: .pink)
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text("实况工坊")
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text("Live Photo · GIF")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.pink)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.pink.opacity(0.13), in: Capsule())
                                }
                                Text("任意视频转苹果原生实况（自由选封面帧）、实况照片无损拆出原图与原视频、实况/视频转高清调色板 GIF")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(.vertical, 6)
                    }

                    NavigationLink {
                        VideoConverterView()
                    } label: {
                        HStack(spacing: 14) {
                            AppIconBadge(systemName: "film.stack.fill", tint: .indigo)
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text("视频格式转换")
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text("FFmpeg")
                                        .font(.caption2.weight(.bold).monospaced())
                                        .foregroundStyle(.indigo)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.indigo.opacity(0.13), in: Capsule())
                                }
                                Text("任选「文件」App 或 U 盘里的视频（MKV / WebM / AVI / FLV / RMVB / 黑屏 MP4），查看编码并带实时进度无损换壳或硬件转码")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(.vertical, 6)
                    }

                    NavigationLink {
                        DuplicatePhotosCleanerView()
                    } label: {
                        HStack(spacing: 14) {
                            AppIconBadge(systemName: "doc.on.doc.fill", tint: .orange)
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text("相册重复照片清理")
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text("逐字节精确")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.orange)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.orange.opacity(0.14), in: Capsule())
                                }
                                Text("极速扫描 100% 完全一致的重复照片/视频（SHA-256 精确核验，零误判），自动保留原件与收藏项，清理进「最近删除」30 天可恢复")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(.vertical, 6)
                    }
                } header: {
                    Text("常用媒体工具")
                }

                Section {
                    HStack(spacing: 12) {
                        AppIconBadge(systemName: "sparkles", tint: .blue)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("媒体魔盒 · 全能离线媒体管家")
                                .font(.subheadline.weight(.semibold))
                            Text("所有导出、U 盘原地归位、FFmpeg 转码与相册去重均在本地离线完成，绝不上传任何个人照片或视频。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text("关于")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("工具箱")
        }
    }
}
