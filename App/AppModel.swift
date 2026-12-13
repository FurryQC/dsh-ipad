import Combine
import UniformTypeIdentifiers
import UserNotifications
import Foundation
import UIKit

/// 可选模型。
struct ModelOption: Identifiable, Hashable {
    var id: String
    var name: String
}

/// 运行中模型反问用户的问题；非空时 ChatCard 弹 sheet。
struct PendingQuestion: Identifiable {
    let id = UUID()
    let question: String
    let options: [String]
}

/// 会话与运行的唯一状态源。
///
/// 传输走 Messages API（见 `MessagesAPI`），工具在本机执行，所有会话历史落在
/// `Documents/sessions.json`，工作目录是 `Documents/workspace`。
@MainActor
final class AppModel: ObservableObject {
    // MARK: - 会话

    @Published var sessions: [ChatSession] = []
    @Published var currentSessionID: UUID

    // MARK: - 设置

    /// 接口地址。默认就是 DSH 桌面版用的 Messages 端点根。
    @Published var baseURL: String {
        didSet { UserDefaults.standard.set(baseURL, forKey: Keys.baseURL) }
    }
    @Published var model: String {
        didSet { UserDefaults.standard.set(model, forKey: Keys.model) }
    }
    /// 推理等级：off / low / high / max，与 DSH 的 reasoningEffort 同名同义。
    @Published var reasoningEffort: String {
        didSet { UserDefaults.standard.set(reasoningEffort, forKey: Keys.effort) }
    }
    @Published var maxRounds: Int {
        didSet { UserDefaults.standard.set(maxRounds, forKey: Keys.maxRounds) }
    }
    @Published var warnBeforeRun: Bool {
        didSet { UserDefaults.standard.set(warnBeforeRun, forKey: Keys.warnBeforeRun) }
    }
    /// 只在设置页点「保存」时写钥匙串，输入过程中不落盘。
    @Published var apiKey: String
    /// 卡片底的不透明度：用户嫌壁纸被盖住时可以自己调透。
    @Published var cardOpacity: Double {
        didSet { UserDefaults.standard.set(cardOpacity, forKey: Keys.cardOpacity) }
    }
    /// 自绘弹窗背景的模糊强度：0 = 只压暗，40 = 最强。默认 16。
    @Published var sheetBlur: Double {
        didSet { UserDefaults.standard.set(sheetBlur, forKey: Keys.sheetBlur) }
    }
    /// 输入框里已经选好、还没发出去的图片和文件。
    @Published var pendingAttachments: [AttachmentRef] = []

    /// 对话模式下的「联网」开关：打开后 chat 模式也能拿到联网搜索、读网页和内嵌浏览器工具。
    @Published var chatWebEnabled: Bool {
        didSet { UserDefaults.standard.set(chatWebEnabled, forKey: Keys.chatWeb) }
    }
    /// 主题色 id，对应 Theme.accentOptions。改完立刻应用并落盘。
    @Published var accentName: String {
        didSet {
            UserDefaults.standard.set(accentName, forKey: Keys.accentName)
            Theme.applyAccent(id: accentName)
        }
    }
    /// 导入字体在 Documents/Fonts 里的 PostScript 名；空串表示系统字体。
    @Published var customFontName: String {
        didSet { UserDefaults.standard.set(customFontName, forKey: Keys.customFontName) }
    }
    /// 长按消息点「选择文本」时暂存的内容，ChatCard 用一个独立 sheet 展示。
    @Published var textSelection: String?
    /// 最近一批运行日志，设置页可以直接看（同时落盘 Documents/run.log）。
    @Published private(set) var runLogLines: [String] = []

    // MARK: - 运行状态

    @Published var isRunning = false
    @Published var streamPreview = ""
    @Published var reasoningPreview = ""
    @Published var statusLine = ""
    @Published var errorText: String?
    @Published var showSwitchWarning = false
    /// 长按「修改」把原文塞回输入框；ChatCard 取走后置空。
    static let systemPromptKey = "dsh.systemPromptOverride"

    /// 系统提示词覆盖：用户（或 agent 自己调 app_config）写的内容，非空时整段替换内置提示词。
    @Published var systemPromptOverride: String = ""
    /// 由 AttachmentPanel / SettingsView 置上，RootView 在最高层统一弹系统选择器。
    @Published var pickerRequest: PickerRequest?
    /// 挂载列表变化时 +1，设置页据此重新读 MountStore。
    @Published var mountsVersion = 0
    /// 全局累计 token（跨所有会话，落 UserDefaults）。设置页顶部显示。
    @Published private(set) var totalTokens: Int = 0

    @Published var draftInjection: String?
    /// 模型运行中反问的问题；用户在 sheet 里答完由 `answerQuestion` 清空。
    @Published var pendingQuestion: PendingQuestion?

    /// 一次性小提示（复制成功之类）。
    @Published var toast: String?
    @Published var availableModels: [ModelOption] = []
    @Published var isFetchingModels = false

    /// 记忆注入开关（设置页「记忆」里可以关）。关掉后系统提示词不拼记忆摘要。
    @Published var memoryInjectionEnabled: Bool = true {
        didSet { UserDefaults.standard.set(memoryInjectionEnabled, forKey: Keys.memoryInjection) }
    }

    /// 自动积累记忆开关。关掉后每轮结束不再提炼新记忆，但已有记忆照常注入。
    @Published var memoryAutoExtractEnabled: Bool = true {
        didSet { UserDefaults.standard.set(memoryAutoExtractEnabled, forKey: Keys.memoryAutoExtract) }
    }

    /// 当前页面。AI 通过 app_page 切页时更新，ViewsRoot 监听通知真正跳转。
    @Published var currentPage: AppPage = .chat
    /// 视图层收到这个通知后自己打开对应整页（AI 操控和设置页共用）。
    static let pageRequestNotification = Notification.Name("DSHPageRequest")
    /// 正在提炼记忆的会话，避免同一轮结束后重复发请求。
    private var extractingMemories: Set<UUID> = []
    /// 角色剧组的观察者：新增角色时给每个角色补一条子对话。
    private var rolePlaySync: AnyCancellable?

    private var pendingPrompt: String?
    private var runTask: Task<Void, Never>?
    /// 等用户回答 `ask_user` 的 continuation；回答或停止运行时恢复。
    private var questionContinuation: CheckedContinuation<String, Never>?
    /// 运行中用户插的话，下一轮请求组装时拼进去，用完即清。
    private var interruptNote: String?
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var backgroundedDuringRun = false
    /// 只放内存：重启 App 后重新提醒一次。
    private var warnedThisLaunch = false
    /// 被 stop 的旧任务收尾时不能改动新任务的状态。
    private var runID = UUID()
    /// 正在等模型起标题的会话。防止同一轮触发两次请求。
    private var autoTitling: Set<UUID> = []
    /// send 之后、真正开跑之前（可能中间插了个「别切走」确认框），附件得先存着。
    private var queuedAttachments: [AttachmentRef] = []

    private enum Keys {
        static let baseURL = "dsh.baseURL"
        static let model = "dsh.model"
        static let effort = "dsh.effort"
        static let maxRounds = "dsh.maxRounds"
        static let warnBeforeRun = "dsh.warnBeforeRun"
        static let cardOpacity = "dsh.cardOpacity"
        static let totalTokens = "dsh.totalTokens"
        static let chatWeb = "dsh.chatWeb"
        static let accentName = "dsh.accentName"
        static let customFontName = "dsh.customFontName"
        static let sheetBlur = "dsh.sheetBlur"
        static let memoryInjection = "dsh.memory.injection"
        static let memoryAutoExtract = "dsh.memory.autoExtract"
    }

    // MARK: - 生命周期

