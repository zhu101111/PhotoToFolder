import AVKit
import SwiftUI
import UIKit

struct FolderMediaBrowserView: View {
    let title: String
    let rootFolderURL: URL
    let files: [ScannedMediaFile]
    let importedFileIds: Set<String>
    let relocateFileIds: Set<String>
    let relocateSourcesByFileId: [String: String]
    let conflictFileIds: Set<String>
    let livePhotoCompanionsByFileId: [String: ScannedMediaFile]
    let destinationMode: ImportDestinationMode
    let onImportFiles: ([ScannedMediaFile]) -> Void

    init(
        title: String,
        rootFolderURL: URL,
        files: [ScannedMediaFile],
        importedFileIds: Set<String> = [],
        relocateFileIds: Set<String> = [],
        relocateSourcesByFileId: [String: String] = [:],
        conflictFileIds: Set<String> = [],
        livePhotoCompanionsByFileId: [String: ScannedMediaFile] = [:],
        destinationMode: ImportDestinationMode = .photoLibrary,
        initialShowOnlyIncompatible: Bool = false,
        initialShowOnlyLivePhotos: Bool = false,
        onImportFiles: @escaping ([ScannedMediaFile]) -> Void
    ) {
        self.title = title
        self.rootFolderURL = rootFolderURL
        self.files = files
        self.importedFileIds = importedFileIds
        self.relocateFileIds = relocateFileIds
        self.relocateSourcesByFileId = relocateSourcesByFileId
        self.conflictFileIds = conflictFileIds
        self.livePhotoCompanionsByFileId = livePhotoCompanionsByFileId
        self.destinationMode = destinationMode
        self.onImportFiles = onImportFiles
        self._showOnlyIncompatible = State(initialValue: initialShowOnlyIncompatible)
        self._showOnlyLivePhotos = State(initialValue: initialShowOnlyLivePhotos)
    }

    @Environment(\.dismiss) private var dismiss

    @State private var filter: MediaFilterMode = .all
    @State private var showOnlyPending: Bool = false
    @State private var showOnlyIncompatible: Bool = false
    @State private var showOnlyLivePhotos: Bool = false
    @State private var isSelecting: Bool = false
    @State private var selectedIds: Set<String> = []
    @State private var previewingIndex: Int?
    @State private var pendingLivePhotoReminder: LivePhotoSelectionReminder?

    private let columns = [
        GridItem(.adaptive(minimum: 100, maximum: 174), spacing: 5)
    ]

    private var isFolderSyncMode: Bool {
        destinationMode == .destinationFolder
    }

    private var actionVerb: String {
        isFolderSyncMode ? "复制" : "导入"
    }

    private var hasAnyAlreadyImportedInList: Bool {
        files.contains { importedFileIds.contains($0.id) }
    }

    private var hasAnyIncompatibleVideoInList: Bool {
        files.contains { $0.isVideo && ($0.needsAppleTranscode || MediaFileClassifier.isExtendedVideoExtension($0.fileURL)) }
    }

    private func isLivePhotoOrCandidate(_ file: ScannedMediaFile) -> Bool {
        file.isLivePhoto || livePhotoCompanionsByFileId[file.id] != nil
    }

    private var hasAnyLivePhotoInList: Bool {
        files.contains(where: isLivePhotoOrCandidate)
    }

    private var hasPairedLivePhotoInList: Bool {
        files.contains(where: \.isLivePhoto)
    }

    private var livePhotoCountInCurrentFilter: Int {
        filesByMediaKind.filter(isLivePhotoOrCandidate).count
    }

    private var incompatibleCountInCurrentFilter: Int {
        filesByMediaKind.filter {
            $0.isVideo && ($0.needsAppleTranscode || MediaFileClassifier.isExtendedVideoExtension($0.fileURL))
        }.count
    }

    private var filesByMediaKind: [ScannedMediaFile] {
        switch filter {
        case .all:
            return files
        case .photosOnly:
            return files.filter(\.isPhoto)
        case .videosOnly:
            return files.filter(\.isVideo)
        }
    }

