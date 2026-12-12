import Foundation
import Security

/// 配置是从哪一级拿到的。声明顺序就是回退顺序：钥匙串 → App Group → 内置默认。
enum WatchConfigSource: String, Codable {
    case keychain
    case appgroup
    case builtin

    /// 诊断页上直接显示的名字。
    var label: String {
        switch self {
        case .keychain: return "钥匙串"
        case .appgroup: return "App Group"
        case .builtin: return "内置默认"
        }
    }
}

/// 主 App 与屏幕广播扩展共用的配置。
///
/// 从控制中心启动广播时主 App 不在前台（会被系统挂起），所以配置不能只靠 App 内的
/// loopback 服务。两个进程按三级回退读同一份设置：
///
/// 1. 钥匙串：`kSecClassGenericPassword`，service `com.dsh.qc.watch`，account `config`，
///    不设 `kSecAttrAccessGroup`（走两个 bundle 各自的默认组，重签时不用多注入 entitlement）；
/// 2. App Group 容器里的 `watch-config.json`，以及共享 UserDefaults；
/// 3. 扩展内置默认：base URL / model 与默认配置一致，不带头 key，`enabled` 视为 true
///    —— 读不到配置不等于用户关掉了识别，只有显式读到 `enabled=false` 才停。
///
/// 扩展会把这次用的是哪一级、每一级为什么没读成，写回钥匙串 account `diagnostics`
/// （App Group 里再镜像一份），主 App 的诊断页读 `diagnostics` 就能直接摊开。
enum WatchShared {
    /// 必须与两个 target 的 entitlement、以及用户重签时填的 App Group 完全一致。
    static let suiteName = "group.com.dsh.qc"
    static let configKey = "watch.config"
    static let lastResultKey = "watch.lastResult"
    static let lastResultAtKey = "watch.lastResultAt"
    static let extensionBundleID = "com.dsh.qc.broadcast"

    /// 主 App 把配置挂在 loopback 上，扩展缺 API key 时还能问一次，绕开 entitlement。
    static let loopbackPort: UInt16 = 56290

    /// 配置通道的钥匙串 service（与 App 存 API key 用的 `com.dsh.ipad` 分开）。
    static let keychainService = "com.dsh.qc.watch"
    /// 配置本体。
    static let keychainConfigAccount = "config"
    /// 扩展写回、主 App 读出的「配置来源」诊断。
    static let keychainDiagnosticsAccount = "diagnostics"
    /// App Group 里镜像的同一份诊断：钥匙串读不到时主 App 还能看到。
    static let channelDiagnosticsKey = "watch.channelDiagnostics"

    static var defaults: UserDefaults { UserDefaults(suiteName: suiteName) ?? .standard }

    struct Config: Codable {
        /// 主 App 保存时把 App 里的 API key 复制一份进来：配置本身也进钥匙串，App Group 是第二级。
        var apiKey = ""
        var baseURL = "https://api.deepseek.com/anthropic"
        var model = "deepseek-flash"
        /// off / low / high / max，默认关掉推理（截屏识别不需要思考）。
        var effort = "off"
        var prompt = "看这张屏幕截图，用一句中文说清楚：屏幕上现在最值得注意的内容是什么？"
        /// 1~5 秒一帧。
        var intervalSeconds = 3.0
        var enabled = false
        var notify = true
    }

    /// 读不到任何共享配置时用的内置默认。
    ///
    /// `enabled` 必须是 true：配置读不到只是通道断了，不代表用户关掉了识别。
    static var builtinConfig: Config {
        var config = Config()
        config.enabled = true
        return config
    }

    /// 主 App 编辑页用的副本：只看 App Group（没保存过就是全新的默认值）。
    /// 运行时要的是三级回退，用 `resolveConfig()`。
    static func load() -> Config {
        guard let data = defaults.data(forKey: configKey),
              let config = try? JSONDecoder().decode(Config.self, from: data) else {
            return Config()
        }
        return config
    }