    init() {
        let defaults = UserDefaults.standard
        baseURL = defaults.string(forKey: Keys.baseURL) ?? "https://api.deepseek.com/anthropic"
        model = defaults.string(forKey: Keys.model) ?? "deepseek-flash"
        reasoningEffort = defaults.string(forKey: Keys.effort) ?? "high"
        let rounds = defaults.integer(forKey: Keys.maxRounds)
        maxRounds = rounds > 0 ? rounds : 24
        warnBeforeRun = defaults.object(forKey: Keys.warnBeforeRun) as? Bool ?? true
        chatWebEnabled = defaults.object(forKey: Keys.chatWeb) as? Bool ?? false
        let opacity = defaults.object(forKey: Keys.cardOpacity) as? Double ?? 0.72
        cardOpacity = opacity < 0.15 ? 0.72 : min(opacity, 1.0)
        sheetBlur = min(max(defaults.object(forKey: Keys.sheetBlur) as? Double ?? 16, 0), 40)
        let accentID = Theme.normalizedAccentID(defaults.string(forKey: Keys.accentName) ?? Theme.defaultAccentID)
        accentName = accentID
        Theme.applyAccent(id: accentID)
        customFontName = defaults.string(forKey: Keys.customFontName) ?? ""
        FontLoader.shared.registerSavedFonts()
        apiKey = Keychain.loadAPIKey()
        let first = ChatSession(title: SessionMode.work.title, mode: .work)
        sessions = [first]
        currentSessionID = first.id
        Workspace.prepare()
        PluginHost.shared.reload()
        loadSessions()
        totalTokens = defaults.integer(forKey: Keys.totalTokens)
        systemPromptOverride = UserDefaults.standard.string(forKey: AppModel.systemPromptKey) ?? ""
        memoryInjectionEnabled = defaults.object(forKey: Keys.memoryInjection) as? Bool ?? true
        memoryAutoExtractEnabled = defaults.object(forKey: Keys.memoryAutoExtract) as? Bool ?? true
        // 记忆落盘失败不能只停在记忆页：运行日志里也留一条，设置页能看到。
        MemoryStore.shared.onError = { [weak self] message in
            Task { @MainActor in self?.runLog(message) }
        }
        MemoryStore.shared.load()
        installAppControl()
        CompanionService.shared.bootstrap()
        // 通知 delegate 必须早于任何通知到达；AppModel.init 比界面出现更早。
        NotificationRouter.shared.attach(model: self)
        // 角色扮演开局点名 / 手动新建子智能体都会改 groups：新角色没有子对话时补一条并回填，
        // 角色扮演页的角色卡片才跳得进去。
        rolePlaySync = RolePlayStore.shared.$groups
            .sink { [weak self] groups in
                Task { @MainActor in self?.syncCastSessions(groups) }
            }
        Task { await CompanionService.shared.refreshPendingCount() }
        installWatchBridge()
        NotificationCenter.default.addObserver(forName: Tools.configChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.reloadConfig() }
        }
    }

    /// app_config 工具改完 UserDefaults 后会调这里，把新值同步回界面状态。
    func reloadConfig() {
        let defaults = UserDefaults.standard
        if let value = defaults.string(forKey: "dsh.baseURL") { baseURL = value }
        if let value = defaults.string(forKey: "dsh.model") { model = value }
        if let value = defaults.string(forKey: "dsh.effort") { reasoningEffort = value }
        let rounds = defaults.integer(forKey: "dsh.maxRounds")
        if rounds >= 4 { maxRounds = rounds }
        if let warn = defaults.object(forKey: "dsh.warnBeforeRun") as? Bool { warnBeforeRun = warn }
        if let web = defaults.object(forKey: Keys.chatWeb) as? Bool { chatWebEnabled = web }
        if let opacity = defaults.object(forKey: "dsh.cardOpacity") as? Double, opacity >= 0.15 {
            cardOpacity = min(opacity, 1.0)
        }
        if let blur = defaults.object(forKey: Keys.sheetBlur) as? Double {
            sheetBlur = min(max(blur, 0), 40)
        }
        if let accent = defaults.string(forKey: Keys.accentName) {
            accentName = Theme.normalizedAccentID(accent)
        }
        customFontName = defaults.string(forKey: Keys.customFontName) ?? ""
        systemPromptOverride = defaults.string(forKey: AppModel.systemPromptKey) ?? ""
        if let memory = defaults.object(forKey: Keys.memoryInjection) as? Bool {
            memoryInjectionEnabled = memory
        }
        if let auto = defaults.object(forKey: Keys.memoryAutoExtract) as? Bool {
            memoryAutoExtractEnabled = auto
        }
    }

    /// 系统选择器回来之后统一在这里落地：文件夹走授权，文件走附件。
    func handlePicked(_ urls: [URL], folders: Bool) {
        guard !urls.isEmpty else { return }
        if folders {
            for url in urls {
                do {
                    let mount = try MountStore.shared.add(url: url)
                    toast = "已授权文件夹：\(mount.name)"
                } catch {
                    toast = "文件夹没授权上：\(error.localizedDescription)"
                }
            }
            mountsVersion += 1
            return
        }
        for url in urls { addAttachment(from: url) }
    }

    /// 把外部选中的文件读进来（带安全作用域访问 + iCloud 下载兜底）。
    /// 返回 nil 表示成功；否则是给人看的失败原因，调用方要当场显示出来。
    @discardableResult
    func importAttachment(from url: URL) -> String? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            var data = try Data(contentsOf: url)
            if data.isEmpty {
                try FileManager.default.startDownloadingUbiquitousItem(at: url)
                data = try Data(contentsOf: url)
            }
            let type = UTType(filenameExtension: url.pathExtension)
            let isImage = type?.conforms(to: .image) ?? false
            let ref = try AttachmentStore.shared.save(data: data,
                                                     fileName: url.lastPathComponent,
                                                     mimeType: type?.preferredMIMEType ?? "application/octet-stream",
                                                     kind: isImage ? .image : .file)
            pendingAttachments.append(ref)
            toast = "已加入 \(url.lastPathComponent)"
            return nil
        } catch {
            let reason = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            toast = "文件没加上：\(reason)"
            return "读不到 \(url.lastPathComponent)：\(reason)"
        }
    }

    /// 兼容旧调用点。
    func addAttachment(from url: URL) {
        _ = importAttachment(from: url)
    }

    // MARK: - 会话操作

    var currentSession: ChatSession? {
        sessions.first { $0.id == currentSessionID }
    }

    var currentItems: [ChatItem] {
        currentSession?.items ?? []
    }

    func newSession() {
        newSession(mode: .work)
    }

    /// 新建会话。对话模式不加载工具、不弹「别切走」；工作模式才允许改文件。
    func newSession(mode: SessionMode) {
        guard !isRunning else { return }
        let session = ChatSession(title: mode.title, mode: mode)
        sessions.insert(session, at: 0)
        currentSessionID = session.id
        sortSessions()
        save()
    }

    /// 「自定义壁纸」：新开一个工作会话，让模型把单文件 HTML 写到工作目录的 wallpaper.html，
    /// 跑完自动装成壁纸。用户描述只要一句，剩下的排版约束由我们补全。
    func startCustomWallpaper(prompt: String) {
        guard !isRunning else { return }
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let session = ChatSession(title: "自定义壁纸", mode: .work)
        sessions.insert(session, at: 0)
        currentSessionID = session.id
        sortSessions()
        mutate(session.id) { $0.items.append(ChatItem(role: .user, text: trimmed)) }
        save()
        let instructions = """
        用户想要一张网页壁纸（HTML 背景）。他的描述是：

        \(trimmed)

        请用 write 在工作目录根下写一个单文件 HTML，路径固定为 wallpaper.html。硬性要求：
        - 单文件自包含：CSS/JS 全部内联，不引用任何外部网络资源（不要 CDN、不要外链图片/字体）。
        - 铺满整个屏幕：html、body 设 margin:0;padding:0;width:100%;height:100%;overflow:hidden；画面要适配任意宽高比，不能出现滚动条。
        - 按深色底设计，主体不要居中挤满（App 会在上面盖半透明面板，边缘留一点呼吸空间）。
        - 可以用 CSS 动画或 canvas，但不要请求摄像头/麦克风，不要出声。
        写完后用 file_info 确认 wallpaper.html 存在，再用一句话告诉用户效果。
        """
        startRun(prompt: instructions, appendUserMessage: false)
    }

    /// 自定义壁纸跑完后自动装上：只认标题为「自定义壁纸」的会话，且文件确实存在。
    private func applyGeneratedWallpaperIfNeeded(sessionID: UUID) {
        guard sessions.first(where: { $0.id == sessionID })?.title == "自定义壁纸" else { return }
        let url = Workspace.root.appendingPathComponent("wallpaper.html")
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try WallpaperStore.shared.importHTML(from: url)
            toast = "壁纸已经换上了"
        } catch {
            toast = "壁纸没装上：\((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
        }
    }

    /// 切换当前会话的模式。运行中不改，免得同一轮里规则前后不一致。
    func setMode(_ mode: SessionMode) {
        guard !isRunning else { return }
        mutate(currentSessionID) { session in
            guard session.mode != mode else { return }
            session.mode = mode
            if session.title == SessionMode.chat.title || session.title == SessionMode.work.title {
                session.title = mode.title
            }
        }
    }

    func select(_ id: UUID) {
        guard !isRunning else { return }
        currentSessionID = id
        // 用户在看哪条会话也算活跃：伴聊据此推迟到真正没人说话时再发。
        CompanionService.shared.noteUserActivity()
    }

    func deleteSession(_ id: UUID) {
        guard !isRunning, sessions.count > 1 else { return }
        sessions.removeAll { $0.id == id }
        if currentSessionID == id, let first = sessions.first {
            currentSessionID = first.id
        }
        save()
    }

    /// 删掉当前会话里的一条消息。运行中不让动，免得模型还在往这条会话里追加。
    func deleteItem(_ itemID: UUID) {
        guard !isRunning else {
            toast = "运行中先别删消息"
            return
        }
        mutate(currentSessionID) { session in
            session.items.removeAll { $0.id == itemID }
        }
    }

    /// 把一条 AI 回复当新会话的第一句用户消息接下去。
    /// 带工具调用的回复搬过去语义就断了，直接拒绝并给一句提示。
    func continueInNewSession(from item: ChatItem) {
        guard !isRunning else {
            toast = "运行中先别开新会话"
            return
        }
        guard item.role == .assistant else { return }
        guard item.toolCalls.isEmpty else {
            toast = "这条回复带工具调用，没法直接接"
            return
        }
        let text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            toast = "这条回复没有正文，接不下去"
            return
        }
        let mode = currentSession?.mode ?? .work
        let flat = text.replacingOccurrences(of: "\n", with: " ")
        let session = ChatSession(
            title: String(flat.prefix(18)),
            mode: mode,
            items: [ChatItem(role: .user, text: text)]
        )
        sessions.insert(session, at: 0)
        currentSessionID = session.id
        sortSessions()
        save()
    }

    // MARK: - 会话管理（重命名 / 置顶 / 多选删除 / 自动标题）

    /// 重命名。空标题直接忽略，免得列表里出现一行空白。
    func renameSession(_ id: UUID, title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        mutate(id) { $0.title = String(trimmed.prefix(40)) }
        save()
    }

    /// 置顶开关。置顶的排最上面，其余按最近更新时间。
    func togglePin(_ id: UUID) {
        mutate(id) { $0.pinned.toggle() }
        sortSessions()
        save()
    }

    /// 多选删除。全删空了就留一个新的工作会话，免得侧栏整块消失。
    func deleteSessions(_ ids: Set<UUID>) {
        guard !isRunning, !ids.isEmpty else { return }
        let remaining = sessions.filter { !ids.contains($0.id) }
        sessions = remaining.isEmpty ? [ChatSession(title: SessionMode.work.title, mode: .work)] : remaining
        if !sessions.contains(where: { $0.id == currentSessionID }) {
            currentSessionID = sessions[0].id
        }
        save()
    }

    /// 导入 DeepSeek App 导出的对话包。返回一句给用户看的结果。
    @discardableResult
    func importDeepSeekSessions(from url: URL) -> String {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let result = try DeepSeekImport.load(from: url)
            guard !result.sessions.isEmpty else { return "导出包里没有可导入的对话。" }
            sessions.insert(contentsOf: result.sessions, at: 0)
            currentSessionID = result.sessions[0].id
            sortSessions()
            save()
            let skipped = result.skipped > 0 ? "，跳过 \(result.skipped) 个空会话" : ""
            return "已导入 \(result.sessions.count) 个对话\(skipped)。"
        } catch {
            let reason = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return "导入失败：\(reason)"
        }
    }

    /// 置顶在前，同组按更新时间倒序。
    private func sortSessions() {
        sessions.sort { lhs, rhs in
            if lhs.pinned != rhs.pinned { return lhs.pinned }
            return lhs.updatedAt > rhs.updatedAt
        }
    }

    /// 第一轮回答结束后把这段对话总结成 ≤20 字的标题。
    /// 模型请求失败就退回「首条消息前 20 字」—— 至少比「新对话」有信息。
    private func autoTitleIfNeeded(sessionID: UUID) {
        guard !autoTitling.contains(sessionID) else { return }
        guard let session = sessions.first(where: { $0.id == sessionID }) else { return }
        let defaults = [SessionMode.chat.title, SessionMode.work.title]
        guard defaults.contains(session.title) else { return }
        guard let firstUser = session.items.first(where: { $0.role == .user })?.text else { return }
        let text = firstUser.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        autoTitling.insert(sessionID)

        let flat = text.replacingOccurrences(of: "\n", with: " ")
        let fallback = String(flat.prefix(20))
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, let url = MessagesAPI.endpoint(base: baseURL) else {
            applyTitle(fallback, sessionID: sessionID)
            return
        }
        let options = MessagesAPI.RequestOptions(
            model: "deepseek-flash",
            system: "你负责给对话起标题。只输出一个不超过 20 个字的中文标题，不加引号、不加标点、不解释。",
            effort: "off",
            maxTokens: 64,
            messages: [["role": "user", "content": "给这段用户需求起个标题：" + String(flat.prefix(400))]],
            tools: []
        )
        guard let body = MessagesAPI.body(options) else {
            applyTitle(fallback, sessionID: sessionID)
            return
        }
        let request = MessagesAPI.request(url: url, apiKey: key, body: body)
        Task { @MainActor [weak self] in
            var title = ""
            if let turn = try? await MessagesAPI.stream(request: request, onText: { _ in }, onReasoning: { _ in }) {
                title = turn.text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            title = title.replacingOccurrences(of: "\"", with: "")
                .replacingOccurrences(of: "「", with: "")
                .replacingOccurrences(of: "」", with: "")
                .replacingOccurrences(of: "\n", with: " ")
            if title.isEmpty { title = fallback }
            self?.applyTitle(String(title.prefix(20)), sessionID: sessionID)
        }
    }

    /// 只在标题还是默认值时写，避免覆盖用户手动改过的名字。
    private func applyTitle(_ title: String, sessionID: UUID) {
        autoTitling.remove(sessionID)
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let defaults = [SessionMode.chat.title, SessionMode.work.title]
        mutate(sessionID) { session in
            if defaults.contains(session.title) {
                session.title = trimmed
            }
        }
        sortSessions()
        save()
    }

    func clearCurrent() {
        guard !isRunning else { return }
        mutate(currentSessionID) { $0.items = [] }
    }

    // MARK: - 发送与任务循环

    func send(_ prompt: String) {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let modeName = currentSession?.mode == .work ? "work" : "chat"
        runLog("send: text=\(text.prefix(30)) mode=\(modeName)")
        CompanionService.shared.noteUserActivity(recent: text)
        let attachments = pendingAttachments
        // 运行中不取消任务、也不新开 runLoop：只把这句话塞进当前这一轮的下一轮请求。
        if isRunning, runTask != nil {
            guard !text.isEmpty else { return }
            mutate(currentSessionID) { session in
                session.items.append(ChatItem(role: .user, text: text))
            }
            interruptNote = text
            save()
            runLog("interrupt queued: \(text.prefix(30))")
            return
        }
        guard !text.isEmpty || !attachments.isEmpty, !isRunning else {
            runLog("early return at send: textEmpty=\(text.isEmpty) attachments=\(attachments.count) isRunning=\(isRunning)")
            return
        }
        var problem: String?
        if apiKey.trimmingCharacters(in: .whitespaces).isEmpty {
            problem = "还没填 API key。到设置里填一个，保存后再发。"
        } else if MessagesAPI.endpoint(base: baseURL) == nil {
            problem = "接口地址不可用：\(baseURL)"
        }
        if let problem {
            runLog("early return at send: \(problem)")
            errorText = problem
            return
        }
        queuedAttachments = attachments
        pendingAttachments = []
        startRun(prompt: text, appendUserMessage: true)
    }

    func confirmSwitchWarning() {
        showSwitchWarning = false
        warnedThisLaunch = true
        guard let prompt = pendingPrompt else { return }
        pendingPrompt = nil
        startRun(prompt: prompt, appendUserMessage: true)
    }

    func cancelSwitchWarning() {
        showSwitchWarning = false
        pendingPrompt = nil
    }

    func stop() {
        // 运行被停掉时，挂起的反问也要收尾，否则 continuation 永远不 resume。
        if let continuation = questionContinuation {
            questionContinuation = nil
            pendingQuestion = nil
            continuation.resume(returning: "（用户停止了这次运行）")
        }
        runTask?.cancel()
        runTask = nil
        isRunning = false
        statusLine = ""
        streamPreview = ""
        reasoningPreview = ""
        endBackgroundGrace()
    }

    /// 运行中向用户提问：挂起当前工具调用，直到用户在面板上作答。
    func askUser(question: String, options: [String]) async -> String {
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        // 工具是串行执行的，正常不会撞；真撞上先把旧 continuation 收掉，避免泄漏。
        if let old = questionContinuation {
            questionContinuation = nil
            pendingQuestion = nil
            old.resume(returning: "（上一条问题被新问题取代）")
        }
        return await withCheckedContinuation { continuation in
            questionContinuation = continuation
            pendingQuestion = PendingQuestion(question: text, options: options)
        }
    }

    /// 用户在反问面板上点选项或提交自己答的内容。
    func answerQuestion(_ text: String) {
        let answer = text.trimmingCharacters(in: .whitespacesAndNewlines)
        pendingQuestion = nil
        guard let continuation = questionContinuation else { return }
        questionContinuation = nil
        continuation.resume(returning: answer.isEmpty ? "（用户没有作答）" : answer)
    }

    func retry() {
        guard !isRunning else { return }
        let lastUser = currentItems.last { $0.role == .user }
        guard let prompt = lastUser?.text else { return }
        mutate(currentSessionID) { session in
            while let last = session.items.last, last.role != .user {
                session.items.removeLast()
            }
            if let last = session.items.last, last.role == .user {
                session.items.removeLast()
            }
        }
        startRun(prompt: prompt, appendUserMessage: true)
    }

    /// 把这条用户消息之后的内容全删掉，原文交回输入框让用户改完再发。
    func takeBackPrompt(_ itemID: UUID) -> String? {
        guard !isRunning else { return nil }
        let sessionID = currentSessionID
        var text: String?
        mutate(sessionID) { session in
            guard let index = session.items.firstIndex(where: { $0.id == itemID }) else { return }
            text = session.items[index].text
            session.items.removeSubrange(index..<session.items.endIndex)
        }
        save()
        return text
    }

    /// 重新生成最后一条回复：砍掉最后一次问答，用同一个提问重跑。
    func regenerateLastReply() {
        guard !isRunning else { return }
        let sessionID = currentSessionID
        var prompt: String?
        mutate(sessionID) { session in
            guard let userIndex = session.items.lastIndex(where: { $0.role == .user }) else { return }
            prompt = session.items[userIndex].text
            session.items.removeSubrange((userIndex + 1)..<session.items.endIndex)
        }
        save()
        guard let prompt, !prompt.isEmpty else {
            errorText = "这条提问没有文字内容，没法重新生成。"
            return
        }
        startRun(prompt: prompt, appendUserMessage: false)
    }

    func handleScenePhase(_ phase: ScenePhaseValue) {
        switch phase {
        case .active:
            if backgroundedDuringRun && isRunning {
                statusLine = "App 刚从后台回来，这一轮可能已经断了。"
            }
            backgroundedDuringRun = false
        case .background, .inactive:
            if isRunning { backgroundedDuringRun = true }
        }
    }

    private func startRun(prompt: String, appendUserMessage: Bool) {
        // 上一轮没送出去的插话不能漏到新一轮里。
        interruptNote = nil
        let sessionID = currentSessionID
        if appendUserMessage {
            let attachments = queuedAttachments
            queuedAttachments = []
            appendItem(ChatItem(role: .user, text: prompt, attachments: attachments), to: sessionID)
        }
        errorText = nil
        isRunning = true
        statusLine = "正在思考…"
        streamPreview = ""
        reasoningPreview = ""
        beginBackgroundGrace()
        let id = UUID()
        runID = id
        runLog("startRun: session=\(sessionID.uuidString.prefix(8)) runID=\(id.uuidString.prefix(8))")
        runTask = Task { [weak self] in
            guard let self else { return }
            await self.runLoop(sessionID: sessionID, runID: id)
        }
    }

    private func runLoop(sessionID: UUID, runID myID: UUID) async {
        runLog("runLoop 进入")
        let startedAt = Date()
        var round = 0
        var finishedNaturally = false

        while isRunning, runID == myID, round < maxRounds {
            round += 1
            runLog("loop round=\(round)")
            statusLine = currentSession?.mode == .chat ? "正在回答…" : "第 \(round) 轮：正在思考…"
            streamPreview = ""
            reasoningPreview = ""

            var turn: MessagesAPI.Turn?
            var lastError: Error?
            var attempt = 0
            // 长任务常见的「跑到一半没了」多数是流式连接被中途掐断（切后台、
            // 网络抖动、服务端 keep-alive 过期）。这类不是用户停止，重试两次
            // 比直接把错误摔到会话里强。
            while attempt < 3, turn == nil {
                attempt += 1
                do {
                    turn = try await performChat(sessionID: sessionID)
                    runLog("请求返回：\(turn?.text.count ?? 0) 字，工具 \(turn?.toolCalls.count ?? 0) 个")
                } catch is CancellationError {
                    runLog("early return at runLoop: CancellationError（任务被取消）")
                    return
                } catch {
                    lastError = error
                    guard runID == myID, isRunning else {
                        runLog("early return at runLoop: 请求失败后 runID 已变或已停止 (isRunning=\(isRunning))")
                        return
                    }
                    runLog("retry attempt=\(attempt) error=\(type(of: error)) \(error.localizedDescription)")
                    if attempt < 3, Self.isRetryable(error) {
                        statusLine = "连接断了，第 \(attempt) 次重连…"
                        streamPreview = ""
                        reasoningPreview = ""
                        try? await Task.sleep(nanoseconds: UInt64(attempt) * 1_200_000_000)
                        continue
                    }
                    break
                }
            }
            guard let finished = turn else {
                guard runID == myID else {
                    runLog("early return at runLoop: 重试结束且 runID 已被新任务替换")
                    return
                }
                runLog("runLoop: 三轮重试都失败，把错误写进会话")
                appendItem(ChatItem(role: .assistant, text: describe(lastError ?? MessagesAPI.Failure(message: "未知错误")), isError: true), to: sessionID)
                break
            }
            let assistantItem = ChatItem(
                role: .assistant,
                text: finished.text,
                toolCalls: finished.toolCalls,
                reasoning: finished.reasoning.isEmpty ? nil : finished.reasoning,
                reasoningSignature: finished.signature.isEmpty ? nil : finished.signature
            )
            appendItem(assistantItem, to: sessionID)
            streamPreview = ""
            recordTokens(input: finished.inputTokens, output: finished.outputTokens, sessionID: sessionID)

            if finished.toolCalls.isEmpty {
                finishedNaturally = true
                break
            }

            var returned: Set<String> = []
            for call in finished.toolCalls {
                if !isRunning || runID != myID { break }
                statusLine = "正在执行 \(call.name)…"
                let output = await executeTool(name: call.name, arguments: call.arguments)
                appendItem(
                    ChatItem(
                        role: .tool,
                        text: output,
                        toolCallId: call.id,
                        toolName: call.name,
                        isError: output.hasPrefix("错误：")
                    ),
                    to: sessionID
                )
                returned.insert(call.id)
            }

            if !isRunning || runID != myID {
                runLog("runLoop: 工具执行中被打断 (isRunning=\(isRunning))")
                let missing = finished.toolCalls.filter { !returned.contains($0.id) }
                if !missing.isEmpty {
                    for call in missing {
                        appendItem(
                            ChatItem(
                                role: .tool,
                                text: "错误：用户已停止任务，这个工具没有执行。",
                                toolCallId: call.id,
                                toolName: call.name,
                                isError: true
                            ),
                            to: sessionID
                        )
                    }
                }
                break
            }
        }

        if !finishedNaturally && round >= maxRounds && isRunning && runID == myID {
            appendItem(
                ChatItem(
                    role: .assistant,
                    text: "已经跑了 \(maxRounds) 轮工具，先停在这里。要接着做就再发一句话。",
                    isError: true
                ),
                to: sessionID
            )
        }

        let loopReason: String
        if finishedNaturally {
            loopReason = "natural"
        } else if !isRunning {
            loopReason = "stopped"
        } else if runID != myID {
            loopReason = "interrupted"
        } else if round >= maxRounds {
            loopReason = "maxRounds"
        } else {
            loopReason = "error"
        }
        runLog("loop done: reason=\(loopReason)")

        guard runID == myID else {
            runLog("early return at runLoop: 收尾时 runID 已被新任务替换")
            return
        }
        let elapsed = Date().timeIntervalSince(startedAt)
        mutate(sessionID) { $0.lastRunSeconds = elapsed }
        streamPreview = ""
        reasoningPreview = ""
        statusLine = ""
        isRunning = false
        runTask = nil
        endBackgroundGrace()
        save()
        autoTitleIfNeeded(sessionID: sessionID)
        applyGeneratedWallpaperIfNeeded(sessionID: sessionID)
        extractMemoriesIfNeeded(sessionID: sessionID)
    }

    /// 只有「连接被中途掐断」这类错误值得重试；参数错、鉴权错、服务端 4xx
    /// 重试也没用，直接报错更快。
    static func isRetryable(_ error: Error) -> Bool {
        if error is CancellationError { return false }
        if let failure = error as? MessagesAPI.Failure {
            // 协议层失败默认不重试；连接被判死这类会在 Failure 里标 retryable。
            return failure.retryable
        }
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .networkConnectionLost, .timedOut, .cannotConnectToHost,
             .cannotFindHost, .dnsLookupFailed, .notConnectedToInternet,
             .secureConnectionFailed, .serverCertificateUntrusted,
             .badServerResponse, .dataNotAllowed:
            return true
        default:
            return false
        }
    }

    /// 把一轮任务的运行轨迹写进 Documents/run.log（Files App 可见），
    /// 记录「跑到一半自己停」这种没报错的死法到底停在哪一步。
    /// 内存里只留最近 200 行；文件超过 512KB 就整体重写成最近 200 行。
    func runLog(_ text: String) {
        let line = Self.runLogFormatter.string(from: Date()) + " " + text
        runLogLines.append(line)
        if runLogLines.count > 200 {
            let overflow = IndexSet(integersIn: 0..<(runLogLines.count - 200))
            for index in overflow.reversed() { runLogLines.remove(at: index) }
        }

        let url = Self.runLogURL
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        if size > 512 * 1024 {
            let tail = runLogLines.suffix(200).joined(separator: "\n") + "\n"
            if let data = tail.data(using: .utf8) { try? data.write(to: url, options: .atomic) }
            return
        }
        guard let data = (line + "\n").data(using: .utf8) else { return }
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: url, options: .atomic)
        }
    }

    /// 清空内存里的日志和 Documents/run.log。
    func clearRunLog() {
        runLogLines.removeAll()
        try? FileManager.default.removeItem(at: Self.runLogURL)
    }

    private static let runLogURL: URL = {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("run.log")
    }()

    private static let runLogFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    // MARK: - 网络

    /// 流式请求专用 session。URLSession.shared 的默认超时和缓存策略不适合长连接：
    /// 请求级超时放到 180 秒，资源级 30 分钟，没网时等连接而不是立刻失败。
    private static let streamingSession: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 180
        configuration.timeoutIntervalForResource = 1800
        configuration.waitsForConnectivity = true
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
    }()

    private func performChat(sessionID: UUID) async throws -> MessagesAPI.Turn {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            runLog("early return at performChat: 没有 API key")
            throw MessagesAPI.Failure(message: "没有 API key。")
        }
        guard let url = MessagesAPI.endpoint(base: baseURL) else {
            runLog("early return at performChat: 接口地址不合法 \(baseURL)")
            throw MessagesAPI.Failure(message: "接口地址不合法：\(baseURL)")
        }
        let options = MessagesAPI.RequestOptions(
            model: model,
            system: systemPrompt(sessionID: sessionID),
            effort: reasoningEffort,
            maxTokens: 8192,
            messages: wireMessages(sessionID: sessionID),
            tools: wireTools(sessionID: sessionID)
        )
        guard let payload = MessagesAPI.body(options) else {
            runLog("early return at performChat: 请求体无法编码成 JSON")
            throw MessagesAPI.Failure(message: "请求体无法编码成 JSON。")
        }
        var request = MessagesAPI.request(url: url, apiKey: key, body: payload)
        // 看门狗 120 秒先动手；URLSession 自己的数据间隔超时放到 180 秒，别抢在它前面。
        request.timeoutInterval = 180
        runLog("request: url=\(url.absoluteString) model=\(model) effort=\(reasoningEffort)")

        let heartbeat = StreamHeartbeat()
        let flags = StreamDeltaFlags()
        let box = StreamTurnBox()
        let streamSession = Self.streamingSession

        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    let turn = try await MessagesAPI.stream(
                        request: request,
                        session: streamSession,
                        onLine: { heartbeat.touch() },
                        onResponse: { code in
                            Task { @MainActor [weak self] in self?.runLog("response: status=\(code)") }
                        },
                        onText: { delta in
                            if flags.firstText() {
                                Task { @MainActor [weak self] in self?.runLog("firstDelta: text") }
                            }
                            Task { @MainActor [weak self] in self?.streamPreview += delta }
                        },
                        onReasoning: { delta in
                            if flags.firstReasoning() {
                                Task { @MainActor [weak self] in self?.runLog("firstDelta: reasoning") }
                            }
                            Task { @MainActor [weak self] in self?.reasoningPreview += delta }
                        }
                    )
                    box.store(turn)
                }
                group.addTask {
                    while true {
                        do {
                            try await Task.sleep(nanoseconds: 5_000_000_000)
                        } catch {
                            return
                        }
                        if heartbeat.idleSeconds() >= 120 {
                            throw MessagesAPI.Failure(
                                message: "120 秒没有收到任何数据，判定连接已死",
                                retryable: true
                            )
                        }
                    }
                }
                try await group.next()
                group.cancelAll()
            }
        } catch {
            runLog("performChat failed: \(type(of: error)) \(error.localizedDescription)")
            throw error
        }

        guard let turn = box.take() else {
            if Task.isCancelled {
                runLog("early return at performChat: CancellationError（取消后没有拿到结果）")
                throw CancellationError()
            }
            runLog("early return at performChat: 流异常结束，没有拿到 Turn")
            throw MessagesAPI.Failure(message: "流异常结束。")
        }
        runLog("streamEnd: stop=\(turn.stopReason) in=\(turn.inputTokens) out=\(turn.outputTokens)")
        return turn
    }

    /// 从 `/models` 拉模型列表；失败只提示，不改当前选择。
    func fetchModels() async {
        guard let url = MessagesAPI.modelsURL(base: baseURL) else {
            errorText = "接口地址不合法，没法拉模型列表。"
            return
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "accept")
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty {
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue("Bearer \(key)", forHTTPHeaderField: "authorization")
        }
        isFetchingModels = true
        defer { isFetchingModels = false }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200 else {
                throw MessagesAPI.Failure(message: "拉模型列表失败：HTTP \(code)")
            }
            availableModels = Self.parseModels(data)
            if availableModels.isEmpty {
                throw MessagesAPI.Failure(message: "接口没返回任何模型。")
            }
            if !availableModels.contains(where: { $0.id == model }), let first = availableModels.first {
                model = first.id
            }
        } catch {
            errorText = describe(error)
        }
    }

    static func parseModels(_ data: Data) -> [ModelOption] {
        let object = (try? JSONSerialization.jsonObject(with: data, options: []))
        var entries: [[String: Any]] = []
        if let root = object as? [String: Any] {
            entries = (root["data"] as? [[String: Any]]) ?? (root["models"] as? [[String: Any]]) ?? []
        } else if let root = object as? [[String: Any]] {
            entries = root
        }
        var options: [ModelOption] = []
        for entry in entries {
            guard let id = entry["id"] as? String ?? entry["name"] as? String, !id.isEmpty else { continue }
            let name = (entry["display_name"] as? String) ?? (entry["name"] as? String) ?? id
            options.append(ModelOption(id: id, name: name))
        }
        return options
    }

    // MARK: - 请求组装

    /// 插件工具优先：插件注册的名字与内置工具重名时插件会被改名，所以不会撞。
    private func executeTool(name: String, arguments: String) async -> String {
        runLog("tool: \(name) args=\(arguments.prefix(80))")
        let output = await executeToolBody(name: name, arguments: arguments)
        runLog("tool done: \(name) \(output.prefix(80))")
        return output
    }

    private func executeToolBody(name: String, arguments: String) async -> String {
        if PluginHost.shared.hasTool(name) {
            do {
                return try await PluginHost.shared.call(name: name, arguments: arguments)
            } catch {
                let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                return "错误：\(text)"
            }
        }
        if BuiltinTools.handles(name) {
            do {
                return try await BuiltinTools.execute(name: name, arguments: arguments)
            } catch {
                return "错误：" + ((error as? LocalizedError)?.errorDescription ?? String(describing: error))
            }
        }
        if AppControlTool(rawValue: name) != nil {
            return AppControl.shared.execute(name: name, arguments: arguments)
        }
        if name == "ask_user" {
            var dict: [String: Any] = [:]
            if let data = arguments.data(using: .utf8),
               let object = try? JSONSerialization.jsonObject(with: data),
               let parsed = object as? [String: Any] {
                dict = parsed
            }
            let question = (dict["question"] as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !question.isEmpty else { return "错误：question 不能为空" }
            let rawOptions = dict["options"] as? String ?? ""
            let options = rawOptions
                .split(separator: "|")
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let answer = await askUser(question: question, options: options)
            return "用户回答：\(answer)"
        }
        if name == "browser_open" {
            let target = browserURLArgument(arguments)
            guard !target.isEmpty else { return "错误：缺少 url 参数" }
            return await MainActor.run { BrowserBridge.shared.open(target) }
        }
        if name == "browser_read" {
            let bridge = await MainActor.run { BrowserBridge.shared }
            return await bridge.read()
        }
        return await Tools.execute(name: name, arguments: arguments)
    }

    /// 从工具参数 JSON 里取 url；模型有时直接给裸网址，那就整串当前提。
    private func browserURLArgument(_ arguments: String) -> String {
        if let data = arguments.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data),
           let dict = object as? [String: Any],
           let url = dict["url"] as? String {
            return url.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let raw = arguments.trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.hasPrefix("{") ? "" : raw
    }

    private func wireTools(sessionID: UUID) -> [[String: Any]] {
        // 对话模式也拿全部本地工具；只有联网类（web_search / web_fetch / 浏览器）受「联网」开关控制。
        let isChat = sessions.first(where: { $0.id == sessionID })?.mode == .chat
        if isChat {
            let localSpecs = (Tools.specs + PluginHost.shared.toolSpecs() + BuiltinTools.specs)
                .filter { $0.function.name != "web_search" && $0.function.name != "web_fetch" }
            guard chatWebEnabled else { return localSpecs.map { toolPayload($0) } + roleplayToolPayloads() }
            var specs = localSpecs
            specs += BuiltinTools.specs.filter { $0.function.name == "web_search" }
            specs += Tools.specs.filter { $0.function.name == "web_fetch" }
            return specs.map { toolPayload($0) } + browserToolPayloads() + roleplayToolPayloads()
        }
        let specs = Tools.specs + PluginHost.shared.toolSpecs() + BuiltinTools.specs
        // 其它 App 操控工具只在工作模式暴露：聊天里让它自己翻页改设置太容易越界。
        // 角色扮演例外：用户在对话里同意开启后，需要 app_roleplay 把页面打开。
        return specs.map { toolPayload($0) } + browserToolPayloads() + AppControlTool.definitionsJSON()
    }

    /// 对话模式只放 `app_roleplay` 一个 App 操控工具，够打开角色扮演页，不给翻页/改设置的权限。
    private func roleplayToolPayloads() -> [[String: Any]] {
        return AppControlTool.definitionsJSON().filter { ($0["name"] as? String) == "app_roleplay" }
    }

    /// 一条 ToolSpec 转成 Messages API 的 tools 数组元素。
    private func toolPayload(_ spec: ToolSpec) -> [String: Any] {
        var properties: [String: Any] = [:]
        for (key, value) in spec.function.parameters.properties {
            properties[key] = ["type": value.type, "description": value.description]
        }
        let schema: [String: Any] = [
            "type": "object",
            "properties": properties,
            "required": spec.function.parameters.required,
        ]
        return [
            "name": spec.function.name,
            "description": spec.function.description,
            "input_schema": schema,
        ]
    }

    /// 内置浏览器两个工具的手写 spec：它们不经过 ToolSpec，直接给 wire 结构。
    private func browserToolPayloads() -> [[String: Any]] {
        let openProperties: [String: Any] = [
            "url": ["type": "string", "description": "要打开的网址，要带 http 或 https"],
        ]
        let openSchema: [String: Any] = [
            "type": "object",
            "properties": openProperties,
            "required": ["url"],
        ]
        let readSchema: [String: Any] = [
            "type": "object",
            "properties": [String: Any](),
            "required": [String](),
        ]
        return [
            [
                "name": "browser_open",
                "description": "在内置浏览器里打开一个网址，返回当前页面标题。要用户看网页时调它。",
                "input_schema": openSchema,
            ],
            [
                "name": "browser_read",
                "description": "读取内置浏览器当前页面的正文文本，不需要参数。",
                "input_schema": readSchema,
            ],
        ]
    }

    /// 会话历史 → Messages API 的 messages 数组。
    ///
    /// 三条硬约定：tool_result 必须放在 user 消息里且紧跟对应 tool_use；
    /// 连续同角色消息合并；thinking 只在带签名时回放（没有签名服务端会拒），
    /// 推理关闭时不回放任何 thinking 块。
    private func wireMessages(sessionID: UUID) -> [[String: Any]] {
        let items = sessions.first { $0.id == sessionID }?.items ?? []
        var messages: [[String: Any]] = []
        var pendingResults: [[String: Any]] = []

        func flushResults() {
            guard !pendingResults.isEmpty else { return }
            messages.append(["role": "user", "content": pendingResults])
            pendingResults = []
        }

        func appendText(role: String, text: String) {
            guard !text.isEmpty else { return }
            let block: [String: Any] = ["type": "text", "text": text]
            if var last = messages.last, (last["role"] as? String) == role,
               let existing = last["content"] as? [[String: Any]],
               existing.allSatisfy({ ($0["type"] as? String) == "text" }) {
                var blocks = existing
                blocks.append(block)
                last["content"] = blocks
                messages[messages.count - 1] = last
            } else {
                messages.append(["role": role, "content": [block]])
            }
        }

        for item in items {
            switch item.role {
            case .user:
                flushResults()
                if item.attachments.isEmpty {
                    appendText(role: "user", text: item.text)
                } else {
                    var blocks: [[String: Any]] = []
                    for ref in item.attachments {
                        if ref.kind == .image, let data = AttachmentStore.shared.base64(for: ref) {
                            blocks.append([
                                "type": "image",
                                "source": ["type": "base64", "media_type": ref.mimeType, "data": data],
                            ])
                            continue
                        }
                        blocks.append(["type": "text", "text": fileAttachmentNote(ref)])
                    }
                    if !item.text.isEmpty {
                        blocks.append(["type": "text", "text": item.text])
                    }
                    messages.append(["role": "user", "content": blocks])
                }
            case .assistant:
                flushResults()
                var blocks: [[String: Any]] = []
                if reasoningEffort != "off", let reasoning = item.reasoning, let signature = item.reasoningSignature, !signature.isEmpty {
                    blocks.append(["type": "thinking", "thinking": reasoning, "signature": signature])
                }
                if !item.text.isEmpty {
                    blocks.append(["type": "text", "text": item.text])
                }
                for call in item.toolCalls {
                    let input: Any = (try? JSONSerialization.jsonObject(with: Data(call.arguments.utf8), options: [])) ?? [:]
                    blocks.append(["type": "tool_use", "id": call.id, "name": call.name, "input": input])
                }
                if !blocks.isEmpty {
                    messages.append(["role": "assistant", "content": blocks])
                }
            case .tool:
                let text = item.text.isEmpty ? "（没有输出）" : item.text
                var block: [String: Any] = [
                    "type": "tool_result",
                    "tool_use_id": item.toolCallId ?? "",
                    "content": [["type": "text", "text": text]],
                ]
                if item.isError { block["is_error"] = true }
                pendingResults.append(block)
            }
        }
        flushResults()
        // 运行中插话：只发一次，拼进最后一条 user 消息，避免出现连续同角色消息。
        if let note = interruptNote {
            interruptNote = nil
            let block: [String: Any] = ["type": "text", "text": "用户在你运行中插话说：\(note)"]
            if var last = messages.last, (last["role"] as? String) == "user",
               let existing = last["content"] as? [[String: Any]] {
                var blocks = existing
                blocks.append(block)
                last["content"] = blocks
                messages[messages.count - 1] = last
            } else {
                messages.append(["role": "user", "content": [block]])
            }
        }
        return messages
    }

    /// 文件类附件塞不进图片块，只能把「在哪儿、多大」写进文本，让模型自己用工具去读。
    private func fileAttachmentNote(_ ref: AttachmentRef) -> String {
        if let local = mirrorAttachment(ref) {
            return "（用户上传了文件：\(ref.fileName)，\(ref.byteCount) 字节，已复制到工作目录 \(local)，可以用 read 读。）"
        }
        return "（用户上传了文件：\(ref.fileName)，\(ref.byteCount) 字节，但复制到工作目录失败，读不到内容。）"
    }

    /// 工具只能访问工作目录与挂载目录，所以把附件副本放进 workspace/attachments 才能被 read 读到。
    private func mirrorAttachment(_ ref: AttachmentRef) -> String? {
        guard ref.kind == .file else { return nil }
        let manager = FileManager.default
        let folder = Workspace.root.appendingPathComponent("attachments", isDirectory: true)
        let target = folder.appendingPathComponent(ref.storedName)
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            if manager.fileExists(atPath: target.path) {
                try manager.removeItem(at: target)
            }
            try manager.copyItem(at: AttachmentStore.shared.url(for: ref), to: target)
            return "attachments/" + ref.storedName
        } catch {
            return nil
        }
    }

    func systemPrompt(sessionID: UUID) -> String {
        let base = basePrompt(sessionID: sessionID)
        let override = systemPromptOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        if override.isEmpty { return base }
        return override + "\n\n" + base
    }

    func basePrompt(sessionID: UUID) -> String {
        let isChat = sessions.first(where: { $0.id == sessionID })?.mode == .chat
        // 桌面端原文里模型名是插件插值；这里用用户当前选的模型名替换同一个占位符。
        let persona = DSHPrompt.desktop.replacingOccurrences(of: "{{model}}", with: model)
        var prompt = persona + "\n\n"
        // 记忆摘要只追加在桌面人格之后、iPad 附录之前；开关关掉时整段不出现。
        if memoryInjectionEnabled {
            let memory = MemoryStore.shared.promptContext(sessionID: sessionID.uuidString)
            if !memory.isEmpty {
                prompt += memory + "\n\n"
            }
        }
        // 角色扮演：主对话得知道现在有哪个剧组、在演什么，不然「他们」是谁全靠猜。
        let rolePlay = RolePlayStore.shared.promptFragment(for: sessionID)
        if !rolePlay.isEmpty {
            prompt += rolePlay + "\n\n"
        }
        // 如果这个会话是某个角色的子智能体，把那个人设注入系统提示词。
        let castPersona = RolePlayStore.shared.personaFragment(for: sessionID)
        if !castPersona.isEmpty {
            prompt += castPersona + "\n\n"
        }
        return prompt
            + DSHPrompt.ipadAppendix(toolNames: activeToolNames(isChat: isChat), mode: isChat ? "chat" : "work")
    }

    /// 当前模式真正发给模型的工具名，用于系统提示词里的「可用工具」。
    private func activeToolNames(isChat: Bool) -> [String] {
        if isChat {
            var names = ["ask_user", "app_roleplay"]
            if chatWebEnabled {
                names += ["web_search", "web_fetch", "browser_open", "browser_read"]
            }
            return names
        }
        let specs = Tools.specs + PluginHost.shared.toolSpecs() + BuiltinTools.specs
        return specs.map { $0.function.name } + ["browser_open", "browser_read"]
    }

    private func nowString() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss zzz"
        formatter.locale = Locale(identifier: "zh_CN")
        return formatter.string(from: Date())
    }

    private func describe(_ error: Error) -> String {
        if backgroundedDuringRun {
            backgroundedDuringRun = false
            return "任务中断：刚才 App 在后台被 iPadOS 挂起，网络连接被切断了。回来重发一次。"
        }
        if let failure = error as? MessagesAPI.Failure { return failure.message }
        if let failure = error as? LocalizedError, let text = failure.errorDescription { return text }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorNotConnectedToInternet: return "没有网络连接。"
            case NSURLErrorTimedOut: return "请求超时，再试一次。"
            case NSURLErrorCancelled: return "请求被取消。"
            case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed: return "找不到服务器：\(baseURL)"
            case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateUntrusted: return "HTTPS 证书校验失败。"
            default: break
            }
        }
        return ns.localizedDescription
    }

    // MARK: - 后台宽限

    private func beginBackgroundGrace() {
        endBackgroundGrace()
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "dsh-turn") { [weak self] in
            Task { @MainActor in self?.endBackgroundGrace() }
        }
    }

    private func endBackgroundGrace() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    // MARK: - 持久化

    private var storeURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("sessions.json")
    }

    /// 点开伴聊通知后把正文落进「伴聊」会话；没有这个会话就新建一个。
    func acceptCompanionMessage(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let item = ChatItem(role: .assistant, text: trimmed)
        if let existing = sessions.first(where: { $0.title == "伴聊" }) {
            appendItem(item, to: existing.id)
            currentSessionID = existing.id
            sortSessions()
            save()
        } else {
            let session = ChatSession(title: "伴聊", mode: .chat, items: [item])
            sessions.insert(session, at: 0)
            currentSessionID = session.id
            sortSessions()
            save()
        }
    }

    /// 给还没有子对话的角色建一条会话并回填，角色扮演页的卡片才能跳进去。
    /// 由 `RolePlayStore.$groups` 的订阅驱动，开局点名和手动新建子智能体都覆盖到。
    private func syncCastSessions(_ groups: [RPGroup]) {
        var added = false
        for group in groups {
            for cast in group.casts where cast.status != .removed {
                let hasSession = !cast.sessionID.isEmpty
                    && sessions.contains { $0.id.uuidString == cast.sessionID }
                guard !hasSession else { continue }
                let session = ChatSession(title: cast.name, mode: .chat)
                sessions.insert(session, at: 0)
                RolePlayStore.shared.setCastSession(groupID: group.id,
                                                   castID: cast.id,
                                                   sessionID: session.id.uuidString)
                added = true
            }
        }
        guard added else { return }
        sortSessions()
        save()
    }

    /// 角色扮演页的「新建子智能体」：建 cast、建一条真实子会话，并把两者绑起来。
    /// 子会话的系统提示词由 `RolePlayStore.personaFragment(for:)` 按绑定关系注入。
    /// 返回 nil 表示位置满了（已排进候补队列）或名字为空。
    @discardableResult
    func createRolePlaySubAgent(groupID: String, name: String, persona: String) -> RPCast? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let cast = RolePlayStore.shared.addCast(groupID: groupID,
                                                      name: trimmed,
                                                      persona: persona) else {
            return nil
        }
        // 同名角色已经存在，且子会话还在：不重复建会话；绑定失效则重建一条。
        if !cast.sessionID.isEmpty,
           sessions.contains(where: { $0.id.uuidString == cast.sessionID }) {
            return cast
        }

        let session = ChatSession(title: trimmed, mode: .chat)
        sessions.insert(session, at: 0)
        RolePlayStore.shared.setCastSession(groupID: groupID,
                                            castID: cast.id,
                                            sessionID: session.id.uuidString)
        sortSessions()
        save()
        return RolePlayStore.shared.cast(groupID: groupID, castID: cast.id) ?? cast
    }

    /// 智能体团队的汇总结果：单独存成一个会话，别跟着执行页一起消失。
    func acceptAgentTeamResult(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let session = ChatSession(title: "智能体团队",
                                  mode: .chat,
                                  items: [ChatItem(role: .assistant, text: trimmed)])
        sessions.insert(session, at: 0)
        currentSessionID = session.id
        sortSessions()
        save()
    }

    private func appendItem(_ item: ChatItem, to sessionID: UUID) {
        mutate(sessionID) { session in
            session.items.append(item)
            if item.role == .user, session.title == "新会话" {
                session.title = String(item.text.prefix(18))
            }
        }
    }

    /// 把一轮请求的 usage 记到会话和全局。服务端偶尔回 0（比如流被中断），
    /// 这种情况跳过，免得把已累计的数字清零。
    // MARK: - 屏幕识别（由 screen_watch 工具驱动）

    /// 识别是否在跑。
    @Published var watchActive = false
    /// 开始识别时需要弹出「解释 + 系统广播按钮」那一页。
    @Published var showWatchStart = false

    /// 已经收到的帧数、最近一帧到达时间（给设置页和工具状态看）。
    @Published private(set) var watchFrames = 0
    @Published private(set) var watchLastFrameAt: Date?

    private var watchPoll: Task<Void, Never>?
    /// 上一次已经发出去识别的那帧时间戳，用来去重。
    private var lastFrameStamp: Double = 0
    /// 上一次识别还没回来就不再发新帧，避免堆积。
    private var watchInFlight = false

    /// 把工具调用接到界面动作上。初始化时调用一次。
    @MainActor
    private func installWatchBridge() {
        Tools.watchStart = { [weak self] prompt, interval in
            guard let self else { return "错误：App 已经关闭。" }
            return self.beginScreenWatch(prompt: prompt, interval: interval)
        }
        Tools.watchStop = { [weak self] in
            guard let self else { return "错误：App 已经关闭。" }
            return self.endScreenWatch()
        }
        Tools.watchStatus = { [weak self] in
            guard let self else { return "错误：App 已经关闭。" }
            return self.screenWatchStatus()
        }
    }

    /// 把配置写进 App Group，并弹出「开始直播」那一页（iOS 只允许用户亲手点开始）。
    func beginScreenWatch(prompt: String, interval: Double) -> String {
        let key = Keychain.loadAPIKey()
        guard !key.isEmpty else {
            return "错误：还没设置 DeepSeek API key，识别跑不起来。先让用户去设置里填 key。"
        }
        var config = WatchShared.load()
        config.apiKey = key
        config.baseURL = baseURL
        config.model = "deepseek-flash"
        config.effort = "off"
        if !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            config.prompt = prompt
        }
        config.intervalSeconds = min(5, max(1, interval))
        config.enabled = true
        config.notify = true
        WatchShared.save(config)
        WatchShared.clearFrames()
        // 扩展读不到 App Group 时用这条 loopback 通道取配置（重签后 entitlement 常丢）。
        WatchConfigServer.shared.serve(config)

        watchFrames = 0
        watchLastFrameAt = nil
        lastFrameStamp = 0
        watchActive = true
        showWatchStart = true
        requestWatchNotificationPermission()
        startWatchPolling()
        return "已准备好屏幕识别（flash 模型 + 推理关，每 \(Int(config.intervalSeconds)) 秒取一帧）。现在界面上已经弹出「开始直播」那一页，需要用户亲手点一下里面的圆钮 —— 这是 iOS 的硬限制。点完之后请再调一次 action=status 确认收到画面；在拿到帧之前，不要对用户说「没开启」或「失败」，那只是用户还没点按钮。"
    }

    func endScreenWatch() -> String {
        var config = WatchShared.load()
        config.enabled = false
        WatchShared.save(config)
        watchPoll?.cancel()
        watchPoll = nil
        watchActive = false
        watchInFlight = false
        WatchShared.clearFrames()
        WatchConfigServer.shared.stop()
        appendItem(ChatItem(role: .assistant, text: "屏幕识别已结束。", tag: "watch"), to: currentSessionID)
        return "屏幕识别已停止，产生的记录在对话里折叠成「屏幕识别信息」一组。"
    }

    /// 设置页「保存设置」用的启动入口：复用 `beginScreenWatch` 后面的同一套循环，
    /// 但不弹开始页、不改模型参数 —— 用户已经在设置页把 key、间隔、提示词填好了。
    /// 保存即开始轮询，之后从控制中心点系统广播按钮启动扩展即可。
    func startWatchFromSettings(_ config: WatchShared.Config) {
        var config = config
        if config.apiKey.isEmpty {
            config.apiKey = Keychain.loadAPIKey()
        }
        // `pollWatchFrames` 认的是 App 主钥匙串；重签后钥匙串可能读不到，而共享容器里还有
        // 上次保存的 key。主钥匙串为空时补一份，保证 App 侧轮询和扩展用同一把 key。
        if Keychain.loadAPIKey().isEmpty, !config.apiKey.isEmpty {
            Keychain.saveAPIKey(config.apiKey)
        }
        config.enabled = true
        WatchShared.save(config)
        WatchShared.clearFrames()
        // 扩展读不到 App Group 时用这条 loopback 通道取配置（重签后 entitlement 常丢）。
        WatchConfigServer.shared.serveSaved()

        watchFrames = 0
        watchLastFrameAt = nil
        lastFrameStamp = 0
        watchInFlight = false
        watchActive = true
        requestWatchNotificationPermission()
        startWatchPolling()
    }

    /// 设置页的停止按钮：停 loopback、停轮询、清掉共享帧，不再往对话里追加记录。
    /// 扩展本身还在广播时，用户仍要从控制中心的红条停掉它 —— 这里只管 App 这一侧。
    func stopWatchFromSettings() {
        var config = WatchShared.load()
        config.enabled = false
        WatchShared.save(config)
        watchPoll?.cancel()
        watchPoll = nil
        watchActive = false
        watchInFlight = false
        WatchShared.clearFrames()
        WatchConfigServer.shared.stop()
    }

    private func screenWatchStatus() -> String {
        let config = WatchShared.load()
        if !watchActive {
            return "屏幕识别没在跑。需要时调 action=start。"
        }
        let group = WatchShared.groupAvailable ? "可用" : "不可用"
        if let last = watchLastFrameAt {
            let ago = Int(Date().timeIntervalSince(last))
            return "屏幕识别在跑：已收到 \(watchFrames) 帧，最近一帧 \(ago) 秒前，每 \(Int(config.intervalSeconds)) 秒取一帧。共享容器：\(group)。要停就调 action=stop。"
        }
        return "已准备好，但还没收到任何画面（0 帧）。这通常表示用户还没点系统里那个「开始直播」圆钮 —— 不要判定失败，先提醒用户点一下，再调一次 status。共享容器：\(group)。"
    }

    private func requestWatchNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            Task { @MainActor in
                self.toast = granted ? "通知权限已允许：识别结果会弹通知" : "通知权限被拒绝：结果只会出现在对话里"
            }
        }
    }

    private func startWatchPolling() {
        watchPoll?.cancel()
        watchPoll = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard let self else { return }
                await MainActor.run { self.pollWatchFrames() }
            }
        }
    }

    /// 主 App 从共享容器读扩展写下的帧，自己发请求、自己出结果 —— 扩展只负责截图。
    private func pollWatchFrames() {
        guard watchActive, !watchInFlight, let frame = WatchShared.takeFrame(after: lastFrameStamp) else { return }
        lastFrameStamp = frame.stamp
        watchFrames += 1
        watchLastFrameAt = Date(timeIntervalSince1970: frame.stamp)
        watchInFlight = true

        var config = WatchShared.load()
        config.apiKey = Keychain.loadAPIKey()
        config.baseURL = baseURL
        config.model = "deepseek-flash"
        config.effort = "off"
        let jpegBase64 = frame.jpeg.base64EncodedString()
        let sessionID = currentSessionID

        Task { [weak self] in
            let outcome: Result<String, Error>
            do {
                outcome = .success(try await WatchVision.ask(jpegBase64: jpegBase64, config: config))
            } catch {
                outcome = .failure(error)
            }
            await MainActor.run {
                guard let self else { return }
                self.watchInFlight = false
                switch outcome {
                case .success(let text):
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    WatchShared.recordResult(trimmed)
                    self.appendItem(ChatItem(role: .assistant, text: trimmed, tag: "watch"), to: sessionID)
                    self.trimWatchItems()
                    self.postWatchNotification(trimmed)
                case .failure(let error):
                    let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    self.appendItem(ChatItem(role: .assistant, text: "屏幕识别失败：" + message, tag: "watch"), to: sessionID)
                    self.trimWatchItems()
                }
            }
        }
    }

    private func postWatchNotification(_ text: String) {
        let content = UNMutableNotificationContent()
        content.title = "DSH 屏幕识别"
        content.body = String(text.prefix(300))
        content.sound = .default
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        )
    }

    /// 识别会一直产出，超过 80 条就把最老的挤掉，避免会话文件无限长大。
    private func trimWatchItems() {
        let sessionID = currentSessionID
        let watchIDs = sessions.first(where: { $0.id == sessionID })?.items.filter { $0.tag == "watch" }.map { $0.id } ?? []
        guard watchIDs.count > 80 else { return }
        let drop = Set(watchIDs.prefix(watchIDs.count - 80))
        mutate(sessionID) { $0.items.removeAll { drop.contains($0.id) } }
    }

    private func recordTokens(input: Int, output: Int, sessionID: UUID) {
        guard input > 0 || output > 0 else { return }
        mutate(sessionID) {
            $0.tokensIn += input
            $0.tokensOut += output
        }
        totalTokens += input + output
        UserDefaults.standard.set(totalTokens, forKey: Keys.totalTokens)
    }

    private func mutate(_ sessionID: UUID, _ body: (inout ChatSession) -> Void) {
        guard let index = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        body(&sessions[index])
        sessions[index].updatedAt = Date()
        save()
    }

    private func loadSessions() {
        guard FileManager.default.fileExists(atPath: storeURL.path) else { return }
        guard let data = try? Data(contentsOf: storeURL), !data.isEmpty else { return }
        if let decoded = try? JSONDecoder().decode([ChatSession].self, from: data), !decoded.isEmpty {
            sessions = decoded
            currentSessionID = decoded[0].id
            return
        }
        // 整份解码失败时逐条抢救：坏一条不该连带丢掉其它会话。
        let salvaged = salvageSessions(from: data)
        if !salvaged.isEmpty {
            backupStoreFile()
            sessions = salvaged
            currentSessionID = salvaged[0].id
            save()
            return
        }
        backupStoreFile()
    }

    /// 把 JSON 数组逐元素解码，跳过错的那几条，剩下的照样能用。
    private func salvageSessions(from data: Data) -> [ChatSession] {
        guard let raw = try? JSONSerialization.jsonObject(with: data) as? [Any] else { return [] }
        let decoder = JSONDecoder()
        var result: [ChatSession] = []
        for element in raw {
            guard let piece = try? JSONSerialization.data(withJSONObject: element),
                  let session = try? decoder.decode(ChatSession.self, from: piece) else { continue }
            result.append(session)
        }
        return result
    }

    /// 解码失败的文件留一份，别让下一次 save 直接覆盖掉。
    private func backupStoreFile() {
        let backup = storeURL.deletingLastPathComponent().appendingPathComponent("sessions.bak.json")
        try? FileManager.default.removeItem(at: backup)
        try? FileManager.default.moveItem(at: storeURL, to: backup)
    }

    private func save() {
        do {
            let data = try JSONEncoder().encode(sessions)
            try data.write(to: storeURL, options: .atomic)
        } catch {
            errorText = "会话历史保存失败：\(error.localizedDescription)"
        }
    }
}

