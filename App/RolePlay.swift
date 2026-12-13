import Foundation
import Combine

// MARK: - 数据模型

/// 角色在名单上的状态。`removed` 是软删：台词和 id 都留着，
/// 汇流时间线不会因为少了一个人而错位。
enum RPCastStatus: String, Codable {
    case idle
    case acting
    case paused
    case removed

    /// 界面上显示的字。
    var title: String {
        switch self {
        case .idle: return "待命"
        case .acting: return "发言中"
        case .paused: return "已暂停"
        case .removed: return "已移除"
        }
    }

    /// 还能开口的状态。暂停和退场都不占镜头。
    var isInPlay: Bool {
        return self == .idle || self == .acting
    }
}

/// 一个角色。`id` 用字符串而不是 UUID：它要和 `RPLine`、落盘文件、外部回填的
/// `sessionID` 对得上，不该跟 Swift 的类型绑定。
///
/// `sessionID` 是这个角色自己那条子对话的 id，由宿主在 `AppModel.sessions` 里
/// 建好之后用 `setCastSession` 回填。角色模型本身不碰 AppModel。
struct RPCast: Identifiable, Codable, Equatable {
    let id: String
    var name: String
    var persona: String
    var status: RPCastStatus
    var lastLine: String
    var sessionID: String
}

extension RPCast {
    init(name: String,
         persona: String,
         status: RPCastStatus = .idle,
         lastLine: String = "",
         sessionID: String = "") {
        self.init(id: UUID().uuidString,
                  name: name,
                  persona: persona,
                  status: status,
                  lastLine: lastLine,
                  sessionID: sessionID)
    }

    enum CodingKeys: String, CodingKey {
        case id, name, persona, status, lastLine, sessionID
    }

    /// 每个字段都允许缺失：旧文件、手改过的文件、以后加字段，都不该让整份存档读不出来。
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? "未命名"
        persona = try container.decodeIfPresent(String.self, forKey: .persona) ?? ""
        let raw = try container.decodeIfPresent(String.self, forKey: .status) ?? RPCastStatus.idle.rawValue
        status = RPCastStatus(rawValue: raw) ?? .idle
        lastLine = try container.decodeIfPresent(String.self, forKey: .lastLine) ?? ""
        sessionID = try container.decodeIfPresent(String.self, forKey: .sessionID) ?? ""
    }
}

/// 一个剧组：一位导演会话 + 一批角色。
///
/// `maxCasts` 是软上限：超出的角色排进 `RolePlayStore.pending`，等有人退场再补位，
/// 不会拒绝，也不会把用户的点名单丢掉。
struct RPGroup: Identifiable, Codable, Equatable {
    /// 同时在场的角色上限。再多的话每轮都要发十几次请求，演起来也会糊成一团。
    static let maxCasts = 12

    let id: String
    var directorSessionID: String
    var casts: [RPCast]
    var isActive: Bool
    var world: String
    var createdAt: Date

    /// 还在名单上的角色数（退场的不算）。
    var castCount: Int {
        return casts.filter { $0.status != .removed }.count
    }

    /// 还能进人的位置。
    var openSlots: Int {
        return max(0, RPGroup.maxCasts - castCount)
    }
}

extension RPGroup {
    init(directorSessionID: String,
         casts: [RPCast] = [],
         isActive: Bool = true,
         world: String = "",
         createdAt: Date = Date()) {
        self.init(id: UUID().uuidString,
                  directorSessionID: directorSessionID,
                  casts: casts,
                  isActive: isActive,
                  world: world,
                  createdAt: createdAt)
    }

    enum CodingKeys: String, CodingKey {
        case id, directorSessionID, casts, isActive, world, createdAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        directorSessionID = try container.decodeIfPresent(String.self, forKey: .directorSessionID) ?? ""
        casts = try container.decodeIfPresent([RPCast].self, forKey: .casts) ?? []
        isActive = try container.decodeIfPresent(Bool.self, forKey: .isActive) ?? true
        world = try container.decodeIfPresent(String.self, forKey: .world) ?? ""
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
    }
}

/// 一句话是谁说的。主对话默认不参与扮演，只在询问 / 裁决时以 `.director` 出现。
enum RPLineAuthor: String, Codable {
    case director
    case cast
    case user
}

/// 汇流时间线上的一句话。`castName` 对 `.cast` 是说话人，对 `.director` 是这条命令
/// 点名给谁（为空表示说给所有人 / 旁白）。
struct RPLine: Identifiable, Codable, Equatable {
    let id: String
    var groupID: String
    var author: RPLineAuthor
    var castName: String?
    var text: String
    var at: Date
}

extension RPLine {
    init(groupID: String,
         author: RPLineAuthor,
         castName: String? = nil,
         text: String,
         at: Date = Date()) {
        self.init(id: UUID().uuidString,
                  groupID: groupID,
                  author: author,
                  castName: castName,
                  text: text,
                  at: at)
    }

    enum CodingKeys: String, CodingKey {
        case id, groupID, author, castName, text, at
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        groupID = try container.decodeIfPresent(String.self, forKey: .groupID) ?? ""
        let raw = try container.decodeIfPresent(String.self, forKey: .author) ?? RPLineAuthor.cast.rawValue
        author = RPLineAuthor(rawValue: raw) ?? .cast
        castName = try container.decodeIfPresent(String.self, forKey: .castName)
        text = try container.decodeIfPresent(String.self, forKey: .text) ?? ""
        at = try container.decodeIfPresent(Date.self, forKey: .at) ?? Date()
    }
}

