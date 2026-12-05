import Foundation
import JavaScriptCore
import UIKit

enum ToolFailure: Error {
    case message(String)
}

extension ToolFailure: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        }
    }
}

/// App 沙盒里的工作目录。所有工具只能在这个目录里读写。
struct Workspace {
    static let folderName = "workspace"

    static var root: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent(folderName, isDirectory: true)
    }

    static func prepare() {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: nil)
    }

    /// 把 URL 变回模型看得懂的路径：工作目录里是相对路径，外部授权目录是 `mount:名字/子路径`。
    static func relativePath(of url: URL) -> String {
        let path = url.standardizedFileURL.path
        let base = root.standardizedFileURL.path
        if path == base { return "." }
        if path.hasPrefix(base + "/") {
            var relative = String(path.dropFirst(base.count))
            if relative.hasPrefix("/") { relative.removeFirst() }
            return relative
        }
        for mount in MountStore.shared.mounts {
            guard let mountURL = try? MountStore.shared.resolve(name: mount.name) else { continue }
            let mountPath = mountURL.standardizedFileURL.path
            if path == mountPath { return "mount:" + mount.name }
            if path.hasPrefix(mountPath + "/") {
                var relative = String(path.dropFirst(mountPath.count))
                if relative.hasPrefix("/") { relative.removeFirst() }
                return "mount:" + mount.name + "/" + relative
            }
        }
        return url.lastPathComponent
    }

    /// 把模型给的路径解析成 URL。
    ///
    /// `mount:<名字>/...` 走用户授权过的外部目录；其余一律相对工作目录，
    /// 两条路都做前缀校验，`..` 一律拒绝。
    static func resolve(_ raw: String) throws -> URL {
        var path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if path.isEmpty || path == "." || path == "./" { return root }
        if path.hasPrefix("mount:") {
            return try resolveInMount(String(path.dropFirst("mount:".count)))
        }

        while path.hasPrefix("/") { path.removeFirst() }
        let parts = path.split(separator: "/").map(String.init)
        if parts.contains("..") {
            throw ToolFailure.message("路径里不能包含 ..，所有操作只能在工作目录或已授权的挂载目录里进行")
        }

        var url = root
        for part in parts where !part.isEmpty && part != "." {
            url.appendPathComponent(part, isDirectory: false)
        }

        let resolved = url.standardizedFileURL
        let base = root.standardizedFileURL.path
        let target = resolved.path
        guard target == base || target.hasPrefix(base + "/") else {
            throw ToolFailure.message("路径越界：\(raw)")
        }
        return resolved
    }

    private static func resolveInMount(_ rest: String) throws -> URL {
        var text = rest
        while text.hasPrefix("/") { text.removeFirst() }
        guard !text.isEmpty else {
            throw ToolFailure.message("mount: 后面要跟目录名，例如 mount:下载/清单.txt")
        }
        let parts = text.split(separator: "/").map(String.init)
        if parts.contains("..") {
            throw ToolFailure.message("路径里不能包含 ..")
        }
        guard let name = parts.first, !name.isEmpty else {
            throw ToolFailure.message("mount: 后面要跟目录名")
        }
        let baseURL = try MountStore.shared.resolve(name: name)
        var url = baseURL
        for part in parts.dropFirst() where !part.isEmpty && part != "." {
            url.appendPathComponent(part, isDirectory: false)
        }
        let resolved = url.standardizedFileURL
        let base = baseURL.standardizedFileURL.path
        let target = resolved.path
        guard target == base || target.hasPrefix(base + "/") else {
            throw ToolFailure.message("路径越界：mount:\(rest)")
        }
        return resolved
    }
}

enum Tools {
    static let outputLimit = 30000

    // MARK: - 工具清单

