import SwiftUI
import UIKit
import UniformTypeIdentifiers

// 设置页按聊天页的结构做：壁纸打底，上面浮一层玻璃卡片。
// 不用 Form —— Form 在深色壁纸上是整片死黑，分组和行距也压不住。

// MARK: - 设置首页

struct SettingsPage: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dshDismiss) private var dismiss
    @ObservedObject private var glass = GlassStore.shared
    @ObservedObject private var memory = MemoryStore.shared
    @ObservedObject private var companion = CompanionService.shared

    @State private var showConnection = false
    @State private var showMemory = false
    @State private var showMusic = false
    @State private var showDirector = false
    @State private var showGlassPage = false
    @State private var showPromptPage = false
    @State private var showWallpaper = false
    @State private var showPlugins = false
    @State private var showWatch = false
    @State private var showImport = false
    @State private var showCodeRunner = false
    @State private var showAgentTeam = false
    @State private var showProjectMaker = false
    @State private var showAiDetect = false
    @State private var showCompanionBoard = false
    @State private var showRunLog = false
    @State private var showCustomWallpaper = false
    @State private var customWallpaperPrompt = ""
    @State private var mounts: [MountedFolder] = []
    @State private var showFontImporter = false
    @State private var fontNote: String?
    @State private var fontNoteKind: FontNoteKind = .info
    @State private var fontBusy = false
    @State private var fontCandidates: [FontCandidate] = []
    @State private var showFontCandidates = false

    /// 字体卡提示的三种状态，用来决定文字颜色。
    private enum FontNoteKind {
        case info
        case success
        case failure
    }

    var body: some View {
        ZStack {
            SettingsBackdrop()

            VStack(spacing: 0) {
                header

                ScrollView(showsIndicators: false) {
                    VStack(spacing: 12) {
                        overviewCard
                        modelCard
                        runCard
                        appearanceCard
                        VStack(spacing: 12) {
                            themeCard
                            fontCard
                            glassCard
                        }
                        fileCard
                        agentCard
                        featureCard
                        diagnosticCard
                        extensionCard
                        aboutCard
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 40)
                }
            }
        }
        .preferredColorScheme(.dark)
        // 页面自带壁纸，导航栏别再画一条材质背景，否则顶部会多一道压暗的横带。
        .toolbarBackground(.hidden, for: .navigationBar)
        // 整页类一律走系统 fullScreenCover，不能再用 DshPopup 当整页（那是浮层）。
        .fullScreenCover(isPresented: $showConnection) {
            ConnectionSettingsPage()
                .environmentObject(model)
                .preferredColorScheme(.dark)
                .environment(\.dshDismiss, { showConnection = false })
        }
        .fullScreenCover(isPresented: $showGlassPage) {
            GlassSettingsPage()
                .preferredColorScheme(.dark)
                .environment(\.dshDismiss, { showGlassPage = false })
        }
        .fullScreenCover(isPresented: $showPromptPage) {
            SystemPromptPage()
                .environmentObject(model)
                .preferredColorScheme(.dark)
                .environment(\.dshDismiss, { showPromptPage = false })
        }
        .fullScreenCover(isPresented: $showWallpaper) {
            WallpaperPickerView(onCustomPrompt: { prompt in
                showWallpaper = false
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 320_000_000)
                    model.startCustomWallpaper(prompt: prompt)
                }
            })
            .preferredColorScheme(.dark)
            .environment(\.dshDismiss, { showWallpaper = false })
        }
        .fullScreenCover(isPresented: $showPlugins) {
            NavigationView {
                PluginListView(host: PluginHost.shared)
            }
            .navigationViewStyle(.stack)
            .preferredColorScheme(.dark)
            .environment(\.dshDismiss, { showPlugins = false })
        }
        .fullScreenCover(isPresented: $showWatch) {
            WatchView()
                .preferredColorScheme(.dark)
                .environment(\.dshDismiss, { showWatch = false })
        }
        .fullScreenCover(isPresented: $showImport) {
            ImportView()
                .environmentObject(model)
                .preferredColorScheme(.dark)
                .environment(\.dshDismiss, { showImport = false })
        }
        .fullScreenCover(isPresented: $showRunLog) {
            RunLogView(model: model)
                .preferredColorScheme(.dark)
                .environment(\.dshDismiss, { showRunLog = false })
        }
        .fullScreenCover(isPresented: $showMemory) {
            MemoryView()
                .environmentObject(model)
                .preferredColorScheme(.dark)
                .environment(\.dshDismiss, { showMemory = false })
        }
        .fullScreenCover(isPresented: $showMusic) {
            MusicView()
                .preferredColorScheme(.dark)
                .environment(\.dshDismiss, { showMusic = false })
        }
        .fullScreenCover(isPresented: $showDirector) {
            DirectorView()
                .environmentObject(model)
                .preferredColorScheme(.dark)
                .environment(\.dshDismiss, { showDirector = false })
        }
        .fullScreenCover(isPresented: $showProjectMaker) {
            ProjectMakerView()
                .environmentObject(model)
                .preferredColorScheme(.dark)
                .environment(\.dshDismiss, { showProjectMaker = false })
        }
        .fullScreenCover(isPresented: $showAiDetect) {
            AiDetectView()
                .environmentObject(model)
                .preferredColorScheme(.dark)
                .environment(\.dshDismiss, { showAiDetect = false })
        }
        .fullScreenCover(isPresented: $showCodeRunner) {
            CodeRunnerView()
                .environmentObject(model)
                .preferredColorScheme(.dark)
                .environment(\.dshDismiss, { showCodeRunner = false })
        }
        .fullScreenCover(isPresented: $showAgentTeam) {
            AgentTeamView(apiKey: model.apiKey, baseURL: model.baseURL, model: model.model)
                .environmentObject(model)
                .preferredColorScheme(.dark)
                .environment(\.dshDismiss, { showAgentTeam = false })
        }
        .fullScreenCover(isPresented: $showCompanionBoard) {
            CompanionBoardView()
                .environmentObject(model)
                .preferredColorScheme(.dark)
                .environment(\.dshDismiss, { showCompanionBoard = false })
        }
        .alert("自定义壁纸", isPresented: $showCustomWallpaper) {
            TextField("比如：傍晚的蓝色海面，极简", text: $customWallpaperPrompt)
            Button("取消", role: .cancel) {}
            Button("开始生成") {
                let prompt = customWallpaperPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !prompt.isEmpty else { return }
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 260_000_000)
                    model.startCustomWallpaper(prompt: prompt)
                }
            }
        }
        .onAppear {
            mounts = MountStore.shared.mounts
            fontCandidates = FontLoader.scanCandidates()
            surfaceFontRestoreFailures()
        }
        .onChange(of: model.mountsVersion) { _ in
            mounts = MountStore.shared.mounts
        }
        .fileImporter(
            isPresented: $showFontImporter,
            allowedContentTypes: FontLoader.supportedTypes,
            allowsMultipleSelection: false
        ) { result in
            handleFontImport(result)
        }
    }

    // MARK: 顶部

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            Text("设置")
                .font(Theme.title(28))
                .foregroundColor(Theme.textPrimary)
            Spacer(minLength: 8)
            Button {
                dismiss()
            } label: {
                Text("完成")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(Theme.bg)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 9)
                    .background(Capsule().fill(Theme.accent))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 10)
    }

    // MARK: 概览

    private var overviewCard: some View {
        SettingsCard(title: "概览", icon: "sparkles") {
            VStack(spacing: 12) {
                HStack(spacing: 10) {
                    statTile(title: "累计 token", value: tokenCountText(model.totalTokens), icon: "number")
                    statTile(title: "会话", value: "\(model.sessions.count)", icon: "bubble.left.and.bubble.right")
                }

                HStack(spacing: 6) {
                    Circle()
                        .fill(model.isRunning ? Theme.warning : Theme.success)
                        .frame(width: 6, height: 6)
                    Text(model.isRunning ? "正在跑" : "空闲")
                        .font(.system(size: 12))
                        .foregroundColor(Theme.textSecondary)
                    Spacer(minLength: 8)
                    Text(modelDisplayName)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(Theme.textTertiary)
                        .lineLimit(1)
                }

                Button {
                    showConnection = true
                } label: {
                    SettingsNavRow(title: "连接与 key")
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func statTile(title: String, value: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
                Text(title)
                    .font(.system(size: 11))
            }
            .foregroundColor(Theme.textTertiary)

            Text(value)
                .font(.system(size: 20, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundColor(Theme.textPrimary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.white.opacity(0.05))
        )
    }

    // MARK: 模型与推理

    private var modelCard: some View {
        SettingsCard(title: "模型与推理", icon: "cpu") {
            VStack(spacing: 0) {
                Menu {
                    ForEach(model.availableModels) { option in
                        Button {
                            model.model = option.id
                        } label: {
                            if model.model == option.id {
                                Label(option.name, systemImage: "checkmark")
                            } else {
                                Text(option.name)
                            }
                        }
                    }
                } label: {
                    SettingsRow(title: "模型") {
                        HStack(spacing: 6) {
                            Text(modelDisplayName)
                                .font(.system(size: 13))
                                .foregroundColor(Theme.textSecondary)
                                .lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(Theme.textTertiary)
                        }
                    }
                }
                .buttonStyle(.plain)

                SettingsDivider()

                SettingsPillRow(
                    title: "推理强度",
                    options: MessagesAPI.efforts,
                    selectedIndex: effortIndex
                ) { index in
                    model.reasoningEffort = MessagesAPI.efforts[index]
                }
                .padding(.vertical, 12)

                SettingsDivider()

                HStack(spacing: 8) {
                    Text("模型列表")
                        .font(.system(size: 15))
                        .foregroundColor(Theme.textPrimary)
                    Spacer(minLength: 8)
                    Button {
                        Task { await model.fetchModels() }
                    } label: {
                        HStack(spacing: 6) {
                            if model.isFetchingModels {
                                ProgressView()
                                    .scaleEffect(0.7)
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            Text(model.isFetchingModels ? "刷新中" : "刷新")
                                .font(.system(size: 13, weight: .medium))
                        }
                        .foregroundColor(Theme.textSecondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(Color.white.opacity(0.07)))
                    }
                    .buttonStyle(.plain)
                    .disabled(model.isFetchingModels)
                }
                .frame(minHeight: 44)
            }
        }
    }

    // MARK: 运行

    private var runCard: some View {
        SettingsCard(title: "运行", icon: "bolt") {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Text("单次最多轮数")
                        .font(.system(size: 15))
                        .foregroundColor(Theme.textPrimary)
                    Spacer(minLength: 8)
                    Text("\(model.maxRounds)")
                        .font(.system(size: 15))
                        .monospacedDigit()
                        .foregroundColor(Theme.textSecondary)
                        .frame(width: 28, alignment: .trailing)
                    Stepper("", value: $model.maxRounds, in: 4...80)
                        .labelsHidden()
                        .tint(Theme.accent)
                }
                .frame(minHeight: 52)

                SettingsDivider()

                Button {
                    showProjectMaker = true
                } label: {
                    SettingsNavRow(
                        title: "项目工坊",
                        detail: "按需求生成一整套源码工程包"
                    )
                }
                .buttonStyle(.plain)

                SettingsDivider()

                Button {
                    showAiDetect = true
                } label: {
                    SettingsNavRow(
                        title: "AI 检测",
                        detail: "估一段文字有多像 AI 写的"
                    )
                }
                .buttonStyle(.plain)

                SettingsDivider()

                Button {
                    showCodeRunner = true
                } label: {
                    SettingsNavRow(
                        title: "代码运行",
                        detail: "写一段 JS 直接跑，或从工作目录挑 .js / .html"
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: 外观

    private var appearanceCard: some View {
        SettingsCard(title: "外观", icon: "paintbrush") {
            VStack(spacing: 0) {
                SettingsSliderRow(
                    title: "卡片不透明度",
                    valueText: "\(Int((model.cardOpacity * 100).rounded()))%",
                    value: Binding(
                        get: { model.cardOpacity },
                        set: { value in
                            model.cardOpacity = value
                            // 这个值不在 GlassSettings 里，手动叫醒所有玻璃面板。
                            glass.refresh()
                        }
                    ),
                    range: 0.25...1.0,
                    step: 0.01
                )

                SettingsDivider()

                Button {
                    showWallpaper = true
                } label: {
                    SettingsNavRow(title: "壁纸")
                }
                .buttonStyle(.plain)

                SettingsDivider()

                Button {
                    showCustomWallpaper = true
                } label: {
                    SettingsNavRow(title: "生成自定义壁纸")
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: 主题色

    private var themeCard: some View {
        SettingsCard(title: "主题色", icon: "paintpalette") {
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5),
                spacing: 14
            ) {
                ForEach(Theme.accentOptions) { option in
                    Button {
                        model.accentName = option.id
                    } label: {
                        VStack(spacing: 6) {
                            ZStack {
                                if model.accentName == option.id {
                                    Circle()
                                        .stroke(option.color, lineWidth: 2)
                                        .frame(width: 38, height: 38)
                                }
                                Circle()
                                    .fill(option.color)
                                    .frame(width: 28, height: 28)
                                    .overlay(
                                        Circle()
                                            .stroke(Color.white.opacity(0.18), lineWidth: 1)
                                    )
                            }
                            .frame(width: 40, height: 40)

                            Text(option.name)
                                .font(.system(size: 11))
                                .foregroundColor(
                                    model.accentName == option.id ? Theme.textPrimary : Theme.textTertiary
                                )
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(option.name)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 4)
        }
    }

    // MARK: 字体

    private var fontCard: some View {
        SettingsCard(title: "字体", icon: "textformat") {
            VStack(alignment: .leading, spacing: 0) {
                SettingsRow(title: "消息正文", note: "只作用于聊天气泡和输入框") {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(fontTitle)
                            .font(.system(size: 13))
                            .foregroundColor(needsFontReregister ? Theme.warning : Theme.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if needsFontReregister {
                            Text("重启后没注册上")
                                .font(.system(size: 10))
                                .foregroundColor(Theme.warning)
                        }
                    }
                }

                if !model.customFontName.isEmpty {
                    SettingsDivider()
                        .padding(.vertical, 10)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("预览")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(Theme.textTertiary)
                        Text("DSH 消息预览 Aa 你好 1234567890")
                            .font(Theme.messageFont(model.customFontName, size: 15))
                            .foregroundColor(Theme.textPrimary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                SettingsDivider()

                Button {
                    fontNote = nil
                    FilePick.files { urls in
                        guard let url = urls.first else {
                            fontNote = "已取消选择，没有导入字体。"
                            fontNoteKind = .info
                            return
                        }
                        importFont(at: url, inLibrary: false)
                    }
                } label: {
                    SettingsNavRow(
                        title: "导入字体文件",
                        detail: "支持 .ttf、.otf、.ttc、.otc",
                        trailingDetail: fontBusy ? "处理中" : "文件 App"
                    )
                }
                .buttonStyle(.plain)
                .disabled(fontBusy)

                SettingsDivider()

                Button {
                    model.customFontName = ""
                    fontNote = "已恢复系统字体"
                    fontNoteKind = .info
                } label: {
                    SettingsNavRow(
                        title: "恢复系统字体",
                        trailingDetail: model.customFontName.isEmpty ? "当前已是系统字体" : nil
                    )
                }
                .buttonStyle(.plain)
                .disabled(model.customFontName.isEmpty || fontBusy)

                SettingsDivider()

                Button {
                    fontCandidates = FontLoader.scanCandidates()
                    showFontCandidates.toggle()
                } label: {
                    SettingsNavRow(
                        title: showFontCandidates ? "收起本机字体" : "从本机文件夹选",
                        detail: "扫「文件」App → 我的 iPad → DSH → workspace 里的字体，不依赖系统面板",
                        trailingDetail: fontCandidates.isEmpty ? "没扫到" : "\(fontCandidates.count) 个"
                    )
                }
                .buttonStyle(.plain)
                .disabled(fontBusy)

                if showFontCandidates {
                    if fontCandidates.isEmpty {
                        Text("没扫到字体文件。把 .ttf/.otf 放进「文件」App → 我的 iPad → DSH → workspace，再点上面那一行重新扫描。")
                            .font(.system(size: 11))
                            .foregroundColor(Theme.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 8)
                    } else {
                        VStack(spacing: 0) {
                            ForEach(fontCandidates) { candidate in
                                if candidate.id != fontCandidates.first?.id {
                                    SettingsDivider()
                                }
                                Button {
                                    importFont(at: candidate.url, inLibrary: candidate.inLibrary)
                                } label: {
                                    fontCandidateRow(candidate)
                                }
                                .buttonStyle(.plain)
                                .disabled(fontBusy)
                            }
                        }
                        .padding(.top, 2)
                    }
                }

                if let note = fontNote {
                    Text(note)
                        .font(.system(size: 11))
                        .foregroundColor(fontNoteColor)
                        .padding(.top, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var fontTitle: String {
        return model.customFontName.isEmpty
            ? "系统字体"
            : FontLoader.displayName(for: model.customFontName)
    }

    /// 名字存着，但当前进程里拿不到这个字体 —— 多半是冷启动那次注册失败了。
    private var needsFontReregister: Bool {
        return !model.customFontName.isEmpty && !FontLoader.isRegistered(model.customFontName)
    }

    private var fontNoteColor: Color {
        switch fontNoteKind {
        case .info:
            return Theme.textTertiary
        case .success:
            return Theme.success
        case .failure:
            return Theme.danger
        }
    }

    private func fontCandidateRow(_ candidate: FontCandidate) -> some View {
        HStack(spacing: 10) {
            Image(systemName: candidate.inLibrary ? "textformat" : "doc.text")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(Theme.textTertiary)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(candidate.name)
                    .font(.system(size: 13))
                    .foregroundColor(Theme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("\(candidate.location) · \(candidate.fileName)")
                    .font(.system(size: 10))
                    .foregroundColor(Theme.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Text(candidate.inLibrary ? "重新注册" : "导入")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(Theme.accent)
        }
        .padding(.vertical, 9)
        .contentShape(Rectangle())
    }

    private func handleFontImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else {
                fontNote = "选择器没有返回文件。再点一次「导入字体文件」，或改用下面的「从本机文件夹选」。"
                fontNoteKind = .failure
                return
            }
            importFont(at: url, inLibrary: false)
        case .failure(let error):
            // 用户点「取消」时也会走 failure，别把它当成错误提示出来。
            if (error as NSError).code == NSUserCancelledError {
                return
            }
            fontNote = "没能打开这个文件：\(fontErrorText(error))。也可以改用下面的「从本机文件夹选」。"
            fontNoteKind = .failure
        }
    }

    /// 导入放后台做：字体文件可能十几 MB，从 iCloud 拉还要等，别卡住设置页。
    private func importFont(at url: URL, inLibrary: Bool) {
        fontBusy = true
        fontNote = "正在处理 \(url.lastPathComponent)…"
        fontNoteKind = .info
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome: Result<ImportedFont, Error>
            if inLibrary {
                outcome = Result { try FontLoader.shared.reRegister(url) }
            } else {
                outcome = Result { try FontLoader.shared.importFont(from: url) }
            }
            DispatchQueue.main.async {
                fontBusy = false
                switch outcome {
                case .success(let font):
                    model.customFontName = font.postScriptName
                    fontNote = "已导入：\(font.displayName)"
                    fontNoteKind = .success
                case .failure(let error):
                    fontNote = "导入失败：\(fontErrorText(error))"
                    fontNoteKind = .failure
                }
                fontCandidates = FontLoader.scanCandidates()
            }
        }
    }

    private func fontErrorText(_ error: Error) -> String {
        if let localized = error as? LocalizedError,
           let description = localized.errorDescription,
           !description.isEmpty {
            return description
        }
        let nsError = error as NSError
        if nsError.localizedDescription.isEmpty {
            return "未知错误（\(nsError.domain) \(nsError.code)）"
        }
        return "\(nsError.localizedDescription)（错误码 \(nsError.code)）"
    }

    private func surfaceFontRestoreFailures() {
        let failures = FontLoader.restoreFailures
        guard !failures.isEmpty, fontNote == nil else { return }
        fontNote = "这些字体重启后没注册上：\(failures.joined(separator: "、"))。在「从本机文件夹选」里点对应字体就能重新注册。"
        fontNoteKind = .failure
    }

    // MARK: 玻璃

    private var glassCard: some View {
        SettingsCard(title: "玻璃", icon: "circle.hexagongrid") {
            VStack(alignment: .leading, spacing: 0) {
                SettingsPillRow(
                    options: ["模糊", "液态玻璃"],
                    selectedIndex: glassStyleIndex
                ) { index in
                    glass.update { settings in
                        settings.style = index == 1 ? "liquid" : "legacy"
                    }
                }

                SettingsDivider()
                    .padding(.vertical, 12)

                SettingsSliderRow(
                    title: "弹窗模糊",
                    valueText: model.sheetBlur <= 0 ? "关" : "\(Int(model.sheetBlur.rounded()))",
                    value: Binding(
                        get: { model.sheetBlur },
                        set: { model.sheetBlur = $0 }
                    ),
                    range: 0...40,
                    step: 1
                )

                SettingsDivider()
                    .padding(.vertical, 12)

                Button {
                    showGlassPage = true
                } label: {
                    SettingsNavRow(title: "玻璃设置")
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: 文件

    private var fileCard: some View {
        SettingsCard(title: "文件与工作区", icon: "folder") {
            VStack(spacing: 0) {
                Button {
                    UIPasteboard.general.string = Workspace.root.path
                    model.toast = "路径已复制"
                } label: {
                    SettingsRow(title: "工作区路径", note: Workspace.root.path) {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 13))
                            .foregroundColor(Theme.textTertiary)
                    }
                }
                .buttonStyle(.plain)

                SettingsDivider()

                ExternalFolderRow()

                if !mounts.isEmpty {
                    SettingsDivider()

                    VStack(spacing: 0) {
                        ForEach(mounts, id: \.id) { mount in
                            HStack(spacing: 10) {
                                Image(systemName: "folder.fill")
                                    .font(.system(size: 12))
                                    .foregroundColor(Theme.accent)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(mount.name)
                                        .font(.system(size: 15))
                                        .foregroundColor(Theme.textPrimary)
                                    Text("mount:\(mount.name)/…")
                                        .font(Theme.monoSmall)
                                        .foregroundColor(Theme.textTertiary)
                                }
                                Spacer(minLength: 8)
                                Button {
                                    removeMount(mount)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 16))
                                        .foregroundColor(Theme.textTertiary)
                                }
                                .buttonStyle(.plain)
                            }
                            .frame(minHeight: 44)
                        }
                    }
                }

            }
        }
    }

    // MARK: Agent 提示词

    private var agentCard: some View {
        SettingsCard(title: "Agent 提示词", icon: "text.quote") {
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    showPromptPage = true
                } label: {
                    SettingsNavRow(title: "系统提示词")
                }
                .buttonStyle(.plain)

            }
        }
    }

    // MARK: 诊断

    private var diagnosticCard: some View {
        SettingsCard(title: "诊断", icon: "stethoscope") {
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    showRunLog = true
                } label: {
                    SettingsNavRow(title: "运行日志", trailingDetail: "\(model.runLogLines.count) 行")
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: 扩展

    private var extensionCard: some View {
        SettingsCard(title: "扩展与数据", icon: "square.grid.2x2") {
            VStack(spacing: 0) {
                Button {
                    showPlugins = true
                } label: {
                    SettingsNavRow(title: "插件", detail: "\(PluginHost.shared.plugins.count) 个 .js 插件")
                }
                .buttonStyle(.plain)

                SettingsDivider()

                Button {
                    showWatch = true
                } label: {
                    SettingsNavRow(title: "屏幕识别")
                }
                .buttonStyle(.plain)

                SettingsDivider()

                Button {
                    showImport = true
                } label: {
                    SettingsNavRow(title: "导入对话", detail: "DeepSeek 导出包 zip")
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: 记忆与伴聊

    private var featureCard: some View {
        SettingsCard(title: "记忆与伴聊", icon: "brain.head.profile") {
            VStack(spacing: 0) {
                SettingsToggleRow(
                    title: "记忆注入",
                    note: "关掉后系统提示词里不再带记忆；已有记忆不会被删。",
                    isOn: Binding(
                        get: { model.memoryInjectionEnabled },
                        set: { model.memoryInjectionEnabled = $0 }
                    )
                )

                SettingsDivider()

                SettingsToggleRow(
                    title: "自动积累记忆",
                    note: "每轮对话结束后自动提炼；关掉后只保留手动记忆，不再新增。",
                    isOn: Binding(
                        get: { model.memoryAutoExtractEnabled },
                        set: { model.memoryAutoExtractEnabled = $0 }
                    )
                )

                SettingsDivider()

                Button {
                    showMemory = true
                } label: {
                    SettingsNavRow(
                        title: "记忆",
                        detail: "查看、停用或删除长期记忆",
                        trailingDetail: "\(memory.items.count) 条"
                    )
                }
                .buttonStyle(.plain)

                if let error = memory.errorText {
                    Text(error)
                        .font(.system(size: 11))
                        .foregroundColor(Theme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 8)
                }

                SettingsDivider()

                SettingsToggleRow(
                    title: "伴聊",
                    note: "到点由 App 主动发来一句；生成失败或为空就跳过，不会发模板文字。",
                    isOn: Binding(
                        get: { companion.enabled },
                        set: { companion.setEnabled($0) }
                    )
                )

                if companion.pendingCount > 0 {
                    Text("待发 \(companion.pendingCount) 条，到点以系统通知弹出。")
                        .font(.system(size: 11))
                        .foregroundColor(Theme.textTertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 6)
                }

                SettingsDivider()

                Button {
                    showAgentTeam = true
                } label: {
                    SettingsNavRow(
                        title: "智能体团队",
                        detail: "一个目标拆成多路子任务，并行跑"
                    )
                }
                .buttonStyle(.plain)

                SettingsDivider()

                Button {
                    showCompanionBoard = true
                } label: {
                    SettingsNavRow(
                        title: "伴聊记录",
                        detail: "看开关、下次唤醒和最近发出的消息",
                        trailingDetail: companion.pendingCount > 0 ? "待发 \(companion.pendingCount)" : nil
                    )
                }
                .buttonStyle(.plain)

                SettingsDivider()

                Button {
                    showMusic = true
                } label: {
                    SettingsNavRow(
                        title: "音乐",
                        detail: "在线解析需要网易云 cookie，多数歌会失败；推荐导入本地文件",
                        trailingDetail: MusicService.shared.current?.title
                    )
                }
                .buttonStyle(.plain)

                SettingsDivider()

                Button {
                    showDirector = true
                } label: {
                    SettingsNavRow(title: "导演", detail: "角色扮演与 AI 导演")
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: 关于

    private var aboutCard: some View {
        SettingsCard(title: "关于", icon: "info.circle") {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Text("DSH for iPad")
                        .font(.system(size: 15))
                        .foregroundColor(Theme.textPrimary)
                    Spacer(minLength: 8)
                    Text(appVersion)
                        .font(Theme.monoSmall)
                        .monospacedDigit()
                        .foregroundColor(Theme.textSecondary)
                }
                .frame(minHeight: 44)
            }
        }
    }

    // MARK: 计算属性与动作

    private var modelDisplayName: String {
        if let option = model.availableModels.first(where: { $0.id == model.model }) {
            return option.name
        }
        return model.model.isEmpty ? "未选择" : model.model
    }

    private var effortIndex: Int {
        MessagesAPI.efforts.firstIndex(of: model.reasoningEffort) ?? 1
    }

    private var glassStyleIndex: Int {
        glass.settings.isLiquid ? 1 : 0
    }

    private var overrideIsActive: Bool {
        !model.systemPromptOverride.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var overrideCharacterCount: Int {
        model.systemPromptOverride.trimmingCharacters(in: .whitespacesAndNewlines).count
    }

    private var appVersion: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    private func tokenCountText(_ value: Int) -> String {
        if value >= 1_000_000 {
            return String(format: "%.2fM", Double(value) / 1_000_000)
        }
        if value >= 1000 {
            return String(format: "%.1fk", Double(value) / 1000)
        }
        return "\(value)"
    }

    private func removeMount(_ mount: MountedFolder) {
        try? MountStore.shared.remove(id: mount.id)
        mounts = MountStore.shared.mounts
        model.mountsVersion += 1
    }
}

// MARK: - 液态玻璃设置

struct GlassSettingsPage: View {
    @Environment(\.dshDismiss) private var dismiss
    @ObservedObject private var glass = GlassStore.shared

    var body: some View {
        ZStack {
            SettingsBackdrop()

            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    backButton
                    Text("玻璃")
                        .font(Theme.title(28))
                        .foregroundColor(Theme.textPrimary)
                    Spacer(minLength: 8)
                }
                .padding(.horizontal, 16)
                .padding(.top, 16)
                .padding(.bottom, 10)

                ScrollView(showsIndicators: false) {
                    VStack(spacing: 12) {
                        previewCard
                        styleCard
                        // 折射和模糊只属于液态玻璃；模糊风格没有这些参数，整段收起来。
                        if glass.settings.isLiquid {
                            tuningCard
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 40)
                }
            }
        }
        .preferredColorScheme(.dark)
        // 页面自带壁纸，导航栏别再画一条材质背景。
        .toolbarBackground(.hidden, for: .navigationBar)
    }

    private var backButton: some View {
        Button {
            dismiss()
        } label: {
            Image(systemName: "chevron.left")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(Theme.textPrimary)
                .frame(width: 34, height: 34)
                .background(Circle().fill(Color.white.opacity(0.08)))
                .overlay(Circle().strokeBorder(Color.white.opacity(0.10), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private var previewCard: some View {
        SettingsCard(title: "实时预览", icon: "eye") {
            GlassPreviewPanel(texture: LiquidGlassPreviewTexture.shared)
                .frame(height: 180)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }

    private var styleCard: some View {
        SettingsCard(title: "风格", icon: "circle.lefthalf.filled") {
            VStack(alignment: .leading, spacing: 10) {
                SettingsPillRow(
                    options: ["模糊", "液态玻璃"],
                    selectedIndex: styleIndex
                ) { index in
                    glass.update { settings in
                        settings.style = index == 1 ? "liquid" : "legacy"
                    }
                }


            }
        }
    }

    private var tuningCard: some View {
        SettingsCard(title: "细节", icon: "dial.medium") {
            VStack(spacing: 0) {
                SettingsSliderRow(
                    title: "折射",
                    valueText: "\(Int((glass.settings.refraction * 100).rounded()))%",
                    value: Binding(
                        get: { glass.settings.refraction },
                        set: { value in
                            glass.update { settings in
                                settings.refraction = value
                            }
                        }
                    )
                )

                SettingsDivider()

                SettingsSliderRow(
                    title: "模糊程度",
                    valueText: "\(Int((glass.settings.blurAmount * 100).rounded()))%",
                    value: Binding(
                        get: { glass.settings.blurAmount },
                        set: { value in
                            glass.update { settings in
                                settings.blurAmount = value
                            }
                        }
                    )
                )
            }
        }
    }

    private var styleIndex: Int {
        glass.settings.isLiquid ? 1 : 0
    }
}

/// 预览面板：故意画两团相邻色相的光斑，玻璃得有东西可折射才看得出材质。
private struct GlassPreviewPanel: View {
    /// 预览卡的折射源，见 LiquidGlassPreviewTexture。
    let texture: UIImage?

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.05, green: 0.07, blue: 0.13),
                    Color(red: 0.10, green: 0.07, blue: 0.17)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            Circle()
                .fill(Theme.accent.opacity(0.60))
                .frame(width: 200, height: 200)
                .blur(radius: 60)
                .offset(x: -120, y: -46)

            Circle()
                .fill(Color(red: 0.38, green: 0.84, blue: 0.88).opacity(0.34))
                .frame(width: 170, height: 170)
                .blur(radius: 55)
                .offset(x: 130, y: 52)

            VStack(spacing: 4) {
                Text("示例卡")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Theme.textPrimary)
                Text("120 × 72")
                    .font(.system(size: 10))
                    .foregroundColor(Theme.textTertiary)
            }
            .frame(width: 120, height: 72)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .dshGlass(radius: 14, image: texture)
        }
        .clipped()
    }
}

/// 预览卡的折射源。
///
/// 设置页背后没有真壁纸，玻璃拿不到背景图时折射只能归零 —— 折射滑杆拖了没反应，又成假玻璃了。
/// 这里用 CoreGraphics 画一张和预览面板同款的渐变 + 光斑，专门喂给预览卡。
private enum LiquidGlassPreviewTexture {
    /// 只画一次：滑杆每次变化都重画一张位图没必要。
    static let shared: UIImage? = make()

    private static func make() -> UIImage? {
        let width = 360
        let height = 180
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil,
                                  width: width,
                                  height: height,
                                  bitsPerComponent: 8,
                                  bytesPerRow: 0,
                                  space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return nil
        }
        let rect = CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height))
        ctx.clip(to: rect)

        let top = color(0.05, 0.07, 0.13, 1.0, space)
        let bottom = color(0.10, 0.07, 0.17, 1.0, space)
        if let gradient = CGGradient(colorsSpace: space, colors: [top, bottom] as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(gradient,
                                   start: CGPoint(x: 0, y: rect.height),
                                   end: CGPoint(x: rect.width, y: 0),
                                   options: [])
        }

        drawBlob(ctx, center: CGPoint(x: 96, y: 118), radius: 104, red: 0.42, green: 0.55, blue: 1.0, alpha: 0.60, space: space)
        drawBlob(ctx, center: CGPoint(x: 268, y: 64), radius: 88, red: 0.38, green: 0.84, blue: 0.88, alpha: 0.34, space: space)

        guard let cgImage = ctx.makeImage() else { return nil }
        return UIImage(cgImage: cgImage)
    }

    private static func drawBlob(_ ctx: CGContext,
                                 center: CGPoint,
                                 radius: CGFloat,
                                 red: CGFloat,
                                 green: CGFloat,
                                 blue: CGFloat,
                                 alpha: CGFloat,
                                 space: CGColorSpace) {
        // 外圈用同色的 alpha=0，别用透明黑 —— 那会在光斑边缘压出一圈脏灰。
        let core = color(red, green, blue, alpha, space)
        let edge = color(red, green, blue, 0.0, space)
        guard let gradient = CGGradient(colorsSpace: space, colors: [core, edge] as CFArray, locations: [0, 1]) else {
            return
        }
        ctx.drawRadialGradient(gradient,
                               startCenter: center,
                               startRadius: 0,
                               endCenter: center,
                               endRadius: radius,
                               options: [])
    }

    private static func color(_ red: CGFloat,
                              _ green: CGFloat,
                              _ blue: CGFloat,
                              _ alpha: CGFloat,
                              _ space: CGColorSpace) -> CGColor {
        CGColor(colorSpace: space, components: [red, green, blue, alpha]) ?? CGColor(gray: 0, alpha: alpha)
    }
}

// MARK: - 系统提示词

struct SystemPromptPage: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dshDismiss) private var dismiss

    @State private var savedHint = false
    @State private var copiedHint = false
    @State private var resetHint = false

    var body: some View {
        ZStack {
            SettingsBackdrop()

            VStack(spacing: 0) {
                header

                ScrollView(showsIndicators: false) {
                    VStack(spacing: 12) {
                        editorCard
                        effectiveCard
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 40)
                }
            }
        }
        .preferredColorScheme(.dark)
        // 页面自带壁纸，导航栏别再画一条材质背景。
        .toolbarBackground(.hidden, for: .navigationBar)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(Theme.textPrimary)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Color.white.opacity(0.08)))
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.10), lineWidth: 1))
            }
            .buttonStyle(.plain)

            Text("Agent 提示词")
                .font(Theme.title(24))
                .foregroundColor(Theme.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)

            Spacer(minLength: 6)

            Button {
                copyPrompt()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: copiedHint ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 11, weight: .semibold))
                    Text(copiedHint ? "已复制" : "复制")
                        .font(.system(size: 13, weight: .medium))
                }
                .foregroundColor(Theme.textPrimary)
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .background(Capsule().fill(Color.white.opacity(0.08)))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.10), lineWidth: 1))
            }
            .buttonStyle(.plain)

            Button {
                resetPrompt()
            } label: {
                Text(resetHint ? "已恢复" : "恢复默认")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(overrideIsActive ? Theme.warning : Theme.textTertiary)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(Color.white.opacity(0.06)))
            }
            .buttonStyle(.plain)
            .disabled(!overrideIsActive)
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 10)
    }

    private var editorCard: some View {
        SettingsCard(title: "自定义提示词", icon: "square.and.pencil") {
            VStack(alignment: .leading, spacing: 10) {
                TextEditor(text: $model.systemPromptOverride)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundColor(Theme.textPrimary)
                    .scrollContentBackground(.hidden)
                    .padding(10)
                    .frame(height: 190)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color.black.opacity(0.30))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                    )
                    .disableAutocorrection(true)
                    .autocapitalization(.none)

                HStack(spacing: 8) {
                    Spacer(minLength: 6)

                    Button {
                        savePrompt()
                    } label: {
                        Text(savedHint ? "已保存" : "保存")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(Theme.bg)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(savedHint ? Theme.success : Theme.accent))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var effectiveCard: some View {
        SettingsCard(title: "当前生效的完整提示词", icon: "doc.plaintext") {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("\(effectivePrompt.count) 字")
                        .font(Theme.monoSmall)
                        .monospacedDigit()
                        .foregroundColor(Theme.textTertiary)
                    Spacer(minLength: 8)
                }

                Text(effectivePrompt)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(Theme.textSecondary)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color.black.opacity(0.34))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                    )
            }
        }
    }

    private var effectivePrompt: String {
        model.systemPrompt(sessionID: model.currentSessionID)
    }

    private var overrideIsActive: Bool {
        !model.systemPromptOverride.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var overrideCharacterCount: Int {
        model.systemPromptOverride.trimmingCharacters(in: .whitespacesAndNewlines).count
    }

    private func savePrompt() {
        UserDefaults.standard.set(model.systemPromptOverride, forKey: AppModel.systemPromptKey)
        savedHint = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            savedHint = false
        }
    }

    private func copyPrompt() {
        UIPasteboard.general.string = effectivePrompt
        copiedHint = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            copiedHint = false
        }
    }

    private func resetPrompt() {
        model.systemPromptOverride = ""
        UserDefaults.standard.removeObject(forKey: AppModel.systemPromptKey)
        resetHint = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            resetHint = false
        }
    }
}

// MARK: - 连接设置

struct ConnectionSettingsPage: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dshDismiss) private var dismiss

    @State private var showKey = false
    @State private var savedHint = false
    @State private var keyError: String?

    var body: some View {
        ZStack {
            SettingsBackdrop()

            VStack(spacing: 0) {
                header

                ScrollView(showsIndicators: false) {
                    VStack(spacing: 12) {
                        connectionCard
                        keyCard
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 40)
                }
            }
        }
        .preferredColorScheme(.dark)
        // 页面自带壁纸，导航栏别再画一条材质背景。
        .toolbarBackground(.hidden, for: .navigationBar)
        .alert("API key 没存上", isPresented: keyErrorBinding) {
            Button("好", role: .cancel) {
                keyError = nil
            }
        } message: {
            Text(keyError ?? "")
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(Theme.textPrimary)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Color.white.opacity(0.08)))
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.10), lineWidth: 1))
            }
            .buttonStyle(.plain)

            Text("连接")
                .font(Theme.title(28))
                .foregroundColor(Theme.textPrimary)
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 10)
    }

    private var connectionCard: some View {
        SettingsCard(title: "端点", icon: "network") {
            VStack(spacing: 0) {
                SettingsRow(title: "Base URL") {
                    EmptyView()
                }

                TextField("https://api.deepseek.com/anthropic", text: $model.baseURL)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundColor(Theme.textPrimary)
                    .keyboardType(.URL)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                    .dshFieldChrome()
                    .padding(.vertical, 10)

                SettingsDivider()

                SettingsRow(title: "默认模型") {
                    Text(modelDisplayName)
                        .font(.system(size: 13))
                        .foregroundColor(Theme.textSecondary)
                        .lineLimit(1)
                }
            }
        }
    }

    private var keyCard: some View {
        SettingsCard(title: "API key", icon: "key") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    if showKey {
                        TextField("sk-…", text: $model.apiKey)
                            .font(.system(size: 13, design: .monospaced))
                            .autocapitalization(.none)
                            .disableAutocorrection(true)
                            .dshFieldChrome()
                    } else {
                        SecureField("sk-…", text: $model.apiKey)
                            .font(.system(size: 13, design: .monospaced))
                            .dshFieldChrome()
                    }

                    Button {
                        showKey.toggle()
                    } label: {
                        Image(systemName: showKey ? "eye.slash" : "eye")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(Theme.textSecondary)
                            .frame(width: 38, height: 38)
                            .background(Circle().fill(Color.white.opacity(0.07)))
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    saveConnection()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: savedHint ? "checkmark" : "tray.and.arrow.down")
                            .font(.system(size: 13, weight: .semibold))
                        Text(savedHint ? "已保存" : "保存连接设置")
                            .font(.system(size: 14, weight: .semibold))
                    }
                    .foregroundColor(Theme.bg)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(Capsule().fill(savedHint ? Theme.success : Theme.accent))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var modelDisplayName: String {
        if let option = model.availableModels.first(where: { $0.id == model.model }) {
            return option.name
        }
        return model.model.isEmpty ? "未选择" : model.model
    }

    private var keyErrorBinding: Binding<Bool> {
        Binding(
            get: { keyError != nil },
            set: { presented in
                if !presented { keyError = nil }
            }
        )
    }

    private func saveConnection() {
        if Keychain.saveAPIKey(model.apiKey) {
            savedHint = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                savedHint = false
            }
        } else {
            keyError = "钥匙串写入失败，key 没存上。重新签名后再试。"
        }
    }
}