    private var filteredFiles: [ScannedMediaFile] {
        var list = filesByMediaKind
        if showOnlyPending {
            list = list.filter { !importedFileIds.contains($0.id) }
        }
        if showOnlyIncompatible {
            list = list.filter {
                $0.isVideo && ($0.needsAppleTranscode || MediaFileClassifier.isExtendedVideoExtension($0.fileURL))
            }
        }
        if showOnlyLivePhotos {
            list = list.filter(isLivePhotoOrCandidate)
        }
        return list
    }

    private var selectedFilesInCurrentView: [ScannedMediaFile] {
        guard isSelecting, !selectedIds.isEmpty else { return [] }
        return filteredFiles.filter { selectedIds.contains($0.id) }
    }

    private var missingLivePhotoHintsForSelection: [LivePhotoCompanionHint] {
        guard isSelecting else { return [] }
        return PhotoImportService.findMissingLivePhotoCompanions(
            in: selectedFilesInCurrentView,
            companionMap: livePhotoCompanionsByFileId
        )
    }

    private var visibleMissingCompanionIds: [String] {
        let visibleSet = Set(filteredFiles.map(\.id))
        return missingLivePhotoHintsForSelection
            .map(\.companionFile.id)
            .filter { visibleSet.contains($0) }
    }

    private var pendingCountInCurrentFilter: Int {
        filesByMediaKind.filter { !importedFileIds.contains($0.id) }.count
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
                        Text(isSelecting ? "共 \(filteredFiles.count) 项 · 点左上角预览" : "共 \(filteredFiles.count) 项 · 点缩略图预览")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .lineLimit(1)

                        Spacer()

                        if isSelecting {
                            Button(selectedIds.count == filteredFiles.count && !filteredFiles.isEmpty ? "取消全选" : "全选") {
                                if selectedIds.count == filteredFiles.count {
                                    selectedIds.removeAll()
                                } else {
                                    selectedIds = Set(filteredFiles.map(\.id))
                                }
                            }
                            .font(.caption.weight(.medium))
                        }
                    }

                    if hasAnyLivePhotoInList || hasAnyIncompatibleVideoInList || hasAnyAlreadyImportedInList {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                if hasAnyLivePhotoInList {
                                    Button {
                                        AppHaptics.selection()
                                        withAnimation(.easeInOut(duration: 0.16)) {
                                            showOnlyLivePhotos.toggle()
                                        }
                                    } label: {
                                        HStack(spacing: 4) {
                                            Image(systemName: "livephoto")
                                                .font(.caption)
                                            Text("\(hasPairedLivePhotoInList ? "实况" : "可配实况")(\(livePhotoCountInCurrentFilter))")
                                                .font(.caption.weight(.medium).monospacedDigit())
                                        }
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 4)
                                        .foregroundStyle(showOnlyLivePhotos ? Color.white : Color.orange)
                                        .background(
                                            showOnlyLivePhotos ? Color.orange : Color.orange.opacity(0.14),
                                            in: Capsule()
                                        )
                                    }
                                    .buttonStyle(SubtlePressButtonStyle())
                                }