/// 超出软上限、在队列里等位子的角色。和 `RPCast` 分开存：
/// 队列里的名字还没成为角色，不该出现在时间线和角色列表里。
struct RPPendingCast: Identifiable, Codable, Equatable {
    let id: String
    var groupID: String
    var name: String
    var persona: String
    var at: Date
}

extension RPPendingCast {
    init(groupID: String, name: String, persona: String, at: Date = Date()) {
        self.init(id: UUID().uuidString,
                  groupID: groupID,
                  name: name,
                  persona: persona,
                  at: at)
    }

    enum CodingKeys: String, CodingKey {
        case id, groupID, name, persona, at
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        groupID = try container.decodeIfPresent(String.self, forKey: .groupID) ?? ""
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        persona = try container.decodeIfPresent(String.self, forKey: .persona) ?? ""
        at = try container.decodeIfPresent(Date.self, forKey: .at) ?? Date()
    }
}

// MARK: - 运行时存储

/// 多人角色扮演的唯一状态源：剧组、角色、汇流时间线，全部落在 `Documents/roleplay.json`。
///
/// 写操作一律走方法，UI 只读 `@Published`。`casts` 是所有角色的平铺视图，
/// 它不单独存一份 —— 两份数据总会对不上，尤其是删人、改状态的时候。
final class RolePlayStore: ObservableObject {
    static let shared = RolePlayStore()

    /// 剧组按创建时间从新到旧。第一个就是最近在玩的那组。
    @Published private(set) var groups: [RPGroup] = []
    /// 所有声音的汇流时间线，按 groupID 取用。
    @Published private(set) var lines: [RPLine] = []
    /// 软上限之外排队等位子的角色。
    @Published private(set) var pending: [RPPendingCast] = []
    /// 最近一次落盘失败的原因。读 / 写都失败时 UI 要能说出来，不能装作没事。
    @Published private(set) var saveError: String?

    static let fileName = "roleplay.json"

    /// 所有角色的平铺视图（按剧组顺序）。只读，改角色请走 `addCast` / `pause` 这些方法。
    var casts: [RPCast] {
        return groups.flatMap { $0.casts }
    }

