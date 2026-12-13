import Foundation

// MARK: - 记忆模型

/// 一条记忆的可见范围：全局对所有会话生效，会话只对产生它的对话生效。
enum MemoryScope: String, Codable {
    case global
    case session
}

/// 一条已保存的记忆，持久化为 `Documents/memory.json`。
struct MemoryItem: Identifiable, Codable, Equatable {
    let id: String
    var text: String
    var createdAt: Date
    var scope: MemoryScope
    var sessionID: String?
    var enabled: Bool

    init(
        id: String = UUID().uuidString,
        text: String,
        createdAt: Date = Date(),
        scope: MemoryScope,
        sessionID: String? = nil,
        enabled: Bool = true
    ) {
        self.id = id
        self.text = text
        self.createdAt = createdAt
        self.scope = scope
        self.sessionID = sessionID
        self.enabled = enabled
    }

    private enum CodingKeys: String, CodingKey {
        case id, text, createdAt, scope, sessionID, enabled
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
        text = (try? c.decode(String.self, forKey: .text)) ?? ""
        createdAt = (try? c.decode(Date.self, forKey: .createdAt)) ?? Date()
        scope = (try? c.decode(MemoryScope.self, forKey: .scope)) ?? .global
        sessionID = try? c.decode(String.self, forKey: .sessionID)
        enabled = (try? c.decode(Bool.self, forKey: .enabled)) ?? true
    }
}

// MARK: - 日期编解码

/// JSON 里的日期统一走带毫秒的 ISO8601；读的时候兼容不带毫秒的旧值。
private enum MemoryCoding {
    static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    static func decodeDate(_ container: SingleValueDecodingContainer) throws -> Date {
        let raw = try container.decode(String.self)
        if let date = isoFormatter.date(from: raw) {
            return date
        }
        let plain = ISO8601DateFormatter()
        if let date = plain.date(from: raw) {
            return date
        }
        throw DecodingError.dataCorrupted(
            .init(codingPath: container.codingPath, debugDescription: "Invalid ISO8601 date: \(raw)")
        )
    }
}

// MARK: - 存储

/// 记忆的唯一入口。写入即落盘，读取只返回启用的条目。
@MainActor
final class MemoryStore: ObservableObject {
    static let shared = MemoryStore()

    @Published private(set) var items: [MemoryItem] = []
    /// 读写记忆时的可观察错误。失败不静默，记忆页可以据此提示。
    @Published private(set) var errorText: String?
    /// 读写失败时的附加回调。AppModel 把它接到运行日志，失败不只停在记忆页。
    var onError: ((String) -> Void)?

    /// 单个会话最多喂给模型的条数，避免提示词被会话记忆淹没。
    static let maxPromptItemsPerSession = 12
    private let maxPromptItems = 40
    private let maxPromptCharacters = 2400
    private let dedupSimilarity = 0.9

    private var loaded = false

