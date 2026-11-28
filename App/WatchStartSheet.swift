import SwiftUI

/// 屏幕识别的第一次使用说明。iOS 不允许 App 自己开始录屏，只能让用户点一次
/// 系统广播按钮。
struct WatchStartSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            ZStack {
                Theme.bg.ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 16) {
                        startCard
                        hintCard
                    }
                    .padding(16)
                }
            }
            .navigationTitle("屏幕识别")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
        .preferredColorScheme(.dark)
    }

    private var startCard: some View {
        VStack(spacing: 12) {
            BroadcastPicker()
                .frame(width: 56, height: 56)
            Text("点这个圆钮开始")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(Theme.textSecondary)
            Text("停止：控制中心红条")
                .font(.system(size: 11))
                .foregroundColor(Theme.textTertiary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Theme.accent.opacity(0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Theme.accent.opacity(0.28), lineWidth: 1)
        )
    }

    private var hintCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("识别中不要锁屏", systemImage: "exclamationmark.triangle")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(Theme.warning)
            Text("当前状态：\(model.watchActive ? "已就绪" : "未开启")")
                .font(.system(size: 12))
                .foregroundColor(Theme.textSecondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.white.opacity(0.04))
        )
    }
}