    private var storeURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent(RolePlayStore.fileName)
    }

    init() {
        load()
    }

    // MARK: 读

    func group(id: String) -> RPGroup? {
        return groups.first { $0.id == id }
    }

    /// 按主对话会话 id 找剧组。主对话不显示在时间线上，但它是这组的总指挥。
    func group(directorSessionID: UUID) -> RPGroup? {
        let key = directorSessionID.uuidString
        return groups.first { $0.directorSessionID == key }
    }

    func cast(groupID: String, castID: String) -> RPCast? {
        return group(id: groupID)?.casts.first { $0.id == castID }
    }

    /// 按名字找在场角色。导演给的名单里只有名字，没有我们的内部 id。
    func cast(groupID: String, name: String) -> RPCast? {
        return group(id: groupID)?.casts.first { $0.name == name && $0.status != .removed }
    }

    /// 当下正在演的剧组。同一时间只允许一个，避免两条主线抢同一块时间线。
    func currentActive() -> RPGroup? {
        return groups.first { $0.isActive }
    }

    /// 某个剧组的时间线，按时间排序；同一秒里的按写入顺序排。
    func lines(for groupID: String) -> [RPLine] {
        var filtered: [(offset: Int, line: RPLine)] = []
        for (offset, line) in lines.enumerated() where line.groupID == groupID {
            filtered.append((offset, line))
        }
        filtered.sort { lhs, rhs in
            if lhs.line.at != rhs.line.at { return lhs.line.at < rhs.line.at }
            return lhs.offset < rhs.offset
        }
        return filtered.map { $0.line }
    }

    /// 最近几句，给角色请求当上下文。按时间正序返回。
    func recentLines(for groupID: String, limit: Int) -> [RPLine] {
        let all = lines(for: groupID)
        guard limit > 0, all.count > limit else { return all }
        return Array(all.suffix(limit))
    }

    /// 主对话系统提示词里的剧组片段：世界设定、在场角色、最近发生的事。
    /// 只把「导演会话 = 当前会话」的激活剧组拼进去，别让别的会话也知道这群人。
    /// 没有激活剧组或整组都退场时返回空串，调用方直接跳过。
    func promptFragment(for directorSessionID: UUID) -> String {
        guard let group = group(directorSessionID: directorSessionID), group.isActive else { return "" }
        var sections: [String] = [
            "你是这场角色扮演的总控（当前主对话），只负责排戏、调度和裁决，不扮演任何角色。"
                + "角色由各自的子智能体承担，子智能体有自己的独立会话。"
        ]

        let world = group.world.trimmingCharacters(in: .whitespacesAndNewlines)
        if !world.isEmpty {
            sections.append("剧情背景：\(world)")
        }

        let castLines = group.casts
            .filter { $0.status != .removed }
            .map { cast -> String in
                let persona = cast.persona.trimmingCharacters(in: .whitespacesAndNewlines)
                return persona.isEmpty ? "- \(cast.name)" : "- \(cast.name)：\(persona)"
            }
        if !castLines.isEmpty {
            sections.append("当前剧组：\n" + castLines.joined(separator: "\n"))
        }

        let recent = recentLines(for: group.id, limit: 6).map { line -> String in
            let who: String
            switch line.author {
            case .cast: who = line.castName ?? "角色"
            case .director: who = line.castName.map { "旁白（点名 \($0)）" } ?? "旁白"
            case .user: who = "用户"
            }
            return "\(who)：\(line.text)"
        }
        if !recent.isEmpty {
            sections.append("最近发生：\n" + recent.joined(separator: "\n"))
        }

        return sections.joined(separator: "\n\n")
    }

    /// 子智能体会话的人格片段：会话绑定到哪个角色，就用哪个角色的人设说话。
    /// `AppModel.basePrompt(sessionID:)` 会把它拼进该会话的系统提示词。
    func personaFragment(for sessionID: UUID) -> String {
        let key = sessionID.uuidString
        for group in groups {
            guard let cast = group.casts.first(where: { $0.status != .removed && $0.sessionID == key }) else {
                continue
            }
            var lines = [
                "你现在扮演「\(cast.name)」，这是你的角色人格，优先于普通助手语气。",
                cast.persona.isEmpty ? "没有更多设定，按名字和现场语境自然发挥。" : cast.persona,
                "只以「\(cast.name)」的身份说话，不要跳出角色，不要自称 AI。"
            ]
            let world = group.world.trimmingCharacters(in: .whitespacesAndNewlines)
            if !world.isEmpty {
                lines.append("剧情背景：\(world)")
            }
            return lines.joined(separator: "\n")
        }
        return ""
    }

    /// 导演最后一次点名给这个角色的命令。角色卡片上显示的那行就是它。
    func command(for castName: String, groupID: String) -> String? {
        return lines(for: groupID).last { $0.author == .director && $0.castName == castName }?.text
    }

    // MARK: 剧组

    /// 建组。同一个主对话只会有一组，重复调用直接返回原来那组。
    /// 新组默认就是开演的，旧组自动收工。
    @discardableResult
    func startGroup(directorSessionID: UUID, world: String = "") -> RPGroup {
        let key = directorSessionID.uuidString
        if let existing = groups.first(where: { $0.directorSessionID == key }) {
            return existing
        }
        let group = RPGroup(directorSessionID: key,
                            isActive: true,
                            world: world.trimmingCharacters(in: .whitespacesAndNewlines))
        for index in groups.indices {
            groups[index].isActive = false
        }
        groups.insert(group, at: 0)
        persist()
        return group
    }

    /// 让这一组开演，其它组收工。
    func activate(groupID: String) {
        guard groups.contains(where: { $0.id == groupID }) else { return }
        var changed = false
        for index in groups.indices {
            let next = groups[index].id == groupID
            if groups[index].isActive != next {
                groups[index].isActive = next
                changed = true
            }
        }
        if changed { persist() }
    }

    func deactivate(groupID: String) {
        guard let index = groups.firstIndex(where: { $0.id == groupID }), groups[index].isActive else { return }
        groups[index].isActive = false
        persist()
    }

    func setWorld(_ world: String, groupID: String) {
        guard let index = groups.firstIndex(where: { $0.id == groupID }) else { return }
        let trimmed = world.trimmingCharacters(in: .whitespacesAndNewlines)
        guard groups[index].world != trimmed else { return }
        groups[index].world = trimmed
        persist()
    }

    /// 删掉整组（连台词和队列一起清）。角色卡片上的「移除」只软删角色，不走这里。
    func clear(groupID: String) {
        groups.removeAll { $0.id == groupID }
        lines.removeAll { $0.groupID == groupID }
        pending.removeAll { $0.groupID == groupID }
        persist()
    }

    func clearAll() {
        groups = []
        lines = []
        pending = []
        persist()
    }

    // MARK: 角色

    /// 加一个角色。返回新角色；位置满了就把人排进 `pending` 并返回 nil ——
    /// 这是排队不是拒绝，等有人退场会自动补上来。
    ///
    /// 同名且没退场的角色不会重复建：导演偶尔会把已经点过的名字再点一次。
    @discardableResult
    func addCast(groupID: String, name: String, persona: String) -> RPCast? {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, let index = groups.firstIndex(where: { $0.id == groupID }) else {
            return nil
        }
        if let existing = groups[index].casts.first(where: { $0.name == trimmedName && $0.status != .removed }) {
            return existing
        }
        let trimmedPersona = persona.trimmingCharacters(in: .whitespacesAndNewlines)
        guard groups[index].castCount < RPGroup.maxCasts else {
            let alreadyQueued = pending.contains { $0.groupID == groupID && $0.name == trimmedName }
            if !alreadyQueued {
                pending.append(RPPendingCast(groupID: groupID, name: trimmedName, persona: trimmedPersona))
                persist()
            }
            return nil
        }
        let cast = RPCast(name: trimmedName, persona: trimmedPersona)
        groups[index].casts.append(cast)
        persist()
        return cast
    }

    /// 移除角色（软删）。他的台词留着，时间线不会断；队列里的下一位自动补进名单。
    func removeCast(groupID: String, castID: String) {
        guard let groupIndex = groups.firstIndex(where: { $0.id == groupID }),
              let castIndex = groups[groupIndex].casts.firstIndex(where: { $0.id == castID }) else {
            return
        }
        groups[groupIndex].casts[castIndex].status = .removed
        promotePending(groupID: groupID)
        persist()
    }

    /// 暂停 / 继续。暂停的角色不参与下一拍，但还占着名单上的位置。
    func pause(groupID: String, castID: String, _ paused: Bool = true) {
        guard let groupIndex = groups.firstIndex(where: { $0.id == groupID }),
              let castIndex = groups[groupIndex].casts.firstIndex(where: { $0.id == castID }) else {
            return
        }
        guard groups[groupIndex].casts[castIndex].status != .removed else { return }
        let next: RPCastStatus = paused ? .paused : .idle
        guard groups[groupIndex].casts[castIndex].status != next else { return }
        groups[groupIndex].casts[castIndex].status = next
        persist()
    }

    func resume(groupID: String, castID: String) {
        pause(groupID: groupID, castID: castID, false)
    }

    /// 请求进行中的临时状态。落盘时保留，冷启动时统一归回 `idle`（那时不可能还有请求在跑）。
    func markActing(groupID: String, castID: String, acting: Bool) {
        guard let groupIndex = groups.firstIndex(where: { $0.id == groupID }),
              let castIndex = groups[groupIndex].casts.firstIndex(where: { $0.id == castID }) else {
            return
        }
        let current = groups[groupIndex].casts[castIndex].status
        let next: RPCastStatus?
        if acting, current == .idle {
            next = .acting
        } else if !acting, current == .acting {
            next = .idle
        } else {
            next = nil
        }
        guard let value = next else { return }
        groups[groupIndex].casts[castIndex].status = value
        persist()
    }

    /// 宿主编排器建好子对话之后，把会话 id 回填到角色上，界面才能跳到那条子对话。
    func setCastSession(groupID: String, castID: String, sessionID: String) {
        guard let groupIndex = groups.firstIndex(where: { $0.id == groupID }),
              let castIndex = groups[groupIndex].casts.firstIndex(where: { $0.id == castID }),
              groups[groupIndex].casts[castIndex].sessionID != sessionID else {
            return
        }
        groups[groupIndex].casts[castIndex].sessionID = sessionID
        persist()
    }

    // MARK: 台词

    /// 往汇流时间线里写一句。空文本、未知剧组都会被丢掉。
    /// `.cast` 的台词会顺带更新角色的「最近一句」，并把他从 `acting` 收回 `idle`。
    @discardableResult
    func appendLine(groupID: String,
                    author: RPLineAuthor,
                    castName: String? = nil,
                    text: String,
                    at: Date = Date()) -> RPLine? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, groups.contains(where: { $0.id == groupID }) else { return nil }
        let rawName = castName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let name = rawName.isEmpty ? nil : rawName
        let line = RPLine(groupID: groupID, author: author, castName: name, text: trimmed, at: at)
        lines.append(line)

        if author == .cast, let speaker = name,
           let groupIndex = groups.firstIndex(where: { $0.id == groupID }),
           let castIndex = groups[groupIndex].casts.firstIndex(where: { $0.name == speaker }) {
            groups[groupIndex].casts[castIndex].lastLine = trimmed
            if groups[groupIndex].casts[castIndex].status == .acting {
                groups[groupIndex].casts[castIndex].status = .idle
            }
        }
        persist()
        return line
    }

    // MARK: 队列

    /// 把队列里的角色补进名单，直到满员或队列空了。返回是否有变化。
    @discardableResult
    private func promotePending(groupID: String) -> Bool {
        guard let groupIndex = groups.firstIndex(where: { $0.id == groupID }) else { return false }
        var changed = false
        while groups[groupIndex].castCount < RPGroup.maxCasts,
              let queueIndex = pending.firstIndex(where: { $0.groupID == groupID }) {
            let item = pending.remove(at: queueIndex)
            groups[groupIndex].casts.append(RPCast(name: item.name, persona: item.persona))
            changed = true
        }
        return changed
    }

    // MARK: 落盘

    /// 落盘用的整体结构。只在编码时用；解码按字段单独抢救，坏一段不连累其它。
    private struct RPFile: Codable {
        var groups: [RPGroup]
        var lines: [RPLine]
        var pending: [RPPendingCast]
    }

    func reload() {
        load()
    }

    private func load() {
        saveError = nil
        guard FileManager.default.fileExists(atPath: storeURL.path) else { return }
        guard let data = try? Data(contentsOf: storeURL), !data.isEmpty else { return }

        let decoder = JSONDecoder()
        guard let object = (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any] else {
            backupStoreFile()
            return
        }
        var loaded = false
        if let raw = object["groups"],
           let piece = try? JSONSerialization.data(withJSONObject: raw),
           let decoded = try? decoder.decode([RPGroup].self, from: piece) {
            groups = decoded.sorted { $0.createdAt > $1.createdAt }
            loaded = true
        }
        if let raw = object["lines"],
           let piece = try? JSONSerialization.data(withJSONObject: raw),
           let decoded = try? decoder.decode([RPLine].self, from: piece) {
            lines = decoded
            loaded = true
        }
        if let raw = object["pending"],
           let piece = try? JSONSerialization.data(withJSONObject: raw),
           let decoded = try? decoder.decode([RPPendingCast].self, from: piece) {
            pending = decoded
            loaded = true
        }
        if !loaded {
            backupStoreFile()
            return
        }
        normalizeAfterLoad()
    }

    /// 冷启动之后不可能还有请求在跑；`acting` 一律归位，否则界面会一直转圈。
    /// 顺手清掉指向已删除剧组的孤儿行。
    private func normalizeAfterLoad() {
        var changed = false
        for groupIndex in groups.indices {
            for castIndex in groups[groupIndex].casts.indices where groups[groupIndex].casts[castIndex].status == .acting {
                groups[groupIndex].casts[castIndex].status = .idle
                changed = true
            }
        }
        let known = Set(groups.map { $0.id })
        let lineCount = lines.count
        lines.removeAll { !known.contains($0.groupID) }
        let pendingCount = pending.count
        pending.removeAll { !known.contains($0.groupID) }
        if changed || lineCount != lines.count || pendingCount != pending.count {
            persist()
        }
    }

    private func persist() {
        let file = RPFile(groups: groups, lines: lines, pending: pending)
        do {
            let data = try JSONEncoder().encode(file)
            try data.write(to: storeURL, options: .atomic)
            saveError = nil
        } catch {
            let reason = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            saveError = reason
        }
    }

    /// 解码失败的文件留一份，别让下一次 persist 直接覆盖掉用户的记录。
    private func backupStoreFile() {
        let backup = storeURL.deletingLastPathComponent().appendingPathComponent("roleplay.bak.json")
        try? FileManager.default.removeItem(at: backup)
        try? FileManager.default.moveItem(at: storeURL, to: backup)
    }
}

