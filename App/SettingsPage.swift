import SwiftUI
import UIKit

// 设置页按聊天页的结构做：壁纸打底，上面浮一层玻璃卡片。
// 不用 Form —— Form 在深色壁纸上是整片死黑，分组和行距也压不住。

// MARK: - 设置首页

struct SettingsPage: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var glass = GlassStore.shared

    @State private var showConnection = false
    @State private var showGlassPage = false
    @State private var showPromptPage = false
    @State private var showWallpaper = false
    @State private var showPlugins = false
    @State private var showWatch = false
    @State private var showImport = false
    @State private var showRunLog = false
    @State private var showCustomWallpaper = false
    @State private var customWallpaperPrompt = ""
    @State private var mounts: [MountedFolder] = []

    var body: some View {
        ZStack {
            SettingsBackdrop()

            VStack(spacing: 0) {
                header

                ScrollView(showsIndicators: false) {
                    VStack(spacing: 16) {
                        overviewCard
                        modelCard
                        runCard
                        appearanceCard
                        glassCard
                        fileCard
                        agentCard
                        diagnosticCard
                        extensionCard
                        aboutCard
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 4)
                    .padding(.bottom, 44)
                }
            }
        }
        .preferredColorScheme(.dark)
        .fullScreenCover(isPresented: $showConnection) {
            ConnectionSettingsPage()
                .environmentObject(model)
                .preferredColorScheme(.dark)
        }
        .fullScreenCover(isPresented: $showGlassPage) {
            GlassSettingsPage()
                .preferredColorScheme(.dark)
        }
        .fullScreenCover(isPresented: $showPromptPage) {
            SystemPromptPage()
                .environmentObject(model)
                .preferredColorScheme(.dark)
        }
        .sheet(isPresented: $showWallpaper) {
            WallpaperPickerView(onCustomPrompt: { prompt in
                showWallpaper = false
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 320_000_000)
                    model.startCustomWallpaper(prompt: prompt)
                }
            })
            .preferredColorScheme(.dark)
        }
        .sheet(isPresented: $showPlugins) {
            NavigationView {
                PluginListView(host: PluginHost.shared)
            }
            .preferredColorScheme(.dark)
        }
        .sheet(isPresented: $showWatch) {
            WatchView()
                .preferredColorScheme(.dark)
        }
        .sheet(isPresented: $showImport) {
            ImportView()
                .environmentObject(model)
                .preferredColorScheme(.dark)
        }
        .sheet(isPresented: $showRunLog) {
            RunLogView(model: model)
                .preferredColorScheme(.dark)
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
        } message: {
            Text("会先存成一张新壁纸，不覆盖现在的。")
        }
        .onAppear {
            mounts = MountStore.shared.mounts
        }
        .onChange(of: model.mountsVersion) { _ in
            mounts = MountStore.shared.mounts
        }
    }

    // MARK: 顶部

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("设置")
                    .font(Theme.title(28))
                    .foregroundColor(Theme.textPrimary)
                Text("本机执行 · 云端推理")
                    .font(.system(size: 11))
                    .foregroundColor(Theme.textTertiary)
            }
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
        .padding(.horizontal, 24)
        .padding(.top, 18)
        .padding(.bottom, 14)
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
                    SettingsNavRow(title: "连接与 key", detail: "换端点、换模型、存 API key")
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
                    SettingsRow(title: "模型", note: "点一下切换") {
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
                    VStack(alignment: .leading, spacing: 3) {
                        Text("单次最多轮数")
                            .font(.system(size: 15))
                            .foregroundColor(Theme.textPrimary)
                        Text("一次任务里模型最多跑几轮工具，4–80")
                            .font(.system(size: 12))
                            .foregroundColor(Theme.textTertiary)
                            .lineSpacing(3)
                    }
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

                SettingsToggleRow(
                    title: "开跑前提醒",
                    note: "工作模式下每次任务第一次运行时弹一次",
                    isOn: $model.warnBeforeRun
                )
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
                    SettingsNavRow(title: "壁纸", detail: "照片 · 视频 · 网页")
                }
                .buttonStyle(.plain)

                SettingsDivider()

                Button {
                    showCustomWallpaper = true
                } label: {
                    SettingsNavRow(title: "生成自定义壁纸", detail: "用一句话描述，云端生成")
                }
                .buttonStyle(.plain)
            }
        }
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

                Text(glass.settings.styleSummary)
                    .font(.system(size: 12))
                    .foregroundColor(Theme.textTertiary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 10)

                SettingsDivider()
                    .padding(.vertical, 12)

                Button {
                    showGlassPage = true
                } label: {
                    SettingsNavRow(
                        title: "玻璃设置",
                        detail: glass.settings.isLiquid ? "预览 · 强度 · 厚度 · 色调" : "预览与风格切换"
                    )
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

                Button {
                    model.pickerRequest = .folders
                } label: {
                    SettingsNavRow(title: "添加外部文件夹", detail: "挂载到工作区，按需读写")
                }
                .buttonStyle(.plain)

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

                Text("iOS 没有 shell，App 只能读写自己沙盒里的文件。外部文件夹要你亲手授权。")
                    .font(.system(size: 12))
                    .foregroundColor(Theme.textTertiary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 10)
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
                    SettingsNavRow(
                        title: "系统提示词",
                        detail: overrideIsActive ? "自定义 · \(overrideCharacterCount) 字" : "内置"
                    )
                }
                .buttonStyle(.plain)

                Text("留空就用内置那两套（工作 / 闲聊）。自定义内容会追加在内置提示词前面；点进去能看到当前真正发出去的完整版本。")
                    .font(.system(size: 12))
                    .foregroundColor(Theme.textTertiary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 10)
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
                    SettingsNavRow(title: "运行日志", detail: "\(model.runLogLines.count) 行")
                }
                .buttonStyle(.plain)

                Text("工具调用、文件读写、失败原因都记在这里。出问题时先看它。")
                    .font(.system(size: 12))
                    .foregroundColor(Theme.textTertiary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 10)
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
                    SettingsNavRow(title: "屏幕识别", detail: "把看到的画面交给模型")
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

                SettingsDivider()

                Text("模型跑在 DeepSeek 云端，工具和文件在本机执行。iOS 没有 shell，也不能读写别的 App 的私有目录。")
                    .font(.system(size: 12))
                    .foregroundColor(Theme.textTertiary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 12)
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
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var glass = GlassStore.shared

    private let thicknessValues: [Double] = [6, 18, 32]
    private let tintNames: [String] = ["neutral", "blue", "warm", "cool"]
    private let tintTitles: [String] = ["中性", "蓝", "暖", "冷"]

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
                .padding(.horizontal, 24)
                .padding(.top, 18)
                .padding(.bottom, 14)

                ScrollView(showsIndicators: false) {
                    VStack(spacing: 16) {
                        previewCard
                        styleCard
                        // 档位和细节只属于液态玻璃；模糊风格没有这些参数，整段收起来。
                        if glass.settings.isLiquid {
                            modeCard
                            tuningCard
                        }
                        noteCard
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 44)
                }
            }
        }
        .preferredColorScheme(.dark)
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
            GlassPreviewPanel()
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

                Text(glass.settings.styleSummary)
                    .font(.system(size: 12))
                    .foregroundColor(Theme.textTertiary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var modeCard: some View {
        SettingsCard(title: "档位", icon: "square.stack.3d.up") {
            VStack(alignment: .leading, spacing: 10) {
                SettingsPillRow(
                    options: GlassMode.allCases.map { $0.title },
                    selectedIndex: modeIndex
                ) { index in
                    glass.update { settings in
                        settings.mode = GlassMode.allCases[index]
                    }
                }

                Text(glass.settings.mode.summary)
                    .font(.system(size: 12))
                    .foregroundColor(Theme.textTertiary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var tuningCard: some View {
        SettingsCard(title: "细节", icon: "dial.medium") {
            VStack(spacing: 0) {
                SettingsSliderRow(
                    title: "强度",
                    valueText: "\(Int((glass.settings.strength * 100).rounded()))%",
                    value: Binding(
                        get: { glass.settings.strength },
                        set: { value in
                            glass.update { settings in
                                settings.strength = value
                            }
                        }
                    )
                )

                SettingsDivider()

                SettingsPillRow(
                    title: "材质厚度",
                    options: ["薄", "中", "厚"],
                    selectedIndex: thicknessIndex
                ) { index in
                    glass.update { settings in
                        settings.blur = thicknessValues[index]
                    }
                }
                .padding(.vertical, 12)

                SettingsDivider()

                SettingsPillRow(
                    title: "色调",
                    options: tintTitles,
                    selectedIndex: tintIndex
                ) { index in
                    glass.update { settings in
                        settings.tint = tintNames[index]
                    }
                }
                .padding(.vertical, 12)

                SettingsDivider()

                SettingsSliderRow(
                    title: "染色浓度",
                    valueText: "\(Int((glass.settings.tintAmount * 100).rounded()))%",
                    value: Binding(
                        get: { glass.settings.tintAmount },
                        set: { value in
                            glass.update { settings in
                                settings.tintAmount = value
                            }
                        }
                    ),
                    range: 0...0.3,
                    step: 0.01
                )
            }
        }
    }

    private var noteCard: some View {
        SettingsCard(title: "它是怎么算的", icon: "info.circle") {
            Text("「模糊」是系统 Material 做的一层背景模糊，加一道白边，只有「卡片不透明度」能调 —— 那一行在设置首页的「外观」里。\n\n「液态玻璃」沿用四层渲染：强度同时压材质浓度和高光，厚度在系统四档 Material 之间切换，色调是一层很淡的染色。系统没有可调的 UIBlurEffect 半径，所以「厚度」只是换档。\n\n改完立刻生效，设置页和主界面的卡片会一起变。")
                .font(.system(size: 12))
                .foregroundColor(Theme.textTertiary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var styleIndex: Int {
        glass.settings.isLiquid ? 1 : 0
    }

    private var modeIndex: Int {
        GlassMode.allCases.firstIndex(of: glass.settings.mode) ?? 1
    }

    private var thicknessIndex: Int {
        if glass.settings.blur < 10 { return 0 }
        if glass.settings.blur < 22 { return 1 }
        return 2
    }

    private var tintIndex: Int {
        tintNames.firstIndex(of: glass.settings.tint) ?? 0
    }
}

/// 预览面板：故意画两团相邻色相的光斑，玻璃得有东西可折射才看得出材质。
private struct GlassPreviewPanel: View {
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
            .dshGlass(radius: 14)
        }
        .clipped()
    }
}

// MARK: - 系统提示词

struct SystemPromptPage: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var savedHint = false
    @State private var copiedHint = false
    @State private var resetHint = false

    var body: some View {
        ZStack {
            SettingsBackdrop()

            VStack(spacing: 0) {
                header

                ScrollView(showsIndicators: false) {
                    VStack(spacing: 16) {
                        editorCard
                        effectiveCard
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 44)
                }
            }
        }
        .preferredColorScheme(.dark)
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
        .padding(.horizontal, 24)
        .padding(.top, 18)
        .padding(.bottom, 14)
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
                    Text(overrideIsActive ? "\(overrideCharacterCount) 字 · 保存后下次启动还生效" : "留空 = 只用内置提示词")
                        .font(.system(size: 11))
                        .foregroundColor(Theme.textTertiary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)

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
                    Text("只读 · 每次请求都用这一版")
                        .font(.system(size: 11))
                        .foregroundColor(Theme.textTertiary)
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
    @Environment(\.dismiss) private var dismiss

    @State private var showKey = false
    @State private var savedHint = false
    @State private var keyError: String?

    var body: some View {
        ZStack {
            SettingsBackdrop()

            VStack(spacing: 0) {
                header

                ScrollView(showsIndicators: false) {
                    VStack(spacing: 16) {
                        connectionCard
                        keyCard
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 44)
                }
            }
        }
        .preferredColorScheme(.dark)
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
        .padding(.horizontal, 24)
        .padding(.top, 18)
        .padding(.bottom, 14)
    }

    private var connectionCard: some View {
        SettingsCard(title: "端点", icon: "network") {
            VStack(spacing: 0) {
                SettingsRow(title: "Base URL", note: "Anthropic 兼容端点，末尾不要带 /v1") {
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

                Text("deepseek.com 的 token 全是小写，别写成 DeepSeek.com。")
                    .font(.system(size: 11))
                    .foregroundColor(Theme.textTertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 10)

                SettingsDivider()

                SettingsRow(title: "默认模型", note: "新会话默认用它，单条会话还能单独切") {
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

                Text("key 存在系统钥匙串里，不写日志、不进对话。保存后立刻用于下一次请求。")
                    .font(.system(size: 11))
                    .foregroundColor(Theme.textTertiary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)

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
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            ZStack {
                Theme.bg.ignoresSafeArea()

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
/// 那会再起一份视频 / 网页渲染层。这里只画一张静态底：
/// 有静态壁纸就模糊铺上去，是视频或网页壁纸就退回渐变 + 两团光。
private struct SettingsBackdrop: View {
    @ObservedObject private var store = WallpaperStore.shared

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Theme.bg

                if !store.settings.hasVideo && !store.settings.hasHTML, let image = store.image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .blur(radius: max(16, min(40, store.settings.blur * 2)))
                        .overlay(
                            Theme.bg.opacity(min(0.75, max(0.45, store.settings.dim + 0.2)))
                        )
                } else {
                    Theme.bgGradient

                    Circle()
                        .fill(Theme.accent.opacity(0.28))
                        .frame(width: geo.size.width * 0.8, height: geo.size.width * 0.8)
                        .blur(radius: 110)
                        .offset(x: -geo.size.width * 0.28, y: -geo.size.height * 0.22)

                    Circle()
                        .fill(Color(red: 0.38, green: 0.84, blue: 0.88).opacity(0.14))
                        .frame(width: geo.size.width * 0.6, height: geo.size.width * 0.6)
                        .blur(radius: 100)
                        .offset(x: geo.size.width * 0.32, y: geo.size.height * 0.24)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
        .ignoresSafeArea()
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
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dshGlass(radius: 24)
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
