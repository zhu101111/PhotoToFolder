import Foundation
import UserNotifications

struct NotificationPayload: Equatable {
    let title: String
    let subtitle: String
    let body: String
    let threadIdentifier: String
}

final class LocalNotificationService {
    private let center = UNUserNotificationCenter.current()

    func requestPermissionIfNeeded() {
        center.getNotificationSettings { [weak self] settings in
            guard settings.authorizationStatus == .notDetermined else { return }
            self?.center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
    }

    func notifyExportCompleted(exported: Int, skipped: Int, failed: Int) {
        let body: String
        if failed > 0 {
            body = "新增 \(exported) 个，跳过 \(skipped) 个，失败 \(failed) 个。点按查看详情。"
        } else {
            body = "新增 \(exported) 个，增量跳过 \(skipped) 个，已全部无损写入目标文件夹。"
        }
        scheduleNow(
            NotificationPayload(
                title: failed > 0 ? "相册导出已完成（含 \(failed) 项失败）" : "相册导出已完成",
                subtitle: "媒体魔盒 · 相册导出",
                body: body,
                threadIdentifier: "mediabox.export"
            )
        )
    }

    func notifyExportPausedInBackground(processed: Int, total: Int) {
        let remaining = max(0, total - processed)
        let body = "后台时间即将结束，已安全保存进度（已完成 \(processed)/\(total)，剩余 \(remaining) 项）。点按返回一键续传。"
        scheduleNow(
            NotificationPayload(
                title: "相册导出已安全暂停",
                subtitle: "媒体魔盒 · 相册导出",
                body: body,
                threadIdentifier: "mediabox.export"
            )
        )
    }

    func notifyOutOfDiskSpace(exported: Int) {
        scheduleNow(
            NotificationPayload(
                title: "目标空间不足，导出已暂停",
                subtitle: "媒体魔盒 · 相册导出",
                body: "已安全保存前 \(exported) 个导出记录，释放空间后可一键继续。",
                threadIdentifier: "mediabox.export"
            )
        )
    }

    func notifyImportCompleted(imported: Int, skipped: Int, failed: Int) {
        let body: String
        if failed > 0 {
            body = "新导入 \(imported) 个，跳过 \(skipped) 个，失败 \(failed) 个。点按查看详情。"
        } else {
            body = "新导入 \(imported) 个，增量跳过 \(skipped) 个，已存入苹果相册。"
        }
        scheduleNow(
            NotificationPayload(
                title: failed > 0 ? "文件夹导入已完成（含 \(failed) 项失败）" : "文件夹导入相册已完成",
                subtitle: "媒体魔盒 · 文件夹同步",
                body: body,
                threadIdentifier: "mediabox.sync"
            )
        )
    }

    func notifyImportPausedInBackground(processed: Int, total: Int) {
        let remaining = max(0, total - processed)
        let body = "后台时间即将结束，已安全暂停（已完成 \(processed)/\(total)，剩余 \(remaining) 项）。点按返回继续。"
        scheduleNow(
            NotificationPayload(
                title: "文件夹导入已安全暂停",
                subtitle: "媒体魔盒 · 文件夹同步",
                body: body,
                threadIdentifier: "mediabox.sync"
            )
        )
    }

    func notifyFolderSyncCompleted(copied: Int, relocated: Int = 0, skipped: Int, failed: Int) {
        let relocatePart = relocated > 0 ? "，原地归位 \(relocated) 个" : ""
        let body: String
        if failed > 0 {
            body = "新复制 \(copied) 个\(relocatePart)，自动跳过已有 \(skipped) 个，失败 \(failed) 个。点按查看详情。"
        } else {
            body = "新复制 \(copied) 个\(relocatePart)，自动跳过已有 \(skipped) 个，原文件未覆盖。"
        }
        scheduleNow(
            NotificationPayload(
                title: failed > 0 ? "文件夹同步已完成（含 \(failed) 项失败）" : "文件夹增量同步已完成",
                subtitle: "媒体魔盒 · 文件夹同步",
                body: body,
                threadIdentifier: "mediabox.sync"
            )
        )
    }

    func notifyFolderSyncPausedInBackground(processed: Int, total: Int) {
        let remaining = max(0, total - processed)
        let body = "后台时间即将结束，已安全暂停（已完成 \(processed)/\(total)，剩余 \(remaining) 项）。点按返回继续。"
        scheduleNow(
            NotificationPayload(
                title: "文件夹复制已安全暂停",
                subtitle: "媒体魔盒 · 文件夹同步",
                body: body,
                threadIdentifier: "mediabox.sync"
            )
        )
    }

    static func buildDirectDownloadNotificationPayload(
        succeeded: Int,
        failed: Int,
        latestFileName: String? = nil,
        latestDestination: String? = nil
    ) -> NotificationPayload {
        let title: String
        if succeeded > 0 && failed > 0 {
            title = "下载完成（成功 \(succeeded) · 失败 \(failed)）"
        } else if failed > 0 {
            title = "下载未完成（\(failed) 项失败）"
        } else {
            title = succeeded > 1 ? "全部 \(succeeded) 项已下载完成" : "媒体已下载完成"
        }

        let subtitle = "媒体魔盒 · 链接快下"

        let cleanName = latestFileName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanDest = latestDestination?.trimmingCharacters(in: .whitespacesAndNewlines)

        let body: String
        if succeeded > 0 && failed > 0 {
            if let cleanDest, !cleanDest.isEmpty {
                body = "已成功保存 \(succeeded) 项至 \(cleanDest)，另有 \(failed) 项失败，点按返回查看与重试。"
            } else {
                body = "已成功保存 \(succeeded) 项，另有 \(failed) 项失败，点按返回查看与重试。"
            }
        } else if failed > 0 {
            body = "队列中有 \(failed) 项下载失败，点按返回查看原因或一键重试。"
        } else {
            switch (cleanName, cleanDest) {
            case let (name?, dest?) where !name.isEmpty && !dest.isEmpty:
                body = succeeded > 1
                    ? "已保存「\(name)」等 \(succeeded) 项 → \(dest)"
                    : "已保存「\(name)」→ \(dest)"
            case let (_, dest?) where !dest.isEmpty:
                body = "已成功保存 \(succeeded) 项媒体 → \(dest)"
            case let (name?, _) where !name.isEmpty:
                body = succeeded > 1
                    ? "已成功保存「\(name)」等 \(succeeded) 项媒体。"
                    : "已成功保存「\(name)」。"
            default:
                body = "已成功下载并保存 \(succeeded) 项媒体。"
            }
        }

        return NotificationPayload(
            title: title,
            subtitle: subtitle,
            body: body,
            threadIdentifier: "mediabox.download"
        )
    }

    func notifyDirectDownloadCompleted(
        succeeded: Int,
        failed: Int,
        latestFileName: String? = nil,
        latestDestination: String? = nil
    ) {
        let payload = Self.buildDirectDownloadNotificationPayload(
            succeeded: succeeded,
            failed: failed,
            latestFileName: latestFileName,
            latestDestination: latestDestination
        )
        scheduleNow(payload)
    }

    private func scheduleNow(_ payload: NotificationPayload) {
        let content = UNMutableNotificationContent()
        content.title = payload.title
        content.subtitle = payload.subtitle
        content.body = payload.body
        content.threadIdentifier = payload.threadIdentifier
        content.sound = .default
        content.interruptionLevel = .active

        let request = UNNotificationRequest(
            identifier: "mediabox.\(payload.threadIdentifier).\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        center.add(request)
    }
}