// MARK: - 协议失败

/// 编排层的失败，统一成给用户看的中文。
struct RPFailure: Error, LocalizedError {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var errorDescription: String? {
        return message
    }
}

// MARK: - 导演编排

/// 主对话 → 角色子对话的编排层。
///
/// 三个请求构造 + 两个解析都是纯函数，方便单独检查；真正发请求的入口是 `opening`（开局点名）
/// 和 `respond`（推进一拍）。两者都跑在主线程上下文里，靠 `await` 让出，不阻塞 UI。
///
/// 请求一律是非流式 Messages API：`stream:false`、`x-api-key`、`anthropic-version: 2023-06-01`。
enum RPDirector {
    /// 一次最多同时发几个角色请求。再多也不会更快，只会一起卡住。
    static let maxConcurrentCasts = 3

    // MARK: 请求构造

    /// 开局：让主对话（导演）点名，给出角色名单、开口顺序和开场旁白。
    ///
    /// 返回 nil 表示 `base` 不合法或请求体构造失败 —— 调用方应该先提示地址问题，
    /// 而不是拿一个假地址把用户的 key 发出去。
    static func planRequest(base: String,
                            apiKey: String,
                            model: String,
                            group: RPGroup,
                            userInput: String) -> URLRequest? {
        let system = """
        你是这场多人角色扮演的总控，只负责搭班底和开场，不扮演任何角色。
        根据用户的要求和世界设定，给出这一场需要的角色名单。
        只输出一个 JSON 对象，不要 Markdown 代码块，不要任何解释。格式：
        {"casts":[{"name":"角色名","persona":"身份、说话方式、此刻想要什么"}],"order":["先开口的名字"],"scene":"开场旁白"}
        要求：
        - casts 最多 \(RPGroup.maxCasts) 个，名字 2 到 6 个字，彼此不重名。
        - persona 一句话讲清身份和语气，不要写长篇小传。
        - order 只能从 casts 里选，1 到 3 个，按开口顺序排。
        - scene 是给用户看的开场旁白，一到两句话，不要写成角色台词。
        - 不要替用户说话，不要解释 JSON 之外的任何内容。
        """
        let world = group.world.trimmingCharacters(in: .whitespacesAndNewlines)
        let existing = group.casts.filter { $0.status != .removed }.map { $0.name }
        var user = ""
        if !world.isEmpty {
            user += "世界设定：\n" + world + "\n\n"
        }
        if !existing.isEmpty {
            user += "已经有的角色（不要重复）：" + existing.joined(separator: "、") + "\n\n"
        }
        user += "用户的要求：\n" + userInput
        return makeRequest(base: base,
                           apiKey: apiKey,
                           model: model,
                           system: system,
                           user: user,
                           maxTokens: 1500)
    }

