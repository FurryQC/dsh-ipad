import Combine
import CoreFoundation
import Foundation

// MARK: - 页面

/// AI 可以切换到的页面。
///
/// 这里只定义「有哪些地方可去」，不与任何界面 tab 枚举硬绑定：
/// 真实页面状态和跳转由 Lead 在 `switchPage` 闭包里映射。
enum AppPage: String, CaseIterable {
    case chat
    case work
    case settings
    case music
    case memory
    case director

    /// 中文名，只用于执行结果和报错文本。
    var displayName: String {
        switch self {
        case .chat: return "对话"
        case .work: return "工作"
        case .settings: return "设置"
        case .music: return "音乐"
        case .memory: return "记忆"
        case .director: return "角色扮演"
        }
    }

    /// 合法取值的展示形式，例如 `chat / work / ...`。
    static var validList: String {
        return allCases.map { $0.rawValue }.joined(separator: " / ")
    }
}

// MARK: - 注入的动作

/// AI 可以触发的全部真实动作，每一项都是可选的。
///
/// 注入方（Lead）只填这一版真的接得上的格子；没填的格子在工具被调用时
/// 返回「这个能力这版还没接上」，不崩、不猜、不静默成功。
struct AppActionHandlers {
    // MARK: 页面与会话

    /// 切换页面。页面枚举到真实界面的映射由注入方负责。
    var switchPage: ((AppPage) -> Void)? = nil
    /// 新建会话。
    var newSession: (() -> Void)? = nil
    /// 重命名当前会话。
    var renameSession: ((String) -> Void)? = nil
    /// 重命名指定会话（id, 新名字）。不带它时只允许改当前会话，避免改错对象。
    var renameSessionByID: ((String, String) -> Void)? = nil
    /// 删除会话（会话 id）。不可逆，调用方负责二次确认。
    var deleteSession: ((String) -> Void)? = nil

    // MARK: 设置

    /// 写入一条设置（key, 字符串化的 value），返回是否写入成功。
    var setSetting: ((String, String) -> Bool)? = nil
    /// 读取一条设置，没有时返回 nil。
    var getSetting: ((String) -> String?)? = nil

    // MARK: 音乐

    /// 打开音乐页。
    var openMusic: (() -> Void)? = nil
    /// 播放：参数是歌名或搜索词。
    var playMusic: ((String) -> Void)? = nil
    /// 暂停。
    var pauseMusic: (() -> Void)? = nil
    /// 当前曲目，没有时返回空串。
    var currentMusic: (() -> String)? = nil

    // MARK: 角色扮演

    /// 打开角色扮演页。
    var openDirector: (() -> Void)? = nil
    /// 开始角色扮演，参数是世界设定，可为空串。
    var startRolePlay: ((String) -> Void)? = nil

    // MARK: 记忆

    /// 记住一条内容，返回是否成功。
    var remember: ((String) -> Bool)? = nil
    /// 读回全部记忆。
    var recall: (() -> [String])? = nil
    /// 忘掉一条内容，返回是否成功。
    var forget: ((String) -> Bool)? = nil

    // MARK: 通知与状态

    /// 发一条系统通知（标题, 正文）。
    var sendNotification: ((String, String) -> Void)? = nil
    /// 读取全量状态。键名例如 currentPage / sessionCount / model / isRunning /
    /// battery / time / currentMusic，具体由注入方决定。
    var appState: (() -> [String: String])? = nil
}

// MARK: - 工具定义

/// 暴露给模型的工具。`name` / `description` / `input_schema` 的形状与
/// 现有的 `ToolSpec` 转 wire payload 的结果一致（见 `AppModel.toolPayload`）。
enum AppControlTool: String, CaseIterable {
    case switchPage = "app_switch_page"
    case settings = "app_settings"
    case state = "app_state"
    case music = "app_music"
    case memory = "app_memory"
    case roleplay = "app_roleplay"
    case notify = "app_notify"
    case session = "app_session"

    /// 全部工具。
    static var all: [AppControlTool] {
        return allCases
    }

    /// 全部工具名，供报错提示。
    static var names: [String] {
        return allCases.map { $0.rawValue }
    }

    /// 这个工具名是否由本文件负责执行。
    static func handles(_ name: String) -> Bool {
        return AppControlTool(rawValue: name) != nil
    }