// MARK: - 运行日志

struct RunLogView: View {
    @ObservedObject var model: AppModel
    @Environment(\.dshDismiss) private var dismiss

    var body: some View {
        NavigationView {
            AppBackdrop {
                ScrollView {
                    Text(model.runLogLines.isEmpty ? "还没有日志。" : model.runLogLines.joined(separator: "\n"))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(Theme.textSecondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                }
            }
            .navigationTitle("运行日志")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    HStack(spacing: 12) {
                        Button("复制全部") {
                            UIPasteboard.general.string = model.runLogLines.joined(separator: "\n")
                        }
                        Button("清空") {
                            model.clearRunLog()
                        }
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}

// MARK: - 设置页背景

/// 设置页是 fullScreenCover，不能复用主界面的 WallpaperBackground ——
/// 那会再起一份视频 / 网页渲染层。这里传入壁纸设置里的模糊 / 压暗，
/// 静态底本身由 `AppBackdrop` 画，全 App 共用同一套几何参数和回退渐变。
private struct SettingsBackdrop: View {
    @ObservedObject private var store = WallpaperStore.shared

    var body: some View {
        AppBackdrop(dim: store.settings.dim, blur: store.settings.blur) {
            EmptyView()
        }
    }
}

// MARK: - 卡片与行

/// 设置卡片。ImportView 也在用：默认没有标题，内容原样放进来。
struct SettingsCard<Content: View>: View {
    private let title: String?
    private let icon: String?
    private let content: Content

    init(title: String? = nil, icon: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.icon = icon
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title = title {
                HStack(spacing: 8) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(Theme.textSecondary)
                    Spacer(minLength: 8)
                    if let icon = icon {
                        Image(systemName: icon)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(Theme.textTertiary)
                    }
                }
                .padding(.bottom, 12)
            }

            content
        }
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dshGlass(radius: 22)
    }
}

/// 旧设置页遗留的分组标题，ImportView 还在用。保持签名不变。
struct SettingsSection<Content: View>: View {
    private let title: String
    private let note: String?
    private let content: Content

    init(title: String, note: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.note = note
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Theme.textSecondary)
                if let note = note {
                    Text(note)
                        .font(.system(size: 11))
                        .foregroundColor(Theme.textTertiary)
                }
            }
            .padding(.horizontal, 4)

            content
        }
    }
}