// MARK: - AI 操控接线

extension AppModel {
    /// 把 App 的真实动作注册给 AppControl；没实现的格子留空，工具会明确报「还没接上」。
    func installAppControl() {
        AppControl.shared.handlers = AppActionHandlers(
            switchPage: { [weak self] page in
                self?.openAppPage(page)
            },
            newSession: { [weak self] in
                self?.newSession()
            },
            renameSession: { [weak self] name in
                guard let self = self else { return }
                self.renameSession(self.currentSessionID, title: name)
            },
            renameSessionByID: { [weak self] id, name in
                guard let self = self, let uuid = UUID(uuidString: id) else { return }
                self.renameSession(uuid, title: name)
            },
            deleteSession: { [weak self] id in
                guard let self = self, let uuid = UUID(uuidString: id) else { return }
                self.deleteSession(uuid)
            },
            setSetting: { [weak self] key, value in
                self?.applyAISetting(key: key, value: value) ?? false
            },
            getSetting: { [weak self] key in
                self?.aiSettingValue(key: key)
            },
            openMusic: { [weak self] in
                self?.openAppPage(.music)
            },
            playMusic: { query in
                Task { @MainActor in
                    let tracks = await MusicService.shared.search(query)
                    if let first = tracks.first {
                        await MusicService.shared.play(first)
                    }
                }
            },
            pauseMusic: {
                MusicService.shared.pause()
            },
            currentMusic: {
                guard let track = MusicService.shared.current else { return "" }
                return track.title + (track.artist.isEmpty ? "" : " - " + track.artist)
            },
            openDirector: { [weak self] in
                self?.openAppPage(.director)
            },
            startRolePlay: { [weak self] world in
                guard let self = self else { return }
                let group = RolePlayStore.shared.startGroup(directorSessionID: self.currentSessionID, world: world)
                RolePlayStore.shared.activate(groupID: group.id)
                self.openAppPage(.director)
            },
            remember: { text in
                MemoryStore.shared.add(text, scope: .global)
            },
            recall: {
                MemoryStore.shared.items.map(\.text)
            },
            forget: { text in
                guard let item = MemoryStore.shared.items.first(where: { $0.text == text }) else { return false }
                MemoryStore.shared.remove(id: item.id)
                return true
            },
            sendNotification: { title, body in
                let content = UNMutableNotificationContent()
                content.title = title
                content.body = body
                UNUserNotificationCenter.current().add(
                    UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
                )
            },
            appState: { [weak self] in
                guard let self = self else { return [:] }
                let session = self.currentSession
                return [
                    "currentPage": self.currentPage.rawValue,
                    "sessionCount": String(self.sessions.count),
                    "currentSession": session?.title ?? "",
                    "currentSessionItems": String(session?.items.count ?? 0),
                    "sessions": self.sessions.map(\.title).joined(separator: " / "),
                    "mode": session?.mode == .chat ? "chat" : "work",
                    "model": self.model,
                    "isRunning": self.isRunning ? "1" : "0",
                    "searchEnabled": self.chatWebEnabled ? "1" : "0",
                    "memoryCount": String(MemoryStore.shared.items.count),
                    "currentMusic": MusicService.shared.current?.title ?? ""
                ]
            }
        )
    }

