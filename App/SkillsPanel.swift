import Foundation
import SwiftUI

/// 技能面板里挑到的那一项。
enum SkillChoice: String, Identifiable {
    case aiDetect
    case projectMaker

    var id: String { rawValue }
}

/// 输入栏里的「技能」胶囊按钮。
///
/// 自己带面板和两个功能页：点「技能」弹面板，选一项后收起面板、全屏打开对应页面。
/// 外部只需要挂一行 `SkillsButton(onPick: { _ in })`。
struct SkillsButton: View {
    var onPick: (SkillChoice) -> Void

    @State private var showPanel = false
    @State private var pending: SkillChoice?
    @State private var route: SkillChoice?

    var body: some View {
        Button {
            showPanel = true
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "wand.and.stars")
                    .font(.system(size: 12, weight: .semibold))
                Text("技能")
                    .font(.system(size: 11, weight: .medium))
            }
            .foregroundColor(Theme.textSecondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Capsule().fill(Color.white.opacity(0.08)))
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $showPanel, onDismiss: {
            if let choice = pending {
                pending = nil
                route = choice
            }
        }) {
            SkillsPanel { choice in
                pending = choice
                onPick(choice)
                showPanel = false
            }
        }
        .fullScreenCover(item: $route) { choice in
            switch choice {
            case .aiDetect:
                AiDetectView()
            case .projectMaker:
                ProjectMakerView()
            }
        }
    }
}

/// 技能面板：两行大按钮，背板用 AppBackdrop，卡片用 SettingsCard。
struct SkillsPanel: View {
    var onPick: (SkillChoice) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            AppBackdrop {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        SettingsCard(title: "技能", icon: "wand.and.stars") {
                            VStack(spacing: 10) {
                                row(.aiDetect,
                                    title: "AI 生成率评估",
                                    subtitle: "估一段文字有多像 AI 写的",
                                    icon: "text.magnifyingglass")
                                row(.projectMaker,
                                    title: "写程序 / 工程包",
                                    subtitle: "按需求直接生成一整套源码工程",
                                    icon: "shippingbox")
                            }
                        }
                        Text("生成的是源码工程包，iPad 上不编译。")
                            .font(.system(size: 11))
                            .foregroundColor(Theme.textTertiary)
                            .padding(.horizontal, 6)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 24)
                }
            }
            .navigationTitle("技能")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(Theme.textTertiary)
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
        .preferredColorScheme(.dark)
    }

    private func row(_ choice: SkillChoice, title: String, subtitle: String, icon: String) -> some View {
        Button {
            onPick(choice)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(Theme.accent)
                    .frame(width: 36, height: 36)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(Theme.accentSoft)
                    )
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(Theme.textPrimary)
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundColor(Theme.textTertiary)
                }
                Spacer(minLength: 6)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Theme.textTertiary)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.white.opacity(0.05))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.07), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 技能页共用的非流式请求

/// 技能页的错误。
struct SkillError: Error, LocalizedError {
    let message: String

    var errorDescription: String? { message }
}

/// 一次非流式请求的结果。
struct SkillReply {
    let text: String
    let stopReason: String
}

/// 技能页共用的非流式请求客户端。
///
/// MessagesAPI 只有 SSE 流式接口，这里按同一套 headers 规则拼一次 `stream: false`
/// 的请求，拿完整文本回来给两个页面自己解析。
enum SkillNet {
    static func send(base: String,
                     apiKey: String,
                     model: String,
                     system: String,
                     user: String,
                     maxTokens: Int) async throws -> SkillReply {
        guard let url = MessagesAPI.endpoint(base: base) else {
            throw SkillError(message: "服务地址不合法：\(base)")
        }

        var payload: [String: Any] = [
            "model": model,
            "max_tokens": maxTokens,
            "stream": false,
            "thinking": ["type": "disabled"],
            "messages": [
                ["role": "user", "content": user]
            ]
        ]
        if !system.isEmpty {
            payload["system"] = system
        }

        guard let body = try? JSONSerialization.data(withJSONObject: payload) else {
            throw SkillError(message: "请求体构造失败")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 600
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue("application/json", forHTTPHeaderField: "accept")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        if !apiKey.isEmpty {
            request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        }
        request.httpBody = body

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw SkillError(message: "没拿到 HTTP 响应")
        }

        let raw = String(data: data, encoding: .utf8) ?? ""
        guard http.statusCode == 200 else {
            throw SkillError(message: "服务返回 HTTP \(http.statusCode)：\(snippet(raw))")
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SkillError(message: "返回体不是 JSON：\(snippet(raw))")
        }
        if let blocks = object["content"] as? [[String: Any]] {
            let text = blocks.compactMap { $0["text"] as? String }.joined()
            if !text.isEmpty {
                return SkillReply(text: text, stopReason: (object["stop_reason"] as? String) ?? "")
            }
        }
        throw SkillError(message: "返回里没有正文：\(snippet(raw))")
    }

    /// 把错误翻成一句能读的话。
    static func describe(_ error: Error) -> String {
        if let failure = error as? SkillError {
            return failure.message
        }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled {
            return "请求已取消。"
        }
        if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorTimedOut {
            return "请求超时了，模型可能还在写。可以重试，或者把需求拆小一点。"
        }
        return error.localizedDescription
    }

    /// 错误体可能很长，只留开头一段。
    private static func snippet(_ raw: String) -> String {
        let single = raw.replacingOccurrences(of: "\n", with: " ")
        return String(single.prefix(300))
    }
}