    /// 单个角色的一句台词。只带最近的对白，不带导演的内部判断。
    static func castRequest(base: String,
                            apiKey: String,
                            model: String,
                            cast: RPCast,
                            world: String,
                            recentLines: [RPLine]) -> URLRequest? {
        let persona = cast.persona.isEmpty ? "没有写人设，按名字给一个可信的说话方式。" : cast.persona
        let stage = world.isEmpty ? "没有额外设定。" : world
        let system = """
        你只扮演「\(cast.name)」，不扮演别人，也不做旁白。
        人设：\(persona)
        世界：\(stage)
        规矩：
        - 只输出这个角色这一句台词本身，不要引号、不要前缀名字、不要解释。
        - 台词要短，一到三句，接得上最近一句。
        - 不要替用户说话，不要总结，不要提自己是 AI。
        """
        let transcript = recentLines.suffix(16).map { line -> String in
            switch line.author {
            case .director:
                return "总控：" + line.text
            case .user:
                return "用户：" + line.text
            case .cast:
                return (line.castName ?? "某人") + "：" + line.text
            }
        }.joined(separator: "\n")
        let user = """
        最近的对话：
        \(transcript.isEmpty ? "（这是第一句）" : transcript)

        现在轮到你（\(cast.name)）说话。只输出台词。
        """
        return makeRequest(base: base,
                           apiKey: apiKey,
                           model: model,
                           system: system,
                           user: user,
                           maxTokens: 400)
    }