    /// 工具名。
    var name: String {
        return rawValue
    }

    /// 给模型看的说明。
    var description: String {
        switch self {
        case .switchPage:
            return "切换 App 当前页面。page 取 chat（对话）/ work（工作）/ settings（设置）/ music（音乐）/ memory（记忆）/ director（角色扮演）。只切页，不新建会话、不改设置。"
        case .settings:
            return "读取和/或写入 App 设置。get 是设置键数组，set 是键值对象（值统一字符串化，布尔写 true/false 的字符串形式）；两者可同时出现，先写后读。常见键：theme、font、wallpaper、glassRefraction、glassBlur、popupBlur、systemPrompt。"
        case .state:
            return "读取 App 当前状态快照：当前页面、会话数、模型、是否正在运行、电量、时间、当前音乐等。只读，不传参数。"
        case .music:
            return "音乐控制。action=play 需要 query（歌名或搜索词）；pause 暂停；current 读当前曲目；open 打开音乐页。"
        case .memory:
            return "长期记忆。action=remember 需要 text；action=recall 不需要额外参数；action=forget 需要 text。remember/forget 的成功与否会在结果里说明。"
        case .roleplay:
            return "角色扮演。action=open 打开角色扮演页；action=start 开始角色扮演，world 可选。"
        case .notify:
            return "发一条系统通知，title 为标题、body 为正文。"
        case .session:
            return "会话管理。action=new 新建会话；action=rename 需要 name，id 可选（省略则改当前会话）；action=delete 必须给 id 且 confirm 为 true，不可逆。"
        }
    }

    /// 工具的参数 JSON Schema。
    var inputSchema: [String: Any] {
        switch self {
        case .switchPage:
            return Self.schema(
                ["page": Self.enumProp(AppPage.allCases.map { $0.rawValue }, "要切换到的页面。")],
                required: ["page"]
            )
        case .settings:
            return Self.schema(
                [
                    "get": Self.arrayProp("string", "要读取的设置键数组，例如 [\"theme\", \"font\"]。"),
                    "set": Self.valueMapProp("要写入的设置对象，例如 {\"theme\": \"dark\"}；值统一按字符串处理。"),
                ],
                required: []
            )
        case .state:
            return Self.schema([:], required: [])
        case .music:
            return Self.schema(
                [
                    "action": Self.enumProp(["play", "pause", "current", "open"], "play 播放、pause 暂停、current 查当前曲目、open 打开音乐页。"),
                    "query": Self.prop("string", "play 时的歌名或搜索词。"),
                ],
                required: ["action"]
            )
        case .memory:
            return Self.schema(
                [
                    "action": Self.enumProp(["remember", "recall", "forget"], "remember 记住、recall 读回、forget 忘掉。"),
                    "text": Self.prop("string", "remember / forget 时的文本内容。"),
                ],
                required: ["action"]
            )
        case .roleplay:
            return Self.schema(
                [
                    "action": Self.enumProp(["open", "start"], "open 打开角色扮演页、start 开始角色扮演。"),
                    "world": Self.prop("string", "start 时的世界设定，可省略。"),
                ],
                required: ["action"]
            )
        case .notify:
            return Self.schema(
                [
                    "title": Self.prop("string", "通知标题。"),
                    "body": Self.prop("string", "通知正文。"),
                ],
                required: ["title", "body"]
            )
        case .session:
            return Self.schema(
                [
                    "action": Self.enumProp(["new", "rename", "delete"], "new 新建、rename 改名、delete 删除。"),
                    "id": Self.prop("string", "会话 id；rename / delete 时使用，rename 省略时表示当前会话。"),
                    "name": Self.prop("string", "rename 时的新名字。"),
                    "confirm": Self.prop("boolean", "delete 必须显式传 true 才会执行，删除不可逆。"),
                ],
                required: ["action"]
            )
        }
    }

    /// 单个工具的 wire 定义。
    var json: [String: Any] {
        return [
            "name": name,
            "description": description,
            "input_schema": inputSchema,
        ]
    }

    /// 全部工具的 wire 定义，直接塞进工具注册列表。
    static func definitionsJSON() -> [[String: Any]] {
        return all.map { $0.json }
    }

