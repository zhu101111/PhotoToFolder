import AVKit
import SwiftUI
import UIKit

struct XPostPreviewSheet: View {
    @ObservedObject var model: DirectDownloadViewModel
    private var posts: [XResolvedPost] { model.resolvedXPosts }
    private var links: [XResolvedMediaItem] { model.previewLinks }
    @State private var confirmStatic = false
    @Binding var liveFormat: LiveDownloadFormat
    let onDownloadSelected: ([XResolvedMediaItem]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selectedIds: Set<String> = []
    @State private var selectedQualityByMediaId: [String: XMediaQualityOption] = [:]
    @State private var copiedPostId: String?
    @State private var quickLookStartIndex: Int?

    private let columns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10)
    ]

    init(model: DirectDownloadViewModel, liveFormat: Binding<LiveDownloadFormat>,
         onDownloadSelected: @escaping ([XResolvedMediaItem]) -> Void) {
        self.model = model
        self._liveFormat = liveFormat
        self.onDownloadSelected = onDownloadSelected
    }

    private var allMediaItems: [XResolvedMediaItem] {
        links + posts.flatMap(\.mediaItems)
    }

    private var remotePreviewItems: [RemotePreviewItem] {
        allMediaItems.compactMap { media in
            let url: URL
            if media.isVideo {
                guard let thumbnail = media.thumbnailURL else { return nil }
                url = thumbnail
            } else {
                url = media.mediaURL
            }
            let ownerTitle = posts.first { $0.mediaItems.contains { $0.id == media.id } }?.text ?? ""
            return RemotePreviewItem(
                id: media.id,
                imageURL: url,
                title: ownerTitle.isEmpty ? media.suggestedFileName : ownerTitle,
                badgeText: badgeLabel(for: media),
                isLivePhoto: media.isLivePhoto,
                isVideo: media.isVideo
            )
        }
    }

    private var sheetTitle: String {
        if !links.isEmpty { return "媒体预览" }
        let platforms = Set(posts.map(\.platform))
        if platforms == [.xiaohongshu] {
            return "小红书媒体预览"
        }
        if platforms == [.douyin] {
            return "抖音媒体预览"
        }
        if platforms == [.x] {
            return "X 推文媒体预览"
        }
        return "帖子媒体预览"
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                previewStatus
                if allMediaItems.contains(where: { $0.isLivePhoto }) {
                    LiveDownloadFormatPicker(format: $liveFormat)
                        .padding(.horizontal)
                        .padding(.vertical, 6)
                }
                List {
                    if !links.isEmpty {
                        Section("媒体直链") {
                            LazyVGrid(columns: columns, spacing: 12) {
                                ForEach(links) { item in
                                    VStack {
                                        mediaCard(item)
                                        Text(item.suggestedFileName).font(.caption).lineLimit(1)
                                    }
                                }
                            }
                        }
                    }
                    ForEach(posts) { post in
                        Section {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack(spacing: 10) {
                                    AppPlatformBadge(platform: post.platform, size: 32)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(post.authorName)
                                            .font(.headline)
                                            .lineLimit(1)
                                        Text(authorSubtitle(for: post))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if !post.text.isEmpty {
                                        Button {
                                            UIPasteboard.general.string = post.text
                                            AppHaptics.success()
                                            copiedPostId = post.id
                                        } label: {
                                            Label(
                                                copiedPostId == post.id ? "已复制" : "复制文案",
                                                systemImage: copiedPostId == post.id ? "checkmark" : "doc.on.doc"
                                            )
                                            .font(.caption.weight(.medium))
                                        }
                                        .buttonStyle(.bordered)
                                        .tint(copiedPostId == post.id ? .green : Color.accentColor)
                                        .controlSize(.small)
                                    }
                                }

                                if !post.text.isEmpty {
                                    Text(post.text)
                                        .font(.subheadline)
                                        .foregroundStyle(.primary)
                                        .lineLimit(5)
                                }

                                LazyVGrid(columns: columns, spacing: 12) {
                                    ForEach(post.mediaItems) { media in
                                        mediaCard(media)
                                    }
                                }
                                .padding(.top, 2)
                            }
                            .padding(.vertical, 4)
                        } header: {
                            Text(sectionHeaderTitle(for: post))
                        } footer: {
                            Text("解析来源：\(post.providerName)（默认选中最高画质，下方可单独切换每个视频或图片的画质）")
                        }
                    }
                }
                .listStyle(.insetGrouped)

                bottomBar
            }
            .overlay(alignment: .top) {
                if let key = copiedPostId {
                    PetCelebration(title: "文案已复制").id(key)
                } else if model.missedPosts == 0 {
                    PetCelebration(title: model.remainingLinks > 0 ? "可以先预览了" : "成功了")
                }
            }
            .navigationTitle(sheetTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        dismiss()
                    }
                }

                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(selectedIds.count == allMediaItems.count && !allMediaItems.isEmpty ? "取消全选" : (model.remainingLinks > 0 ? "全选当前" : "全选")) {
                        AppHaptics.selection()
                        withAnimation(.spring(response: 0.22, dampingFraction: 0.78)) {
                            if selectedIds.count == allMediaItems.count {
                                selectedIds.removeAll()
                            } else {
                                selectedIds = Set(allMediaItems.map(\.id))
                            }
                        }
                    }
                }
            }
        }
        .fullScreenCover(
            isPresented: Binding(
                get: { quickLookStartIndex != nil },
                set: { if !$0 { quickLookStartIndex = nil } }
            )
        ) {
            if let start = quickLookStartIndex {
                RemoteImageQuickLookSheet(
                    items: remotePreviewItems,
                    initialIndex: start,
                    selectedIds: $selectedIds
                )
            }
        }
    }

    private func mediaCard(_ media: XResolvedMediaItem) -> some View {
        let isSelected = selectedIds.contains(media.id)
        let activeQuality = selectedQualityByMediaId[media.id] ?? media.qualityOptions.first


        return VStack(spacing: 6) {
            Button {
                AppHaptics.selection()
                withAnimation(.spring(response: 0.22, dampingFraction: 0.76)) {
                    if isSelected {
                        selectedIds.remove(media.id)
                    } else {
                        selectedIds.insert(media.id)
                    }
                }
            } label: {
                Color(.tertiarySystemFill)
                    .aspectRatio(1, contentMode: .fit)
                    .overlay {
                        if !media.isVideo && media.id.hasPrefix("dy_") {
                            DouyinGridImage(media: media)
                        } else if let thumb = media.thumbnailURL {
                            AsyncImage(url: thumb) { phase in
                                switch phase {
                                case .success(let image):
                                    image
                                        .resizable()
                                        .scaledToFill()
                                        .transition(.opacity.animation(.easeOut(duration: 0.18)))
                                case .failure:
                                    Image(systemName: media.isVideo ? "video.fill" : "photo")
                                        .font(.title2)
                                        .foregroundStyle(.secondary)
                                default:
                                    ProgressView()
                                }
                            }
                        } else {
                            Image(systemName: media.isVideo ? "video.fill" : "photo")
                                .font(.title2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .clipped()
                    .overlay(alignment: .bottomLeading) {
                        HStack(spacing: 4) {
                            Image(systemName: media.isVideo ? "play.fill" : (media.isLivePhoto ? "livephoto" : "photo"))
                                .font(.system(size: 9))
                            Text(badgeLabel(for: media))
                        }
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(
                            media.isLivePhoto ? Color.orange.opacity(0.9) : Color.black.opacity(0.62),
                            in: Capsule()
                        )
                        .padding(6)
                    }
                    .overlay(alignment: .topTrailing) {
                        ZStack {
                            Circle()
                                .fill(isSelected ? Color.white : Color.black.opacity(0.35))
                                .frame(width: 24, height: 24)
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 22))
                                .foregroundStyle(isSelected ? Color.accentColor : Color.white)
                        }
                        .scaleEffect(isSelected ? 1.06 : 1.0)
                        .animation(.spring(response: 0.22, dampingFraction: 0.72), value: isSelected)
                        .padding(6)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(
                                isSelected ? Color.accentColor : Color(.separator).opacity(0.25),
                                lineWidth: isSelected ? 2.5 : 0.6
                            )
                    )
            }
            .buttonStyle(SubtlePressButtonStyle())
            .overlay(alignment: .bottomTrailing) {
                if media.isVideo {
                    StreamPreviewButton(url: media.mediaURL)
                } else {
                    Button {
                        AppHaptics.lightTap()
                        quickLookStartIndex = remotePreviewItems.firstIndex { $0.id == media.id }
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(6)
                            .background(.ultraThinMaterial, in: Circle())
                            .environment(\.colorScheme, .dark)
                    }
                    .buttonStyle(SubtlePressButtonStyle())
                    .padding(6)
                    .accessibilityLabel("全屏预览")
                }
            }

            if media.qualityOptions.count > 1, let activeQuality {
                Menu {
                    ForEach(media.qualityOptions) { opt in
                        Button {
                            selectedQualityByMediaId[media.id] = opt
                        } label: {
                            if opt.id == activeQuality.id {
                                Label(opt.label, systemImage: "checkmark")
                            } else {
                                Text(opt.label)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(shortQualityLabel(activeQuality.label))
                            .font(.caption2.weight(.medium))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 2)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity)
                    .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
        }
    }

    @ViewBuilder private var previewStatus: some View {
        if model.remainingLinks > 0 || !model.checkingMotion.isEmpty || model.missedPosts > 0 {
            HStack(spacing: 8) {
                Dumpling(mood: model.remainingLinks > 0 || !model.checkingMotion.isEmpty ? .working : .partial, size: 44)
                VStack(alignment: .leading, spacing: 3) {
                    if model.remainingLinks > 0 {
                        Text("已找到 \(allMediaItems.count) 项 · 另有 \(model.remainingLinks) 条链接正在提取")
                    }
                    if !model.checkingMotion.isEmpty {
                        Text("正在识别 \(model.checkingMotion.count) 组实况 · 可先勾选")
                    }
                    if model.missedPosts > 0 {
                        Text("\(model.missedPosts) 条未提取，链接将保留").foregroundStyle(.orange)
                    }
                }.font(.footnote).monospacedDigit()
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .background(Obsidian.panel)
        }
    }

    private var selectedMotionPending: Bool {
        posts.contains { post in
            model.checkingMotion.contains(post.id) &&
                post.mediaItems.contains { selectedIds.contains($0.id) }
        }
    }

    private func downloadSelected() {
        let chosen = allMediaItems.filter { selectedIds.contains($0.id) }.map { item in
            if let quality = selectedQualityByMediaId[item.id] ?? item.qualityOptions.first { return item.withSelectedQuality(quality) }
            return item
        }
        guard !chosen.isEmpty else { return }
        AppHaptics.mediumAction()
        onDownloadSelected(chosen)
        dismiss()
    }

    private var bottomBar: some View {
        VStack(spacing: 8) {
            Divider()
            Button {
                if selectedMotionPending { confirmStatic = true }
                else { downloadSelected() }
            } label: {
                Text("下载所选（\(selectedIds.count)）")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(SubtleProminentCapsuleStyle())
            .disabled(selectedIds.isEmpty)
            .confirmationDialog("所选图片中还有实况未识别完", isPresented: $confirmStatic, titleVisibility: .visible) {
                Button("按当前结果下载") { downloadSelected() }
                Button("继续等待", role: .cancel) {}
            } message: {
                Text("尚未识别出动态视频的图片将按静态图保存。等待期间会保留勾选。")
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
        .background(.ultraThinMaterial)
    }

    private func badgeLabel(for media: XResolvedMediaItem) -> String {
        if media.isVideo {
            if let dur = media.durationSeconds, dur > 0 {
                let total = Int(dur.rounded())
                return String(format: "视频 %d:%02d", total / 60, total % 60)
            }
            return "视频"
        }
        if media.isLivePhoto {
            return "实况"
        }
        if let w = media.width, let h = media.height, w > 0, h > 0 {
            return "\(w)×\(h)"
        }
        return "图片"
    }

    private func authorSubtitle(for post: XResolvedPost) -> String {
        switch post.platform {
        case .xiaohongshu: return "小红书笔记"
        case .douyin: return "抖音作品"
        case .x: return "@\(post.authorScreenName)"
        }
    }

    private func sectionHeaderTitle(for post: XResolvedPost) -> String {
        switch post.platform {
        case .xiaohongshu: return "笔记 \(post.tweetId) · \(post.mediaItems.count) 个媒体"
        case .douyin: return "作品 \(post.tweetId) · \(post.mediaItems.count) 个媒体"
        case .x: return "推文 \(post.tweetId) · \(post.mediaItems.count) 个媒体"
        }
    }

    private func shortQualityLabel(_ fullLabel: String) -> String {
        if let firstPart = fullLabel.components(separatedBy: " · ").first {
            return firstPart
        }
        return fullLabel
    }
}

struct StreamPreviewButton: View {
    let url: URL
    @State private var showing = false
    @State private var player: AVPlayer?

    var body: some View {
        Button {
            player = AVPlayer(url: url)
            showing = true
        } label: {
            Image(systemName: "play.circle.fill")
                .font(.title).foregroundStyle(.white).shadow(radius: 3).padding(6)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("播放预览")
        .fullScreenCover(isPresented: $showing, onDismiss: {
            player?.pause()
            player = nil
        }) {
            NavigationStack {
                VideoPlayer(player: player)
                    .onAppear { player?.play() }
                    .toolbar { Button("关闭") { showing = false } }
            }
        }
    }
}

/// Only the grid is downsampled. Full-screen preview and saving keep the source URL.
private struct DouyinGridImage: View {
    let media: XResolvedMediaItem
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else if failed {
                Image(systemName: "photo").foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
        }
        .task(id: media.mediaURL) {
            image = nil
            failed = false
            let result = await Self.load(media)
            guard !Task.isCancelled else { return }
            image = result
            failed = result == nil
        }
    }

    nonisolated private static func load(_ media: XResolvedMediaItem) async -> UIImage? {
        var urls = [media.mediaURL]
        if let thumb = media.thumbnailURL, thumb != media.mediaURL { urls.insert(thumb, at: 0) }
        for url in urls {
            guard !Task.isCancelled else { return nil }
            var request = URLRequest(url: url, timeoutInterval: url == media.mediaURL ? 15 : 4)
            request.setValue(media.overrideReferer, forHTTPHeaderField: "Referer")
            do {
                let (file, response) = try await URLSession.shared.download(for: request)
                defer { try? FileManager.default.removeItem(at: file) }
                guard !Task.isCancelled else { return nil }
                if (response as? HTTPURLResponse)?.statusCode == 200,
                   let image = StudioItem.image(file, size: 512) { return image }
            } catch { continue }
        }
        return nil
    }
}
