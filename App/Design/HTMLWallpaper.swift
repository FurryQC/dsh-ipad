import SwiftUI
import WebKit

/// HTML 壁纸：用户导入的 .html 放进一个不可交互的 WKWebView 里跑。
/// 这样壁纸可以是 CSS 动画、canvas 粒子、时钟之类，代价是常驻一个 web 进程。
/// 指针穿透（isUserInteractionEnabled = false），壁纸不能抢聊天界面的手势。
struct HTMLWallpaperView: UIViewRepresentable {
    let fileURL: URL?
    /// 导入新文件后要强制重载：只比 URL 不会变，得靠这个计数把旧的页面顶掉。
    let reloadToken: Int
    /// 省电模式或 App 在后台时为 true。WebView 本身停不了渲染，只能通知页面。
    let paused: Bool

    /// 导入的网页不一定自己撑满：html/body 有默认 margin，body 有默认宽度，
    /// 结果就是左上角一小块在跑动画、其余是空底。这里把页面钉死成整屏画布。
    private static let fullScreenCSS = "html,body{margin:0;padding:0;width:100%;height:100%;overflow:hidden;}body>*{max-width:100%;}"

    /// 暂停脚本：页面自己实现 window.__dshPause 就可以停掉 requestAnimationFrame / 定时器；
    /// 没实现的页面至少把 CSS 动画按下去。省电时用这个。
    static let pauseScript = "if (window.__dshPause) { window.__dshPause(); } document.querySelectorAll('*').forEach(function (e) { if (e.style) { e.style.animationPlayState = 'paused'; } });"

    /// 恢复脚本。页面实现 window.__dshResume 更好；没实现就只恢复 CSS 动画。
    static let resumeScript = "if (window.__dshResume) { window.__dshResume(); } document.querySelectorAll('*').forEach(function (e) { if (e.style) { e.style.animationPlayState = 'running'; } });"

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        // 脚本挂在 configuration 上：WebView 建好之后再挂，对当前页面不生效（要重载一次），
        // 所以必须在 init 之前挂好。
        config.userContentController.addUserScript(
            WKUserScript(source: HTMLWallpaperView.fullScreenCSS,
                         injectionTime: .atDocumentEnd,
                         forMainFrameOnly: true)
        )
        let web = WKWebView(frame: .zero, configuration: config)
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.isScrollEnabled = false
        web.scrollView.bounces = false
        web.scrollView.backgroundColor = .clear
        // 不关这个，安全区会自动加 content inset，铺满屏幕的壁纸上下会各留一条底。
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.scrollView.contentInset = .zero
        web.isUserInteractionEnabled = false
        web.allowsBackForwardNavigationGestures = false
        web.navigationDelegate = context.coordinator
        context.coordinator.lastPaused = paused
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        // 页面加载完之前注脚本没用，先记下期望状态，didFinish 里再补一次。
        if context.coordinator.lastPaused != paused {
            context.coordinator.lastPaused = paused
            HTMLWallpaperView.applyPauseState(on: web, paused: paused)
        }
        guard let fileURL = fileURL else { return }
        let key = "\(fileURL.path)#\(reloadToken)"
        guard context.coordinator.loadedKey != key else { return }
        context.coordinator.loadedKey = key
        web.loadFileURL(fileURL, allowingReadAccessTo: fileURL.deletingLastPathComponent())
    }

    /// 省电/前台切换时给页面发一次暂停或恢复。
    static func applyPauseState(on web: WKWebView, paused: Bool) {
        let script = paused ? HTMLWallpaperView.pauseScript : HTMLWallpaperView.resumeScript
        web.evaluateJavaScript(script, completionHandler: nil)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var loadedKey: String?
        var lastPaused = false

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            // 页面刚加载完是"正在跑"的状态：暂停中就得立刻按下去，否则省电模式会先跑起来。
            if lastPaused {
                HTMLWallpaperView.applyPauseState(on: webView, paused: true)
            }
        }
    }
}

/// 网页壁纸层：垫黑底 → 网页 → 毛玻璃（替 SwiftUI 的 .blur，它糊不动 WKWebView）→ 压暗。
/// 全局背景和设置页预览共用，免得两处各写一遍、调完模糊预览和实际效果对不上。
struct HTMLWallpaperLayer: View {
    let url: URL?
    let reloadToken: Int
    let blur: Double
    let dim: Double
    /// 省电模式或 App 在后台时停掉网页里的动画。
    var paused: Bool = false

    var body: some View {
        ZStack {
            // WebView 是透明底的，垫一层黑：网页没铺满时不会漏出系统背景。
            Color.black
            if let url = url {
                HTMLWallpaperView(fileURL: url, reloadToken: reloadToken, paused: paused)
            }
            if blur > 0.5 {
                VideoBlurVeil(intensity: blur / 24)
                    .allowsHitTesting(false)
            }
            Color.black
                .opacity(dim)
                .allowsHitTesting(false)
        }
        .clipped()
        .allowsHitTesting(false)
    }
}
