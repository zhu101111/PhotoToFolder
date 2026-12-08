import SwiftUI
import UIKit

struct RecentlySavedPickerView: View {
    let initialFilter: MediaFilterMode
    let loadItems: (MediaFilterMode, Int) async -> (items: [RecentAssetItem], totalCount: Int)
    let loadThumbnail: (String, CGSize) async -> UIImage?
    let onConfirm: ([String]) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var filter: MediaFilterMode
    @State private var limit: Int = 300
    @State private var items: [RecentAssetItem] = []
    @State private var totalCount: Int = 0
    @State private var selectedIds: Set<String> = []
    @State private var isLoading: Bool = false

    private let columns = [
        GridItem(.flexible(), spacing: 4),
        GridItem(.flexible(), spacing: 4),
        GridItem(.flexible(), spacing: 4)
    ]

    init(
        initialFilter: MediaFilterMode,
        loadItems: @escaping (MediaFilterMode, Int) async -> (items: [RecentAssetItem], totalCount: Int),
        loadThumbnail: @escaping (String, CGSize) async -> UIImage?,
        onConfirm: @escaping ([String]) -> Void
    ) {
        self.initialFilter = initialFilter
        self.loadItems = loadItems
        self.loadThumbnail = loadThumbnail
        self.onConfirm = onConfirm
        self._filter = State(initialValue: initialFilter)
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

                    Text("严格按保存到相册的先后排列，刚下载的旧日期图片或视频永远排在最前面。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color(.systemGroupedBackground))

                Divider()

                Group {
                    if isLoading && items.isEmpty {
                        VStack(spacing: 12) {
                            ProgressView()
                            Text("正在读取最近保存…")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if items.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "photo.on.rectangle.angled")
                                .font(.system(size: 40))
                                .foregroundStyle(.secondary)
                            Text("没有符合条件的项目")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollView {
                            LazyVGrid(columns: columns, spacing: 4) {
                                ForEach(items) { item in
                                    RecentAssetCell(
                                        item: item,
                                        isSelected: selectedIds.contains(item.id),
                                        loadThumbnail: loadThumbnail,
                                        onTap: {
                                            AppHaptics.selection()
                                            withAnimation(.spring(response: 0.2, dampingFraction: 0.76)) {
                                                toggleSelection(item.id)
                                            }
                                        }
                                    )
                                }
                            }
                            .padding(4)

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
                .background(Color(.systemBackground))

                bottomBar
            }
            .navigationTitle("最近保存")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        dismiss()
                    }
                }

                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu("快选") {
                        Button("选择最新 10 项") { selectLatest(count: 10) }
                        Button("选择最新 30 项") { selectLatest(count: 30) }
                        Button("选择最新 50 项") { selectLatest(count: 50) }
                        Button("选择当前全部（\(items.count) 项）") { selectLatest(count: items.count) }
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
        .task {
            reload()
        }
        .onChange(of: filter) { _ in
            limit = 300
            selectedIds.removeAll()
            reload()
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
                    Text("最近保存共 \(totalCount) 项")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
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
                .buttonStyle(SubtleProminentCapsuleStyle())
                .disabled(selectedIds.isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .background(.ultraThinMaterial)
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
        let slice = items.prefix(max(0, count)).map(\.id)
        selectedIds = Set(slice)
    }
}

private struct RecentAssetCell: View {
    let item: RecentAssetItem
    let isSelected: Bool
    let loadThumbnail: (String, CGSize) async -> UIImage?
    let onTap: () -> Void

    @State private var thumbnail: UIImage?

    var body: some View {
        Button(action: onTap) {
            Color(.tertiarySystemFill)
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    if let thumbnail {
                        Image(uiImage: thumbnail)
                            .resizable()
                            .scaledToFill()
                            .transition(.opacity.animation(.easeOut(duration: 0.16)))
                    } else {
                        Image(systemName: item.isVideo ? "video" : "photo")
                            .foregroundStyle(.secondary)
                    }
                }
                .clipped()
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
                        ZStack {
                            Circle()
                                .fill(Color.white)
                                .frame(width: 24, height: 24)
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 22))
                                .foregroundStyle(Color.accentColor)
                        }
                        .scaleEffect(isSelected ? 1.06 : 1.0)
                        .animation(.spring(response: 0.22, dampingFraction: 0.72), value: isSelected)
                        .padding(5)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(
                            isSelected ? Color.accentColor : Color.clear,
                            lineWidth: isSelected ? 2.2 : 0
                        )
                )
        }
        .buttonStyle(SubtlePressButtonStyle(pressedScale: 0.96, pressedOpacity: 0.88))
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
