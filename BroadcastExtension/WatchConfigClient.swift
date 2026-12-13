import Foundation

/// 扩展侧对主 App loopback 服务的一次性探针。
///
/// 配置本身走 `WatchShared.resolveConfig()` 的三级回退（钥匙串 → App Group → 内置默认），
/// 主 App 被挂起也照样能读到。这里只在本地配置拿不到 API key 时补一次：主 App 在前台时
/// loopback 上挂着最新的一份配置，能顺手把 key 填上。
///
/// 旧实现是 12 次重试 × 1.5 秒超时，App 不在前台时把广播启动拖住十几秒、最后报
/// 「第 12 次请求 127.0.0.1:56290/config 没拿到配置」—— 那句报错就是它。现在只试一次，
/// 拿不到就交给内置默认，不再阻塞启动。
enum WatchConfigClient {
    /// 主 App 不在前台时 loopback 不会有响应，所以总预算压在一秒出头。
    static func fetchOnce(timeout: TimeInterval = 1.0) -> WatchShared.Config? {
        guard let url = URL(string: "http://127.0.0.1:\(WatchShared.loopbackPort)/config") else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData

        let box = ResponseBox()
        let semaphore = DispatchSemaphore(value: 0)
        let task = URLSession.shared.dataTask(with: request) { data, response, error in
            defer { semaphore.signal() }
            guard error == nil,
                  let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let data else { return }
            box.data = data
        }
        task.resume()
        if semaphore.wait(timeout: .now() + timeout + 0.3) == .timedOut {
            task.cancel()
            return nil
        }
        guard let data = box.data else { return nil }
        return try? JSONDecoder().decode(WatchShared.Config.self, from: data)
    }

    private final class ResponseBox: @unchecked Sendable {
        var data: Data?
    }
}
