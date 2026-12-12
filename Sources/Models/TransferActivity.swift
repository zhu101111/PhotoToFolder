import ActivityKit
import Foundation

enum TransferKind: String, Codable, Hashable {
    case album, folder, export, download

    var title: String {
        switch self {
        case .album: return "导入相册"
        case .folder: return "复制文件"
        case .export: return "导出相簿"
        case .download: return "链接下载"
        }
    }

    var symbol: String {
        switch self {
        case .album: return "photo.on.rectangle"
        case .folder: return "folder.fill"
        case .export: return "square.and.arrow.up.fill"
        case .download: return "arrow.down.circle.fill"
        }
    }

    var tab: Int {
        switch self {
        case .export: return 0
        case .album, .folder: return 1
        case .download: return 2
        }
    }
}

// Deliberately omit paths, filenames, URLs and album names on public surfaces.
struct TransferSnapshot: Codable, Hashable {
    let done: Int
    let total: Int
    let percent: Int
    let speed: String
    let outcome: String

    init(done: Int, total: Int, fraction: Double, speed: Double = 0, outcome: String = "") {
        self.total = max(0, total)
        self.done = min(max(0, done), self.total)
        let value = fraction.isFinite ? min(1, max(0, fraction)) : 0
        percent = min(done < total ? 99 : 100, Int(value * 100))
        self.speed = speed.isFinite && speed >= 1024
            ? String(format: speed >= 1_048_576 ? "%.1f MB/s" : "%.0f KB/s",
                     speed >= 1_048_576 ? speed / 1_048_576 : speed / 1024) : ""
        self.outcome = outcome
    }

    var count: String { total > 0 ? "\(done) / \(total) 项" : "准备中" }
    var detail: String { !outcome.isEmpty ? outcome : speed.isEmpty ? "处理中" : speed }
}

@available(iOS 16.1, *)
struct TransferActivity: ActivityAttributes {
    typealias ContentState = TransferSnapshot
    let kind: TransferKind
}
