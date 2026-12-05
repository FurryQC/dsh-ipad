import SwiftUI

/// 全 App 统一的静态壁纸底：壁纸层 + 压暗，内容浮在上面。
///
/// 设置页的 `SettingsBackdrop` 也走这里，保证各个 sheet / fullScreenCover 和
/// 设置页用同一套壁纸几何参数（缩放、位移、overscan）。
/// 视频壁纸或网页壁纸不在这一层再起渲染控件，退回和设置页一样的渐变 + 两团光。
///
/// 不要在整页上再叠大半径模糊：卡片之间的留白一旦跟着糊，整页就读成一大块毛玻璃了。
struct AppBackdrop<Content: View>: View {
    var dim: Double
    var blur: Double

    @ObservedObject private var store = WallpaperStore.shared

    @ViewBuilder var content: () -> Content

    init(dim: Double = 0.35,
         blur: Double = 6,
         @ViewBuilder content: @escaping () -> Content) {
        self.dim = dim
        self.blur = blur
        self.content = content
    }

    var body: some View {
        ZStack {
            wallpaper
                .ignoresSafeArea()

            content()
        }
    }

    /// 静态壁纸本身。几何参数和 `WallpaperBackground` 的照片分支对齐，
    /// 否则液态玻璃按窗口坐标采样时，卡片里的画面会和底图错开。
    private var wallpaper: some View {
        GeometryReader { geo in
            ZStack {
                Theme.bg

                if !store.settings.hasVideo && !store.settings.hasHTML, let image = store.image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .scaleEffect(CGFloat(store.settings.scale))
                        .offset(
                            x: CGFloat(store.settings.offsetX) * geo.size.width * 0.5,
                            y: CGFloat(store.settings.offsetY) * geo.size.height * 0.5
                        )
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .scaleEffect(1.04)
                        .blur(radius: CGFloat(blur))
                        .overlay(Color.black.opacity(dim))
                } else {
                    Theme.bgGradient

                    Circle()
                        .fill(Theme.accent.opacity(0.28))
                        .frame(width: geo.size.width * 0.8, height: geo.size.width * 0.8)
                        .blur(radius: 110)
                        .offset(x: -geo.size.width * 0.28, y: -geo.size.height * 0.22)

                    Circle()
                        .fill(Color(red: 0.38, green: 0.84, blue: 0.88).opacity(0.14))
                        .frame(width: geo.size.width * 0.6, height: geo.size.width * 0.6)
                        .blur(radius: 100)
                        .offset(x: geo.size.width * 0.32, y: geo.size.height * 0.24)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
    }
}
