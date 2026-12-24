import AVKit
import Photos
import SwiftUI

struct ImportBatch: Identifiable {
    let id: String
    let records: [ImportSyncRecord]

    var folder: String { records[0].folderName }
    var date: Date { records[0].importedAt }
    var legacy: Bool { records[0].batchID == nil }

    static func grouped(_ records: [ImportSyncRecord]) -> [Self] {
        let calendar = Calendar.current
        let groups = Dictionary(grouping: records) { record in
            record.batchID?.uuidString ?? "old:\(calendar.startOfDay(for: record.importedAt).timeIntervalSince1970):\(record.folderName)"
        }
        return groups.map { key, values in
            Self(id: key, records: values.sorted { $0.importedAt > $1.importedAt })
        }.sorted { $0.date > $1.date }
    }
}

@MainActor
private final class HistoryModel: ObservableObject {
    @Published var batches: [ImportBatch] = []
    @Published var available = Set<String>()
    @Published var fullAccess = false
    @Published var loading = true
    @Published var working = false
    @Published var messageMood: DumplingMood = .paused
    @Published var message: String?
    @Published var failure: String?
    let scope: UUID?
    private var generation = 0

    init(scope: UUID? = nil) { self.scope = scope }

    func refresh() async {
        generation += 1
        let request = generation
        let filter = scope
        do {
            let snapshot = try await Task.detached {
                let manifest = try ImportSyncManifestStore.checkedLoad()
                let records = manifest.records.values.filter { filter == nil || $0.batchID == filter }
                let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
                let ids = Set(records.map(\.assetLocalIdentifier))
                let visible = status == .authorized || status == .limited ? HistoryLibrary.visible(ids) : Set<String>()
                let full = status == .authorized && PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized
                return (ImportBatch.grouped(records), visible, full)
            }.value
            guard request == generation else { return }
            (batches, available, fullAccess) = snapshot
            failure = nil
        } catch {
            guard request == generation else { return }
            failure = "读取记录失败，请下拉重试。"
            fullAccess = false
        }
        loading = false
    }

    func undo(_ plan: ImportUndoPlan, done: @escaping () -> Void) {
        guard !working else { return }
        working = true
        Task {
            defer { working = false }
            do {
                let remaining = try await plan.execute()
                await refresh()
                if remaining > 0 {
                    messageMood = .partial
                    message = "还有 \(remaining) 项仍在相册，已保留对应记录。请刷新核对后重试。"
                } else {
                    AppHaptics.success()
                    messageMood = .success
                    message = plan.available.isEmpty ? "已清理 \(plan.records.count) 条记录，未删除照片或视频。" :
                    "已将 \(plan.available.count) 项移入「最近删除」，清理了 \(plan.records.count) 条记录。"
                }
                NotificationCenter.default.post(name: .importHistoryChanged, object: nil)
                done()
            } catch {
                await refresh()
                messageMood = .paused
                message = (error as? ImportUndoError)?.errorDescription ?? "撤销已中止，请刷新后重试。"
            }
        }
    }
}

extension Notification.Name {
    static let importHistoryChanged = Notification.Name("PhotoToFolder.importHistoryChanged")
}

private extension ImportBatch {
    func plan(_ visible: Set<String>, selected: Set<String>? = nil) -> ImportUndoPlan? {
        guard let batchID = records.first?.batchID else { return nil }
        let chosen = records.filter { selected?.contains($0.assetLocalIdentifier) ?? true }
        guard !chosen.isEmpty else { return nil }
        return ImportUndoPlan(batchID: batchID, records: chosen, wholeBatch: chosen.count == records.count,
                              available: Set(chosen.map(\.assetLocalIdentifier)).intersection(visible))
    }
}

