import Foundation
import SwiftUI
import WebKit

/// 浏览器桥：SwiftUI 页面和 AI 工具共用同一份浏览器状态，也是唯一持有 WKWebView 的地方，
/// 工具靠它把动作转成 JS 送进页面。
@MainActor
final class BrowserBridge: ObservableObject {

    /// 全局唯一实例：sheet 里建 WebView 时登记，工具调用时按需取用。
    static let shared = BrowserBridge()

    /// 当前页面地址；地址栏和工具都读它。
    @Published var currentURL: String = ""

    /// 当前页面标题，页面没给标题时保留上一次的值。
    @Published var pageTitle: String = ""

    /// 是否正在加载；工具可以据此判断正文是不是还没稳。
    @Published var isLoading: Bool = false

    /// 加载进度 0...1，只用来画顶部那根细进度条。
    @Published var progress: Double = 0

    /// 能否后退，驱动工具栏按钮的可用态。
    @Published var canGoBack: Bool = false

    /// 能否前进，驱动工具栏按钮的可用态。
    @Published var canGoForward: Bool = false

    /// 被登记的 WebView；页面关掉后自动变 nil，工具据此报「还没打开页面」。
    private weak var webView: WKWebView?

    /// 进度轮询任务，重建 WebView 或关页面时取消，避免多个轮询叠加。
    private var progressTask: Task<Void, Never>?

    /// 工具先 open、页面后打开时暂存的地址：等 attach 收到 WebView 再真正加载。
    private var pendingAddress: String = ""

    /// 登记 WebView：记下引用、补上待打开的地址，并开始同步进度。
    func attach(_ webView: WKWebView) {
        self.webView = webView
        loadPendingAddress(webView)
        startProgressPolling()
    }

    /// 注销 WebView：页面销毁后工具再调用就会老实报「还没打开任何页面」。
    func detach(_ webView: WKWebView) {
        guard self.webView === webView else { return }
        self.webView = nil
        progressTask?.cancel()
        progressTask = nil
        isLoading = false
        progress = 0
        canGoBack = false
        canGoForward = false
    }

