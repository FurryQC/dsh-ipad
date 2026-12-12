import Foundation
import Network

/// 主 App 侧的 loopback 配置服务 —— 前台时的补充通道。
///
/// 配置的主通道已经改成 Keychain → App Group → 扩展内置默认三级回退（见 `WatchShared`），
/// 从控制中心启动、主 App 被挂起时不再依赖这条服务。它还留着的原因是：扩展本地配置
/// 缺 API key 时，可以在主 App 恰好在前台的情况下到这里补一次（只是一次性探针，
/// 见 `WatchConfigClient.fetchOnce`），不用等用户回 App 重开。
/// 只绑定 loopback，不监听外部地址，也不需要本地网络权限。
final class WatchConfigServer {

    static let shared = WatchConfigServer()

    /// 只处理 GET /config（返回配置 JSON）和 GET /ping（探活）。
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "com.dsh.qc.watch.config")
    private var payload: Data?

    private init() {}

    /// 用最新配置启动（已在跑就只换内容，避免端口重开）。
    func serve(_ config: WatchShared.Config) {
        guard let data = try? JSONEncoder().encode(config) else { return }
        queue.async { [weak self] in
            guard let self else { return }
            self.payload = data
            if self.listener != nil { return }
            do {
                let params = NWParameters.tcp
                params.allowLocalEndpointReuse = true
                params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback),
                                                                  port: NWEndpoint.Port(rawValue: WatchShared.loopbackPort)!)
                let listener = try NWListener(using: params)
                listener.newConnectionHandler = { [weak self] connection in
                    self?.handle(connection)
                }
                listener.start(queue: self.queue)
                self.listener = listener
            } catch {
                // 端口被占时静默失败：扩展取不到配置会自己报「拿不到配置」，用户能看到原因。
                self.listener = nil
            }
        }
    }

    /// 用三级回退解析出来的当前配置启动服务：保存配置后、回到前台时各调一次都安全
    /// （已经在跑就只换内容，不重开端口）。
    ///
    /// - Returns: 这次解析到的配置，调用方可以直接拿去做别的（画界面、写诊断）。
    @discardableResult
    func serveSaved() -> WatchShared.Config {
        let resolution = WatchShared.resolveConfig()
        serve(resolution.config)
        return resolution.config
    }

    /// 服务当前是否在监听（诊断页用）。只在主线程读，别在本对象的 queue 上调。
    var isServing: Bool {
        queue.sync { listener != nil }
    }

    func stop() {
        queue.async { [weak self] in
            self?.listener?.cancel()
            self?.listener = nil
            self?.payload = nil
        }
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, isComplete, error in
            guard let self else { connection.cancel(); return }
            if let error {
                _ = error
                connection.cancel()
                return
            }
            let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let isConfig = request.hasPrefix("GET /config")
            let isPing = request.hasPrefix("GET /ping")
            let body: Data
            let status: String
            if isConfig, let payload = self.payload {
                body = payload
                status = "HTTP/1.1 200 OK"
            } else if isPing {
                body = Data("ok".utf8)
                status = "HTTP/1.1 200 OK"
            } else {
                body = Data("no config".utf8)
                status = "HTTP/1.1 404 Not Found"
            }
            var head = status + "\r\n"
            head += "Content-Type: application/json\r\n"
            head += "Content-Length: \(body.count)\r\n"
            head += "Connection: close\r\n\r\n"
            var response = Data(head.utf8)
            response.append(body)
            connection.send(content: response, completion: .contentProcessed { _ in
                connection.cancel()
            })
            _ = isComplete
        }
    }
}
