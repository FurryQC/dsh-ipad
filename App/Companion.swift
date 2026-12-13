import BackgroundTasks
import Combine
import Foundation
import UserNotifications

/// 伴聊的持久状态，全落 UserDefaults。
///
/// 后台刷新任务是冷启动路径，拿不到 `AppModel` 实例，所以这些状态必须是纯
/// UserDefaults 值，不能挂在任何 UI 对象上。
enum CompanionStore {

    private enum Keys {
        static let lastUserActivity = "dsh.companion.lastUserActivity"
        static let lastSentAt = "dsh.companion.lastSentAt"
        static let enabled = "dsh.companion.enabled"
        static let pendingCount = "dsh.companion.pendingCount"
        static let recentExcerpt = "dsh.companion.recentExcerpt"
    }

    private static var defaults: UserDefaults { UserDefaults.standard }

    /// 用户最后一次发消息的时间。从没记过时按现在算，免得逻辑读出一个 1970 年的时间差。
    static var lastUserActivity: Date {
        get { defaults.object(forKey: Keys.lastUserActivity) as? Date ?? Date() }
        set { defaults.set(newValue, forKey: Keys.lastUserActivity) }
    }

    /// 最近一次把伴聊通知交给系统的时间。本地通知拿不到送达回执，这里记的是"排程那一刻"。
    static var lastSentAt: Date? {
        get { defaults.object(forKey: Keys.lastSentAt) as? Date }
        set { defaults.set(newValue, forKey: Keys.lastSentAt) }
    }

    /// 总开关。没存过时默认开：这个功能已经过用户同意，真正拦人的是系统通知授权。
    static var enabled: Bool {
        get { defaults.object(forKey: Keys.enabled) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Keys.enabled) }
    }

    /// 当前待触发的伴聊通知数。只在排程/取消后刷新，系统触发后不会自动减。
    static var pendingCount: Int {
        get { defaults.integer(forKey: Keys.pendingCount) }
        set { defaults.set(newValue, forKey: Keys.pendingCount) }
    }

    /// 最近一段对话摘录，给后台生成当上下文。空串表示没有，生成提示词会自己处理。
    static var recentExcerpt: String {
        get { defaults.string(forKey: Keys.recentExcerpt) ?? "" }
        set { defaults.set(newValue, forKey: Keys.recentExcerpt) }
    }
}

/// 伴聊日志。只写 `Documents/companion.log`，网络或解析失败全落这里；
/// 失败时绝不拿一句模板文案顶上——那会立刻穿帮，不如这次不发。
enum CompanionLog {

    static var url: URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return documents.appendingPathComponent("companion.log")
    }

    /// 写日志的锁：授权回调、后台任务和主线程都会进来，FileHandle 不能并发写。
    private static let lock = NSLock()

    static func write(_ message: String) {
        lock.lock()
        defer { lock.unlock() }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let line = "[\(formatter.string(from: Date()))] \(message)\n"

        let fileURL = url
        // 日志只用来排查最近几次失败，超过 128KB 就整份丢掉重来，避免无限长大。
        if let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
           let size = attributes[.size] as? NSNumber,
           size.intValue > 128 * 1024 {
            try? FileManager.default.removeItem(at: fileURL)
        }
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            _ = FileManager.default.createFile(atPath: fileURL.path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: fileURL) else { return }
        defer { try? handle.close() }
        do {
            _ = try handle.seekToEnd()
            try handle.write(contentsOf: Data(line.utf8))
        } catch {
            // 日志自己写不进去时不能再写日志（会递归），这里只能放弃。
        }
    }
}

/// 伴聊：不定时用系统通知发来一两句像真人发的消息。
///
/// 后台唤醒是**尽力而为**的：系统按电量、使用习惯和任务历史决定给不给时间；
/// 模拟器不执行，被用户强杀的进程也不会被拉起。所以这里所有路径都不假设
/// `BGTaskScheduler` 一定会跑：能生成就排通知，生成不了就什么都不发。
@MainActor
final class CompanionService: ObservableObject {

    static let shared = CompanionService()

    /// 通知分类。以后要做"回一句"的快捷回复时，动作挂到这个分类上。
    static let categoryIdentifier = "companion"

    /// 必须和 Info.plist 的 `BGTaskSchedulerPermittedIdentifiers` 一致。
    static let backgroundTaskIdentifier = "com.dsh.qc.companion"