    /// 打开一个地址：没写协议就补 https://，WebView 还没建就先记下来等 attach。
    /// 返回值直接给模型看：成功是「已打开 …」，失败是「错误：…」。
    func open(_ urlString: String) -> String {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "错误：网址为空" }
        guard let url = BrowserBridge.resolve(trimmed) else { return "错误：网址不合法 \(trimmed)" }
        let scheme = (url.scheme ?? "").lowercased()
        guard scheme == "http" || scheme == "https" else { return "错误：只支持 http/https 网址" }
        let address = url.absoluteString
        if currentURL != address { currentURL = address }
        pageTitle = ""
        guard let webView = self.webView else {
            // 浏览器页还没打开：先记地址，attach 那一刻再 load，AI 可以先 open 再等页面出来。
            pendingAddress = address
            return "已打开 \(address)"
        }
        pendingAddress = ""
        isLoading = true
        progress = 0
        webView.load(URLRequest(url: url))
        return "已打开 \(address)"
    }

    /// 读页面正文（document.body.innerText），超过 20000 字截断并标出原长度。
    func read() async -> String {
        let script = """
        (function () {
            var body = document.body;
            if (!body) { return ''; }
            return body.innerText || body.textContent || '';
        })()
        """
        let (value, errorText) = await runScript(script)
        if let errorText = errorText { return "错误：\(errorText)" }
        let full = stringify(value).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !full.isEmpty else { return "（页面没有可读正文）" }
        let limit = 20000
        guard full.count > limit else { return full }
        return String(full.prefix(limit)) + "\n\n……（正文共 \(full.count) 字，只给了前 \(limit) 字）"
    }

    /// 点选择器命中的第一个元素；找不到就返回「错误：找不到选择器 …」，绝不当成成功。
    func click(selector: String) async -> String {
        let trimmed = selector.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "错误：选择器为空" }
        let literal = BrowserBridge.jsString(trimmed)
        let script = """
        (function () {
            var element = document.querySelector(\(literal));
            if (!element) { return 'MISS'; }
            element.scrollIntoView({ block: 'center', inline: 'center' });
            element.click();
            return 'HIT';
        })()
        """
        let (value, errorText) = await runScript(script)
        if let errorText = errorText { return "错误：\(errorText)" }
        let result = stringify(value)
        if result == "MISS" { return "错误：找不到选择器 \(trimmed)" }
        return "已点击 \(trimmed)"
    }

    /// 往选择器命中的元素里输入文字：原生 setter 加 input/change 事件，React 这类受控输入也能收到。
    func type(selector: String, text: String) async -> String {
        let trimmed = selector.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "错误：选择器为空" }
        let selectorLiteral = BrowserBridge.jsString(trimmed)
        let textLiteral = BrowserBridge.jsString(text)
        let script = """
        (function () {
            var element = document.querySelector(\(selectorLiteral));
            if (!element) { return 'MISS'; }
            element.focus();
            if ('value' in element) {
                var prototype = (element.constructor && element.constructor.prototype) ? element.constructor.prototype : null;
                var descriptor = prototype ? Object.getOwnPropertyDescriptor(prototype, 'value') : null;
                if (descriptor && descriptor.set) {
                    descriptor.set.call(element, \(textLiteral));
                } else {
                    element.value = \(textLiteral);
                }
            } else {
                element.textContent = \(textLiteral);
            }
            element.dispatchEvent(new Event('input', { bubbles: true }));
            element.dispatchEvent(new Event('change', { bubbles: true }));
            return 'HIT';
        })()
        """
        let (value, errorText) = await runScript(script)
        if let errorText = errorText { return "错误：\(errorText)" }
        let result = stringify(value)
        if result == "MISS" { return "错误：找不到选择器 \(trimmed)" }
        return "已输入 \(text.count) 字到 \(trimmed)"
    }

    /// 直接跑一段 JS，返回结果文本；JS 异常折成「错误：…」，工具层不用再处理 throw。
    func evaluate(_ js: String) async -> String {
        let trimmed = js.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "错误：脚本为空" }
        let literal = BrowserBridge.jsString(trimmed)
        let script = """
        (function () {
            try {
                var result = eval(\(literal));
                if (typeof result === 'undefined') { return 'undefined'; }
                if (result === null) { return 'null'; }
                if (typeof result === 'object') {
                    try { return JSON.stringify(result); } catch (error) { return String(result); }
                }
                return String(result);
            } catch (error) {
                return '错误：' + (error && error.message ? error.message : String(error));
            }
        })()
        """
        let (value, errorText) = await runScript(script)
        if let errorText = errorText { return "错误：\(errorText)" }
        let text = stringify(value)
        return text.isEmpty ? "（脚本没有返回值）" : text
    }

    /// 后退一页；没有历史就返回错误：，别让模型以为真动了。
    func goBack() -> String {
        guard let webView = self.webView else { return "错误：浏览器还没打开任何页面" }
        guard webView.canGoBack else { return "错误：已经第一页了，没有上一页" }
        webView.goBack()
        isLoading = true
        return "已后退"
    }

    /// 前进一页；没有前进历史就返回错误：。
    func goForward() -> String {
        guard let webView = self.webView else { return "错误：浏览器还没打开任何页面" }
        guard webView.canGoForward else { return "错误：已经最后一页了，没有下一页" }
        webView.goForward()
        isLoading = true
        return "已前进"
    }

    /// 刷新当前页；还没有页面时返回错误：。
    func reload() -> String {
        guard let webView = self.webView else { return "错误：浏览器还没打开任何页面" }
        guard webView.url != nil else { return "错误：当前没有页面，先打开一个网址" }
        webView.reload()
        isLoading = true
        return "已刷新"
    }

    /// 由导航委托回灌状态：读 WebView 属性统一在主线程这里做，委托那边只报阶段。
    func refresh(loading: Bool) {
        guard let webView = self.webView else { return }
        let address = webView.url?.absoluteString ?? ""
        if !address.isEmpty, address != currentURL { currentURL = address }
        let title = webView.title ?? ""
        if !title.isEmpty, title != pageTitle { pageTitle = title }
        if isLoading != loading { isLoading = loading }
        let canBack = webView.canGoBack
        if canGoBack != canBack { canGoBack = canBack }
        let canForward = webView.canGoForward
        if canGoForward != canForward { canGoForward = canForward }
        if !loading {
            let finished: Double = webView.url == nil ? 0 : 1
            if abs(progress - finished) > 0.001 { progress = finished }
        }
    }

    /// 执行一段 JS 并等结果：返回 (值, 错误文字)，错误文字为 nil 表示成功。
    /// 真正的调用放进主线程的 Task：WKWebView 属于主线程，非隔离回调里直接调会被并发检查拦住。
    private func runScript(_ script: String) async -> (Any?, String?) {
        guard let webView = self.webView else {
            return (nil, "浏览器还没打开任何页面")
        }
        return await withCheckedContinuation { (continuation: CheckedContinuation<(Any?, String?), Never>) in
            Task { @MainActor in
                webView.evaluateJavaScript(script) { result, error in
                    if let error = error {
                        continuation.resume(returning: (nil, BrowserBridge.describe(error)))
                    } else {
                        continuation.resume(returning: (result, nil))
                    }
                }
            }
        }
    }

    /// 主线程轮询：把进度和前进/后退可用态同步到 @Published，值没变就不赋值，省掉无谓刷新。
    /// 用轮询而不是 KVO：KVO 回调不在主线程隔离里，读 WebView 属性会被并发检查拦住。
    private func startProgressPolling() {
        progressTask?.cancel()
        progressTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self = self else { return }
                guard let webView = self.webView else {
                    self.progress = 0
                    return
                }
                let value = webView.estimatedProgress
                if abs(self.progress - value) > 0.001 { self.progress = value }
                let canBack = webView.canGoBack
                if self.canGoBack != canBack { self.canGoBack = canBack }
                let canForward = webView.canGoForward
                if self.canGoForward != canForward { self.canGoForward = canForward }
                try? await Task.sleep(nanoseconds: 120_000_000)
            }
        }
    }

    /// attach 后如果有工具提前要求的地址，就立刻加载：这是「AI 先开网址、用户再打开浏览器」那条路径。
    private func loadPendingAddress(_ webView: WKWebView) {
        guard webView.url == nil, !pendingAddress.isEmpty else { return }
        let address = pendingAddress
        pendingAddress = ""
        guard let url = URL(string: address) else { return }
        if currentURL != address { currentURL = address }
        isLoading = true
        progress = 0
        webView.load(URLRequest(url: url))
    }

    /// 把用户/模型给的字符串补成 URL：没写协议就默认 https，中文等非法字符走百分号编码兜底。
    private static func resolve(_ raw: String) -> URL? {
        let lowered = raw.lowercased()
        let candidate: String
        if lowered.hasPrefix("http://") || lowered.hasPrefix("https://") {
            candidate = raw
        } else {
            candidate = "https://" + raw
        }
        if let url = URL(string: candidate) { return url }
        guard let encoded = candidate.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else {
            return nil
        }
        return URL(string: encoded)
    }

    /// 把 Swift 字符串转成 JS 字符串字面量：反斜杠、引号、换行先转义，否则正文里一个引号就能截断脚本。
    private static func jsString(_ value: String) -> String {
        var escaped = value.replacingOccurrences(of: "\\", with: "\\\\")
        escaped = escaped.replacingOccurrences(of: "\"", with: "\\\"")
        escaped = escaped.replacingOccurrences(of: "\n", with: "\\n")
        escaped = escaped.replacingOccurrences(of: "\r", with: "\\r")
        escaped = escaped.replacingOccurrences(of: "\t", with: "\\t")
        return "\"" + escaped + "\""
    }

    /// 把 evaluateJavaScript 的错误翻成人能看的句子：JS 异常优先取消息，其余用系统描述。
    private static func describe(_ error: Error) -> String {
        let nsError = error as NSError
        if let message = nsError.userInfo["WKJavaScriptExceptionMessage"] as? String, !message.isEmpty {
            return message
        }
        let description = nsError.localizedDescription
        return description.isEmpty ? "脚本执行失败" : description
    }

    /// 把 JS 返回值折成文本：字符串原样，数字布尔直读，数组/对象 JSON 化，其余走字符串插值。
    private func stringify(_ value: Any?) -> String {
        guard let value = value else { return "" }
        if let text = value as? String { return text }
        if let number = value as? NSNumber { return number.stringValue }
        if let dictionary = value as? [String: Any],
           let data = try? JSONSerialization.data(withJSONObject: dictionary, options: [.sortedKeys]),
           let text = String(data: data, encoding: .utf8) {
            return text
        }
        if let array = value as? [Any],
           let data = try? JSONSerialization.data(withJSONObject: array, options: [.sortedKeys]),
           let text = String(data: data, encoding: .utf8) {
            return text
        }
        return "\(value)"
    }
}