    /// 主 App 保存配置：钥匙串、App Group（偏好项 + 文件）一起写；内存那一份由调用方更新
    /// （画界面用的 `@State` 和 loopback 服务里的 payload）。
    ///
    /// - Returns: 钥匙串和共享文件是否都写成功。任一路失败都还能靠另一路读到，返回值只进诊断。
    @discardableResult
    static func save(_ config: Config) -> Bool {
        let keychainOK = WatchKeychain.saveConfig(config)
        guard let data = try? JSONEncoder().encode(config) else { return keychainOK }
        defaults.set(data, forKey: configKey)
        // 同一个配置再写一份普通文件：跨进程的 UserDefaults 偶尔不可靠（重签后 App Group
        // 只给了一边时，写进偏好项的其实还落在各自的本地区，扩展读到的永远是空的）。
        // 文件走容器路径，成不成一眼能看出来，扩展优先读它。
        let fileOK = saveToFile(config)
        return keychainOK && fileOK
    }

    /// 共享容器里的配置文件（比 UserDefaults 更直白的跨进程通道）。
    static var configFileURL: URL? {
        containerURL?.appendingPathComponent("watch-config.json")
    }

    @discardableResult
    static func saveToFile(_ config: Config) -> Bool {
        guard let url = configFileURL,
              let data = try? JSONEncoder().encode(config) else { return false }
        do {
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// 读 App Group 里那份配置：文件优先，偏好项兜底。
    ///
    /// - Returns: config 读到的配置，没有或解不出来时是 nil；
    ///   source 取 `file` / `defaults` / `none`；detail 是人类可读的一句说明（含路径、字节数、解码错误）。
    static func loadAppGroupConfig() -> (config: Config?, source: String, detail: String) {
        let filePath = configFileURL?.path ?? "nil"
        var fileNote = "共享容器里没有配置文件（路径=\(filePath)）"
        if let url = configFileURL, let data = try? Data(contentsOf: url) {
            do {
                let config = try JSONDecoder().decode(Config.self, from: data)
                return (config, "file", "配置文件=\(filePath)（\(data.count) 字节，enabled=\(config.enabled)）")
            } catch {
                // 文件在但读不动：继续试偏好项，并把错误带出去。
                fileNote = "配置文件解码失败（\(error.localizedDescription)，路径=\(filePath)）"
            }
        }
        guard let data = defaults.data(forKey: configKey),
              let config = try? JSONDecoder().decode(Config.self, from: data) else {
            return (nil, "none", "\(fileNote)；偏好项也没有数据")
        }
        return (config, "defaults", "\(fileNote)；改用偏好项（enabled=\(config.enabled)）")
    }

    /// 读配置并说明来源，便于把「到底是哪一步断了」直接摆给用户看。
    ///
    /// - Returns: config 实际配置（App Group 里没有时是默认值，`enabled=false`）；
    ///   source 取值为 `file` / `defaults` / `none`；detail 是人类可读的一句说明。
    static func loadConfigDetailed() -> (config: Config, source: String, detail: String) {
        let readback = loadAppGroupConfig()
        if let config = readback.config { return (config, readback.source, readback.detail) }
        return (Config(), "none", readback.detail)
    }

    // MARK: - 三级回退（配置通道）

    /// 一次配置解析的结果：拿到的配置、它是从哪一级来的、每一级为什么没成。
    struct Resolution {
        var config: Config
        var source: WatchConfigSource
        var detail: String
        var keychainError: String = ""
        var appGroupError: String = ""
    }

    /// 按钥匙串 → App Group → 内置默认 的顺序取配置。
    ///
    /// 全程只读本地存储、不发网络请求，主 App 被挂起也照样能返回（旧实现是在这里重试
    /// loopback 12 次，App 不在前台时把广播启动拖住十几秒，最后报「第 12 次请求没拿到配置」）。
    static func resolveConfig() -> Resolution {
        let fromKeychain = WatchKeychain.loadConfig()
        if let config = fromKeychain.config {
            let keyNote = config.apiKey.isEmpty ? "为空" : "已读到"
            return Resolution(config: config, source: .keychain,
                              detail: "钥匙串 service=\(keychainService) account=\(keychainConfigAccount)（enabled=\(config.enabled)，apiKey \(keyNote)）")
        }
        let fromGroup = loadAppGroupConfig()
        if let config = fromGroup.config {
            return Resolution(config: config, source: .appgroup, detail: fromGroup.detail,
                              keychainError: fromKeychain.detail, appGroupError: "")
        }
        let builtin = builtinConfig
        return Resolution(config: builtin, source: .builtin,
                          detail: "回退到内置默认（baseURL=\(builtin.baseURL)，model=\(builtin.model)，apiKey 为空，enabled 视为 true）",
                          keychainError: fromKeychain.detail, appGroupError: fromGroup.detail)
    }

    /// 扩展写回、主 App 读出的「配置通道」诊断。
    struct ChannelDiagnostics: Codable {
        var source: WatchConfigSource = .builtin
        var detail = ""
        /// 写入时间的 Unix 秒。
        var at: Double = 0
        /// 钥匙串那一级为什么没成。
        var keychainError = ""
        /// App Group 那一级为什么没成。
        var appGroupError = ""
        /// 最终用的配置里 enabled 是什么。
        var enabled = false
    }

    /// 把这次解析的结果写回共享存储。
    ///
    /// 钥匙串 account `diagnostics` 是主通道（不依赖 App Group）；App Group 里再镜像一份，
    /// 钥匙串两个进程默认组不同读不到时，主 App 还能从共享容器里看到。
    ///
    /// - Returns: 这次写下去的记录，方便调用方直接拿来源名发通知。
    @discardableResult
    static func recordChannelDiagnostics(_ resolution: Resolution) -> ChannelDiagnostics {
        let record = ChannelDiagnostics(source: resolution.source,
                                        detail: resolution.detail,
                                        at: Date().timeIntervalSince1970,
                                        keychainError: resolution.keychainError,
                                        appGroupError: resolution.appGroupError,
                                        enabled: resolution.config.enabled)
        if let data = try? JSONEncoder().encode(record) {
            WatchKeychain.save(data, account: keychainDiagnosticsAccount)
            if groupAvailable { defaults.set(data, forKey: channelDiagnosticsKey) }
        }
        return record
    }

    /// 主 App 读扩展写回的配置来源诊断：钥匙串和 App Group 镜像都看一遍，取写入较新的那份。
    static func readChannelDiagnostics() -> ChannelDiagnostics? {
        var candidates: [ChannelDiagnostics] = []
        if let data = WatchKeychain.load(account: keychainDiagnosticsAccount).data,
           let record = try? JSONDecoder().decode(ChannelDiagnostics.self, from: data) {
            candidates.append(record)
        }
        if let data = defaults.data(forKey: channelDiagnosticsKey),
           let record = try? JSONDecoder().decode(ChannelDiagnostics.self, from: data) {
            candidates.append(record)
        }
        return candidates.max { $0.at < $1.at }
    }

    /// 诊断页直接用的一段话：这次广播的配置从哪一级来、每一级为什么没读成。
    static var diagnostics: String {
        guard let record = readChannelDiagnostics() else {
            return "没读到扩展写回的配置来源（钥匙串和 App Group 都没有记录：要么还没从广播控制条启动过，要么这次启动没写进共享存储）"
        }
        var parts = ["来源：\(record.source.label)"]
        if record.at > 0 {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "zh_CN")
            formatter.dateFormat = "HH:mm:ss"
            parts.append("写回于 \(formatter.string(from: Date(timeIntervalSince1970: record.at)))")
        }
        parts.append(record.enabled ? "enabled=true" : "enabled=false")
        if !record.keychainError.isEmpty { parts.append("钥匙串：\(record.keychainError)") }
        if !record.appGroupError.isEmpty { parts.append("App Group：\(record.appGroupError)") }
        if !record.detail.isEmpty { parts.append(record.detail) }
        return parts.joined(separator: " · ")
    }

    static func recordResult(_ text: String) {
        defaults.set(text, forKey: lastResultKey)
        defaults.set(Date().timeIntervalSince1970, forKey: lastResultAtKey)
    }

    static func lastResult() -> (text: String, at: Date?)? {
        guard let text = defaults.string(forKey: lastResultKey) else { return nil }
        let stamp = defaults.double(forKey: lastResultAtKey)
        return (text, stamp > 0 ? Date(timeIntervalSince1970: stamp) : nil)
    }

    static let diagKey = "watch.diag"

    /// 扩展的运行状态：主 App 读它来判断到底卡在哪一步（没起来 / 读不到配置 / 请求失败）。
    struct Diag: Codable {
        /// 扩展最近一次写入心跳的 Unix 秒。
        var heartbeat: Double = 0
        /// 收到的视频帧数。
        var frames: Int = 0
        /// 真正发出去识别的次数。
        var sent: Int = 0
        /// 扩展自己判断的 App Group 可用性。
        var groupOK = false
        /// 读到的配置里 enabled 是否为 true。
        var configEnabled = false
        var lastError = ""
    }

    /// App Group 是否可用。重签时没给两个 target 都加 entitlements，这里就是 false。
    static var groupAvailable: Bool { UserDefaults(suiteName: suiteName) != nil }

    /// 主 App 与扩展各自跑一遍：往共享域写一个时间戳再读回来。
    /// 返回 "ok" 表示这个进程确实能读写共享容器；"no-suite" 表示连 suite 都拿不到；
    /// "mismatch" 表示写进去读不回来（重签时 group 只给了一边，两个进程各写各的）。
    static func groupProbe() -> String {
        let key = "watch.probe"
        guard UserDefaults(suiteName: suiteName) != nil else { return "no-suite" }
        let stamp = String(Date().timeIntervalSince1970)
        defaults.set(stamp, forKey: key)
        let back = defaults.string(forKey: key) ?? "nil"
        return back == stamp ? "ok" : "mismatch"
    }

    /// 当前进程看到的 App Group 容器路径；"nil" 说明这个进程没有 App Group 权限。
    static var containerPath: String { containerURL?.path ?? "nil" }

    /// 给用户看的容器诊断摘要（App 与扩展都用它，方便对照）。
    static func containerDiagnostics() -> String {
        "路径=\(containerPath)；自检=\(groupProbe())"
    }

    static func readDiag() -> Diag {
        guard let data = defaults.data(forKey: diagKey),
              let diag = try? JSONDecoder().decode(Diag.self, from: data) else {
            return Diag()
        }
        return diag
    }

    static func updateDiag(_ mutate: (inout Diag) -> Void) {
        var diag = readDiag()
        mutate(&diag)
        diag.heartbeat = Date().timeIntervalSince1970
        if let data = try? JSONEncoder().encode(diag) {
            defaults.set(data, forKey: diagKey)
        }
    }

    static func clearDiag() {
        defaults.removeObject(forKey: diagKey)
    }

    // MARK: - 帧通道（扩展 → 主 App）

    /// App Group 容器的真实路径；没生效时是 nil。
    static var containerURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: suiteName)
    }

    private static var framesDirectory: URL? {
        guard let base = containerURL else { return nil }
        let dir = base.appendingPathComponent("frames", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    /// 扩展把一帧 JPEG 落进共享容器，并写一个时间戳；主 App 靠时间戳判断是不是新帧。
    @discardableResult
    static func writeFrame(_ jpeg: Data) -> Bool {
        guard let dir = framesDirectory else { return false }
        let stamp = Date().timeIntervalSince1970
        let image = dir.appendingPathComponent("latest.jpg")
        let meta = dir.appendingPathComponent("latest.stamp")
        do {
            try jpeg.write(to: image, options: .atomic)
            try Data(String(stamp).utf8).write(to: meta, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// 主 App 取最新一帧；时间戳不大于 `after` 就返回 nil（没有新帧）。
    static func takeFrame(after lastStamp: Double) -> (jpeg: Data, stamp: Double)? {
        guard let dir = framesDirectory else { return nil }
        let meta = dir.appendingPathComponent("latest.stamp")
        let image = dir.appendingPathComponent("latest.jpg")
        guard let metaData = try? Data(contentsOf: meta),
              let text = String(data: metaData, encoding: .utf8),
              let stamp = Double(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              stamp > lastStamp,
              let jpeg = try? Data(contentsOf: image) else { return nil }
        return (jpeg, stamp)
    }

    /// 停止时清掉残留帧，避免下次启动把旧画面当新帧发出去。
    static func clearFrames() {
        guard let dir = framesDirectory else { return }
        for name in ["latest.jpg", "latest.stamp"] {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        }
    }
}

/// 配置通道的钥匙串读写。
///
/// 不设 `kSecAttrAccessGroup`，走系统按 bundle id 给的默认组：重签时不用额外注入
/// `keychain-access-groups`。代价是两个 bundle 的默认组不同，跨进程不一定读得到 ——
/// 读不到由三级回退接住，OSStatus 会原样写进诊断，便于确认是哪一种失败。
enum WatchKeychain {
    private static func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: WatchShared.keychainService,
            kSecAttrAccount as String: account,
        ]
    }

    /// 读一项。
    ///
    /// - Returns: data 读到就是数据，没读到是 nil；detail 说明 OSStatus（-25300 是这一项不存在）。
    static func load(account: String) -> (data: Data?, detail: String) {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess else {
            let name = status == errSecItemNotFound ? " itemNotFound" : ""
            return (nil, "OSStatus=\(status)\(name)")
        }
        guard let data = item as? Data else {
            return (nil, "OSStatus=0 但返回的不是 Data")
        }
        return (data, "ok（\(data.count) 字节）")
    }

    @discardableResult
    static func save(_ data: Data, account: String) -> Bool {
        SecItemDelete(baseQuery(account: account) as CFDictionary)
        var add = baseQuery(account: account)
        add[kSecValueData as String] = data
        // 广播常常在锁屏/切后台时被拉起，AfterFirstUnlock 是扩展还能读到的档位。
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    static func remove(account: String) {
        SecItemDelete(baseQuery(account: account) as CFDictionary)
    }

    /// 读配置那一项再解码。
    static func loadConfig() -> (config: WatchShared.Config?, detail: String) {
        let read = load(account: WatchShared.keychainConfigAccount)
        guard let data = read.data else { return (nil, read.detail) }
        do {
            return (try JSONDecoder().decode(WatchShared.Config.self, from: data), "ok")
        } catch {
            return (nil, "钥匙串里的配置解不出来（\(error.localizedDescription)，\(data.count) 字节）")
        }
    }

    @discardableResult
    static func saveConfig(_ config: WatchShared.Config) -> Bool {
        guard let data = try? JSONEncoder().encode(config) else { return false }
        return save(data, account: WatchShared.keychainConfigAccount)
    }
}

/// 截帧识别用的最小 Messages API 客户端（扩展现程里跑，不依赖主 App 的 MessagesAPI）。
enum WatchVision {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func endpoint(base: String) -> URL? {
        var trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        if !trimmed.hasPrefix("http://") && !trimmed.hasPrefix("https://") { trimmed = "https://" + trimmed }
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        if trimmed.hasSuffix("/v1") { trimmed += "/messages" } else { trimmed += "/v1/messages" }
        return URL(string: trimmed)
    }

    static func requestBody(jpegBase64: String, config: WatchShared.Config) -> Data? {
        var body: [String: Any] = [
            "model": config.model,
            "max_tokens": 512,
            "messages": [
                [
                    "role": "user",
                    "content": [
                        ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": jpegBase64]],
                        ["type": "text", "text": config.prompt]
                    ]
                ]
            ]
        ]
        if config.effort == "off" {
            body["thinking"] = ["type": "disabled"]
        } else {
            body["thinking"] = ["type": "enabled"]
            body["output_config"] = ["effort": config.effort]
        }
        return try? JSONSerialization.data(withJSONObject: body)
    }

    static func ask(jpegBase64: String, config: WatchShared.Config) async throws -> String {
        guard !config.apiKey.isEmpty else { throw Failure(message: "还没填 API key（在主 App 设置里填一次）") }
        guard let url = endpoint(base: config.baseURL) else { throw Failure(message: "接口地址不对：\(config.baseURL)") }
        guard let body = requestBody(jpegBase64: jpegBase64, config: config) else { throw Failure(message: "请求体组装失败") }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(config.apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.httpBody = body

        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            let text = String(data: data, encoding: .utf8) ?? ""
            throw Failure(message: "DeepSeek 返回 HTTP \(http.statusCode)：\(text.prefix(200))")
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let blocks = root["content"] as? [[String: Any]] else {
            throw Failure(message: "返回内容解析失败")
        }
        var parts: [String] = []
        for block in blocks {
            if let type = block["type"] as? String, type == "text", let text = block["text"] as? String {
                parts.append(text)
            }
        }
        let joined = parts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if joined.isEmpty { throw Failure(message: "模型没有返回文字") }
        return joined
    }
}
