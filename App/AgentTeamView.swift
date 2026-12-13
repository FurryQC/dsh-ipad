import Foundation
import SwiftUI

/// 智能体团队：一个总目标拆成多路子任务并行跑，最后汇总。
/// 参数由外部传入，不直接读 AppModel，方便从设置页、聊天页或调试入口挂进来。
struct AgentTeamView: View {
    var apiKey: String
    var baseURL: String
    var model: String

    @Environment(\.dshDismiss) private var dismiss
    @EnvironmentObject private var appModel: AppModel
    // 单例：关掉页面后 runner 还活着，重新打开仍能看到（并从磁盘恢复）上一次结果。
    @ObservedObject private var runner = AgentTeamRunner.shared
    @ObservedObject private var wallpaper = WallpaperStore.shared

    @State private var goal = ""
    @State private var expanded: Set<String> = []
    @State private var startedAt: Date?
    @State private var finishedElapsed: TimeInterval = 0
    @State private var sentToChat = false

    init(apiKey: String, baseURL: String, model: String) {
        self.apiKey = apiKey
        self.baseURL = baseURL
        self.model = model
    }

    var body: some View {
        AppBackdrop(dim: wallpaper.settings.dim, blur: wallpaper.settings.blur) {
            VStack(spacing: 0) {
                header

                ScrollView(showsIndicators: false) {
                    VStack(spacing: 12) {
                        goalCard

                        if showsFailureCard {
                            failureCard
                        }

                        if !runner.tasks.isEmpty {
                            tasksCard
                        }

                        if !runner.summary.isEmpty {
                            summaryCard
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 40)
                }
            }
        }
        .preferredColorScheme(.dark)
        .onChange(of: runner.isRunning) { running in
            if running {
                startedAt = Date()
                finishedElapsed = 0
            } else if let start = startedAt {
                finishedElapsed = Date().timeIntervalSince(start)
            }
        }
    }

    // MARK: - 顶部

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("智能体团队")
                    .font(Theme.title(28))
                    .foregroundColor(Theme.textPrimary)

                HStack(spacing: 6) {
                    Circle()
                        .fill(phaseColor)
                        .frame(width: 6, height: 6)

                    Text(runner.phase)
                        .font(.system(size: 12))
                        .foregroundColor(Theme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            Spacer(minLength: 8)

            if runner.isRunning {
                TimelineView(.periodic(from: startedAt ?? Date(), by: 1.0)) { _ in
                    elapsedLabel
                }
            } else if finishedElapsed > 0 {
                Text(Self.durationText(finishedElapsed))
                    .font(Theme.monoSmall)
                    .monospacedDigit()
                    .foregroundColor(Theme.textTertiary)
            }

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Theme.textSecondary)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Theme.surfaceStrong))
                    .overlay(Circle().stroke(Theme.stroke, lineWidth: 1))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 10)
    }

    private var elapsedLabel: some View {
        Text(Self.durationText(Date().timeIntervalSince(startedAt ?? Date())))
            .font(Theme.monoSmall)
            .monospacedDigit()
            .foregroundColor(Theme.textTertiary)
    }

    private var phaseColor: Color {
        if runner.isRunning {
            return Theme.accent
        }
        if runner.phase.contains("失败") {
            return Theme.danger
        }
        if runner.phase.contains("取消") {
            return Theme.warning
        }
        return Theme.success
    }

    // MARK: - 总目标

    private var goalCard: some View {
        SettingsCard(title: "总目标", icon: "target") {
            VStack(alignment: .leading, spacing: 12) {
                TextField("比如：调研三个方案，给出选型建议", text: $goal, axis: .vertical)
                    .lineLimit(3...6)
                    .font(.system(size: 15))
                    .foregroundColor(Theme.textPrimary)
                    .tint(Theme.accent)
                    .dshFieldChrome()
                    .disabled(runner.isRunning)

                HStack(spacing: 10) {
                    Button {
                        startRun()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "play.fill")
                                .font(.system(size: 12, weight: .semibold))
                            Text("开始")
                                .font(.system(size: 14, weight: .semibold))
                        }
                        .foregroundColor(Theme.bg)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 9)
                        .background(Capsule().fill(canStart ? Theme.accent : Theme.accent.opacity(0.35)))
                    }
                    .buttonStyle(.plain)
                    .disabled(!canStart)

                    if runner.isRunning {
                        Button {
                            runner.cancel()
                        } label: {
                            Text("取消")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(Theme.danger)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 9)
                                .background(Capsule().stroke(Theme.danger.opacity(0.45), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }

                    Spacer(minLength: 8)
                }
            }
        }
    }

    private var canStart: Bool {
        if runner.isRunning {
            return false
        }
        return !goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: - 失败提示

    private var showsFailureCard: Bool {
        if runner.isRunning {
            return false
        }
        return runner.tasks.isEmpty && runner.summary.isEmpty && runner.phase.contains("失败")
    }

    private var failureCard: some View {
        SettingsCard(title: "出错了", icon: "exclamationmark.triangle") {
            Text(runner.phase)
                .font(.system(size: 13))
                .foregroundColor(Theme.danger)
                .lineSpacing(3)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - 子任务

    private var tasksCard: some View {
        SettingsCard(title: "子任务", icon: "square.stack.3d.up") {
            VStack(spacing: 0) {
                ForEach(runner.tasks) { task in
                    if task.id != runner.tasks.first?.id {
                        SettingsDivider()
                    }
                    taskRow(task)
                }
            }
        }
    }

    private func taskRow(_ task: TeamTask) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                guard !task.result.isEmpty else { return }
                if expanded.contains(task.id) {
                    expanded.remove(task.id)
                } else {
                    expanded.insert(task.id)
                }
            } label: {
                HStack(alignment: .top, spacing: 10) {
                    Circle()
                        .fill(color(for: task.status))
                        .frame(width: 8, height: 8)
                        .padding(.top, 6)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(task.title)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundColor(Theme.textPrimary)
                            .multilineTextAlignment(.leading)

                        if !task.brief.isEmpty {
                            Text(task.brief)
                                .font(.system(size: 12))
                                .foregroundColor(Theme.textTertiary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                    }

                    Spacer(minLength: 8)

                    VStack(alignment: .trailing, spacing: 5) {
                        Text(statusText(task.status))
                            .font(.system(size: 11))
                            .foregroundColor(color(for: task.status))

                        if !task.result.isEmpty {
                            Image(systemName: expanded.contains(task.id) ? "chevron.up" : "chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(Theme.textTertiary)
                        }
                    }
                    .padding(.top, 2)
                }
                .contentShape(Rectangle())
                .padding(.vertical, 10)
            }
            .buttonStyle(.plain)

            if expanded.contains(task.id), !task.result.isEmpty {
                Text(task.result)
                    .font(.system(size: 13))
                    .foregroundColor(Theme.textSecondary)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous)
                            .fill(Theme.surfaceStrong)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous)
                            .stroke(Theme.stroke, lineWidth: 1)
                    )
                    .padding(.leading, 18)
                    .padding(.bottom, 12)
            }
        }
    }

    // MARK: - 汇总

    private var summaryCard: some View {
        SettingsCard(title: "汇总", icon: "doc.text.magnifyingglass") {
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(Theme.accent)
                    .frame(width: 3)
                    .frame(maxHeight: .infinity)

                Text(runner.summary)
                    .font(.system(size: 14))
                    .foregroundColor(Theme.textPrimary)
                    .lineSpacing(4)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack {
                Spacer()

                Button {
                    appModel.acceptAgentTeamResult(runner.shareText)
                    sentToChat = true
                } label: {
                    Label(sentToChat ? "已发到聊天" : "发到聊天",
                          systemImage: sentToChat ? "checkmark" : "paperplane")
                        .font(.system(size: 13, weight: .semibold))
                }
                .buttonStyle(.plain)
                .foregroundColor(sentToChat ? Theme.success : Theme.accent)
                .disabled(runner.shareText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.top, 10)
        }
    }

    // MARK: - 动作与格式化

    private func startRun() {
        let text = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        expanded = []
        finishedElapsed = 0
        startedAt = Date()
        sentToChat = false
        runner.start(goal: text, apiKey: apiKey, baseURL: baseURL, model: model)
    }

    private func color(for status: String) -> Color {
        switch status {
        case "running":
            return Theme.accent
        case "done":
            return Theme.success
        case "failed":
            return Theme.danger
        default:
            return Theme.textTertiary
        }
    }

    private func statusText(_ status: String) -> String {
        switch status {
        case "running":
            return "运行中"
        case "done":
            return "完成"
        case "failed":
            return "失败"
        default:
            return "等待中"
        }
    }

    private static func durationText(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        let minutes = total / 60
        let remaining = total % 60
        return String(format: "%02d:%02d", minutes, remaining)
    }
}