    static var specs: [ToolSpec] {
        [
            spec(
                "read",
                "Read a UTF-8 text file and return line-numbered content.",
                ["file_path": ("string", "Path to read, resolved by the filesystem backend."),
                 "offset": ("number", "1-based first line to return. Defaults to 1."),
                 "limit": ("number", "Maximum number of lines to return. Defaults to 2000.")],
                required: ["file_path"]
            ),
            spec(
                "write",
                "Create or fully replace a UTF-8 text file.",
                ["file_path": ("string", "Path to write, resolved by the filesystem backend. Provide `file_path` before `content` in the arguments."),
                 "content": ("string", "Full UTF-8 text content to write.")],
                required: ["file_path", "content"]
            ),
            spec(
                "edit",
                "Edit an existing UTF-8 text file by replacing literal text.",
                ["file_path": ("string", "Path to edit, resolved by the filesystem backend. Provide `file_path` before `old_string` and `new_string` in the arguments."),
                 "old_string": ("string", "Literal text to replace."),
                 "new_string": ("string", "Literal replacement text. Use an empty string to delete the match."),
                 "replace_all": ("boolean", "Replace all matches. Defaults to false; when false, old_string must appear exactly once.")],
                required: ["file_path", "old_string", "new_string"]
            ),
            spec(
                "glob",
                "Find files, not directories, whose paths match a glob pattern, including hidden and ignored files. Returns up to 100 paths in modification-time order; a larger result keeps the first 100 paths and reports how many were omitted.",
                ["pattern": ("string", "Glob pattern to match file paths against (e.g. \"**/*.ts\", \"src/**/*.test.js\"). A pattern with no \"/\" matches the basename at any depth, so \"*\" and \"*.ts\" both search the whole tree; include a separator to anchor the depth."),
                 "path": ("string", "Directory to search in. Defaults to the session workspace; a relative path resolves against it.")],
                required: ["pattern"]
            ),
            spec(
                "grep",
                "Search file contents with a ripgrep regular expression. Returns matching lines with line numbers, grouped by file. Returns up to 250 matches; a larger result reports how many were omitted.",
                ["pattern": ("string", "Regular expression to search for (ripgrep syntax)."),
                 "path": ("string", "File or directory to search. Defaults to the session workspace; a relative path resolves against it."),
                 "include": ("string", "One glob filter for which files to search (e.g. \"*.ts\", \"*.{js,jsx}\"). Not a list; negation is not supported.")],
                required: ["pattern"]
            ),
            spec(
                "web_fetch",
                "Fetch the readable text of a specific HTTP(S) URL. Prefers the built-in browser, falling back to a direct request.",
                ["url": ("string", "The HTTP(S) URL to fetch.")],
                required: ["url"]
            ),
            spec(
                "ask_user",
                "Ask the user a question and wait for the answer. Use it when a choice or a missing detail blocks progress; do not guess.",
                ["question": ("string", "The question to ask, one short sentence."),
                 "options": ("string", "Optional quick choices separated by |. Leave empty for a free-text answer.")],
                required: ["question"]
            ),
            spec(
                "todo_write",
                "Record and update a task list to plan multi-step work and show progress; skip it for trivial single-step tasks. Add one todo per concrete step before you start. While work remains, keep exactly one todo `in_progress`. Mark each todo `completed` as soon as it is done.",
                ["todos": ("array", "The COMPLETE task list, replacing any previous list. Each item is an object {\"content\": string, \"status\": \"pending\" | \"in_progress\" | \"completed\"}.")],
                required: ["todos"]
            ),
            spec(
                "list_dir",
                "【本客户端扩展】列出工作目录里某个目录的内容（名字、是否目录、字节数）。DSH 桌面版没有对应的独立工具。",
                ["path": ("string", "相对工作目录的路径，省略表示工作目录根。")],
                required: []
            ),
            spec(
                "make_dir",
                "【本客户端扩展】在工作目录里新建目录（含上级目录）。",
                ["path": ("string", "相对工作目录的目录路径。")],
                required: ["path"]
            ),
            spec(
                "delete_path",
                "【本客户端扩展】删除工作目录里的文件或目录（目录会连同内容一起删）。",
                ["path": ("string", "相对工作目录的路径。")],
                required: ["path"]
            ),
            spec(
                "move_path",
                "【本客户端扩展】移动或重命名工作目录里的文件/目录。",
                ["from": ("string", "源路径。"),
                 "to": ("string", "目标路径。")],
                required: ["from", "to"]
            ),
            spec(
                "copy_path",
                "【本客户端扩展】复制文件或目录（源不动）。",
                ["from": ("string", "源路径。"),
                 "to": ("string", "目标路径。")],
                required: ["from", "to"]
            ),
            spec(
                "file_info",
                "【本客户端扩展】查一个路径是否存在、是文件还是目录、多大、什么时候改的。",
                ["path": ("string", "要查的路径。")],
                required: ["path"]
            ),
            spec(
                "run_js",
                "【本客户端扩展】在 JavaScriptCore 里执行一段 JS，返回 console.log 的输出。适合算数、处理文本、跑小脚本。iOS 上没有 shell，这是本 App 提供的脚本工具。",
                ["code": ("string", "要执行的 JavaScript 源码，用 console.log 输出。")],
                required: ["code"]
            ),
            spec(
                "now",
                "【本客户端扩展】拿到当前的日期、时间和时区。",
                [:],
                required: []
            ),
            spec(
                "open_url",
                "【本客户端扩展】在设备上打开一个网址或别的 App 的 URL scheme（例如 https://…、shortcuts://、safari://、maps://），会切到那个 App。",
                ["url": ("string", "完整 URL，没有 scheme 时按 https:// 处理。")],
                required: ["url"]
            ),
            spec(
                "app_config",
                "【本客户端扩展】读取或修改这个 App 自己的设置（模型、推理等级、卡片不透明度、轮数上限、开跑前提醒、系统提示词）。action=get 列出当前值；action=set 需要 key 和 value。",
                ["action": ("string", "get 或 set，默认 get。"),
                 "key": ("string", "set 时的键：model / effort / base_url / card_opacity / max_rounds / warn_before_run / system_prompt。"),
                 "value": ("string", "set 时的新值，统一按字符串传（布尔用 true/false）。")],
                required: []
            ),
            spec(
                "screen_watch",
                "【本客户端扩展】开启或结束「屏幕识别」：开启后 App 会每 N 秒截一张屏幕发给 flash 模型看，结果以系统通知和对话消息的形式回给你。用户说「帮我看看屏幕上是什么」「识别一下屏幕」时用它。开启需要用户点一次系统的「开始直播」按钮（iOS 限制，你只需告诉用户去点）。",
                ["action": ("string", "start 开启，stop 结束，status 查看状态。"),
                 "prompt": ("string", "希望从屏幕里得到什么，例如「用户在问什么？给出一句回答建议」。"),
                 "interval": ("number", "间隔秒数，1~5，默认 3。")],
                required: ["action"]
            ),
            spec(
                "open_settings",
                "【本客户端扩展】尝试打开系统设置（比如应用存储、通知、隐私页），用于「用户要去做一件 App 里做不到的事」时把用户带到能做的地方。返回是否跳成功和该说的话。",
                ["section": ("string", "可选，想去的设置分区名，例如 General、STORAGE、PRIVACY、NOTIFICATIONS；留空就打开设置首页。")],
                required: []
            ),
        ]
    }