private extension View {
    func undoPrompt(_ plan: Binding<ImportUndoPlan?>, model: HistoryModel,
                    done: @escaping () -> Void = {}) -> some View {
        alert(item: plan) { value in
            let missing = value.records.count - value.available.count
            let title = value.available.isEmpty ? "仅清理记录" : (value.wholeBatch ? "撤销本次导入" : "撤销所选")
            let detail = value.available.isEmpty
                ? "相册中未找到这 \(missing) 项。只移除对应导入记录，不删除任何文件。"
                : "将把本次导入且仍在相册中的 \(value.available.count) 项移入系统「最近删除」（30 天内可恢复），并移除对应导入记录。原文件夹文件不受影响。"
                    + (missing > 0 ? "\n另有 \(missing) 项未找到，只清理对应记录。" : "")
                    + "\n这些项目也会从其他相簿和同步的设备中移除。"
            let folder = value.records.first?.folderName ?? ""
            let scope = value.wholeBatch ? "整批，含继续导入和重试" : "仅已勾选项目"
            return Alert(title: Text(title + "？"), message: Text("「\(folder)」· \(scope)\n" + detail),
                         primaryButton: .destructive(Text(title)) { model.undo(value, done: done) },
                         secondaryButton: .cancel(Text("取消")))
        }
    }
}

private struct HistoryNotice: View {
    @ObservedObject var model: HistoryModel

    var body: some View {
        if model.working { PetLine(mood: .working, text: "正在处理，请稍候…", symbol: "arrow.uturn.backward") }
        if let failure = model.failure { PetLine(mood: .failure, text: failure).foregroundStyle(.red) }
        if let message = model.message {
            Button { model.message = nil } label: {
                HStack {
                    PetLine(mood: model.messageMood, text: message).foregroundStyle(.primary)
                    Spacer()
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
            }
        }
        if !model.loading && !model.fullAccess && model.failure == nil {
            Text("仅显示可访问的项目。撤销前，请在系统设置中允许访问所有照片。")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}

private struct BatchSummary: View {
    let batch: ImportBatch
    let visible: Set<String>
    let full: Bool

    var body: some View {
        let count = batch.records.reduce(0) { $0 + (visible.contains($1.assetLocalIdentifier) ? 1 : 0) }
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "folder.fill").font(.title2).foregroundStyle(Color.accentColor)
                .padding(10).background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 5) {
                Text(batch.folder).font(.headline)
                Text(batch.date.formatted(date: .numeric, time: batch.legacy ? .omitted : .shortened)
                     + (batch.legacy ? " · 旧版合并记录" : ""))
                    .font(.caption).foregroundStyle(.secondary)
                Text("记录 \(batch.records.count) 项 · 可用 \(count)" +
                     (full && count < batch.records.count ? " · 未找到 \(batch.records.count - count)" : ""))
                    .font(.subheadline.monospacedDigit())
            }
        }.padding(.vertical, 5)
    }
}

struct ImportHistoryView: View {
    @StateObject private var model = HistoryModel()
    @State private var plan: ImportUndoPlan?

    var body: some View {
        List {
            ToolIntroduction(kind: .history, title: "按批次核对", detail: "打开记录查看详情，左滑可管理整批导入。", running: model.loading || model.working)
            HistoryNotice(model: model)
            if model.loading { PetLine(mood: .working, text: "正在核对导入记录…") }
            else if model.batches.isEmpty && model.failure == nil { Text("暂无导入记录") }
            else {
                Section {
                    ForEach(model.batches) { batch in
                        NavigationLink {
                            ImportBatchView(model: model, batchID: batch.id)
                        } label: {
                            BatchSummary(batch: batch, visible: model.available, full: model.fullAccess)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if model.fullAccess, let candidate = batch.plan(model.available) {
                                Button(candidate.available.isEmpty ? "仅清理记录" : "撤销本次导入", role: .destructive) {
                                    plan = candidate
                                }
                            }
                        }
                    }
                } footer: {
                    Text("下拉可重新核对相册。旧版按日期和文件夹合并，无法准确区分批次，仅供查看和整理。")
                }
            }
        }
        .mediaListBackground()
        .navigationTitle("导入记录")
        .disabled(model.working)
        .refreshable { await model.refresh() }
        .task { await model.refresh() }
        .undoPrompt($plan, model: model)
    }
}