    /// 自己排的通知都带这个前缀，取消和计数时只碰自己的，不误伤屏幕识别通知。
    private static let identifierPrefix = "companion."

    /// 后台任务冷启动时 AppModel 还没实例化，只能直接读它写在 UserDefaults 里的设置。
    /// 两个 key 与 AppModel.Keys 同值，改那边时这里要一起改。
    private static let appBaseURLKey = "dsh.baseURL"
    private static let appModelKey = "dsh.model"

    @Published private(set) var enabled: Bool
    @Published private(set) var pendingCount: Int
    @Published private(set) var isAuthorized = false

    private var didBootstrap = false
    private var backgroundRegistrationAttempted = false
    private var backgroundTaskRegistered = false

    private init() {
        enabled = CompanionStore.enabled
        pendingCount = CompanionStore.pendingCount
    }

    // MARK: - 启动

    /// 启动时调一次：注册后台任务 + 通知分类 + 请求通知权限。
    ///
    /// `BGTaskScheduler.register` 必须在 App 完成启动前调用，所以这个方法要放在
    /// `DSHApp.init()` 或 `AppModel.init()`，不能等界面出现再调。
    func bootstrap() {
        guard !didBootstrap else { return }
        didBootstrap = true

        registerBackgroundTaskIfNeeded()
        registerNotificationCategory()

        // 新装用户从来没人提交过第一个请求：enabled 默认 true，启动时就得排上，
        // 否则系统手里没有 request，永远不会唤醒这个 App。
        if CompanionStore.enabled {
            scheduleBackgroundRefresh()
        }

        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { [weak self] granted, error in
            if let error {
                CompanionLog.write("通知授权请求失败：\(error.localizedDescription)")
            }
            if !granted {
                CompanionLog.write("用户没给通知权限，伴聊消息不会弹出来。")
            }
            Task { @MainActor in
                self?.isAuthorized = granted
            }
        }

        Task { await refreshPendingCount() }
    }

    private func registerNotificationCategory() {
        // 故意不注册"回一句"的文字回复动作：NotificationRouter 只把点开的通知正文
        // 落进「伴聊」会话，消不掉系统通知自带输入框里的回复。与其放一个点了没反应的
        // 按钮，不如点通知打开 App，让用户直接在输入框里回。
        // 目前 App 没有别的通知分类；以后增加时这里要改成读取现有分类再取并集。
        let category = UNNotificationCategory(
            identifier: Self.categoryIdentifier,
            actions: [],
            intentIdentifiers: [],
            options: []
        )
        UNUserNotificationCenter.current().setNotificationCategories([category])
    }

    // MARK: - 用户活动

    /// 用户每发一条消息调一次。顺手把最近的对话摘录交给后台生成用，传 nil 表示不更新摘录。
    func noteUserActivity(recent: String? = nil) {
        CompanionStore.lastUserActivity = Date()
        if let recent {
            let trimmed = recent.trimmingCharacters(in: .whitespacesAndNewlines)
            CompanionStore.recentExcerpt = String(trimmed.suffix(1200))
        }
    }

