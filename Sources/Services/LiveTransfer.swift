import ActivityKit
import Foundation

@MainActor
final class LiveTransfer {
    private var send: ((TransferSnapshot, Bool) -> Void)?
    private var lastUpdate = -Double.infinity
    private var latest = TransferSnapshot(done: 0, total: 0, fraction: 0)

    func start(_ kind: TransferKind, total: Int = 0) {
        if send != nil { finish("已停止") }
        latest = TransferSnapshot(done: 0, total: total, fraction: 0)
        lastUpdate = -Double.infinity
        guard #available(iOS 16.1, *), ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        do {
            let attributes = TransferActivity(kind: kind)
            let activity: Activity<TransferActivity>
            if #available(iOS 16.2, *) {
                activity = try Activity.request(attributes: attributes, content: ActivityContent(
                    state: latest, staleDate: Date().addingTimeInterval(120)), pushType: nil)
            } else {
                activity = try Activity.request(attributes: attributes, contentState: latest, pushType: nil)
            }
            var previous: Task<Void, Never>?
            send = { value, final in
                let prior = previous
                previous = Task {
                    await prior?.value
                    if #available(iOS 16.2, *) {
                        let content = ActivityContent(state: value, staleDate: final ? nil : Date().addingTimeInterval(120))
                        if final {
                            await activity.end(content, dismissalPolicy: .after(Date().addingTimeInterval(12)))
                        } else { await activity.update(content) }
                    } else if final {
                        await activity.end(using: value, dismissalPolicy: .after(Date().addingTimeInterval(12)))
                    } else {
                        await activity.update(using: value)
                    }
                }
            }
        } catch { Diagnostics.record("实时活动启动失败：\(error.localizedDescription)") }
    }

    func update(done: Int, total: Int, fraction: Double, speed: Double) {
        guard let send else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastUpdate >= 1 else { return }
        latest = TransferSnapshot(done: done, total: total, fraction: fraction, speed: speed)
        lastUpdate = now
        send(latest, false)
    }

    func finish(_ outcome: String, done: Int? = nil, total: Int? = nil) {
        let count = done ?? latest.done
        let expected = total ?? latest.total
        let fraction = expected > 0 ? Double(count) / Double(expected) : 0
        send?(TransferSnapshot(done: count, total: expected, fraction: fraction, outcome: outcome), true)
        send = nil
    }

    func finish(_ reason: ExportStopReason, done: Int, total: Int, failed: Int) {
        let status: String
        switch reason {
        case .completed: status = failed == 0 ? "已完成" : "\(failed) 项失败"
        case .userCancelled: status = "已取消"
        case .backgroundExpired: status = "已暂停"
        case .outOfDiskSpace: status = "空间不足"
        }
        finish(status, done: done, total: total)
    }

    static func clearInterruptedActivities() {
        guard #available(iOS 16.1, *) else { return }
        for activity in Activity<TransferActivity>.activities {
            Task {
                if #available(iOS 16.2, *) {
                    await activity.end(nil, dismissalPolicy: .immediate)
                } else {
                    await activity.end(using: nil, dismissalPolicy: .immediate)
                }
            }
        }
    }
}
