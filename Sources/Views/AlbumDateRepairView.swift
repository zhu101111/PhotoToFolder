import Photos
import SwiftUI

struct AlbumDateRepairView: View {
    @State private var albums: [AlbumItem] = []
    #if DEBUG && targetEnvironment(simulator)
    @State private var albumID = SimulatorGallery.shows("dates-ready") ? "trip" : ""
    #else
    @State private var albumID = ""
    #endif
    @State private var loading = true
    @State private var limited = false
    @State private var weChatOnly = true
    @State private var result: AlbumDateRepair.Scan?
    @State private var selected = Set<String>()
    @State private var lastChanges: [AlbumDateChange] = []
    @State private var query = ""
    @State private var scanning = false
    @State private var scanTask: Task<Void, Never>?
    @State private var saving = false
    @State private var messageMood: DumplingMood = .paused
    @State private var message: String?
    @State private var pending: Confirmation?

    private struct Confirmation: Identifiable {
        let id = UUID()
        let items: [AlbumDateChange]
        let undo: Bool
    }

    private var rows: [AlbumDateChange] {
        let items = result?.items ?? []
        return query.isEmpty ? items : items.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    private var resultsList: some View {
        List {
            ToolIntroduction(kind: .dates, title: "从文件名恢复日期", detail: "先对照拍摄时间，再勾选要修正的项目。", running: scanning || saving)
            if loading {
                PetLine(mood: .working, text: "正在读取相簿…", symbol: "calendar")
            } else if albums.isEmpty {
                Text("没有可访问的相簿。请在系统设置中允许访问照片。")
            } else {
                controls
                if let message { PetLine(mood: messageMood, text: message).font(.callout).foregroundStyle(.secondary) }
                if !lastChanges.isEmpty {
                    Section {
                        Button("撤销上次修正（\(lastChanges.count) 项）") {
                            pending = Confirmation(items: lastChanges, undo: true)
                        }
                    } footer: {
                        Text("可恢复上一批的原日期。离开此页或再次修正后，当前撤销记录会清除。")
                    }.disabled(scanning || saving)
                }
                if let result { candidates(result) }
            }
        }
        .mediaListBackground()
    }

    var body: some View {
        VStack(spacing: 0) {
            resultsList
            if saving {
                PetLine(mood: .working, text: "正在更新相册…", symbol: "calendar").frame(maxWidth: .infinity).padding().background(.bar)
            } else if !selected.isEmpty {
                Button {
                    pending = Confirmation(items: rows.filter { selected.contains($0.id) }, undo: false)
                } label: {
                    Text("修正所选 \(selected.count) 项").frame(maxWidth: .infinity)
                }
                .buttonStyle(MediaActionStyle()).padding(.horizontal, 16).padding(.vertical, 10)
                .actionBarSurface().overlay(alignment: .top) { MediaHairlineDivider() }
            }
        }
        .navigationTitle("修正相册时间")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(saving)
        .task {
            #if DEBUG && targetEnvironment(simulator)
            if SimulatorGallery.shows("dates-ready") {
                albums = SimulatorGallery.albums
                let item = AlbumDateChange(id: "sample", name: "mmexport1720000000.jpg",
                    previous: Date(timeIntervalSince1970: 1730000000),
                    proposed: Date(timeIntervalSince1970: 1720000000), isVideo: false)
                result = AlbumDateRepair.Scan(items: [item], checked: 86)
                selected = [item.id]
                loading = false
                return
            }
            #endif
            let access = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            limited = access == .limited
            if access == .authorized || limited {
                albums = await Task.detached { PhotoLibraryService().fetchAlbums() }.value
            }
            loading = false
        }
        .onDisappear { scanTask?.cancel() }
        .onChange(of: albumID) { _ in resetResults() }
        .onChange(of: weChatOnly) { _ in resetResults() }
        .onChange(of: query) { _ in selected.removeAll() }
        .alert(item: $pending) { action in
            let verb = action.undo ? "恢复原时间" : "修正时间"
            let text = action.undo ? "将恢复上一批 \(action.items.count) 项的原相册日期。" :
                "将用文件名推算的日期修改 \(action.items.count) 项。文件名可能是保存时间，请确认它比当前日期更准确。"
            return Alert(title: Text(verb + "？"),
                         message: Text(text + "\n更改会影响所有相簿，并可能同步到其他设备。不会删除项目或修改来源文件。"),
                         primaryButton: .default(Text(verb)) { apply(action) },
                         secondaryButton: .cancel(Text("取消")))
        }
    }

    private var controls: some View {
        Section {
            Picker("检查相簿", selection: $albumID) {
                Text("请选择").tag("")
                ForEach(albums) { album in
                    Text("\(album.title)（\(album.assetCount)）").tag(album.id)
                }
            }
            .pickerStyle(.menu)
            .disabled(scanning || saving)
            Toggle("只检查微信文件名", isOn: $weChatOnly).disabled(scanning || saving)
            if scanning {
                HStack {
                    PetLine(mood: .working, text: "正在核对文件名…", symbol: "calendar")
                    Spacer()
                    Button("取消") { scanTask?.cancel() }
                }
            } else {
                Button(result == nil ? "检查时间" : "重新检查") { startScan() }
                    .disabled(albumID.isEmpty || saving)
            }
        } header: {
            MediaSectionTitle("检查范围")
        } footer: {
            Text((limited ? "仅检查已授权项目。" : "") +
                 "只列出文件名日期比相册日期早至少 24 小时的可编辑项目。日期按本地时区显示。检查不会修改相册。")
        }
    }

    @ViewBuilder private func candidates(_ scan: AlbumDateRepair.Scan) -> some View {
        let visible = rows
        Section {
            if scan.items.isEmpty {
                Text("没有找到符合条件的项目")
            } else {
                TextField("按文件名或时间戳搜索", text: $query)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                if visible.isEmpty { Text("没有匹配的文件名") }
                else {
                    Button(selected.count == visible.count ? "取消全选" : "全选当前结果（\(visible.count) 项）") {
                        selected = selected.count == visible.count ? [] : Set(visible.map(\.id))
                    }
                    ForEach(visible) { item in
                        Button {
                            if !selected.insert(item.id).inserted { selected.remove(item.id) }
                        } label: {
                            HStack(spacing: 12) {
                                HistoryThumbnail(id: item.id)
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(item.name).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                                    Text("当前  " + item.previous.formatted(date: .numeric, time: .standard))
                                        .foregroundStyle(.secondary)
                                    Text("建议  " + item.proposed.formatted(date: .numeric, time: .standard))
                                        .foregroundStyle(Color.accentColor)
                                }.font(.caption.monospacedDigit())
                                Spacer(minLength: 0)
                                Image(systemName: selected.contains(item.id) ? "checkmark.circle.fill" : "circle")
                                    .font(.title3)
                            }.padding(.vertical, 3)
                        }
                    }
                }
            }
        } header: {
            Text("已检查 \(scan.checked) 项 · 待核对 \(scan.items.count) 项")
        } footer: {
            Text("建议时间来自文件名，可能与实际拍摄时间不同。请先核对再勾选。修改搜索条件会清空勾选。")
        }.disabled(saving)
    }