    /// AI 切页统一入口：更新状态并广播，界面自己决定是换 tab 还是弹面板。
    func openAppPage(_ page: AppPage) {
        currentPage = page
        NotificationCenter.default.post(
            name: AppModel.pageRequestNotification,
            object: nil,
            userInfo: ["page": page.rawValue]
        )
    }

    /// app_settings 支持的键；不认识的键返回 false，让模型看到「没接上」而不是假装成功。
    private func applyAISetting(key: String, value: String) -> Bool {
        switch key {
        case "model":
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return false }
            model = trimmed
            return true
        case "reasoning":
            reasoningEffort = value
            return true
        case "maxRounds":
            guard let rounds = Int(value), rounds > 0 else { return false }
            maxRounds = rounds
            return true
        case "search", "chatWeb":
            guard let on = boolValue(value) else { return false }
            chatWebEnabled = on
            return true
        case "memory":
            guard let on = boolValue(value) else { return false }
            memoryInjectionEnabled = on
            UserDefaults.standard.set(on, forKey: Keys.memoryInjection)
            return true
        case "cardOpacity":
            guard let number = Double(value), (0...1).contains(number) else { return false }
            cardOpacity = number
            return true
        case "sheetBlur":
            guard let number = Double(value) else { return false }
            sheetBlur = number
            return true
        case "accent":
            guard Theme.accentOptions.contains(where: { $0.id == value }) else { return false }
            accentName = value
            return true
        case "glass", "glassStyle":
            guard value == "liquid" || value == "legacy" else { return false }
            GlassStore.shared.update { $0.style = value }
            return true
        case "glassRefraction":
            guard let number = Double(value), (0...1).contains(number) else { return false }
            GlassStore.shared.update { $0.refraction = number }
            return true
        case "glassBlur":
            guard let number = Double(value), (0...1).contains(number) else { return false }
            GlassStore.shared.update { $0.blurAmount = number }
            return true
        default:
            return false
        }
    }

    private func aiSettingValue(key: String) -> String? {
        switch key {
        case "model": return model
        case "reasoning": return reasoningEffort
        case "maxRounds": return String(maxRounds)
        case "search", "chatWeb": return chatWebEnabled ? "on" : "off"
        case "memory": return memoryInjectionEnabled ? "on" : "off"
        case "cardOpacity": return String(cardOpacity)
        case "sheetBlur": return String(sheetBlur)
        case "accent": return accentName
        case "glass", "glassStyle": return GlassStore.shared.settings.style
        case "glassRefraction": return String(GlassStore.shared.settings.refraction)
        case "glassBlur": return String(GlassStore.shared.settings.blurAmount)
        default: return nil
        }
    }

    private func boolValue(_ value: String) -> Bool? {
        switch value.lowercased() {
        case "on", "true", "1", "开", "打开": return true
        case "off", "false", "0", "关", "关闭": return false
        default: return nil
        }
    }
}