struct ImportResultActions: View {
    @StateObject private var model: HistoryModel
    @State private var plan: ImportUndoPlan?

    init(batchID: UUID) {
        _model = StateObject(wrappedValue: HistoryModel(scope: batchID))
    }

    var body: some View {
        Section("本批记录（含继续导入和重试）") {
            HistoryNotice(model: model)
            if model.loading { PetLine(mood: .working, text: "正在核对相册…") }
            else if let batch = model.batches.first {
                NavigationLink("查看本批记录（\(batch.records.count) 项）") { ImportBatchView(model: model, batchID: batch.id) }
                if model.fullAccess, let candidate = batch.plan(model.available) {
                    Button(candidate.available.isEmpty ? "仅清理记录" : "撤销本次导入", role: .destructive) {
                        plan = candidate
                    }
                }
            } else if model.failure == nil && model.message == nil {
                Text("本次记录已清理")
            }
        }
        .disabled(model.working)
        .task { await model.refresh() }
        .undoPrompt($plan, model: model)
    }
}

private struct ImportBatchView: View {
    @ObservedObject var model: HistoryModel
    let batchID: String
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var selected = Set<String>()
    @State private var selecting = false
    @State private var plan: ImportUndoPlan?
    @State private var preview: PhotoLibraryPreview.Target?
    @State private var creating = false
    @State private var confirm = false
    @State private var message: String?

    private var batch: ImportBatch? { model.batches.first { $0.id == batchID } }

    var body: some View {
        List {
            HistoryNotice(model: model)
            if let batch {
                Section { BatchSummary(batch: batch, visible: model.available, full: model.fullAccess) }
                contents(batch)
            } else if model.failure == nil { Text("本次记录已清理") }
        }
        .disabled(model.working || creating)
        .mediaListBackground()
        .navigationTitle("导入详情")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(model.working)
        .refreshable { await model.refresh() }
        .searchable(text: $query, prompt: "搜索子文件夹或文件名")
        .onChange(of: query) { _ in selected.removeAll() }
        .undoPrompt($plan, model: model) {
            selected.removeAll()
            selecting = false
            if batch == nil { dismiss() }
        }
        .fullScreenCover(item: $preview) { PhotoLibraryPreview(target: $0) }
        .alert("导入记录", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("确定") {}
        } message: { Text(message ?? "") }
    }

    @ViewBuilder private func contents(_ batch: ImportBatch) -> some View {
        let records = batch.records.filter { query.isEmpty || $0.relativePath.localizedCaseInsensitiveContains(query) }
        let ids = Set(records.map(\.assetLocalIdentifier)).intersection(model.available)
        Section {
            if !selecting {
                Button("将可用的 \(ids.count) 项集中到新相簿") { confirm = true }
                    .disabled(ids.isEmpty)
                    .confirmationDialog("将这 \(ids.count) 项加入新相簿？", isPresented: $confirm, titleVisibility: .visible) {
                        Button("新建相簿") { collect(ids, batch: batch) }
                    } message: { Text("引用已有照片和视频，不会复制或删除原件。") }
            }
            if !batch.legacy && model.fullAccess {
                Button(selecting ? "取消选择" : "选择部分项目") {
                    selected.removeAll()
                    selecting.toggle()
                }
                if selecting {
                    Button("撤销所选（\(selected.count) 项）", role: .destructive) {
                        plan = batch.plan(model.available, selected: selected)
                    }.disabled(selected.isEmpty)
                } else if query.isEmpty, let candidate = batch.plan(model.available) {
                    Button(candidate.available.isEmpty ? "仅清理记录" : "撤销本次导入", role: .destructive) {
                        plan = candidate
                    }
                }
            }
        }
        Section("共 \(records.count) 项") {
            ForEach(records, id: \.assetLocalIdentifier) { record in
                row(record)
            }
        }
    }