    /// 推进一拍：导演决定这一拍谁说话、给什么旁白、要不要停下来问用户。
    static func turnRequest(base: String,
                            apiKey: String,
                            model: String,
                            group: RPGroup,
                            recentLines: [RPLine],
                            userInput: String) -> URLRequest? {
        let system = """
        你是这场多人角色扮演的总控，只排戏，不扮演角色。
        根据用户这句话和最近的对话，决定下一拍怎么走。只输出一个 JSON 对象，不要 Markdown 代码块，不要解释。格式：
        {"order":["接下来说话的角色名"],"scene":"旁白或裁决","ask":"要问用户的话"}
        要求：
        - order 只能从在场角色里选，0 到 3 个，按开口顺序排；不需要角色接话就给空数组。
        - scene 是给用户看的旁白或裁决，可以是一句话；没有就给空串。
        - ask 只在必须问用户时才写（比如让用户选一个走向、确认一个结果），否则给空串。
        - ask 非空时 order 给空数组，先等用户回答。
        """
        let castList = group.casts.filter { $0.status != .removed }.map { cast -> String in
            let state = cast.status == .paused ? "已暂停" : "在场"
            return cast.name + "（" + state + "）：" + cast.persona
        }.joined(separator: "\n")
        let transcript = recentLines.suffix(18).map { line -> String in
            switch line.author {
            case .director:
                return "总控：" + line.text
            case .user:
                return "用户：" + line.text
            case .cast:
                return (line.castName ?? "某人") + "：" + line.text
            }
        }.joined(separator: "\n")
        let world = group.world.trimmingCharacters(in: .whitespacesAndNewlines)
        let user = """
        世界设定：
        \(world.isEmpty ? "没有额外设定。" : world)

        在场角色：
        \(castList.isEmpty ? "（还没有角色）" : castList)

        最近的对话：
        \(transcript.isEmpty ? "（还没有人说话）" : transcript)

        用户刚说：
        \(userInput)
        """
        return makeRequest(base: base,
                           apiKey: apiKey,
                           model: model,
                           system: system,
                           user: user,
                           maxTokens: 700)
    }

