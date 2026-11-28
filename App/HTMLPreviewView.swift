import Foundation
import SwiftUI
import WebKit

/// 网页预览的三种状态：转圈、已加载、失败（附错误文字）。
/// 用独立枚举而不是三个 Bool，免得「加载中且失败」这种自相矛盾的组合出现。
enum HTMLPreviewState {
    case loading
    case loaded
    case failed(String)
}

/// 网页预览的 WKWebView 包装层：脚本、内联媒体、透明背景按预览需求开好。
/// 只负责加载和回调状态，转圈和错误面板交给外层的 SwiftUI 视图画。
struct HTMLPreviewWebView: UIViewRepresentable {
    /// 要预览的 html 文件，必须是本地文件 URL。
    let fileURL: URL
    /// 刷新计数：URL 不变时靠它把当前页面顶掉重新加载。
    let reloadToken: Int
    /// 加载状态回调；变化时外层用它切换转圈/错误面板。
    let report: (HTMLPreviewState) -> Void

    /// 建 WebView：脚本开关挂在 configuration 上（建好后再挂对当前页面不生效），
    /// 背景设成透明，外层垫黑底就不会先闪一下白。
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        // WKWebView 没有 javaScriptEnabled 这个属性（那是老 UIWebView 的），
        // 现代写法是 webpagePreferences 上这个开关。
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        let web = WKWebView(frame: .zero, configuration: config)
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.backgroundColor = .clear
        web.navigationDelegate = context.coordinator
        web.allowsBackForwardNavigationGestures = true
        return web
    }

    /// 每次刷新都重新加载文件；允许读整个所在目录，页面引用的同目录 css/js/图片才能加载。
    func updateUIView(_ web: WKWebView, context: Context) {
        context.coordinator.parent = self
        let key = "\(fileURL.path)#\(reloadToken)"
        guard context.coordinator.loadedKey != key else { return }
        context.coordinator.loadedKey = key
        web.loadFileURL(fileURL, allowingReadAccessTo: fileURL.deletingLastPathComponent())
    }

    /// 委托对象：接导航完成/失败，把状态回传给 SwiftUI。
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    /// 导航委托：完成算加载成功，两种失败都算失败，用户主动打断（-999）不算。
    final class Coordinator: NSObject, WKNavigationDelegate {
        /// 最新的 SwiftUI 视图副本，保证回调里拿到的闭包是当前这份。
        var parent: HTMLPreviewWebView
        /// 已经加载过的「路径#刷新计数」，用来避免 updateUIView 反复重载。
        var loadedKey: String?

        /// 记住外层视图，供委托回调使用。
        init(_ parent: HTMLPreviewWebView) {
            self.parent = parent
        }

        /// 页面加载完成：收起转圈。
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            parent.report(.loaded)
        }

        /// 导航中途失败（比如文件被删）：显示错误面板。
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            parent.report(Self.state(for: error))
        }

        /// 首次加载就失败（比如文件根本打不开）：同样显示错误面板。
        func webView(_ webView: WKWebView,
                     didFailProvisionalNavigation navigation: WKNavigation!,
                     withError error: Error) {
            parent.report(Self.state(for: error))
        }

        /// 把错误翻译成状态；用户自己打断导航（-999）不算错，忽略掉。
        private static func state(for error: Error) -> HTMLPreviewState {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                return .loaded
            }
            let text = nsError.localizedDescription
            return .failed(text.isEmpty ? "页面加载失败" : text)
        }
    }
}

/// 全屏网页预览：聊天里点开 .html 时用，顶部一条工具栏，失败可重试。
struct HTMLPreviewView: View {
    /// 要预览的 html 文件地址。
    let fileURL: URL
    /// 关掉自己（sheet 或 fullScreenCover 都靠它）。
    @Environment(\.dismiss) private var dismiss
    /// 当前加载状态，默认转圈。
    @State private var state: HTMLPreviewState = .loading
    /// 刷新计数：点刷新就 +1，让包装层重载。
    @State private var reloadToken = 0

