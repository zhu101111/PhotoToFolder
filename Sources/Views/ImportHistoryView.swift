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

struct ImportHistoryView: View {
    @State private var batches: [ImportBatch] = []
    @State private var loading = true

    var body: some View {
        List {
            if loading {
                ProgressView("正在读取导入记录…")
            } else if batches.isEmpty {
                Text("暂无从文件夹导入相册的记录")
            } else {
                Section {
                    ForEach(batches) { batch in
                        NavigationLink {
                            ImportBatchView(batch: batch)
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Label(batch.folder, systemImage: "folder")
                                Text("\(batch.date.formatted(date: .numeric, time: batch.legacy ? .omitted : .standard)) · \(batch.records.count) 项")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                } footer: {
                    Text("仅列出本机保存的成功导入记录。旧版记录按同一天、同名文件夹合并。")
                }
            }
        }
        .navigationTitle("导入记录")
        .task {
            batches = await Task.detached {
                ImportBatch.grouped(Array(ImportSyncManifestStore.load().records.values))
            }.value
            loading = false
        }
    }
}

private struct ImportBatchView: View {
    let batch: ImportBatch
    @State private var query = ""
    @State private var available: Set<String>?
    @State private var preview: PHAsset?
    @State private var creating = false
    @State private var confirm = false
    @State private var message: String?

    private var filtered: [ImportSyncRecord] {
        batch.records.filter { query.isEmpty || $0.relativePath.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        List {
            if let available {
                let records = filtered
                let ids = Set(records.map(\.assetLocalIdentifier)).intersection(available)
                Section {
                    Button("将当前可用的 \(ids.count) 项集中到新相簿") { confirm = true }
                        .disabled(ids.isEmpty || creating)
                        .confirmationDialog("新建相簿并添加这 \(ids.count) 项？", isPresented: $confirm, titleVisibility: .visible) {
                            Button("新建相簿") { collect(ids) }
                        } message: {
                            Text("在系统照片中创建相簿，引用已有照片和视频，不会复制或删除原件。")
                        }
                } footer: {
                    Text("共 \(records.count) 条记录。可按子文件夹或文件名筛选。")
                }
                ForEach(records, id: \.fingerprintKey) { record in
                    let id = record.assetLocalIdentifier
                    Button {
                        preview = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
                        if preview == nil { message = "该项目已删除或无访问权限。" }
                    } label: {
                        HStack {
                            if available.contains(id) { HistoryThumbnail(id: id) }
                            VStack(alignment: .leading, spacing: 4) {
                                Text(record.relativePath).foregroundStyle(.primary)
                                Text(available.contains(id) ? record.importedAt.formatted() : "已删除或无访问权限")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .disabled(!available.contains(id))
                }
            } else {
                ProgressView("正在核对相册…")
            }
        }
        .navigationTitle(batch.folder)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "子文件夹或文件名")
        .task {
            let ids = batch.records.map(\.assetLocalIdentifier)
            available = await Task.detached {
                let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
                return Set((0..<assets.count).map { assets.object(at: $0).localIdentifier })
            }.value
        }
        .fullScreenCover(isPresented: Binding(get: { preview != nil }, set: { if !$0 { preview = nil } })) {
            if let preview { HistoryPreview(asset: preview) }
        }
        .alert("导入记录", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("确定") {}
        } message: { Text(message ?? "") }
    }

    private func collect(_ ids: Set<String>) {
        creating = true
        let title = "\(batch.folder) · \(batch.date.formatted(date: .numeric, time: .shortened))"
        Task {
            defer { creating = false }
            let assets = PHAsset.fetchAssets(withLocalIdentifiers: Array(ids), options: nil)
            guard assets.count == ids.count else {
                message = "相册内容已变化，请返回后重新打开记录。"
                return
            }
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    let request = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title)
                    request.addAssets(assets)
                }
                message = "已将 \(ids.count) 项加入相簿「\(title)」。"
            } catch {
                message = error.localizedDescription
            }
        }
    }
}

private struct HistoryThumbnail: View {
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
            image = await PhotoLibraryService().fetchThumbnail(forAssetId: id, targetSize: CGSize(width: 160, height: 160))
        }
    }
}

private struct HistoryPreview: View {
    let asset: PHAsset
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
            .toolbar { Button("关闭") { dismiss() } }
            .task {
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
