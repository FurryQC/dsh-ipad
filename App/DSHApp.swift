import SwiftUI

@main
struct DSHApp: App {
    @StateObject private var model = AppModel()
    /// 浮窗状态必须由根视图持有：挂在 `ChatCard` 上时窗会居中到卡片里。
    @StateObject private var popupCenter = PopupCenter()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .environmentObject(popupCenter)
        }
    }
}