    // MARK: schema 辅助

    private static func schema(_ properties: [String: Any], required: [String]) -> [String: Any] {
        return [
            "type": "object",
            "properties": properties,
            "required": required,
        ]
    }

    private static func prop(_ type: String, _ description: String) -> [String: Any] {
        return ["type": type, "description": description]
    }

    private static func enumProp(_ values: [String], _ description: String) -> [String: Any] {
        return ["type": "string", "enum": values, "description": description]
    }

    private static func arrayProp(_ itemType: String, _ description: String) -> [String: Any] {
        return [
            "type": "array",
            "items": ["type": itemType],
            "description": description,
        ]
    }

    private static func valueMapProp(_ description: String) -> [String: Any] {
        return [
            "type": "object",
            "description": description,
            "additionalProperties": ["type": "string"],
        ]
    }
}

// MARK: - 执行入口

/// 工具层内部错误。文件私有，避免和 `Tools.swift` 的错误类型互相牵连。
private enum AppControlFailure: Error {
    case message(String)
}

/// AI 操作 App 的唯一入口。
///
/// 不持有任何 UI 状态、不 import SwiftUI、不认识 `AppModel`：
/// 能做什么完全由 `handlers` 决定。任何一项没接线都只影响那一项，
/// 其余工具照常工作。
final class AppControl: ObservableObject {
    /// 进程内单例。App 启动后由 Lead 注入 handlers。
    static let shared = AppControl()

    /// 注入的真实动作；nil 表示整个工具层还没接线。
    @Published var handlers: AppActionHandlers?

    /// 工具层是否已接线。
    var isWired: Bool {
        return handlers != nil
    }

    private init() {}

    // MARK: 执行

    /// 执行一次工具调用，返回可以直接回给模型的中文文本。
    ///
    /// - Parameters:
    ///   - name: 工具名，例如 `app_switch_page`。
    ///   - input: 已解析好的参数。
    /// - Returns: 成功时是执行结果；未知工具、缺参数、能力未接线都返回
    ///   「错误：…」或「这个能力这版还没接上…」文本，不抛异常、不崩。
    func execute(name: String, input: [String: Any]) -> String {
        if Thread.isMainThread {
            return executeOnMain(name: name, input: input)
        }
        // 注入的闭包会碰 UI，统一回主线程执行；工具调用本身可能来自后台任务。
        return DispatchQueue.main.sync {
            self.executeOnMain(name: name, input: input)
        }
    }

