import SwiftUI

enum ToolboxItem: String, CaseIterable, Identifiable {
    case player, cleanup, brokenMedia, organize, dates, converter, live, scramble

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
        case .brokenMedia: return "损坏媒体清理"
        case .organize: return "按时间整理"
        case .dates: return "修正相册时间"
        case .converter: return "视频转格式"
        case .live: return "实况工坊"
        case .scramble: return "图片混淆"
        }
    }

    var subtitle: String {
        switch self {
        case .player: return "浏览文件夹，接着上次的进度播放"
        case .cleanup: return "对比重复照片和视频"
        case .brokenMedia: return "清理打不开或残缺的图/视频"
        case .organize: return "按各自年份与月份归档"
        case .dates: return "从文件名还原日期"
        case .converter: return "将视频转为 MP4"
        case .live: return "合成、拆分与 GIF"
        case .scramble: return "小番茄混淆与解混淆"
        }
    }

    var symbol: String {
        switch self {
        case .player: return "play.rectangle.fill"
        case .cleanup: return "square.on.square"
        case .brokenMedia: return "exclamationmark.triangle"
        case .organize: return "folder.badge.gearshape"
        case .dates: return "calendar.badge.clock"
        case .converter: return "film"
        case .live: return "livephoto"
        case .scramble: return "square.grid.3x3"
        }
    }

    var motion: MediaMotion {
        switch self {
        case .player: return .player
        case .cleanup: return .duplicates
        case .brokenMedia: return .diagnostics
        case .organize: return .copy
        case .dates: return .dates
        case .converter: return .converter
        case .live: return .live
        case .scramble: return .scramble
        }
    }

    func pinned(in items: [Self]) -> String {
        ([self] + items.filter { $0 != self }).map(\.rawValue).joined(separator: ",")
    }

    @ViewBuilder var destination: some View {
        switch self {
        case .player: FolderVideoPlayerView()
        case .cleanup: DuplicatePhotosCleanerView()
        case .brokenMedia: BrokenMediaCleanerView()
        case .organize: FolderTimeOrganizerView()
        case .dates: AlbumDateRepairView()
        case .converter: VideoConverterView()
        case .live: LivePhotoStudioView()
        case .scramble: ImageScramblerView()
        }
    }
}

struct ToolboxView: View {
    @AppStorage("toolbox.order.v1") private var saved = ""
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var editing = false
    @State private var didSave = false
    #if DEBUG && targetEnvironment(simulator)
    @State private var path = SimulatorGallery.tools
    #else
    @State private var path: [ToolboxItem] = []
    #endif

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var savedFeedback: UUID?
    @State private var draft: [ToolboxItem] = []

    var body: some View {
        let items = ToolboxItem.ordered(saved)
        NavigationStack(path: $path) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 15) {
                    if let first = items.first { tile(first, featured: true) }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12),
                                             count: typeSize >= .xxLarge ? 1 : 2), spacing: 12) {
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
                    MediaSectionTitle("记录与维护").padding(.top, 10)
                    VStack(spacing: 0) {
                        NavigationLink { ImportHistoryView() } label: {
                            utility("导入记录与撤销", kind: .history)
                        }
                        MediaHairlineDivider().padding(.leading, 64)
                        NavigationLink { DiagnosticsView() } label: {
                            utility("诊断日志", kind: .diagnostics)
                        }
                    }.mediaSurface(cornerRadius: MediaRadius.lg)
                }
                .buttonStyle(SubtleRowButtonStyle())
                .frame(maxWidth: 660)
                .padding(.horizontal, 20).padding(.vertical, 18)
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
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        AppHaptics.selection()
                        draft = items
                        editing = true
                    } label: {
                        Label("排序", systemImage: "arrow.up.arrow.down")
                            .labelStyle(.titleAndIcon).font(.subheadline.weight(.medium))
                    }
                }
            }
            .navigationDestination(for: ToolboxItem.self) { $0.destination }
            .sheet(isPresented: $editing, onDismiss: {
                if didSave { savedFeedback = UUID(); didSave = false }
            }) {
                NavigationStack {
                    List {
                        Section {
                            ForEach(draft) { item in
                                Label(item.name, systemImage: item.symbol).foregroundStyle(item.motion.color)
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
            if featured {
                MediaBanner(kind: item.motion, title: item.name, detail: item.subtitle,
                            action: item == .player ? "打开媒体库" : "打开工具")
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top) {
                        ZStack {
                            RoundedRectangle(cornerRadius: MediaRadius.md, style: .continuous)
                                .fill(item.motion.color.opacity(scheme == .dark ? 0.14 : 0.09))
                                .overlay(
                                    RoundedRectangle(cornerRadius: MediaRadius.md, style: .continuous)
                                        .strokeBorder(item.motion.color.opacity(scheme == .dark ? 0.22 : 0.14), lineWidth: 0.65)
                                )
                            MotionIcon(kind: item.motion, size: 46)
                        }
                        .frame(width: 56, height: 56)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(MediaTheme.muted.opacity(0.70))
                            .padding(.top, 4)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.name)
                            .font(.headline)
                            .foregroundStyle(MediaTheme.ink)
                        Text(item.subtitle)
                            .font(.caption)
                            .foregroundStyle(MediaTheme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .multilineTextAlignment(.leading)
                .padding(.horizontal, 15)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity, minHeight: 142, alignment: .topLeading)
                .mediaSurface(cornerRadius: MediaRadius.lg)
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(SubtlePressButtonStyle())
    }

    private func utility(_ title: String, kind: MediaMotion) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(kind.color.opacity(scheme == .dark ? 0.14 : 0.09))
                MotionIcon(kind: kind, size: 32)
            }
            .frame(width: 40, height: 40)
            Text(title)
                .font(.body.weight(.medium))
                .foregroundStyle(MediaTheme.ink)
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption2.weight(.bold))
                .foregroundStyle(MediaTheme.muted.opacity(0.75))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .contentShape(Rectangle())
    }
}
