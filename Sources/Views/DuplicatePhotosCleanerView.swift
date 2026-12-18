import Photos
import SwiftUI
import UIKit

struct DuplicatePhotosCleanerView: View {
    private enum Source: String, CaseIterable {
        case album = "相册"
        case folder = "文件夹"
    }

    #if DEBUG && targetEnvironment(simulator)
    @State private var source: Source = SimulatorGallery.shows("cleanup-folder") ? .folder : .album
    #else
    @State private var source: Source = .album
    #endif
    @State private var isDeleting = false

    var body: some View {
        VStack(spacing: 0) {
            Picker("扫描来源", selection: $source) {
                ForEach(Source.allCases, id: \.self) { source in
                    Text(source.rawValue).tag(source)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.vertical, 8)
            .disabled(isDeleting)

            switch source {
            case .album:
                AlbumDuplicateCleanerView(isDeleting: $isDeleting)
            case .folder:
                FolderDuplicateCleanerView(isDeleting: $isDeleting)
            }
        }
        .background(MediaTheme.canvas)
        .navigationTitle("重复媒体清理")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(isDeleting)
    }
}

private struct AlbumDuplicateCleanerView: View {
    @State private var albums: [AlbumItem] = []
    @State private var selectedAlbumId: String = "__all__"
    @State private var mediaScope: DuplicateMediaScope = .photosOnly
    @State private var includeICloudDownloads: Bool = false

    @State private var isScanning: Bool = false
    @State private var scanProgress: DuplicateScanProgress?
    @State private var scanResult: DuplicateScanResult?
    @State private var settingsExpanded = false
    @State private var selectedDeleteIds: Set<String> = []

    @Binding var isDeleting: Bool
    @State private var scanTask: Task<Void, Never>?
    @State private var previewAsset: PHAsset?
    @State private var noticeMood: DumplingMood = .failure
    @State private var alertMessage: String?

    private let photoLibraryService = PhotoLibraryService()
    private let scannerService = PhotoDuplicateScannerService()

    private var activeScope: DuplicateScanScope {
        if selectedAlbumId == "__all__" {
            return .allLibrary
        }
        if let album = albums.first(where: { $0.id == selectedAlbumId }) {
            return .album(id: album.id, title: album.title)
        }
        return .allLibrary
    }

    var body: some View {
        VStack(spacing: 0) {
            List {
                if let result = scanResult, !result.groups.isEmpty {
                    DuplicateScanSettings(location: activeScope.displayName, mode: mediaScope.displayName,
                                          expanded: $settingsExpanded, rescan: startScan)
                        .disabled(isDeleting)
                    if settingsExpanded { scanOptionsSection }
                } else {
                    ToolIntroduction(kind: .duplicates, title: "比对相册原件", detail: "先核对文件内容，再选择要移除的副本。", running: isScanning)
                    scanOptionsSection
                }

                if isScanning, let prog = scanProgress {
                    scanningProgressSection(prog)
                }

                if let result = scanResult, !isScanning {
                    resultSummarySection(result)

                    ForEach(Array(result.groups.enumerated()), id: \.element.id) { idx, group in
                        duplicateGroupSection(index: idx, group: group)
                    }
                }
            }
            .listStyle(.insetGrouped).mediaListBackground()

            if let result = scanResult, !result.groups.isEmpty, !isScanning {
                DuplicateCleanupBar(selection: DuplicateCleanupSelection(result, selected: selectedDeleteIds),
                                    isDeleting: isDeleting, requestCleanup: deleteSelectedDuplicates)
            }
        }
        .task {
            #if DEBUG && targetEnvironment(simulator)
            if SimulatorGallery.shows("cleanup-album") {
                albums = SimulatorGallery.albums
                scanResult = SimulatorGallery.albumScan
                selectSmartDuplicates(in: SimulatorGallery.albumScan)
                return
            }
            #endif
            if albums.isEmpty {
                albums = await Task.detached(priority: .userInitiated) {
                    photoLibraryService.fetchAlbums()
                }.value
            }
        }
        .fullScreenCover(isPresented: Binding(
            get: { previewAsset != nil },
            set: { if !$0 { previewAsset = nil } }
        )) {
            if let previewAsset { PhotoLibraryPreview(asset: previewAsset) }
        }
        .onChange(of: selectedAlbumId) { _ in resetResults() }
        .onChange(of: mediaScope) { _ in resetResults() }
        .onChange(of: includeICloudDownloads) { _ in resetResults() }
        .petNotice($alertMessage, mood: noticeMood)
        .onDisappear {
            scanTask?.cancel()
        }
    }