    /// 文件是否真的存在；不存在直接显示「找不到这个文件」，不去建 WebView。
    private var fileExists: Bool {
        FileManager.default.fileExists(atPath: fileURL.path)
    }

    /// 标题就用文件名，没有名字时退回「HTML 预览」。
    private var title: String {
        let name = fileURL.lastPathComponent
        return name.isEmpty ? "HTML 预览" : name
    }

    /// 页面主体：黑底 + 网页，按状态在上面盖转圈或错误面板。
    var body: some View {
        NavigationView {
            ZStack {
                // 先垫黑，WebView 透明底时不会闪系统白。
                Color.black.ignoresSafeArea()
                content
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        dismiss()
                    } label: {
                        Text("关闭")
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        reload()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(!fileExists)
                }
            }
        }
        .navigationViewStyle(.stack)
        .preferredColorScheme(.dark)
    }

    /// 网页本体和它的三种覆盖层。
    @ViewBuilder
    private var content: some View {
        if fileExists {
            ZStack {
                HTMLPreviewWebView(fileURL: fileURL, reloadToken: reloadToken) { next in
                    // 委托回调不在 SwiftUI 的视图更新过程里，但保险起见挪到下一轮
                    // 主线程再改状态，避免「view update 期间改 state」的运行时告警。
                    DispatchQueue.main.async {
                        state = next
                    }
                }
                .ignoresSafeArea(edges: .bottom)

                switch state {
                case .loading:
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle(tint: Color.white))
                case .failed(let message):
                    errorPane(message)
                case .loaded:
                    EmptyView()
                }
            }
        } else {
            errorPane("找不到这个文件")
        }
    }

    /// 错误面板：说明文字 + 重试按钮，深色底上保持可读。
    private func errorPane(_ message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 28, weight: .regular))
                .foregroundColor(Theme.warning)
            Text(message)
                .font(.system(size: 15))
                .foregroundColor(Theme.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)
            Button {
                reload()
            } label: {
                Text("重试")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(Theme.accent)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(Theme.accentSoft))
            }
        }
        .padding(24)
        .background(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
            .fill(Theme.surface))
    }

    /// 重试/刷新：回到转圈状态并把刷新计数加一，触发重新加载。
    private func reload() {
        state = .loading
        reloadToken += 1
    }
}

/// 聊天里打开 html 的入口：拿相对工作目录的路径字符串，解析成 URL 再显示预览。
/// 文件不存在就只显示一句提示，不去建 WebView（也不会白闪）。
struct HTMLPreviewSheet: View {
    /// 相对 Workspace.root 的路径，也支持 `mount:名字/...`。
    let path: String
    /// 找不到文件时用来关掉自己。
    @Environment(\.dismiss) private var dismiss

    /// 解析后的文件地址；路径非法（越界、含 ..）时为 nil。
    private var resolvedURL: URL? {
        try? Workspace.resolve(path)
    }

    /// 地址存在、而且是文件不是目录。
    private var isPreviewable: Bool {
        guard let url = resolvedURL else { return false }
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        return exists && !isDirectory.boolValue
    }

    /// 有文件就把预览整个铺开，没有就显示提示 + 关闭。
    var body: some View {
        if let url = resolvedURL, isPreviewable {
            HTMLPreviewView(fileURL: url)
        } else {
            NavigationView {
                ZStack {
                    Color.black.ignoresSafeArea()
                    VStack(spacing: 16) {
                        Image(systemName: "doc.text.magnifyingglass")
                            .font(.system(size: 30))
                            .foregroundColor(Theme.textTertiary)
                        Text("找不到这个文件")
                            .font(.system(size: 15))
                            .foregroundColor(Theme.textSecondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)
                        Button {
                            dismiss()
                        } label: {
                            Text("关闭")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(Theme.accent)
                                .padding(.horizontal, 18)
                                .padding(.vertical, 8)
                                .background(Capsule().fill(Theme.accentSoft))
                        }
                    }
                }
                .navigationTitle("HTML 预览")
                .navigationBarTitleDisplayMode(.inline)
            }
            .navigationViewStyle(.stack)
            .preferredColorScheme(.dark)
        }
    }
}