// MARK: - 每轮结束提炼记忆

extension AppModel {
    /// 一轮跑完后让模型从最近的转写稿里挑值得长期记住的事实。
    /// 开关关着、key 没配、提炼失败或结果为空都静默跳过——记忆是锦上添花，不阻塞聊天。
    func extractMemoriesIfNeeded(sessionID: UUID) {
        guard memoryAutoExtractEnabled else { return }
        guard !extractingMemories.contains(sessionID) else { return }
        guard let session = sessions.first(where: { $0.id == sessionID }) else { return }
        let transcript = MemoryExtractor.extractMessages(from: session.items).joined(separator: "\n")
        guard !transcript.isEmpty else { return }
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        guard let request = MemoryExtractor.makeRequest(base: baseURL, apiKey: key, model: model, transcript: transcript) else {
            runLog("记忆提炼跳过: 接口地址不可用")
            return
        }
        extractingMemories.insert(sessionID)
        Task { @MainActor in
            defer { self.extractingMemories.remove(sessionID) }
            do {
                let (data, _) = try await URLSession.shared.data(for: request)
                let facts = MemoryExtractor.parse(data)
                for fact in facts {
                    _ = MemoryStore.shared.add(fact, scope: .global)
                }
                if !facts.isEmpty {
                    self.runLog("记忆提炼: 新增 \(facts.count) 条")
                }
            } catch {
                self.runLog("记忆提炼失败: \(error.localizedDescription)")
            }
        }
    }
}

