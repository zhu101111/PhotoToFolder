import Photos
import SwiftUI

struct RootTabView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var authStatus: PHAuthorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    private let photoService = PhotoLibraryService()

    var body: some View {
        Group {
            if authStatus == .authorized || authStatus == .limited {
                TabView {
                    ContentView()
                        .tabItem {
                            Label("相册导出", systemImage: "photo.stack.fill")
                        }

                    FolderImportView()
                        .tabItem {
                            Label("文件夹同步", systemImage: "square.and.arrow.down.on.square.fill")
                        }

                    DirectDownloadView()
                        .tabItem {
                            Label("链接快下", systemImage: "link.circle.fill")
                        }

                    ToolboxView()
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
