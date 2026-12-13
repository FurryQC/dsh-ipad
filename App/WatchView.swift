import SwiftUI
import ReplayKit
import UIKit
import UserNotifications

/// 屏幕识别（直播捕捉）设置页。
///
/// 真正抓画面的是 `BroadcastExtension`：用户从系统广播选择器启动它之后，
/// 扩展每 N 秒截一帧交给 DeepSeek，再把结果发成系统通知。
/// 这一页只负责配置（写进 App Group）和把用户引到系统广播入口。
struct WatchView: View {
    @Environment(\.dshDismiss) private var dismiss
    @EnvironmentObject private var model: AppModel
    @State private var config = WatchShared.load()
    @State private var lastResult: String = ""
    @State private var lastAt: Date?
    @State private var diag = WatchShared.readDiag()
    @State private var status: String = ""
    @State private var savedHint = false
    @State private var notifyAllowed: Bool?

    private let timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        NavigationView {
            AppBackdrop {
                ScrollView {
                    VStack(spacing: 16) {
                        statusCard
                        diagnosticCard
                        startCard
                        configCard
                        saveRow
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 16)
                }
            }
            .navigationTitle("屏幕识别")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .navigationViewStyle(.stack)
            .onAppear {
                config = WatchShared.load()
                requestNotificationPermission()
                refreshNotificationState()
                refreshLastResult()
                diag = WatchShared.readDiag()
            }
            .onReceive(timer) { _ in
                refreshLastResult()
                diag = WatchShared.readDiag()
            }
        }
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle()
                    .fill(config.enabled ? Theme.success : Theme.textTertiary)
                    .frame(width: 8, height: 8)
                Text(config.enabled ? "已启用" : "未启用")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(Theme.textSecondary)
                Spacer()
            }
            HStack(spacing: 6) {
                Text("通知权限")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Theme.textTertiary)
                Text(notifyText)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(notifyAllowed == true ? Theme.success : Theme.warning)
                Spacer()
                Button("检查") { refreshNotificationState() }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Theme.accent)
                Button("去设置") { openAppSettings() }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Theme.accent)
            }
            Divider().overlay(Theme.stroke)
            Text("最近一条结果")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(Theme.textTertiary)
            Text(lastResult.isEmpty ? "还没有" : lastResult)
                .font(.system(size: 14))
                .foregroundColor(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            if let lastAt {
                Text(relative(lastAt))
                    .font(.system(size: 11))
                    .foregroundColor(Theme.textTertiary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(panel)
    }

    /// 广播「开启了但什么都没发生」时，靠这一张卡定位卡在哪一步。
    private var diagnosticCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "stethoscope")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Theme.accent)
                Text("诊断")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(Theme.textSecondary)
                Spacer()
                Button {
                    diag = WatchShared.readDiag()
                } label: {
                    Text("刷新")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(Theme.accent)
                }
            }
            Divider().overlay(Theme.stroke)
            diagRow("App Group", WatchShared.containerDiagnostics(),
                    good: WatchShared.groupAvailable && WatchShared.groupProbe() == "ok")
            diagRow("容器路径", WatchShared.containerPath, good: WatchShared.containerURL != nil)
            diagRow("配置", diag.configEnabled ? "已启用" : "未启用 / 没读到", good: diag.configEnabled)
            diagRow("扩展心跳", heartbeatText, good: heartbeatFresh)
            diagRow("收到帧", "\(diag.frames)", good: diag.frames > 0)
            diagRow("已发送识别", "\(diag.sent)", good: diag.sent > 0)
            if !diag.lastError.isEmpty {
                Text(diag.lastError)
                    .font(.system(size: 12))
                    .foregroundColor(Theme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(panel)
    }

    private var heartbeatFresh: Bool {
        diag.heartbeat > 0 && Date().timeIntervalSince1970 - diag.heartbeat < 15
    }

    private var heartbeatText: String {
        guard diag.heartbeat > 0 else { return "还没有" }
        let at = Date(timeIntervalSince1970: diag.heartbeat)
        return relative(at)
    }

    private func diagRow(_ title: String, _ value: String, good: Bool) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(title)
                .font(.system(size: 12))
                .foregroundColor(Theme.textTertiary)
                .frame(width: 86, alignment: .leading)
            Text(value)
                .font(.system(size: 12))
                .foregroundColor(good ? Theme.success : Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private var startCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("开始捕捉")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(Theme.textSecondary)
            Text("选「DSH 屏幕识别」")
                .font(.system(size: 12))
                .foregroundColor(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                BroadcastPicker()
                    .frame(width: 190, height: 52)
                Spacer()
            }
            // 点圆钮的同时把配置写进共享容器，省掉「忘了点保存」这一步。
            .simultaneousGesture(TapGesture().onEnded { save() })
            if model.watchActive {
                Button {
                    stop()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "stop.circle")
                        Text("停止识别")
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(Theme.danger)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(Theme.danger.opacity(0.12)))
                }
            }
            Text("右上角红条停止")
                .font(.system(size: 11))
                .foregroundColor(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(panel)
    }

    private var configCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("识别设置")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(Theme.textSecondary)

            Toggle(isOn: $config.enabled) {
                Text("启用截帧识别")
                    .font(.system(size: 14))
                    .foregroundColor(Theme.textPrimary)
            }
            .toggleStyle(SwitchToggleStyle(tint: Theme.accent))

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("间隔")
                        .font(.system(size: 14))
                        .foregroundColor(Theme.textPrimary)
                    Spacer()
                    Text(String(format: "%.0f 秒", config.intervalSeconds))
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundColor(Theme.textSecondary)
                }
                Slider(value: $config.intervalSeconds, in: 1...5, step: 1)
                    .tint(Theme.accent)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("提示词")
                    .font(.system(size: 14))
                    .foregroundColor(Theme.textPrimary)
                TextEditor(text: $config.prompt)
                    .font(.system(size: 13))
                    .frame(minHeight: 84)
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.06)))
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("推理强度")
                    .font(.system(size: 14))
                    .foregroundColor(Theme.textPrimary)
                Picker("推理强度", selection: $config.effort) {
                    ForEach(["off", "low", "high", "max"], id: \.self) { value in
                        Text(value).tag(value)
                    }
                }
                .pickerStyle(.segmented)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("模型")
                    .font(.system(size: 14))
                    .foregroundColor(Theme.textPrimary)
                TextField("deepseek-flash", text: $config.model)
                    .font(.system(size: 14, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .disableAutocorrection(true)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.06)))
            }

            Toggle(isOn: $config.notify) {
                Text("结果发成系统通知")
                    .font(.system(size: 14))
                    .foregroundColor(Theme.textPrimary)
            }
            .toggleStyle(SwitchToggleStyle(tint: Theme.accent))
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(panel)
    }

    private var saveRow: some View {
        VStack(spacing: 8) {
            Button {
                save()
            } label: {
                Text("保存设置")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.accent))
            }
            if savedHint {
                Text("已保存并开始轮询；点上面的圆钮启动扩展")
                    .font(.system(size: 11))
                    .foregroundColor(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !status.isEmpty {
                Text(status)
                    .font(.system(size: 11))
                    .foregroundColor(Theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, 4)
    }

    private var panel: some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(.ultraThinMaterial)
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
            )
    }

    private func save() {
        // 扩展读不到钥匙串，所以把 key 复制进共享容器（UserDefaults + 文件双写）。
        let key = Keychain.loadAPIKey()
        if !key.isEmpty { config.apiKey = key }
        guard !config.apiKey.isEmpty else {
            WatchShared.save(config)
            savedHint = false
            status = "还没填 API key：不会开始轮询，扩展启动后也会直接报错"
            return
        }
        // 保存即开始：复用 AppModel 的帧轮询/识别循环，不在 View 里复制一份。
        model.startWatchFromSettings(config)
        config.enabled = true
        savedHint = true
        // 写完立刻按扩展那条路径读回来，把「到底写进去了没有、从哪读的」摊开。
        let check = WatchShared.loadConfigDetailed()
        if check.config.enabled {
            status = "已写入共享容器并开始轮询（读回来源：\(check.source)）。\(check.detail)"
        } else {
            status = "写入后读不回来（读回来源：\(check.source)）。\(check.detail)"
        }
    }

    private func stop() {
        model.stopWatchFromSettings()
        config.enabled = false
        savedHint = false
        status = "已停止轮询并清掉共享帧；扩展还在广播的话，从控制中心红条停掉"
    }

    private func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    private var notifyText: String {
        switch notifyAllowed {
        case .some(true):
            return "已允许"
        case .some(false):
            return "没开"
        case .none:
            return "查询中…"
        }
    }

    /// 查一次系统通知授权状态，直接决定扩展能不能把结果送到用户眼前。
    private func refreshNotificationState() {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let ok: Bool
            switch settings.authorizationStatus {
            case .authorized, .provisional, .ephemeral:
                ok = true
            default:
                ok = false
            }
            DispatchQueue.main.async { notifyAllowed = ok }
        }
    }

    private func openAppSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    private func refreshLastResult() {
        guard let result = WatchShared.lastResult() else { return }
        lastResult = result.text
        lastAt = result.at
    }

    private func relative(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "HH:mm:ss"
        return "更新于 " + formatter.string(from: date)
    }
}

/// 系统屏幕广播按钮。Apple 自己的控件，点击后弹出「选择要直播的 App / 扩展」。
struct BroadcastPicker: UIViewRepresentable {
    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let view = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 190, height: 52))
        view.showsMicrophoneButton = false
        view.preferredExtension = WatchShared.extensionBundleID
        return view
    }

    func updateUIView(_ uiView: RPSystemBroadcastPickerView, context: Context) {}
}