    private static func spec(_ name: String, _ description: String,
                             _ properties: [String: (String, String)],
                             required: [String]) -> ToolSpec {
        var props: [String: ToolProperty] = [:]
        for (key, value) in properties {
            props[key] = ToolProperty(type: value.0, description: value.1)
        }
        let parameters = ToolParameters(type: "object", properties: props, required: required)
        return ToolSpec(type: "function",
                        function: ToolSpecFunction(name: name, description: description, parameters: parameters))
    }

    // MARK: - 执行

    static func execute(name: String, arguments: String) async -> String {
        do {
            let args = try parseArguments(arguments)
            switch name {
            case "read":       return try readFile(args)
            case "write":      return try writeFile(args)
            case "edit":       return try editFile(args)
            case "glob":       return try globFiles(args)
            case "grep":       return try grepFiles(args)
            case "web_fetch":  return try await fetchURL(args)
            case "todo_write": return try todoWrite(args)
            case "list_dir":   return try listDir(args)
            case "make_dir":   return try makeDir(args)
            case "delete_path": return try deletePath(args)
            case "move_path":  return try movePath(args)
            case "file_info":  return try fileInfo(args)
            case "copy_path":  return try copyPath(args)
            case "run_js":     return try runJS(args)
            case "screen_watch":
                let action = try string(args, "action", fallback: "status")
                let prompt = try string(args, "prompt", fallback: "")
                let interval = double(args, "interval", fallback: 3)
                return await MainActor.run {
                    performScreenWatch(action: action, prompt: prompt, interval: interval)
                }
            case "now":        return nowString()
            case "open_url":   return try await openURL(args)
            case "app_config": return try appConfig(args)
            case "open_settings": return try await openSettings(args)
            default:           return "错误：没有名为 \(name) 的工具。可用工具：read, write, edit, glob, grep, web_fetch, todo_write, list_dir, make_dir, delete_path, move_path, copy_path, file_info, run_js, now, open_url, app_config, open_settings"
            }
        } catch {
            let text = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            return "错误：" + text
        }
    }

    // MARK: - 打开别的 App / 改本 App 设置

    /// AppModel 订阅这个通知，把 UserDefaults 里的新值同步回界面状态。
    static let configChanged = Notification.Name("com.dsh.ipad.configChanged")