                                if hasAnyIncompatibleVideoInList {
                                    Button {
                                        AppHaptics.selection()
                                        withAnimation(.easeInOut(duration: 0.16)) {
                                            showOnlyIncompatible.toggle()
                                        }
                                    } label: {
                                        HStack(spacing: 4) {
                                            Image(systemName: "film.stack")
                                                .font(.caption)
                                            Text("需转码(\(incompatibleCountInCurrentFilter))")
                                                .font(.caption.weight(.medium).monospacedDigit())
                                        }
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 4)
                                        .foregroundStyle(showOnlyIncompatible ? Color.white : Color.indigo)
                                        .background(
                                            showOnlyIncompatible ? Color.indigo : Color.indigo.opacity(0.13),
                                            in: Capsule()
                                        )
                                    }
                                    .buttonStyle(SubtlePressButtonStyle())
                                }

                                if hasAnyAlreadyImportedInList {
                                    Button {
                                        AppHaptics.selection()
                                        withAnimation(.easeInOut(duration: 0.16)) {
                                            showOnlyPending.toggle()
                                        }
                                    } label: {
                                        HStack(spacing: 4) {
                                            Image(systemName: showOnlyPending ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                                                .font(.caption)
                                            Text("仅看新增(\(pendingCountInCurrentFilter))")
                                                .font(.caption.weight(.medium).monospacedDigit())
                                        }
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 4)
                                        .foregroundStyle(showOnlyPending ? Color.white : Color.accentColor)
                                        .background(
                                            showOnlyPending ? Color.accentColor : Color.accentColor.opacity(0.12),
                                            in: Capsule()
                                        )
                                    }
                                    .buttonStyle(SubtlePressButtonStyle())
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(MediaTheme.canvas)

                Divider()

                if filteredFiles.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: showOnlyPending ? "checkmark.circle" : "photo.on.rectangle.angled")
                            .font(.system(size: 40))
                            .foregroundStyle(showOnlyPending ? Color.green : Color.secondary)
                        Text(showOnlyPending ? "当前分类下的文件均已存在于目标中" : "此分类下没有文件")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(MediaTheme.surface)
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 4) {
                            ForEach(Array(filteredFiles.enumerated()), id: \.element.id) { index, file in
                                LocalMediaGridCell(
                                    file: file,
                                    rootFolderURL: rootFolderURL,
                                    isSelecting: isSelecting,
                                    isSelected: selectedIds.contains(file.id),
                                    isAlreadyImported: importedFileIds.contains(file.id),
                                    isRelocate: relocateFileIds.contains(file.id),
                                    isConflict: conflictFileIds.contains(file.id),
                                    livePhotoCompanion: livePhotoCompanionsByFileId[file.id],
                                    onTap: {
                                        if isSelecting {
                                            AppHaptics.selection()
                                            withAnimation(.spring(response: 0.2, dampingFraction: 0.76)) {
                                                toggleSelection(file.id)
                                            }
                                        } else {
                                            AppHaptics.lightTap()
                                            previewingIndex = index
                                        }
                                    }
                                )
                                .accessibilityLabel(file.fileURL.lastPathComponent)
                                .accessibilityIdentifier("import.file")
                                .overlay(alignment: .topLeading) {
                                    if isSelecting && !file.isOtherFile {
                                        MediaPreviewButton(isVideo: file.isVideo) {
                                            previewingIndex = index
                                        }
                                        .accessibilityIdentifier("import.preview")
                                    }
                                }
                            }
                        }
                        .padding(6)
                    }
                    .background(MediaTheme.surface)
                }

                bottomBar
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        dismiss()
                    }
                }

                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(isSelecting ? "完成" : "选择") {
                        isSelecting.toggle()
                        if !isSelecting {
                            selectedIds.removeAll()
                        }
                    }
                    .disabled(!isSelecting && filteredFiles.isEmpty)
                    .accessibilityIdentifier("import.select")
                }
            }
        }
        .fullScreenCover(
            isPresented: Binding(
                get: { previewingIndex != nil },
                set: { if !$0 { previewingIndex = nil } }
            )
        ) {
            if let startIndex = previewingIndex, !filteredFiles.isEmpty {
                LocalMediaFullScreenViewer(
                    files: filteredFiles,
                    initialIndex: min(startIndex, filteredFiles.count - 1),
                    rootFolderURL: rootFolderURL,
                    importedFileIds: importedFileIds,
                    relocateFileIds: relocateFileIds,
                    relocateSourcesByFileId: relocateSourcesByFileId,
                    conflictFileIds: conflictFileIds,
                    livePhotoCompanionsByFileId: livePhotoCompanionsByFileId,
                    isFolderSyncMode: isFolderSyncMode,
                    actionVerb: actionVerb,
                    onImportResolved: { resolvedFiles in
                        previewingIndex = nil
                        dismiss()
                        if !resolvedFiles.isEmpty {
                            onImportFiles(resolvedFiles)
                        }
                    }
                )
            }
        }
        .alert(
            pendingLivePhotoReminder?.title ?? "",
            isPresented: Binding(
                get: { pendingLivePhotoReminder != nil },
                set: { if !$0 { pendingLivePhotoReminder = nil } }
            ),
            presenting: pendingLivePhotoReminder
        ) { reminder in
            Button(reminder.primaryButtonTitle) {
                let merged = PhotoImportService.mergeWithLivePhotoCompanions(
                    selectedFiles: reminder.selectedFiles,
                    companionMap: livePhotoCompanionsByFileId,
                    mergeIntoLivePhotos: !isFolderSyncMode
                )
                pendingLivePhotoReminder = nil
                dismiss()
                if !merged.isEmpty {
                    onImportFiles(merged)
                }
            }
            Button(reminder.secondaryButtonTitle) {
                let raw = reminder.selectedFiles
                pendingLivePhotoReminder = nil
                dismiss()
                if !raw.isEmpty {
                    onImportFiles(raw)
                }
            }
            Button("取消", role: .cancel) {
                pendingLivePhotoReminder = nil
            }
        } message: { reminder in
            Text(reminder.message)
        }
        .onChange(of: filter) { _ in
            selectedIds.removeAll()
        }
        .onChange(of: showOnlyPending) { _ in
            selectedIds.removeAll()
        }
        .onChange(of: showOnlyIncompatible) { _ in
            selectedIds.removeAll()
        }
        .onChange(of: showOnlyLivePhotos) { _ in
            selectedIds.removeAll()
        }
    }

    private var bottomBar: some View {
        VStack(spacing: 0) {
            if isSelecting && !missingLivePhotoHintsForSelection.isEmpty {
                Divider()
                HStack(spacing: 8) {
                    Image(systemName: "livephoto")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.orange)
                    Text("有 \(missingLivePhotoHintsForSelection.count) 项存在同名实况配对文件")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer()
                    if !visibleMissingCompanionIds.isEmpty {
                        Button("补选配对") {
                            AppHaptics.selection()
                            withAnimation(.easeInOut(duration: 0.16)) {
                                for companionId in visibleMissingCompanionIds {
                                    selectedIds.insert(companionId)
                                }
                            }
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color.orange, in: Capsule())
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 7)
                .background(Color.orange.opacity(0.10))
            }

            Divider()
            HStack(spacing: 12) {
                if isSelecting {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("已选 \(selectedIds.count) 项")
                            .font(.subheadline.weight(.semibold))
                            .monospacedDigit()
                        Text("精准\(actionVerb)勾选的文件")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Button {
                        AppHaptics.mediumAction()
                        let chosen = filteredFiles.filter { selectedIds.contains($0.id) }
                        requestImport(for: chosen)
                    } label: {
                        Text("\(actionVerb)所选")
                            .font(.headline)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(MediaActionStyle())
                    .disabled(selectedIds.isEmpty)
                    .accessibilityIdentifier("import.selected")
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(title)")
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Text("共 \(filteredFiles.count) 项 · \(formattedBytes(filteredFiles.reduce(0) { $0 + $1.fileSize }))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }

                    Spacer()

                    Button {
                        AppHaptics.mediumAction()
                        requestImport(for: filteredFiles)
                    } label: {
                        Text(showOnlyPending ? "\(actionVerb)新增" : "\(actionVerb)本组")
                            .font(.headline)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(MediaActionStyle())
                    .disabled(filteredFiles.isEmpty)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .actionBarSurface()
    }

    private func requestImport(for chosen: [ScannedMediaFile]) {
        guard !chosen.isEmpty else { return }
        if let reminder = PhotoImportService.makeLivePhotoSelectionReminder(
            for: chosen,
            companionMap: livePhotoCompanionsByFileId,
            isFolderSyncMode: isFolderSyncMode
        ) {
            pendingLivePhotoReminder = reminder
            return
        }
        dismiss()
        onImportFiles(chosen)
    }

    private func toggleSelection(_ id: String) {
        if selectedIds.contains(id) {
            selectedIds.remove(id)
        } else {
            selectedIds.insert(id)
        }
    }

    private func formattedBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

// MARK: - Grid Cell

private struct LocalMediaGridCell: View {
    let file: ScannedMediaFile
    let rootFolderURL: URL
    let isSelecting: Bool
    let isSelected: Bool
    let isAlreadyImported: Bool
    let isRelocate: Bool
    let isConflict: Bool
    let livePhotoCompanion: ScannedMediaFile?
    let onTap: () -> Void

    @State private var thumbnail: UIImage?
    @State private var duration: TimeInterval?

    var body: some View {
        Button(action: onTap) {
            Color(.tertiarySystemFill)
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    if file.isOtherFile {
                        VStack(spacing: 4) {
                            Image(systemName: "doc.fill")
                                .font(.title2)
                                .foregroundStyle(.secondary)
                            Text(file.fileURL.pathExtension.uppercased())
                                .font(.caption2.weight(.semibold).monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .padding(6)
                    } else if let thumbnail {
                        Image(uiImage: thumbnail)
                            .resizable()
                            .scaledToFill()
                            .transition(.opacity.animation(.easeOut(duration: 0.16)))
                    } else {
                        Image(systemName: file.isVideo ? "video.fill" : "photo")
                            .foregroundStyle(.secondary)
                    }
                }
                .clipped()
                .overlay(alignment: .topTrailing) {
                    if isAlreadyImported {
                        HStack(spacing: 2) {
                            Image(systemName: "checkmark")
                                .font(.system(size: 8, weight: .bold))
                            Text("已有")
                        }
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.green.opacity(0.86), in: Capsule())
                        .padding(5)
                    } else if isRelocate {
                        HStack(spacing: 2) {
                            Image(systemName: "arrow.triangle.swap")
                                .font(.system(size: 8, weight: .bold))
                            Text("归位")
                        }
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.purple.opacity(0.88), in: Capsule())
                        .padding(5)
                    } else if isConflict {
                        Text("同名差异")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.9), in: Capsule())
                            .padding(5)
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if file.isVideo {
                        let needsTranscode = file.needsAppleTranscode || MediaFileClassifier.isExtendedVideoExtension(file.fileURL)
                        let hasLiveCompanion = livePhotoCompanion != nil
                        HStack(spacing: 3) {
                            Image(systemName: hasLiveCompanion ? "livephoto" : "play.fill")
                                .font(.system(size: hasLiveCompanion ? 9 : 8))
                            if hasLiveCompanion {
                                Text("实况短片")
                                    .font(.system(size: 9, weight: .bold))
                                    .lineLimit(1)
                            } else if needsTranscode {
                                Text("需转码·\(file.fileURL.pathExtension.uppercased())")
                                    .font(.system(size: 9, weight: .bold))
                                    .lineLimit(1)
                            }
                            if let duration {
                                Text(formatDuration(duration))
                            }
                        }
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(
                            hasLiveCompanion
                                ? Color.orange.opacity(0.90)
                                : (needsTranscode ? Color.indigo.opacity(0.88) : Color.black.opacity(0.6)),
                            in: Capsule()
                        )
                        .padding(5)
                    } else if file.isLivePhoto || livePhotoCompanion != nil {
                        HStack(spacing: 3) {
                            Image(systemName: "livephoto")
                                .font(.system(size: 9))
                            Text(file.isLivePhoto ? "实况" : "可配实况")
                        }
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.88), in: Capsule())
                        .padding(5)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if isSelecting {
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
        .task(id: file.id) {
            guard !file.isOtherFile else { return }
            let meta = await LocalMediaThumbnailService.shared.loadThumbnail(
                for: file,
                rootFolderURL: rootFolderURL
            )
            thumbnail = meta.thumbnail
            duration = meta.duration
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

// MARK: - Full-Screen Image & Video Previewer

private struct LocalMediaFullScreenViewer: View {
    let files: [ScannedMediaFile]
    let rootFolderURL: URL
    let importedFileIds: Set<String>
    let relocateFileIds: Set<String>
    let relocateSourcesByFileId: [String: String]
    let conflictFileIds: Set<String>
    let livePhotoCompanionsByFileId: [String: ScannedMediaFile]
    let isFolderSyncMode: Bool
    let actionVerb: String
    let onImportResolved: ([ScannedMediaFile]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var currentIndex: Int
    @State private var hasSecurityAccess = false
    @State private var pendingLivePhotoReminder: LivePhotoSelectionReminder?

    init(
        files: [ScannedMediaFile],
        initialIndex: Int,
        rootFolderURL: URL,
        importedFileIds: Set<String>,
        relocateFileIds: Set<String>,
        relocateSourcesByFileId: [String: String],
        conflictFileIds: Set<String>,
        livePhotoCompanionsByFileId: [String: ScannedMediaFile],
        isFolderSyncMode: Bool,
        actionVerb: String,
        onImportResolved: @escaping ([ScannedMediaFile]) -> Void
    ) {
        self.files = files
        self.rootFolderURL = rootFolderURL
        self.importedFileIds = importedFileIds
        self.relocateFileIds = relocateFileIds
        self.relocateSourcesByFileId = relocateSourcesByFileId
        self.conflictFileIds = conflictFileIds
        self.livePhotoCompanionsByFileId = livePhotoCompanionsByFileId
        self.isFolderSyncMode = isFolderSyncMode
        self.actionVerb = actionVerb
        self.onImportResolved = onImportResolved
        self._currentIndex = State(initialValue: initialIndex)
    }

    private var currentFile: ScannedMediaFile {
        files[min(max(0, currentIndex), files.count - 1)]
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                TabView(selection: $currentIndex) {
                    ForEach(Array(files.enumerated()), id: \.element.id) { idx, file in
                        Group {
                            if file.isOtherFile {
                                VStack(spacing: 12) {
                                    Image(systemName: "doc.fill")
                                        .font(.system(size: 56))
                                        .foregroundStyle(.white.opacity(0.75))
                                    Text(file.fileURL.lastPathComponent)
                                        .font(.headline)
                                        .foregroundStyle(.white)
                                        .multilineTextAlignment(.center)
                                        .padding(.horizontal, 24)
                                    Text("非媒体文件（支持增量复制到目标文件夹）")
                                        .font(.caption)
                                        .foregroundStyle(.white.opacity(0.65))
                                }
                            } else if file.isVideo {
                                LocalVideoPreviewPlayer(
                                    fileURL: file.fileURL,
                                    rootFolderURL: rootFolderURL,
                                    fileSize: file.fileSize,
                                    needsTranscode: file.needsAppleTranscode || MediaFileClassifier.isExtendedVideoExtension(file.fileURL),
                                    isActive: idx == currentIndex
                                )
                            } else {
                                LocalZoomableImageView(
                                    fileURL: file.fileURL,
                                    rootFolderURL: rootFolderURL
                                )
                            }
                        }
                        .tag(idx)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
            }
            .onChange(of: currentIndex) { _ in
                AppHaptics.selection()
            }
            .navigationTitle("\(currentIndex + 1) / \(files.count)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        dismiss()
                    }
                    .accessibilityIdentifier("import.closePreview")
                }

                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("\(actionVerb)此项") {
                        if let reminder = PhotoImportService.makeLivePhotoSelectionReminder(
                            for: [currentFile],
                            companionMap: livePhotoCompanionsByFileId,
                            isFolderSyncMode: isFolderSyncMode
                        ) {
                            pendingLivePhotoReminder = reminder
                        } else {
                            onImportResolved([currentFile])
                        }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    HStack(spacing: 6) {
                        if importedFileIds.contains(currentFile.id) {
                            Label("目标已有", systemImage: "checkmark.circle.fill")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.green.opacity(0.85), in: Capsule())
                        } else if relocateFileIds.contains(currentFile.id) {
                            Label("原地归位", systemImage: "arrow.triangle.swap")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.purple.opacity(0.9), in: Capsule())
                        } else if conflictFileIds.contains(currentFile.id) {
                            Label("同名差异", systemImage: "exclamationmark.triangle.fill")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.9), in: Capsule())
                        } else {
                            Text("新增")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(MediaTheme.action.opacity(0.9), in: Capsule())
                        }
                        if currentFile.isLivePhoto {
                            Label("实况", systemImage: "livephoto")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.85), in: Capsule())
                        } else if livePhotoCompanionsByFileId[currentFile.id] != nil {
                            Label("可配实况", systemImage: "livephoto")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.85), in: Capsule())
                        } else if currentFile.isVideo && (currentFile.needsAppleTranscode || MediaFileClassifier.isExtendedVideoExtension(currentFile.fileURL)) {
                            Text("原格式不兼容 · \(currentFile.fileURL.pathExtension.uppercased())")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.indigo.opacity(0.9), in: Capsule())
                        }
                        Text(currentFile.fileURL.lastPathComponent)
                            .font(.caption.monospaced())
                            .foregroundStyle(.white.opacity(0.85))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    if let pairedVideoURL = currentFile.pairedVideoURL {
                        Text("已配对短片：\(pairedVideoURL.lastPathComponent)（导入相册后合成为实况）")
                            .font(.caption2)
                            .foregroundStyle(Color.orange.opacity(0.95))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    } else if let companion = livePhotoCompanionsByFileId[currentFile.id] {
                        let companionKind = companion.isVideo ? "配对短片" : "配对照片"
                        Text("同目录有\(companionKind)：\(companion.fileURL.lastPathComponent)（合并\(actionVerb)可保留实况）")
                            .font(.caption2)
                            .foregroundStyle(Color.orange.opacity(0.95))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    if let oldRelPath = relocateSourcesByFileId[currentFile.id] {
                        Text("将直接从目标「\(oldRelPath)」同盘移入（不重拷）")
                            .font(.caption2)
                            .foregroundStyle(Color.purple.opacity(0.95))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    HStack(spacing: 28) {
                        Button {
                            if currentIndex > 0 { currentIndex -= 1 }
                        } label: {
                            Image(systemName: "chevron.left.circle.fill")
                                .font(.title2)
                        }
                        .disabled(currentIndex <= 0)

                        Text(ByteCountFormatter.string(fromByteCount: currentFile.fileSize, countStyle: .file))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.75))

                        Button {
                            if currentIndex < files.count - 1 { currentIndex += 1 }
                        } label: {
                            Image(systemName: "chevron.right.circle.fill")
                                .font(.title2)
                        }
                        .disabled(currentIndex >= files.count - 1)
                    }
                    .foregroundStyle(.white)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity)
                .background(.ultraThinMaterial)
                .environment(\.colorScheme, .dark)
            }
        }
        .alert(
            pendingLivePhotoReminder?.title ?? "",
            isPresented: Binding(
                get: { pendingLivePhotoReminder != nil },
                set: { if !$0 { pendingLivePhotoReminder = nil } }
            ),
            presenting: pendingLivePhotoReminder
        ) { reminder in
            Button(reminder.primaryButtonTitle) {
                let merged = PhotoImportService.mergeWithLivePhotoCompanions(
                    selectedFiles: reminder.selectedFiles,
                    companionMap: livePhotoCompanionsByFileId,
                    mergeIntoLivePhotos: !isFolderSyncMode
                )
                pendingLivePhotoReminder = nil
                onImportResolved(merged)
            }
            Button(reminder.secondaryButtonTitle) {
                let raw = reminder.selectedFiles
                pendingLivePhotoReminder = nil
                onImportResolved(raw)
            }
            Button("取消", role: .cancel) {
                pendingLivePhotoReminder = nil
            }
        } message: { reminder in
            Text(reminder.message)
        }
        .onAppear {
            hasSecurityAccess = rootFolderURL.startAccessingSecurityScopedResource()
        }
        .onDisappear {
            if hasSecurityAccess {
                rootFolderURL.stopAccessingSecurityScopedResource()
                hasSecurityAccess = false
            }
        }
    }
}