    private static func makeRequest(base: String,
                                    apiKey: String,
                                    model: String,
                                    system: String,
                                    user: String,
                                    maxTokens: Int) -> URLRequest? {
        guard let url = MessagesAPI.endpoint(base: base) else { return nil }
        let payload: [String: Any] = [
            "model": model,
            "max_tokens": maxTokens,
            "stream": false,
            "thinking": ["type": "disabled"],
            "system": system,
            "messages": [["role": "user", "content": [["type": "text", "text": user]]]]
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload, options: []) else {
            return nil
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue("application/json", forHTTPHeaderField: "accept")
        request.setValue(apiKey.trimmingCharacters(in: .whitespacesAndNewlines), forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        return request
    }

    // MARK: 响应解析

    /// 解析开局 JSON。模型偶尔会包一层 Markdown 代码块或前后加解释，这里都按
    /// 「先剥围栏、再找最外层对象」处理。名字去重，最多 `RPGroup.maxCasts` 个。
    static func parsePlan(_ data: Data) -> (casts: [(String, String)], order: [String], scene: String) {
        let text = responseText(data)
        let cleaned = stripFences(text)
        guard let object = jsonObject(in: cleaned) else {
            return (casts: [], order: [], scene: clipped(text, limit: 400))
        }

        var casts: [(String, String)] = []
        var seen = Set<String>()
        if let rawCasts = object["casts"] as? [Any] {
            for item in rawCasts {
                guard casts.count < RPGroup.maxCasts else { break }
                let name: String?
                let persona: String
                if let dict = item as? [String: Any] {
                    name = stringValue(dict["name"]) ?? stringValue(dict["title"])
                    persona = stringValue(dict["persona"])
                        ?? stringValue(dict["desc"])
                        ?? stringValue(dict["description"])
                        ?? ""
                } else {
                    name = stringValue(item)
                    persona = ""
                }
                guard let finalName = name, !seen.contains(finalName) else { continue }
                seen.insert(finalName)
                casts.append((finalName, persona))
            }
        }

        var order: [String] = []
        if let rawOrder = object["order"] as? [Any] {
            for item in rawOrder {
                guard let name = stringValue(item), casts.contains(where: { $0.0 == name }) else { continue }
                guard !order.contains(name) else { continue }
                order.append(name)
            }
        }
        // 导演忘了写 order 时别让开场死掉：按名单前三个开口。
        if order.isEmpty {
            order = Array(casts.prefix(maxConcurrentCasts).map { $0.0 })
        }
        let scene = stringValue(object["scene"]) ?? ""
        return (casts: casts, order: order, scene: scene)
    }

    /// 解析一句台词。去掉模型可能带的代码围栏、外层引号和首尾空白。
    static func parseLine(_ data: Data) -> String {
        let raw = stripFences(responseText(data))
            .replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return "" }
        let lines = raw.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else { return "" }
        let joined = trimWrappingQuotes(lines.joined(separator: "\n"))
        return String(joined.prefix(800))
    }

    /// 解析推进 JSON。解析不出来时，把整段文字当旁白用：总比让这一拍凭空消失好。
    static func parseTurn(_ data: Data) -> (order: [String], scene: String, ask: String) {
        let text = responseText(data)
        let cleaned = stripFences(text)
        guard let object = jsonObject(in: cleaned) else {
            return (order: [], scene: clipped(text, limit: 400), ask: "")
        }
        var order: [String] = []
        if let rawOrder = object["order"] as? [Any] {
            for item in rawOrder {
                guard let name = stringValue(item), !order.contains(name) else { continue }
                order.append(name)
            }
        }
        let scene = stringValue(object["scene"]) ?? ""
        let ask = stringValue(object["ask"]) ?? ""
        return (order: order, scene: scene, ask: ask)
    }

    /// 从 Messages API 的非流式返回里取正文。
    private static func responseText(_ data: Data) -> String {
        guard let object = try? JSONSerialization.jsonObject(with: data, options: []),
              let root = object as? [String: Any] else { return "" }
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
        if let text = root["content"] as? String { return text }
        if let text = root["text"] as? String { return text }
        return ""
    }

    private static func stripFences(_ raw: String) -> String {
        return raw
            .replacingOccurrences(of: "```json", with: "")
            .replacingOccurrences(of: "```JSON", with: "")
            .replacingOccurrences(of: "```Json", with: "")
            .replacingOccurrences(of: "```", with: "")
    }

    /// 找最外层的 JSON 对象。模型经常在 JSON 前后各留一句解释，按第一个 `{` 到最后一个 `}` 截。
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

    private static func stringValue(_ value: Any?) -> String? {
        guard let text = value as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func trimWrappingQuotes(_ text: String) -> String {
        var result = text
        let pairs: [(Character, Character)] = [
            ("「", "」"),
            ("『", "』"),
            ("“", "”"),
            ("\"", "\"")
        ]
        for pair in pairs {
            guard result.first == pair.0, result.last == pair.1, result.count > 2 else { continue }
            result = String(result.dropFirst().dropLast())
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func clipped(_ text: String, limit: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit else { return trimmed }
        return String(trimmed.prefix(limit))
    }

    private static func snippet(_ raw: String) -> String {
        let single = raw.replacingOccurrences(of: "\n", with: " ")
        return String(single.prefix(240))
    }

    // MARK: 网络

    private static func fetch(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw RPFailure("服务器没有返回 HTTP 响应。")
        }
        guard http.statusCode == 200 else {
            let raw = String(data: data, encoding: .utf8) ?? ""
            throw RPFailure("HTTP \(http.statusCode)：" + snippet(raw))
        }
        return data
    }

    /// 把网络错误翻成一句能读的话。
    static func describe(_ error: Error) -> String {
        if let failure = error as? RPFailure {
            return failure.message
        }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorNotConnectedToInternet: return "没有网络连接。"
            case NSURLErrorTimedOut: return "请求超时了，模型可能还在写。再点一次试试。"
            case NSURLErrorCancelled: return "请求已取消。"
            case NSURLErrorSecureConnectionFailed: return "HTTPS 证书校验失败。"
            default: break
            }
        }
        return ns.localizedDescription
    }

    // MARK: 编排入口

    /// 一次角色请求的结果。用结构体而不是元组，任务组里跨线程带回来更清楚。
    private struct RPCastOutcome: Sendable {
        var castID: String
        var text: String
        var failure: String?
    }

    /// 开局：导演点名 → 建角色 → 按顺序让前几个角色各说一句。
    ///
    /// 返回 nil 表示成功；非 nil 是给用户看的一句提示（直接显示在导演台的状态行上）。
    @MainActor
    @discardableResult
    static func opening(store: RolePlayStore,
                        groupID: String,
                        userInput: String,
                        base: String,
                        apiKey: String,
                        model: String) async -> String? {
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return "还没填 API key，先去设置里填一个。"
        }
        guard let group = store.group(id: groupID) else {
            return "这个剧组已经不在了。"
        }
        let text = userInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            return "先写一句这一幕想要什么。"
        }
        // 和 respond 一样，导演的第一句也要进时间线，否则首句只出现在请求里、页面上看不到。
        store.appendLine(groupID: groupID, author: .user, text: text)
        guard let request = planRequest(base: base,
                                        apiKey: apiKey,
                                        model: model,
                                        group: group,
                                        userInput: text) else {
            return "接口地址不可用：" + base
        }

        let data: Data
        do {
            data = try await fetch(request)
        } catch {
            return describe(error)
        }
        let plan = parsePlan(data)
        if plan.casts.isEmpty {
            if !plan.scene.isEmpty {
                store.appendLine(groupID: groupID, author: .director, text: plan.scene)
            }
            return "总控没给出可用的角色名单，再点一次试试。"
        }