    private static func openURL(_ args: [String: Any]) async throws -> String {
        let raw = try string(args, "url").trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty {
            throw ToolFailure.message("open_url 需要 url 参数")
        }
        let normalized: String
        if raw.contains("://") || raw.hasPrefix("mailto:") || raw.hasPrefix("tel:") {
            normalized = raw
        } else {
            normalized = "https://" + raw
        }
        guard let url = URL(string: normalized) else {
            throw ToolFailure.message("不是合法的 URL：\(raw)")
        }
        // UIApplication.open 只能在主线程调，回调也在主线程。
        let opened: Bool = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            DispatchQueue.main.async {
                UIApplication.shared.open(url, options: [:]) { ok in cont.resume(returning: ok) }
            }
        }
        if opened { return "已经用系统打开 \(normalized)" }
        throw ToolFailure.message("系统打不开 \(normalized) —— 可能这台设备没装对应的 App，或者 scheme 不对。")
    }

    /// 打开系统设置。iOS 没有公开的「深链到某个设置页」API，App-Prefs: 属于能用但未文档化的 scheme；
    /// 打不开就如实返回，让模型带着用户手动点。这里绝不假装成功。
    private static func openSettings(_ args: [String: Any]) async throws -> String {
        let raw = (try? string(args, "section", fallback: "")) ?? ""
        let section = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var candidates: [String] = []
        if !section.isEmpty {
            candidates.append("App-Prefs:root=\(section)")
            candidates.append("App-Prefs:\(section)")
        }
        candidates.append("App-Prefs:root=SETTINGS")
        candidates.append("app-settings:")

        for rawURL in candidates {
            guard let url = URL(string: rawURL) else { continue }
            let opened: Bool = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                DispatchQueue.main.async {
                    UIApplication.shared.open(url, options: [:]) { ok in cont.resume(returning: ok) }
                }
            }
            if opened {
                let target = section.isEmpty ? "系统设置首页" : "系统设置的 \(section)"
                return "已打开\(target)。现在把接下来几步告诉用户：按 App 里的实际路径写清楚点哪里（例如「设置 → 通用 → iPad 储存空间 → 找到 DSH → 删除 App」），别只说「你去设置里弄」。"
            }
        }
        return "系统不允许 App 直接跳到设置（深链被拒）。请直接给用户手动路径：打开「设置」App，然后按条目一步步走。"
    }

    private static func appConfig(_ args: [String: Any]) throws -> String {
        let defaults = UserDefaults.standard
        let action = try string(args, "action", fallback: "get").lowercased()
        let rows: [(String, String, String)] = [
            ("model", "dsh.model", "模型名，例如 deepseek-flash"),
            ("effort", "dsh.effort", "推理等级 off / low / high / max"),
            ("base_url", "dsh.baseURL", "接口地址，默认 https://api.deepseek.com/anthropic"),
            ("card_opacity", "dsh.cardOpacity", "卡片不透明度 0.25 ~ 1.0"),
            ("max_rounds", "dsh.maxRounds", "一次任务最多几轮工具 4 ~ 80"),
            ("warn_before_run", "dsh.warnBeforeRun", "开跑前是否提醒别切走 true / false"),
            ("system_prompt", "dsh.systemPromptOverride", "自定义系统提示词，空字符串表示用内置的"),
        ]
        if action == "get" {
            var lines = ["这个 App 的当前设置："]
            for (name, key, description) in rows {
                let value = defaults.object(forKey: key).map { String(describing: $0) } ?? "（还没设置，用默认值）"
                lines.append("- \(name) = \(value)    # \(description)")
            }
            return lines.joined(separator: "\n")
        }
        guard action == "set" else {
            throw ToolFailure.message("app_config 的 action 只能是 get 或 set")
        }
        let key = try string(args, "key").trimmingCharacters(in: .whitespacesAndNewlines)
        if key.isEmpty {
            throw ToolFailure.message("set 需要 key 参数")
        }
        let value = try string(args, "value")
        guard let row = rows.first(where: { $0.0 == key }) else {
            throw ToolFailure.message("没有这个设置项：\(key)。可用的是：" + rows.map { $0.0 }.joined(separator: ", "))
        }
        switch key {
        case "model", "base_url":
            defaults.set(value, forKey: row.1)
        case "effort":
            let lowered = value.lowercased()
            guard ["off", "low", "high", "max"].contains(lowered) else {
                throw ToolFailure.message("effort 只能是 off / low / high / max")
            }
            defaults.set(lowered, forKey: row.1)
        case "card_opacity":
            guard let number = Double(value), number >= 0.25, number <= 1.0 else {
                throw ToolFailure.message("card_opacity 要 0.25 到 1.0 之间的数字")
            }
            defaults.set(number, forKey: row.1)
        case "max_rounds":
            guard let number = Int(value), number >= 4, number <= 80 else {
                throw ToolFailure.message("max_rounds 要 4 到 80 之间的整数")
            }
            defaults.set(number, forKey: row.1)
        case "warn_before_run":
            let lowered = value.lowercased()
            guard lowered == "true" || lowered == "false" else {
                throw ToolFailure.message("warn_before_run 用 true 或 false")
            }
            defaults.set(lowered == "true", forKey: row.1)
        default:
            defaults.set(value, forKey: row.1)
        }
        NotificationCenter.default.post(name: configChanged, object: nil)
        return "已改：\(key) = \(value)。界面会自动刷新，下一轮对话生效。"
    }

    // MARK: - 参数

    private static func parseArguments(_ raw: String) throws -> [String: Any] {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return [:] }
        guard let data = text.data(using: .utf8) else {
            throw ToolFailure.message("工具参数不是合法的 UTF-8")
        }
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw ToolFailure.message("工具参数不是合法 JSON：\(text.prefix(200))")
        }
        guard let dict = object as? [String: Any] else {
            throw ToolFailure.message("工具参数必须是 JSON 对象")
        }
        return dict
    }

    private static func string(_ args: [String: Any], _ key: String, fallback: String? = nil) throws -> String {
        if let value = args[key] as? String { return value }
        if let fallback = fallback { return fallback }
        throw ToolFailure.message("缺少参数 \(key)")
    }

    private static func intValue(_ args: [String: Any], _ key: String, fallback: Int) -> Int {
        if let value = args[key] as? Int { return value }
        if let value = args[key] as? Double { return Int(value) }
        if let value = args[key] as? String, let parsed = Int(value) { return parsed }
        return fallback
    }

    private static func double(_ args: [String: Any], _ key: String, fallback: Double) -> Double {
        if let value = args[key] as? Double { return value }
        if let value = args[key] as? Int { return Double(value) }
        if let value = args[key] as? String, let parsed = Double(value) { return parsed }
        return fallback
    }

    /// 屏幕识别的实际起停由 AppModel 接管：工具只负责把动作转过去。
    @MainActor static var watchStart: ((String, Double) -> String)?
    @MainActor static var watchStop: (() -> String)?
    @MainActor static var watchStatus: (() -> String)?

    @MainActor
    private static func performScreenWatch(action: String, prompt: String, interval: Double) -> String {
        switch action.lowercased() {
        case "start":
            guard let start = watchStart else { return "错误：App 还没准备好屏幕识别。" }
            return start(prompt, interval)
        case "stop":
            guard let stop = watchStop else { return "错误：App 还没准备好屏幕识别。" }
            return stop()
        default:
            return watchStatus?() ?? "错误：App 还没准备好屏幕识别。"
        }
    }


    static func clip(_ text: String) -> String {
        if text.count <= outputLimit { return text }
        return String(text.prefix(outputLimit)) + "\n…（已截断，原文 \(text.count) 个字符）"
    }

    // MARK: - 各工具实现

    private static func listDir(_ args: [String: Any]) throws -> String {
        let path = try string(args, "path", fallback: ".")
        let url = try Workspace.resolve(path)
        let manager = FileManager.default

        var isDirectory: ObjCBool = false
        guard manager.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            throw ToolFailure.message("没有这个路径：\(path)")
        }
        guard isDirectory.boolValue else {
            throw ToolFailure.message("这不是目录：\(path)")
        }

        let items = try manager.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
            options: []
        )
        let title = Workspace.relativePath(of: url)
        if items.isEmpty { return "\(title)\n（空目录）" }

        let lines = items
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .map { item -> String in
                let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
                if values?.isDirectory == true {
                    return item.lastPathComponent + "/"
                }
                return "\(item.lastPathComponent)   \(values?.fileSize ?? 0) B"
            }
        return "\(title)\n" + lines.joined(separator: "\n")
    }

    private static func readFile(_ args: [String: Any]) throws -> String {
        let path = try string(args, "file_path")
        let offset = max(1, intValue(args, "offset", fallback: 1))
        let limit = max(1, intValue(args, "limit", fallback: 2000))
        let url = try Workspace.resolve(path)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ToolFailure.message("没有这个文件：\(path)")
        }
        let data = try Data(contentsOf: url)
        guard let text = String(data: data, encoding: .utf8) else {
            throw ToolFailure.message("这是二进制文件（\(data.count) 字节），不能当文本读：\(path)")
        }
        let lines = text.isEmpty ? [] : text.components(separatedBy: "\n")
        let totalLines = lines.count
        let startIndex = min(offset - 1, totalLines)
        let endIndex = min(totalLines, startIndex + limit)
        let shown = Array(lines[startIndex..<endIndex])
        let displayPath = Workspace.relativePath(of: url)

        let body: String
        if shown.isEmpty {
            body = "(End of file - total \(totalLines) lines)"
        } else {
            let width = String(endIndex).count
            let numbered = shown.enumerated().map { index, line in
                let number = String(startIndex + index + 1)
                let padded = String(repeating: " ", count: max(0, width - number.count)) + number
                return "\(padded): \(line)"
            }.joined(separator: "\n")
            let endLine = startIndex + shown.count
            let footer: String
            if endLine < totalLines {
                footer = "(Showing lines \(offset)-\(endLine) of \(totalLines). Use offset=\(endLine + 1) to continue.)"
            } else {
                footer = "(End of file - total \(totalLines) lines)"
            }
            body = numbered + "\n\n" + footer
        }
        let envelope = "<path>\(displayPath)</path>\n<type>file</type>\n<content>\n\(body)\n</content>"
        return clip(envelope)
    }

    private static func writeFile(_ args: [String: Any]) throws -> String {
        let path = try string(args, "file_path")
        let content = try string(args, "content")
        let url = try Workspace.resolve(path)
        let existed = FileManager.default.fileExists(atPath: url.path)
        let parent = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true, attributes: nil)
        guard let data = content.data(using: .utf8) else {
            throw ToolFailure.message("内容无法编码成 UTF-8")
        }
        try data.write(to: url, options: .atomic)
        let verb = existed ? "Updated" : "Created"
        return "<path>\(Workspace.relativePath(of: url))</path>\n<type>file</type>\n<content>\n\(verb) file\n</content>"
    }

    private static func makeDir(_ args: [String: Any]) throws -> String {
        let path = try string(args, "path")
        let url = try Workspace.resolve(path)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: nil)
        return "已创建目录 \(Workspace.relativePath(of: url))"
    }

    private static func deletePath(_ args: [String: Any]) throws -> String {
        let path = try string(args, "path")
        let url = try Workspace.resolve(path)
        let base = Workspace.root.standardizedFileURL.path
        guard url.standardizedFileURL.path != base else {
            throw ToolFailure.message("不能删除工作目录本身")
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ToolFailure.message("没有这个路径：\(path)")
        }
        try FileManager.default.removeItem(at: url)
        return "已删除 \(path)"
    }

    private static func movePath(_ args: [String: Any]) throws -> String {
        let from = try string(args, "from")
        let to = try string(args, "to")
        let source = try Workspace.resolve(from)
        let target = try Workspace.resolve(to)
        guard FileManager.default.fileExists(atPath: source.path) else {
            throw ToolFailure.message("没有这个路径：\(from)")
        }
        try FileManager.default.createDirectory(
            at: target.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: nil
        )
        try FileManager.default.moveItem(at: source, to: target)
        return "已移动 \(from) → \(to)"
    }

    /// 按原文替换：和桌面端的编辑工具同一套语义（默认要求唯一匹配）。
    private static func editFile(_ args: [String: Any]) throws -> String {
        let path = try string(args, "file_path")
        let oldText = try string(args, "old_string")
        let newText = try string(args, "new_string", fallback: "")
        let replaceAll = (args["replace_all"] as? Bool) ?? false

        guard !oldText.isEmpty else {
            throw ToolFailure.message("old_string 不能为空，没法定位要改哪一段")
        }
        let url = try Workspace.resolve(path)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ToolFailure.message("没有这个文件：\(path)")
        }
        let data = try Data(contentsOf: url)
        guard let text = String(data: data, encoding: .utf8) else {
            throw ToolFailure.message("这是二进制文件，不能按文本改：\(path)")
        }
        let occurrences = text.components(separatedBy: oldText).count - 1
        if occurrences == 0 {
            throw ToolFailure.message("文件里没有这段原文，什么都没改：\(path)。先用 read 看一眼现在的实际内容。")
        }
        if occurrences > 1 && !replaceAll {
            throw ToolFailure.message("这段原文在 \(path) 里出现了 \(occurrences) 次，不知道该改哪一处。给更长的上下文，或者把 replace_all 设成 true。")
        }

        let updated: String
        if replaceAll {
            updated = text.replacingOccurrences(of: oldText, with: newText)
        } else if let range = text.range(of: oldText) {
            updated = text.replacingCharacters(in: range, with: newText)
        } else {
            updated = text
        }
        guard let out = updated.data(using: .utf8) else {
            throw ToolFailure.message("改完的内容没法编码成 UTF-8")
        }
        try out.write(to: url, options: .atomic)
        let displayPath = Workspace.relativePath(of: url)
        if replaceAll {
            return "The file \(displayPath) has been updated. All occurrences were successfully replaced."
        }
        return "The file \(displayPath) has been updated successfully."
    }

    /// 把 glob 通配符翻译成正则。`**/` 匹配任意层目录，`*` 不跨目录，`?` 匹配单个字符。
    private static func globToRegex(_ pattern: String) -> String {
        var out = ""
        var index = pattern.startIndex
        while index < pattern.endIndex {
            let ch = pattern[index]
            if ch == "*" {
                let next = pattern.index(after: index)
                if next < pattern.endIndex && pattern[next] == "*" {
                    let after = pattern.index(after: next)
                    if after < pattern.endIndex && pattern[after] == "/" {
                        out += "(?:.*/)?"
                        index = after
                    } else {
                        out += ".*"
                        index = next
                    }
                } else {
                    out += "[^/]*"
                }
            } else if ch == "?" {
                out += "[^/]"
            } else {
                out += NSRegularExpression.escapedPattern(for: String(ch))
            }
            index = pattern.index(after: index)
        }
        return "^" + out + "$"
    }

    /// 把 `{a,b}` 展开成多个 glob，让 `*.{js,jsx}` 这类写法可用。
    private static func globAlternatives(_ pattern: String) -> [String] {
        guard let open = pattern.firstIndex(of: "{") else { return [pattern] }
        let afterOpen = pattern.index(after: open)
        guard let close = pattern[afterOpen...].firstIndex(of: "}") else { return [pattern] }
        let prefix = String(pattern[..<open])
        let body = String(pattern[afterOpen..<close])
        let suffix = String(pattern[pattern.index(after: close)...])
        return body.components(separatedBy: ",").flatMap { choice in
            globAlternatives(prefix + choice + suffix)
        }
    }

    /// 路径是否命中 glob：不含 `/` 的模式按文件名匹配，含 `/` 的按相对路径匹配。
    private static func pathMatchesGlob(_ candidate: String, _ relative: String, _ pattern: String) -> Bool {
        let lowered = pattern.hasPrefix("./") ? String(pattern.dropFirst(2)) : pattern
        for alternative in globAlternatives(lowered) {
            let regexPattern = globToRegex(alternative)
            guard let regex = try? NSRegularExpression(pattern: regexPattern) else { continue }
            let target = alternative.contains("/") ? relative : candidate
            let range = NSRange(target.startIndex..<target.endIndex, in: target)
            if regex.firstMatch(in: target, options: [], range: range) != nil { return true }
        }
        return false
    }

    private static func relativeTo(_ url: URL, root: URL) -> String {
        let base = root.standardizedFileURL.path
        let full = url.standardizedFileURL.path
        if full == base { return "." }
        if full.hasPrefix(base + "/") {
            return String(full.dropFirst(base.count + 1))
        }
        return url.lastPathComponent
    }

    /// 按 glob 找文件（含隐藏文件），按修改时间从新到旧，最多 100 条。
    private static func globFiles(_ args: [String: Any]) throws -> String {
        let pattern = try string(args, "pattern")
        let path = try string(args, "path", fallback: ".")
        let root = try Workspace.resolve(path)
        let manager = FileManager.default
        var isDirectory: ObjCBool = false
        guard manager.fileExists(atPath: root.path, isDirectory: &isDirectory) else {
            throw ToolFailure.message("没有这个路径：\(path)")
        }
        guard isDirectory.boolValue else {
            throw ToolFailure.message("glob 的 path 要是目录：\(path)")
        }

        let limit = 100
        let keys: [URLResourceKey] = [.isDirectoryKey, .contentModificationDateKey]
        var found: [(url: URL, modified: Date)] = []
        let enumerator = manager.enumerator(
            at: root,
            includingPropertiesForKeys: keys,
            options: [],
            errorHandler: { _, _ in true }
        )
        while let item = enumerator?.nextObject() as? URL {
            let name = item.lastPathComponent
            if [".git", ".svn", ".hg", ".bzr", ".jj", ".sl"].contains(name) {
                enumerator?.skipDescendants()
                continue
            }
            let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
            if values?.isDirectory == true { continue }
            let relative = relativeTo(item, root: root)
            guard pathMatchesGlob(name, relative, pattern) else { continue }
            found.append((item, values?.contentModificationDate ?? Date.distantPast))
        }

        if found.isEmpty { return "No files found" }
        found.sort { $0.modified > $1.modified }
        let shown = found.prefix(limit).map { Workspace.relativePath(of: $0.url) }
        if found.count > limit {
            return shown.joined(separator: "\n")
                + "\n\n(Showing \(limit) of \(found.count) paths. Narrow pattern or path to see more.)"
        }
        return shown.joined(separator: "\n")
    }

    /// 按正则搜文本行（区分大小写），跳过隐藏文件、二进制和超大文件，最多 250 条。
    private static func grepFiles(_ args: [String: Any]) throws -> String {
        let pattern = try string(args, "pattern")
        let path = try string(args, "path", fallback: ".")
        let include = (try? string(args, "include", fallback: "")) ?? ""

        let regex: NSRegularExpression
        do {
            regex = try NSRegularExpression(pattern: pattern, options: [])
        } catch {
            throw ToolFailure.message("正则写得不对：\(error.localizedDescription)")
        }

        let start = try Workspace.resolve(path)
        let manager = FileManager.default
        var isDirectory: ObjCBool = false
        guard manager.fileExists(atPath: start.path, isDirectory: &isDirectory) else {
            throw ToolFailure.message("没有这个路径：\(path)")
        }

        let limit = 250
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey]
        var hits: [(path: String, line: Int, text: String)] = []
        var seen = 0
        var scanned = 0

        func scan(_ file: URL) {
            let values = try? file.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            if values?.isDirectory == true {
                let children = (try? manager.contentsOfDirectory(
                    at: file,
                    includingPropertiesForKeys: keys,
                    options: []
                )) ?? []
                for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                    if child.lastPathComponent.hasPrefix(".") { continue }
                    scan(child)
                }
                return
            }
            if (values?.fileSize ?? 0) > 1_500_000 { return }
            guard let data = try? Data(contentsOf: file),
                  let text = String(data: data, encoding: .utf8) else { return }
            let name = file.lastPathComponent
            let relative = relativeTo(file, root: start)
            if !include.isEmpty && !pathMatchesGlob(name, relative, include) { return }
            scanned += 1
            let display = Workspace.relativePath(of: file)
            let lines = text.components(separatedBy: "\n")
            for (index, rawLine) in lines.enumerated() {
                let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
                let range = NSRange(line.startIndex..<line.endIndex, in: line)
                guard regex.firstMatch(in: line, options: [], range: range) != nil else { continue }
                seen += 1
                if hits.count < limit {
                    hits.append((display, index + 1, line))
                }
            }
        }

        if isDirectory.boolValue {
            let children = (try? manager.contentsOfDirectory(
                at: start,
                includingPropertiesForKeys: keys,
                options: []
            )) ?? []
            for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                if child.lastPathComponent.hasPrefix(".") { continue }
                scan(child)
            }
        } else {
            scan(start)
        }

        if seen == 0 { return "No matches found" }

        var order: [String] = []
        var grouped: [String: [(Int, String)]] = [:]
        for hit in hits {
            if grouped[hit.path] == nil {
                order.append(hit.path)
                grouped[hit.path] = []
            }
            grouped[hit.path]?.append((hit.line, hit.text))
        }
        let sections = order.map { file -> String in
            let rows = (grouped[file] ?? []).map { "Line \($0.0): \($0.1)" }.joined(separator: "\n")
            return file + "\n" + rows
        }

        let noun = seen == 1 ? "match" : "matches"
        let header = hits.count < seen
            ? "Found \(hits.count) of \(seen) matches"
            : "Found \(seen) \(noun)"
        var result = header + "\n\n" + sections.joined(separator: "\n\n")
        if hits.count < seen {
            result += "\n\n(The complete result could not be saved; narrow pattern, path, or include to see more.)"
        }
        return clip(result)
    }

    /// todo_write：整份列表覆盖写 `Documents/todo.json`，id 按 content 保留。
    private static func todoWrite(_ args: [String: Any]) throws -> String {
        guard let rawTodos = args["todos"] as? [[String: Any]] else {
            throw ToolFailure.message("todos 必须是数组，每项是 {\"content\": string, \"status\": string}")
        }
        let validStatuses = ["pending", "in_progress", "completed"]
        var normalized: [(content: String, status: String)] = []
        var seenContent = Set<String>()
        var active = 0

        for (index, item) in rawTodos.enumerated() {
            guard let rawContent = item["content"] as? String else {
                throw ToolFailure.message("todos[\(index)].content 必须是字符串")
            }
            let content = rawContent.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !content.isEmpty else {
                throw ToolFailure.message("todos[\(index)].content 不能为空")
            }
            guard !seenContent.contains(content) else {
                throw ToolFailure.message("todos[\(index)].content 重复了：\(content)")
            }
            seenContent.insert(content)
            guard let status = item["status"] as? String, validStatuses.contains(status) else {
                throw ToolFailure.message("todos[\(index)].status 只能是 pending / in_progress / completed")
            }
            if status == "in_progress" { active += 1 }
            normalized.append((content, status))
        }
        if active > 1 {
            throw ToolFailure.message("最多只能有一个 in_progress（现在有 \(active) 个）")
        }

        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let storeURL = documents.appendingPathComponent("todo.json", isDirectory: false)
        var previousIds: [String: String] = [:]
        if let data = try? Data(contentsOf: storeURL),
           let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] {
            for entry in list {
                if let content = entry["content"] as? String, let id = entry["id"] as? String {
                    previousIds[content] = id
                }
            }
        }

        var output: [[String: Any]] = []
        for item in normalized {
            let id = previousIds[item.content] ?? ("t" + String(UUID().uuidString.prefix(8)).lowercased())
            output.append(["id": id, "content": item.content, "status": item.status])
        }
        let data = try JSONSerialization.data(withJSONObject: output, options: [.prettyPrinted])
        try data.write(to: storeURL, options: .atomic)

        let pending = normalized.filter { $0.status == "pending" }.count
        let inProgress = normalized.filter { $0.status == "in_progress" }.count
        let completed = normalized.filter { $0.status == "completed" }.count
        return "Updated todo list: \(pending) pending, \(inProgress) in progress, \(completed) completed."
    }

    private static func fileInfo(_ args: [String: Any]) throws -> String {
        let path = try string(args, "path")
        let url = try Workspace.resolve(path)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return "\(path) 不存在"
        }
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .creationDateKey])
        let isDirectory = values?.isDirectory ?? false
        var lines = ["路径：\(Workspace.relativePath(of: url))", "类型：\(isDirectory ? "目录" : "文件")"]
        if !isDirectory, let size = values?.fileSize {
            lines.append("大小：\(size) 字节")
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        formatter.timeZone = TimeZone.current
        if let modified = values?.contentModificationDate {
            lines.append("修改时间：\(formatter.string(from: modified))")
        }
        if let created = values?.creationDate {
            lines.append("创建时间：\(formatter.string(from: created))")
        }
        if isDirectory {
            let children = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
            lines.append("直接子项：\(children.count) 个")
        }
        return lines.joined(separator: "\n")
    }

    private static func copyPath(_ args: [String: Any]) throws -> String {
        let from = try string(args, "from")
        let to = try string(args, "to")
        let source = try Workspace.resolve(from)
        let target = try Workspace.resolve(to)
        guard FileManager.default.fileExists(atPath: source.path) else {
            throw ToolFailure.message("没有这个路径：\(from)")
        }
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(),
                                                withIntermediateDirectories: true,
                                                attributes: nil)
        try FileManager.default.copyItem(at: source, to: target)
        return "已复制 \(from) → \(to)"
    }

    private static func fetchURL(_ args: [String: Any]) async throws -> String {
        let raw = try string(args, "url")
        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https"
        else {
            throw ToolFailure.message("只支持完整的 http/https 网址，收到：\(raw)")
        }

        // 先走内置浏览器：直接 URLSession 容易被墙、超时，或者被站点拦掉。
        let bridge = await MainActor.run { BrowserBridge.shared }
        let opened = await MainActor.run { bridge.open(raw) }
        if !opened.hasPrefix("错误") {
            var page = ""
            for attempt in 0..<12 {
                try? await Task.sleep(nanoseconds: 500_000_000)
                page = await bridge.read()
                let loading = await bridge.isLoading
                if !loading && !page.hasPrefix("错误：") && page.count >= 120 { break }
                if attempt == 11 { break }
            }
            let body = page.trimmingCharacters(in: .whitespacesAndNewlines)
            if !body.hasPrefix("错误："), body.count >= 40 {
                return "（来自内置浏览器）\n" + clip(body)
            }
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.setValue("Mozilla/5.0 (iPad; CPU OS 17_0 like Mac OS X) DSH/1.0",
                         forHTTPHeaderField: "User-Agent")

        let (data, response) = try await URLSession.shared.data(for: request)
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        let mime = http?.mimeType ?? "unknown"
        let rawText = String(data: data, encoding: .utf8) ?? "（不是 UTF-8 文本，共 \(data.count) 字节）"
        let body = mime.contains("html") ? stripHTML(rawText) : rawText
        return "HTTP \(status) \(mime)\n" + clip(body)
    }

    private static func stripHTML(_ html: String) -> String {
        var text = html
        text = text.replacingOccurrences(of: "<script[\\s\\S]*?</script>", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: "<style[\\s\\S]*?</style>", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: "&nbsp;", with: " ")
        text = text.replacingOccurrences(of: "&amp;", with: "&")
        text = text.replacingOccurrences(of: "&lt;", with: "<")
        text = text.replacingOccurrences(of: "&gt;", with: ">")
        text = text.replacingOccurrences(of: "&quot;", with: "\"")
        text = text.replacingOccurrences(of: "[ \\t]+", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: "\\n{3,}", with: "\n\n", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func runJS(_ args: [String: Any]) throws -> String {
        let code = try string(args, "code")
        guard let context = JSContext() else {
            throw ToolFailure.message("创建 JavaScript 上下文失败")
        }

        final class Output {
            var lines: [String] = []
        }
        let output = Output()

        let log: @convention(block) (Any?) -> Void = { value in
            if let jsValue = value as? JSValue {
                output.lines.append(jsValue.toString() ?? "undefined")
            } else if let value = value {
                output.lines.append("\(value)")
            } else {
                output.lines.append("undefined")
            }
        }
        context.setObject(log, forKeyedSubscript: "consoleLog" as NSString)

        let prelude = """
        var __join = function (args) {
          var parts = [];
          for (var i = 0; i < args.length; i++) {
            var a = args[i];
            if (typeof a === 'object' && a !== null) {
              try { parts.push(JSON.stringify(a)); } catch (e) { parts.push(String(a)); }
            } else {
              parts.push(String(a));
            }
          }
          return parts.join(' ');
        };
        var console = {
          log: function () { consoleLog(__join(arguments)); },
          info: function () { consoleLog(__join(arguments)); },
          warn: function () { consoleLog('WARN: ' + __join(arguments)); },
          error: function () { consoleLog('ERROR: ' + __join(arguments)); }
        };
        """
        context.evaluateScript(prelude)
        _ = context.evaluateScript(code)

        if let exception = context.exception, let message = exception.toString() {
            let logs = output.lines.isEmpty ? "" : "\n--- console ---\n" + output.lines.joined(separator: "\n")
            return "JavaScript 抛出异常：" + message + logs
        }

        let text = output.lines.joined(separator: "\n")
        return clip(text.isEmpty ? "（执行完成，没有任何 console 输出）" : text)
    }

    private static func nowString() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss zzz"
        let absolute = formatter.string(from: Date())
        let iso = ISO8601DateFormatter().string(from: Date())
        return "\(absolute)\n\(iso)\n时区：\(TimeZone.current.identifier)"
    }
}
