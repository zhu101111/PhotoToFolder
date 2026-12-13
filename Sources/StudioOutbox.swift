import SwiftUI

final class StudioOutbox: ObservableObject {
    static let shared = StudioOutbox()
    @Published var request: URL?
    @Published var status = ""
    @Published var items: [StudioItem] = []
    @Published var saving = false
    var files: [UUID:URL] = [:]

    static func directory() throws -> URL {
        let fm = FileManager.default
        let docs = try fm.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let dir = docs.appendingPathComponent(StudioBridge.folderName, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let marker = dir.appendingPathComponent(StudioBridge.marker)
        if !fm.fileExists(atPath: marker.path) { try Data("studio".utf8).write(to: marker, options: .atomic) }
        return dir
    }
    func clear() {
        guard !saving else { return }
        for url in files.values { try? FileManager.default.removeItem(at: url) }
        files.removeAll(); items.removeAll()
    }
    @MainActor func send(_ item: StudioItem) {
        guard let src = files[item.id], !saving, item.valid else { return }
        let name = item.id.uuidString + "." + item.ext
        guard let callback = StudioBridge.callback(name) else { return }
        saving = true; status = "正在写入角色制卡文件夹…"
        Task {
            defer { saving = false }
            do {
                try await Task.detached {
                    let dest = try Self.directory().appendingPathComponent(name)
                    let fm = FileManager.default
                    if !fm.fileExists(atPath: dest.path) { try fm.copyItem(at: src, to: dest) }
                    guard try dest.resourceValues(forKeys: [.fileSizeKey]).fileSize == item.bytes else {
                        throw CocoaError(.fileWriteUnknown)
                    }
                }.value
                status = "已保存到「角色制卡」"
                if !(await UIApplication.shared.open(callback)) {
                    status = "已存入角色制卡文件夹，请安装或打开新版私人邻域"
                }
            } catch { status = "写入失败，请检查存储空间或重新选取素材" }
        }
    }
}
