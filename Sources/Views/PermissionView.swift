import Photos
import SwiftUI
import UIKit

struct PermissionView: View {
    let status: PHAuthorizationStatus
    let onRequestPermission: () -> Void

    var body: some View {
        GeometryReader { bounds in
            ScrollView {
                VStack(spacing: 24) {
                    ZStack(alignment: .bottomTrailing) {
                        Circle().fill(MediaTheme.teal.opacity(0.09)).frame(width: 206, height: 206)
                            .overlay(MotionIcon(kind: .export, size: 172))
                        Dumpling(mood: .success, size: 82)
                    }
                    .padding(.top, 18)
                    VStack(spacing: 10) {
                        Text("媒体魔盒").font(.largeTitle.bold()).foregroundStyle(MediaTheme.ink)
                        Text("在相册和文件夹之间整理照片与视频")
                            .font(.body).foregroundStyle(MediaTheme.muted)
                    }
                    VStack(alignment: .leading, spacing: 16) {
                        Label("把相簿备份到本机、iCloud 云盘或 U 盘", systemImage: "externaldrive")
                        Label("从文件夹导入，保留原件和拍摄时间", systemImage: "photo.on.rectangle")
                        Label("预览链接内容，选择要保存的照片和视频", systemImage: "link")
                    }
                    .labelStyle(.titleAndIcon).font(.subheadline)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(MediaTheme.ink)
                    .multilineTextAlignment(.leading)
                    .padding(20).frame(maxWidth: .infinity, alignment: .leading).mediaSurface()

                    VStack(spacing: 12) {
                        Button(action: status == .notDetermined ? onRequestPermission : openSystemSettings) {
                            Text(status == .notDetermined ? "选择相册访问权限" : "打开系统设置")
                                .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 15)
                        }
                        .buttonStyle(MediaActionStyle())
                        Text(descriptionText).font(.footnote).foregroundStyle(MediaTheme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .multilineTextAlignment(.center).frame(maxWidth: 440)
                .padding(24).frame(maxWidth: .infinity, minHeight: bounds.size.height)
            }
            .background(MediaBackdrop())
        }
    }

    private var descriptionText: String {
        switch status {
        case .notDetermined:
            return "读取和保存照片需要相册权限。你可以只允许访问部分照片，查看全部相簿需要完全访问。"
        case .restricted:
            return "相册访问受系统限制，请检查设备的隐私设置。"
        default:
            return "在「设置」中打开「照片」权限，即可继续。"
        }
    }

    private func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}