/// 导航委托：只报「进入哪个阶段」，状态回灌统一交给主线程上的桥。
/// 这样委托方法不碰 WebView 属性，也就不会撞主线程隔离检查。
final class BrowserWebViewCoordinator: NSObject, WKNavigationDelegate {

    /// 把新建的 WebView 登记给共享桥；桥是 @MainActor 单例，所以跳回主线程再登记。
    func register(_ webView: WKWebView) {
        Task { @MainActor in
            BrowserBridge.shared.attach(webView)
        }
    }

    /// 页面开始加载：把加载态置上，工具读到 isLoading 就知道正文可能还没稳。
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        notify(loading: true)
    }

    /// 页面加载完成：刷新地址、标题、可用态，清掉加载中。
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        notify(loading: false)
    }

    /// 加载中途失败：同样清掉加载中，地址栏保留用户输入的那个地址。
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        notify(loading: false)
    }

    /// 首次加载就失败（域名错、没网络）：清掉加载中，别让进度条一直转。
    func webView(_ webView: WKWebView,
                 didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        notify(loading: false)
    }

    /// 委托回调只报阶段，真正读 WebView 状态的事留给主线程的桥去做。
    private func notify(loading: Bool) {
        Task { @MainActor in
            BrowserBridge.shared.refresh(loading: loading)
        }
    }
}