        var created: [String] = []
        for pair in plan.casts {
            if let cast = store.addCast(groupID: groupID, name: pair.0, persona: pair.1) {
                created.append(cast.name)
            }
        }
        if !plan.scene.isEmpty {
            store.appendLine(groupID: groupID, author: .director, text: plan.scene)
        }
        let order = plan.order.filter { created.contains($0) }
        let speaking = order.isEmpty ? Array(created.prefix(maxConcurrentCasts)) : order
        await speak(store: store,
                    groupID: groupID,
                    names: speaking,
                    base: base,
                    apiKey: apiKey,
                    model: model)
        return nil
    }

    /// 推进一拍：记下用户这句话 → 导演排戏 → 角色按批开口。
    /// 用户那句由这里写进时间线，调用方不要再补一遍。
    @MainActor
    @discardableResult
    static func respond(store: RolePlayStore,
                        groupID: String,
                        userInput: String,
                        base: String,
                        apiKey: String,
                        model: String) async -> String? {
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return "还没填 API key，先去设置里填一个。"
        }
        guard let group = store.group(id: groupID) else {
            return "这个剧组已经不在了。"
        }
        let text = userInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            return "先写一句要说的话。"
        }
        store.appendLine(groupID: groupID, author: .user, text: text)

        let latest = store.group(id: groupID) ?? group
        guard let request = turnRequest(base: base,
                                        apiKey: apiKey,
                                        model: model,
                                        group: latest,
                                        recentLines: store.recentLines(for: groupID, limit: 18),
                                        userInput: text) else {
            return "接口地址不可用：" + base
        }

        let data: Data
        do {
            data = try await fetch(request)
        } catch {
            return describe(error)
        }
        let turn = parseTurn(data)
        if !turn.scene.isEmpty {
            store.appendLine(groupID: groupID, author: .director, text: turn.scene)
        }
        if !turn.ask.isEmpty {
            store.appendLine(groupID: groupID, author: .director, text: "（问）" + turn.ask)
            return nil
        }
        let names = turn.order.filter { name in
            store.cast(groupID: groupID, name: name)?.status.isInPlay ?? false
        }
        if names.isEmpty {
            if turn.scene.isEmpty {
                return "总控没有给出下一步，再点一次试试。"
            }
            return nil
        }
        await speak(store: store,
                    groupID: groupID,
                    names: names,
                    base: base,
                    apiKey: apiKey,
                    model: model)
        return nil
    }

    /// 按批（每批最多 `maxConcurrentCasts` 个）把角色请求发出去，按名单顺序写回时间线。
    /// 并发只为缩短等待，写回必须按顺序 —— 否则同一拍里的几句台词会打架。
    @MainActor
    private static func speak(store: RolePlayStore,
                              groupID: String,
                              names: [String],
                              base: String,
                              apiKey: String,
                              model: String) async {
        guard !names.isEmpty else { return }
        var index = 0
        while index < names.count {
            let end = min(index + maxConcurrentCasts, names.count)
            let batch = Array(names[index..<end])
            index = end
            guard let group = store.group(id: groupID) else { return }
            let recent = store.recentLines(for: groupID, limit: 16)

            var jobs: [(castID: String, name: String, request: URLRequest)] = []
            for name in batch {
                guard let cast = group.casts.first(where: { $0.name == name && $0.status.isInPlay }) else { continue }
                guard let request = castRequest(base: base,
                                                apiKey: apiKey,
                                                model: model,
                                                cast: cast,
                                                world: group.world,
                                                recentLines: recent) else {
                    continue
                }
                jobs.append((castID: cast.id, name: cast.name, request: request))
                store.markActing(groupID: groupID, castID: cast.id, acting: true)
            }
            guard !jobs.isEmpty else { continue }

            let outcomes = await withTaskGroup(of: RPCastOutcome.self,
                                               returning: [RPCastOutcome].self) { taskGroup in
                for job in jobs {
                    taskGroup.addTask {
                        do {
                            let data = try await fetch(job.request)
                            return RPCastOutcome(castID: job.castID, text: parseLine(data), failure: nil)
                        } catch {
                            return RPCastOutcome(castID: job.castID, text: "", failure: describe(error))
                        }
                    }
                }
                var collected: [RPCastOutcome] = []
                for await outcome in taskGroup {
                    collected.append(outcome)
                }
                return collected
            }

            var result: [String: RPCastOutcome] = [:]
            for outcome in outcomes {
                result[outcome.castID] = outcome
            }
            for job in jobs {
                store.markActing(groupID: groupID, castID: job.castID, acting: false)
                guard let outcome = result[job.castID] else { continue }
                if let failure = outcome.failure, !failure.isEmpty {
                    store.appendLine(groupID: groupID,
                                     author: .director,
                                     text: job.name + " 这句没接上：" + failure)
                    continue
                }
                let line = outcome.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !line.isEmpty {
                    store.appendLine(groupID: groupID,
                                     author: .cast,
                                     castName: job.name,
                                     text: line)
                }
            }
        }
    }

    /// 新建子智能体后让它立刻说第一句。复用 `speak` 的请求与写回路径，
    /// 失败也会以总控旁白的形式留在时间线上，不会静默。
    @MainActor
    static func introduce(store: RolePlayStore,
                          groupID: String,
                          castID: String,
                          base: String,
                          apiKey: String,
                          model: String) async {
        guard let cast = store.cast(groupID: groupID, castID: castID) else { return }
        await speak(store: store,
                    groupID: groupID,
                    names: [cast.name],
                    base: base,
                    apiKey: apiKey,
                    model: model)
    }
}
