import SwiftUI

enum ToolboxItem: String, CaseIterable, Identifiable {
    case player, novel, cleanup, dates, converter, live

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
        case .novel: return "QQ 阅读下载"
        case .cleanup: return "重复清理"
        case .dates: return "修正相册时间"
        case .converter: return "视频转格式"
        case .live: return "实况工坊"
        }
    }

    var subtitle: String {
        switch self {
        case .player: return "上下滑动切换视频，自动续播"
        case .novel: return "搜书名爬取 TXT 与 EPUB"
        case .cleanup: return "找出重复照片和视频"
        case .dates: return "从文件名还原日期"
        case .converter: return "将视频转为 MP4"
        case .live: return "合成或拆分实况照片"
        }
    }

    var symbol: String {
        switch self {
        case .player: return "play.rectangle.fill"
        case .novel: return "book.fill"
        case .cleanup: return "square.on.square"
        case .dates: return "calendar.badge.clock"
        case .converter: return "film"
        case .live: return "livephoto"
        }
    }

    var tint: Color {
        switch self {
        case .player, .cleanup: return Color.accentColor
        case .novel: return .teal
        case .dates: return .indigo
        case .converter: return .blue
        case .live: return Color(red: 0.83, green: 0.42, blue: 0.18)
        }
    }

    @ViewBuilder var destination: some View {
        switch self {
        case .player: FolderVideoPlayerView()
        case .novel: QQNovelDownloaderView()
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
    @State private var path: [ToolboxItem] = []

    var body: some View {
        let items = ToolboxItem.ordered(saved)
        NavigationStack(path: $path) {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 16) {
                    if let first = items.first { tile(first, featured: true) }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14),
                                             count: typeSize.isAccessibilitySize ? 1 : 2), spacing: 14) {
                        ForEach(Array(items.dropFirst())) { item in tile(item, featured: false) }
                    }
                    VStack(spacing: 0) {
                        NavigationLink { StudioHostView() } label: {
                            utility("角色素材联动", symbol: "antenna.radiowaves.left.and.right")
                        }
                        Divider().padding(.leading, 52)
                        NavigationLink { ImportHistoryView() } label: {
                            utility("导入记录与撤销", symbol: "clock.arrow.circlepath")
                        }
                        Divider().padding(.leading, 52)
                        NavigationLink { DiagnosticsView() } label: {
                            utility("诊断日志", symbol: "waveform.path.ecg")
                        }
                    }
                    .buttonStyle(SubtleRowButtonStyle())
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
                }
                .frame(maxWidth: 660)
                .padding(.horizontal, 18).padding(.vertical, 12)
                .frame(maxWidth: .infinity)
            }
            .background(MediaBackdrop())
            .navigationTitle("工具箱")
            .navigationDestination(for: ToolboxItem.self) { $0.destination }
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        AppHaptics.selection()
                        editing = true
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.up.arrow.down")
                            Text("排序")
                        }.font(.subheadline.weight(.medium))
                    }
                }
            }
            .sheet(isPresented: $editing) {
                NavigationStack {
                    List {
                        Section {
                            ForEach(items) { item in
                                Label(item.name, systemImage: item.symbol)
                            }
                            .onMove { offsets, target in
                                var order = items
                                order.move(fromOffsets: offsets, toOffset: target)
                                saved = order.map(\.rawValue).joined(separator: ",")
                                AppHaptics.selection()
                            }
                        } footer: { Text("拖动右侧手柄排序。排在第一位的工具会显示为大卡片。") }
                        Button("恢复默认顺序") { saved = "" }
                    }
                    .mediaListBackground()
                    .environment(\.editMode, .constant(.active))
                    .navigationTitle("工具排序")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { editing = false }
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
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Image(systemName: item.symbol)
                        .font(.system(size: featured ? 25 : 21, weight: .medium))
                        .foregroundStyle(featured ? Color.white : item.tint)
                        .frame(width: 44, height: 44)
                        .background((featured ? Color.white : item.tint).opacity(featured ? 0.16 : 0.1),
                                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    Spacer()
                    Image(systemName: "arrow.up.right").font(.subheadline.weight(.medium))
                        .foregroundStyle(featured ? Color.white.opacity(0.85) : Color.secondary)
                }
                Spacer(minLength: featured ? 24 : 16)
                Text(item.name).font(featured ? .title2.bold() : .headline)
                    .foregroundStyle(featured ? Color.white : Color.primary)
                Text(item.subtitle).font(.subheadline)
                    .foregroundStyle(featured ? Color.white.opacity(0.9) : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
            }
            .multilineTextAlignment(.leading)
            .padding(featured ? 21 : 16)
            .frame(maxWidth: .infinity, minHeight: featured ? 156 : 144, maxHeight: .infinity, alignment: .leading)
            .background {
                if featured {
                    LinearGradient(colors: [Color(red: 0.02, green: 0.21, blue: 0.29),
                                            Color(red: 0.02, green: 0.52, blue: 0.51)],
                                   startPoint: .bottomLeading, endPoint: .topTrailing)
                    .overlay(alignment: .trailing) {
                        ZStack {
                            ForEach(0..<3, id: \.self) { step in
                                RoundedRectangle(cornerRadius: 36, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.15), lineWidth: 1.4)
                                    .frame(width: 144, height: 144)
                                    .rotationEffect(.degrees(Double(step) * 14 + 20))
                                    .offset(x: CGFloat(step) * 18)
                            }
                        }.offset(x: 30, y: 26).accessibilityHidden(true)
                    }
                } else {
                    Color(uiColor: .secondarySystemGroupedBackground)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 23, style: .continuous))
            .shadow(color: Color.black.opacity(featured ? 0.09 : 0.035), radius: 9, y: 5)
        }
        .buttonStyle(SubtlePressButtonStyle())
    }

    private func utility(_ title: String, symbol: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).foregroundStyle(Color.accentColor).frame(width: 24)
            Text(title).foregroundStyle(.primary)
            Spacer()
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        }.padding(16).contentShape(Rectangle())
    }
}
