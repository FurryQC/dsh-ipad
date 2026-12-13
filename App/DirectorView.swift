import SwiftUI

/// 导演台：主对话是这组戏的总指挥，不参与扮演。
///
/// 这里能看到世界设定、整班角色和每个角色收到的命令，也能把三路声音
/// （角色 / 导演 / 用户）按时间汇到同一条时间线上。角色状态和台词都由
/// `RolePlayStore` 管，页面只发命令、不自己存一份。
struct DirectorView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var store = RolePlayStore.shared
    @ObservedObject private var wallpaper = WallpaperStore.shared
    @Environment(\.dshDismiss) private var dismiss

    /// 新增角色的两个输入。
    @State private var castName = ""
    @State private var castPersona = ""
    @State private var showAddCast = false

    /// 世界设定的内联编辑态。
    @State private var editingWorld = false
    @State private var worldDraft = ""

    /// 移除角色的内联确认（不用 alert：弹窗在 iPad 上会挡住整块时间线）。
    @State private var pendingRemoveID: String?

    /// 底部输入：用户这一句要进时间线。
    @State private var draft = ""
    @State private var busy = false
    @State private var notice: String?

    /// 当前主对话的剧组。主对话没开组时为空。
    private var group: RPGroup? {
        return store.group(directorSessionID: model.currentSessionID)
    }

    var body: some View {
        AppBackdrop(dim: wallpaper.settings.dim, blur: wallpaper.settings.blur) {
            VStack(spacing: 0) {
                header

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 12) {
                        if let group = group {
                            worldCard(group)
                            castSection(group)
                            timelineSection(group)
                        } else {
                            emptyCard
                        }

                        if let notice = notice {
                            Text(notice)
                                .font(.system(size: 12))
                                .foregroundColor(Theme.warning)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, 6)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 36)
                }

                if let group = group {
                    inputBar(group)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - 顶栏

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(Theme.textSecondary)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(Color.white.opacity(0.07)))
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 2) {
                Text("角色扮演")
                    .font(Theme.title(24))
                    .foregroundColor(Theme.textPrimary)
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundColor(Theme.textTertiary)
            }

            Spacer(minLength: 8)

            if let group = group, !group.isActive {
                Button {
                    store.activate(groupID: group.id)
                } label: {
                    Text("继续演出")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(Theme.accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Theme.accentSoft))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    private var subtitle: String {
        guard let group = group else { return "还没有角色" }
        let state = group.isActive ? "演出中" : "已收工"
        return "\(group.castCount)/\(RPGroup.maxCasts) 个子智能体 · " + state
    }

    // MARK: - 世界设定

    private func worldCard(_ group: RPGroup) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("世界设定")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(Theme.textPrimary)
                Spacer(minLength: 6)
                Button {
                    if editingWorld {
                        editingWorld = false
                    } else {
                        worldDraft = group.world
                        editingWorld = true
                    }
                } label: {
                    Text(editingWorld ? "取消" : "改")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(Theme.textSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.white.opacity(0.07)))
                }
                .buttonStyle(.plain)
            }

            if editingWorld {
                TextEditor(text: $worldDraft)
                    .font(.system(size: 13))
                    .foregroundColor(Theme.textPrimary)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 80, maxHeight: 140)
                    .padding(8)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.white.opacity(0.05))
                    )

                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    Button {
                        store.setWorld(worldDraft, groupID: group.id)
                        editingWorld = false
                    } label: {
                        Text("保存")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(Theme.bg)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(Theme.accent))
                    }
                    .buttonStyle(.plain)
                }
            } else if group.world.isEmpty {
                Text("还没写。世界设定会发给每个角色，决定他们的语气和处境。")
                    .font(.system(size: 12))
                    .foregroundColor(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(group.world)
                    .font(.system(size: 13))
                    .foregroundColor(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .dshGlass(radius: 18)
    }

    // MARK: - 角色

    private func castSection(_ group: RPGroup) -> some View {
        let visible = group.casts.filter { $0.status != .removed }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("子智能体")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(Theme.textPrimary)
                Text("\(group.castCount)/\(RPGroup.maxCasts)")
                    .font(.system(size: 11))
                    .foregroundColor(Theme.textTertiary)
                Spacer(minLength: 6)
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        showAddCast.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "plus")
                            .font(.system(size: 10, weight: .bold))
                        Text("新建子智能体")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundColor(Theme.accent)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Theme.accentSoft))
                }
                .buttonStyle(.plain)
            }

            if showAddCast {
                addCastForm(group)
            }

            if visible.isEmpty {
                Text("还没有子智能体。可以让主对话点名，或者点上面新建一个。")
                    .font(.system(size: 12))
                    .foregroundColor(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(visible) { cast in
                    castRow(cast, group: group)
                }
            }
        }
        .padding(14)
        .dshGlass(radius: 18)
    }

    private func addCastForm(_ group: RPGroup) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("名字", text: $castName)
                .font(.system(size: 13))
                .foregroundColor(Theme.textPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.white.opacity(0.05))
                )

            TextField("人设：身份、语气、此刻想要什么", text: $castPersona, axis: .vertical)
                .font(.system(size: 13))
                .foregroundColor(Theme.textPrimary)
                .lineLimit(2...4)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.white.opacity(0.05))
                )

            Text("会给这个角色建一条独立的子会话，人设会写进它的系统提示词。")
                .font(.system(size: 11))
                .foregroundColor(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button {
                    addCast(group)
                } label: {
                    Text("创建子智能体")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(castName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Theme.textTertiary : Theme.bg)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(
                            Capsule().fill(castName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                           ? Color.white.opacity(0.08)
                                           : Theme.accent)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.white.opacity(0.035))
        )
    }

    private func castRow(_ cast: RPCast, group: RPGroup) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(cast.name)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(Theme.textPrimary)

                Text(cast.status.title)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(statusColor(cast.status))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(statusColor(cast.status).opacity(0.16)))

                Text(boundSessionID(cast) == nil ? "无子会话" : "子会话")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(boundSessionID(cast) == nil ? Theme.textTertiary : Theme.accent)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill((boundSessionID(cast) == nil ? Theme.textTertiary : Theme.accent).opacity(0.12)))

                Spacer(minLength: 6)

                if let sessionID = boundSessionID(cast) {
                    Button {
                        guard !model.isRunning else {
                            notice = "当前对话还在生成，等它跑完再进去。"
                            return
                        }
                        model.select(sessionID)
                        dismiss()
                    } label: {
                        Text("进入")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(Theme.accent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Theme.accentSoft))
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    store.pause(groupID: group.id, castID: cast.id, cast.status != .paused)
                } label: {
                    Text(cast.status == .paused ? "继续" : "暂停")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(Theme.textSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.white.opacity(0.07)))
                }
                .buttonStyle(.plain)

                Button {
                    pendingRemoveID = cast.id
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(Theme.textTertiary)
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(Color.white.opacity(0.06)))
                }
                .buttonStyle(.plain)
            }

            if !cast.persona.isEmpty {
                Text(cast.persona)
                    .font(.system(size: 12))
                    .foregroundColor(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !cast.lastLine.isEmpty {
                HStack(alignment: .top, spacing: 5) {
                    Text("最近")
                        .font(.system(size: 10))
                        .foregroundColor(Theme.textTertiary)
                        .padding(.top, 1)
                    Text(cast.lastLine)
                        .font(.system(size: 12))
                        .foregroundColor(Theme.textSecondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let command = store.command(for: cast.name, groupID: group.id) {
                HStack(alignment: .top, spacing: 5) {
                    Text("总控")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(Theme.accent)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Theme.accentSoft))
                    Text(command)
                        .font(.system(size: 12))
                        .foregroundColor(Theme.textSecondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if pendingRemoveID == cast.id {
                HStack(spacing: 8) {
                    Text("移除 \(cast.name)？他说过的话会留在时间线上。")
                        .font(.system(size: 11))
                        .foregroundColor(Theme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button {
                        store.removeCast(groupID: group.id, castID: cast.id)
                        pendingRemoveID = nil
                    } label: {
                        Text("确认")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(Theme.bg)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Theme.danger))
                    }
                    .buttonStyle(.plain)

                    Button {
                        pendingRemoveID = nil
                    } label: {
                        Text("取消")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(Theme.textSecondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.white.opacity(0.07)))
                    }
                    .buttonStyle(.plain)
                }
                .padding(8)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.white.opacity(0.04))
                )
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.white.opacity(0.04))
        )
    }

    // MARK: - 时间线

    private func timelineSection(_ group: RPGroup) -> some View {
        let lines = store.lines(for: group.id)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("汇流")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(Theme.textPrimary)
                Text("\(lines.count) 条")
                    .font(.system(size: 11))
                    .foregroundColor(Theme.textTertiary)
                Spacer(minLength: 6)
                Text("台词都汇到这里")
                    .font(.system(size: 11))
                    .foregroundColor(Theme.textTertiary)
            }

            if busy {
                HStack(spacing: 6) {
                    ProgressView()
                        .scaleEffect(0.6)
                    Text("总控在排这一拍……")
                        .font(.system(size: 11))
                        .foregroundColor(Theme.textTertiary)
                }
            }

            if lines.isEmpty {
                Text("还没有人开口。先写一句，让总控排第一拍。")
                    .font(.system(size: 12))
                    .foregroundColor(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(lines) { line in
                    lineRow(line)
                }
            }
        }
        .padding(14)
        .dshGlass(radius: 18)
    }

    private func lineRow(_ line: RPLine) -> some View {
        HStack(alignment: .top, spacing: 8) {
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(authorTint(line))
                .frame(width: 3)
                .frame(minHeight: 16)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    authorTag(line)
                    Text(line.at, style: .time)
                        .font(.system(size: 10))
                        .foregroundColor(Theme.textTertiary)
                }

                Text(line.text)
                    .font(.system(size: 13))
                    .foregroundColor(line.author == .user ? Theme.textSecondary : Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 3)
    }

    @ViewBuilder
    private func authorTag(_ line: RPLine) -> some View {
        switch line.author {
        case .director:
            Text("总控")
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(Theme.accent)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(Theme.accentSoft))
                .overlay { Capsule().strokeBorder(Theme.accent.opacity(0.35), lineWidth: 1) }
        case .cast:
            Text(line.castName ?? "角色")
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(Theme.textSecondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.white.opacity(0.08)))
        case .user:
            Text("我")
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(Theme.textTertiary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.white.opacity(0.05)))
        }
    }

    private func authorTint(_ line: RPLine) -> Color {
        switch line.author {
        case .director: return Theme.accent
        case .cast: return Color.white.opacity(0.3)
        case .user: return Theme.textTertiary
        }
    }

    private func statusColor(_ status: RPCastStatus) -> Color {
        switch status {
        case .idle: return Theme.textTertiary
        case .acting: return Theme.accent
        case .paused: return Theme.warning
        case .removed: return Theme.danger
        }
    }

    // MARK: - 空状态

    private var emptyCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("这个主对话还没开剧组")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(Theme.textPrimary)
            Text("在对话页输入框旁点「角色扮演」就能进来；主对话会替你点一组人，也可以在这里新建子智能体。")
                .font(.system(size: 12))
                .foregroundColor(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                store.startGroup(directorSessionID: model.currentSessionID)
            } label: {
                Text("开一组")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Theme.bg)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Theme.accent))
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dshGlass(radius: 18)
    }

    // MARK: - 底部输入

    private func inputBar(_ group: RPGroup) -> some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("说一句，接着往下演……", text: $draft, axis: .vertical)
                .font(.system(size: 14))
                .foregroundColor(Theme.textPrimary)
                .lineLimit(1...4)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.white.opacity(0.06))
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                }

            Button {
                send(group)
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 28))
                    .foregroundColor(canSend ? Theme.accent : Theme.textTertiary)
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .background(Color.black.opacity(0.16))
    }

    private var canSend: Bool {
        return !busy && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: - 动作

    private func addCast(_ group: RPGroup) {
        let name = castName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        guard let made = model.createRolePlaySubAgent(groupID: group.id,
                                                      name: name,
                                                      persona: castPersona) else {
            notice = "角色已经 \(RPGroup.maxCasts) 个了，\(name) 先排进队列，等有人退场自动补上。"
            return
        }
        castName = ""
        castPersona = ""
        showAddCast = false
        notice = nil
        busy = true
        Task { @MainActor in
            await RPDirector.introduce(store: store,
                                       groupID: group.id,
                                       castID: made.id,
                                       base: model.baseURL,
                                       apiKey: model.apiKey,
                                       model: model.model)
            busy = false
            notice = "子智能体「\(made.name)」已就绪，点「进入」能和它单独对话。"
        }
    }

    private func boundSessionID(_ cast: RPCast) -> UUID? {
        guard !cast.sessionID.isEmpty,
              let id = UUID(uuidString: cast.sessionID),
              model.sessions.contains(where: { $0.id == id }) else {
            return nil
        }
        return id
    }

    private func send(_ group: RPGroup) {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !busy else { return }
        draft = ""
        busy = true
        notice = nil
        Task { @MainActor in
            let failure: String?
            if group.casts.isEmpty {
                // 还没点名建角色：第一句交给 RPDirector 点名建角色并让角色开口；
                // 网络失败后时间线可能已有导演那句，但没角色，下次发送还会再走开局。
                failure = await RPDirector.opening(store: store,
                                                   groupID: group.id,
                                                   userInput: text,
                                                   base: model.baseURL,
                                                   apiKey: model.apiKey,
                                                   model: model.model)
            } else {
                failure = await RPDirector.respond(store: store,
                                                   groupID: group.id,
                                                   userInput: text,
                                                   base: model.baseURL,
                                                   apiKey: model.apiKey,
                                                   model: model.model)
            }
            busy = false
            notice = failure
        }
    }
}
