import CoreImage
import ReplayKit
import UIKit
import UserNotifications

/// 屏幕广播扩展。
///
/// 配置走 `WatchShared.resolveConfig()` 的三级回退：钥匙串 → App Group → 内置默认。
/// 前两级都在本地，主 App 被系统挂起也照样读得到，所以从控制中心启动不再依赖 App 在前台；
/// 内置默认的 `enabled` 视为 true，只有显式读到 `enabled=false` 才停。
/// 每一级为什么没读成会写回共享存储，主 App 的「屏幕识别」诊断页直接显示。
///
/// 采样和识别还是老样子：自己按间隔截帧、直接调 DeepSeek（flash + 推理关）、自己发系统通知。
/// 现在多一步：每帧 JPEG 和识别结果同时写进共享容器，主 App 的轮询循环取的就是同一批文件，
/// 不再只有通知一条路。
final class SampleHandler: RPBroadcastSampleHandler {
    private let ciContext = CIContext(options: nil)
    private var config: WatchShared.Config?
    private var lastFrameAt = Date.distantPast
    private var frameCount = 0
    private var sentCount = 0
    private var inFlight = false
    private var announcedFirstFrame = false

    /// `inFlight`、计数和 `lastFrameAt` 会被 ReplayKit 回调线程与识别的 Task 同时读写，
    /// 统一收敛到这一条串行队列里。队列里只做内存状态读写，不等网络、不碰文件。
    private let stateQueue = DispatchQueue(label: "com.dsh.qc.broadcast.state")

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        // 先把「能不能发通知」当硬门槛：识别结果只能靠通知送到用户眼前，
        // 没授权就等于白跑；这里用系统错误框把原因直接摆到脸上。
        if !Self.notificationAuthorized() {
            finishBroadcastWithError(Self.watchError(
                "扩展跑起来了，但 DSH 的通知权限没开 —— 识别结果没地方显示，所以先停下。\n\n请到：设置 → 通知 → DSH → 打开「允许通知」（横幅也打开）。\n然后在 App 的「屏幕识别」页点一次「检查权限」，确认变成「已允许」再重新开始广播。"
            ))
            return
        }

        var resolution = WatchShared.resolveConfig()
        // 本地配置里没有 key（内置默认本来就不带）：主 App 若在前台，loopback 还能补一次。
        // 只补 key、只试一次 —— App 在后台时这里最多等一秒，不会再出现旧实现那种
        // 「第 12 次请求 127.0.0.1:56290/config 没拿到配置」的十几秒卡顿。
        if resolution.config.apiKey.isEmpty,
           let remote = WatchConfigClient.fetchOnce(),
           !remote.apiKey.isEmpty {
            resolution.config.apiKey = remote.apiKey
            resolution.detail += "；apiKey 由主 App 的 loopback 服务补上"
        }
        let record = WatchShared.recordChannelDiagnostics(resolution)
        let sourceText = record.source.label
        config = resolution.config

        diag { d in
            d.groupOK = WatchShared.groupAvailable
            d.configEnabled = resolution.config.enabled
            d.frames = 0
            d.sent = 0
            d.lastError = resolution.config.enabled
                ? (resolution.config.apiKey.isEmpty ? "没读到 API key（配置来源：\(sourceText)）" : "")
                : "配置里 enabled=false，扩展按配置停下"
        }

        guard resolution.config.enabled else {
            finishBroadcastWithError(Self.watchError(
                "配置里的「启用截帧识别」是关的（配置来源：\(sourceText)），这次广播不识别。\n请回到 App 的「屏幕识别」页把开关打开、点一次「保存设置」，再重新开始广播。"
            ))
            return
        }

        // P0-C：没有 key 就明确失败，绝不空跑 —— 否则用户看着红条以为在识别。
        guard !resolution.config.apiKey.isEmpty else {
            let message = "没有 API key：请在 DSH App 的「屏幕识别」页保存配置后再开始"
            diag { d in
                d.lastError = "\(message)（配置来源：\(sourceText)）"
            }
            finishBroadcastWithError(NSError(
                domain: "com.dsh.qc.watch",
                code: 401,
                userInfo: [NSLocalizedDescriptionKey: message]
            ))
            return
        }

