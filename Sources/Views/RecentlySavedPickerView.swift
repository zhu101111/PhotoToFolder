import SwiftUI
import UIKit

struct RecentlySavedPickerView: View {
    let title: String
    let initialFilter: MediaFilterMode
    let loadItems: (MediaFilterMode, Int) async -> (items: [RecentAssetItem], totalCount: Int)
    let loadThumbnail: (String, CGSize) async -> UIImage?
    let loadExportedAssetIds: ([String]) async -> Set<String>
    let onConfirm: ([String]) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var filter: MediaFilterMode
    @State private var limit: Int = 300
    @State private var items: [RecentAssetItem] = []
    @State private var totalCount: Int = 0
    @State private var selectedIds: Set<String> = []
    @State private var exportedIds: Set<String> = []
    @State private var hideExported: Bool = false
    @State private var preview: PhotoLibraryPreview.Target?
    @State private var isLoading: Bool = false

    private let columns = [
        GridItem(.adaptive(minimum: 100, maximum: 174), spacing: 5)
    ]

    init(
        title: String = "最近保存",
        initialFilter: MediaFilterMode,
        loadItems: @escaping (MediaFilterMode, Int) async -> (items: [RecentAssetItem], totalCount: Int),
        loadThumbnail: @escaping (String, CGSize) async -> UIImage?,
        loadExportedAssetIds: @escaping ([String]) async -> Set<String> = { _ in [] },
        onConfirm: @escaping ([String]) -> Void
    ) {
        self.title = title
        self.initialFilter = initialFilter
        self.loadItems = loadItems
        self.loadThumbnail = loadThumbnail
        self.loadExportedAssetIds = loadExportedAssetIds
        self.onConfirm = onConfirm
        self._filter = State(initialValue: initialFilter)
    }

    private var visibleItems: [RecentAssetItem] {
        hideExported ? items.filter { !exportedIds.contains($0.id) } : items
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                VStack(spacing: 8) {
                    Picker("筛选类型", selection: $filter) {
                        ForEach(MediaFilterMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    HStack(spacing: 8) {
                        Text(exportedIds.isEmpty
                             ? "按保存时间从新到旧排列。点缩略图勾选，点左上角预览。"
                             : "已识别 \(exportedIds.count) 项在目标中已存在。点缩略图勾选。")
                            .font(.caption)
                            .foregroundStyle(MediaTheme.muted)
                            .monospacedDigit()
                            .frame(maxWidth: .infinity, alignment: .leading)

                        if !exportedIds.isEmpty {
                            Button {
                                AppHaptics.selection()
                                hideExported.toggle()
                            } label: {
                                Text(hideExported ? "显示全部" : "只看未导出")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(hideExported ? .white : MediaTheme.teal)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(
                                        hideExported ? MediaTheme.action : MediaTheme.teal.opacity(0.10),
                                        in: Capsule()
                                    )
                                    .overlay(
                                        Capsule().strokeBorder(MediaTheme.teal.opacity(0.24), lineWidth: 0.65)
                                    )
                            }
                            .buttonStyle(SubtlePressButtonStyle())
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(MediaTheme.canvas)

                MediaHairlineDivider()

                Group {
                    if isLoading && items.isEmpty {
                        VStack(spacing: 12) {
                            MotionIcon(kind: .recent, size: 76, running: true)
                            MediaShimmerText(text: "正在读取最近保存…", font: .footnote)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if visibleItems.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: hideExported ? "checkmark.circle.fill" : "photo.on.rectangle.angled")
                                .font(.system(size: 40))
                                .foregroundStyle(hideExported ? MediaTheme.success : MediaTheme.muted)
                            Text(hideExported ? "当前已加载项目均已导出" : "没有符合条件的项目")
                                .font(.subheadline)
                                .foregroundStyle(MediaTheme.muted)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollView {
                            LazyVGrid(columns: columns, spacing: 4) {
                                ForEach(visibleItems) { item in
                                    RecentAssetCell(
                                        item: item,
                                        isSelected: selectedIds.contains(item.id),
                                        isAlreadyExported: exportedIds.contains(item.id),
                                        loadThumbnail: loadThumbnail,
                                        onTap: {
                                            AppHaptics.selection()
                                            withAnimation(.spring(response: 0.2, dampingFraction: 0.76)) {
                                                toggleSelection(item.id)
                                            }
                                        }
                                    )
                                    .overlay(alignment: .topLeading) {
                                        MediaPreviewButton(isVideo: item.isVideo) {
                                            preview = .init(id: item.id)
                                        }
                                    }
                                }
                            }
                            .padding(6)

                            if items.count < totalCount {
                                Button {
                                    limit += 300
                                    reload()
                                } label: {
                                    HStack(spacing: 6) {
                                        if isLoading {
                                            ProgressView()
                                                .controlSize(.small)
                                        }
                                        Text("加载更早的 300 项（当前已显示 \(items.count) / \(totalCount)）")
                                            .font(.footnote)
                                    }
                                    .padding(.vertical, 16)
                                    .frame(maxWidth: .infinity)
                                }
                                .disabled(isLoading)
                            }
                        }
                    }
                }
                .background(MediaTheme.surface)

                bottomBar
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        dismiss()
                    }
                }

                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu("快选") {
                        if !exportedIds.isEmpty {
                            Button("选中当前全部未导出（\(items.filter { !exportedIds.contains($0.id) }.count) 项）") {
                                selectAllUnexported()
                            }
                            Divider()
                        }
                        Button("选择最新 10 项") { selectLatest(count: 10) }
                        Button("选择最新 30 项") { selectLatest(count: 30) }
                        Button("选择最新 50 项") { selectLatest(count: 50) }
                        Button("选择当前全部（\(visibleItems.count) 项）") { selectLatest(count: visibleItems.count) }
                        if !selectedIds.isEmpty {
                            Divider()
                            Button("清空勾选", role: .destructive) {
                                selectedIds.removeAll()
                            }
                        }
                    }
                    .disabled(items.isEmpty)
                }
            }
        }
        .task { if items.isEmpty { reload() } }
        .fullScreenCover(item: $preview) { PhotoLibraryPreview(target: $0) }
        .onChange(of: filter) { _ in
            limit = 300
            selectedIds.removeAll()
            reload()
        }
    }

