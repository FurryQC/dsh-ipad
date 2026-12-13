import SwiftUI
import UIKit

/// AI 判定里的一条可疑片段。
struct AiSignal: Identifiable, Equatable {
    let quote: String
    let why: String

    var id: String { quote + "|" + why }
}

/// 一次评估的结果。
struct AiReport: Equatable {
    let score: Int
    let verdict: String
    let signals: [AiSignal]
}

/// AI 生成率评估页。
struct AiDetectView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dshDismiss) private var dismiss

    @State private var text = ""
    @State private var isRunning = false
    @State private var note: String?
    @State private var report: AiReport?
    @State private var rawReply: String?
    @State private var errorText: String?
    @State private var task: Task<Void, Never>?

    /// 一次最多送多少字，超出的部分不评估。
    private static let charLimit = 16000

    private var trimmed: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canStart: Bool {
        !isRunning && !trimmed.isEmpty
    }

    var body: some View {
        NavigationView {
            AppBackdrop {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        editorCard
                        if isRunning {
                            runningCard
                        }
                        if let report = report {
                            resultCard(report)
                        }
                        if let raw = rawReply {
                            rawCard(raw)
                        }
                        if let message = errorText {
                            noticeCard(message)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 24)
                }
            }
            .navigationTitle("AI 生成率评估")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        dismiss()
                    } label: {
                        Text("关闭")
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        clear()
                    } label: {
                        Image(systemName: "trash")
                    }
                    .disabled(text.isEmpty || isRunning)
                }
            }
        }
        .navigationViewStyle(.stack)
        .preferredColorScheme(.dark)
        .onDisappear {
            task?.cancel()
        }
    }

    // MARK: - 输入

    private var editorCard: some View {
        SettingsCard(title: "待检测文本", icon: "doc.text") {
            VStack(alignment: .leading, spacing: 10) {
                ZStack(alignment: .topLeading) {
                    if text.isEmpty {
                        Text("把要检测的文字粘贴到这里…")
                            .font(.system(size: 14))
                            .foregroundColor(Theme.textTertiary)
                            .padding(.top, 8)
                            .padding(.leading, 5)
                            .allowsHitTesting(false)
                    }
                    TextEditor(text: $text)
                        .font(.system(size: 14))
                        .foregroundColor(Theme.textPrimary)
                        .scrollContentBackground(.hidden)
                        .background(Color.clear)
                        .frame(minHeight: 170)
                }
                .padding(6)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.white.opacity(0.05))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                )

                HStack(spacing: 10) {
                    Text("\(text.count) 字")
                        .font(Theme.monoSmall)
                        .foregroundColor(Theme.textTertiary)
                    Spacer(minLength: 0)
                    Button {
                        paste()
                    } label: {
                        Text("粘贴")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(Theme.textSecondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(Color.white.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    start()
                } label: {
                    HStack(spacing: 6) {
                        if isRunning {
                            ProgressView()
                                .progressViewStyle(CircularProgressViewStyle(tint: Theme.bg))
                        }
                        Text(isRunning ? "评估中…" : "开始评估")
                            .font(.system(size: 14, weight: .semibold))
                    }
                    .foregroundColor(Theme.bg)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(canStart ? Theme.accent : Theme.accent.opacity(0.4))
                    )
                }
                .buttonStyle(.plain)
                .disabled(!canStart)

                if isRunning {
                    Button {
                        cancel()
                    } label: {
                        Text("取消请求")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(Theme.textSecondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(Color.white.opacity(0.06))
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - 状态

    private var runningCard: some View {
        SettingsCard(title: "评估中", icon: "waveform") {
            HStack(spacing: 10) {
                ProgressView()
                    .progressViewStyle(CircularProgressViewStyle(tint: Theme.accent))
                Text("正在通读文本、找生成痕迹…")
                    .font(.system(size: 13))
                    .foregroundColor(Theme.textSecondary)
                Spacer(minLength: 0)
            }
        }
    }

    private func noticeCard(_ message: String) -> some View {
        SettingsCard(title: "出错了", icon: "exclamationmark.triangle") {
            Text(message)
                .font(.system(size: 13))
                .foregroundColor(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func rawCard(_ raw: String) -> some View {
        SettingsCard(title: "模型原始返回", icon: "text.alignleft") {
            Text(raw)
                .font(Theme.monoSmall)
                .foregroundColor(Theme.textSecondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - 结果

    private func resultCard(_ report: AiReport) -> some View {
        SettingsCard(title: "评估结果", icon: "chart.bar") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text("\(report.score)")
                        .font(.system(size: 44, weight: .bold, design: .rounded))
                        .foregroundColor(scoreColor(report.score))
                    Text("%")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(Theme.textTertiary)
                    Spacer(minLength: 8)
                    Text(scoreLabel(report.score))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(scoreColor(report.score))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(scoreColor(report.score).opacity(0.16)))
                }

                scoreBar(report.score)

                if !report.verdict.isEmpty {
                    Text(report.verdict)
                        .font(.system(size: 13))
                        .foregroundColor(Theme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let note = note {
                    Text(note)
                        .font(.system(size: 11))
                        .foregroundColor(Theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if report.signals.isEmpty {
                    Text("没有列出可疑片段。")
                        .font(.system(size: 12))
                        .foregroundColor(Theme.textTertiary)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("可疑片段")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(Theme.textSecondary)
                        ForEach(report.signals) { signal in
                            signalRow(signal, tint: scoreColor(report.score))
                        }
                    }
                }

                Text("AI 检测结果仅供参考，不构成证据")
                    .font(.system(size: 11))
                    .foregroundColor(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func scoreBar(_ score: Int) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.08))
                Capsule()
                    .fill(scoreColor(score))
                    .frame(width: max(6, geo.size.width * CGFloat(score) / 100))
            }
        }
        .frame(height: 8)
    }

    private func signalRow(_ signal: AiSignal, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(tint.opacity(0.85))
                    .frame(width: 3)
                Text("「\(signal.quote)」")
                    .font(.system(size: 13))
                    .foregroundColor(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !signal.why.isEmpty {
                Text(signal.why)
                    .font(.system(size: 12))
                    .foregroundColor(Theme.textTertiary)
                    .padding(.leading, 11)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.white.opacity(0.04))
        )
    }

    // MARK: - 动作

    private func paste() {
        if let pasted = UIPasteboard.general.string, !pasted.isEmpty {
            text = pasted
        }
    }

    private func clear() {
        task?.cancel()
        task = nil
        isRunning = false
        text = ""
        note = nil
        report = nil
        rawReply = nil
        errorText = nil
    }

    private func cancel() {
        task?.cancel()
        task = nil
        isRunning = false
    }

    private func start() {
        let content = trimmed
        guard !content.isEmpty, !isRunning else { return }
        task?.cancel()
        report = nil
        rawReply = nil
        errorText = nil
        note = nil
        isRunning = true

        let capped = String(content.prefix(Self.charLimit))
        let truncated = content.count > Self.charLimit
        if truncated {
            note = "文本超过 \(Self.charLimit) 字，只评估了前面这部分。"
        }
        let user = Self.userPrompt(text: capped)
        let model = self.model

        task = Task { @MainActor in
            do {
                let reply = try await SkillNet.send(
                    base: model.baseURL,
                    apiKey: model.apiKey,
                    model: model.model,
                    system: Self.systemPrompt,
                    user: user,
                    maxTokens: 2400
                )
                if Task.isCancelled {
                    return
                }
                isRunning = false
                if let parsed = Self.parseReport(reply.text) {
                    report = parsed
                    note = truncated ? "文本超过 \(Self.charLimit) 字，只评估了前面这部分。" : nil
                } else {
                    errorText = "解析失败，无法判断（返回里没有可用的 score）。下面是模型的原始返回片段。"
                    rawReply = String(reply.text.prefix(1200))
                }
            } catch {
                if Task.isCancelled {
                    return
                }
                isRunning = false
                errorText = SkillNet.describe(error)
            }
        }
    }

    // MARK: - 解析

    private static func parseReport(_ raw: String) -> AiReport? {
        guard let start = raw.firstIndex(of: "{"),
              let end = raw.lastIndex(of: "}"),
              start < end else {
            return nil
        }
        let json = String(raw[start...end])
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        // score 是判断的主体；解析失败就整份失败，绝不默认 0 当成「人工」。
        guard let rawScore = intValue(object["score"]) else {
            return nil
        }
        let score = min(100, max(0, rawScore))
        let verdict = (object["verdict"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var signals: [AiSignal] = []
        if let list = object["signals"] as? [[String: Any]] {
            for item in list.prefix(5) {
                let quote = (item["quote"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let why = (item["why"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !quote.isEmpty || !why.isEmpty {
                    signals.append(AiSignal(quote: quote, why: why))
                }
            }
        }
        return AiReport(score: score, verdict: verdict, signals: signals)
    }

    /// JSON 里的 score 可能是数字、小数或字符串，都认。
    private static func intValue(_ any: Any?) -> Int? {
        if let value = any as? Int {
            return value
        }
        if let value = any as? Double {
            return Int(value.rounded())
        }
        if let value = any as? String {
            let text = value.trimmingCharacters(in: .whitespaces)
            if let direct = Int(text) {
                return direct
            }
            if let double = Double(text) {
                return Int(double.rounded())
            }
        }
        return nil
    }

    // MARK: - 配色

    private func scoreColor(_ score: Int) -> Color {
        if score >= 70 {
            return Theme.danger
        }
        if score >= 40 {
            return Theme.warning
        }
        return Theme.success
    }

    private func scoreLabel(_ score: Int) -> String {
        if score >= 70 {
            return "高度可疑"
        }
        if score >= 40 {
            return "有点可疑"
        }
        return "大概率人工"
    }

    // MARK: - 提示词

    private static let systemPrompt = """
    你是文本溯源评估器。任务是估计这段文本由 AI 生成的可能性。输出严格 JSON：{"score": 0-100 的整数, "verdict": "一句话结论", "signals": [{"quote": "原文片段(≤40字)", "why": "为什么可疑(≤30字)"}]}，signals 最多 5 条。score 高=更像 AI。不要输出 JSON 以外的东西。
    """

    private static func userPrompt(text: String) -> String {
        return "检测下面这段文本的 AI 生成率。只返回 JSON，不要解释。\n<<<文本开始>>>\n" + text + "\n<<<文本结束>>>"
    }
}
