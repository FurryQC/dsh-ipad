import Foundation
import Combine

/// 团队里的一个子任务。id 在单次运行内唯一，UI 用 Set 记录展开状态。
struct TeamTask: Identifiable, Codable, Sendable {
    var id: String
    var title: String
    var brief: String
    var status: String
    var result: String

    init(id: String, title: String, brief: String, status: String = "pending", result: String = "") {
        self.id = id
        self.title = title
        self.brief = brief
        self.status = status
        self.result = result
    }
}

/// 协议层失败，统一成可以直接显示的中文。
private struct TeamFailure: LocalizedError {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var errorDescription: String? {
        return message
    }
}

/// dataTask 的回调在 URLSession 的队列上写、调用线程在信号量后读。
/// 有信号量做同步，这里可以安全地跨线程携带结果。
private final class ResponseBox: @unchecked Sendable {
    var result: Result<String, Error> = .failure(TeamFailure("请求没有完成。"))
}

/// 关掉执行页后还要能恢复的最近一次结果。
private struct TeamRunSnapshot: Codable {
    var goal: String
    var tasks: [TeamTask]
    var summary: String
    var phase: String
    var updatedAt: Date
}

/// 并行子智能体编排器：plan 拆任务 → runAll 并行跑 → synthesize 汇总。
///
/// 三个步骤都是同步阻塞的（URLSession + DispatchSemaphore），调用方负责放到后台。
/// UI 用 `start`，它会把完整流程丢到全局队列；不要在主线程直接调 `run`。
final class AgentTeamRunner: ObservableObject {
    static let shared = AgentTeamRunner()

    @Published var tasks: [TeamTask] = []
    @Published var summary: String = ""
    @Published var phase: String = "待命"
    @Published var isRunning: Bool = false

    /// 子任务在每个阶段开始前检查它；置 true 后未开始的任务直接记为失败并跳过请求。
    /// 用锁包住，因为 UI 在主线程写，子任务在并发队列读。
    var cancelled: Bool {
        get {
            cancelLock.lock()
            defer { cancelLock.unlock() }
            return cancelFlag
        }
        set {
            cancelLock.lock()
            cancelFlag = newValue
            cancelLock.unlock()
        }
    }

    private let cancelLock = NSLock()
    private var cancelFlag = false
    /// 后台线程读任务用的镜像；@Published 的 UI 更新改成异步后，逻辑不能再直接读 tasks。
    private let stateLock = NSLock()
    private var taskState: [TeamTask] = []
    private var currentGoal = ""
    private var startedAt = Date()
    private var failureNote: String?
    private let responseTimeout: TimeInterval = 150

    private init() {
        guard let url = Self.resultsURL,
              let data = try? Data(contentsOf: url),
              let snapshot = try? JSONDecoder().decode(TeamRunSnapshot.self, from: data) else { return }
        currentGoal = snapshot.goal
        tasks = snapshot.tasks
        summary = snapshot.summary
        phase = snapshot.phase
    }

    private static var resultsURL: URL? {
        Workspace.prepare()
        return Workspace.root.appendingPathComponent("agent-team-results.json")
    }

