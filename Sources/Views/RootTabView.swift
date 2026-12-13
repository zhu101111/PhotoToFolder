import Photos
import SwiftUI

struct RootTabView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var studio = false
    @ObservedObject private var outbox = StudioOutbox.shared
    @State private var tab = 0
    @State private var authStatus: PHAuthorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    private let photoService = PhotoLibraryService()

    var body: some View {
        Group {
            if authStatus == .authorized || authStatus == .limited {
                TabView(selection: $tab) {
                    ContentView()
                        .tag(0)
                        .onAppear { Diagnostics.record("打开相册导出") }
                        .tabItem {
                            Label("相册导出", systemImage: "photo.stack.fill")
                        }

                    FolderImportView()
                        .tag(1)
                        .onAppear { Diagnostics.record("打开文件夹导入") }
                        .tabItem {
                            Label("文件夹导入", systemImage: "square.and.arrow.down.on.square.fill")
                        }

                    DirectDownloadView()
                        .tag(2)
                        .onAppear { Diagnostics.record("打开链接下载") }
                        .tabItem {
                            Label("链接下载", systemImage: "link.circle.fill")
                        }

                    ToolboxView()
                        .tag(3)
                        .onAppear { Diagnostics.record("打开工具箱") }
                        .tabItem {
                            Label("工具箱", systemImage: "wrench.and.screwdriver.fill")
                        }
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
        .fullScreenCover(isPresented: $studio) {
            NavigationStack {
                StudioHostView(link: outbox)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { studio = false } } }
            }
        }
        .onOpenURL { url in
            if url.scheme == "phototofolder", url.host == "studio" {
                outbox.request = StudioBridge.target(url)
                outbox.status = ""
                studio = true
                return
            }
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

    private func requestPermission() {
        Task { @MainActor in
            authStatus = await photoService.requestAuthorization()
        }
    }
}