    private func resetResults() {
        result = nil
        query = ""
        selected.removeAll()
        message = nil
    }

    private func startScan() {
        resetResults()
        scanning = true
        scanTask = Task { @MainActor in
            defer { scanning = false }
            do {
                result = try await AlbumDateRepair.scan(albumID: albumID, weChatOnly: weChatOnly)
            } catch is CancellationError {
                messageMood = .paused
                message = "已取消检查。"
            } catch {
                messageMood = .failure
                message = "相簿不可用，请检查权限后重试。"
            }
        }
    }

    private func apply(_ action: Confirmation) {
        saving = true
        Task { @MainActor in
            defer { saving = false }
            do {
                try await AlbumDateRepair.apply(action.items, undo: action.undo)
                lastChanges = action.undo ? [] : action.items
                if action.undo {
                    resetResults()
                    messageMood = .success
                    message = "已恢复 \(action.items.count) 项的原日期。"
                } else {
                    let ids = Set(action.items.map(\.id))
                    result?.items.removeAll { ids.contains($0.id) }
                    selected.removeAll()
                    query = ""
                    messageMood = .success
                    message = "已修正 \(ids.count) 项。请在系统相册按拍摄日期查看。"
                }
            } catch AlbumDateRepair.Failure.changed {
                messageMood = .failure
                message = "相册内容或权限已变化，未提交修改。请重新检查。"
            } catch {
                messageMood = .failure
                message = "系统未完成修改，请检查相册权限或稍后重试。"
            }
        }
    }
}