    /// 「发到聊天」用的纯文本汇总；页面关掉后从磁盘恢复，结果不再丢。
    var shareText: String {
        var lines: [String] = []
        let trimmedSummary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSummary.isEmpty {
            lines.append(trimmedSummary)
        }
        if !tasks.isEmpty {
            lines.append("")
            lines.append("子任务：")
            for task in tasks {
                lines.append("- \(task.title) [\(task.status)]")
                let result = task.result.trimmingCharacters(in: .whitespacesAndNewlines)
                if !result.isEmpty {
                    lines.append("  \(result)")
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - 对外入口

    /// UI 入口：立刻返回，完整流程放到后台队列。
    func start(goal: String, apiKey: String, baseURL: String, model: String) {
        let text = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isRunning else { return }
        // 上一轮的取消标志只属于上一轮，新的一轮从干净状态开始。
        cancelled = false
        applyOnMain {
            self.phase = "准备中…"
            self.isRunning = true
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.run(goal: text, apiKey: apiKey, baseURL: baseURL, model: model)
        }
    }

    /// 完整流程，同步阻塞。直接调用时必须自己在后台线程。
    func run(goal: String, apiKey: String, baseURL: String, model: String) {
        let text = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        failureNote = nil
        startedAt = Date()
        applyOnMain {
            self.tasks = []
            self.summary = ""
            self.phase = "拆解目标…"
            self.isRunning = true
        }

        plan(goal: text, apiKey: apiKey, baseURL: baseURL, model: model)
        if cancelled || snapshotTasks().isEmpty {
            finishRun()
            return
        }

        runAll(apiKey: apiKey, baseURL: baseURL, model: model)
        if cancelled {
            finishRun()
            return
        }

        synthesize(apiKey: apiKey, baseURL: baseURL, model: model)
        finishRun()
    }

    /// 取消：已发出的请求等它自己返回，还没开始的任务跳过。
    func cancel() {
        cancelled = true
        applyOnMain { self.phase = "正在取消…" }
    }

    // MARK: - 第一步：拆任务

    func plan(goal: String, apiKey: String, baseURL: String, model: String) {
        let text = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        currentGoal = text
        failureNote = nil
        setTaskState([])
        applyOnMain {
            self.tasks = []
            self.summary = ""
            self.phase = "拆解目标…"
        }

        let system = """
        你是任务规划器。把一个总目标拆成 2 到 4 个可以独立并行执行的子任务。
        只输出 JSON 数组，不要 Markdown 代码块，不要任何解释。格式：
        [{"title":"不超过 18 字的短标题","brief":"这个子任务要做什么、交付物和完成标准"}]
        子任务之间不要互相依赖；每个 brief 都要能单独看懂。
        """
        let prompt = "总目标：\n\(text)"
        do {
            let raw = try send(system: system, user: prompt, maxTokens: 1200, apiKey: apiKey, baseURL: baseURL, model: model)
            let parsed = Self.parsePlan(raw, goal: text)
            let note = parsed.fallback ? "拆解结果不是标准 JSON，已改为单任务执行。" : "拆出 \(parsed.tasks.count) 个子任务，准备并行执行。"
            setTaskState(parsed.tasks)
            applyOnMain {
                self.tasks = parsed.tasks
                self.phase = note
            }
        } catch {
            let note = "拆解失败：\(error.localizedDescription)"
            failureNote = note
            setTaskState([])
            applyOnMain {
                self.tasks = []
                self.phase = note
            }
        }
    }

    // MARK: - 第二步：并行跑

    func runAll(apiKey: String, baseURL: String, model: String) {
        let snapshot = snapshotTasks()
        guard !snapshot.isEmpty else { return }
        applyOnMain { self.phase = "并行执行 \(snapshot.count) 个子任务…" }

        let group = DispatchGroup()
        let queue = DispatchQueue(label: "dsh.agentteam.parallel", attributes: .concurrent)
        for item in snapshot {
            group.enter()
            queue.async { [weak self] in
                guard let self = self else {
                    group.leave()
                    return
                }
                defer { group.leave() }

                if self.cancelled {
                    self.updateTask(item.id, status: "failed", result: "已取消。")
                    return
                }
                self.updateTask(item.id, status: "running", result: "")

                let system = """
                你是一个并行子智能体。只完成交给你的这一部分，输出可以直接汇总的成品。
                不要复述任务，不要问问题，不要提及其他子任务，不要写开场白。
                """
                let prompt = """
                总目标：
                \(self.currentGoal)

                你负责的子任务：\(item.title)
                \(item.brief)

                直接给出结果。需要数据时先给结论，再给必要的依据。
                """
                do {
                    let output = try self.send(
                        system: system,
                        user: prompt,
                        maxTokens: 2048,
                        apiKey: apiKey,
                        baseURL: baseURL,
                        model: model
                    )
                    if self.cancelled {
                        self.updateTask(item.id, status: "failed", result: "已取消。")
                    } else {
                        self.updateTask(item.id, status: "done", result: output)
                    }
                } catch {
                    self.updateTask(item.id, status: "failed", result: "失败：\(error.localizedDescription)")
                }
            }
        }
        group.wait()

        if !cancelled {
            applyOnMain { self.phase = "子任务已结束，准备汇总。" }
        }
    }

    // MARK: - 第三步：汇总

    func synthesize(apiKey: String, baseURL: String, model: String) {
        let snapshot = snapshotTasks()
        guard !snapshot.isEmpty else { return }

        if cancelled {
            applyOnMain {
                self.summary = "任务已取消。"
                self.phase = "已取消"
            }
            return
        }

        let succeeded = snapshot.filter {
            $0.status == "done" && !$0.result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        if succeeded.isEmpty {
            let local = Self.localSummary(snapshot)
            failureNote = "全部子任务失败。"
            applyOnMain {
                self.summary = local
                self.phase = "全部子任务失败，未调用汇总模型。"
            }
            return
        }

        applyOnMain { self.phase = "汇总结果…" }
        var sections: [String] = []
        for (index, task) in snapshot.enumerated() {
            let state = task.status == "done" ? "完成" : "失败"
            sections.append("[\(index + 1)] \(task.title)（\(state)）\n\(Self.clipped(task.result, limit: 4500))")
        }

        let system = """
        你是汇总者。根据总目标和各子任务结果，写一段给用户看的结论。
        先给最终答案，再给关键依据；有失败或缺口要明确说出来；不要罗列执行过程，不要重复子任务标题。
        """
        let prompt = """
        总目标：
        \(currentGoal)

        各子任务结果：
        \(sections.joined(separator: "\n\n"))
        """
        do {
            let output = try send(system: system, user: prompt, maxTokens: 2000, apiKey: apiKey, baseURL: baseURL, model: model)
            if cancelled {
                applyOnMain {
                    self.summary = "任务已取消，汇总未写入。"
                    self.phase = "已取消"
                }
            } else {
                applyOnMain {
                    self.summary = output
                    self.phase = "汇总完成。"
                }
            }
        } catch {
            let local = Self.localSummary(snapshot)
            let note = "汇总请求失败：\(error.localizedDescription)"
            failureNote = "汇总请求失败。"
            applyOnMain {
                self.summary = note + "\n\n" + local
                self.phase = "汇总失败，已保留子任务结果。"
            }
        }
    }

    // MARK: - 收尾

    private func finishRun() {
        let seconds = Date().timeIntervalSince(startedAt)
        applyOnMain {
            let wasCancelled = self.cancelled
            self.isRunning = false
            if wasCancelled {
                if self.summary.isEmpty {
                    self.summary = "任务已取消。"
                }
                self.phase = String(format: "已取消（用时 %.1f 秒）", seconds)
            } else if let note = self.failureNote {
                self.phase = String(format: "%@（用时 %.1f 秒）", note, seconds)
            } else {
                self.phase = String(format: "完成，用时 %.1f 秒", seconds)
            }
            // 这一轮结束才清取消标志，下一轮 start 自己会再清一次。
            self.cancelled = false
            self.archiveResult()
        }
    }

    /// 只写这一轮真正产生过的结果，避免拆解阶段失败时用空结果盖掉上一次。
    private func archiveResult() {
        guard !tasks.isEmpty || !summary.isEmpty else { return }
        guard let url = Self.resultsURL else { return }
        let snapshot = TeamRunSnapshot(goal: currentGoal,
                                       tasks: tasks,
                                       summary: summary,
                                       phase: phase,
                                       updatedAt: Date())
        do {
            let data = try JSONEncoder().encode(snapshot)
            try data.write(to: url, options: .atomic)
        } catch {
            // 落盘失败不影响本次展示；页面关掉最多丢这一次的恢复能力。
        }
    }

    private func updateTask(_ id: String, status: String, result: String) {
        // 先把结果同步写进后台镜像，synthesize 在 group.wait 之后才读得到最新状态。
        updateTaskState(id, status: status, result: result)
        applyOnMain {
            guard let index = self.tasks.firstIndex(where: { $0.id == id }) else { return }
            self.tasks[index].status = status
            self.tasks[index].result = result
            let finished = self.tasks.filter { $0.status == "done" || $0.status == "failed" }.count
            self.phase = "并行执行：已完成 \(finished)/\(self.tasks.count)"
        }
    }

    private func snapshotTasks() -> [TeamTask] {
        stateLock.lock()
        defer { stateLock.unlock() }
        return taskState
    }

    private func setTaskState(_ tasks: [TeamTask]) {
        stateLock.lock()
        taskState = tasks
        stateLock.unlock()
    }

    private func updateTaskState(_ id: String, status: String, result: String) {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard let index = taskState.firstIndex(where: { $0.id == id }) else { return }
        taskState[index].status = status
        taskState[index].result = result
    }

    /// 所有 @Published 的写入都从这里走。主线程直接执行，后台线程异步切回主线程，
    /// 不用 sync —— 主线程忙的时候 sync 会把两边互相等死。
    private func applyOnMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }

    // MARK: - 网络

    /// 一次非流式 Messages 请求。失败抛 TeamFailure，不重试。
    private func send(system: String, user: String, maxTokens: Int,
                      apiKey: String, baseURL: String, model: String) throws -> String {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            throw TeamFailure("没有 API key，先在设置里填一个。")
        }
        guard let url = MessagesAPI.endpoint(base: baseURL) else {
            throw TeamFailure("接口地址不可用：\(baseURL)")
        }

        let root: [String: Any] = [
            "model": model,
            "max_tokens": maxTokens,
            "stream": false,
            "system": system,
            "messages": [["role": "user", "content": [["type": "text", "text": user]]]],
            "thinking": ["type": "disabled"],
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: root, options: []) else {
            throw TeamFailure("请求体编码失败。")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue("application/json", forHTTPHeaderField: "accept")
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")

        let semaphore = DispatchSemaphore(value: 0)
        let box = ResponseBox()
        let task = URLSession.shared.dataTask(with: request) { data, response, error in
            defer { semaphore.signal() }

            if let error = error {
                box.result = .failure(TeamFailure("网络错误：\(error.localizedDescription)"))
                return
            }
            guard let http = response as? HTTPURLResponse else {
                box.result = .failure(TeamFailure("服务器没有返回 HTTP 响应。"))
                return
            }

            let payload = data ?? Data()
            guard http.statusCode == 200 else {
                let raw = String(data: payload, encoding: .utf8) ?? ""
                let detail = raw.count > 600 ? String(raw.prefix(600)) + "…" : raw
                let suffix = detail.isEmpty ? "" : "：" + detail
                box.result = .failure(TeamFailure("HTTP \(http.statusCode)\(suffix)"))
                return
            }

            if let text = Self.responseText(payload),
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                box.result = .success(text)
            } else {
                box.result = .failure(TeamFailure("响应里没有可用的文本内容。"))
            }
        }
        task.resume()

        switch semaphore.wait(timeout: .now() + responseTimeout) {
        case .timedOut:
            task.cancel()
            throw TeamFailure("请求超时（\(Int(responseTimeout)) 秒）。")
        case .success:
            break
        }
        return try box.result.get()
    }

    // MARK: - 解析

    private struct PlanResult {
        var tasks: [TeamTask]
        var fallback: Bool
    }

    private static func responseText(_ data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data, options: []),
              let root = object as? [String: Any] else { return nil }

        if let content = root["content"] as? [[String: Any]] {
            var parts: [String] = []
            for block in content where (block["type"] as? String) == "text" {
                if let text = block["text"] as? String, !text.isEmpty {
                    parts.append(text)
                }
            }
            let joined = parts.joined()
            if !joined.isEmpty { return joined }
        }
        if let text = root["content"] as? String, !text.isEmpty { return text }
        if let text = root["text"] as? String, !text.isEmpty { return text }
        return nil
    }

    private static func parsePlan(_ raw: String, goal: String) -> PlanResult {
        let cleaned = stripFences(raw)

        // 优先找最外层的数组。模型偶尔会在数组前后带解释，按 [ 到 ] 截。
        if let array = jsonArray(in: cleaned) {
            let parsed = tasks(from: array)
            if !parsed.isEmpty {
                return PlanResult(tasks: Array(parsed.prefix(4)), fallback: false)
            }
        }

        // 有的模型返回 {"tasks":[...]} 或单个任务对象。
        if let object = jsonObject(in: cleaned) {
            for key in ["tasks", "subtasks", "plan", "items"] {
                if let items = object[key] as? [Any] {
                    let parsed = tasks(from: items)
                    if !parsed.isEmpty {
                        return PlanResult(tasks: Array(parsed.prefix(4)), fallback: false)
                    }
                }
            }
            if let single = task(from: object, index: 0) {
                return PlanResult(tasks: [single], fallback: false)
            }
        }

        let clippedGoal = String(goal.prefix(18)).trimmingCharacters(in: .whitespacesAndNewlines)
        let title = clippedGoal.isEmpty ? "执行目标" : clippedGoal
        return PlanResult(tasks: [TeamTask(id: "task-1", title: title, brief: goal)], fallback: true)
    }

    private static func stripFences(_ raw: String) -> String {
        return raw
            .replacingOccurrences(of: "```json", with: "")
            .replacingOccurrences(of: "```JSON", with: "")
            .replacingOccurrences(of: "```Json", with: "")
            .replacingOccurrences(of: "```", with: "")
    }

    private static func jsonArray(in text: String) -> [Any]? {
        var searchStart = text.startIndex
        while let start = text[searchStart...].firstIndex(of: "[") {
            if let end = text.lastIndex(of: "]"), start < end {
                let fragment = String(text[start...end])
                if let data = fragment.data(using: .utf8),
                   let object = try? JSONSerialization.jsonObject(with: data, options: []),
                   let array = object as? [Any] {
                    return array
                }
            }
            searchStart = text.index(after: start)
        }
        return nil
    }

    private static func jsonObject(in text: String) -> [String: Any]? {
        var searchStart = text.startIndex
        while let start = text[searchStart...].firstIndex(of: "{") {
            if let end = text.lastIndex(of: "}"), start < end {
                let fragment = String(text[start...end])
                if let data = fragment.data(using: .utf8),
                   let object = try? JSONSerialization.jsonObject(with: data, options: []),
                   let dict = object as? [String: Any] {
                    return dict
                }
            }
            searchStart = text.index(after: start)
        }
        return nil
    }

    private static func tasks(from items: [Any]) -> [TeamTask] {
        var result: [TeamTask] = []
        for item in items {
            if let dict = item as? [String: Any] {
                if let parsed = task(from: dict, index: result.count) {
                    result.append(parsed)
                }
            } else if let text = item as? String {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    result.append(TeamTask(
                        id: "task-\(result.count + 1)",
                        title: String(trimmed.prefix(18)),
                        brief: trimmed
                    ))
                }
            }
        }
        return result
    }

    private static func task(from dict: [String: Any], index: Int) -> TeamTask? {
        let title = stringValue(dict["title"]) ?? stringValue(dict["name"]) ?? ""
        let brief = stringValue(dict["brief"])
            ?? stringValue(dict["description"])
            ?? stringValue(dict["detail"])
            ?? stringValue(dict["task"])
            ?? ""
        guard !title.isEmpty || !brief.isEmpty else { return nil }
        let finalTitle = title.isEmpty ? String(brief.prefix(18)) : title
        let finalBrief = brief.isEmpty ? title : brief
        return TeamTask(id: "task-\(index + 1)", title: finalTitle, brief: finalBrief)
    }

    private static func stringValue(_ value: Any?) -> String? {
        guard let text = value as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func clipped(_ text: String, limit: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit else { return trimmed }
        return String(trimmed.prefix(limit)) + "\n…（已截断）"
    }

    private static func localSummary(_ tasks: [TeamTask]) -> String {
        let lines = tasks.map { task -> String in
            let state: String
            if task.status == "done" {
                state = "完成"
            } else if task.status == "failed" {
                state = "失败"
            } else {
                state = "未完成"
            }
            let text = clipped(task.result, limit: 1200)
            return "· \(task.title)（\(state)）\n\(text.isEmpty ? "没有返回内容。" : text)"
        }
        return lines.joined(separator: "\n\n")
    }
}
