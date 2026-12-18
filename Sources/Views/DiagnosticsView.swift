import SwiftUI
import UIKit
import Darwin

enum Diagnostics {
    private static let queue = DispatchQueue(label: "PhotoToFolder.diagnostics")
    private static let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("诊断日志", isDirectory: true)
        .appendingPathComponent("运行日志.txt")
    private static let previous = file.deletingLastPathComponent().appendingPathComponent("上次运行日志.txt")

    static func record(_ event: String) {
        queue.async {
            do {
                let manager = FileManager.default
                try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                if let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 256 * 1024 {
                    if manager.fileExists(atPath: previous.path) { try manager.removeItem(at: previous) }
                    try manager.moveItem(at: file, to: previous)
                }
                let line = "\(ISO8601DateFormatter().string(from: Date()))  \(memory())  \(event)\n"
                if !manager.fileExists(atPath: file.path) {
                    try Data(line.utf8).write(to: file, options: .atomic)
                } else {
                    let handle = try FileHandle(forWritingTo: file)
                    defer { try? handle.close() }
                    try handle.seekToEnd()
                    try handle.write(contentsOf: Data(line.utf8))
                }
            } catch {
                NSLog("Diagnostic write failed: %ld", (error as NSError).code)
            }
        }
    }

    private static func memory() -> String {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let capacity = Int(count)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return status == KERN_SUCCESS ? "\(info.phys_footprint / 1048576) MB" : "内存未知"
    }

    static func report() -> String {
        queue.sync {
            [previous, file].compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined()
        }
    }

    static func clear() throws {
        try queue.sync {
            for url in [previous, file] where FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
        }
    }
}

struct DiagnosticsView: View {
    @State private var report = ""
    @State private var clearing = false
    @State private var error = false

    var body: some View {
        List {
            ToolIntroduction(kind: .diagnostics, title: "运行诊断", detail: "分享前请检查日志中是否含有私人文件名或路径。")
            Section {
                ShareLink(item: report) { Label("分享日志", systemImage: "square.and.arrow.up") }
                    .disabled(report.isEmpty)
                Button("刷新日志") { reload() }
                Button("清空日志", role: .destructive) { clearing = true }
            } footer: {
                Text("打开「文件」→「我的 iPhone」→「媒体魔盒」→「诊断日志」即可查看运行日志.txt。时间为 UTC，最近的记录在最上方。")
            }
            Section("最近记录") {
                Text(report.isEmpty ? "暂无记录" : report.split(separator: "\n").suffix(100).reversed().joined(separator: "\n"))
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
            }
        }
        .mediaListBackground()
        .navigationTitle("诊断日志")
        .onAppear { reload() }
        .confirmationDialog("清空本机诊断日志？", isPresented: $clearing) {
            Button("清空", role: .destructive) {
                do { try Diagnostics.clear() } catch { self.error = true }
                reload()
            }
        }
        .alert("清空失败", isPresented: $error) { Button("确定") {} }
    }

    private func reload() {
        Task { report = await Task.detached { Diagnostics.report() }.value }
    }
}
