import Photos
import SwiftUI

#if DEBUG && targetEnvironment(simulator)
// Screenshots must be reproducible without a simulator photo library or a TCC grant.
enum SimulatorGallery {
    static let tab = mediaTabs.indices.first {
        ProcessInfo.processInfo.arguments.contains("--media-preview-\($0)")
    }
    static func shows(_ name: String) -> Bool {
        tab != nil && ProcessInfo.processInfo.arguments.contains("--screen-\(name)")
    }
    static let testingControls = (shows("cleanup-folder") || shows("cleanup-album") || shows("import-ready") || shows("scramble-ready"))
        && ProcessInfo.processInfo.arguments.contains("--test-controls")
    static var tools: [ToolboxItem] {
        if shows("scramble-ready") || shows("scramble-result") || shows("scramble-empty") { return [.scramble] }
        if shows("cleanup-folder") || shows("cleanup-album") { return [.cleanup] }
        if shows("convert-ready") { return [.converter] }
        if shows("dates-ready") { return [.dates] }
        return []
    }
    static let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        .appendingPathComponent("海边旅行")
    static func photoURL(_ path: String) -> URL {
        let url = folder.appendingPathComponent(path)
        if testingControls {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 90)).pngData { context in
                UIColor.systemTeal.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 120, height: 90))
            }
            try? data.write(to: url)
        }
        return url
    }
    static let albumScan: DuplicateScanResult = {
        let items = (1...3).map { index in
            DuplicateAssetDescriptor(id: "sample-\(index)", fileName: "IMG_120\(index).JPG",
                fileSize: 4_200_000, pixelWidth: 4032, pixelHeight: 3024, isVideo: false,
                isLivePhoto: false, isFavorite: index == 1, creationDate: Date(timeIntervalSince1970: 1720000000),
                contentHash: "sample")
        }
        return DuplicateScanResult(totalAssetsScanned: 86, candidateAssetsChecked: 3,
            groups: [DuplicateGroup(contentHash: "sample", items: items)], uncheckedCount: 0)
    }()
    static let folderScan: FolderDuplicateScanner.Scan = {
        let groups = (1...8).map { index -> FolderDuplicateScanner.Group in
            let items = ["相机", "备份"].map { directory -> FolderDuplicateScanner.Item in
                if index == 1 {
                    let path = "\(directory)/海边旅行/IMG_1201.png"
                    return .init(fileURL: photoURL(path), relativePath: path, size: 4_200_000, kind: .image)
                }
                let path = "\(directory)/海边旅行/IMG_120\(index).MOV"
                return .init(fileURL: folder.appendingPathComponent(path), relativePath: path,
                             size: Int64(index * 15_900_000), kind: .video)
            }
            return .init(digests: [:], items: items)
        }
        return .init(groups: groups, checkedCount: 86, skippedCount: 0)
    }()
    static let albums = [
        AlbumItem(id: "trip", title: "海边旅行", assetCount: 86, category: .user, coverAssetId: nil),
        AlbumItem(id: "life", title: "生活随拍", assetCount: 128, category: .user, coverAssetId: nil),
        AlbumItem(id: "family", title: "家人", assetCount: 56, category: .user, coverAssetId: nil)
    ]
}
#endif

struct RootTabView: View {
    @Environment(\.scenePhase) private var scenePhase
    #if DEBUG && targetEnvironment(simulator)
    @State private var tab = SimulatorGallery.tab ?? 0
    #else
    @State private var tab = 0
    #endif
    @State private var authStatus: PHAuthorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var heightClass
    @State private var keyboardVisible = false
    private let photoService = PhotoLibraryService()

    private var showLibrary: Bool {
        #if DEBUG && targetEnvironment(simulator)
        if SimulatorGallery.tab != nil { return true }
        #endif
        return authStatus == .authorized || authStatus == .limited
    }

    var body: some View {
        Group {
            if showLibrary {
                // Reserve real layout space. A bottom inset on TabView can cover
                // the action bar of a nested NavigationStack on iPhone.
                VStack(spacing: 0) {
                    TabView(selection: $tab) {
                        ContentView().tabPage(0, customBar: customBar)
                        FolderImportView().tabPage(1, customBar: customBar)
                        DirectDownloadView().tabPage(2, customBar: customBar)
                        ToolboxView().tabPage(3, customBar: customBar)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if customBar && !keyboardVisible {
                        navigationStrip.fixedSize(horizontal: false, vertical: true)
                    }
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
                    .toolbar(.hidden, for: .navigationBar)
                }
            }
        }
        #if DEBUG && targetEnvironment(simulator)
        .allowsHitTesting(SimulatorGallery.tab == nil || SimulatorGallery.testingControls)
        #endif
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

    private var customBar: Bool {
        !typeSize.isAccessibilitySize && heightClass != .compact
    }

    private var navigationStrip: some View {
        MediaTabStrip(selection: $tab)
            .frame(maxWidth: 640)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(.ultraThinMaterial)
            .overlay(alignment: .top) { MediaHairlineDivider() }
    }

    private func requestPermission() {
        Task { @MainActor in
            authStatus = await photoService.requestAuthorization()
        }
    }
}

struct MediaTabStrip: View {
    @Binding var selection: Int
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        HStack(spacing: 0) {
            ForEach(mediaTabs.indices, id: \.self) { index in
                let page = mediaTabs[index]
                let active = selection == index
                Button {
                    guard selection != index else { return }
                    AppHaptics.selection()
                    if reduced {
                        selection = index
                    } else {
                        withAnimation(.easeOut(duration: 0.22)) {
                            selection = index
                        }
                    }
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: page.symbol)
                            .symbolVariant(active ? .fill : .none)
                            .font(.system(size: 18, weight: .medium))
                            .frame(height: 21)
                        Text(page.title)
                            .font(.caption2.weight(.semibold))
                            .lineLimit(1).minimumScaleFactor(0.75)
                    }
                    .foregroundStyle(active ? MediaTheme.night : Color.white.opacity(0.88))
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background {
                        Capsule()
                            .fill(MediaTheme.highlight)
                            .opacity(active ? 1 : 0)
                            .scaleEffect(active ? 1 : 0.92)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(SubtlePressButtonStyle(pressedOpacity: 0.94))
                .accessibilityLabel(page.title)
                .accessibilityAddTraits(active ? .isSelected : [])
                .animation(reduced ? nil : .easeOut(duration: 0.22), value: active)
            }
        }
        .padding(4)
        .background {
            Capsule()
                .fill(.ultraThinMaterial)
                .overlay(Capsule().fill(MediaTheme.night.opacity(0.86)))
        }
        .overlay(Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 0.75).allowsHitTesting(false))
        .shadow(color: MediaTheme.shadow.opacity(0.72), radius: 4, y: 2)
    }
}

private let mediaTabs = [
    (title: "相册导出", symbol: "photo.on.rectangle"),
    (title: "文件夹导入", symbol: "folder"),
    (title: "链接下载", symbol: "arrow.down.circle"),
    (title: "工具箱", symbol: "square.grid.2x2")
]

private extension View {
    func tabPage(_ index: Int, customBar: Bool) -> some View {
        let page = mediaTabs[index]
        return self
            .toolbar(customBar ? .hidden : .visible, for: .tabBar)
            .tag(index)
            .onAppear { Diagnostics.record("打开\(page.title)") }
            .tabItem { Label(page.title, systemImage: page.symbol) }
    }
}
