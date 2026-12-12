import Foundation
import SwiftUI

/// 伴聊记录页：开关、通知权限、待发条数和最近一批排程 / 失败记录。
///
/// 记录只读 `CompanionLog` 写下的 `Documents/companion.log`；下次唤醒时间拿不到 ——
/// `BGTaskScheduler` 不暴露已提交请求的时间，所以显示「未知」。
struct CompanionBoardView: View {
    @Environment(\.dshDismiss) private var dismiss
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var companion = CompanionService.shared

    @State private var isSending = false
    @State private var note: String?
    @State private var noteIsFailure = false
    @State private var logLines: [String] = []

    private static let stampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 HH:mm"
        return formatter
    }()

    var body: some View {
        NavigationView {
            AppBackdrop {
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 14) {
                        statusCard
                        actionCard
                        historyCard
                    }
                    .padding(.horizontal, Theme.pad)
                    .padding(.top, 10)
                    .padding(.bottom, 40)
                    .frame(maxWidth: 720)
                    .frame(maxWidth: .infinity)
                }
            }
            .navigationTitle("伴聊记录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                        .font(Theme.body(14))
                        .foregroundColor(Theme.accent)
                }
            }
            .preferredColorScheme(.dark)
        }
        .navigationViewStyle(.stack)
        .task {
            await companion.refreshPendingCount()
            reloadLog()
        }
    }

    // MARK: - 状态

    @ViewBuilder
    private var statusCard: some View {
        SettingsCard(title: "状态", icon: "bell.badge") {
            VStack(spacing: 0) {
                SettingsRow(title: "伴聊开关") {
                    Text(companion.enabled ? "开" : "关")
                        .font(Theme.body(13))
                        .foregroundColor(companion.enabled ? Theme.accent : Theme.textTertiary)
                }

                SettingsDivider()

                SettingsRow(
                    title: "通知权限",
                    note: "没权限时通知不会弹，但生成记录仍会写进日志。"
                ) {
                    Text(companion.isAuthorized ? "已允许" : "未允许")
                        .font(Theme.body(13))
                        .foregroundColor(companion.isAuthorized ? Theme.textSecondary : Theme.warning)
                }

                SettingsDivider()

                SettingsRow(title: "待发通知") {
                    Text("\(companion.pendingCount) 条")
                        .font(Theme.body(13))
                        .monospacedDigit()
                        .foregroundColor(Theme.textSecondary)
                }

                SettingsDivider()

                SettingsRow(
                    title: "下次唤醒",
                    note: "后台刷新最早约 15 分钟后，具体时间由系统调度，App 拿不到。"
                ) {
                    Text("未知")
                        .font(Theme.body(13))
                        .foregroundColor(Theme.textTertiary)
                }

                SettingsDivider()

                SettingsRow(title: "最近一次排程") {
                    Text(lastSentText)
                        .font(Theme.body(13))
                        .foregroundColor(Theme.textSecondary)
                }
            }
        }
    }

    private var lastSentText: String {
        guard let date = CompanionStore.lastSentAt else { return "还没排过" }
        return Self.stampFormatter.string(from: date)
    }

    // MARK: - 操作

    @ViewBuilder
    private var actionCard: some View {
        SettingsCard(title: "试发", icon: "paperplane") {
            VStack(alignment: .leading, spacing: 10) {
                Button {
                    sendNow()
                } label: {
                    HStack(spacing: 7) {
                        if isSending {
                            ProgressView()
                                .scaleEffect(0.7)
                        } else {
                            Image(systemName: "paperplane.fill")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        Text(isSending ? "生成中…" : "立即试发一条")
                            .font(.system(size: 14, weight: .semibold))
                    }
                    .foregroundColor(Theme.bg)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(
                        Capsule().fill(Theme.accent.opacity(isSending ? 0.5 : 1))
                    )
                }
                .buttonStyle(.plain)
                .disabled(isSending)

                Text("会先清掉旧通知，立刻生成 1～3 条并按 10～60 分钟的随机延迟排成系统通知；不管开关有没有开。")
                    .font(.system(size: 11))
                    .foregroundColor(Theme.textTertiary)
                    .lineSpacing(3)

                if let note = note {
                    Text(note)
                        .font(.system(size: 11))
                        .foregroundColor(noteIsFailure ? Theme.warning : Theme.textSecondary)
                        .lineSpacing(3)
                }
            }
        }
    }

    private func sendNow() {
        guard !isSending else { return }
        isSending = true
        note = nil
        Task { @MainActor in
            let ok = await companion.regenerateNow(
                base: model.baseURL,
                apiKey: model.apiKey,
                model: model.model
            )
            await companion.refreshPendingCount()
            reloadLog()
            isSending = false
            if ok {
                note = "已排上 \(companion.pendingCount) 条伴聊通知，到点由系统弹出。"
                noteIsFailure = false
            } else {
                note = "这次没排上。原因写在下面的记录里（常见：没填 API key、没给通知权限、接口报错）。"
                noteIsFailure = true
            }
        }
    }

    // MARK: - 记录

    @ViewBuilder
    private var historyCard: some View {
        SettingsCard(title: "最近记录", icon: "clock.arrow.circlepath") {
            VStack(alignment: .leading, spacing: 8) {
                if logLines.isEmpty {
                    Text("还没发过。开启伴聊或点上面的按钮试一条，这里会出现排程和失败记录。")
                        .font(.system(size: 12))
                        .foregroundColor(Theme.textTertiary)
                        .lineSpacing(3)
                } else {
                    ForEach(logLines.indices, id: \.self) { index in
                        Text(logLines[index])
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(color(for: logLines[index]))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }

                SettingsDivider()

                Button {
                    reloadLog()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .semibold))
                        Text("刷新记录")
                            .font(.system(size: 13, weight: .medium))
                    }
                    .foregroundColor(Theme.textSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func color(for line: String) -> Color {
        if line.contains("失败") || line.contains("跳过") {
            return Theme.warning
        }
        if line.contains("已排") {
            return Theme.textSecondary
        }
        return Theme.textTertiary
    }

    private func reloadLog() {
        guard let data = try? Data(contentsOf: CompanionLog.url),
              let text = String(data: data, encoding: .utf8) else {
            logLines = []
            return
        }
        let lines = text
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
        logLines = Array(lines.suffix(40).reversed())
    }
}