    private static var documentsURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
    }

    private var fileURL: URL {
        Self.documentsURL.appendingPathComponent("memory.json")
    }

    private var backupURL: URL {
        Self.documentsURL.appendingPathComponent("memory.bak.json")
    }

    private init() {}

    /// 记下错误并通知外部；errorText 仍留给记忆页直接显示。
    private func report(_ message: String) {
        errorText = message
        onError?(message)
    }

    // MARK: 持久化

    /// 从磁盘加载，重复调用不会重复加载。
    func load() {
        guard !loaded else { return }
        loaded = true
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }

        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            report("记忆读取失败：\(error.localizedDescription)")
            return
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            return try MemoryCoding.decodeDate(container)
        }
        do {
            items = try decoder.decode([MemoryItem].self, from: data)
            errorText = nil
        } catch {
            backupCurrentFile()
            items = []
            report("记忆文件解析失败，已备份为 memory.bak.json：\(error.localizedDescription)")
        }
    }

    /// 写入磁盘；编码或写入失败时保留旧文件并给出可观察错误。
    func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(MemoryCoding.isoFormatter.string(from: date))
        }
        do {
            let data = try encoder.encode(items)
            try data.write(to: fileURL, options: .atomic)
            errorText = nil
        } catch {
            backupCurrentFile()
            report("记忆保存失败：\(error.localizedDescription)")
        }
    }

    /// 把现有文件复制成 memory.bak.json；失败只影响备份，不掩盖原始错误。
    private func backupCurrentFile() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            try FileManager.default.removeItem(at: backupURL)
            try FileManager.default.copyItem(at: fileURL, to: backupURL)
        } catch {
            errorText = "记忆备份失败：\(error.localizedDescription)"
            onError?(errorText ?? "")
        }
    }

    // MARK: 写入

    /// 新增一条记忆；文本与已有条目过于相似、或参数不完整时返回 false。
    @discardableResult
    func add(_ text: String, scope: MemoryScope, sessionID: String? = nil) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if scope == .session, sessionID == nil { return false }
        guard !isDuplicate(trimmed) else { return false }

        items.insert(
            MemoryItem(
                text: trimmed,
                scope: scope,
                sessionID: scope == .session ? sessionID : nil
            ),
            at: 0
        )
        save()
        return true
    }

    /// 是否与某条已有记忆的 token 重叠率超过阈值。
    func isDuplicate(_ text: String) -> Bool {
        let candidate = Self.tokens(of: text)
        guard !candidate.isEmpty else { return false }
        for item in items {
            let existing = Self.tokens(of: item.text)
            if Self.similarity(candidate, existing) > dedupSimilarity {
                return true
            }
        }
        return false
    }

    // MARK: 修改

    func remove(id: String) {
        let before = items.count
        items.removeAll { $0.id == id }
        if items.count != before { save() }
    }

    func setEnabled(_ enabled: Bool, for id: String) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].enabled = enabled
        save()
    }

    func clearSession(_ sessionID: String) {
        let before = items.count
        items.removeAll { $0.scope == .session && $0.sessionID == sessionID }
        if items.count != before { save() }
    }

    func clearAll() {
        guard !items.isEmpty else { return }
        items.removeAll()
        save()
    }

    // MARK: 读取

    func items(for scope: MemoryScope, sessionID: String? = nil) -> [MemoryItem] {
        items.filter { item in
            guard item.scope == scope else { return false }
            guard scope == .session else { return true }
            return item.sessionID == sessionID
        }
    }

    /// 拼进系统提示词的段落；只取启用的全局记忆和当前会话记忆。
    func promptContext(sessionID: String) -> String {
        let global = items.filter { $0.scope == .global && $0.enabled }
        let scoped = items.filter {
            $0.scope == .session && $0.enabled && $0.sessionID == sessionID
        }

        var lines: [String] = [Self.promptHeader]
        var used = Self.promptHeader.count + 1 + Self.promptFooter.count
        var kept = 0

        for line in global.map({ "- \($0.text)" }) {
            guard kept < maxPromptItems else { break }
            account(line, into: &lines, used: &used, kept: &kept)
        }
        for line in scoped.prefix(Self.maxPromptItemsPerSession).map({ "- \($0.text)" }) {
            guard kept < maxPromptItems else { break }
            account(line, into: &lines, used: &used, kept: &kept)
        }

        guard kept > 0 else { return "" }
        lines.append(Self.promptFooter)
        return lines.joined(separator: "\n")
    }

    private func account(_ line: String, into lines: inout [String], used: inout Int, kept: inout Int) {
        let addition = line.count + 1
        guard used + addition <= maxPromptCharacters else { return }
        lines.append(line)
        used += addition
        kept += 1
    }

    // MARK: 相似度

    /// 用中文/英文统一的两字 token 重叠率做近似查重，不引第三方依赖。
    private static func tokens(of text: String) -> Set<String> {
        let normalized = text
            .lowercased()
            .replacingOccurrences(of: "[^\\p{L}\\p{N}]+", with: " ", options: .regularExpression)
        let words = normalized.split(separator: " ")
        guard !words.isEmpty else { return [] }

        let joined = words.joined()
        let chars = Array(joined)
        var grams = Set<String>()
        if chars.count < 2 {
            grams.insert(joined)
        } else {
            for i in 0..<(chars.count - 1) {
                grams.insert(String(chars[i...i + 1]))
            }
        }
        if grams.isEmpty {
            return Set(words.map(String.init))
        }
        return grams
    }

    private static func similarity(_ a: Set<String>, _ b: Set<String>) -> Double {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        let overlap = a.intersection(b).count
        let union = a.union(b).count
        guard union > 0 else { return 0 }
        return Double(overlap) / Double(union)
    }

    // MARK: 提示词文案

    private static let promptHeader = """
    以下是自动提炼、可在记忆页编辑的信息。回答时自然遵守，不要逐条复述：
    """

    private static let promptFooter = "（这些记忆若与用户当前要求冲突，以当前要求为准。）"
}