struct SettingsDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color.white.opacity(0.06))
            .frame(height: 1)
    }
}

struct SettingsNavRow: View {
    let title: String
    var detail: String? = nil
    var trailingDetail: String? = nil

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 15))
                    .foregroundColor(Theme.textPrimary)
                if let detail = detail {
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundColor(Theme.textTertiary)
                        .lineSpacing(3)
                        .multilineTextAlignment(.leading)
                }
            }
            Spacer(minLength: 8)
            if let trailingDetail = trailingDetail {
                Text(trailingDetail)
                    .font(.system(size: 12))
                    .foregroundColor(Theme.textTertiary)
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(Theme.textTertiary)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

struct SettingsRow<Trailing: View>: View {
    private let title: String
    private let note: String?
    private let trailing: Trailing

    init(title: String, note: String? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.note = note
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 15))
                    .foregroundColor(Theme.textPrimary)
                if let note = note {
                    Text(note)
                        .font(.system(size: 12))
                        .foregroundColor(Theme.textTertiary)
                        .lineSpacing(3)
                        .multilineTextAlignment(.leading)
                }
            }
            Spacer(minLength: 8)
            trailing
        }
        .frame(minHeight: 44)
        .padding(.vertical, 2)
    }
}

struct SettingsToggleRow: View {
    let title: String
    var note: String? = nil
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 15))
                    .foregroundColor(Theme.textPrimary)
                if let note = note {
                    Text(note)
                        .font(.system(size: 12))
                        .foregroundColor(Theme.textTertiary)
                        .lineSpacing(3)
                }
            }
            Spacer(minLength: 8)
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .tint(Theme.accent)
        }
        .frame(minHeight: 44)
    }
}