struct LocalVideoPreviewPlayer: View {
    let fileURL: URL
    let rootFolderURL: URL
    let fileSize: Int64
    let needsTranscode: Bool
    let isActive: Bool

    @State private var player: AVPlayer?
    @State private var transcodeProgress: VideoTranscodeProgress?
    @State private var didConvertForPreview: Bool = false
    @State private var statusHint: String = "正在加载视频…"
    @State private var errorMessage: String?
    @State private var retryToken: Int = 0

    var body: some View {
        ZStack(alignment: .top) {
            if let player {
                VideoPlayer(player: player)
                    .ignoresSafeArea(edges: .horizontal)

                if didConvertForPreview {
                    HStack(spacing: 5) {
                        Image(systemName: "wand.and.stars")
                            .font(.caption2)
                        Text("原视频手机不兼容 · 已通过内置 FFmpeg 转换预览")
                            .font(.caption2.weight(.medium))
                    }
                    .foregroundStyle(.white.opacity(0.92))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.indigo.opacity(0.82), in: Capsule())
                    .padding(.top, 12)
                }
            } else if let errorMessage {
                VStack(spacing: 12) {
                    Image(systemName: "film.stack")
                        .font(.system(size: 44))
                        .foregroundStyle(.white.opacity(0.75))
                    Text("无法预览该视频")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.72))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                    Button("重试转换") {
                        retryToken += 1
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 14) {
                    if let tp = transcodeProgress, let fraction = tp.fraction {
                        Image(systemName: "film.stack")
                            .font(.system(size: 36))
                            .foregroundStyle(.indigo)
                        Text(tp.phase.rawValue)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                        ProgressView(value: fraction)
                            .progressViewStyle(.linear)
                            .tint(.indigo)
                            .frame(maxWidth: 240)
                        Text(tp.formattedSummary)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.8))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                    } else {
                        ProgressView()
                            .tint(.white)
                            .scaleEffect(1.15)
                        Text(transcodeProgress?.phase.rawValue ?? statusHint)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.85))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: "\(fileURL.path)#\(isActive)#\(retryToken)") {
            guard isActive else {
                player?.pause()
                return
            }
            if let existing = player {
                existing.play()
                return
            }

            errorMessage = nil
            transcodeProgress = nil
            didConvertForPreview = false
            statusHint = needsTranscode
                ? "正在用内置 FFmpeg 分析编码并转换以便播放…"
                : "正在加载视频…"

            let didAccess = rootFolderURL.startAccessingSecurityScopedResource()
            defer {
                if didAccess {
                    rootFolderURL.stopAccessingSecurityScopedResource()
                }
            }

            do {
                let playableURL = try await VideoTranscoderService.preparePlayablePreviewURL(
                    for: fileURL,
                    fileSize: fileSize,
                    onProgress: { tp in
                        Task { @MainActor in
                            transcodeProgress = tp
                        }
                    }
                )
                guard !Task.isCancelled else { return }
                didConvertForPreview = (playableURL != fileURL)
                transcodeProgress = nil
                let newPlayer = AVPlayer(url: playableURL)
                player = newPlayer
                newPlayer.play()
            } catch {
                guard !Task.isCancelled else { return }
                transcodeProgress = nil
                errorMessage = error.localizedDescription
            }
        }
        .onDisappear {
            player?.pause()
            player = nil
        }
    }
}

struct LocalZoomableImageView: View {
    let fileURL: URL
    let rootFolderURL: URL

    @State private var image: UIImage?
    @State private var loadFailed = false
    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .accessibilityLabel("原图预览")
                    .accessibilityIdentifier("preview.photo")
                    .scaleEffect(scale)
                    .gesture(
                        MagnificationGesture()
                            .onChanged { value in
                                scale = min(5.0, max(1.0, lastScale * value))
                            }
                            .onEnded { _ in
                                lastScale = scale
                            }
                    )
                    .onTapGesture(count: 2) {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            if scale > 1.01 {
                                scale = 1.0
                                lastScale = 1.0
                            } else {
                                scale = 2.5
                                lastScale = 2.5
                            }
                        }
                    }
            } else if loadFailed {
                Text("无法读取原图，请检查文件夹访问权限").foregroundStyle(.white)
            } else {
                ProgressView()
                    .tint(.white)
            }
        }
        .task(id: fileURL) {
            loadFailed = false
            scale = 1.0
            lastScale = 1.0
            image = await LocalMediaThumbnailService.shared.loadFullScreenImage(
                for: fileURL,
                rootFolderURL: rootFolderURL
            )
            loadFailed = image == nil
        }
    }
}
