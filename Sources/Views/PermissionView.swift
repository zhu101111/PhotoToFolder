import Photos
import SwiftUI
import UIKit

struct PermissionView: View {
    let status: PHAuthorizationStatus
    let onRequestPermission: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Spacer()

            ZStack {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(Color.accentColor.opacity(0.12))
                    .frame(width: 84, height: 84)
                Image(systemName: "photo.stack.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(Color.accentColor)
                    .symbolRenderingMode(.hierarchical)
            }

            VStack(spacing: 8) {
                Text("需要相册访问权限")
                    .font(.title2.weight(.semibold))

                Text(descriptionText)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
            }

            if status == .notDetermined {
                Button(action: onRequestPermission) {
                    Text("允许访问相册")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .padding(.horizontal, 36)
                .padding(.top, 8)
            } else {
                Button(action: openSystemSettings) {
                    Text("前往「设置」开启权限")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .padding(.horizontal, 36)
                .padding(.top, 8)
            }

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
    }

    private var descriptionText: String {
        switch status {
        case .notDetermined:
            return "本软件完全离线运行，仅用于读取您勾选的相簿或照片，并将原件导出到「文件」App 的指定文件夹中。"
        case .denied, .restricted:
            return "当前未获得相册访问权限。请在「设置 → 媒体魔盒 → 照片」中选择「完全访问」。"
        default:
            return "请开启相册访问权限以继续。"
        }
    }

    private func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}
