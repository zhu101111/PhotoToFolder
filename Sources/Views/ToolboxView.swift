import SwiftUI

enum ToolboxItem: String, CaseIterable, Identifiable {
    case player, cleanup, dates, converter, live

    var id: String { rawValue }

    static func ordered(_ saved: String) -> [Self] {
        var items: [Self] = []
        for item in saved.split(separator: ",").compactMap({ Self(rawValue: String($0)) }) + allCases {
            if !items.contains(item) { items.append(item) }
        }
        return items
    }

    var name: String {
        switch self {
        case .player: return "本地播放器"
        case .cleanup: return "重复清理"
        case .dates: return "修正相册时间"
        case .converter: return "视频转格式"
        case .live: return "实况工坊"
        }
    }

    var subtitle: String {
        switch self {
        case .player: return "上下滑动切换视频，自动续播"
        case .cleanup: return "找出重复照片和视频"
        case .dates: return "从文件名还原日期"
        case .converter: return "将视频转为 MP4"
        case .live: return "合成或拆分实况照片"
        }
    }

    var symbol: String {
        switch self {
        case .player: return "play.rectangle.fill"
        case .cleanup: return "square.on.square"
        case .dates: return "calendar.badge.clock"
        case .converter: return "film"
        case .live: return "livephoto"
        }
    }

    func pinned(in items: [Self]) -> String {
        ([self] + items.filter { $0 != self }).map(\.rawValue).joined(separator: ",")
    }

    @ViewBuilder var destination: some View {
        switch self {
        case .player: FolderVideoPlayerView()
        case .cleanup: DuplicatePhotosCleanerView()
        case .dates: AlbumDateRepairView()
        case .converter: VideoConverterView()
        case .live: LivePhotoStudioView()
        }
    }
}

struct ToolboxView: View {
    @AppStorage("toolbox.order.v1") private var saved = ""
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var editing = false
    @State private var didSave = false
    @State private var path: [ToolboxItem] = []

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var savedFeedback: UUID?
    @State private var draft: [ToolboxItem] = []

    var body: some View {
        let items = ToolboxItem.ordered(saved)
        NavigationStack(path: $path) {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 12) {
                    HStack {
                        Text("工具箱").font(.title.bold()).accessibilityAddTraits(.isHeader)
                        Spacer()
                        Button {
                            AppHaptics.selection()
                            draft = items
                            editing = true
                        } label: {
                            Label("排序", systemImage: "arrow.up.arrow.down")
                                .font(.subheadline.weight(.medium))
                                .padding(.horizontal, 14).padding(.vertical, 7)
                                .background(Obsidian.panel, in: Capsule())
                                .overlay(Capsule().strokeBorder(.white.opacity(0.13)))
                                .frame(minHeight: 44)
                        }.buttonStyle(SubtlePressButtonStyle())
                    }.padding(.vertical, 6)
                    if let first = items.first { tile(first, featured: true) }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12),
                                             count: typeSize.isAccessibilitySize ? 1 : 2), spacing: 12) {
                        ForEach(Array(items.dropFirst())) { item in
                            tile(item, featured: false)
                                .contextMenu {
                                    Button {
                                        AppHaptics.mediumAction()
                                        saved = item.pinned(in: items)
                                        savedFeedback = UUID()
                                    } label: { Label("置顶为大卡片", systemImage: "pin") }
                                }
                        }
                    }
                    NavigationLink { ImportHistoryView() } label: {
                        utility("导入记录与撤销", symbol: "clock.arrow.circlepath")
                    }
                    NavigationLink { DiagnosticsView() } label: {
                        utility("诊断日志", symbol: "waveform.path.ecg")
                    }
                }
                .buttonStyle(SubtleRowButtonStyle())
                .foregroundStyle(Obsidian.silver)
                .frame(maxWidth: 660)
                .padding(.horizontal, 14).padding(.vertical, 12)
                .frame(maxWidth: .infinity)
                .animation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.82), value: saved)
            }
            .background(MediaBackdrop())
            .overlay(alignment: .top) {
                if let key = savedFeedback {
                    PetCelebration(title: "排序已保存").id(key)
                }
            }
            .navigationTitle("工具箱")
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: ToolboxItem.self) { $0.destination }
            .sheet(isPresented: $editing, onDismiss: {
                if didSave { savedFeedback = UUID(); didSave = false }
            }) {
                NavigationStack {
                    List {
                        Section {
                            ForEach(draft) { item in
                                Label(item.name, systemImage: item.symbol)
                            }
                            .onMove { offsets, target in
                                draft.move(fromOffsets: offsets, toOffset: target)
                                AppHaptics.selection()
                            }
                        } footer: { Text("拖动右侧手柄排序，首项显示为大卡片。也可长按工具卡片置顶。") }
                        Button("恢复默认顺序") {
                            draft = ToolboxItem.allCases
                            AppHaptics.selection()
                        }
                    }
                    .mediaListBackground()
                    .environment(\.editMode, .constant(.active))
                    .navigationTitle("工具排序")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("取消") { editing = false }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") {
                                saved = draft.map(\.rawValue).joined(separator: ",")
                                didSave = true
                                AppHaptics.success()
                                editing = false
                            }
                        }
                    }
                }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
        }
    }

    private func tile(_ item: ToolboxItem, featured: Bool) -> some View {
        Button {
            AppHaptics.lightTap()
            path.append(item)
        } label: {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    if featured {
                        Image(systemName: item == .player ? "play.fill" : item.symbol)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Obsidian.base)
                            .frame(width: 32, height: 32)
                            .background(Obsidian.ice, in: Circle())
                    } else {
                        Image(systemName: item.symbol)
                            .font(.system(size: 30, weight: .regular))
                            .frame(height: 36)
                    }
                    Text(item.name).font(featured ? .title3.bold() : .headline)
                        .padding(.top, 5)
                    Text(item.subtitle).font(.subheadline).foregroundStyle(Obsidian.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: featured && !typeSize.isAccessibilitySize ? 174 : .infinity, alignment: .leading)
                if featured && !typeSize.isAccessibilitySize {
                    Spacer(minLength: 0)
                }
            }
            .multilineTextAlignment(.leading)
            .padding(featured ? 20 : 16)
            .frame(maxWidth: .infinity, minHeight: featured ? 152 : 134, alignment: .leading)
            .background {
                if featured && item == .player {
                    Image("IceFilm").resizable().accessibilityHidden(true)
                        .overlay(Obsidian.base.opacity(typeSize.isAccessibilitySize ? 0.78 : 0.08))
                }
            }
            .icePanel()
        }
        .buttonStyle(SubtlePressButtonStyle())
    }

    private func utility(_ title: String, symbol: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).font(.title3).frame(width: 26)
            Text(title).font(.body.weight(.medium))
            Spacer()
        }.padding(16).icePanel()
    }
}

private extension View {
    func icePanel() -> some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        return background(LinearGradient(colors: [Obsidian.panel, Obsidian.base.opacity(0.3)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
            .background(Obsidian.panel)
            .clipShape(shape)
            .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.19), .white.opacity(0.05)],
                                                       startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.8))
            .contentShape(shape)
    }
}