    private func row(_ record: ImportSyncRecord) -> some View {
        let id = record.assetLocalIdentifier
        let available = model.available.contains(id)
        return HStack {
            Button {
                if selecting {
                    if !selected.insert(id).inserted { selected.remove(id) }
                } else {
                    preview = .init(id: id)
                }
            } label: {
                HStack {
                    if selecting { MediaSelectionMark(selected: selected.contains(id)) }
                    if available { HistoryThumbnail(id: id) }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(record.relativePath).foregroundStyle(.primary)
                        Text(available ? ByteCountFormatter.string(fromByteCount: record.fileSize, countStyle: .file)
                             : (model.fullAccess ? "相册中未找到" : "无法访问"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(SubtleRowButtonStyle())
            .disabled(!available && !selecting)
            .accessibilityAddTraits(selected.contains(id) ? .isSelected : [])
            if selecting && available {
                Button("预览") { preview = .init(id: id) }.buttonStyle(.bordered)
            }
        }
    }

    private func collect(_ ids: Set<String>, batch: ImportBatch) {
        creating = true
        let title = "\(batch.folder) · \(batch.date.formatted(date: .numeric, time: .shortened))"
        Task {
            defer { creating = false }
            let assets = await Task.detached { HistoryLibrary.fetch(ids) }.value
            guard assets.count == ids.count else {
                message = "相册内容已变化，请刷新记录。"
                return
            }
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    let request = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title)
                    request.addAssets(assets)
                }
                message = "已将 \(ids.count) 项加入相簿「\(title)」。"
            } catch { message = "未能新建相簿，请检查相册权限。" }
        }
    }
}

struct HistoryThumbnail: View {
    let id: String
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFill() }
            else { Image(systemName: "photo") }
        }
        .frame(width: 56, height: 56)
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .task(id: id) {
            #if DEBUG && targetEnvironment(simulator)
            if SimulatorGallery.tab != nil { return }
            #endif
            image = await PhotoLibraryService().fetchThumbnail(forAssetId: id, targetSize: CGSize(width: 160, height: 160))
        }
    }
}

struct PhotoLibraryPreview: View {
    struct Target: Identifiable {
        let id: String
    }
    let target: Target
    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var player: AVPlayer?
    @State private var failed = false
    @State private var requestID: PHImageRequestID?

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                if let player { VideoPlayer(player: player) }
                else if let image { Image(uiImage: image).resizable().scaledToFit() }
                else if failed { Text("无法加载预览").foregroundStyle(.white) }
                else { ProgressView().tint(.white) }
            }
            .navigationTitle(player != nil ? "视频预览" : image != nil ? "照片预览" : "预览")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                        .accessibilityIdentifier("preview.close")
                }
            }
            .task(id: target.id) {
                let id = target.id
                #if DEBUG && targetEnvironment(simulator)
                if SimulatorGallery.shows("cleanup-album"), id.hasPrefix("sample-") {
                    image = SimulatorAlbumFixture.image()
                    return
                }
                #endif
                guard let asset = await Task.detached(operation: { HistoryLibrary.fetch([id]).firstObject }).value else {
                    failed = true
                    return
                }
                guard !Task.isCancelled else { return }
                if asset.mediaType == .video {
                    let options = PHVideoRequestOptions()
                    options.isNetworkAccessAllowed = true
                    requestID = PHImageManager.default().requestPlayerItem(forVideo: asset, options: options) { item, _ in
                        Task { @MainActor in
                            if let item { player = AVPlayer(playerItem: item) }
                            else { failed = true }
                        }
                    }
                } else {
                    image = await PhotoLibraryService().fetchThumbnail(forAssetId: asset.localIdentifier, targetSize: CGSize(width: 2000, height: 2000))
                    failed = image == nil
                }
            }
            .onDisappear {
                player?.pause()
                if let requestID { PHImageManager.default().cancelImageRequest(requestID) }
            }
        }
    }
}