// MARK: - 从聊天记录里跑一次提取

enum MemoryExtractor {
    /// 取最近 30 条 user/assistant 文本拼成转写稿；忽略工具事件与空消息。
    static func extractMessages(from items: [ChatItem]) -> [String] {
        var result: [String] = []
        for item in items.reversed() {
            guard result.count < 30 else { break }
            switch item.role {
            case .user:
                let text = normalized(item.text)
                if !text.isEmpty { result.append("用户：\(text)") }
            case .assistant:
                let text = normalized(item.text)
                if !text.isEmpty { result.append("助手：\(text)") }
            case .tool:
                continue
            }
        }
        return Array(result.reversed())
    }

    private static func normalized(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed.count <= 1200 { return trimmed }
        return String(trimmed.prefix(1200)) + "…"
    }

    /// 非流式的 Messages 请求，要求模型只输出一个 JSON 字符串数组。
    /// 接口地址完全拼不出来时返回 nil，由调用方跳过这一轮提炼。
    static func makeRequest(base: String, apiKey: String, model: String, transcript: String) -> URLRequest? {
        guard let url = MessagesAPI.endpoint(base: base) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")

        let content = transcript.isEmpty ? "（这一轮没有可提取的内容）" : transcript
        let body: [String: Any] = [
            "model": model,
            "max_tokens": 1024,
            "stream": false,
            "system": systemPrompt,
            "messages": [["role": "user", "content": content]],
        ]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return request
    }

    /// 从响应里抽 JSON 数组，兼容 ```json 代码块与纯 JSON 两种形态。
    static func parse(_ data: Data) -> [String] {
        guard data.count <= 256 * 1024 else { return [] }
        guard
            let json = try? JSONSerialization.jsonObject(with: data),
            let root = json as? [String: Any]
        else { return [] }

        let text: String
        if let blocks = root["content"] as? [[String: Any]],
           let block = blocks.first(where: { ($0["type"] as? String) == "text" }),
           let raw = block["text"] as? String {
            text = raw
        } else if let raw = root["output_text"] as? String {
            text = raw
        } else {
            return []
        }

        let payload = extractJSON(from: text)
        guard
            let payloadData = payload.data(using: .utf8),
            let decoded = try? JSONSerialization.jsonObject(with: payloadData),
            let array = decoded as? [Any]
        else { return [] }

        var result: [String] = []
        for element in array {
            let line: String?
            if let string = element as? String {
                line = string
            } else if let dict = element as? [String: Any] {
                line = dict["text"] as? String
            } else {
                line = nil
            }
            guard let line, !line.isEmpty else { continue }
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, !result.contains(trimmed) {
                result.append(trimmed)
            }
            if result.count >= 6 { break }
        }
        return result
    }

    /// 优先取 ```json 代码块；否则取第一个 [ 到最后一个 ] 之间的内容。
    private static func extractJSON(from text: String) -> String {
        if let open = text.range(of: "```") {
            var body = text[open.upperBound...]
            if body.hasPrefix("json") {
                body = body.dropFirst(4)
            }
            if let close = body.range(of: "```") {
                body = body[..<close.lowerBound]
            }
            let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("[") {
                return trimmed
            }
        }
        if let first = text.firstIndex(of: "["), let last = text.lastIndex(of: "]"), first < last {
            return String(text[first...last])
        }
        return text
    }

    private static let systemPrompt = """
    你是一个信息整理助手。下面是一段聊天记录，请从中提取值得长期记住的信息。

    只输出一个 JSON 字符串数组（不要 Markdown 代码块，不要解释），最多 6 条。
    每条一句话，写成完整陈述句。
    优先写：用户的长期偏好、习惯、事实、已经做出的决定。
    不要写：寒暄、临时状态、猜测、聊天里的琐碎细节。
    如果没有任何值得记住的内容，输出 []。
    """
}