struct SettingsSliderRow: View {
    let title: String
    let valueText: String
    @Binding var value: Double
    var range: ClosedRange<Double> = 0...1
    var step: Double = 0.01

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(title)
                    .font(.system(size: 15))
                    .foregroundColor(Theme.textPrimary)
                Spacer(minLength: 8)
                Text(valueText)
                    .font(.system(size: 13))
                    .monospacedDigit()
                    .foregroundColor(Theme.textSecondary)
            }
            .frame(minHeight: 30)

            Slider(value: $value, in: range, step: step)
                .tint(Theme.accent)
                .padding(.top, 2)
        }
        .frame(minHeight: 44)
        .padding(.vertical, 4)
    }
}

/// 胶囊选项行。title 可以不给，直接嵌在卡片里当一排开关。
struct SettingsPillRow: View {
    private let title: String?
    private let options: [String]
    private let selectedIndex: Int
    private let onSelect: (Int) -> Void

    init(
        title: String? = nil,
        options: [String],
        selectedIndex: Int,
        onSelect: @escaping (Int) -> Void
    ) {
        self.title = title
        self.options = options
        self.selectedIndex = selectedIndex
        self.onSelect = onSelect
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title = title {
                Text(title)
                    .font(.system(size: 15))
                    .foregroundColor(Theme.textPrimary)
            }

            HStack(spacing: 8) {
                ForEach(options.indices, id: \.self) { index in
                    Button {
                        onSelect(index)
                    } label: {
                        Text(options[index])
                            .font(.system(size: 13, weight: index == selectedIndex ? .semibold : .regular))
                            .foregroundColor(index == selectedIndex ? Theme.bg : Theme.textSecondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(
                                Capsule().fill(
                                    index == selectedIndex
                                        ? Theme.accent
                                        : Color.white.opacity(0.07)
                                )
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(minHeight: 44)
    }
}

// MARK: - 添加外部文件夹

/// 「添加外部文件夹」自己管选择器和反馈。
///
/// 设置页的 mounts 列表挂在父视图的 @State 上，这里只负责加书签、
/// 抬 `mountsVersion` 让父视图重新读 MountStore，然后把自己这一行的
/// 成功 / 失败原因显示出来 —— 不能静默。
private struct ExternalFolderRow: View {
    @EnvironmentObject private var model: AppModel
    @State private var busy = false
    @State private var note: String?
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                pickFolder()
            } label: {
                SettingsNavRow(
                    title: "添加外部文件夹",
                    detail: "选一个文件夹并授权，之后用 mount:文件夹名/… 访问",
                    trailingDetail: busy ? "授权中" : nil
                )
            }
            .buttonStyle(.plain)
            .disabled(busy)

            if let note = note {
                Text(note)
                    .font(.system(size: 11))
                    .foregroundColor(failed ? Theme.danger : Theme.textTertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
            }
        }
    }

    private func pickFolder() {
        note = nil
        FilePick.folder { url in
            guard let url = url else {
                failed = false
                note = "已取消选择，没有添加文件夹。"
                return
            }

            busy = true
            failed = false
            note = "正在授权「\(url.lastPathComponent)」…"

            DispatchQueue.global(qos: .userInitiated).async {
                let outcome: Result<MountedFolder, Error> = Result { try MountStore.shared.add(url: url) }
                DispatchQueue.main.async {
                    busy = false
                    switch outcome {
                    case .success(let mount):
                        model.mountsVersion += 1
                        failed = false
                        note = "已添加外部文件夹：\(mount.name)"
                        model.toast = "已授权文件夹：\(mount.name)"
                    case .failure(let error):
                        failed = true
                        note = "添加失败：\(mountErrorText(error))"
                    }
                }
            }
        }
    }

    private func mountErrorText(_ error: Error) -> String {
        if let localized = error as? LocalizedError,
           let description = localized.errorDescription,
           !description.isEmpty {
            return description
        }
        let nsError = error as NSError
        if nsError.localizedDescription.isEmpty {
            return "未知错误（\(nsError.domain) \(nsError.code)）"
        }
        return "\(nsError.localizedDescription)（错误码 \(nsError.code)）"
    }
}
