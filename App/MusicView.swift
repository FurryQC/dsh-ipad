import SwiftUI
import UniformTypeIdentifiers

/// 音乐页：搜索、本地导入、当前封面和播放控制。单独一个页面，从设置或对话入口用 fullScreenCover 打开。
struct MusicView: View {
    @Environment(\.dshDismiss) private var dismiss
    @ObservedObject private var service = MusicService.shared

    @State private var keyword = ""
    @State private var results: [MusicTrack] = []
    @State private var isSearching = false
    @State private var isImporting = false
    @State private var showImporter = false
    @State private var scrub: Double = 0
    @State private var isScrubbing = false

    var body: some View {
        NavigationView {
            AppBackdrop {
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 14) {
                        nowPlayingSection
                        searchSection
                        importHint
                        errorSection
                        resultsSection
                    }
                    .padding(.horizontal, Theme.pad)
                    .padding(.top, 10)
                    .padding(.bottom, 40)
                    .frame(maxWidth: 720)
                    .frame(maxWidth: .infinity)
                }
            }
            .navigationTitle("音乐")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        showImporter = true
                    } label: {
                        Image(systemName: "folder.badge.plus")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(Theme.accent)
                    }
                    .disabled(isImporting)
                    .accessibilityLabel("导入本地音乐")
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                        .font(Theme.body(14))
                        .foregroundColor(Theme.accent)
                }
            }
            .preferredColorScheme(.dark)
        }
        .navigationViewStyle(.stack)
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.audio],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                importLocal(urls)
            case .failure(let error):
                service.lastError = "导入失败：\(error.localizedDescription)"
            }
        }
        .onReceive(service.$progress) { value in
            if !isScrubbing {
                scrub = value
            }
        }
    }

    // MARK: - 当前播放

    @ViewBuilder
    private var nowPlayingSection: some View {
        if let track = service.current {
            VStack(spacing: 14) {
                HStack(alignment: .center, spacing: 16) {
                    MusicCover(url: track.coverURL, size: 132, corner: 18)
                    VStack(alignment: .leading, spacing: 5) {
                        Text("正在播放")
                            .font(Theme.body(10))
                            .foregroundColor(Theme.textTertiary)
                        Text(track.title)
                            .font(Theme.title(21))
                            .foregroundColor(Theme.textPrimary)
                            .lineLimit(2)
                        Text(track.artist)
                            .font(Theme.body(13))
                            .foregroundColor(Theme.textSecondary)
                            .lineLimit(1)
                        Text(track.album)
                            .font(Theme.body(11))
                            .foregroundColor(Theme.textTertiary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                progressSection
                controlSection
                lyricsPlaceholder
            }
            .padding(16)
            .dshGlass(radius: 22)
        } else {
            VStack(spacing: 7) {
                Image(systemName: "music.note.list")
                    .font(.system(size: 26, weight: .light))
                    .foregroundColor(Theme.textTertiary)
                Text("还没有在播放")
                    .font(Theme.body(13))
                    .foregroundColor(Theme.textSecondary)
                Text("在下面搜一首歌，点一下就能听")
                    .font(Theme.body(11))
                    .foregroundColor(Theme.textTertiary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
            .dshGlass(radius: 22)
        }
    }

    private var progressSection: some View {
        VStack(spacing: 2) {
            Slider(
                value: $scrub,
                in: 0...1,
                onEditingChanged: { editing in
                    isScrubbing = editing
                    if !editing {
                        service.seek(scrub * service.playbackDuration)
                    }
                }
            )
            .tint(Theme.accent)
            HStack(spacing: 0) {
                Text(MusicService.timeText(scrub * service.playbackDuration))
                Spacer(minLength: 0)
                Text(MusicService.timeText(service.playbackDuration))
            }
            .font(Theme.monoSmall)
            .foregroundColor(Theme.textTertiary)
        }
    }

    private var controlSection: some View {
        HStack(spacing: 44) {
            Button(action: { service.previous() }) {
                Image(systemName: "backward.fill")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundColor(Theme.textSecondary)
                    .frame(width: 38, height: 38)
            }
            .accessibilityLabel("上一首")
            Button(action: togglePlayback) {
                ZStack {
                    Circle()
                        .fill(Theme.accent)
                        .frame(width: 52, height: 52)
                    Image(systemName: service.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundColor(Theme.bg)
                        .offset(x: service.isPlaying ? 0 : 2)
                }
            }
            .accessibilityLabel(service.isPlaying ? "暂停" : "播放")
            Button(action: { service.next() }) {
                Image(systemName: "forward.fill")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundColor(Theme.textSecondary)
                    .frame(width: 38, height: 38)
            }
            .accessibilityLabel("下一首")
        }
        .buttonStyle(.plain)
    }

    private var lyricsPlaceholder: some View {
        HStack(spacing: 7) {
            Image(systemName: "text.quote")
                .font(.system(size: 10, weight: .medium))
            Text("歌词暂未接入 · 先留个位置")
                .font(Theme.body(11))
            Spacer(minLength: 0)
        }
        .foregroundColor(Theme.textTertiary)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Theme.surfaceStrong)
        )
    }

    // MARK: - 搜索

    private var searchSection: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(Theme.textTertiary)
            TextField("搜歌名、歌手", text: $keyword)
                .font(Theme.body(14))
                .foregroundColor(Theme.textPrimary)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .submitLabel(.search)
                .onSubmit { runSearch() }
            if !keyword.isEmpty {
                Button(action: clearSearch) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundColor(Theme.textTertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清空搜索")
            }
            Button(action: runSearch) {
                if isSearching {
                    ProgressView()
                        .scaleEffect(0.75)
                        .tint(Theme.accent)
                } else {
                    Text("搜索")
                        .font(Theme.body(12))
                        .foregroundColor(canSearch ? Theme.accent : Theme.textTertiary)
                }
            }
            .buttonStyle(.plain)
            .disabled(!canSearch)
        }
        .dshFieldChrome()
    }

    /// 在线解析依赖网易云登录 cookie，多数歌拿不到地址；把这条限制写在页面上。
    private var importHint: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "info.circle")
                .font(.system(size: 10, weight: .medium))
                .padding(.top, 1)
            Text("在线解析需要网易云 cookie，多数歌会失败；推荐导入本地文件。")
                .font(Theme.body(10))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .foregroundColor(Theme.textTertiary)
        .padding(.horizontal, 2)
    }

    private var canSearch: Bool {
        !keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isSearching
    }

    @ViewBuilder
    private var errorSection: some View {
        if let message = service.lastError {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundColor(Theme.warning)
                    .padding(.top, 2)
                Text(message)
                    .font(Theme.body(12))
                    .foregroundColor(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button(action: { service.clearError() }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(Theme.textTertiary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭错误提示")
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Theme.warning.opacity(0.1))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Theme.warning.opacity(0.35), lineWidth: 1)
            )
        }
    }

    @ViewBuilder
    private var resultsSection: some View {
        if isSearching && results.isEmpty {
            VStack(spacing: 8) {
                ProgressView()
                    .tint(Theme.accent)
                Text("正在搜…")
                    .font(Theme.body(11))
                    .foregroundColor(Theme.textTertiary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 28)
            .dshGlass(radius: 18)
        } else if results.isEmpty {
            VStack(spacing: 6) {
                Text("搜歌名或歌手，点结果就能播")
                    .font(Theme.body(12))
                    .foregroundColor(Theme.textSecondary)
                Text("在线解析需要网易云 cookie，多数歌会失败；推荐导入本地文件")
                    .font(Theme.body(10))
                    .foregroundColor(Theme.textTertiary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 22)
            .dshGlass(radius: 18)
        } else {
            VStack(spacing: 0) {
                HStack {
                    Text("共 \(results.count) 首")
                        .font(Theme.body(11))
                        .foregroundColor(Theme.textTertiary)
                    Spacer(minLength: 0)
                    Button(action: clearSearch) {
                        Text("清空")
                            .font(Theme.body(11))
                            .foregroundColor(Theme.textTertiary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 4)

                ForEach(results) { track in
                    MusicTrackRow(
                        track: track,
                        isCurrent: track.id == service.current?.id,
                        isPlaying: service.isPlaying,
                        action: { play(track) }
                    )
                    if track.id != results.last?.id {
                        Rectangle()
                            .fill(Theme.stroke)
                            .frame(height: 1)
                            .padding(.leading, 68)
                    }
                }
            }
            .dshGlass(radius: 18)
        }
    }

    private func play(_ track: MusicTrack) {
        Task { @MainActor in
            await service.play(track)
        }
    }

    /// 导入后直接列出新曲目并播第一首；单首失败由 service 写 lastError。
    private func importLocal(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        isImporting = true
        Task { @MainActor in
            let tracks = await service.importLocalFiles(urls)
            isImporting = false
            guard let first = tracks.first else { return }
            results = tracks
            await service.play(first)
        }
    }

    private func runSearch() {
        let query = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, !isSearching else { return }
        isSearching = true
        Task { @MainActor in
            let found = await service.search(query)
            results = found
            isSearching = false
        }
    }

    private func clearSearch() {
        keyword = ""
        results = []
    }

    private func togglePlayback() {
        if service.isPlaying {
            service.pause()
        } else {
            service.resume()
        }
    }
}

/// 对话页底部可单独插入的迷你播放条。默认整条可点，用来打开音乐页。
struct MiniPlayerBar: View {
    @ObservedObject private var service = MusicService.shared
    var onOpen: () -> Void = {}

    var body: some View {
        Group {
            if let track = service.current {
                HStack(spacing: 10) {
                    MusicCover(url: track.coverURL, size: 36, corner: 8)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title)
                            .font(Theme.body(12))
                            .foregroundColor(Theme.textPrimary)
                            .lineLimit(1)
                        Text(track.artist)
                            .font(Theme.body(10))
                            .foregroundColor(Theme.textTertiary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    Button(action: togglePlayback) {
                        Image(systemName: service.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(Theme.textPrimary)
                            .frame(width: 30, height: 30)
                            .background(Circle().fill(Theme.surfaceStrong))
                    }
                    .accessibilityLabel(service.isPlaying ? "暂停" : "播放")
                    Button(action: { service.next() }) {
                        Image(systemName: "forward.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(Theme.textSecondary)
                            .frame(width: 30, height: 30)
                    }
                    .accessibilityLabel("下一首")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .dshGlass(radius: 16)
                .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .onTapGesture { onOpen() }
            }
        }
        .buttonStyle(.plain)
    }

    private func togglePlayback() {
        if service.isPlaying {
            service.pause()
        } else {
            service.resume()
        }
    }
}

private struct MusicTrackRow: View {
    let track: MusicTrack
    let isCurrent: Bool
    let isPlaying: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                MusicCover(url: track.coverURL, size: 42, corner: 9)
                VStack(alignment: .leading, spacing: 3) {
                    Text(track.title)
                        .font(Theme.body(14))
                        .foregroundColor(isCurrent ? Theme.accent : Theme.textPrimary)
                        .lineLimit(1)
                    Text(track.artist)
                        .font(Theme.body(11))
                        .foregroundColor(Theme.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Text(MusicService.timeText(Double(track.duration) / 1000))
                    .font(Theme.monoSmall)
                    .foregroundColor(Theme.textTertiary)
                Image(systemName: isCurrent && isPlaying ? "waveform" : "play.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(isCurrent ? Theme.accent : Theme.textTertiary)
                    .frame(width: 18)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct MusicCover: View {
    let url: String?
    let size: CGFloat
    let corner: CGFloat

    var body: some View {
        Group {
            if let raw = url, let imageURL = URL(string: raw) {
                AsyncImage(url: imageURL) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                    default:
                        placeholder
                    }
                }
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .stroke(Theme.stroke, lineWidth: 1)
        )
    }

    private var placeholder: some View {
        ZStack {
            LinearGradient(
                colors: [Theme.accentSoft, Theme.surfaceStrong],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Image(systemName: "music.note")
                .font(.system(size: max(size * 0.3, 10), weight: .medium))
                .foregroundColor(Theme.accent.opacity(0.85))
        }
    }
}
