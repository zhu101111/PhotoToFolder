import Photos
import SwiftUI

struct RootTabView: View {
    @Environment(\.scenePhase) private var scenePhase
    #if DEBUG && targetEnvironment(simulator)
    @State private var tab = mediaTabs.indices.first {
        String($0) == ProcessInfo.processInfo.environment["MEDIA_PREVIEW_TAB"]
    } ?? 0
    #else
    @State private var tab = 0
    #endif
    @State private var authStatus: PHAuthorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var heightClass
    @State private var keyboardVisible = false
    private let photoService = PhotoLibraryService()

    var body: some View {
        Group {
            if authStatus == .authorized || authStatus == .limited {
                TabView(selection: $tab) {
                    ContentView().tabPage(0, floating: floating)
                    FolderImportView().tabPage(1, floating: floating)
                    DirectDownloadView().tabPage(2, floating: floating)
                    ToolboxView().tabPage(3, floating: floating)
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if floating && !keyboardVisible { dock }
                }
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                    keyboardVisible = true
                }
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                    keyboardVisible = false
                }
            } else {
                NavigationStack {
                    PermissionView(
                        status: authStatus,
                        onRequestPermission: requestPermission
                    )
                    .navigationTitle("媒体魔盒")
                }
            }
        }
        .onChange(of: tab) { _ in AppHaptics.selection() }
        .onOpenURL { url in
            guard url.scheme == "phototofolder", url.host == "transfer",
                  let index = Int(url.lastPathComponent), (0...2).contains(index) else { return }
            tab = index
        }
        .onAppear {
            authStatus = photoService.currentAuthorizationStatus()
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                authStatus = photoService.currentAuthorizationStatus()
            }
        }
    }

    private var floating: Bool {
        !typeSize.isAccessibilitySize && heightClass != .compact
    }

    private var dock: some View {
        HStack(spacing: 0) {
            ForEach(mediaTabs.indices, id: \.self) { index in
                let page = mediaTabs[index]
                let active = tab == index
                Button {
                    tab = index
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: page.symbol)
                            .symbolVariant(active ? .fill : .none)
                            .font(.system(size: 20, weight: .medium))
                            .scaleEffect(active && !reduceMotion ? 1.08 : 1)
                        Text(page.title).font(.caption2.weight(active ? .semibold : .regular))
                            .lineLimit(1).minimumScaleFactor(0.75)
                    }
                    .foregroundStyle(active ? Obsidian.ice : Obsidian.muted)
                    .frame(maxWidth: .infinity, minHeight: 54)
                    .contentShape(Rectangle())
                    .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.67), value: active)
                }
                .buttonStyle(SubtlePressButtonStyle(pressedScale: 0.92))
                .accessibilityLabel(page.title)
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 3)
        .background(LinearGradient(colors: [Obsidian.panel, Color(red: 0.07, green: 0.09, blue: 0.12)],
                                   startPoint: .top, endPoint: .bottom), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 0.8))
        .frame(maxWidth: 560)
        .padding(.horizontal, 12).padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .background(Obsidian.base.ignoresSafeArea(edges: .bottom))
    }

    private func requestPermission() {
        Task { @MainActor in
            authStatus = await photoService.requestAuthorization()
        }
    }
}

private let mediaTabs = [
    (title: "相册导出", symbol: "photo.on.rectangle"),
    (title: "文件夹导入", symbol: "folder"),
    (title: "链接下载", symbol: "arrow.down.to.line"),
    (title: "工具箱", symbol: "wrench.and.screwdriver")
]

private extension View {
    func tabPage(_ index: Int, floating: Bool) -> some View {
        let page = mediaTabs[index]
        return self
            .toolbar(floating ? .hidden : .visible, for: .tabBar)
            .tag(index)
            .onAppear { Diagnostics.record("打开\(page.title)") }
            .tabItem { Label(page.title, systemImage: page.symbol) }
    }
}
