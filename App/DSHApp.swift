import SwiftUI
import UserNotifications

@main
struct DSHApp: App {
    @StateObject private var model = AppModel()
    /// 浮窗状态必须由根视图持有：挂在 `ChatCard` 上时窗会居中到卡片里。
    @StateObject private var popupCenter = PopupCenter()

    init() {
        // AppModel.init 也会 attach 一次；这里在 App 入口再兜一遍，确保早于通知回调。
        UNUserNotificationCenter.current().delegate = NotificationRouter.shared
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .environmentObject(popupCenter)
        }
    }
}