    private var bottomBar: some View {
        VStack(spacing: 0) {
            MediaHairlineDivider()
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    let selectedExported = selectedIds.intersection(exportedIds).count
                    Text("已选 \(selectedIds.count) 项")
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                    if selectedExported > 0 {
                        Text("其中 \(selectedExported) 项已存在，导出时将自动跳过")
                            .font(.caption)
                            .foregroundStyle(MediaTheme.success)
                            .monospacedDigit()
                    } else {
                        Text("\(title)共 \(totalCount) 项")
                            .font(.caption)
                            .foregroundStyle(MediaTheme.muted)
                            .monospacedDigit()
                    }
                }

                Spacer()

                Button {
                    AppHaptics.mediumAction()
                    let ordered = items.map(\.id).filter { selectedIds.contains($0) }
                    dismiss()
                    if !ordered.isEmpty {
                        onConfirm(ordered)
                    }
                } label: {
                    Text("导出所选")
                        .font(.headline)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                }
                .buttonStyle(MediaActionStyle())
                .disabled(selectedIds.isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .actionBarSurface()
    }

    private func reload() {
        let currentFilter = filter
        let currentLimit = limit
        isLoading = true
        Task { @MainActor in
            let result = await loadItems(currentFilter, currentLimit)
            items = result.items
            totalCount = result.totalCount
            let valid = Set(result.items.map(\.id))
            selectedIds = selectedIds.intersection(valid)
            isLoading = false

            let matched = await loadExportedAssetIds(result.items.map(\.id))
            if filter == currentFilter {
                exportedIds = matched
            }
        }
    }

    private func toggleSelection(_ id: String) {
        if selectedIds.contains(id) {
            selectedIds.remove(id)
        } else {
            selectedIds.insert(id)
        }
    }

    private func selectLatest(count: Int) {
        let slice = visibleItems.prefix(max(0, count)).map(\.id)
        selectedIds = Set(slice)
    }

    private func selectAllUnexported() {
        let pending = items.filter { !exportedIds.contains($0.id) }.map(\.id)
        selectedIds = Set(pending)
    }
}

private struct RecentAssetCell: View {
    let item: RecentAssetItem
    let isSelected: Bool
    let isAlreadyExported: Bool
    let loadThumbnail: (String, CGSize) async -> UIImage?
    let onTap: () -> Void

    @State private var thumbnail: UIImage?

    var body: some View {
        Button(action: onTap) {
            MediaTheme.secondary
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    if let thumbnail {
                        Image(uiImage: thumbnail)
                            .resizable()
                            .scaledToFill()
                            .transition(.opacity.animation(.easeOut(duration: 0.16)))
                    } else {
                        Image(systemName: item.isVideo ? "video" : "photo")
                            .foregroundStyle(MediaTheme.muted)
                    }
                }
                .clipped()
                .overlay(alignment: .topTrailing) {
                    if isAlreadyExported {
                        Text("已导出")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(MediaTheme.success.opacity(0.92), in: Capsule())
                            .padding(5)
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if item.isVideo {
                        Text(formatDuration(item.duration))
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.black.opacity(0.6), in: Capsule())
                            .padding(5)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if isSelected {
                        MediaSelectionMark(selected: isSelected, onThumbnail: true)
                            .padding(5)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(
                            isSelected ? Color.accentColor : Color.clear,
                            lineWidth: isSelected ? 2.2 : 0
                        )
                )
        }
        .buttonStyle(SubtlePressButtonStyle(pressedScale: 0.965, pressedOpacity: 0.88))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .task(id: item.id) {
            thumbnail = await loadThumbnail(item.id, CGSize(width: 220, height: 220))
        }
    }

    private func formatDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }
}
