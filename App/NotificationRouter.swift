import Foundation
import UserNotifications

/// 通知点击的落点：伴聊通知不再只是把 App 打开，正文会写进「伴聊」会话。
final class NotificationRouter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationRouter()

    private weak var model: AppModel?

    private override init() {
        super.init()
    }

    /// 启动时调用一次。delegate 必须早于任何通知到达，所以放在 AppModel.init 里。
    @MainActor
    func attach(model: AppModel) {
        self.model = model
        UNUserNotificationCenter.current().delegate = self
    }

    /// 前台也弹横幅：默认前台通知会被吞掉，伴聊消息就白生成了。
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let content = response.notification.request.content
        let info = content.userInfo
        guard (info["kind"] as? String) == "companion" else {
            completionHandler()
            return
        }
        let raw = (info["text"] as? String) ?? content.body
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            completionHandler()
            return
        }
        let target = model
        Task { @MainActor in
            target?.acceptCompanionMessage(text)
            CompanionService.shared.noteMessageOpened()
            completionHandler()
        }
    }
}
