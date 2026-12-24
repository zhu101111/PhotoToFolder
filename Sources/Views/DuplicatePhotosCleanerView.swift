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
    @State private var comparePixels = true
    @State private var scanID = UUID()

    @State private var isScanning: Bool = false
    @State private var scanProgress: DuplicateScanProgress?
    @State private var scanResult: DuplicateScanResult?
    @State private var settingsExpanded = false
    @State private var selectedDeleteIds: Set<String> = []

    @Binding var isDeleting: Bool
    @State private var scanTask: Task<Void, Never>?
    @State private var previewAsset: PhotoLibraryPreview.Target?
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
        return .album(id: selectedAlbumId, title: "所选相册")
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if let result = scanResult, !result.groups.isEmpty {
                        DuplicateScanSettings(location: activeScope.displayName, mode: mediaScope.displayName,
                                              expanded: $settingsExpanded, rescan: startScan)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .mediaSurface(cornerRadius: MediaRadius.lg)
                            .disabled(isDeleting)
                        if settingsExpanded { scanOptionsSection }
                    } else {
                        ToolIntroduction(kind: .duplicates, title: "比对相册原件", detail: "逐项核对照片、编辑版本和实况视频。", running: isScanning)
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
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(MediaTheme.canvas)

            if let result = scanResult, !result.groups.isEmpty, !isScanning {
                DuplicateCleanupBar(selection: DuplicateCleanupSelection(result, selected: selectedDeleteIds),
                                    isDeleting: isDeleting, requestCleanup: deleteSelectedDuplicates)
            }
        }
        .task {
            #if DEBUG && targetEnvironment(simulator)
            if SimulatorGallery.shows("cleanup-album") {
                albums = SimulatorGallery.albums
                do {
                    var sample = SimulatorGallery.albumScan
                    if SimulatorAlbumFixture.runScan {
                        sample = try await SimulatorAlbumFixture.scan()
                    }
                    scanResult = sample
                    selectSmartDuplicates(in: sample)
                } catch { alertMessage = error.localizedDescription }
                return
            }
            #endif
            if albums.isEmpty {
                let service = photoLibraryService
                albums = await Task.detached(priority: .userInitiated) {
                    service.fetchAlbums()
                }.value
            }
        }
        .fullScreenCover(item: $previewAsset) { PhotoLibraryPreview(target: $0) }
        .onChange(of: selectedAlbumId) { _ in resetResults() }
        .onChange(of: mediaScope) { _ in resetResults() }
        .onChange(of: includeICloudDownloads) { _ in resetResults() }
        .onChange(of: comparePixels) { _ in resetResults() }
        .petNotice($alertMessage, mood: noticeMood)
        .onDisappear {
            scanTask?.cancel()
        }
    }

    private var scanOptionsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            MediaSectionTitle("扫描设置")
                .padding(.horizontal, 4)

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Text("扫描范围")
                    Spacer(minLength: 8)
                    Picker("扫描范围", selection: $selectedAlbumId) {
                        Text("全部相册").tag("__all__")
                        ForEach(albums) { album in
                            Text("\(album.title)（\(album.assetCount)）").tag(album.id)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                }
                .disabled(isScanning || isDeleting)

                MediaHairlineDivider()

                Picker("媒体类型", selection: $mediaScope) {
                    ForEach(DuplicateMediaScope.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(isScanning || isDeleting)

                MediaHairlineDivider()

                Toggle(isOn: $comparePixels) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("检查重复保存的照片")
                        Text("对同尺寸静态照片逐像素复核，扫描稍慢。文件不同的结果需手动勾选。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .disabled(isScanning || isDeleting)

                MediaHairlineDivider()

                Toggle("允许下载 iCloud 原件", isOn: $includeICloudDownloads)
                    .disabled(isScanning || isDeleting)

                MediaHairlineDivider()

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
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(isScanning ? .red : .accentColor)
                .disabled(isDeleting)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .mediaSurface(cornerRadius: MediaRadius.lg)

            Text("收藏、实况和连拍照片不会自动勾选。确认清理后，选中项会移入系统相册的「最近删除」。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
        }
    }

    private func scanningProgressSection(_ prog: DuplicateScanProgress) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            MediaSectionTitle("扫描进度")
                .padding(.horizontal, 4)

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
                    Text("候选 \(prog.candidateCount) 项 · 已匹配 \(prog.foundGroupCount) 组")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.orange)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .mediaSurface(cornerRadius: MediaRadius.lg)
        }
    }

    private func resultSummarySection(_ result: DuplicateScanResult) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            MediaSectionTitle("扫描结果")
                .padding(.horizontal, 4)

            VStack(alignment: .leading, spacing: 10) {
                if result.albumUnavailable {
                    Label("所选相册已移除或无法访问，请重新选择。", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                } else if result.groups.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: result.uncheckedCount > 0 ? "exclamationmark.circle" : "checkmark.seal.fill")
                            .font(.system(size: 40))
                            .foregroundStyle(result.uncheckedCount > 0 ? Color.orange : .green)
                        Text("已核验的项目中未发现重复")
                            .font(.headline)
                        Text("扫描范围内共 \(result.totalAssetsScanned) 项")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("发现 \(result.groups.count) 组重复媒体")
                                    .font(.headline)
                                Text("\(result.suggestedIDs.count) 项可智能勾选 · \(result.groups.filter(\.requiresReview).count) 组需手动核对")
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
                            .buttonStyle(.plain)
                            .disabled(result.suggestedIDs.isEmpty)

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
                            .buttonStyle(.plain)
                        }
                    }
                    .disabled(isDeleting)
                }
                if result.limitedAccess {
                    Label("目前只能检查你允许访问的照片。可在系统设置中调整照片权限。", systemImage: "lock")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if result.uncheckedCount > 0 {
                    Label(includeICloudDownloads
                          ? "有 \(result.uncheckedCount) 项原件无法完整读取，请检查网络和相册权限后重试。"
                          : "有 \(result.uncheckedCount) 项未能完整核验。若原件在云端，可开启「允许下载 iCloud 原件」再扫描。",
                          systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .mediaSurface(cornerRadius: MediaRadius.lg)
        }
    }

    private func duplicateGroupSection(index: Int, group: DuplicateGroup) -> some View {
        let allSelectedInGroup = group.items.allSatisfy { selectedDeleteIds.contains($0.id) }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("第 \(index + 1) 组 · \(group.differentFiles ? "画面相同" : "原件一致")")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MediaTheme.ink)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Text("\(group.items.count) 份 · \(group.keepItem.resolutionText)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .padding(.horizontal, 4)

            VStack(alignment: .leading, spacing: 8) {
                if group.requiresReview {
                    Label(group.differentFiles ? "画面像素相同，文件有差异。请核对信息后手动勾选。" : "含实况、连拍或多份资源，请预览后手动勾选。", systemImage: "eye")
                        .font(.caption).foregroundStyle(MediaTheme.teal)
                }
                // Outside UITableView/UICollectionView List cells so horizontal cards and their
                // independent toggle/preview buttons receive taps reliably across iOS 16–26.
                ScrollView(.horizontal, showsIndicators: false) {
                    if group.items.count <= 12 {
                        HStack(spacing: 10) {
                            duplicateCards(for: group)
                        }
                        .padding(.vertical, 2)
                    } else {
                        LazyHStack(spacing: 10) {
                            duplicateCards(for: group)
                        }
                        .padding(.vertical, 2)
                    }
                }
                .disabled(isDeleting)

                if allSelectedInGroup {
                    Label("注意：本组全部副本都被勾选了，请至少取消勾选 1 张以保留原件。", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .mediaSurface(cornerRadius: MediaRadius.lg)
        }
    }

    @ViewBuilder
    private func duplicateCards(for group: DuplicateGroup) -> some View {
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
                    previewAsset = .init(id: item.id)
                }
            )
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
        let checkPixels = comparePixels
        let token = UUID()
        scanID = token
        let service = scannerService

        scanTask = Task.detached(priority: .userInitiated) {
            let result = await service.scanExactDuplicates(
                scope: scope,
                mediaScope: media,
                includeICloudDownloads: allowICloud,
                comparePixels: checkPixels
            ) { prog in
                Task { @MainActor in
                    guard scanID == token, isScanning else { return }
                    if prog.processedCount % 600 == 0 {
                        Diagnostics.record("相册 \(prog.phaseTitle) \(prog.processedCount)/\(prog.totalCount)")
                    }
                    scanProgress = prog
                }
            }
            if Task.isCancelled { Diagnostics.record("相册扫描取消"); return }
            Diagnostics.record("相册扫描完成 \(result.totalAssetsScanned) 项，\(result.groups.count) 组")
            await MainActor.run {
                guard scanID == token, isScanning, !Task.isCancelled else { return }
                scanResult = result
                selectSmartDuplicates(in: result)
                isScanning = false
                AppHaptics.success()
            }
        }
    }

    private func selectSmartDuplicates(in result: DuplicateScanResult) {
        selectedDeleteIds = result.suggestedIDs
    }

    private func deleteSelectedDuplicates() {
        guard let result = scanResult, !isDeleting, !isScanning,
              DuplicateCleanupSelection(result, selected: selectedDeleteIds).canClean else { return }
        let idsToDelete = selectedDeleteIds

        isDeleting = true
        Task {
            do {
                let deletedCount = try await scannerService.deleteAssets(groups: result.groups, selected: idsToDelete,
                                                                          network: includeICloudDownloads)
                await MainActor.run {
                    isDeleting = false
                    selectedDeleteIds.removeAll()
                    var updated = result
                    updated.groups = result.groups.compactMap { group in
                        let remaining = group.items.filter { !idsToDelete.contains($0.id) }
                        guard remaining.count >= 2 else { return nil }
                        return DuplicateGroup(contentHash: group.contentHash, items: remaining)
                    }
                    scanResult = updated
                    AppHaptics.success()
                    noticeMood = .success
                    alertMessage = "已将 \(deletedCount) 项移入系统相册的「最近删除」。"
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
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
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
            Text(ByteCountFormatter.string(fromByteCount: descriptor.fileSize, countStyle: .file))
                .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            Button(action: onPreview) {
                HStack(spacing: 4) {
                    Image(systemName: descriptor.isVideo ? "play.circle.fill" : "eye")
                    Text("预览")
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(MediaTheme.teal)
                .frame(width: 118, height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("预览 \(descriptor.fileName)")
        }
        .task(id: descriptor.id) {
            #if DEBUG && targetEnvironment(simulator)
            if SimulatorGallery.tab != nil && !SimulatorAlbumFixture.runScan {
                thumbnail = SimulatorAlbumFixture.image()
                return
            }
            #endif
            thumbnail = nil
            let loaded = await Self.loadThumbnail(for: descriptor.id, targetSize: CGSize(width: 300, height: 300))
            guard !Task.isCancelled else { return }
            thumbnail = loaded
        }
    }

    private func formattedDate(_ date: Date?) -> String {
        guard let date else { return "未知日期" }
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm"
        return df.string(from: date)
    }

    private static func loadThumbnail(for localId: String, targetSize: CGSize) async -> UIImage? {
        let fetched = HistoryLibrary.fetch([localId])
        guard let asset = fetched.firstObject else { return nil }

        return await withCheckedContinuation { continuation in
            let options = PHImageRequestOptions()
            options.version = .current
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
