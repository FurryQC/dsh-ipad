import SwiftUI

/// 记忆管理页：全局记忆 + 当前会话记忆，可逐条停用、左滑删除、清空。
struct MemoryView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dshDismiss) private var dismiss

    @ObservedObject private var store = MemoryStore.shared
    @ObservedObject private var wallpaper = WallpaperStore.shared

    @State private var showConfirm = false

    private var sessionID: String { model.currentSessionID.uuidString }

    private var globalItems: [MemoryItem] { store.items(for: .global) }
    private var sessionItems: [MemoryItem] { store.items(for: .session, sessionID: sessionID) }

    private var enabledCount: Int { store.items.filter { $0.enabled }.count }
    private var disabledCount: Int { store.items.filter { !$0.enabled }.count }

    var body: some View {
        AppBackdrop(dim: wallpaper.settings.dim, blur: wallpaper.settings.blur) {
            VStack(spacing: 0) {
                header
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        stats
                        if globalItems.isEmpty && sessionItems.isEmpty {
                            emptyState
                        } else {
                            if !globalItems.isEmpty {
                                section(title: "全局", icon: "globe", items: globalItems)
                            }
                            if !sessionItems.isEmpty {
                                section(title: "当前会话", icon: "bubble.left", items: sessionItems)
                            }
                        }
                        clearActions
                        if showConfirm {
                            confirmCard
                                .transition(.opacity.combined(with: .scale(scale: 0.98)))
                        }
                    }
                    .frame(maxWidth: 760, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                    .padding(.bottom, 40)
                }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear { store.load() }
        .animation(.easeInOut(duration: 0.18), value: showConfirm)
    }

    // MARK: 头部

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("记忆")
                .font(Theme.title(28))
                .foregroundColor(Theme.textPrimary)
            Spacer()
            Button {
                dismiss()
            } label: {
                Text("完成")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(Theme.bg)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Theme.accent, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 10)
    }

    private var stats: some View {
        Text("已记住 \(enabledCount) 条 / 停用 \(disabledCount) 条")
            .font(.system(size: 12, weight: .medium))
            .foregroundColor(Theme.textTertiary)
            .padding(.leading, 4)
    }

    // MARK: 列表

    private func section(title: String, icon: String, items: [MemoryItem]) -> some View {
        SettingsCard(title: title, icon: icon) {
            VStack(spacing: 0) {
                ForEach(items) { item in
                    MemoryRow(
                        item: item,
                        showsDivider: item.id != items.first?.id,
                        onToggle: { store.setEnabled($0, for: item.id) },
                        onDelete: {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                store.remove(id: item.id)
                            }
                        }
                    )
                }
            }
        }
    }

    private var emptyState: some View {
        Text("还没有记忆。聊天里值得长期记住的事会自动出现在这里。")
            .font(.system(size: 13))
            .foregroundColor(Theme.textSecondary)
            .padding(.vertical, 6)
            .padding(.leading, 4)
    }

    // MARK: 清空

    private var clearActions: some View {
        HStack(spacing: 10) {
            clearButton("清空本会话", enabled: !sessionItems.isEmpty) {
                withAnimation(.easeInOut(duration: 0.2)) {
                    store.clearSession(sessionID)
                }
            }
            clearButton("清空全部", enabled: !store.items.isEmpty, danger: true) {
                showConfirm = true
            }
        }
    }

    private func clearButton(
        _ title: String,
        enabled: Bool,
        danger: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(enabled ? (danger ? Theme.danger : Theme.textSecondary) : Theme.textTertiary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                        .strokeBorder(Theme.stroke, lineWidth: 1)
                }
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.5)
    }

    private var confirmCard: some View {
        SettingsCard(title: "清空全部记忆？", icon: "exclamationmark.triangle") {
            VStack(alignment: .leading, spacing: 12) {
                Text("将删除 \(store.items.count) 条记忆，删除后不可恢复。")
                    .font(.system(size: 13))
                    .foregroundColor(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button {
                        showConfirm = false
                    } label: {
                        Text("取消")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(Theme.textPrimary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Theme.surfaceStrong, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            store.clearAll()
                        }
                        showConfirm = false
                    } label: {
                        Text("清空")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(Color.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Theme.danger, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

// MARK: - 单行

private struct MemoryRow: View {
    let item: MemoryItem
    let showsDivider: Bool
    let onToggle: (Bool) -> Void
    let onDelete: () -> Void

    @State private var offset: CGFloat = 0

    private let actionWidth: CGFloat = 76

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 HH:mm"
        return f
    }()

    var body: some View {
        VStack(spacing: 0) {
            if showsDivider {
                SettingsDivider()
            }
            ZStack(alignment: .trailing) {
                if offset < -6 {
                    Button {
                        offset = 0
                        onDelete()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "trash.fill")
                                .font(.system(size: 13, weight: .semibold))
                            Text("删除")
                                .font(.system(size: 12, weight: .medium))
                        }
                        .foregroundColor(Color.white)
                        .frame(width: actionWidth)
                        .frame(maxHeight: .infinity)
                        .background(Theme.danger)
                    }
                    .buttonStyle(.plain)
                    .frame(width: min(actionWidth, -offset), alignment: .trailing)
                    .clipped()
                }

                rowContent
                    .offset(x: offset)
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
            .simultaneousGesture(swipeGesture)
            .simultaneousGesture(
                TapGesture().onEnded {
                    if offset != 0 {
                        withAnimation(.easeOut(duration: 0.15)) { offset = 0 }
                    }
                }
            )
        }
    }

    private var rowContent: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.text)
                    .font(Theme.body(14))
                    .foregroundColor(item.enabled ? Theme.textPrimary : Theme.textTertiary)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                Text(Self.dateFormatter.string(from: item.createdAt))
                    .font(.system(size: 11))
                    .foregroundColor(Theme.textTertiary)
            }
            Spacer(minLength: 8)
            Toggle("", isOn: Binding(
                get: { item.enabled },
                set: { onToggle($0) }
            ))
            .labelsHidden()
            .tint(Theme.accent)
            .scaleEffect(0.85)
        }
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var swipeGesture: some Gesture {
        DragGesture(minimumDistance: 14)
            .onChanged { value in
                let width = value.translation.width
                let height = value.translation.height
                guard abs(width) > abs(height) else { return }
                offset = min(0, max(-actionWidth, width))
            }
            .onEnded { _ in
                withAnimation(.easeOut(duration: 0.15)) {
                    offset = offset < -actionWidth * 0.5 ? -actionWidth : 0
                }
            }
    }
}