    private var scanOptionsSection: some View {
        Section {
            Picker("扫描范围", selection: $selectedAlbumId) {
                Text("全部相册").tag("__all__")
                ForEach(albums) { album in
                    Text("\(album.title)（\(album.assetCount)）").tag(album.id)
                }
            }
            .disabled(isScanning || isDeleting)

            Picker("媒体类型", selection: $mediaScope) {
                ForEach(DuplicateMediaScope.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .disabled(isScanning || isDeleting)

            Toggle("包含仅存于 iCloud 的云端文件", isOn: $includeICloudDownloads)
                .disabled(isScanning || isDeleting)

            Button {
                AppHaptics.mediumAction()
                if isScanning {
                    scanTask?.cancel()
                    isScanning = false
                } else {
                    startScan()
                }
            } label: {
                HStack {
                    Spacer()
                    Label(
                        isScanning ? "停止扫描" : (scanResult == nil ? "开始扫描" : "重新扫描"),
                        systemImage: isScanning ? "stop.circle.fill" : "magnifyingglass"
                    )
                    .font(.headline)
                    Spacer()
                }
            }
            .foregroundStyle(isScanning ? .red : .accentColor)
            .disabled(isDeleting)
        } header: {
            Text("扫描设置")
        } footer: {
            Text("按文件内容核对完全相同的副本。确认删除后，项目会移入系统相册的「最近删除」。")
        }
    }

    private func scanningProgressSection(_ prog: DuplicateScanProgress) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Dumpling(mood: .working, size: 44, symbol: "magnifyingglass")
                    Text(prog.phaseTitle)
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text("\(prog.processedCount) / \(prog.totalCount)")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                ProgressView(value: prog.fractionCompleted)
                    .progressViewStyle(.linear)

                if prog.candidateCount > 0 {
                    Text("疑似重复候选 \(prog.candidateCount) 项 · 已确认 \(prog.foundGroupCount) 组完全一致")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.orange)
                }
            }
            .padding(.vertical, 4)
        } header: {
            Text("扫描进度")
        }
    }

    private func resultSummarySection(_ result: DuplicateScanResult) -> some View {
        Section {
            if result.groups.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 40))
                        .foregroundStyle(.green)
                    Text("没有发现完全一致的重复项")
                        .font(.headline)
                    Text("已扫描 \(result.totalAssetsScanned) 项，相册很干净！")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("发现 \(result.groups.count) 组重复媒体")
                                .font(.headline)
                            Text("共 \(result.totalDuplicateItemCount) 份多余副本 · 最多可释放 \(ByteCountFormatter.string(fromByteCount: result.totalReclaimableBytes, countStyle: .file))")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }

                    HStack(spacing: 10) {
                        Button {
                            AppHaptics.selection()
                            selectSmartDuplicates(in: result)
                        } label: {
                            Text("智能选中副本")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .foregroundStyle(.white)
                                .background(MediaTheme.action, in: Capsule())
                        }
                        .buttonStyle(SubtlePressButtonStyle())

                        Button {
                            AppHaptics.selection()
                            selectedDeleteIds.removeAll()
                        } label: {
                            Text("全部取消勾选")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .foregroundStyle(.secondary)
                                .background(Color.secondary.opacity(0.14), in: Capsule())
                        }
                        .buttonStyle(SubtlePressButtonStyle())
                    }

                    if result.skippedICloudCount > 0 {
                        Text("已跳过 \(result.skippedICloudCount) 项仅存于 iCloud 且未下载到本地的文件（可在上方开启下载扫描）。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
                .disabled(isDeleting)
            }
        } header: {
            Text("扫描结果")
        }
    }

    private func duplicateGroupSection(index: Int, group: DuplicateGroup) -> some View {
        let allSelectedInGroup = group.items.allSatisfy { selectedDeleteIds.contains($0.id) }
        return Section {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 10) {
                    ForEach(Array(group.items.enumerated()), id: \.element.id) { itemIdx, item in
                        let isMarkedDelete = selectedDeleteIds.contains(item.id)
                        DuplicatePhotoCard(
                            descriptor: item,
                            isRecommendedKeep: itemIdx == 0,
                            isMarkedForDeletion: isMarkedDelete,
                            onToggle: {
                                AppHaptics.selection()
                                if isMarkedDelete {
                                    selectedDeleteIds.remove(item.id)
                                } else {
                                    selectedDeleteIds.insert(item.id)
                                }
                            },
                            onPreview: {
                                AppHaptics.lightTap()
                                Task {
                                    let id = item.id
                                    previewAsset = await Task.detached { HistoryLibrary.fetch([id]).firstObject }.value
                                    if previewAsset == nil {
                                        noticeMood = .failure
                                        alertMessage = "无法访问该项目，请重新扫描。"
                                    }
                                }
                            }
                        )
                    }
                }
                .padding(.vertical, 4)
            }
            .disabled(isDeleting)
            .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))

            if allSelectedInGroup {
                Label("注意：本组全部副本都被勾选了，请至少取消勾选 1 张以保留原件。", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        } header: {
            HStack {
                Text("第 \(index + 1) 组 · \(group.items.count) 份完全一致")
                Spacer()
                Text("单份 \(ByteCountFormatter.string(fromByteCount: group.keepItem.fileSize, countStyle: .file))")
                    .monospacedDigit()
            }
        }
    }

    // MARK: - Actions

    private func resetResults() {
        scanResult = nil
        selectedDeleteIds.removeAll()
    }

    private func startScan() {
        scanTask?.cancel()
        Diagnostics.record("开始相册扫描")
        isScanning = true
        settingsExpanded = false
        resetResults()
        scanProgress = DuplicateScanProgress(
            phaseTitle: "正在读取相册列表…",
            processedCount: 0,
            totalCount: 1,
            candidateCount: 0,
            foundGroupCount: 0
        )

        let scope = activeScope
        let media = mediaScope
        let allowICloud = includeICloudDownloads
        let service = scannerService

        scanTask = Task.detached(priority: .userInitiated) {
            let result = await service.scanExactDuplicates(
                scope: scope,
                mediaScope: media,
                includeICloudDownloads: allowICloud
            ) { prog in
                Task { @MainActor in
                    if prog.processedCount % 600 == 0 {
                        Diagnostics.record("相册 \(prog.phaseTitle) \(prog.processedCount)/\(prog.totalCount)")
                    }
                    scanProgress = prog
                }
            }
            if Task.isCancelled { Diagnostics.record("相册扫描取消"); return }
            Diagnostics.record("相册扫描完成 \(result.totalAssetsScanned) 项，\(result.groups.count) 组")
            await MainActor.run {
                scanResult = result
                selectSmartDuplicates(in: result)
                isScanning = false
                AppHaptics.success()
            }
        }
    }

    private func selectSmartDuplicates(in result: DuplicateScanResult) {
        var ids = Set<String>()
        for group in result.groups {
            for dup in group.duplicateItems {
                ids.insert(dup.id)
            }
        }
        selectedDeleteIds = ids
    }

    private func deleteSelectedDuplicates() {
        guard let result = scanResult, !isDeleting, !isScanning,
              DuplicateCleanupSelection(result, selected: selectedDeleteIds).canClean else { return }
        let idsToDelete = Array(selectedDeleteIds)

        isDeleting = true
        Task {
            do {
                let deletedCount = try await PhotoDuplicateScannerService.deleteAssets(localIdentifiers: idsToDelete)
                let deletedSet = Set(idsToDelete)
                await MainActor.run {
                    isDeleting = false
                    selectedDeleteIds.subtract(deletedSet)
                    if let current = scanResult {
                        let updatedGroups: [DuplicateGroup] = current.groups.compactMap { group in
                            let remaining = group.items.filter { !deletedSet.contains($0.id) }
                            guard remaining.count >= 2 else { return nil }
                            return DuplicateGroup(contentHash: group.contentHash, items: remaining)
                        }
                        scanResult = DuplicateScanResult(
                            totalAssetsScanned: current.totalAssetsScanned,
                            candidateAssetsChecked: current.candidateAssetsChecked,
                            groups: updatedGroups,
                            skippedICloudCount: current.skippedICloudCount
                        )
                    }
                    AppHaptics.success()
                    noticeMood = .success
                    alertMessage = "已成功清理 \(deletedCount) 项重复文件，它们已移入苹果相册「最近删除」，30 天内可随时恢复。"
                }
            } catch {
                await MainActor.run {
                    isDeleting = false
                    let nsErr = error as NSError
                    // User tapped Cancel on iOS system delete confirmation sheet (code 3072).
                    if nsErr.domain == PHPhotosErrorDomain && nsErr.code == 3072 {
                        return
                    }
                    noticeMood = .failure
                    alertMessage = "清理失败：\(error.localizedDescription)"
                }
            }
        }
    }
}