    /// 打开/关闭伴聊。关掉时顺手取消已排的通知和后台唤醒，免得关了还弹。
    func setEnabled(_ value: Bool) {
        CompanionStore.enabled = value
        enabled = value
        if value {
            scheduleBackgroundRefresh()
        } else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.backgroundTaskIdentifier)
            Task { await cancelAll() }
        }
    }

    // MARK: - 后台刷新

    /// 把下一次后台刷新交给系统。
    ///
    /// 这里只是"提交请求"，不保证 15 分钟后一定跑：系统会按自己的节奏合并、延后甚至跳过。
    /// 第一次调用必须在启动阶段（此时 `bootstrap()` 已经注册过），否则注册会太晚。
    func scheduleBackgroundRefresh() {
        registerBackgroundTaskIfNeeded()

        guard CompanionStore.enabled else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.backgroundTaskIdentifier)
            return
        }
        guard backgroundTaskRegistered else { return }

        let request = BGAppRefreshTaskRequest(identifier: Self.backgroundTaskIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            CompanionLog.write("提交后台刷新失败：\(error.localizedDescription)")
        }
    }

    private var backgroundTaskIdentifierIsPermitted: Bool {
        let identifiers = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String]
        return identifiers?.contains(Self.backgroundTaskIdentifier) ?? false
    }

    private func registerBackgroundTaskIfNeeded() {
        guard !backgroundRegistrationAttempted else { return }
        backgroundRegistrationAttempted = true

        // 标识没写进 Info.plist 时 register 会直接崩，先查一遍再决定要不要注册。
        guard backgroundTaskIdentifierIsPermitted else {
            CompanionLog.write("Info.plist 里没有 \(Self.backgroundTaskIdentifier)，后台刷新不会注册。")
            return
        }

        backgroundTaskRegistered = BGTaskScheduler.shared.register(
            forTaskWithIdentifier: Self.backgroundTaskIdentifier,
            using: nil
        ) { [weak self] task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            Task { @MainActor in
                self?.handleBackgroundRefresh(refreshTask)
            }
        }
        if !backgroundTaskRegistered {
            CompanionLog.write("后台刷新注册失败：\(Self.backgroundTaskIdentifier)")
        }
    }

    /// 被系统唤醒一次。给多少时间不确定，到点会被 `expirationHandler` 掐断。
    private func handleBackgroundRefresh(_ task: BGAppRefreshTask) {
        CompanionLog.write("后台刷新唤醒，开始生成伴聊消息。")

        let work = Task { @MainActor [weak self] in
            guard let self else {
                task.setTaskCompleted(success: false)
                return
            }

            let defaults = UserDefaults.standard
            let base = defaults.string(forKey: Self.appBaseURLKey) ?? "https://api.deepseek.com/anthropic"
            let model = defaults.string(forKey: Self.appModelKey) ?? "deepseek-flash"
            let key = Keychain.loadAPIKey()

            var didSchedule = false
            if key.isEmpty {
                CompanionLog.write("后台刷新跳过：钥匙串里没有 API key。")
            } else {
                didSchedule = await self.generateAndSchedule(base: base, apiKey: key, model: model)
            }

            let cancelled = Task.isCancelled
            if !cancelled {
                // 不管这次成没成，都申请下一次；失败后下一次还有机会重试。
                self.scheduleBackgroundRefresh()
            }
            task.setTaskCompleted(success: didSchedule && !cancelled)
            CompanionLog.write("后台刷新结束：\(didSchedule ? "已排程" : "未排程")\(cancelled ? "（被系统提前结束）" : "")。")
        }

        task.expirationHandler = {
            // 系统要回收时间时先取消网络请求；收尾和 setTaskCompleted 由上面那条路径负责。
            work.cancel()
            CompanionLog.write("后台刷新被系统提前结束，取消本次生成。")
        }
    }

    // MARK: - 生成与排程

    /// 生成 1~3 条伴聊消息并排成通知。返回是否至少排上一条。
    ///
    /// 失败（断网、HTTP 错误、解析不出数组）只写日志，**绝不**拿模板文案发通知。
    @discardableResult
    func generateAndSchedule(base: String, apiKey: String, model: String) async -> Bool {
        await generate(base: base, apiKey: apiKey, model: model, ignoreEnabled: false)
    }

    /// 调试用：先清掉旧的伴聊通知再立刻生成一次。忽略总开关，方便设置页手动预览。
    @discardableResult
    func regenerateNow(base: String, apiKey: String, model: String) async -> Bool {
        await cancelAll()
        return await generate(base: base, apiKey: apiKey, model: model, ignoreEnabled: true)
    }

    private func generate(base: String, apiKey: String, model: String, ignoreEnabled: Bool) async -> Bool {
        if !ignoreEnabled, !CompanionStore.enabled {
            CompanionLog.write("伴聊已关闭，跳过生成。")
            return false
        }

        let resolvedBase = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !resolvedBase.isEmpty, !resolvedKey.isEmpty, !resolvedModel.isEmpty else {
            CompanionLog.write("生成跳过：base / apiKey / model 有空值。")
            return false
        }

        let messages: [String]
        do {
            messages = try await fetchMessages(base: resolvedBase, apiKey: resolvedKey, model: resolvedModel)
        } catch {
            CompanionLog.write("生成失败，未排任何通知：\(describe(error))")
            return false
        }

        guard !messages.isEmpty else {
            CompanionLog.write("生成结果解析不出消息，未排任何通知。")
            return false
        }

        if Task.isCancelled {
            CompanionLog.write("任务已被系统取消，放弃排程。")
            return false
        }

        let added = await scheduleNotifications(messages)
        guard added > 0 else {
            CompanionLog.write("没有通知排上，检查通知权限是否还开着。")
            return false
        }

        CompanionStore.lastSentAt = Date()
        CompanionLog.write("已排 \(added) 条伴聊通知。")
        return true
    }

    /// 非流式 Messages API。流式只适合聊天界面，后台拿不到长时间连接。
    private func fetchMessages(base: String, apiKey: String, model: String) async throws -> [String] {
        guard let url = MessagesAPI.endpoint(base: base) else {
            throw MessagesAPI.Failure(message: "接口地址拼不出来：\(base)")
        }

        let root: [String: Any] = [
            "model": model,
            "max_tokens": 600,
            "stream": false,
            "system": Self.systemPrompt,
            "messages": [["role": "user", "content": Self.userPrompt(recent: CompanionStore.recentExcerpt)]],
            // 主动消息不需要推理，关掉既省钱也避免非流式响应里混进 thinking 块。
            "thinking": ["type": "disabled"],
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: root, options: []) else {
            throw MessagesAPI.Failure(message: "请求体组装失败。")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        // 后台刷新给的时间很短，超时设短一点，宁可这次不发也别拖到任务被掐。
        request.timeoutInterval = 25
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.httpBody = body

        let data: Data
        let response: URLResponse
        do {
            let result = try await URLSession.shared.data(for: request)
            data = result.0
            response = result.1
        } catch {
            throw MessagesAPI.Failure(message: "伴聊请求没发出去：\(error.localizedDescription)")
        }

        guard let http = response as? HTTPURLResponse else {
            throw MessagesAPI.Failure(message: "服务器没有返回 HTTP 响应。")
        }
        guard http.statusCode == 200 else {
            let detail = String((String(data: data, encoding: .utf8) ?? "").prefix(1200))
            throw MessagesAPI.Failure(message: "伴聊请求 HTTP \(http.statusCode)：\(detail)")
        }
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw MessagesAPI.Failure(message: "伴聊响应不是 JSON 对象。")
        }

        let text = Self.textContent(from: object)
        guard !text.isEmpty else {
            throw MessagesAPI.Failure(message: "伴聊响应里没有文本块。")
        }
        return Self.parseMessages(from: text)
    }

    /// 把消息按 10~60 分钟的随机延迟排成通知。返回实际排上的条数。
    private func scheduleNotifications(_ messages: [String]) async -> Int {
        let bodies = Array(messages.prefix(3))
        // 先排个序，让多条消息按时间先后送达，别出现"后一句先到"。
        let delays = bodies.map { _ in Double.random(in: 600...3600) }.sorted()
        let center = UNUserNotificationCenter.current()

        var added = 0
        for (index, body) in bodies.enumerated() {
            let content = UNMutableNotificationContent()
            // 标题固定为空：iOS 会拿 App 名当标题，正文直接显示消息本身。
            content.title = ""
            content.body = String(body.prefix(300))
            content.sound = .default
            content.categoryIdentifier = Self.categoryIdentifier
            content.userInfo = ["kind": "companion", "text": content.body]

            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: delays[index], repeats: false)
            let request = UNNotificationRequest(
                identifier: Self.identifierPrefix + UUID().uuidString,
                content: content,
                trigger: trigger
            )
            do {
                try await center.add(request)
                added += 1
            } catch {
                CompanionLog.write("一条通知排程失败：\(describe(error))")
            }
        }

        await refreshPendingCount()
        return added
    }

    // MARK: - 计数与取消

    /// 重新数一遍当前待触发的伴聊通知。系统触发后不会回调，只能主动查。
    func refreshPendingCount() async {
        let requests = await UNUserNotificationCenter.current().pendingNotificationRequests()
        let count = requests.reduce(into: 0) { partial, request in
            if request.identifier.hasPrefix(Self.identifierPrefix) {
                partial += 1
            }
        }
        CompanionStore.pendingCount = count
        pendingCount = count
    }

    /// 用户点开了一条伴聊通知：它已经不在待触发队列里，界面上的待发数跟着减一。
    /// 刷新（`refreshPendingCount`）会按系统队列重新数一遍，所以这里只管即时反馈。
    func noteMessageOpened() {
        let next = max(0, CompanionStore.pendingCount - 1)
        CompanionStore.pendingCount = next
        pendingCount = next
    }

    /// 取消所有还没触发的伴聊通知，连同已经弹出来但还在通知中心里的。
    func cancelAll() async {
        let center = UNUserNotificationCenter.current()

        let pending = await center.pendingNotificationRequests()
        let pendingIDs = pending.map(\.identifier).filter { $0.hasPrefix(Self.identifierPrefix) }
        if !pendingIDs.isEmpty {
            center.removePendingNotificationRequests(withIdentifiers: pendingIDs)
        }

        let delivered = await center.deliveredNotifications()
        let deliveredIDs = delivered.map(\.request.identifier).filter { $0.hasPrefix(Self.identifierPrefix) }
        if !deliveredIDs.isEmpty {
            center.removeDeliveredNotifications(withIdentifiers: deliveredIDs)
        }

        CompanionStore.pendingCount = 0
        pendingCount = 0
        CompanionLog.write("已取消 \(pendingIDs.count) 条待触发伴聊通知。")
    }

    // MARK: - 提示词

    private static let systemPrompt = """
    你是用户身边的一个人，和 TA 很熟，可能是恋人，也可能是老朋友。现在你要主动发一条消息过去。

    写的时候像随手掏手机打字：
    - 一到两句，最好 6 到 40 个字。口语，不要书面语，不要排比，不要总结。
    - 说具体的：刚才想到的事、看到的、正在做的、和最近对话接得上的。不要空泛地问"最近怎么样"。
    - 不要用 emoji；最多一个，而且不是每条都用。
    - 不要说"作为一个 AI""我能帮你什么""有什么需要随时找我"这类话，不要自称助手。
    - 不要用"在吗""早安晚安"这种模板问候开场，不要每天同一个句式。
    - 不承诺见面、打电话、送东西这类做不到的事。不查岗，不催回复，不制造内疚。
    - 宁可有点没头没尾，也别写得像客服或作文。

    只输出一个 JSON 字符串数组，1 到 3 条，每条是一条完整消息。不要输出数组以外的任何字，不要 Markdown。
    """

    private static func userPrompt(recent: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm EEEE"
        let now = formatter.string(from: Date())

        let excerpt = recent.trimmingCharacters(in: .whitespacesAndNewlines)
        var text = "现在是 \(now)。"
        if excerpt.isEmpty {
            text += "\n最近没有可用的对话摘录，就从此刻随便想到的一点小事说起。"
        } else {
            text += "\n最近的对话摘录（只用来接上话，别复述）：\n\(excerpt)"
        }
        text += "\n按规则只回一个 JSON 数组。"
        return text
    }

    // MARK: - 解析

    private static func textContent(from object: [String: Any]) -> String {
        guard let content = object["content"] as? [[String: Any]] else { return "" }
        return content.compactMap { block -> String? in
            guard (block["type"] as? String) == "text" else { return nil }
            return block["text"] as? String
        }.joined()
    }

    /// 模型偶尔会包一层 ```json 或解释文字，这里只截最外层数组再解码。
    private static func parseMessages(from text: String) -> [String] {
        var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.hasPrefix("```") {
            if let newline = body.firstIndex(of: "\n") {
                body = String(body[body.index(after: newline)...])
            }
            if let fence = body.range(of: "```", options: .backwards) {
                body = String(body[..<fence.lowerBound])
            }
            body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        guard let start = body.firstIndex(of: "["),
              let end = body.lastIndex(of: "]"),
              start < end,
              let data = String(body[start...end]).data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data) else {
            return []
        }

        let elements: [Any]
        if let array = parsed as? [Any] {
            elements = array
        } else if let dict = parsed as? [String: Any], let array = dict["messages"] as? [Any] {
            elements = array
        } else {
            return []
        }

        var result: [String] = []
        for element in elements {
            guard let raw = element as? String else { continue }
            let message = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !message.isEmpty else { continue }
            result.append(String(message.prefix(300)))
            if result.count == 3 { break }
        }
        return result
    }

    private func describe(_ error: Error) -> String {
        if let failure = error as? LocalizedError, let text = failure.errorDescription {
            return text
        }
        return error.localizedDescription
    }
}