    /// 执行一次工具调用，参数是模型给出的 JSON 字符串。
    ///
    /// 这是给 `AppModel.executeToolBody(name:arguments:)` 用的便捷入口，
    /// 省掉调用方自己解析 JSON。
    func execute(name: String, arguments: String) -> String {
        let text = arguments.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            return execute(name: name, input: [:])
        }
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let dictionary = object as? [String: Any] else {
            let result = "错误：\(name) 的参数不是合法的 JSON 对象。"
            Self.appendLog(name: name, input: ["arguments": text], result: result, started: Date())
            return result
        }
        return execute(name: name, input: dictionary)
    }

    private func executeOnMain(name: String, input: [String: Any]) -> String {
        let started = Date()
        let result: String
        if let tool = AppControlTool(rawValue: name) {
            result = performSafely(tool: tool, input: input)
        } else {
            result = "错误：没有名为 \(name) 的 App 控制工具。可用工具：\(AppControlTool.names.joined(separator: "、"))"
        }
        Self.appendLog(name: name, input: input, result: result, started: started)
        return result
    }

    private func performSafely(tool: AppControlTool, input: [String: Any]) -> String {
        do {
            return try perform(tool: tool, input: input)
        } catch {
            return Self.errorText(error)
        }
    }

    private func perform(tool: AppControlTool, input: [String: Any]) throws -> String {
        switch tool {
        case .switchPage: return try performSwitchPage(input)
        case .settings: return try performSettings(input)
        case .state: return try performState()
        case .music: return try performMusic(input)
        case .memory: return try performMemory(input)
        case .roleplay: return try performRoleplay(input)
        case .notify: return try performNotify(input)
        case .session: return try performSession(input)
        }
    }

    // MARK: 页面

    private func performSwitchPage(_ input: [String: Any]) throws -> String {
        let handlers = try requireHandlers()
        guard let switchPage = handlers.switchPage else {
            throw missingHandler("switchPage", tool: .switchPage)
        }
        let raw = try requiredString(input, "page", tool: .switchPage)
        guard let page = AppPage(rawValue: raw.lowercased()) else {
            throw AppControlFailure.message("错误：\(AppControlTool.switchPage.rawValue) 的 page 只能是 \(AppPage.validList)，收到「\(raw)」。")
        }
        switchPage(page)
        return "已切换到「\(page.displayName)」页面。"
    }

    // MARK: 设置

    private func performSettings(_ input: [String: Any]) throws -> String {
        let handlers = try requireHandlers()

        var getKeys: [String]? = nil
        if let rawGet = input["get"], !(rawGet is NSNull) {
            guard let parsed = stringArray(rawGet) else {
                throw AppControlFailure.message("错误：app_settings 的 get 需要字符串数组，例如 [\"theme\", \"font\"]。")
            }
            getKeys = parsed
        }

        var setValues: [String: Any]? = nil
        if let rawSet = input["set"], !(rawSet is NSNull) {
            guard let parsed = rawSet as? [String: Any] else {
                throw AppControlFailure.message("错误：app_settings 的 set 需要对象，例如 {\"theme\": \"dark\"}。")
            }
            setValues = parsed
        }

        guard getKeys != nil || setValues != nil else {
            throw AppControlFailure.message("错误：app_settings 至少需要 get 或 set 参数。")
        }

        var lines: [String] = []

        if let values = setValues, !values.isEmpty {
            guard let setSetting = handlers.setSetting else {
                throw missingHandler("setSetting", tool: .settings)
            }
            for key in values.keys.sorted() {
                let name = key.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { continue }
                let value = values[key].map { scalarString($0) } ?? ""
                if setSetting(name, value) {
                    lines.append("已设置 \(name) = \(value)")
                } else {
                    lines.append("设置 \(name) 失败：这个键或这个值不被支持")
                }
            }
        }

        if let keys = getKeys, !keys.isEmpty {
            guard let getSetting = handlers.getSetting else {
                throw missingHandler("getSetting", tool: .settings)
            }
            for key in keys {
                if let value = getSetting(key) {
                    lines.append("\(key) = \(value)")
                } else {
                    lines.append("\(key) = （未设置）")
                }
            }
        }

        if lines.isEmpty {
            return "没有可读或可写的设置项。"
        }
        return lines.joined(separator: "\n")
    }

    // MARK: 状态

    private func performState() throws -> String {
        let handlers = try requireHandlers()
        guard let appState = handlers.appState else {
            throw missingHandler("appState", tool: .state)
        }
        let state = appState()
        guard !state.isEmpty else {
            return "App 暂时没有可读的状态。"
        }
        let lines = state.keys.sorted().map { key in
            "\(key): \(state[key] ?? "")"
        }
        return "App 当前状态：\n" + lines.joined(separator: "\n")
    }

    // MARK: 音乐

    private func performMusic(_ input: [String: Any]) throws -> String {
        let handlers = try requireHandlers()
        let action = try requiredString(input, "action", tool: .music).lowercased()
        switch action {
        case "play":
            guard let playMusic = handlers.playMusic else {
                throw missingHandler("playMusic", tool: .music)
            }
            let query = try requiredString(input, "query", tool: .music)
            playMusic(query)
            return "开始播放：\(query)"
        case "pause":
            guard let pauseMusic = handlers.pauseMusic else {
                throw missingHandler("pauseMusic", tool: .music)
            }
            pauseMusic()
            return "已暂停音乐。"
        case "current":
            guard let currentMusic = handlers.currentMusic else {
                throw missingHandler("currentMusic", tool: .music)
            }
            let current = currentMusic().trimmingCharacters(in: .whitespacesAndNewlines)
            return current.isEmpty ? "当前没有正在播放的音乐。" : "当前音乐：\(current)"
        case "open":
            guard let openMusic = handlers.openMusic else {
                throw missingHandler("openMusic", tool: .music)
            }
            openMusic()
            return "已打开音乐页。"
        default:
            throw AppControlFailure.message("错误：app_music 的 action 只能是 play / pause / current / open，收到「\(action)」。")
        }
    }

    // MARK: 记忆

    private func performMemory(_ input: [String: Any]) throws -> String {
        let handlers = try requireHandlers()
        let action = try requiredString(input, "action", tool: .memory).lowercased()
        switch action {
        case "remember":
            guard let remember = handlers.remember else {
                throw missingHandler("remember", tool: .memory)
            }
            let text = try requiredString(input, "text", tool: .memory)
            if remember(text) {
                return "已记住：\(text)"
            }
            return "没能记住这条内容（记忆层拒绝了，可能已满或不可写）。"
        case "forget":
            guard let forget = handlers.forget else {
                throw missingHandler("forget", tool: .memory)
            }
            let text = try requiredString(input, "text", tool: .memory)
            if forget(text) {
                return "已忘掉：\(text)"
            }
            return "没有找到匹配的内容，或者记忆层不允许删除：\(text)"
        case "recall":
            guard let recall = handlers.recall else {
                throw missingHandler("recall", tool: .memory)
            }
            let items = recall()
            if items.isEmpty {
                return "记忆里还是空的。"
            }
            var lines: [String] = []
            for (index, item) in items.enumerated() {
                lines.append("\(index + 1). \(item)")
            }
            return "记忆内容（\(items.count) 条）：\n" + lines.joined(separator: "\n")
        default:
            throw AppControlFailure.message("错误：app_memory 的 action 只能是 remember / recall / forget，收到「\(action)」。")
        }
    }

    // MARK: 角色扮演

    private func performRoleplay(_ input: [String: Any]) throws -> String {
        let handlers = try requireHandlers()
        let action = try requiredString(input, "action", tool: .roleplay).lowercased()
        switch action {
        case "open":
            guard let openDirector = handlers.openDirector else {
                throw missingHandler("openDirector", tool: .roleplay)
            }
            openDirector()
            return "已打开角色扮演页。"
        case "start":
            guard let startRolePlay = handlers.startRolePlay else {
                throw missingHandler("startRolePlay", tool: .roleplay)
            }
            let world = optionalString(input, "world") ?? ""
            startRolePlay(world)
            return world.isEmpty ? "已开始角色扮演。" : "已开始角色扮演，世界设定：\(world)"
        default:
            throw AppControlFailure.message("错误：app_roleplay 的 action 只能是 open / start，收到「\(action)」。")
        }
    }

    // MARK: 通知

    private func performNotify(_ input: [String: Any]) throws -> String {
        let handlers = try requireHandlers()
        guard let sendNotification = handlers.sendNotification else {
            throw missingHandler("sendNotification", tool: .notify)
        }
        let title = try requiredString(input, "title", tool: .notify)
        let body = optionalString(input, "body") ?? ""
        sendNotification(title, body)
        return "已发送通知「\(title)」。"
    }

    // MARK: 会话

    private func performSession(_ input: [String: Any]) throws -> String {
        let handlers = try requireHandlers()
        let action = try requiredString(input, "action", tool: .session).lowercased()
        switch action {
        case "new":
            guard let newSession = handlers.newSession else {
                throw missingHandler("newSession", tool: .session)
            }
            newSession()
            return "已新建会话。"
        case "rename":
            let newName = try requiredString(input, "name", tool: .session)
            if let sessionID = optionalString(input, "id") {
                guard let renameSessionByID = handlers.renameSessionByID else {
                    throw AppControlFailure.message("错误：app_session rename 指定 id 需要 handlers.renameSessionByID；当前只接了「改当前会话名」的 renameSession。")
                }
                renameSessionByID(sessionID, newName)
                return "已把会话 \(sessionID) 改名为「\(newName)」。"
            }
            guard let renameSession = handlers.renameSession else {
                throw missingHandler("renameSession", tool: .session)
            }
            renameSession(newName)
            return "已把当前会话改名为「\(newName)」。"
        case "delete":
            guard let sessionID = optionalString(input, "id") else {
                throw AppControlFailure.message("错误：app_session delete 需要 id。")
            }
            guard let confirm = input["confirm"] as? Bool, confirm else {
                throw AppControlFailure.message("错误：删除会话不可逆，必须显式传 confirm: true 才会执行。")
            }
            guard let deleteSession = handlers.deleteSession else {
                throw missingHandler("deleteSession", tool: .session)
            }
            deleteSession(sessionID)
            return "已删除会话 \(sessionID)（不可恢复）。"
        default:
            throw AppControlFailure.message("错误：app_session 的 action 只能是 new / rename / delete，收到「\(action)」。")
        }
    }

    // MARK: 参数辅助

    private func requireHandlers() throws -> AppActionHandlers {
        guard let handlers = handlers else {
            throw AppControlFailure.message("这个能力这版还没接上（AppControl.handlers 还没有注册）。")
        }
        return handlers
    }

    private func missingHandler(_ handler: String, tool: AppControlTool) -> AppControlFailure {
        return .message("这个能力这版还没接上（\(tool.rawValue) 需要 handlers.\(handler)）。")
    }

    private func requiredString(_ input: [String: Any], _ key: String, tool: AppControlTool) throws -> String {
        guard let value = input[key], !(value is NSNull) else {
            throw AppControlFailure.message("错误：\(tool.rawValue) 缺少参数 \(key)。")
        }
        let text = scalarString(value).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            throw AppControlFailure.message("错误：\(tool.rawValue) 的参数 \(key) 不能为空。")
        }
        return text
    }

    private func optionalString(_ input: [String: Any], _ key: String) -> String? {
        guard let value = input[key], !(value is NSNull) else {
            return nil
        }
        let text = scalarString(value).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    private func stringArray(_ value: Any) -> [String]? {
        if value is NSNull {
            return nil
        }
        if let array = value as? [String] {
            let items = array
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            return items
        }
        if let array = value as? [Any] {
            let items = array
                .map { scalarString($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            return items
        }
        if let single = value as? String {
            let items = single
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            return items
        }
        return nil
    }

    private func scalarString(_ value: Any) -> String {
        if let text = value as? String {
            return text
        }
        if value is NSNull {
            return ""
        }
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return number.boolValue ? "true" : "false"
            }
            return number.stringValue
        }
        return String(describing: value)
    }

    // MARK: 错误文本

    private static func errorText(_ error: Error) -> String {
        if let failure = error as? AppControlFailure {
            switch failure {
            case .message(let message):
                return prefixed(message)
            }
        }
        let description = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        return prefixed(description)
    }

    /// 统一错误前缀，保证调用方和模型都能一眼看出这是失败。
    private static func prefixed(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("错误：") || trimmed.hasPrefix("这个能力这版还没接上") {
            return trimmed
        }
        return "错误：" + trimmed
    }

    // MARK: 日志

    private static let logDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    private static let logLock = NSLock()

    /// 每一次调用都写一行到 `Documents/appcontrol.log`；超过 256KB 时清空重写。
    private static func appendLog(name: String, input: [String: Any], result: String, started: Date) {
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return
        }
        let url = documents.appendingPathComponent("appcontrol.log")
        let status = isError(result) ? "err" : "ok"
        let elapsed = Int(Date().timeIntervalSince(started) * 1000)
        let args = argumentsSummary(input)
        let line = "[\(logDateFormatter.string(from: Date()))] [\(status)] \(name) args=\(args) -> \(singleLine(result, limit: 300)) (\(elapsed)ms)\n"

        guard let data = line.data(using: .utf8) else {
            return
        }

        logLock.lock()
        defer { logLock.unlock() }

        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes?[.size] as? NSNumber)?.intValue ?? 0
        if size > 256 * 1024 {
            try? data.write(to: url, options: .atomic)
            return
        }

        if FileManager.default.fileExists(atPath: url.path),
           let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: url, options: .atomic)
        }
    }

    private static func isError(_ text: String) -> Bool {
        return text.hasPrefix("错误：") || text.hasPrefix("这个能力这版还没接上")
    }

    private static func argumentsSummary(_ input: [String: Any]) -> String {
        if input.isEmpty {
            return "{}"
        }
        if let data = try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys]),
           let text = String(data: data, encoding: .utf8) {
            return singleLine(text, limit: 400)
        }
        return singleLine(String(describing: input), limit: 400)
    }

    private static func singleLine(_ text: String, limit: Int) -> String {
        var value = text
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\n", with: "\\n")
        if value.count > limit {
            value = String(value.prefix(limit)) + "…"
        }
        return value
    }
}