// MARK: - Duplicate Thumbnail Card

private struct DuplicatePhotoCard: View {
    let descriptor: DuplicateAssetDescriptor
    let isRecommendedKeep: Bool
    let isMarkedForDeletion: Bool
    let onToggle: () -> Void
    let onPreview: () -> Void

    @State private var thumbnail: UIImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Button(action: onToggle) {
                ZStack {
                    Color(.tertiarySystemFill)
                    if let thumbnail {
                        Image(uiImage: thumbnail).resizable().scaledToFill()
                            .frame(width: 118, height: 118).clipped()
                    } else {
                        Image(systemName: descriptor.isVideo ? "video.fill" : "photo")
                            .foregroundStyle(.secondary)
                    }
                    VStack {
                        HStack {
                            Text(isMarkedForDeletion ? "待清理" : isRecommendedKeep ? "建议保留" : "保留")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6).padding(.vertical, 3)
                                .background(isMarkedForDeletion ? Color.red : MediaTheme.action, in: Capsule())
                            Spacer()
                            if descriptor.isFavorite {
                                Image(systemName: "heart.fill").foregroundStyle(.pink)
                            }
                        }
                        Spacer()
                        HStack {
                            if descriptor.isLivePhoto || descriptor.isVideo {
                                Image(systemName: descriptor.isVideo ? "play.fill" : "livephoto")
                                    .font(.caption).foregroundStyle(.white)
                                    .padding(5).background(.black.opacity(0.55), in: Circle())
                            }
                            Spacer()
                            MediaSelectionMark(selected: isMarkedForDeletion, onThumbnail: true)
                        }
                    }
                    .padding(6)
                }
                .frame(width: 118, height: 118)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(isMarkedForDeletion ? Color.red : Color.clear, lineWidth: 2))
            }
            .buttonStyle(SubtlePressButtonStyle())
            .accessibilityLabel(descriptor.fileName)
            .accessibilityValue(isMarkedForDeletion ? "已选清理" : "保留")
            .accessibilityAddTraits(isMarkedForDeletion ? .isSelected : [])

            Text(descriptor.fileName)
                .font(.caption2.monospaced())
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: 118, alignment: .leading)

            Text(formattedDate(descriptor.creationDate))
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: 118, alignment: .leading)
            Button(action: onPreview) {
                Label("预览", systemImage: descriptor.isVideo ? "play.circle.fill" : "eye")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MediaTheme.teal)
                    .frame(width: 118, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(SubtlePressButtonStyle())
            .accessibilityLabel("预览 \(descriptor.fileName)")
        }
        .task(id: descriptor.id) {
            #if DEBUG && targetEnvironment(simulator)
            if SimulatorGallery.tab != nil { return }
            #endif
            thumbnail = await Self.loadThumbnail(for: descriptor.id, targetSize: CGSize(width: 240, height: 240))
        }
    }

    private func formattedDate(_ date: Date?) -> String {
        guard let date else { return "未知日期" }
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm"
        return df.string(from: date)
    }

    private static func loadThumbnail(for localId: String, targetSize: CGSize) async -> UIImage? {
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: [localId], options: nil)
        guard let asset = fetched.firstObject else { return nil }

        return await withCheckedContinuation { continuation in
            let options = PHImageRequestOptions()
            options.deliveryMode = .highQualityFormat
            options.resizeMode = .fast
            options.isNetworkAccessAllowed = false
            var didResume = false

            PHImageManager.default().requestImage(
                for: asset,
                targetSize: targetSize,
                contentMode: .aspectFill,
                options: options
            ) { image, info in
                let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                if !didResume && !isDegraded {
                    didResume = true
                    continuation.resume(returning: image)
                }
            }
        }
    }
}