/// WKWebView 的 SwiftUI 包装：只负责造 WebView、挂委托、登记给桥，不掺业务状态。
struct BrowserWebView: UIViewRepresentable {

    /// 建 WebView：脚本、内联媒体、回退手势、可调试都按浏览需求开好，然后登记给共享桥。
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.allowsInlineMediaPlayback = true
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.allowsBackForwardNavigationGestures = true
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.keyboardDismissMode = .onDrag
        webView.navigationDelegate = context.coordinator
        if #available(iOS 16.4, *) {
            // iOS 16.4 起 Safari 检查器能挂上来，调试网页/被 AI 操作时的问题方便。
            webView.isInspectable = true
        }
        context.coordinator.register(webView)
        return webView
    }

    /// 状态全在桥里，包装层不按 SwiftUI 状态重配 WebView，留空即可。
    func updateUIView(_ webView: WKWebView, context: Context) {}

    /// 建导航委托：加载阶段变化靠它回灌给桥。
    func makeCoordinator() -> BrowserWebViewCoordinator {
        BrowserWebViewCoordinator()
    }

    /// 页面销毁时注销 WebView，工具再调用就会报「还没打开任何页面」，不会对着死对象发 JS。
    static func dismantleUIView(_ webView: WKWebView, coordinator: BrowserWebViewCoordinator) {
        Task { @MainActor in
            BrowserBridge.shared.detach(webView)
        }
    }
}

/// 全屏浏览器页：地址栏 + 前进后退刷新 + 进度条 + 网页本体，深色跟主题走。
struct BrowserView: View {

    /// 关掉自己（sheet 或 fullScreenCover 都靠它）。
    @Environment(\.dshDismiss) private var dismiss

