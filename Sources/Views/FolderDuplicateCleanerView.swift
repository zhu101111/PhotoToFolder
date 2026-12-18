import SwiftUI
import UIKit

struct FolderDuplicateCleanerView: View {
    @Binding var isDeleting: Bool

    @State private var visibleGroups = 40
    @State private var mode: FolderDuplicateScanner.Mode = .exact
    @State private var folder: URL?
    @State private var previewAccess: URL?
    @State private var preview: FolderDuplicateScanner.Item?
    @State private var showFolderPicker = false
    @State private var scan: FolderDuplicateScanner.Scan?
    @State private var selected: Set<String> = []
    @State private var scanTask: Task<Void, Never>?
    @State private var isStopping = false
    @State private var confirmCleanup = false
    @State private var noticeMood: DumplingMood = .failure
    @State private var message: String?

    private var hasGroupWithoutKeeper: Bool {
        scan?.groups.contains { group in
            group.items.allSatisfy { selected.contains($0.id) }
        } ?? false
    }

    var body: some View {
        List {
            ToolIntroduction(kind: .duplicates, title: "比对文件夹", detail: "可查找重复文件、缩略图和视频首帧。", running: scanTask != nil)
            Section {
                Button {
                    showFolderPicker = true
                } label: {
                    Label(folder?.lastPathComponent ?? "选取文件夹", systemImage: "folder")
                }
                .disabled(scanTask != nil || isDeleting)
                .accessibilityHint("打开文件 App 选择扫描位置")

                Picker("查重方式", selection: $mode) {
                    ForEach(FolderDuplicateScanner.Mode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(scanTask != nil || isDeleting)
                .onChange(of: mode) { _ in
                    scan = nil
                    selected.removeAll()
                }

                if scanTask != nil {
                    HStack {
                        Dumpling(mood: isStopping ? .paused : .working, size: 44, symbol: "magnifyingglass")
                        Text(isStopping ? "正在停止…" : "正在扫描并核验内容…")
                        Spacer()
                        Button("停止") {
                            stopScan()
                        }
                        .disabled(isStopping)
                    }
                } else {
                    Button {
                        startScan()
                    } label: {
                        Label(scan == nil ? "扫描重复文件" : "重新扫描", systemImage: "magnifyingglass")
                    }
                    .disabled(folder == nil || isDeleting)
                }
            } header: {
                Text("扫描位置")
            } footer: {
                Text(mode == .firstFrame ? "将视频第一帧与图片并排比较。核对后勾选缩略图，视频始终保留。" : mode == .exact
                    ? "扫描文件夹及子文件夹内内容完全相同的照片和视频。"
                    : "匹配同一照片的缩略图和高清图。查看预览后手动勾选小图，保留高清版本。")
            }

            if let scan {
                summary(scan)
                ForEach(scan.groups.prefix(visibleGroups)) { group in
                    if group.isResized, let folder {
                        resizedPhotoGroup(group, folder: folder)
                    } else {
                        duplicateGroup(group)
                    }
                }
                if scan.groups.count > visibleGroups {
                    Button("显示更多结果") { visibleGroups += 40 }
                }
            }
        }
        .listStyle(.insetGrouped).mediaListBackground()
        .safeAreaInset(edge: .bottom) {
            if let scan, !scan.groups.isEmpty {
                cleanupBar
            }
        }
        .sheet(isPresented: $showFolderPicker) {
            FolderPicker { url in
                folder = url
                scan = nil
                selected.removeAll()
                showFolderPicker = false
            }
        }
        .fullScreenCover(item: $preview, onDismiss: {
            previewAccess?.stopAccessingSecurityScopedResource()
            previewAccess = nil
        }) { item in
            if let folder {
                NavigationStack {
                    ZStack {
                        Color.black.ignoresSafeArea()
                        if item.kind == .video {
                            LocalVideoPreviewPlayer(fileURL: item.fileURL, rootFolderURL: folder,
                                fileSize: item.size, needsTranscode: MediaFileClassifier.isExtendedVideoExtension(item.fileURL),
                                isActive: true)
                        } else {
                            LocalZoomableImageView(fileURL: item.fileURL, rootFolderURL: folder)
                        }
                    }
                    .onAppear {
                        if previewAccess == nil && folder.startAccessingSecurityScopedResource() {
                            previewAccess = folder
                        }
                    }
                    .navigationTitle(item.fileURL.lastPathComponent)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") { preview = nil }
                        }
                    }
                }
            }
        }
        .confirmationDialog(
            "永久删除已选副本？",
            isPresented: $confirmCleanup,
            titleVisibility: .visible
        ) {
            Button("永久删除 \(selected.count) 项", role: .destructive) {
                cleanSelected()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(mode == .firstFrame ? "仅永久删除已勾选的图片，保留视频。请确认图片确实是对应视频的缩略图。" : "删除的文件不会进入相册或「文件」的最近删除。每组必须保留至少一份。")
        }
        .petNotice($message, mood: noticeMood, title: "文件夹清理")
        #if DEBUG && targetEnvironment(simulator)
        .onAppear {
            if SimulatorGallery.shows("cleanup-folder") {
                folder = SimulatorGallery.folder
                scan = SimulatorGallery.folderScan
                selected = Set(SimulatorGallery.folderScan.groups.prefix(3).map { $0.items[1].id })
            }
        }
        #endif
        .onDisappear { scanTask?.cancel() }
    }

    private func summary(_ scan: FolderDuplicateScanner.Scan) -> some View {
        Section("扫描结果") {
            PetLine(mood: .success, text: "扫描完成", symbol: "checkmark")
            if scan.groups.isEmpty {
                Label(mode == .firstFrame ? "没有找到与视频首帧匹配的图片" : mode == .exact ? "没有找到完全相同的文件" : "没有找到疑似同图的不同尺寸版本", systemImage: "checkmark.circle")
            } else {
                Text(mode == .exact
                    ? "发现 \(scan.groups.count) 组重复文件"
                    : "发现 \(scan.groups.count) 组疑似匹配，请对照预览")
                if mode == .exact {
                    Button("选中每组的多余副本") {
                        selected = Set(scan.groups.flatMap { $0.items.dropFirst().map(\.id) })
                    }
                    .disabled(isDeleting)
                }
                if !selected.isEmpty {
                    Button("取消全部勾选") { selected.removeAll() }
                        .disabled(isDeleting)
                }
            }

            Text("发现 \(scan.checkedCount) 个媒体文件")
                .foregroundStyle(.secondary)
            if scan.skippedCount > 0 {
                Text("跳过 \(scan.skippedCount) 项，包括无法读取、空文件或可能属于实况照片配对的文件。")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func duplicateGroup(_ group: FolderDuplicateScanner.Group) -> some View {
        Section {
            ForEach(group.items) { item in
                Button {
                    AppHaptics.selection()
                    if selected.contains(item.id) {
                        selected.remove(item.id)
                    } else {
                        selected.insert(item.id)
                    }
                } label: {
                    let marked = selected.contains(item.id)
                    Label {
                        Text(item.relativePath)
                            .foregroundStyle(.primary)
                    } icon: {
                        Image(systemName: marked ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(marked ? Color.accentColor : Color.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .accessibilityAddTraits(marked ? .isSelected : [])
                }
                .disabled(isDeleting)
                .swipeActions(edge: .trailing) {
                    Button("预览") { preview = item }
                }
            }
        } header: {
            let size = ByteCountFormatter.string(fromByteCount: group.items[0].size, countStyle: .file)
            Text("\(group.items.count) 份相同文件 · 每份 \(size)")
        }
    }

    private func resizedPhotoGroup(_ group: FolderDuplicateScanner.Group, folder: URL) -> some View {
        Section(group.isFrameMatch ? "视频首帧与疑似缩略图" : "疑似同图 · 不同尺寸") {
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 16) {
                    ForEach(group.items) { item in
                        let keep = item.id == group.id
                        let marked = selected.contains(item.id)
                        VStack(alignment: .leading, spacing: 5) {
                            Button {
                                preview = item
                            } label: {
                                ComparisonThumbnail(folder: folder, fileURL: item.fileURL, isVideo: item.kind == .video)
                                    .overlay(alignment: .bottomTrailing) {
                                        Image(systemName: item.kind == .video ? "play.fill" : "arrow.up.left.and.arrow.down.right")
                                            .font(.caption).foregroundStyle(.white)
                                            .padding(7).background(.black.opacity(0.6), in: Circle()).padding(5)
                                    }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(item.kind == .video ? "播放视频" : "查看大图")
                            let sizeText = ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file)
                            let resolutionText = group.resolutions[item.id] ?? ""
                            Text(resolutionText.isEmpty ? sizeText : "\(resolutionText) · \(sizeText)")
                                .font(.caption.monospacedDigit())
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                            Text(item.relativePath)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .truncationMode(.middle)

                            if keep {
                                Label(group.isFrameMatch ? "保留视频" : "保留高清图", systemImage: "checkmark.shield")
                                    .font(.caption.weight(.medium))
                            } else {
                                Button {
                                    AppHaptics.selection()
                                    if marked {
                                        selected.remove(item.id)
                                    } else {
                                        selected.insert(item.id)
                                    }
                                } label: {
                                    Label(marked ? "已选清理" : "选中清理", systemImage: marked ? "checkmark.circle.fill" : "circle")
                                        .font(.subheadline)
                                }
                                .buttonStyle(.borderless)
                                .disabled(isDeleting)
                            }
                        }
                        .frame(width: 128, alignment: .leading)
                        .padding(.vertical, 4)
                    }
                }
            }
        }
    }

    private var cleanupBar: some View {
        HStack {
            Text(hasGroupWithoutKeeper ? "每组须保留至少一份" : "已选 \(selected.count) 项")
                .font(.subheadline)
            Spacer()
            Button(isDeleting ? "清理中…" : "清理选中项", role: .destructive) {
                confirmCleanup = true
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .disabled(selected.isEmpty || hasGroupWithoutKeeper || isDeleting)
        }
        .padding()
        .actionBarSurface()
    }

    private func startScan() {
        guard let folder, scanTask == nil else { return }
        scan = nil
        selected.removeAll()
        isStopping = false

        visibleGroups = 40
        let scanMode = mode
        let worker = Task.detached(priority: .userInitiated) {
            try FolderDuplicateScanner.scan(folder: folder, mode: scanMode)
        }
        scanTask = Task {
            defer {
                scanTask = nil
                isStopping = false
            }
            do {
                let result = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: {
                    worker.cancel()
                }
                try Task.checkCancellation()
                scan = result
            } catch is CancellationError {
                // Leave the existing folder selected so the scan can be restarted.
            } catch {
                noticeMood = .failure
                message = "扫描失败。请确认该文件夹可访问后重试。\n\(error.localizedDescription)"
            }
        }
    }

    private func stopScan() {
        isStopping = true
        scanTask?.cancel()
    }

    private func cleanSelected() {
        guard let folder, let scan, !isDeleting, !hasGroupWithoutKeeper, !selected.isEmpty else { return }
        isDeleting = true
        let selection = selected
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                FolderDuplicateScanner.clean(folder: folder, groups: scan.groups, selected: selection)
            }.value
            self.scan = nil
            selected.removeAll()
            isDeleting = false
            noticeMood = .outcome(succeeded: result.removedCount, failed: result.skippedCount)
            message = result.skippedCount == 0
                ? "已永久删除 \(result.removedCount) 个重复文件。"
                : "已删除 \(result.removedCount) 项，跳过 \(result.skippedCount) 项。文件可能已变更、无法访问或属于实况照片配对，请重新扫描。"
        }
    }
}

private struct ComparisonThumbnail: View {
    let folder: URL
    let fileURL: URL
    let isVideo: Bool

    @State private var image: UIImage?
    @State private var finished = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8)
                .fill(Color(.tertiarySystemFill))
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else if finished {
                Text("轻点打开原文件").font(.caption).foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
        }
        .frame(width: 128, height: 112)
        .task(id: fileURL) {
            finished = false
            image = nil
            let root = folder
            let source = fileURL
            let video = isVideo
            let result = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                let access = root.startAccessingSecurityScopedResource()
                defer { if access { root.stopAccessingSecurityScopedResource() } }
                var output: UIImage?
                var error: NSError?
                NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &error) { url in
                    if video {
                        if let frame = try? FolderDuplicateScanner.firstFrame(at: url) {
                            output = UIImage(cgImage: frame)
                        }
                    } else {
                        output = LocalMediaThumbnailService.shared.downsampleImage(at: url, maxPixelSize: 320)
                    }
                }
                return output
            }.value
            guard !Task.isCancelled else { return }
            image = result
            finished = true
            if result == nil { Diagnostics.record(video ? "视频首帧预览失败" : "图片预览失败") }
        }
    }
}