enum ScenePhaseValue {
    case active
    case inactive
    case background
}

/// 看门狗心跳：流每读到一行就更新，后台轮询据此判断连接是不是已经死了。
private final class StreamHeartbeat: @unchecked Sendable {
    private let lock = NSLock()
    private var last = Date()

    func touch() {
        lock.lock()
        last = Date()
        lock.unlock()
    }

    func idleSeconds() -> TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return Date().timeIntervalSince(last)
    }
}

/// 每条流只记一次「第一个 text / reasoning delta」。
private final class StreamDeltaFlags: @unchecked Sendable {
    private let lock = NSLock()
    private var sawText = false
    private var sawReasoning = false

    func firstText() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if sawText { return false }
        sawText = true
        return true
    }

    func firstReasoning() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if sawReasoning { return false }
        sawReasoning = true
        return true
    }
}

/// 任务组里的两个子任务都不能返回 Turn，所以用一个带锁的盒子把流的结果交出来。
private final class StreamTurnBox: @unchecked Sendable {
    private let lock = NSLock()
    private var turn: MessagesAPI.Turn?

    func store(_ turn: MessagesAPI.Turn) {
        lock.lock()
        self.turn = turn
        lock.unlock()
    }

    func take() -> MessagesAPI.Turn? {
        lock.lock()
        defer { lock.unlock() }
        return turn
    }
}
