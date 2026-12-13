import AVFoundation
import CryptoKit
import Foundation
import MediaPlayer

/// 一首网易云歌曲。搜索结果的 duration 单位为毫秒。
struct MusicTrack: Identifiable, Codable, Equatable {
    let id: String
    var title: String
    var artist: String
    var album: String
    var duration: Int
    var coverURL: String?
    var playURL: String?
}

/// 网易云搜索 + 播放。官方没有公开 API，这里用的是网页端接口和 outer 跳转地址。
@MainActor
final class MusicService: ObservableObject {
    static let shared = MusicService()

    @Published var current: MusicTrack?
    @Published var isPlaying: Bool = false
    @Published var progress: Double = 0
    @Published var queue: [MusicTrack] = []
    @Published var lastError: String?

    private static let desktopUserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"

    private let session: URLSession
    private var player: AVPlayer?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var statusObservation: NSKeyValueObservation?
    private var playToken = UUID()
    private var lastInfoSecond: Int = -1

    private init() {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 40
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration)
        configureRemoteCommands()
    }

    // MARK: - 搜索

    func search(_ keyword: String) async -> [MusicTrack] {
        let query = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            lastError = "先输入歌名或歌手"
            return []
        }

        var components = URLComponents()
        components.scheme = "https"
        components.host = "music.163.com"
        components.path = "/api/search/get/web"
        components.queryItems = [
            URLQueryItem(name: "csrf_token", value: ""),
            URLQueryItem(name: "s", value: query),
            URLQueryItem(name: "type", value: "1"),
            URLQueryItem(name: "offset", value: "0"),
            URLQueryItem(name: "total", value: "true"),
            URLQueryItem(name: "limit", value: "20")
        ]
        guard let url = components.url else {
            lastError = "搜索地址拼装失败"
            return []
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        applyHeaders(to: &request)

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw MusicError.message("网易云返回了无法识别的响应")
            }
            guard http.statusCode == 200 else {
                throw MusicError.message("搜索请求被拒绝，HTTP \(http.statusCode)")
            }
            let raw = try JSONSerialization.jsonObject(with: data, options: [])
            guard let root = raw as? [String: Any] else {
                throw MusicError.message("搜索结果不是 JSON 对象")
            }
            if let code = intValue(root["code"]), code != 200 {
                throw MusicError.message("接口返回 code \(code)，可能被限制")
            }
            guard let result = root["result"] as? [String: Any],
                  let songs = result["songs"] as? [[String: Any]] else {
                lastError = nil
                return []
            }

            let tracks = songs.compactMap(parseTrack)
            if !tracks.isEmpty {
                queue = tracks
            }
            lastError = nil
            return tracks
        } catch {
            lastError = "搜索失败：接口取不到，可能被限制（\(describe(error))）"
            return []
        }
    }

    private func parseTrack(_ raw: [String: Any]) -> MusicTrack? {
        guard let id = stringValue(raw["id"]) else { return nil }
        let title = (raw["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !title.isEmpty else { return nil }

        let artistList = (raw["artists"] as? [[String: Any]]) ?? (raw["ar"] as? [[String: Any]]) ?? []
        let names = artistList.compactMap { $0["name"] as? String }.filter { !$0.isEmpty }
        let artist = names.isEmpty ? "未知歌手" : names.joined(separator: " / ")

        let albumRaw = (raw["album"] as? [String: Any]) ?? (raw["al"] as? [String: Any])
        let album = (albumRaw?["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "未知专辑"

        var cover: String?
        if let picURL = albumRaw?["picUrl"] as? String, !picURL.isEmpty {
            cover = picURL
        } else if let picId = int64Value(albumRaw?["picId"]) {
            cover = Self.coverURL(picId: picId)
        }

        let duration = intValue(raw["duration"]) ?? intValue(raw["dt"]) ?? 0
        return MusicTrack(
            id: id,
            title: title,
            artist: artist,
            album: album,
            duration: duration,
            coverURL: cover,
            playURL: nil
        )
    }

    /// 网易云图片地址：picId 与固定串逐字符异或，MD5 后 base64 再替换两个字符。
    nonisolated private static func coverURL(picId: Int64) -> String? {
        guard picId > 0 else { return nil }
        let magic = Array("3go8&$8*3*3h0k(2)2".utf8)
        let digits = Array(String(picId).utf8)
        guard !magic.isEmpty else { return nil }
        var mixed = [UInt8]()
        mixed.reserveCapacity(digits.count)
        for (index, byte) in digits.enumerated() {
            mixed.append(byte ^ magic[index % magic.count])
        }
        let digest = Insecure.MD5.hash(data: Data(mixed))
        let key = Data(digest).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-")
        return "https://p1.music.126.net/\(key)/\(picId).jpg"
    }

    // MARK: - 播放

    func play(_ track: MusicTrack) async {
        playToken = UUID()
        let token = playToken
        lastError = nil
        current = track
        isPlaying = false
        progress = 0
        teardownPlayer()

        do {
            let url = try await resolvePlayURL(for: track)
            guard token == playToken else { return }

            var playable = track
            playable.playURL = url.absoluteString
            current = playable
            if let index = queue.firstIndex(where: { $0.id == track.id }) {
                queue[index] = playable
            }

            activateAudioSession()
            let item = AVPlayerItem(url: url)
            let newPlayer = AVPlayer(playerItem: item)
            newPlayer.automaticallyWaitsToMinimizeStalling = true
            player = newPlayer
            observeStatus(of: item)
            installEndObserver(for: item)
            attachTimeObserver(to: newPlayer)
            newPlayer.play()
            isPlaying = true
            updateNowPlaying()
        } catch {
            guard token == playToken else { return }
            isPlaying = false
            lastError = "播放失败：\(describe(error))"
            updateNowPlaying()
        }
    }

    // MARK: - 本地导入

    /// 把用户挑的音频复制进 `Documents/Music/`，登记进现有队列并返回新曲目。
    /// 复制失败的单首写进 `lastError`，不影响其它文件。
    func importLocalFiles(_ urls: [URL]) async -> [MusicTrack] {
        var imported: [MusicTrack] = []
        for url in urls {
            let needsAccess = url.startAccessingSecurityScopedResource()
            defer {
                if needsAccess { url.stopAccessingSecurityScopedResource() }
            }
            do {
                let directory = try Self.ensureMusicDirectory()
                let destination = Self.uniqueDestination(in: directory, name: url.lastPathComponent)
                try FileManager.default.copyItem(at: url, to: destination)
                var duration = 0
                let asset = AVURLAsset(url: destination)
                if let time = try? await asset.load(.duration) {
                    let seconds = time.seconds
                    if seconds.isFinite, seconds > 0 {
                        duration = Int((seconds * 1000).rounded())
                    }
                }
                let track = MusicTrack(
                    id: "local-\(destination.lastPathComponent)",
                    title: url.deletingPathExtension().lastPathComponent,
                    artist: "本地文件",
                    album: "本地导入",
                    duration: duration,
                    coverURL: nil,
                    playURL: destination.absoluteString
                )
                imported.append(track)
            } catch {
                lastError = "本地导入失败（\(url.lastPathComponent)）：\(describe(error))"
            }
        }
        if !imported.isEmpty {
            queue.insert(contentsOf: imported, at: 0)
            lastError = nil
        }
        return imported
    }

    /// `Documents/Music/`，不存在就建。导入的音频都放这里，重启后仍能按路径播。
    private static func ensureMusicDirectory() throws -> URL {
        let documents = try FileManager.default.url(
            for: .documentDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let directory = documents.appendingPathComponent("Music", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// 同名文件不覆盖：依次试 `名字-2.mp3`、`名字-3.mp3`。
    private static func uniqueDestination(in directory: URL, name: String) -> URL {
        let candidate = directory.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: candidate.path) else { return candidate }
        let base = candidate.deletingPathExtension().lastPathComponent
        let ext = candidate.pathExtension
        var index = 2
        while true {
            let suffix = ext.isEmpty ? "" : ".\(ext)"
            let next = directory.appendingPathComponent("\(base)-\(index)\(suffix)")
            if !FileManager.default.fileExists(atPath: next.path) {
                return next
            }
            index += 1
        }
    }

    /// 用 HEAD 跟完 302，拿到真正的 CDN 地址，不把音频下载进内存。
    private func resolvePlayURL(for track: MusicTrack) async throws -> URL {
        if let raw = track.playURL, let cached = URL(string: raw), cached.scheme != nil {
            return cached
        }
        guard let numericId = Int64(track.id) else {
            throw MusicError.message("这首歌没有可用的网易云 id")
        }

        var components = URLComponents()
        components.scheme = "https"
        components.host = "music.163.com"
        components.path = "/song/media/outer/url"
        components.queryItems = [URLQueryItem(name: "id", value: "\(numericId).mp3")]
        guard let outer = components.url else {
            throw MusicError.message("播放地址拼装失败")
        }

        var request = URLRequest(url: outer)
        request.httpMethod = "HEAD"
        applyHeaders(to: &request)

        let (_, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw MusicError.message("播放地址返回了无法识别的响应")
        }
        // 未登录请求大多直接回 404 / 403，或跳去 /404 页面；这里如实说清原因。
        if http.statusCode == 404 || http.statusCode == 403 {
            throw MusicError.message("在线解析需要网易云登录 cookie，这首歌拿不到播放地址；建议导入本地音频文件")
        }
        guard (200...399).contains(http.statusCode) else {
            throw MusicError.message("播放地址 HTTP \(http.statusCode)，在线解析需要网易云 cookie")
        }
        guard let finalURL = response.url else {
            throw MusicError.message("播放地址没有跳转到音频文件")
        }
        if finalURL.path == "/404" || finalURL.absoluteString.contains("/404") {
            throw MusicError.message("在线解析需要网易云登录 cookie，网易云返回了 404；建议导入本地音频文件")
        }
        guard let httpsURL = upgradeToHTTPS(finalURL) else {
            throw MusicError.message("播放地址无效")
        }
        return httpsURL
    }

    private func activateAudioSession() {
        do {
            let audioSession = AVAudioSession.sharedInstance()
            try audioSession.setCategory(.playback, mode: .default, options: [])
            try audioSession.setActive(true)
        } catch {
            lastError = "音频会话没启动：\(describe(error))"
        }
    }

    private func observeStatus(of item: AVPlayerItem) {
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            Task { @MainActor in
                guard let self else { return }
                if item.status == .failed {
                    self.isPlaying = false
                    self.lastError = "播放失败：\(item.error?.localizedDescription ?? "音频流不可用")"
                    self.updateNowPlaying()
                }
            }
        }
    }

    private func installEndObserver(for item: AVPlayerItem) {
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.queue.isEmpty {
                    self.isPlaying = false
                    self.progress = 1
                    self.updateNowPlaying()
                } else {
                    self.next()
                }
            }
        }
    }

    private func attachTimeObserver(to player: AVPlayer) {
        let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor in
                guard let self else { return }
                let seconds = time.seconds
                guard seconds.isFinite else { return }
                let total = self.playbackDuration
                if total > 0 {
                    self.progress = min(max(seconds / total, 0), 1)
                }
                let whole = Int(seconds)
                if whole != self.lastInfoSecond {
                    self.lastInfoSecond = whole
                    self.updateNowPlayingElapsed(seconds)
                }
            }
        }
    }

    private func teardownPlayer() {
        if let observer = timeObserver {
            player?.removeTimeObserver(observer)
            timeObserver = nil
        }
        if let observer = endObserver {
            NotificationCenter.default.removeObserver(observer)
            endObserver = nil
        }
        statusObservation?.invalidate()
        statusObservation = nil
        player?.pause()
        player = nil
    }

    func pause() {
        player?.pause()
        isPlaying = false
        updateNowPlaying()
    }

    func resume() {
        if let player {
            player.play()
            isPlaying = true
            updateNowPlaying()
            return
        }
        if let track = current {
            Task { await play(track) }
        }
    }

    func next() {
        guard !queue.isEmpty else { return }
        let index: Int
        if let current, let found = queue.firstIndex(where: { $0.id == current.id }) {
            index = (found + 1) % queue.count
        } else {
            index = 0
        }
        let track = queue[index]
        Task { await play(track) }
    }

    func previous() {
        if let player, player.currentTime().seconds > 3 {
            seek(0)
            return
        }
        guard !queue.isEmpty else {
            seek(0)
            return
        }
        let index: Int
        if let current, let found = queue.firstIndex(where: { $0.id == current.id }) {
            index = (found - 1 + queue.count) % queue.count
        } else {
            index = 0
        }
        let track = queue[index]
        Task { await play(track) }
    }

    func seek(_ seconds: Double) {
        guard let player else { return }
        let total = playbackDuration
        let target = total > 0 ? min(max(seconds, 0), total) : max(seconds, 0)
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600)) { [weak self] finished in
            Task { @MainActor in
                guard let self, finished else { return }
                self.progress = total > 0 ? target / total : 0
                self.updateNowPlaying()
            }
        }
    }

    var playbackDuration: Double {
        if let seconds = player?.currentItem?.duration.seconds, seconds.isFinite, seconds > 0 {
            return seconds
        }
        if let track = current, track.duration > 0 {
            return Double(track.duration) / 1000
        }
        return 0
    }

    func clearError() {
        lastError = nil
    }

    // MARK: - 给 AI 的状态摘要

    func stateForAI() -> String {
        guard let track = current else {
            return "当前没有在播放音乐。"
        }
        let total = playbackDuration
        let elapsed = total > 0 ? total * progress : 0
        let status = isPlaying ? "播放中" : "已暂停"
        let position = total > 0
            ? "\(Self.timeText(elapsed)) / \(Self.timeText(total))"
            : "进度未知"
        return "音乐\(status)：《\(track.title)》 - \(track.artist)，专辑《\(track.album)》，\(position)。"
    }

    nonisolated static func timeText(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let total = Int(seconds.rounded(.down))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }

    // MARK: - 锁屏 / 控制中心

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = true
        center.pauseCommand.isEnabled = true
        center.togglePlayPauseCommand.isEnabled = true
        center.nextTrackCommand.isEnabled = true
        center.previousTrackCommand.isEnabled = true
        center.changePlaybackPositionCommand.isEnabled = true

        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.resume() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.isPlaying {
                    self.pause()
                } else {
                    self.resume()
                }
            }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.next() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previous() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let position = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime else {
                return .commandFailed
            }
            Task { @MainActor in self?.seek(position) }
            return .success
        }
    }

    private func updateNowPlaying() {
        guard let track = current else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            MPNowPlayingInfoCenter.default().playbackState = .stopped
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyAlbumTitle: track.album
        ]
        let total = playbackDuration
        if total > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = total
        }
        if let player {
            let elapsed = player.currentTime().seconds
            if elapsed.isFinite {
                info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = max(elapsed, 0)
                lastInfoSecond = Int(elapsed)
            }
        }
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
    }

    private func updateNowPlayingElapsed(_ seconds: Double) {
        guard var info = MPNowPlayingInfoCenter.default().nowPlayingInfo else { return }
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = max(seconds, 0)
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    // MARK: - 小工具

    private func applyHeaders(to request: inout URLRequest) {
        request.setValue(Self.desktopUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        request.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")
    }

    private func upgradeToHTTPS(_ url: URL) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        if components.scheme == "http" {
            components.scheme = "https"
        }
        return components.url
    }

    private func stringValue(_ raw: Any?) -> String? {
        if let value = raw as? String, !value.isEmpty {
            return value
        }
        if let value = raw as? NSNumber {
            return value.stringValue
        }
        return nil
    }

    private func intValue(_ raw: Any?) -> Int? {
        if let value = raw as? NSNumber {
            return value.intValue
        }
        if let value = raw as? String {
            return Int(value)
        }
        return nil
    }

    private func int64Value(_ raw: Any?) -> Int64? {
        if let value = raw as? NSNumber {
            return value.int64Value
        }
        if let value = raw as? String {
            return Int64(value)
        }
        return nil
    }

    private func describe(_ error: Error) -> String {
        if let musicError = error as? MusicError {
            return musicError.text
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet:
                return "没有联网"
            case .timedOut:
                return "请求超时"
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                return "连不上网易云"
            case .appTransportSecurityRequiresSecureConnection:
                return "被 ATS 拦截"
            default:
                return urlError.localizedDescription
            }
        }
        return error.localizedDescription
    }

    private enum MusicError: Error {
        case message(String)

        var text: String {
            switch self {
            case .message(let value):
                return value
            }
        }
    }
}
