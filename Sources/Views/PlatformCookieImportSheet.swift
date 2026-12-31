import SwiftUI
import UIKit

struct PlatformCookieImportSheet: View {
    let initialPlatform: SupportedWebPlatform
    let onImport: (String, SupportedWebPlatform) async -> Result<String, Error>

    @Environment(\.dismiss) private var dismiss
    @State private var selectedPlatform: SupportedWebPlatform
    @State private var inputText: String = ""
    @State private var isImporting: Bool = false
    @State private var errorMessage: String?

    init(
        initialPlatform: SupportedWebPlatform,
        onImport: @escaping (String, SupportedWebPlatform) async -> Result<String, Error>
    ) {
        self.initialPlatform = initialPlatform
        self.onImport = onImport
        self._selectedPlatform = State(initialValue: initialPlatform)
    }

    private static let platforms: [SupportedWebPlatform] = [.x, .douyin, .xiaohongshu]

    private var parsedPairs: [(name: String, value: String)] {
        BrowserMediaSniffer.parseCookiePairs(from: inputText, for: selectedPlatform)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("目标平台", selection: $selectedPlatform) {
                        ForEach(Self.platforms) { platform in
                            Text(platform.shortName).tag(platform)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.vertical, 4)
                } header: {
                    Text("选择要导入的平台")
                }

                Section {
                    ZStack(alignment: .topLeading) {
                        if inputText.isEmpty {
                            Text(placeholderText(for: selectedPlatform))
                                .font(.footnote.monospaced())
                                .foregroundStyle(.tertiary)
                                .padding(.top, 8)
                                .padding(.leading, 4)
                                .allowsHitTesting(false)
                        }

                        TextEditor(text: $inputText)
                            .font(.footnote.monospaced())
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                            .frame(minHeight: 150)
                    }

                    HStack(spacing: 12) {
                        Button {
                            if let pasted = UIPasteboard.general.string {
                                inputText = pasted
                                errorMessage = nil
                            }
                        } label: {
                            Label("粘贴剪贴板", systemImage: "doc.on.clipboard")
                                .font(.subheadline.weight(.medium))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        if !inputText.isEmpty {
                            Button(role: .destructive) {
                                inputText = ""
                                errorMessage = nil
                            } label: {
                                Label("清空", systemImage: "xmark.circle")
                                    .font(.subheadline)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        Spacer()

                        statusBadge
                    }
                    .padding(.vertical, 2)
                } header: {
                    Text("粘贴 Cookie 内容")
                } footer: {
                    Text(guideText(for: selectedPlatform))
                }

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }

                Section {
                    Button {
                        submitImport()
                    } label: {
                        HStack {
                            Spacer()
                            if isImporting {
                                ProgressView()
                                    .padding(.trailing, 6)
                                Text("正在写入登录态…")
                                    .fontWeight(.semibold)
                            } else {
                                Image(systemName: "key.fill")
                                Text("写入并打开 \(selectedPlatform.shortName)")
                                    .fontWeight(.semibold)
                            }
                            Spacer()
                        }
                        .padding(.vertical, 4)
                    }
                    .disabled(parsedPairs.isEmpty || isImporting)
                } footer: {
                    Text("Cookie 仅保存在本机 App 独立沙盒中（与系统 Safari 隔离），不上传任何第三方服务器；随时可在右上角「•••」菜单按平台一键清除。")
                }
            }
            .listStyle(.insetGrouped).mediaListBackground()
            .navigationTitle("导入登录态（Cookie）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        dismiss()
                    }
                    .disabled(isImporting)
                }
            }
        }
    }

    @ViewBuilder
    private var statusBadge: some View {
        let count = parsedPairs.count
        if inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Text("待粘贴")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else if count > 0 {
            Label("已识别 \(count) 项", systemImage: "checkmark.circle.fill")
                .font(.caption.weight(.medium))
                .foregroundStyle(.green)
        } else {
            Label("格式未识别", systemImage: "exclamationmark.circle.fill")
                .font(.caption.weight(.medium))
                .foregroundStyle(.orange)
        }
    }

    private func placeholderText(for platform: SupportedWebPlatform) -> String {
        switch platform {
        case .pixiv, .bilibili, .pinterest, .wallhaven: return "请在内置浏览器中登录。"
        case .x:
            return "支持粘贴：\n1. auth_token（40 位字符串）\n2. Cookie: auth_token=...; ct0=...\n3. Cookie-Editor 导出的 JSON 数组"
        case .douyin:
            return "支持粘贴：\n1. douyin-cookie.txt 全文（key=value; ...）\n2. 浏览器 DevTools 复制的 Cookie 请求头\n3. Cookie-Editor 导出的 JSON 数组"
        case .xiaohongshu:
            return "支持粘贴：\n1. Cookie: web_session=...; a1=...\n2. 浏览器 DevTools 复制的 Cookie 请求头\n3. Cookie-Editor 导出的 JSON 数组"
        }
    }

    private func guideText(for platform: SupportedWebPlatform) -> String {
        switch platform {
        case .pixiv, .bilibili, .pinterest, .wallhaven: return "请在内置浏览器中登录。"
        case .x:
            return "获取方式（电脑浏览器登录 x.com 后）：按 F12 → Application（应用）→ Cookies → https://x.com，复制 auth_token 的值（或整段 Cookie / Cookie-Editor JSON）发到手机粘贴即可免验证直接登录。"
        case .douyin:
            return "获取方式：可直接复制你电脑上已有的 douyin-cookie.txt 全文，或在电脑浏览器登录 douyin.com 后按 F12 → Network 复制任意请求的 Cookie 头（包含 sessionid / ttwid），亦支持 Cookie-Editor JSON。"
        case .xiaohongshu:
            return "获取方式：在电脑浏览器登录 xiaohongshu.com 后，按 F12 → Network 复制任意请求的 Cookie 头（需包含 web_session 与 a1），或用 Cookie-Editor 导出 JSON 后粘贴。"
        }
    }

    private func submitImport() {
        guard !parsedPairs.isEmpty, !isImporting else { return }
        errorMessage = nil
        isImporting = true
        let raw = inputText
        let targetPlatform = selectedPlatform

        Task { @MainActor in
            let result = await onImport(raw, targetPlatform)
            isImporting = false
            switch result {
            case .success:
                dismiss()
            case .failure(let error):
                errorMessage = error.localizedDescription
            }
        }
    }
}
