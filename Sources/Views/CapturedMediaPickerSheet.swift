import SwiftUI

struct CapturedMediaPickerSheet: View {
    let items: [CapturedMediaItem]
    let onClear: () -> Void
    let onDownloadSelected: ([CapturedMediaItem]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selectedIds: Set<String>
    @State private var selectedQualityById: [String: XMediaQualityOption]
    @State private var kindFilter: KindFilter = .all
    @State private var quickLookStartIndex: Int?

    enum KindFilter: String, CaseIterable, Identifiable {
        case all = "全部"
        case video = "视频"
        case image = "图片"
        case livePhoto = "实况"
        var id: String { rawValue }
    }

    private let columns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10)
    ]

    init(
        items: [CapturedMediaItem],
        onClear: @escaping () -> Void,
        onDownloadSelected: @escaping ([CapturedMediaItem]) -> Void
    ) {
        self.items = items
        self.onClear = onClear
        self.onDownloadSelected = onDownloadSelected

        self._selectedIds = State(initialValue: Set(items.map(\.id)))
        var defaults: [String: XMediaQualityOption] = [:]
        for item in items {
            if let first = item.qualityOptions.first {
                defaults[item.id] = first
            }
        }
        self._selectedQualityById = State(initialValue: defaults)
    }

    private var filteredItems: [CapturedMediaItem] {
        switch kindFilter {
        case .all: return items
        case .video: return items.filter { $0.kind == .video }
        case .image: return items.filter { $0.kind == .image }
        case .livePhoto: return items.filter { $0.kind == .livePhoto }
        }
    }

    private var remotePreviewItems: [RemotePreviewItem] {
        filteredItems.compactMap { item in
            guard let url = item.thumbnailURL ?? (item.isVideo ? nil : item.primaryURL) else { return nil }
            return RemotePreviewItem(
                id: item.id,
                imageURL: url,
                title: item.title,
                badgeText: badgeText(for: item.kind),
                isLivePhoto: item.isLivePhoto,
                isVideo: item.isVideo
            )
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                VStack(spacing: 8) {
                    Picker("媒体类型", selection: $kindFilter) {
                        ForEach(KindFilter.allCases) { f in
                            Text(f.rawValue).tag(f)
                        }
                    }
                    .pickerStyle(.segmented)

                    HStack {
                        Text("共捕获 \(filteredItems.count) 项（自动携带当前浏览器登录态）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        Spacer()
                        Button(selectedIds.count == filteredItems.count && !filteredItems.isEmpty ? "取消全选" : "全选") {
                            if selectedIds.count == filteredItems.count {
                                selectedIds.removeAll()
                            } else {
                                selectedIds = Set(filteredItems.map(\.id))
                            }
                        }
                        .font(.caption.weight(.medium))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color(.systemGroupedBackground))

                Divider()

                if filteredItems.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "sparkle.magnifyingglass")
                            .font(.system(size: 40))
                            .foregroundStyle(.secondary)
                        Text("当前分类未捕获到媒体")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Text("请在浏览器中点开目标帖子或视频播放后再点「提取」。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(.systemBackground))
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 12) {
                            ForEach(filteredItems) { item in
                                mediaCard(item)
                            }
                        }
                        .padding(14)
                    }
                    .background(Color(.systemGroupedBackground))
                }

                bottomBar
            }
            .navigationTitle("已嗅探的媒体")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        dismiss()
                    }
                }

                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("清空", role: .destructive) {
                        AppHaptics.lightTap()
                        onClear()
                        dismiss()
                    }
                    .disabled(items.isEmpty)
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

    private func mediaCard(_ item: CapturedMediaItem) -> some View {
        let isSelected = selectedIds.contains(item.id)
        let activeQuality = selectedQualityById[item.id] ?? item.qualityOptions.first
        let previewIdx = remotePreviewItems.firstIndex { $0.id == item.id }

        return VStack(alignment: .leading, spacing: 6) {
            Button {
                AppHaptics.selection()
                withAnimation(.spring(response: 0.22, dampingFraction: 0.76)) {
                    if isSelected {
                        selectedIds.remove(item.id)
                    } else {
                        selectedIds.insert(item.id)
                    }
                }
            } label: {
                Color(.tertiarySystemFill)
                    .aspectRatio(1, contentMode: .fit)
                    .overlay {
                        if let thumb = item.thumbnailURL {
                            AsyncImage(url: thumb) { phase in
                                switch phase {
                                case .success(let image):
                                    image
                                        .resizable()
                                        .scaledToFill()
                                        .transition(.opacity.animation(.easeOut(duration: 0.18)))
                                case .failure:
                                    placeholderIcon(for: item.kind)
                                default:
                                    ProgressView()
                                }
                            }
                        } else {
                            placeholderIcon(for: item.kind)
                        }
                    }
                    .clipped()
                    .overlay(alignment: .topLeading) {
                        if let platform = item.platform {
                            Text(platform.shortName)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.black.opacity(0.6), in: Capsule())
                                .padding(6)
                        }
                    }
                    .overlay(alignment: .bottomLeading) {
                        HStack(spacing: 4) {
                            Image(systemName: badgeIcon(for: item.kind))
                                .font(.system(size: 9))
                            Text(badgeText(for: item.kind))
                        }
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(
                            item.kind == .livePhoto
                                ? Color.orange.opacity(0.9)
                                : Color.black.opacity(0.62),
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
                if let previewIdx {
                    Button {
                        AppHaptics.lightTap()
                        quickLookStartIndex = previewIdx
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

            Text(item.title)
                .font(.caption)
                .foregroundStyle(.primary)
                .lineLimit(1)

            if item.qualityOptions.count > 1, let activeQuality {
                Menu {
                    ForEach(item.qualityOptions) { opt in
                        Button {
                            selectedQualityById[item.id] = opt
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
                        Spacer(minLength: 2)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
        }
    }

    private var bottomBar: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("已选 \(selectedIds.count) 项")
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                    Text("实况存相册时将自动合成为原生 Live Photo")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Button {
                    AppHaptics.mediumAction()
                    let chosen: [CapturedMediaItem] = filteredItems.compactMap { item in
                        guard selectedIds.contains(item.id) else { return nil }
                        if let q = selectedQualityById[item.id] {
                            return item.withSelectedQuality(q)
                        }
                        return item
                    }
                    dismiss()
                    if !chosen.isEmpty {
                        onDownloadSelected(chosen)
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.subheadline.weight(.semibold))
                        Text("下载所选")
                            .font(.headline)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                }
                .buttonStyle(SubtleProminentCapsuleStyle())
                .disabled(selectedIds.isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .background(.ultraThinMaterial)
    }

    private func placeholderIcon(for kind: CapturedMediaKind) -> some View {
        Image(systemName: badgeIcon(for: kind))
            .font(.title2)
            .foregroundStyle(.secondary)
    }

    private func badgeIcon(for kind: CapturedMediaKind) -> String {
        switch kind {
        case .video: return "play.fill"
        case .image: return "photo"
        case .livePhoto: return "livephoto"
        }
    }

    private func badgeText(for kind: CapturedMediaKind) -> String {
        switch kind {
        case .video: return "视频"
        case .image: return "图片"
        case .livePhoto: return "LIVE 实况"
        }
    }

    private func shortQualityLabel(_ fullLabel: String) -> String {
        fullLabel.components(separatedBy: " · ").first ?? fullLabel
    }
}
