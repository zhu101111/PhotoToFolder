import SwiftUI

@main
struct PhotoToFolderApp: App {
    @State private var hasRestored = false

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .onAppear {
                    if !hasRestored {
                        hasRestored = true
                        _ = try? StudioOutbox.directory()
                        LiveTransfer.clearInterruptedActivities()
                    }
                    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
                    Diagnostics.record("启动 v\(version) · iOS \(UIDevice.current.systemVersion)")
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                    Diagnostics.record("系统内存警告")
                }
        }
    }
}