        Self.notifyNow("DSH 屏幕识别 · 已连上配置",
                       "配置来源：\(sourceText)（每 \(Int(resolution.config.intervalSeconds)) 秒一帧，模型 \(resolution.config.model)）。开始识别。")
    }

    override func broadcastFinished() {
        let counts = currentCounts()
        diag { d in
            d.frames = counts.frames
            d.sent = counts.sent
        }
        Self.notifyNow("DSH 屏幕识别 · 已停止", "收到 \(counts.frames) 帧画面，发出 \(counts.sent) 次识别。")
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard sampleBufferType == .video, let config else { return }

        let now = Date()
        let interval = max(1.0, min(5.0, config.intervalSeconds))
        var shouldCapture = false
        var firstFrame = false
        stateQueue.sync {
            frameCount += 1
            if frameCount == 1 && !announcedFirstFrame {
                announcedFirstFrame = true
                firstFrame = true
            }
            if now.timeIntervalSince(lastFrameAt) >= interval {
                lastFrameAt = now
                shouldCapture = true
            }
        }
        if firstFrame {
            Self.notifyNow("DSH 屏幕识别 · 收到画面", "第一帧已到，开始按间隔识别。")
        }
        guard shouldCapture else { return }
        guard let jpeg = Self.makeJPEG(from: sampleBuffer, context: ciContext) else {
            recordError("截帧失败：这一帧没能编码成 JPEG")
            return
        }

        // P0-A：先落盘共享帧，App 侧轮询取到的就是扩展正在识别的同一帧。
        // 写失败必须进诊断，不能静默；回退到本进程 Documents 时 detail 里会写明。
        let write = WatchShared.writeFrameDetailed(jpeg)
        if !write.ok {
            recordError(write.detail)
        } else if write.channel == .localDocuments {
            // 写成功了，但只有扩展自己读得到，App 侧会取不到 —— 这仍然要摊在诊断里。
            recordError("帧写入回退通道（App 可能取不到）：\(write.detail)")
        }

        guard beginRecognition() else { return }

        let base64 = jpeg.base64EncodedString()
        let snapshot = config
        Task { [weak self] in
            defer { self?.endRecognition() }
            do {
                let answer = try await WatchVision.ask(jpegBase64: base64, config: snapshot)
                let text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return }
                let stored = WatchShared.recordResult(text)
                self?.noteSent(resultStored: stored)
                if snapshot.notify {
                    Self.notifyNow("DSH 屏幕识别", String(text.prefix(300)))
                }
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                self?.recordError(message)
                Self.notifyNow("DSH 屏幕识别 · 这次没成", message)
            }
        }
    }

    // MARK: - 串行状态

    private func currentCounts() -> (frames: Int, sent: Int) {
        stateQueue.sync { () -> (frames: Int, sent: Int) in
            (frameCount, sentCount)
        }
    }

    private func beginRecognition() -> Bool {
        stateQueue.sync {
            guard !inFlight else { return false }
            inFlight = true
            return true
        }
    }

    private func endRecognition() {
        stateQueue.sync { inFlight = false }
    }

    /// 识别成功：计数、诊断、结果通知一起收口。
    private func noteSent(resultStored: Bool) {
        let counts = stateQueue.sync { () -> (frames: Int, sent: Int) in
            sentCount += 1
            return (frameCount, sentCount)
        }
        diag { d in
            d.frames = counts.frames
            d.sent = counts.sent
            d.configEnabled = true
            d.lastError = resultStored ? "" : "识别结果写共享存储失败：App 里可能看不到这条"
        }
    }

    private func recordError(_ message: String) {
        let counts = currentCounts()
        diag { d in
            d.frames = counts.frames
            d.sent = counts.sent
            d.lastError = message
        }
    }

    /// 诊断只往共享容器写（能写就写，写不进也不影响识别）。
    private func diag(_ mutate: (inout WatchShared.Diag) -> Void) {
        WatchShared.updateDiag(mutate)
    }

    private static func watchError(_ message: String) -> NSError {
        NSError(domain: "com.dsh.qc.broadcast", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    /// 同步查一次通知授权状态（扩展里没有 UI，只能这样问）。
    private static func notificationAuthorized() -> Bool {
        let center = UNUserNotificationCenter.current()
        var authorized = false
        let semaphore = DispatchSemaphore(value: 0)
        center.getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .authorized, .provisional, .ephemeral:
                authorized = true
            default:
                authorized = false
            }
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + 2.0)
        return authorized
    }

    private static func makeJPEG(from sampleBuffer: CMSampleBuffer, context: CIContext) -> Data? {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return nil }
        let image = CIImage(cvPixelBuffer: pixelBuffer)
        let maxWidth: CGFloat = 1024
        guard image.extent.width > 0 else { return nil }
        let scale = min(1, maxWidth / image.extent.width)
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cgImage).jpegData(compressionQuality: 0.6)
    }

    /// 诊断通知：不受用户的「发通知」开关影响，必须能看见。
    private static func notifyNow(_ title: String, _ body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }
}