    /// 把共享桥和关闭动作交给内层：body 是主线程上下文，在这里取 @MainActor 单例不会被隔离检查拦住。
    var body: some View {
        BrowserChrome(bridge: BrowserBridge.shared) {
            dismiss()
        }
    }
}

/// 浏览器页主体：只管展示（工具栏、进度条、网页），状态和操作全过桥。
private struct BrowserChrome: View {

    /// 共享桥接对象：页面状态和 AI 工具共用同一份。
    @ObservedObject var bridge: BrowserBridge

    /// 关闭整个浏览器页。
    var onClose: () -> Void

    /// 地址栏文本，和桥里的 currentURL 同步。
    @State private var addressText: String = ""

    /// 地址栏焦点：有焦点时不回灌 currentURL，免得把用户正在改的字顶掉。
    @FocusState private var addressFocused: Bool

    /// 整体：工具栏 + 细进度条 + 网页，壁纸铺底。
    var body: some View {
        AppBackdrop {
            VStack(spacing: 0) {
                toolbar
                progressBar
                page
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .preferredColorScheme(.dark)
        .onAppear(perform: syncAddress)
        .onChange(of: bridge.currentURL) { newValue in
            guard !addressFocused else { return }
            addressText = newValue
        }
    }

    /// 顶部工具栏：关闭、后退、前进、地址栏、刷新。
    private var toolbar: some View {
        HStack(spacing: 8) {
            iconButton("xmark", enabled: true, action: onClose)
            iconButton("chevron.left", enabled: bridge.canGoBack) {
                _ = bridge.goBack()
            }
            iconButton("chevron.right", enabled: bridge.canGoForward) {
                _ = bridge.goForward()
            }
            addressField
            iconButton("arrow.clockwise", enabled: true) {
                _ = bridge.reload()
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }

    /// 地址栏：回车就打开，输入期间不回灌 currentURL。
    private var addressField: some View {
        TextField("输入网址", text: $addressText)
            .textFieldStyle(.plain)
            .font(.system(size: 15))
            .foregroundColor(Theme.textPrimary)
            .textInputAutocapitalization(.never)
            .disableAutocorrection(true)
            .keyboardType(.URL)
            .submitLabel(.go)
            .focused($addressFocused)
            .onSubmit(submitAddress)
            .dshFieldChrome()
    }

    /// 顶部细进度条：加载中按真实进度走，加载完留一条淡色满线，高度不跳。
    private var progressBar: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Rectangle()
                    .fill(Theme.surfaceStrong)
                Rectangle()
                    .fill(Theme.accent)
                    .frame(width: filledWidth(in: geometry.size.width))
                    .opacity(bridge.isLoading ? 1 : 0.35)
            }
        }
        .frame(height: 2)
    }

    /// 网页本体：铺在工具栏和进度条下面，底部延伸到安全区外。
    private var page: some View {
        BrowserWebView()
            .ignoresSafeArea(edges: .bottom)
    }

    /// 首次出现时把桥里已有的地址填进地址栏（比如 AI 提前 open 过的网址）。
    private func syncAddress() {
        if addressText.isEmpty {
            addressText = bridge.currentURL
        }
    }

    /// 地址栏提交：把文字交给桥打开，顺手收起键盘。
    private func submitAddress() {
        let trimmed = addressText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        _ = bridge.open(trimmed)
        addressFocused = false
    }

    /// 进度条填充宽度：至少 2pt，保证加载刚开始时看得见。
    private func filledWidth(in total: CGFloat) -> CGFloat {
        guard bridge.isLoading else { return total }
        let clamped = min(max(bridge.progress, 0.02), 1)
        return max(2, total * CGFloat(clamped))
    }

    /// 工具栏图标按钮：禁用态一起画，免得每个按钮重复写颜色。
    private func iconButton(_ name: String,
                            enabled: Bool,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(enabled ? Theme.textPrimary : Theme.textTertiary)
                .frame(width: 38, height: 38)
                .background(
                    RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous)
                        .fill(Theme.surface)
                )
        }
        .disabled(!enabled)
        .buttonStyle(PlainButtonStyle())
    }
}
